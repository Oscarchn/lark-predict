import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import LarkPredictCore

/// Captures pasteboard contents and performs zero-trace suggestion paste into Lark's input box.
@MainActor
final class ClipboardPaster {
    private struct PasteboardSnapshot {
        let items: [[(NSPasteboard.PasteboardType, Data)]]

        static func capture(from pb: NSPasteboard) -> PasteboardSnapshot {
            let captured: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in
                    guard let data = item.data(forType: type) else { return nil }
                    return (type, data)
                }
            }
            return PasteboardSnapshot(items: captured)
        }

        func restore(to pb: NSPasteboard) {
            pb.clearContents()
            guard !items.isEmpty else { return }
            let restoredItems: [NSPasteboardItem] = items.compactMap { pairs in
                guard !pairs.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (type, data) in pairs {
                    item.setData(data, forType: type)
                }
                return item
            }
            if !restoredItems.isEmpty {
                pb.writeObjects(restoredItems)
            }
        }
    }

    private var pendingRestoreWork: DispatchWorkItem?
    private var guardedSendGeneration: UInt64 = 0

    /// Pastes `text` into Lark's message input box without losing Lark focus and restores the previous pasteboard after ~140ms.
    /// `sendEnterAfterPaste` is only enabled by explicit user configuration; Enter is posted solely after the post-paste draft guard matches.
    /// `isTargetCurrent` is asked right before ⌘V and right before Return, because the user can switch chats in between;
    /// `onPasted` only runs once ⌘V was really posted.
    /// When `preserveCaret` is `true` (used for Tab typing continuation), NEVER clicks inside the input box so the caret stays at the draft tail.
    /// `replacingDraft` selects everything in the input box first, so the paste replaces that draft and ⌘Z brings it back.
    func paste(
        text: String,
        intoLarkPid pid: pid_t?,
        inputElement: AXUIElement?,
        inputBoxFrameCG: CGRect?,
        sendEnterAfterPaste: Bool = false,
        preserveCaret: Bool = false,
        replacingDraft: String? = nil,
        chatName: String = "",
        isTargetCurrent: @escaping () -> Bool,
        onPasted: (() -> Void)? = nil,
        onSendResult: ((Bool) -> Void)? = nil
    ) {
        guard !text.isEmpty else { return }
        pendingRestoreWork?.cancel()
        guardedSendGeneration &+= 1

        let pb = NSPasteboard.general
        let snapshot = PasteboardSnapshot.capture(from: pb)

        pb.clearContents()
        pb.setString(text, forType: .string)
        let writtenChangeCount = pb.changeCount

        let didFocus = ensureInputFocused(
            larkPid: pid,
            inputElement: inputElement,
            inputBoxFrameCG: inputBoxFrameCG,
            preserveCaret: preserveCaret
        )
        let pasteDelay: TimeInterval = didFocus ? 0.01 : (preserveCaret ? 0.015 : 0.035)

        let restoreClipboard = {
            if NSPasteboard.general.changeCount == writtenChangeCount {
                snapshot.restore(to: NSPasteboard.general)
            }
        }
        let pasteIfCurrent = { [weak self] in
            guard isTargetCurrent() else {
                AppLog.info("Adopt paste skipped: target_changed")
                restoreClipboard()
                return
            }
            self?.postCommandKey(kVK_ANSI_V)
            onPasted?()

            if sendEnterAfterPaste {
                self?.scheduleGuardedSend(
                    pastedText: text,
                    larkPid: pid,
                    inputElement: inputElement,
                    chatName: chatName,
                    generation: self?.guardedSendGeneration ?? 0,
                    isTargetCurrent: isTargetCurrent,
                    onSendResult: onSendResult
                )
            }

            let work = DispatchWorkItem(block: restoreClipboard)
            self?.pendingRestoreWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + pasteDelay) { [weak self] in
            guard let replacingDraft else { return pasteIfCurrent() }
            guard let self, let inputElement, isTargetCurrent(), Self.isFocused(inputElement) else {
                AppLog.info("Draft replacement skipped: input box not ready")
                restoreClipboard()
                return
            }
            self.postCommandKey(kVK_ANSI_A)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                guard Self.selectionMatches(inputElement, draft: replacingDraft) else {
                    AppLog.info("Draft replacement skipped: something else is selected")
                    restoreClipboard()
                    return
                }
                pasteIfCurrent()
            }
        }
    }

    private static func isFocused(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &value) == .success
            && (value as? NSNumber)?.boolValue == true
    }

    /// An empty or missing selection proves nothing, because not every web input reports it.
    private static func selectionMatches(_ element: AXUIElement, draft: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let selected = value as? String else { return true }
        let visible = AXTextCleaner.stripInvisible(selected)
        return visible.isEmpty || visible == draft
    }

    private func scheduleGuardedSend(
        pastedText: String,
        larkPid pid: pid_t?,
        inputElement: AXUIElement?,
        chatName: String,
        generation: UInt64,
        isTargetCurrent: @escaping () -> Bool,
        onSendResult: ((Bool) -> Void)?
    ) {
        guard let inputElement else {
            AppLog.info("Adopt send skipped: missing_input")
            onSendResult?(false)
            return
        }

        let attemptTimes: [TimeInterval] = [0.06, 0.13, 0.22, 0.34, 0.50]
        for (index, attemptTime) in attemptTimes.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + attemptTime) { [weak self] in
                guard let self, self.guardedSendGeneration == generation else { return }
                guard let pid,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    self.invalidateGuardedSends()
                    AppLog.info("Adopt send skipped: lark_not_frontmost")
                    onSendResult?(false)
                    return
                }

                var valueRef: CFTypeRef?
                let valueStatus = AXUIElementCopyAttributeValue(inputElement, kAXValueAttribute as CFString, &valueRef)
                let value = valueStatus == .success ? valueRef as? String : nil
                var placeholderRef: CFTypeRef?
                let placeholderStatus = AXUIElementCopyAttributeValue(inputElement, kAXPlaceholderValueAttribute as CFString, &placeholderRef)
                let placeholder = placeholderStatus == .success ? placeholderRef as? String : nil
                let draft = valueStatus == .success
                    ? AXTextCleaner.extractUnsentDraft(value: value, placeholder: placeholder, chatName: chatName)
                    : nil

                switch AdoptPolicy.sendGuard(draftAfterPaste: draft, pastedText: pastedText) {
                case .send:
                    self.invalidateGuardedSends()
                    guard isTargetCurrent() else {
                        AppLog.info("Adopt send skipped: target_changed")
                        onSendResult?(false)
                        return
                    }
                    self.postReturnKey()
                    onSendResult?(true)
                case .abort:
                    self.invalidateGuardedSends()
                    AppLog.info("Adopt send skipped: draft_mismatch")
                    onSendResult?(false)
                case .wait:
                    if index == attemptTimes.count - 1 {
                        AppLog.info("Adopt send skipped: paste_not_confirmed")
                        onSendResult?(false)
                    }
                }
            }
        }
    }

    private func invalidateGuardedSends() {
        guardedSendGeneration &+= 1
    }

    private func ensureInputFocused(
        larkPid: pid_t?,
        inputElement: AXUIElement?,
        inputBoxFrameCG: CGRect?,
        preserveCaret: Bool = false
    ) -> Bool {
        if let el = inputElement {
            if Self.isFocused(el) { return true }
            if AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                return true
            }
        }

        if let pid = larkPid,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isActive {
            app.activate(options: [])
        }

        // Preserve existing caret position during Tab inline continuation; never click mid-box.
        if preserveCaret {
            return true
        }

        if let frame = inputBoxFrameCG, frame.width > 20, frame.height > 10 {
            let clickPoint = CGPoint(x: frame.midX, y: frame.midY)
            postMouseClick(at: clickPoint)
        }
        return false
    }

    private func postMouseClick(at point: CGPoint) {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return
        }
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    private func postCommandKey(_ keyCode: Int) {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let key = CGKeyCode(keyCode)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
    }

    private func postReturnKey() {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let ret = CGKeyCode(kVK_Return)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: ret, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: ret, keyDown: false) {
            down.flags = []
            up.flags = []
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
    }
}
