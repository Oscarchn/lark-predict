import AppKit
import Foundation
import LarkPredictCore
import SwiftUI

private final class NonActivatingUpdatePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseUpdateHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum PostmanBearPose: String, CaseIterable {
    case peek
    case walk
    case pull
    case offer
    case happy
    case leave

    var fileName: String { "bear_\(rawValue).png" }
}

enum PostmanSpriteLoader {
    private static var cache: [PostmanBearPose: NSImage] = [:]

    static func image(for pose: PostmanBearPose) -> NSImage? {
        if let existing = cache[pose] { return existing }

        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("PostmanBear/\(pose.fileName)"))
            candidates.append(resURL.appendingPathComponent(pose.fileName))
        }
        // Development / `swift run` fallback relative to current directory or executable ancestors
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("assets/postman-bear/\(pose.fileName)"))
        if let execURL = Bundle.main.executableURL {
            var dir = execURL.deletingLastPathComponent()
            for _ in 0..<5 {
                candidates.append(dir.appendingPathComponent("assets/postman-bear/\(pose.fileName)"))
                dir.deleteLastPathComponent()
            }
        }

        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path),
               let img = NSImage(contentsOf: url) {
                cache[pose] = img
                return img
            }
        }
        return nil
    }
}

enum PostmanStagePhase: Equatable {
    case offstage
    case peeking
    case walkingOut
    case pulling
    case offered
    case unfolded
    case packing
    case leaving
}

enum UpdateInstallUIState: Equatable {
    case idle
    case updating(progress: Int, statusText: String, canCancel: Bool)
    case failed(message: String, fallbackFolder: URL?)

    var isUpdating: Bool {
        if case .updating = self { return true }
        return false
    }

    var isLockedForSwap: Bool {
        if case .updating(_, _, let canCancel) = self { return !canCancel }
        return false
    }
}

@MainActor
final class UpdatePanelViewModel: ObservableObject {
    @Published var releaseInfo: PlatformReleaseInfo?
    @Published var currentVersion: String = UpdateChecker.fallbackVersion
    @Published var isImportant: Bool = false
    @Published var allowLocalDev: Bool = false
    @Published var phase: PostmanStagePhase = .offstage
    @Published var pose: PostmanBearPose = .peek
    @Published var bearOffsetX: CGFloat = 180
    @Published var bearOpacity: Double = 0
    @Published var showShadow: Bool = false
    @Published var bearBounceY: CGFloat = 0
    @Published var bearTiltDeg: Double = 0
    @Published var letterInBag: Bool = true
    @Published var midUnfolded: Bool = false
    @Published var botUnfolded: Bool = false
    @Published var showSparkle: Bool = false
    @Published var installState: UpdateInstallUIState = .idle

    var onOpenWebFallback: ((PlatformReleaseInfo) -> Void)?
    var onRequestShutdownForSwap: (() -> Void)?
    var onSkipVersion: ((String) -> Void)?
    var onDismissLater: (() -> Void)?
    var onAnimationFinishedHide: (() -> Void)?

    private var scheduledTasks: [Task<Void, Never>] = []
    private var walkBobTask: Task<Void, Never>?
    private var idleBobTask: Task<Void, Never>?
    private var autoRetreatTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var allowAutoRetreat: Bool = true

    func cancelTimers() {
        scheduledTasks.forEach { $0.cancel() }
        scheduledTasks.removeAll()
        walkBobTask?.cancel()
        walkBobTask = nil
        idleBobTask?.cancel()
        idleBobTask = nil
        autoRetreatTask?.cancel()
        autoRetreatTask = nil
    }

    func cancelAll() {
        updateTask?.cancel()
        updateTask = nil
        cancelTimers()
    }

    private func schedule(after seconds: Double, _ work: @escaping @MainActor () -> Void) {
        let task = Task { @MainActor in
            let ns = UInt64(max(0, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            work()
        }
        scheduledTasks.append(task)
    }

    private func startWalkBob() {
        walkBobTask?.cancel()
        idleBobTask?.cancel()
        walkBobTask = Task { @MainActor [weak self] in
            var step = false
            while !Task.isCancelled {
                guard let self else { return }
                step.toggle()
                withAnimation(.easeInOut(duration: 0.155)) {
                    self.bearBounceY = step ? -7.5 : 0
                    self.bearTiltDeg = step ? 2.4 : -2.4
                }
                try? await Task.sleep(nanoseconds: 160_000_000)
            }
        }
    }

    private func stopWalkBob() {
        walkBobTask?.cancel()
        walkBobTask = nil
        withAnimation(.easeOut(duration: 0.16)) {
            bearBounceY = 0
            bearTiltDeg = 0
        }
    }

    private func startIdleBreathe(amplitude: CGFloat = -2.6, tilt: Double = 1.2) {
        idleBobTask?.cancel()
        idleBobTask = Task { @MainActor [weak self] in
            var up = false
            while !Task.isCancelled {
                guard let self else { return }
                up.toggle()
                withAnimation(.easeInOut(duration: 1.45)) {
                    self.bearBounceY = up ? amplitude : 0
                    self.bearTiltDeg = up ? tilt : -tilt * 0.6
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func resetAutoRetreatTimer() {
        autoRetreatTask?.cancel()
        guard allowAutoRetreat, !isImportant else { return }
        autoRetreatTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            guard !Task.isCancelled, let self, self.phase == .offered else { return }
            self.packAndLeave(notifyLater: true)
        }
    }

    func playDelivery(
        info: PlatformReleaseInfo,
        currentVersion: String,
        isImportant: Bool,
        allowLocalDev: Bool,
        autoRetreatWhenIgnored: Bool
    ) {
        cancelAll()
        self.releaseInfo = info
        self.currentVersion = currentVersion
        self.isImportant = isImportant
        self.allowLocalDev = allowLocalDev
        self.allowAutoRetreat = autoRetreatWhenIgnored
        self.installState = .idle

        // Reset clean offstage state
        phase = .offstage
        pose = .peek
        bearOffsetX = 176
        bearOpacity = 0
        showShadow = false
        bearBounceY = 0
        bearTiltDeg = 4
        letterInBag = true
        midUnfolded = false
        botUnfolded = false
        showSparkle = false

        // Scene 1: Peek curiously from right screen border
        schedule(after: 0.06) { [weak self] in
            guard let self else { return }
            self.phase = .peeking
            withAnimation(.spring(response: 0.50, dampingFraction: 0.78)) {
                self.bearOffsetX = 6
                self.bearOpacity = 1
                self.bearTiltDeg = -2.2
            }
        }
        schedule(after: 0.48) { [weak self] in
            guard let self, self.phase == .peeking else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                self.bearTiltDeg = 0
            }
        }

        // Scene 2: Step cleanly out from right edge with bouncy footsteps
        schedule(after: 0.96) { [weak self] in
            guard let self else { return }
            self.phase = .walkingOut
            self.pose = .walk
            self.bearOffsetX = 66
            self.showShadow = true
            self.startWalkBob()
            withAnimation(.timingCurve(0.25, 0.88, 0.36, 1.0, duration: 0.82)) {
                self.bearOffsetX = -12
            }
        }

        // Scene 3: Pause & rummage inside caramel crossbody satchel
        schedule(after: 1.84) { [weak self] in
            guard let self else { return }
            self.stopWalkBob()
            self.phase = .pulling
            self.pose = .pull
            withAnimation(.easeInOut(duration: 0.22)) {
                self.bearTiltDeg = -2.8
                self.bearBounceY = 2
            }
        }
        schedule(after: 2.18) { [weak self] in
            guard let self, self.phase == .pulling else { return }
            withAnimation(.easeInOut(duration: 0.24)) {
                self.bearTiltDeg = 1.4
                self.bearBounceY = -3.5
            }
        }
        schedule(after: 2.48) { [weak self] in
            guard let self, self.phase == .pulling else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                self.bearTiltDeg = 0
                self.bearBounceY = 0
            }
        }

        // Scene 4: Offer folded letter with both paws -> Folded strip emerges beside paws
        schedule(after: 2.70) { [weak self] in
            guard let self else { return }
            self.phase = .offered
            self.pose = .offer
            self.showSparkle = true
            withAnimation(.spring(response: 0.46, dampingFraction: 0.78)) {
                self.bearOffsetX = -10
                self.letterInBag = false
            }
            self.startIdleBreathe(amplitude: -2.4, tilt: 0.8)
            self.resetAutoRetreatTimer()
        }
        schedule(after: 3.30) { [weak self] in
            self?.showSparkle = false
        }
    }

    func toggleUnfold() {
        guard !installState.isUpdating else { return }
        if phase == .offered {
            unfoldLetter()
        } else if phase == .unfolded {
            collapseToOffer()
        }
    }

    func unfoldLetter() {
        guard phase == .offered else { return }
        autoRetreatTask?.cancel()
        idleBobTask?.cancel()
        phase = .unfolded
        pose = .happy

        // Joyful little hop on bear
        withAnimation(.spring(response: 0.26, dampingFraction: 0.56)) {
            bearOffsetX = -6
            bearBounceY = -12
            bearTiltDeg = -3
        }
        schedule(after: 0.24) { [weak self] in
            guard let self, self.phase == .unfolded else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                self.bearBounceY = 0
                self.bearTiltDeg = 0
            }
            self.startIdleBreathe(amplitude: -3.0, tilt: 1.6)
        }

        // Cascading 3-panel Letter Z-Fold unfold!
        withAnimation(.timingCurve(0.18, 0.94, 0.28, 1.03, duration: 0.50)) {
            midUnfolded = true
        }
        schedule(after: 0.14) { [weak self] in
            guard let self, self.phase == .unfolded else { return }
            withAnimation(.timingCurve(0.16, 0.95, 0.30, 1.04, duration: 0.52)) {
                self.botUnfolded = true
            }
        }
    }

    func collapseToOffer() {
        guard phase == .unfolded else { return }
        idleBobTask?.cancel()
        phase = .offered
        pose = .offer

        withAnimation(.easeInOut(duration: 0.32)) {
            botUnfolded = false
        }
        schedule(after: 0.11) { [weak self] in
            guard let self else { return }
            withAnimation(.easeInOut(duration: 0.36)) {
                self.midUnfolded = false
            }
        }
        schedule(after: 0.30) { [weak self] in
            guard let self, self.phase == .offered else { return }
            self.startIdleBreathe(amplitude: -2.4, tilt: 0.8)
        }
    }

    func packAndLeave(notifyLater: Bool = false, skipVersion: String? = nil) {
        guard !installState.isLockedForSwap else { return }
        guard phase != .offstage, phase != .packing, phase != .leaving else { return }
        let wasOpen = (phase == .unfolded)
        cancelAll()
        installState = .idle
        phase = .packing

        if let skipVersion {
            onSkipVersion?(skipVersion)
        } else if notifyLater {
            onDismissLater?()
        }

        // Step A: Fold Z-Fold back up cleanly if currently open
        if wasOpen {
            withAnimation(.easeInOut(duration: 0.26)) {
                botUnfolded = false
            }
            schedule(after: 0.10) { [weak self] in
                withAnimation(.easeInOut(duration: 0.30)) {
                    self?.midUnfolded = false
                }
            }
        }

        let packDelay = wasOpen ? 0.42 : 0.05
        // Step B: Tuck folded strip back into Bear's satchel ('pull' pose)
        schedule(after: packDelay) { [weak self] in
            guard let self else { return }
            self.pose = .pull
            withAnimation(.easeIn(duration: 0.28)) {
                self.letterInBag = true
                self.bearTiltDeg = -2.5
                self.bearBounceY = 2
            }
        }
        schedule(after: packDelay + 0.32) { [weak self] in
            withAnimation(.easeOut(duration: 0.18)) {
                self?.bearTiltDeg = 0
                self?.bearBounceY = 0
            }
        }

        // Step C: Turn to 'leave' pose waving goodbye and walk off right screen edge
        let leaveDelay = packDelay + 0.62
        schedule(after: leaveDelay) { [weak self] in
            guard let self else { return }
            self.phase = .leaving
            self.pose = .leave
            self.startWalkBob()
            withAnimation(.timingCurve(0.4, 0.0, 0.72, 0.25, duration: 0.82)) {
                self.bearOffsetX = 196
                self.bearOpacity = 0
            }
        }
        schedule(after: leaveDelay + 0.86) { [weak self] in
            guard let self else { return }
            self.cancelTimers()
            self.phase = .offstage
            self.onAnimationFinishedHide?()
        }
    }

    func startInAppUpdate() {
        guard let info = releaseInfo else { return }
        guard !installState.isUpdating else { return }

        guard info.canAutoUpdate(allowLocalDev: allowLocalDev) else {
            openWebFallback()
            return
        }

        autoRetreatTask?.cancel()
        installState = .updating(progress: 5, statusText: "正在下载新版本…", canCancel: true)

        withAnimation(.spring(response: 0.24, dampingFraction: 0.56)) {
            bearBounceY = -10
        }
        schedule(after: 0.24) { [weak self] in
            withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                self?.bearBounceY = 0
            }
        }

        let curVer = currentVersion
        let allowLocal = allowLocalDev

        updateTask?.cancel()
        updateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let zipURL = try await MacAppUpdater.downloadAndVerifyZip(
                    info: info,
                    currentVersion: curVer,
                    allowLocalDev: allowLocal,
                    onProgress: { [weak self] pct, label in
                        Task { @MainActor [weak self] in
                            guard let self, self.installState.isUpdating else { return }
                            self.installState = .updating(progress: pct, statusText: label, canCancel: pct < 86)
                        }
                    }
                )

                try Task.checkCancellation()
                self.installState = .updating(progress: 90, statusText: "正在解压并验证新版本…", canCancel: false)

                let stageProgress: @Sendable (Int, String) -> Void = { [weak self] pct, label in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.installState = .updating(progress: pct, statusText: label, canCancel: false)
                    }
                }
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try MacAppUpdater.stageAndLaunchUpdater(
                        zipURL: zipURL,
                        version: info.version,
                        onProgress: stageProgress
                    )
                }.value

                if outcome.launchedHotSwap {
                    self.installState = .updating(progress: 100, statusText: outcome.friendlyMessage, canCancel: false)
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    self.onRequestShutdownForSwap?()
                } else {
                    let folderURL = outcome.fallbackFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    self.installState = .failed(message: outcome.friendlyMessage, fallbackFolder: folderURL)
                }
            } catch is CancellationError {
                self.installState = .idle
            } catch {
                if CancellationCheck.isCancelled(error) {
                    self.installState = .idle
                } else {
                    let msg = (error as? LocalizedError)?.errorDescription ?? "更新过程中遇到一点问题，请再试一次。"
                    self.installState = .failed(message: msg, fallbackFolder: nil)
                }
            }
        }
    }

    func cancelDownload() {
        guard case .updating(_, _, let canCancel) = installState, canCancel else { return }
        updateTask?.cancel()
        updateTask = nil
        installState = .idle
    }

    func openFallbackFolder(_ folderURL: URL) {
        let appURL = folderURL.appendingPathComponent("LarkPredict.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        } else {
            NSWorkspace.shared.open(folderURL)
        }
    }

    func openWebFallback() {
        guard let info = releaseInfo else { return }
        onOpenWebFallback?(info)
    }
}

private struct PostmanUpdateStageView: View {
    @ObservedObject var vm: UpdatePanelViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    private var paperBg: Color {
        isDark
            ? Color(red: 0.15, green: 0.16, blue: 0.20, opacity: 0.96)
            : Color(red: 0.99, green: 0.992, blue: 1.0, opacity: 0.96)
    }
    private var paperBack: Color {
        isDark
            ? Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.98)
            : Color(red: 0.92, green: 0.94, blue: 0.97, opacity: 0.98)
    }
    private var inkPrimary: Color {
        isDark ? Color(red: 0.96, green: 0.96, blue: 0.97) : Color(red: 0.11, green: 0.11, blue: 0.12)
    }
    private var inkSecondary: Color {
        isDark ? Color(red: 0.82, green: 0.82, blue: 0.85) : Color(red: 0.23, green: 0.23, blue: 0.25)
    }
    private var inkMuted: Color {
        isDark ? Color(red: 0.60, green: 0.61, blue: 0.65) : Color(red: 0.43, green: 0.43, blue: 0.46)
    }
    private var borderStroke: Color {
        isDark ? Color.white.opacity(0.16) : Color(red: 0.08, green: 0.11, blue: 0.17, opacity: 0.15)
    }
    private var hairlineStroke: Color {
        isDark ? Color.white.opacity(0.11) : Color(red: 0.08, green: 0.11, blue: 0.17, opacity: 0.10)
    }
    private var sandBg: Color {
        isDark ? Color.white.opacity(0.065) : Color(red: 0.0, green: 0.48, blue: 1.0, opacity: 0.065)
    }
    private var accentColor: Color {
        isDark ? Color(red: 0.04, green: 0.52, blue: 1.0) : Color(red: 0.0, green: 0.48, blue: 1.0)
    }
    private var greenBadge: Color {
        isDark ? Color(red: 0.20, green: 0.84, blue: 0.29) : Color(red: 0.14, green: 0.54, blue: 0.24)
    }

    private var dangerColor: Color {
        isDark ? Color(red: 1.0, green: 0.41, blue: 0.38) : Color(red: 0.80, green: 0.16, blue: 0.16)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear

            // Actor 2: 3-Panel Letter Z-Fold emerging beside Bear's outstretched paws
            if let info = vm.releaseInfo {
                letterZFold(info: info)
                    .frame(width: 358)
                    .padding(.top, 56)
                    .padding(.trailing, 156)
                    .scaleEffect(vm.letterInBag ? 0.26 : 1.0, anchor: .trailing)
                    .offset(x: vm.letterInBag ? 62 : 0, y: vm.letterInBag ? 10 : 0)
                    .rotationEffect(.degrees(vm.letterInBag ? 6 : 0))
                    .opacity(vm.letterInBag ? 0 : 1)
                    .allowsHitTesting(!vm.letterInBag)
            }

            // Actor 1: Full-Body Postman Bear (6 transparent poses, silent mime!)
            bearActorView
                .frame(width: 164, height: 164)
                .padding(.top, 6)
                .offset(x: vm.bearOffsetX)
                .opacity(vm.bearOpacity)
                .onTapGesture {
                    vm.toggleUnfold()
                }
        }
        .frame(width: 536, height: 438, alignment: .topTrailing)
    }

    private var bearActorView: some View {
        ZStack(alignment: .bottom) {
            if vm.showShadow {
                Ellipse()
                    .fill(Color.black.opacity(isDark ? 0.42 : 0.16))
                    .frame(width: 78, height: 10)
                    .blur(radius: 4)
                    .offset(y: -4)
            }

            ZStack {
                ForEach(PostmanBearPose.allCases, id: \.self) { p in
                    if let nsImg = PostmanSpriteLoader.image(for: p) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .opacity(vm.pose == p ? 1 : 0)
                            .animation(.easeInOut(duration: 0.11), value: vm.pose)
                    }
                }
            }
            .frame(width: 164, height: 164)
            .shadow(color: Color.black.opacity(isDark ? 0.42 : 0.14), radius: isDark ? 10 : 6, y: 4)
            .offset(y: vm.bearBounceY)
            .rotationEffect(.degrees(vm.bearTiltDeg), anchor: .bottom)

            if vm.showSparkle {
                Image(systemName: "sparkle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 0.40, green: 0.55, blue: 0.69))
                    .offset(x: -66, y: -56)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    @ViewBuilder
    private func letterZFold(info: PlatformReleaseInfo) -> some View {
        let isOpen = (vm.phase == .unfolded)
        VStack(spacing: 0) {
            // Segment 1: Compact Folded Header Strip -> Top Segment
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(greenBadge.opacity(0.14))
                        .overlay(Circle().stroke(greenBadge, lineWidth: 1))
                        .frame(width: 24, height: 24)
                    Image(systemName: "envelope")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(greenBadge)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(vm.isImportant ? "有重要新版本" : "发现新版本")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(inkPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text("v\(info.version)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(greenBadge)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(greenBadge.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(isOpen ? "来自 LarkPredict 的更新短笺" : "LarkPredict 有新版 · 点我拆开")
                        .font(.system(size: 11.5))
                        .foregroundStyle(inkMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !vm.installState.isUpdating {
                    Button {
                        vm.toggleUnfold()
                    } label: {
                        Text(isOpen ? "收起 ▴" : "拆信看看 ▾")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isOpen ? inkPrimary : Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(isOpen ? sandBg : accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if !vm.installState.isLockedForSwap {
                    Button {
                        vm.packAndLeave(notifyLater: true)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(inkMuted)
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("稍后再说")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(paperBg)
            .overlay(alignment: .bottom) {
                if vm.midUnfolded {
                    Rectangle()
                        .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(hairlineStroke)
                        .frame(height: 1)
                }
            }
            .clipShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 15,
                    bottomLeadingRadius: vm.midUnfolded ? 0 : 15,
                    bottomTrailingRadius: vm.midUnfolded ? 0 : 15,
                    topTrailingRadius: 15
                )
            )
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: 15,
                    bottomLeadingRadius: vm.midUnfolded ? 0 : 15,
                    bottomTrailingRadius: vm.midUnfolded ? 0 : 15,
                    topTrailingRadius: 15
                )
                .stroke(borderStroke, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.14), radius: vm.midUnfolded ? 8 : 16, y: 6)
            .contentShape(Rectangle())
            .onTapGesture {
                vm.toggleUnfold()
            }

            // Segment 2: Middle Z-Fold Flap (Release Notes / Progress / Error)
            if vm.midUnfolded || vm.phase == .unfolded || vm.phase == .packing {
                VStack(alignment: .leading, spacing: 8) {
                    switch vm.installState {
                    case .idle:
                        HStack {
                            Text("这次更新了什么")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(inkSecondary)
                            Spacer()
                            let sizeText: String = {
                                guard let bytes = info.sizeBytes, bytes > 0 else { return "" }
                                let mb = max(0.1, Double(bytes) / (1024.0 * 1024.0))
                                return String(format: " · 约 %.1f MB", mb)
                            }()
                            Text("当前 v\(vm.currentVersion) → 新版 v\(info.version)\(sizeText)")
                                .font(.system(size: 11))
                                .foregroundStyle(inkMuted)
                        }

                        let displayNotes = info.notes.isEmpty
                            ? ["优化了整体使用体验和稳定性"]
                            : Array(info.notes.prefix(4))
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(displayNotes.enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("•")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(inkMuted)
                                    Text(line)
                                        .font(.system(size: 12))
                                        .foregroundStyle(inkPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                    case .updating(let progress, let statusText, _):
                        HStack {
                            Text(statusText)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(inkPrimary)
                            Spacer()
                            Text("\(max(0, min(100, progress)))%")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(greenBadge)
                        }

                        GeometryReader { geo in
                            let clamped = CGFloat(max(0, min(100, progress))) / 100.0
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(sandBg)
                                    .frame(height: 8)
                                Capsule()
                                    .fill(greenBadge)
                                    .frame(width: max(8, geo.size.width * clamped), height: 8)
                                    .animation(.easeOut(duration: 0.2), value: progress)
                            }
                        }
                        .frame(height: 8)
                        .padding(.vertical, 2)

                        Text("完成后会自动重新打开，原有设置、白名单和历史习惯都会完整保留。")
                            .font(.system(size: 11))
                            .foregroundStyle(inkMuted)
                            .fixedSize(horizontal: false, vertical: true)

                    case .failed(let message, _):
                        Text("更新遇到一点问题")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(dangerColor)
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(vm.midUnfolded ? paperBg : paperBack)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.black.opacity(vm.midUnfolded ? 0.0 : (isDark ? 0.45 : 0.16)), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 28)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(hairlineStroke)
                        .frame(height: 1)
                }
                .overlay(
                    HStack {
                        Rectangle().fill(borderStroke).frame(width: 1)
                        Spacer()
                        Rectangle().fill(borderStroke).frame(width: 1)
                    }
                )
                .rotation3DEffect(
                    .degrees(vm.midUnfolded ? 0 : -88),
                    axis: (x: 1, y: 0, z: 0),
                    anchor: .top,
                    perspective: 0.48
                )
                .opacity(vm.midUnfolded ? 1 : 0)
                .allowsHitTesting(vm.midUnfolded)
            }

            // Segment 3: Bottom Z-Fold Flap (Reassurance + Clean Action Buttons)
            if vm.botUnfolded || vm.phase == .unfolded || vm.phase == .packing {
                VStack(alignment: .leading, spacing: 10) {
                    if case .idle = vm.installState {
                        HStack(spacing: 8) {
                            Text("更新后，你的设置、白名单和历史习惯都会完整保留。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(sandBg, in: RoundedRectangle(cornerRadius: 8))

                        Divider().overlay(hairlineStroke)
                    }

                    switch vm.installState {
                    case .idle:
                        HStack(spacing: 8) {
                            if !vm.isImportant {
                                Button {
                                    vm.packAndLeave(skipVersion: info.version)
                                } label: {
                                    Text("跳过这个版本")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(inkMuted)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 5)
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            Button {
                                vm.packAndLeave(notifyLater: true)
                            } label: {
                                Text("稍后再说")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(inkPrimary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(paperBg, in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderStroke, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Button {
                                vm.startInAppUpdate()
                            } label: {
                                Text(info.canAutoUpdate(allowLocalDev: vm.allowLocalDev) ? "立即更新" : "去网页下载")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(accentColor, in: RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                        }

                    case .updating(_, _, let canCancel):
                        HStack(spacing: 8) {
                            Text(canCancel ? "正在自动下载，请稍候…" : "正在替换旧版本，马上重启…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(inkMuted)
                            Spacer()
                            if canCancel {
                                Button {
                                    vm.cancelDownload()
                                } label: {
                                    Text("取消")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(inkPrimary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 5)
                                        .background(paperBg, in: RoundedRectangle(cornerRadius: 7))
                                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderStroke, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .failed(_, let fallbackFolder):
                        HStack(spacing: 8) {
                            if fallbackFolder == nil, info.preferredWebURLString != nil {
                                Button {
                                    vm.openWebFallback()
                                } label: {
                                    Text("去网页下载")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(inkMuted)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 5)
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            Button {
                                vm.packAndLeave(notifyLater: true)
                            } label: {
                                Text("稍后再说")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(inkPrimary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(paperBg, in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderStroke, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            if let fallbackFolder {
                                Button {
                                    vm.openFallbackFolder(fallbackFolder)
                                } label: {
                                    Text("打开新版文件夹")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 6)
                                        .background(accentColor, in: RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    vm.startInAppUpdate()
                                } label: {
                                    Text("再试一次")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 6)
                                        .background(accentColor, in: RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(vm.botUnfolded ? paperBg : paperBack)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.black.opacity(vm.botUnfolded ? 0.0 : (isDark ? 0.45 : 0.16)), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 24)
                    .allowsHitTesting(false)
                }
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 15,
                        bottomTrailingRadius: 15,
                        topTrailingRadius: 0
                    )
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 15,
                        bottomTrailingRadius: 15,
                        topTrailingRadius: 0
                    )
                    .stroke(borderStroke, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(isDark ? 0.48 : 0.18), radius: 22, y: 12)
                .rotation3DEffect(
                    .degrees(vm.botUnfolded ? 0 : 88),
                    axis: (x: 1, y: 0, z: 0),
                    anchor: .top,
                    perspective: 0.48
                )
                .opacity(vm.botUnfolded ? 1 : 0)
                .allowsHitTesting(vm.botUnfolded)
            }
        }
    }
}

@MainActor
final class UpdatePanelController {
    var onOpenWebFallback: ((PlatformReleaseInfo) -> Void)? {
        didSet { viewModel.onOpenWebFallback = onOpenWebFallback }
    }
    var onRequestShutdownForSwap: (() -> Void)? {
        didSet { viewModel.onRequestShutdownForSwap = onRequestShutdownForSwap }
    }
    var onSkipVersion: ((String) -> Void)? {
        didSet { viewModel.onSkipVersion = onSkipVersion }
    }
    var onDismissLater: (() -> Void)? {
        didSet { viewModel.onDismissLater = onDismissLater }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    private let viewModel = UpdatePanelViewModel()
    private var panel: NonActivatingUpdatePanel?
    private var hostingView: FirstMouseUpdateHostingView<PostmanUpdateStageView>?

    init() {
        viewModel.onAnimationFinishedHide = { [weak self] in
            self?.panel?.orderOut(nil)
        }
    }

    func present(
        info: PlatformReleaseInfo,
        currentVersion: String,
        isImportant: Bool,
        allowLocalDev: Bool = false,
        autoRetreatWhenIgnored: Bool
    ) {
        ensurePanel()
        positionTopRight()
        panel?.orderFrontRegardless()
        viewModel.playDelivery(
            info: info,
            currentVersion: currentVersion,
            isImportant: isImportant,
            allowLocalDev: allowLocalDev,
            autoRetreatWhenIgnored: autoRetreatWhenIgnored
        )
    }

    func hideImmediately() {
        viewModel.cancelAll()
        viewModel.phase = .offstage
        panel?.orderOut(nil)
    }

    private func ensurePanel() {
        if panel != nil { return }
        let stageWidth: CGFloat = 536
        let stageHeight: CGFloat = 438
        let p = NonActivatingUpdatePanel(
            contentRect: NSRect(x: 0, y: 0, width: stageWidth, height: stageHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let hv = FirstMouseUpdateHostingView(rootView: PostmanUpdateStageView(vm: viewModel))
        hv.frame = NSRect(x: 0, y: 0, width: stageWidth, height: stageHeight)
        p.contentView = hv

        panel = p
        hostingView = hv
    }

    private func positionTopRight() {
        guard let panel else { return }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let width: CGFloat = 536
        let height: CGFloat = 438
        let x = visible.maxX - width
        let y = visible.maxY - height - 4
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}
