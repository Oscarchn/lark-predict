import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LarkPredictCore

/// Monitors frontmost application, Lark window move/resize events, and active chat AX state.
@MainActor
final class LarkAXMonitor {
    var onAccessibilityChanged: ((Bool) -> Void)?
    var onLarkFrontmostChanged: ((Bool, pid_t?) -> Void)?
    var onWindowGeometryChanged: ((CGRect, CGRect?) -> Void)?
    var onChatSnapshotChanged: ((AXChatSnapshot) -> Void)?

    private(set) var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    private(set) var isLarkFrontmost: Bool = false
    private(set) var currentLarkPid: pid_t?
    private(set) var latestInputElement: AXUIElement?
    private(set) var latestWindowFrameCG: CGRect = .zero
    private(set) var latestInputFrameCG: CGRect?

    private var larkBundleIds: Set<String>
    private var workspaceObservers: [NSObjectProtocol] = []
    private var axObserver: AXObserver?
    private var observedPid: pid_t = 0
    private var pollTimer: Timer?
    private var trustPollTimer: Timer?
    private var mouseMonitor: Any?
    private var clickPollTask: Task<Void, Never>?
    private var cachedChatWebArea: AXUIElement?
    private var cachedWebAreaPid: pid_t = 0
    private var cachedWebAreaWindowKey: String = ""
    private var lastSnapshot: AXChatSnapshot?
    private var lastGeometryKey: String = ""
    private var wakePolicy = AXWebAccessibilityWakePolicy()

    init(larkBundleIds: [String]) {
        self.larkBundleIds = Set(larkBundleIds)
    }

    func updateBundleIds(_ ids: [String]) {
        larkBundleIds = Set(ids)
        wakeRunningLarkApps(force: true)
        evaluateFrontmostApp()
    }

    func start() {
        registerWorkspaceObservers()
        refreshTrustStatus(promptIfNeeded: false)
        wakeRunningLarkApps(force: true)
        startTrustPollIfNeeded()
        evaluateFrontmostApp()
    }

    func stop() {
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        stopChatPoll()
        tearDownAXObserver()
        trustPollTimer?.invalidate()
        trustPollTimer = nil
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshTrustStatus(promptIfNeeded: false)
        startTrustPollIfNeeded()
    }

    @discardableResult
    func refreshTrustStatus(promptIfNeeded: Bool = false) -> Bool {
        if promptIfNeeded && !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [key: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        let trusted = AXIsProcessTrusted()
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
            AppLog.info("Accessibility trust changed: \(trusted)")
            onAccessibilityChanged?(trusted)
            if trusted {
                wakeRunningLarkApps(force: true)
            }
            if trusted && isLarkFrontmost, let pid = currentLarkPid {
                attachAXObserver(to: pid)
                startChatPoll()
                pollNow()
            }
        }
        if trusted {
            trustPollTimer?.invalidate()
            trustPollTimer = nil
        }
        return trusted
    }

    /// Whether the input box holds anything besides text, such as an image, a sticker or an @mention chip.
    func inputHasRichContent() -> Bool {
        guard let inputElement = latestInputElement else { return false }
        let richRoles: Set<String> = [kAXImageRole as String, "AXLink", kAXButtonRole as String]
        var queue = childrenAttr(inputElement, kAXChildrenAttribute) ?? []
        var visited = 0
        while !queue.isEmpty, visited < 80 {
            let element = queue.removeFirst()
            visited += 1
            if let role = stringAttr(element, kAXRoleAttribute), richRoles.contains(role) { return true }
            queue.append(contentsOf: childrenAttr(element, kAXChildrenAttribute) ?? [])
        }
        return false
    }

    /// Returns `false` when Lark could not be read, so the latest state may be outdated.
    @discardableResult
    func pollNow() -> Bool {
        guard isLarkFrontmost, let pid = currentLarkPid, AXIsProcessTrusted() else { return false }
        let axStart = Date()
        guard let result = readLarkChatAX(pid: pid) else { return false }

        latestInputElement = result.inputElement
        latestWindowFrameCG = result.snapshot.windowFrameCG
        latestInputFrameCG = result.snapshot.inputBoxFrameCG

        let geomKey = "\(Int(result.snapshot.windowFrameCG.minX)),\(Int(result.snapshot.windowFrameCG.minY)),\(Int(result.snapshot.windowFrameCG.width)),\(Int(result.snapshot.windowFrameCG.height))|\(result.snapshot.inputBoxFrameCG.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" } ?? "nil")"
        if geomKey != lastGeometryKey {
            lastGeometryKey = geomKey
            onWindowGeometryChanged?(result.snapshot.windowFrameCG, result.snapshot.inputBoxFrameCG)
        }

        if result.snapshot != lastSnapshot {
            let switchedChat = result.snapshot.chatName != lastSnapshot?.chatName && !result.snapshot.chatName.isEmpty
            lastSnapshot = result.snapshot
            if switchedChat {
                let axMs = Int(Date().timeIntervalSince(axStart) * 1000)
                let fpOk = PredictionCache.isUsableFingerprint(result.snapshot.contentFingerprint)
                AppLog.info("AX chatSwitch axReadMs=\(axMs) isThread=\(result.snapshot.isThread) parentLen=\(result.snapshot.parentChatName.count) visibleMsgs=\(result.snapshot.visibleMessages.count) fpUsable=\(fpOk)")
            }
            onChatSnapshotChanged?(result.snapshot)
        }
        return true
    }

    private func startTrustPollIfNeeded() {
        guard !AXIsProcessTrusted(), trustPollTimer == nil else { return }
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTrustStatus(promptIfNeeded: false)
            }
        }
    }

    private func registerWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ]
        for name in names {
            let obs = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleId = app?.bundleIdentifier ?? ""
                let pid = app?.processIdentifier
                Task { @MainActor in
                    guard let self else { return }
                    if name == NSWorkspace.didLaunchApplicationNotification,
                       let pid, self.larkBundleIds.contains(bundleId) {
                        self.enableWebAccessibility(for: pid, force: true)
                    } else if name == NSWorkspace.didTerminateApplicationNotification,
                              let pid, self.larkBundleIds.contains(bundleId) {
                        self.wakePolicy.clear(pid: pid)
                    }
                    self.evaluateFrontmostApp()
                }
            }
            workspaceObservers.append(obs)
        }
    }

    private func enableWebAccessibility(for pid: pid_t, appEl existingAppEl: AXUIElement? = nil, force: Bool = false) {
        guard AXIsProcessTrusted() else { return }
        let decision = wakePolicy.shouldWake(pid: pid, force: force)
        guard decision.shouldSend else { return }
        let appEl = existingAppEl ?? AXUIElementCreateApplication(pid)
        var results: [String] = []
        for attr in AXWebAccessibilityWakePolicy.wakeAttributes {
            let err = AXUIElementSetAttributeValue(appEl, attr as CFString, kCFBooleanTrue)
            results.append("\(attr)=\(err.rawValue)")
        }
        if decision.shouldLog {
            AppLog.info("AX web wake pid=\(pid) \(results.joined(separator: " "))")
        }
    }

    private func wakeRunningLarkApps(force: Bool = true) {
        guard AXIsProcessTrusted() else { return }
        for app in NSWorkspace.shared.runningApplications where larkBundleIds.contains(app.bundleIdentifier ?? "") {
            enableWebAccessibility(for: app.processIdentifier, force: force)
        }
    }

    private func evaluateFrontmostApp() {
        let front = NSWorkspace.shared.frontmostApplication
        let bundleId = front?.bundleIdentifier ?? ""
        let matches = !bundleId.isEmpty && larkBundleIds.contains(bundleId)
        let pid = matches ? front?.processIdentifier : nil

        if matches != isLarkFrontmost || pid != currentLarkPid {
            isLarkFrontmost = matches
            currentLarkPid = pid
            lastGeometryKey = ""
            if matches, let pid {
                if AXIsProcessTrusted() {
                    attachAXObserver(to: pid)
                    startChatPoll()
                    pollNow()
                }
            } else {
                stopChatPoll()
                tearDownAXObserver()
                cachedChatWebArea = nil
                cachedWebAreaPid = 0
                cachedWebAreaWindowKey = ""
                latestInputElement = nil
                lastSnapshot = nil
            }
            onLarkFrontmostChanged?(matches, pid)
        }
    }

    private func startChatPoll() {
        if pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.pollNow()
                }
            }
        }
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleClickPolls()
                }
            }
        }
    }

    private func scheduleClickPolls() {
        guard isLarkFrontmost, AXIsProcessTrusted() else { return }
        clickPollTask?.cancel()
        clickPollTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled, let self, self.isLarkFrontmost else { return }
            self.pollNow()
            try? await Task.sleep(nanoseconds: 105_000_000)
            guard !Task.isCancelled, self.isLarkFrontmost else { return }
            self.pollNow()
        }
    }

    private func stopChatPoll() {
        pollTimer?.invalidate()
        pollTimer = nil
        clickPollTask?.cancel()
        clickPollTask = nil
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    private func attachAXObserver(to pid: pid_t) {
        if observedPid == pid && axObserver != nil { return }
        tearDownAXObserver()

        let appEl = AXUIElementCreateApplication(pid)
        enableWebAccessibility(for: pid, appEl: appEl, force: true)

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<LarkAXMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            Task { @MainActor in
                monitor.handleAXNotification(notifName)
            }
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else {
            AppLog.error("AXObserverCreate failed for pid=\(pid) err=\(err.rawValue)")
            return
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let notifications: [String] = [
            kAXWindowMovedNotification,
            kAXWindowResizedNotification,
            kAXFocusedWindowChangedNotification,
            kAXFocusedUIElementChangedNotification,
            kAXWindowMiniaturizedNotification,
            kAXWindowDeminiaturizedNotification,
        ]
        for notif in notifications {
            AXObserverAddNotification(observer, appEl, notif as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObserver = observer
        observedPid = pid
    }

    private func tearDownAXObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            axObserver = nil
        }
        observedPid = 0
        cachedChatWebArea = nil
        cachedWebAreaPid = 0
        cachedWebAreaWindowKey = ""
    }

    private func handleAXNotification(_ notification: String) {
        if notification == kAXWindowMiniaturizedNotification {
            onLarkFrontmostChanged?(false, currentLarkPid)
            return
        }
        pollNow()
    }

    // MARK: - AX Tree Extraction

    private struct AXExtractionResult {
        let snapshot: AXChatSnapshot
        let inputElement: AXUIElement?
    }

    private func readLarkChatAX(pid: pid_t) -> AXExtractionResult? {
        let appEl = AXUIElementCreateApplication(pid)
        guard let window = pickMainWindow(from: appEl),
              let windowFrame = frameOf(window),
              windowFrame.width >= 200, windowFrame.height >= 200 else {
            return nil
        }

        let windowTitle = stringAttr(window, kAXTitleAttribute) ?? ""
        let windowKey = "\(pid)|\(windowTitle)|\(Int(windowFrame.minX)),\(Int(windowFrame.minY)),\(Int(windowFrame.width)),\(Int(windowFrame.height))"
        let focusedEl = elementAttr(appEl, kAXFocusedUIElementAttribute)

        let messengerChatWebArea: AXUIElement?
        if let focusedWA = findEnclosingChatWebArea(of: focusedEl, inside: windowFrame) {
            cachedChatWebArea = focusedWA
            cachedWebAreaPid = pid
            cachedWebAreaWindowKey = windowKey
            messengerChatWebArea = focusedWA
        } else if cachedWebAreaPid == pid,
                  cachedWebAreaWindowKey == windowKey,
                  let cached = cachedChatWebArea,
                  stringAttr(cached, kAXRoleAttribute) == "AXWebArea",
                  let f = frameOf(cached),
                  f.width >= 150, f.height >= 150 {
            messengerChatWebArea = cached
        } else {
            let found = findMessengerChatWebArea(in: window)
            if let found {
                cachedChatWebArea = found
                cachedWebAreaPid = pid
                cachedWebAreaWindowKey = windowKey
            }
            messengerChatWebArea = found
        }
        if messengerChatWebArea == nil {
            enableWebAccessibility(for: pid, appEl: appEl, force: false)
        }
        var chatName = ""
        var parentChatName = ""
        var isThread = false
        var inputEl: AXUIElement?
        var inputFrame: CGRect?
        var draftText = ""
        var isInputFocused = false
        var messageTexts: [String] = []
        var imageDescriptions: [String] = []

        if let webArea = messengerChatWebArea {
            let webAreaFrame = frameOf(webArea) ?? windowFrame
            let webAreaTitle = (stringAttr(webArea, kAXTitleAttribute) ?? "").lowercased()
            let webAreaDesc = (stringAttr(webArea, kAXDescriptionAttribute) ?? "").lowercased()
            let webAreaLooksLikeThread = webAreaTitle.contains("thread") || webAreaDesc.contains("thread")
                || webAreaTitle.contains("topic") || webAreaDesc.contains("topic")

            // 1. Collect visible composers (up to 4) to detect side-by-side main chat + Thread drawer dual panes.
            var taVisited = 0
            var candidateTextAreas: [(element: AXUIElement, frame: CGRect, focused: Bool)] = []
            collectTextAreasFromBottom(
                in: webArea,
                depth: 0,
                maxDepth: 32,
                maxNodes: 700,
                maxResults: 4,
                visited: &taVisited,
                results: &candidateTextAreas
            )

            // Detect side-by-side dual-pane layout (left main chat + right Thread drawer).
            var activePaneMinX = webAreaFrame.minX
            var activePaneMaxX = webAreaFrame.maxX
            var dualPaneSplitX: CGFloat? = nil
            var leftComposer: (element: AXUIElement, frame: CGRect, focused: Bool)? = nil
            var rightComposer: (element: AXUIElement, frame: CGRect, focused: Bool)? = nil

            let bottomComposers = candidateTextAreas
                .filter { $0.frame.width >= 100 && $0.frame.height >= 16 && $0.frame.minY >= webAreaFrame.minY + 120 }
                .sorted { $0.frame.minX < $1.frame.minX }
            if let firstC = bottomComposers.first, let lastC = bottomComposers.last,
               lastC.frame.minX >= firstC.frame.maxX - 16 {
                leftComposer = firstC
                rightComposer = lastC
                dualPaneSplitX = (firstC.frame.maxX + lastC.frame.minX) * 0.5
            }

            if let splitX = dualPaneSplitX, let leftC = leftComposer, let rightC = rightComposer {
                // Probe right-pane header to confirm whether it's a Feishu Thread drawer.
                var rightHeaderVisited = 0
                var rightHeaderName = ""
                var rightHeaderSubtitle = ""
                var rightHeaderMaxY = webAreaFrame.minY + 56
                collectHeaderInfo(
                    element: webArea,
                    depth: 0,
                    maxDepth: 22,
                    maxNodes: 180,
                    topLimitY: webAreaFrame.minY + 145,
                    minX: splitX - 8,
                    maxX: webAreaFrame.maxX + 4,
                    visited: &rightHeaderVisited,
                    chatName: &rightHeaderName,
                    headerSubtitle: &rightHeaderSubtitle,
                    headerMaxY: &rightHeaderMaxY
                )
                let rightIsThreadDrawer = AXTextCleaner.isThreadHeaderTitle(rightHeaderName)
                    || AXTextCleaner.isThreadReplyPlaceholder(stringAttr(rightC.element, kAXPlaceholderValueAttribute) ?? "")
                    || AXTextCleaner.isThreadReplyPlaceholder(stringAttr(rightC.element, kAXValueAttribute) ?? "")

                let useRightPane: Bool
                if rightC.focused {
                    useRightPane = true
                } else if leftC.focused {
                    useRightPane = false
                } else {
                    useRightPane = rightIsThreadDrawer
                }

                if useRightPane {
                    activePaneMinX = splitX - 4
                    activePaneMaxX = webAreaFrame.maxX
                    inputEl = rightC.element
                    inputFrame = rightC.frame
                    isInputFocused = rightC.focused
                    isThread = rightIsThreadDrawer || webAreaLooksLikeThread
                    chatName = rightHeaderName.isEmpty ? (isThread ? "Thread" : "") : rightHeaderName

                    // Extract the REAL parent chat name directly from the left main-chat header!
                    var leftHeaderVisited = 0
                    var leftHeaderName = ""
                    var leftHeaderSub = ""
                    var leftHeaderMaxY = webAreaFrame.minY + 56
                    collectHeaderInfo(
                        element: webArea,
                        depth: 0,
                        maxDepth: 20,
                        maxNodes: 150,
                        topLimitY: webAreaFrame.minY + 145,
                        minX: webAreaFrame.minX - 4,
                        maxX: splitX + 4,
                        visited: &leftHeaderVisited,
                        chatName: &leftHeaderName,
                        headerSubtitle: &leftHeaderSub,
                        headerMaxY: &leftHeaderMaxY
                    )
                    if !leftHeaderName.isEmpty && !AXTextCleaner.isThreadHeaderTitle(leftHeaderName) {
                        parentChatName = leftHeaderName
                    } else if let subParent = AXTextCleaner.extractParentChatNameFromThreadSubtitle(rightHeaderSubtitle) {
                        parentChatName = subParent
                    }

                    let rawValue = stringAttr(rightC.element, kAXValueAttribute)
                    let placeholder = stringAttr(rightC.element, kAXPlaceholderValueAttribute)
                    draftText = AXTextCleaner.extractUnsentDraft(value: rawValue, placeholder: placeholder, chatName: chatName)

                    let composerMinY = rightC.frame.minY - 4
                    if composerMinY > rightHeaderMaxY + 20 {
                        var msgVisited = 0
                        var reversedTexts: [String] = []
                        var reversedImages: [String] = []
                        collectRecentMessagesBottomUp(
                            element: webArea,
                            depth: 0,
                            maxDepth: 42,
                            maxNodes: 2400,
                            targetTexts: 32,
                            headerMaxY: rightHeaderMaxY,
                            composerMinY: composerMinY,
                            minX: activePaneMinX,
                            maxX: activePaneMaxX,
                            chatName: chatName,
                            visited: &msgVisited,
                            reversedTexts: &reversedTexts,
                            reversedImages: &reversedImages
                        )
                        messageTexts = Array(reversedTexts.reversed())
                        imageDescriptions = Array(reversedImages.reversed())
                    }
                } else {
                    activePaneMinX = webAreaFrame.minX
                    activePaneMaxX = splitX + 4
                    inputEl = leftC.element
                    inputFrame = leftC.frame
                    isInputFocused = leftC.focused

                    var headerVisited = 0
                    var headerSub = ""
                    var headerMaxY = webAreaFrame.minY + 56
                    collectHeaderInfo(
                        element: webArea,
                        depth: 0,
                        maxDepth: 20,
                        maxNodes: 150,
                        topLimitY: webAreaFrame.minY + 145,
                        minX: activePaneMinX - 4,
                        maxX: activePaneMaxX + 4,
                        visited: &headerVisited,
                        chatName: &chatName,
                        headerSubtitle: &headerSub,
                        headerMaxY: &headerMaxY
                    )
                    let rawValue = stringAttr(leftC.element, kAXValueAttribute)
                    let placeholder = stringAttr(leftC.element, kAXPlaceholderValueAttribute)
                    if chatName.isEmpty, let ph = placeholder ?? rawValue,
                       let parsed = AXTextCleaner.extractChatNameFromPlaceholder(ph) {
                        chatName = parsed
                    }
                    draftText = AXTextCleaner.extractUnsentDraft(value: rawValue, placeholder: placeholder, chatName: chatName)

                    let composerMinY = leftC.frame.minY - 4
                    if composerMinY > headerMaxY + 20 {
                        var msgVisited = 0
                        var reversedTexts: [String] = []
                        var reversedImages: [String] = []
                        collectRecentMessagesBottomUp(
                            element: webArea,
                            depth: 0,
                            maxDepth: 42,
                            maxNodes: 2400,
                            targetTexts: 32,
                            headerMaxY: headerMaxY,
                            composerMinY: composerMinY,
                            minX: activePaneMinX,
                            maxX: activePaneMaxX,
                            chatName: chatName,
                            visited: &msgVisited,
                            reversedTexts: &reversedTexts,
                            reversedImages: &reversedImages
                        )
                        messageTexts = Array(reversedTexts.reversed())
                        imageDescriptions = Array(reversedImages.reversed())
                    }
                }
            } else {
                // Single-pane layout (standard chat OR standalone Threads tab / popout Thread window)
                var headerVisited = 0
                var headerSubtitle = ""
                var headerMaxY = webAreaFrame.minY + 56
                collectHeaderInfo(
                    element: webArea,
                    depth: 0,
                    maxDepth: 20,
                    maxNodes: 150,
                    topLimitY: webAreaFrame.minY + 145,
                    minX: webAreaFrame.minX - 4,
                    maxX: webAreaFrame.maxX + 4,
                    visited: &headerVisited,
                    chatName: &chatName,
                    headerSubtitle: &headerSubtitle,
                    headerMaxY: &headerMaxY
                )

                if let chosen = candidateTextAreas.first(where: \.focused) ?? candidateTextAreas.first {
                    inputEl = chosen.element
                    inputFrame = chosen.frame
                    isInputFocused = chosen.focused
                }
                if let inputEl {
                    let rawValue = stringAttr(inputEl, kAXValueAttribute)
                    let placeholder = stringAttr(inputEl, kAXPlaceholderValueAttribute)
                    if AXTextCleaner.isThreadReplyPlaceholder(placeholder ?? "")
                        || AXTextCleaner.isThreadReplyPlaceholder(rawValue ?? "") {
                        isThread = true
                    }
                    if chatName.isEmpty, let ph = placeholder ?? rawValue,
                       let parsed = AXTextCleaner.extractChatNameFromPlaceholder(ph) {
                        chatName = parsed
                    }
                    draftText = AXTextCleaner.extractUnsentDraft(value: rawValue, placeholder: placeholder, chatName: chatName)
                }

                if AXTextCleaner.isThreadHeaderTitle(chatName) || webAreaLooksLikeThread {
                    isThread = true
                }
                if isThread {
                    if let subParent = AXTextCleaner.extractParentChatNameFromThreadSubtitle(headerSubtitle) {
                        parentChatName = subParent
                    } else if !headerSubtitle.isEmpty
                                && !AXTextCleaner.isThreadHeaderTitle(headerSubtitle)
                                && !AXTextCleaner.isChromeOrNoiseLine(headerSubtitle, chatName: chatName) {
                        // In Feishu's standalone Threads view, a secondary header label can show the parent group name directly.
                        if headerSubtitle.count >= 2 && headerSubtitle.count <= 80 {
                            parentChatName = headerSubtitle
                        }
                    }
                    if chatName.isEmpty {
                        chatName = "Thread"
                    }
                }

                let composerMinY: CGFloat
                if let f = inputFrame, f.height > 0 {
                    composerMinY = f.minY - 4
                } else {
                    composerMinY = webAreaFrame.maxY - 110
                }
                if composerMinY > headerMaxY + 20 {
                    var msgVisited = 0
                    var reversedTexts: [String] = []
                    var reversedImages: [String] = []
                    collectRecentMessagesBottomUp(
                        element: webArea,
                        depth: 0,
                        maxDepth: 42,
                        maxNodes: 2400,
                        targetTexts: 32,
                        headerMaxY: headerMaxY,
                        composerMinY: composerMinY,
                        minX: webAreaFrame.minX,
                        maxX: webAreaFrame.maxX,
                        chatName: chatName,
                        visited: &msgVisited,
                        reversedTexts: &reversedTexts,
                        reversedImages: &reversedImages
                    )
                    messageTexts = Array(reversedTexts.reversed())
                    imageDescriptions = Array(reversedImages.reversed())
                }
            }
        } else {
            // Fallback search for any AXTextArea inside the window if MultiWebView structure changed
            var visited = 0
            inputEl = findTextAreaFromBottom(in: window, depth: 0, maxDepth: 16, maxNodes: 400, visited: &visited)
            if let inputEl {
                inputFrame = frameOf(inputEl)
                let rawValue = stringAttr(inputEl, kAXValueAttribute)
                let placeholder = stringAttr(inputEl, kAXPlaceholderValueAttribute)
                if AXTextCleaner.isThreadReplyPlaceholder(placeholder ?? "")
                    || AXTextCleaner.isThreadReplyPlaceholder(rawValue ?? "") {
                    isThread = true
                }
                if chatName.isEmpty, let ph = placeholder ?? rawValue,
                   let parsed = AXTextCleaner.extractChatNameFromPlaceholder(ph) {
                    chatName = parsed
                }
                draftText = AXTextCleaner.extractUnsentDraft(value: rawValue, placeholder: placeholder, chatName: chatName)
                isInputFocused = boolAttr(inputEl, kAXFocusedAttribute) ?? false
            }
        }

        let tailTexts = Array(AXTextCleaner.filterRealMessageLines(messageTexts, chatName: chatName).suffix(20))
        let hasMedia = AXTextCleaner.detectMediaOrCard(texts: Array(tailTexts.suffix(6)), imageDescriptions: Array(imageDescriptions.suffix(6)))
        let fpPrefix = isThread
            ? (parentChatName.isEmpty ? "Thread" : "Thread:\(parentChatName)")
            : chatName
        let fingerprint = AXTextCleaner.buildMessageFingerprint(chatName: fpPrefix, visibleMessages: tailTexts)

        let snapshot = AXChatSnapshot(
            windowFrameCG: windowFrame,
            inputBoxFrameCG: inputFrame,
            chatName: chatName,
            draftText: draftText,
            isInputFocused: isInputFocused,
            visibleMessages: tailTexts,
            hasRecentMediaOrCard: hasMedia,
            contentFingerprint: fingerprint,
            isThread: isThread,
            parentChatName: parentChatName
        )
        return AXExtractionResult(snapshot: snapshot, inputElement: inputEl)
    }

    private func findEnclosingChatWebArea(of focused: AXUIElement?, inside windowFrame: CGRect) -> AXUIElement? {
        var current = focused
        var steps = 0
        while let el = current, steps < 36 {
            steps += 1
            let role = stringAttr(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" {
                let title = (stringAttr(el, kAXTitleAttribute) ?? "").lowercased()
                let desc = (stringAttr(el, kAXDescriptionAttribute) ?? "").lowercased()
                if title == "messenger" || desc == "messenger" {
                    return nil
                }
                if let f = frameOf(el), f.width >= 150, f.height >= 150, f.intersects(windowFrame) {
                    return el
                }
                return nil
            }
            current = elementAttr(el, kAXParentAttribute)
        }
        return nil
    }

    private func pickMainWindow(from appEl: AXUIElement) -> AXUIElement? {
        if let focused = elementAttr(appEl, kAXFocusedWindowAttribute),
           let f = frameOf(focused), f.width >= 200, f.height >= 200 {
            return focused
        }
        guard let windows = childrenAttr(appEl, kAXWindowsAttribute) else { return nil }
        return windows.first(where: { win in
            guard let f = frameOf(win), f.width >= 200, f.height >= 200 else { return false }
            let minimized = boolAttr(win, kAXMinimizedAttribute) ?? false
            return !minimized
        })
    }

    private func findMessengerChatWebArea(in root: AXUIElement) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var idx = 0
        var visited = 0
        var fallbackWebArea: AXUIElement? = nil
        while idx < queue.count && visited < 260 {
            let (el, depth) = queue[idx]
            idx += 1
            visited += 1

            let role = stringAttr(el, kAXRoleAttribute) ?? ""
            let title = stringAttr(el, kAXTitleAttribute) ?? ""
            let desc = stringAttr(el, kAXDescriptionAttribute) ?? ""
            let id = stringAttr(el, kAXIdentifierAttribute) ?? ""
            let lowerTitle = title.lowercased()
            let lowerDesc = desc.lowercased()

            if role == "AXWebArea" {
                if title == "messenger-chat" || desc == "messenger-chat"
                    || lowerTitle.contains("messenger-thread") || lowerDesc.contains("messenger-thread")
                    || lowerTitle == "thread" || lowerDesc == "thread" {
                    return el
                }
                // Skip left chat-list sidebar web area
                if title == "messenger" || desc == "messenger" {
                    continue
                }
                if fallbackWebArea == nil,
                   let f = frameOf(el), f.width >= 200, f.height >= 200 {
                    fallbackWebArea = el
                }
            }

            // Skip unrelated chrome containers
            if desc.contains("SideEdgeView") || desc.contains("WatermarkWidget")
                || title == "WatermarkWidget" || desc == "MultiWebView - messenger" {
                continue
            }

            if depth < 12, let kids = childrenAttr(el, kAXChildrenAttribute) {
                // Prioritize messenger-chat / thread containers if present
                let prioritized = kids.sorted { a, b in
                    let da = ((stringAttr(a, kAXDescriptionAttribute) ?? "") + (stringAttr(a, kAXIdentifierAttribute) ?? "")).lowercased()
                    let db = ((stringAttr(b, kAXDescriptionAttribute) ?? "") + (stringAttr(b, kAXIdentifierAttribute) ?? "")).lowercased()
                    let aMatch = da.contains("messenger-chat") || da.contains("thread")
                    let bMatch = db.contains("messenger-chat") || db.contains("thread")
                    return aMatch && !bMatch
                }
                for child in prioritized {
                    if id == "WatermarkContentView" { continue }
                    queue.append((child, depth + 1))
                }
            }
        }
        return fallbackWebArea
    }

    private static let headerTabLabels: Set<String> = [
        "chat", "docs", "files", "pin", "pinned", "tabs", "messages", "mentions",
        "消息", "云文档", "文件", "置顶", "群公告", "话题",
    ]

    private func collectHeaderInfo(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        topLimitY: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        visited: inout Int,
        chatName: inout String,
        headerSubtitle: inout String,
        headerMaxY: inout CGFloat
    ) {
        guard depth <= maxDepth, visited < maxNodes else { return }
        visited += 1

        let f = frameOf(element)
        if let f, f.width > 0, f.height > 0 {
            if f.minY > topLimitY || f.maxX < minX || f.minX > maxX {
                return
            }
        }

        let role = stringAttr(element, kAXRoleAttribute) ?? ""
        if role == kAXStaticTextRole || role == "AXStaticText" {
            let val = AXTextCleaner.stripInvisible(
                stringAttr(element, kAXValueAttribute) ?? stringAttr(element, kAXTitleAttribute) ?? ""
            )
            if !val.isEmpty {
                if chatName.isEmpty {
                    chatName = val
                    if let f, f.height > 0 {
                        headerMaxY = max(headerMaxY, f.maxY + 14)
                    }
                } else if let f, f.height > 0, f.maxY <= topLimitY {
                    let lower = val.lowercased()
                    if Self.headerTabLabels.contains(lower) {
                        headerMaxY = max(headerMaxY, f.maxY + 6)
                    } else if headerSubtitle.isEmpty && AXTextCleaner.isThreadHeaderTitle(chatName) {
                        headerSubtitle = val
                        headerMaxY = max(headerMaxY, f.maxY + 10)
                    }
                }
            }
        }

        guard let children = childrenAttr(element, kAXChildrenAttribute) else { return }
        for child in children {
            if visited >= maxNodes { break }
            collectHeaderInfo(
                element: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                topLimitY: topLimitY,
                minX: minX,
                maxX: maxX,
                visited: &visited,
                chatName: &chatName,
                headerSubtitle: &headerSubtitle,
                headerMaxY: &headerMaxY
            )
        }
    }

    private func collectRecentMessagesBottomUp(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        targetTexts: Int,
        headerMaxY: CGFloat,
        composerMinY: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        chatName: String,
        visited: inout Int,
        reversedTexts: inout [String],
        reversedImages: inout [String]
    ) {
        guard depth <= maxDepth, visited < maxNodes, reversedTexts.count < targetTexts else { return }
        visited += 1

        let f = frameOf(element)
        if let f, f.width > 0, f.height > 0 {
            if f.maxY <= headerMaxY || f.minY >= composerMinY || f.maxX < minX || f.minX > maxX {
                return
            }
        }

        let role = stringAttr(element, kAXRoleAttribute) ?? ""
        let kids = childrenAttr(element, kAXChildrenAttribute) ?? []

        let isLeafInsidePane: Bool = {
            guard let f, f.height > 0 else { return true }
            let yOk = f.minY >= headerMaxY - 2 && f.maxY <= composerMinY + 6
            let xOk = f.midX >= minX - 4 && f.midX <= maxX + 4
            return yOk && xOk
        }()

        if role == kAXStaticTextRole || role == "AXStaticText" {
            if isLeafInsidePane {
                let raw = stringAttr(element, kAXValueAttribute)
                    ?? stringAttr(element, kAXTitleAttribute)
                    ?? stringAttr(element, kAXDescriptionAttribute)
                    ?? ""
                let clean = AXTextCleaner.stripInvisible(raw)
                if !clean.isEmpty && !AXTextCleaner.isChromeOrNoiseLine(clean, chatName: chatName) {
                    reversedTexts.append(clean)
                }
            }
            return
        }

        if role == kAXTextAreaRole || role == "AXTextArea" {
            // Only read AXTextArea if it sits strictly inside the message pane (not the composer input box)
            if let f, f.height > 0, f.minY >= headerMaxY, f.maxY <= composerMinY, f.midX >= minX - 4, f.midX <= maxX + 4 {
                let clean = AXTextCleaner.stripInvisible(stringAttr(element, kAXValueAttribute) ?? "")
                if !clean.isEmpty && !AXTextCleaner.isChromeOrNoiseLine(clean, chatName: chatName) {
                    reversedTexts.append(clean)
                }
            }
            return
        }

        if role == kAXImageRole || role == "AXImage" {
            if isLeafInsidePane {
                let desc = stringAttr(element, kAXDescriptionAttribute) ?? stringAttr(element, kAXTitleAttribute) ?? ""
                if !desc.isEmpty {
                    reversedImages.append(desc)
                }
            }
            return
        }

        if role == "AXLink" && kids.isEmpty {
            if isLeafInsidePane {
                let raw = stringAttr(element, kAXTitleAttribute)
                    ?? stringAttr(element, kAXValueAttribute)
                    ?? stringAttr(element, kAXDescriptionAttribute)
                    ?? ""
                let clean = AXTextCleaner.stripInvisible(raw)
                if !clean.isEmpty && !AXTextCleaner.isChromeOrNoiseLine(clean, chatName: chatName) {
                    reversedTexts.append(clean)
                }
            }
            return
        }

        for child in kids.reversed() {
            if visited >= maxNodes || reversedTexts.count >= targetTexts { break }
            collectRecentMessagesBottomUp(
                element: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                targetTexts: targetTexts,
                headerMaxY: headerMaxY,
                composerMinY: composerMinY,
                minX: minX,
                maxX: maxX,
                chatName: chatName,
                visited: &visited,
                reversedTexts: &reversedTexts,
                reversedImages: &reversedImages
            )
        }
    }

    private func collectTextAreasFromBottom(
        in element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        maxResults: Int,
        visited: inout Int,
        results: inout [(element: AXUIElement, frame: CGRect, focused: Bool)]
    ) {
        guard depth <= maxDepth, visited < maxNodes, results.count < maxResults else { return }
        visited += 1
        let role = stringAttr(element, kAXRoleAttribute) ?? ""
        if role == kAXTextAreaRole || role == "AXTextArea" {
            if let f = frameOf(element), f.width >= 40, f.height >= 12 {
                let foc = boolAttr(element, kAXFocusedAttribute) ?? false
                results.append((element, f, foc))
            }
            return
        }
        guard let children = childrenAttr(element, kAXChildrenAttribute) else { return }
        for child in children.reversed() {
            if visited >= maxNodes || results.count >= maxResults { break }
            collectTextAreasFromBottom(
                in: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                maxResults: maxResults,
                visited: &visited,
                results: &results
            )
        }
    }

    private func findTextAreaFromBottom(
        in element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        visited: inout Int
    ) -> AXUIElement? {
        guard depth <= maxDepth, visited < maxNodes else { return nil }
        visited += 1
        let role = stringAttr(element, kAXRoleAttribute) ?? ""
        if role == kAXTextAreaRole || role == "AXTextArea" {
            return element
        }
        guard let children = childrenAttr(element, kAXChildrenAttribute) else { return nil }
        for child in children.reversed() {
            if let found = findTextAreaFromBottom(in: child, depth: depth + 1, maxDepth: maxDepth, maxNodes: maxNodes, visited: &visited) {
                return found
            }
        }
        return nil
    }

    // MARK: - AX Attribute Helpers

    private func stringAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func boolAttr(_ el: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.boolValue
    }

    private func elementAttr(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success, let ref else { return nil }
        return (ref as! AXUIElement)
    }

    private func childrenAttr(_ el: AXUIElement, _ attr: String) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? [AXUIElement]
    }

    private func frameOf(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    /// Read-only structural probe of the Lark `messenger-chat` AX tree for diagnostics.
    /// Returns roles, depths, bounding Y/H, attribute names, char lengths, and sanitized short tags (never full message text).
    func probeWebAreaStructureJSON() -> Data {
        guard AXIsProcessTrusted() else {
            return Data("{\"ok\":false,\"error\":\"ax_untrusted\"}".utf8)
        }
        let matchingApps = NSWorkspace.shared.runningApplications
            .filter { larkBundleIds.contains($0.bundleIdentifier ?? "") }
            .sorted { ($0.activationPolicy == .regular ? 0 : 1) < ($1.activationPolicy == .regular ? 0 : 1) }
        guard !matchingApps.isEmpty else {
            return Data("{\"ok\":false,\"error\":\"lark_not_running\"}".utf8)
        }

        var foundPid: pid_t = 0
        var foundWin: AXUIElement?
        var foundWinFrame: CGRect = .zero
        for app in matchingApps {
            let candidateEl = AXUIElementCreateApplication(app.processIdentifier)
            enableWebAccessibility(for: app.processIdentifier, appEl: candidateEl, force: true)
            if let win = pickMainWindow(from: candidateEl), let wf = frameOf(win) {
                foundPid = app.processIdentifier
                foundWin = win
                foundWinFrame = wf
                break
            }
        }
        guard let window = foundWin else {
            let pids = matchingApps.map { "\($0.processIdentifier):\($0.activationPolicy.rawValue)" }.joined(separator: ",")
            return Data("{\"ok\":false,\"error\":\"no_main_window\",\"pids\":\"\(pids)\"}".utf8)
        }
        let pid = foundPid
        let winFrame = foundWinFrame
        let webArea: AXUIElement
        if let found = findMessengerChatWebArea(in: window) {
            webArea = found
        } else {
            enableWebAccessibility(for: pid, force: true)
            Thread.sleep(forTimeInterval: 0.25)
            guard let retried = findMessengerChatWebArea(in: window) else {
                return Data("{\"ok\":false,\"error\":\"no_messenger_chat_webarea\"}".utf8)
            }
            webArea = retried
        }
        let waFrame = frameOf(webArea) ?? .zero

        var visited = 0
        var maxDepth = 0
        var roleCounts: [String: Int] = [:]
        var textDepthCounts: [String: Int] = [:]
        var nodes: [[String: Any]] = []

        func walk(_ el: AXUIElement, depth: Int) {
            guard visited < 5000, depth <= 45 else { return }
            visited += 1
            let vIdx = visited
            if depth > maxDepth { maxDepth = depth }
            let role = stringAttr(el, kAXRoleAttribute) ?? "?"
            let sub = stringAttr(el, kAXSubroleAttribute) ?? ""
            roleCounts[role, default: 0] += 1
            let f = frameOf(el) ?? .zero

            let attrs: [(String, String)] = [
                ("val", kAXValueAttribute),
                ("title", kAXTitleAttribute),
                ("desc", kAXDescriptionAttribute),
            ]
            for (aname, akey) in attrs {
                guard let raw = stringAttr(el, akey) else { continue }
                let clean = AXTextCleaner.stripInvisible(raw)
                guard !clean.isEmpty else { continue }
                if role == "AXStaticText" || role == "AXTextArea" || role == "AXLink" || clean.count >= 4 {
                    textDepthCounts["d\(depth)", default: 0] += 1
                    if nodes.count < 160 {
                        let isChrome = AXTextCleaner.isChromeOrNoiseLine(clean)
                        let head = String(clean.prefix(8)).replacingOccurrences(of: "\n", with: " ")
                        nodes.append([
                            "v": vIdx,
                            "d": depth,
                            "role": role,
                            "sub": sub,
                            "attr": aname,
                            "x": Int(f.minX),
                            "y": Int(f.minY),
                            "w": Int(f.width),
                            "h": Int(f.height),
                            "len": clean.count,
                            "chrome": isChrome,
                            "head": head,
                        ])
                    }
                }
            }

            if let children = childrenAttr(el, kAXChildrenAttribute) {
                for child in children {
                    if visited >= 5000 { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(webArea, depth: 0)
        let currentSnap = readLarkChatAX(pid: pid)?.snapshot

        let payload: [String: Any] = [
            "ok": true,
            "pid": pid,
            "windowFrame": ["x": Int(winFrame.minX), "y": Int(winFrame.minY), "w": Int(winFrame.width), "h": Int(winFrame.height)],
            "webAreaFrame": ["x": Int(waFrame.minX), "y": Int(waFrame.minY), "w": Int(waFrame.width), "h": Int(waFrame.height)],
            "visited": visited,
            "maxDepth": maxDepth,
            "roleCounts": roleCounts,
            "textDepthCounts": textDepthCounts,
            "currentChatNameLen": currentSnap?.chatName.count ?? 0,
            "currentIsThread": currentSnap?.isThread ?? false,
            "currentParentChatNameLen": currentSnap?.parentChatName.count ?? 0,
            "currentVisibleCount": currentSnap?.visibleMessages.count ?? 0,
            "currentInputFrame": currentSnap?.inputBoxFrameCG.map { ["x": Int($0.minX), "y": Int($0.minY), "w": Int($0.width), "h": Int($0.height)] } as Any,
            "nodes": nodes,
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
    }
}
