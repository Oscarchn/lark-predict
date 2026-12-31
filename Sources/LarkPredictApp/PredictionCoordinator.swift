import AppKit
import Foundation
import LarkPredictCore

extension Notification.Name {
    static let larkPredictStateDidChange = Notification.Name("com.oscarchn.lark-predict.StateDidChange")
    static let larkPredictSelectSettingsTab = Notification.Name("com.oscarchn.lark-predict.SelectSettingsTab")
}

struct AppStatusSnapshot: Codable, Sendable {
    let running: Bool
    let enabled: Bool
    let mockMode: Bool
    let mainProvider: String
    let model: String
    let continuationModel: String
    let decisionModel: String
    let decisionFastReactionsEnabled: Bool
    let decisionSemanticGradingEnabled: Bool
    let accessibilityTrusted: Bool
    let screenRecordingTrusted: Bool
    let eventTapActive: Bool
    let keychainReady: Bool
    let openRouterKeychainReady: Bool
    let openRouterBaseURL: String
    let openRouterReasoningEffort: String
    let larkFrontmost: Bool
    let currentChatName: String
    let lastLatencyMs: Int?
    let lastStageTimings: PredictionStageTimings?
    let cacheCount: Int
    let visualFallbackEnabled: Bool
    let typingContinuationEnabled: Bool
    let shiftClickSendEnabled: Bool
    let adoptAction: String
    let whitelistOnly: Bool
    let allowedChats: [String]
    let currentChatAllowed: Bool
    let lastObservedChatName: String
    let lastContextSource: String
    let overlayVisible: Bool
    let overlayState: String
    let activePolicyVersion: Int
    let shortReplyHitRate: Double
    let longFormRatio: Double
    let reconciledSamples: Int
    let newSamplesSinceEvolution: Int
    let pendingProposalCount: Int
    let isEvolutionRunning: Bool
}

/// Coordinates AX monitoring, context retrieval, Gemini prediction, caching, visual fallback, telemetry, and policy evolution.
@MainActor
final class PredictionCoordinator {
    var onStateChanged: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenEvolutionCenter: (() -> Void)?

    private(set) var config: LarkPredictConfig
    let axMonitor: LarkAXMonitor
    let overlay: OverlayPanelController
    let paster: ClipboardPaster
    let hotkeys: HotkeyManager
    let keychain: KeychainClient
    let gemini: GeminiClient
    let openRouter: OpenRouterClient
    let contextProvider: ContextProvider
    let cache: PredictionCache
    let screenCapture: ScreenCaptureFallback
    let continuationEngine: TypingContinuationEngine
    let policyStore: PolicyStore
    let telemetryStore: TelemetryStore

    private(set) var activePolicy: StrategyPolicy
    private(set) var telemetrySummary: TelemetrySummary = .empty
    private(set) var evolutionRuns: [StoredEvolutionRun] = []
    private(set) var policyHistory: [PolicyHistoryEntry] = []
    private(set) var isEvolutionRunning: Bool = false
    private(set) var lastEvolutionError: String?
    private var cachedKeychainReady: Bool = false
    private var cachedOpenRouterKeychainReady: Bool = false

    private(set) var lastObservedChatName: String = ""
    private(set) var recentChatNames: [String] = []
    private var currentChatAllowedState: Bool = false

    private var currentSnapshot: AXChatSnapshot?
    private var conversation = ConversationTracker()
    private var currentResolvedContext: ResolvedChatContext? {
        didSet { resolvedContextEpoch = conversation.epoch }
    }
    private var resolvedContextEpoch: UInt64 = 0
    private var currentSuggestions: [ReplySuggestion] = [] {
        didSet { suggestionsEpoch = conversation.epoch }
    }
    private var suggestionsEpoch: UInt64 = 0
    private var currentReactions: [ReactionSuggestion] = []
    private var currentReactionTargetMessageId: String = ""
    private var currentContinuation: String?
    /// The draft and conversation `currentContinuation` continues.
    private var continuationOrigin: (epoch: UInt64, draft: String) = (0, "")
    /// The keyword draft being turned into a sentence. `sentence` is nil while the model works and for notes.
    private var draftRewrite: (epoch: UInt64, draft: String, sentence: String?)?
    private var draftRewriteTask: Task<Void, Never>?
    private var activeShownEventId: String?
    private struct ShownPills {
        let displayState: OverlayDisplayState
        let suggestions: [ReplySuggestion]
        let reactions: [ReactionSuggestion]
        let reactionTargetMessageId: String
        let eventId: String?
        let impression: (key: ImpressionGate.Key, chatId: String, policy: EffectiveChatPolicy)?
    }
    private var parkedPills: ParkedPills<ShownPills>?
    private var pendingUndoReaction: (eventId: String?, messageId: String, reactionId: String, emojiType: String)?
    private var lastPredictionAtByChat: [String: Date] = [:]
    private var lastLatencyMs: Int?
    private var lastStageTimings: PredictionStageTimings?
    private var lastContextSource: String = ""
    private var cachedOwnerProfile = OwnerProfile()
    private var draftAdoptionTracker = DraftAdoptionTracker()
    private var recentSelfSendGuard = RecentSelfSendGuard()
    private var lastTriggeredFingerprint: String = ""
    private var activeChatNameForTrigger: String = ""
    private var activeTriggerWasThread: Bool = false
    private var lastThreadVisibleMessages: [String] = []
    private var selfMessageGate = SelfMessageGate()
    private var predictionGeneration: UInt64 = 0
    private var impressions = ImpressionGate()
    private var quietTracker = ChatQuietTracker()
    private var activeImpression: (key: ImpressionGate.Key, chatId: String, policy: EffectiveChatPolicy)?
    private var debounceTask: Task<Void, Never>?
    private var predictionTask: Task<Void, Never>?
    private var fastReactionTask: Task<Void, Never>?
    private var dualTrackState = DualTrackOverlayState()
    private var dualTrackImpressionNotedGen: UInt64 = 0
    private var fastReactionContext: (
        chatId: String,
        chatName: String,
        chatType: String,
        lastMessageId: String,
        incomingText: String,
        policyVersion: Int,
        latencyMs: Int,
        modelName: String,
        threadId: String?,
        contextMs: Int?,
        visualMs: Int?
    )?
    private var reactionFeedbackTask: Task<Void, Never>?
    private var reconcileLoopTask: Task<Void, Never>?

    init(config: LarkPredictConfig = ConfigStore.load(), policyStore: PolicyStore = PolicyStore(),
         telemetryStore: TelemetryStore = TelemetryStore()) {
        self.config = config
        self.axMonitor = LarkAXMonitor(larkBundleIds: config.larkBundleIds)
        self.overlay = OverlayPanelController()
        self.paster = ClipboardPaster()
        self.hotkeys = HotkeyManager()
        self.keychain = KeychainClient()
        self.gemini = GeminiClient()
        self.openRouter = OpenRouterClient()
        self.contextProvider = ContextProvider(config: config)
        self.cache = PredictionCache(capacity: 64, ttlSeconds: 1800)
        self.screenCapture = ScreenCaptureFallback()
        self.continuationEngine = TypingContinuationEngine()
        self.policyStore = policyStore
        self.telemetryStore = telemetryStore
        self.activePolicy = self.policyStore.load()

        wireCallbacks()
        overlay.updateSendsOnClick(config.adoptAction == .send)
        refreshEvolutionState()
    }

    var isKeychainReady: Bool {
        cachedKeychainReady
    }

    var isOpenRouterKeychainReady: Bool {
        cachedOpenRouterKeychainReady
    }

    func warmKeychainStatusAsync() {
        let geminiService = config.keychainService
        let geminiAccount = config.keychainAccount
        let openRouterService = config.openRouterKeychainService
        let openRouterAccount = config.openRouterKeychainAccount
        let client = keychain
        Task { [weak self] in
            let (geminiOk, openRouterOk) = await Task.detached(priority: .utility) {
                let g = (try? client.loadSecret(service: geminiService, account: geminiAccount)) != nil
                let o = (try? client.loadSecret(service: openRouterService, account: openRouterAccount)) != nil
                return (g, o)
            }.value
            guard let self else { return }
            let changed = (self.cachedKeychainReady != geminiOk) || (self.cachedOpenRouterKeychainReady != openRouterOk)
            self.cachedKeychainReady = geminiOk
            self.cachedOpenRouterKeychainReady = openRouterOk
            if changed {
                self.notifyStateChanged()
            }
        }
    }

    func saveOpenRouterAPIKey(_ rawKey: String, switchToMuseEmber: Bool) -> Result<Void, Error> {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try keychain.saveSecret(
                trimmed,
                service: config.openRouterKeychainService,
                account: config.openRouterKeychainAccount
            )
            cachedOpenRouterKeychainReady = true
            AppLog.info("OpenRouter API key saved to Keychain service=\(config.openRouterKeychainService)")
            if switchToMuseEmber {
                updateConfig {
                    $0.model = LarkPredictConfig.openRouterMuseEmberFreeModel
                }
                cache.clear()
            } else {
                notifyStateChanged()
            }
            return .success(())
        } catch {
            AppLog.error("Failed to save OpenRouter API key to Keychain: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    func deleteOpenRouterAPIKey() -> Result<Void, Error> {
        do {
            try keychain.deleteSecret(
                service: config.openRouterKeychainService,
                account: config.openRouterKeychainAccount
            )
            cachedOpenRouterKeychainReady = false
            AppLog.info("OpenRouter API key removed from Keychain service=\(config.openRouterKeychainService)")
            notifyStateChanged()
            return .success(())
        } catch {
            AppLog.error("Failed to delete OpenRouter API key from Keychain: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    func testOpenRouterConnection(overrideKey: String? = nil) async -> OpenRouterConnectionTestResult {
        let candidateKey: String
        if let overrideKey, !overrideKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidateKey = overrideKey.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let service = config.openRouterKeychainService
            let account = config.openRouterKeychainAccount
            let client = keychain
            let loaded = await Task.detached(priority: .userInitiated) {
                try? client.loadSecret(service: service, account: account)
            }.value
            guard let loaded, !loaded.isEmpty else {
                cachedOpenRouterKeychainReady = false
                notifyStateChanged()
                return OpenRouterConnectionTestResult(
                    ok: false,
                    elapsedMs: 0,
                    httpStatus: 0,
                    message: "Keychain 中未找到 OpenRouter API Key，请先粘贴并存入"
                )
            }
            cachedOpenRouterKeychainReady = true
            candidateKey = loaded
        }

        let targetModel = config.mainModelProvider == .openRouter
            ? config.normalizedOpenRouterModelId
            : LarkPredictConfig.openRouterMuseEmberFreeModel
        return await openRouter.testConnection(
            apiKey: candidateKey,
            baseURL: config.openRouterBaseURL,
            model: targetModel
        )
    }

    func start() {
        axMonitor.start()
        hotkeys.startIfTrusted()
        syncHotkeyState()
        startReconcileLoop()
        warmKeychainStatusAsync()
        let warmChats = config.allowedChats
        Task { [weak self] in
            guard let self else { return }
            self.cachedOwnerProfile = await self.contextProvider.currentOwnerProfile()
            await self.contextProvider.warmChatIdCache(for: warmChats)
        }
        AppLog.info("LarkPredict coordinator started model=\(config.model) policy=v\(activePolicy.version) mockMode=\(config.mockMode)")
    }

    func stop() {
        cancelDebounce()
        predictionTask?.cancel()
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        fastReactionContext = nil
        reconcileLoopTask?.cancel()
        continuationEngine.cancel()
        axMonitor.stop()
        hotkeys.stop()
        overlay.hide()
    }

    private func notifyStateChanged() {
        onStateChanged?()
        NotificationCenter.default.post(name: .larkPredictStateDidChange, object: nil)
    }

    func updateConfig(_ mutate: (inout LarkPredictConfig) -> Void) {
        let oldAllowed = config.allowedChats
        var next = config
        mutate(&next)
        config = next
        ConfigStore.save(next)
        axMonitor.updateBundleIds(next.larkBundleIds)
        overlay.updateVerticalOffset(CGFloat(next.overlayVerticalOffset))
        overlay.updateSendsOnClick(next.adoptAction == .send)
        Task { [weak self] in
            guard let self else { return }
            await self.contextProvider.updateConfig(next)
            if next.allowedChats != oldAllowed {
                await self.contextProvider.warmChatIdCache(for: next.allowedChats)
            }
        }
        if !next.enabled {
            cancelAllAndHide()
        } else {
            Task { [weak self] in
                await self?.refreshCurrentChatAllowedState()
            }
        }
        syncHotkeyState()
        warmKeychainStatusAsync()
        notifyStateChanged()
    }

    func reloadConfigFromDisk() {
        let loaded = ConfigStore.load()
        config = loaded
        keychain.clearCache()
        axMonitor.updateBundleIds(loaded.larkBundleIds)
        overlay.updateVerticalOffset(CGFloat(loaded.overlayVerticalOffset))
        overlay.updateSendsOnClick(loaded.adoptAction == .send)
        Task { [weak self] in
            guard let self else { return }
            await self.contextProvider.updateConfig(loaded)
            await self.refreshCurrentChatAllowedState()
            await self.contextProvider.warmChatIdCache(for: loaded.allowedChats)
        }
        syncHotkeyState()
        warmKeychainStatusAsync()
        notifyStateChanged()
    }

    func isChatNameWhitelisted(_ chatName: String) -> Bool {
        let trimmed = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return ContextProvider.isChatAllowed(
            chatId: "",
            chatName: trimmed,
            whitelistOnly: true,
            allowedChats: config.allowedChats,
            mutedChats: []
        )
    }

    func addToWhitelist(_ entry: String) {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !config.allowedChats.contains(trimmed) {
            updateConfig {
                $0.allowedChats.append(trimmed)
            }
        }
        lastTriggeredFingerprint = ""
        if let snap = currentSnapshot, axMonitor.isLarkFrontmost, config.enabled {
            handleChatSnapshot(snap)
        }
    }

    func removeFromWhitelist(_ entry: String) {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()
        updateConfig { cfg in
            cfg.allowedChats.removeAll { item in
                let i = item.trimmingCharacters(in: .whitespacesAndNewlines)
                return i == trimmed || (!i.isEmpty && lower.contains(i.lowercased()))
            }
        }
        Task { [weak self] in
            await self?.refreshCurrentChatAllowedState()
        }
    }

    @discardableResult
    func addCurrentChatToWhitelist() -> String? {
        let target = activeOrLastChatName
        guard !target.isEmpty else { return nil }
        addToWhitelist(target)
        return target
    }

    @discardableResult
    func removeCurrentChatFromWhitelist() -> String? {
        let target = activeOrLastChatName
        guard !target.isEmpty else { return nil }
        removeFromWhitelist(target)
        return target
    }

    func toggleCurrentChatWhitelist() {
        let target = activeOrLastChatName
        guard !target.isEmpty else { return }
        if isChatNameWhitelisted(target) {
            removeFromWhitelist(target)
        } else {
            addToWhitelist(target)
        }
    }

    private var activeOrLastChatName: String {
        if let snap = currentSnapshot {
            let parent = snap.parentChatName.trimmingCharacters(in: .whitespacesAndNewlines)
            if snap.isThread {
                if !parent.isEmpty { return parent }
                let resolvedParent = visibleChatContext?.parentChatName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !resolvedParent.isEmpty { return resolvedParent }
            }
            let active = snap.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !active.isEmpty { return active }
        }
        return lastObservedChatName
    }

    private func isSnapshotPreAllowed(_ snapshot: AXChatSnapshot) -> (allowed: Bool, deferToPostResolve: Bool) {
        let trimmedChat = snapshot.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !snapshot.isThread && !AXTextCleaner.isThreadHeaderTitle(trimmedChat) {
            let ok = ContextProvider.isChatAllowed(
                chatId: "",
                chatName: trimmedChat,
                whitelistOnly: config.whitelistOnly,
                allowedChats: config.allowedChats,
                mutedChats: config.mutedChats
            )
            return (ok, false)
        }

        let parentName = snapshot.parentChatName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !parentName.isEmpty {
            if ContextProvider.isMuted(chatId: "", chatName: parentName, mutedChats: config.mutedChats) {
                return (false, false)
            }
            if ContextProvider.isChatAllowed(
                chatId: "",
                chatName: parentName,
                whitelistOnly: config.whitelistOnly,
                allowedChats: config.allowedChats,
                mutedChats: config.mutedChats
            ) {
                return (true, false)
            }
        }
        if !config.whitelistOnly {
            return (true, false)
        }
        let explicitThread = ContextProvider.isChatAllowed(
            chatId: "",
            chatName: "Thread",
            whitelistOnly: true,
            allowedChats: config.allowedChats,
            mutedChats: config.mutedChats
        ) || ContextProvider.isChatAllowed(
            chatId: "",
            chatName: "话题",
            whitelistOnly: true,
            allowedChats: config.allowedChats,
            mutedChats: config.mutedChats
        )
        if explicitThread {
            return (true, false)
        }
        // Parent group name isn't visible yet (e.g. standalone Threads tab): resolve thread_id + parent group first,
        // then enforce whitelist strictly in `postAllowed` before ever calling an LLM.
        return (false, parentName.isEmpty)
    }

    private func isResolvedContextAllowed(_ resolved: ResolvedChatContext) -> Bool {
        if resolved.isThread {
            let targetName = resolved.parentChatName.isEmpty ? resolved.chatName : resolved.parentChatName
            if ContextProvider.isMuted(chatId: resolved.chatId, chatName: targetName, mutedChats: config.mutedChats) {
                return false
            }
            if ContextProvider.isChatAllowed(
                chatId: resolved.chatId,
                chatName: targetName,
                whitelistOnly: config.whitelistOnly,
                allowedChats: config.allowedChats,
                mutedChats: config.mutedChats
            ) {
                return true
            }
            if config.whitelistOnly {
                return ContextProvider.isChatAllowed(
                    chatId: "",
                    chatName: "Thread",
                    whitelistOnly: true,
                    allowedChats: config.allowedChats,
                    mutedChats: config.mutedChats
                ) || ContextProvider.isChatAllowed(
                    chatId: "",
                    chatName: "话题",
                    whitelistOnly: true,
                    allowedChats: config.allowedChats,
                    mutedChats: config.mutedChats
                )
            }
            return true
        }
        return ContextProvider.isChatAllowed(
            chatId: resolved.chatId,
            chatName: resolved.chatName,
            whitelistOnly: config.whitelistOnly,
            allowedChats: config.allowedChats,
            mutedChats: config.mutedChats
        )
    }

    private func refreshCurrentChatAllowedState() async {
        let chatName = activeOrLastChatName
        guard !chatName.isEmpty else {
            currentChatAllowedState = false
            onStateChanged?()
            return
        }
        let knownId = (currentResolvedContext?.chatName == chatName) ? (currentResolvedContext?.chatId ?? "") : ""
        let allowed = await isAllowed(chatName: chatName, knownChatId: knownId)
        currentChatAllowedState = allowed
        if !allowed {
            cancelAllAndHide()
        }
        onStateChanged?()
    }

    private func isAllowed(chatName: String, knownChatId: String = "") async -> Bool {
        if ContextProvider.isChatAllowed(
            chatId: knownChatId,
            chatName: chatName,
            whitelistOnly: config.whitelistOnly,
            allowedChats: config.allowedChats,
            mutedChats: config.mutedChats
        ) {
            return true
        }
        let hasIdRule = config.allowedChats.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("oc_") })
            || config.mutedChats.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("oc_") })
        if knownChatId.isEmpty && hasIdRule {
            let localId = await contextProvider.resolveLocalChatId(chatName: chatName)
            if !localId.isEmpty {
                return ContextProvider.isChatAllowed(
                    chatId: localId,
                    chatName: chatName,
                    whitelistOnly: config.whitelistOnly,
                    allowedChats: config.allowedChats,
                    mutedChats: config.mutedChats
                )
            }
        }
        return false
    }

    func requestAccessibility() {
        axMonitor.requestAccessibilityPermission()
        if axMonitor.isAccessibilityTrusted {
            hotkeys.startIfTrusted()
        }
        syncHotkeyState()
        onStateChanged?()
    }

    func refreshPermissions() {
        _ = axMonitor.refreshTrustStatus(promptIfNeeded: false)
        if axMonitor.isAccessibilityTrusted {
            hotkeys.startIfTrusted()
        }
        keychain.clearCache()
        warmKeychainStatusAsync()
        syncHotkeyState()
        onStateChanged?()
    }

    func manualTrigger(forceRefresh: Bool = true) {
        guard config.enabled else { return }
        axMonitor.pollNow()
        guard let snap = currentSnapshot else {
            if config.mockMode {
                showMockSuggestions(windowFrameCG: axMonitor.latestWindowFrameCG, inputBoxFrameCG: axMonitor.latestInputFrameCG)
            }
            return
        }
        if !snap.draftText.isEmpty {
            rewriteDraft(snap)
            return
        }
        let epoch = conversation.epoch
        Task { [weak self] in
            guard let self else { return }
            let pre = self.isSnapshotPreAllowed(snap)
            let allowed: Bool
            if pre.allowed || pre.deferToPostResolve {
                allowed = true
            } else {
                allowed = await self.isAllowed(chatName: snap.parentChatName.isEmpty ? snap.chatName : snap.parentChatName)
            }
            guard self.conversation.epoch == epoch else { return }
            self.currentChatAllowedState = pre.allowed
            guard allowed else {
                AppLog.info("Skipped manual trigger: chat not allowed by whitelist/mute policy")
                self.cancelAllAndHide()
                self.onStateChanged?()
                return
            }
            self.triggerPrediction(for: snap, manual: true, forceRefresh: forceRefresh)
        }
    }

    func statusSnapshot() -> AppStatusSnapshot {
        AppStatusSnapshot(
            running: true,
            enabled: config.enabled,
            mockMode: config.mockMode,
            mainProvider: config.mainModelProvider.rawValue,
            model: config.model,
            continuationModel: config.continuationModel,
            decisionModel: config.decisionModel,
            decisionFastReactionsEnabled: config.decisionFastReactionsEnabled,
            decisionSemanticGradingEnabled: config.decisionSemanticGradingEnabled,
            accessibilityTrusted: axMonitor.isAccessibilityTrusted,
            screenRecordingTrusted: screenCapture.hasPermission,
            eventTapActive: hotkeys.isEventTapActive,
            keychainReady: isKeychainReady,
            openRouterKeychainReady: isOpenRouterKeychainReady,
            openRouterBaseURL: config.openRouterBaseURL,
            openRouterReasoningEffort: config.openRouterReasoningEffort,
            larkFrontmost: axMonitor.isLarkFrontmost,
            currentChatName: currentSnapshot?.chatName ?? "",
            lastLatencyMs: lastLatencyMs,
            lastStageTimings: lastStageTimings,
            cacheCount: cache.count,
            visualFallbackEnabled: config.visualFallbackEnabled,
            typingContinuationEnabled: config.typingContinuationEnabled,
            shiftClickSendEnabled: config.shiftClickSendEnabled,
            adoptAction: config.adoptAction.rawValue,
            whitelistOnly: config.whitelistOnly,
            allowedChats: config.allowedChats,
            currentChatAllowed: currentChatAllowedState,
            lastObservedChatName: lastObservedChatName,
            lastContextSource: lastContextSource,
            overlayVisible: overlay.isVisible,
            overlayState: overlayStateName,
            activePolicyVersion: activePolicy.version,
            shortReplyHitRate: telemetrySummary.shortReplyHitRate,
            longFormRatio: telemetrySummary.longFormRatio,
            reconciledSamples: telemetrySummary.reconciledTotal,
            newSamplesSinceEvolution: telemetrySummary.newReconciledSinceLastEvolution,
            pendingProposalCount: pendingProposalsCount,
            isEvolutionRunning: isEvolutionRunning
        )
    }

    var pendingProposalsCount: Int {
        evolutionRuns.filter { $0.proposalStatus == "pending" && ($0.report?.policyProposal?.shouldUpdate ?? false) }.count
    }

    var backlogFileURL: URL {
        URL(fileURLWithPath: config.strategyProposalsDir).appendingPathComponent("backlog.md")
    }

    private var overlayStateName: String {
        switch overlay.displayState {
        case .hidden: return "hidden"
        case .loading: return "loading"
        case .loadingWithReactions: return "loadingWithReactions"
        case .suggestions: return "suggestions"
        case .continuation: return "continuation"
        case .draftRewrite: return "draftRewrite"
        case .reactionFeedback: return "reactionFeedback"
        }
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        axMonitor.onAccessibilityChanged = { [weak self] trusted in
            guard let self else { return }
            if trusted {
                self.hotkeys.startIfTrusted()
            }
            self.syncHotkeyState()
            self.onStateChanged?()
        }

        axMonitor.onLarkFrontmostChanged = { [weak self] isFrontmost, _ in
            guard let self else { return }
            if !isFrontmost {
                self.cancelAllAndHide()
            } else if self.config.enabled {
                self.axMonitor.pollNow()
            }
            self.syncHotkeyState()
            self.onStateChanged?()
        }

        axMonitor.onWindowGeometryChanged = { [weak self] winFrame, inputFrame in
            self?.overlay.updateGeometry(windowFrameCG: winFrame, inputBoxFrameCG: inputFrame)
        }

        axMonitor.onChatSnapshotChanged = { [weak self] snapshot in
            self?.handleChatSnapshot(snapshot)
        }

        overlay.onSelectSuggestion = { [weak self] suggestion, shiftHeld in
            self?.adoptSuggestion(suggestion, shiftHeld: shiftHeld)
        }

        overlay.onSelectReaction = { [weak self] reaction in
            self?.adoptReaction(reaction)
        }

        overlay.onUndoReaction = { [weak self] in
            self?.undoReaction()
        }

        overlay.onAcceptContinuation = { [weak self] suffix in
            self?.acceptContinuation(suffix)
        }

        overlay.onAcceptDraftRewrite = { [weak self] in
            self?.acceptDraftRewrite()
        }

        overlay.onRefreshRequested = { [weak self] in
            self?.manualTrigger(forceRefresh: true)
        }

        overlay.onDismissRequested = { [weak self] in
            self?.dismissCurrentOverlay()
        }

        hotkeys.onAdoptIndex = { [weak self] index, shiftHeld in
            guard let self, index >= 0, index < self.currentSuggestions.count else { return }
            self.adoptSuggestion(self.currentSuggestions[index], shiftHeld: shiftHeld)
        }

        hotkeys.onDismiss = { [weak self] in
            self?.dismissCurrentOverlay()
        }

        hotkeys.onAcceptContinuation = { [weak self] in
            guard let self else { return }
            if self.draftRewrite != nil {
                self.acceptDraftRewrite()
            } else if let suffix = self.currentContinuation {
                self.acceptContinuation(suffix)
            }
        }

        hotkeys.onManualTrigger = { [weak self] in
            self?.manualTrigger(forceRefresh: true)
        }

        hotkeys.onLarkEnterPressed = { [weak self] in
            self?.handleLarkEnterPressed()
        }
    }

    // MARK: - Snapshot & Prediction Lifecycle

    private func handleChatSnapshot(_ snapshot: AXChatSnapshot) {
        currentSnapshot = snapshot
        conversation.observe(snapshot)
        let trimmedChat = snapshot.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayObservedName: String = {
            if snapshot.isThread && !snapshot.parentChatName.isEmpty {
                return "\(snapshot.parentChatName) · 话题"
            }
            return trimmedChat
        }()
        if !displayObservedName.isEmpty {
            let chatChanged = (displayObservedName != lastObservedChatName)
            lastObservedChatName = displayObservedName
            if !snapshot.isThread {
                recentChatNames.removeAll { $0 == trimmedChat }
                recentChatNames.insert(trimmedChat, at: 0)
                if recentChatNames.count > 8 {
                    recentChatNames = Array(recentChatNames.prefix(8))
                }
            }
            if chatChanged {
                onStateChanged?()
            }
        }
        overlay.updateGeometry(windowFrameCG: snapshot.windowFrameCG, inputBoxFrameCG: snapshot.inputBoxFrameCG)

        guard config.enabled, axMonitor.isLarkFrontmost else {
            cancelAllAndHide()
            return
        }

        let draftChatKey = currentDraftChatKey(for: snapshot)
        if let returnAt = hotkeys.lastPlainReturnAt {
            draftAdoptionTracker.noteEnterPressed(chatKey: draftChatKey, at: returnAt)
        }
        switch draftAdoptionTracker.observeDraft(snapshot.draftText, chatKey: draftChatKey) {
        case .abandoned(let abandonedEventId):
            if telemetryStore.recordDraftAbandoned(eventId: abandonedEventId) {
                AppLog.info("Pill fill draft cleared without Enter -> selectedThenAbandoned eventId=\(abandonedEventId)")
                refreshEvolutionState()
            }
        case .likelySent(let sentEventId):
            AppLog.info("Pill fill draft cleared after Enter -> awaiting reconciliation eventId=\(sentEventId)")
        case .stayTracking, .cleared, .expired:
            break
        }

        // If user has typed an unsent draft, switch to typing continuation mode (only if chat is allowed!)
        if !snapshot.draftText.isEmpty {
            if snapshot.conversationKey == activeChatNameForTrigger {
                parkPills(for: snapshot)
            } else if !snapshot.conversationKey.isEmpty {
                // Coming back to the previous chat must count as a switch, or its pills would stay hidden.
                activeChatNameForTrigger = ""
                parkedPills = nil
            }
            activeImpression = nil
            activeShownEventId = nil
            predictionTask?.cancel()
            predictionTask = nil
            fastReactionTask?.cancel()
            fastReactionTask = nil
            dualTrackState = DualTrackOverlayState()
            fastReactionContext = nil
            cancelDebounce()
            currentSuggestions = []
            let epoch = conversation.epoch
            if currentContinuation != nil && continuationOrigin != (epoch, snapshot.draftText) {
                currentContinuation = nil
                continuationEngine.cancel()
            }
            if let rewrite = draftRewrite, (rewrite.epoch, rewrite.draft) != (epoch, snapshot.draftText) {
                clearDraftRewrite()
            }
            if currentContinuation == nil && draftRewrite == nil && overlay.isVisible {
                overlay.hide()
                syncHotkeyState()
            }

            Task { [weak self] in
                guard let self else { return }
                let isCurrent = { self.conversation.epoch == epoch && self.currentSnapshot?.draftText == snapshot.draftText }
                let allowed = await self.isDraftChatAllowed(snapshot)
                guard isCurrent() else { return }
                self.currentChatAllowedState = allowed
                guard allowed else {
                    self.clearDraftRewrite()
                    self.continuationEngine.cancel()
                    self.overlay.hide()
                    self.syncHotkeyState()
                    return
                }
                let owner = await self.contextProvider.currentOwnerProfile()
                self.cachedOwnerProfile = owner
                guard isCurrent(), self.draftRewrite == nil else { return }
                let resolved = self.visibleChatContext
                let recentMsgs = resolved?.messages ?? Self.messagesOnScreen(snapshot)
                let contPolicy = self.activePolicy.effectivePolicy(
                    forChatId: resolved?.chatId ?? "",
                    chatName: snapshot.parentChatName.isEmpty ? snapshot.chatName : snapshot.parentChatName
                )
                await MainActor.run {
                    self.continuationEngine.handleDraftChanged(
                        chatName: snapshot.chatName,
                        draftText: snapshot.draftText,
                        isInputFocused: snapshot.isInputFocused,
                        config: self.config,
                        owner: owner,
                        recentMessages: recentMsgs,
                        chatToneNote: contPolicy.chatToneNote,
                        keychain: self.keychain,
                        gemini: self.gemini,
                        openRouter: self.openRouter
                    ) { [weak self] expectedDraft, suffix in
                        guard let self,
                              self.axMonitor.isLarkFrontmost,
                              self.draftRewrite == nil,
                              let current = self.currentSnapshot,
                              self.conversation.confirms(epoch, snapshot: current),
                              current.draftText == expectedDraft else {
                            return
                        }
                        self.currentContinuation = suffix
                        self.continuationOrigin = (epoch, expectedDraft)
                        self.overlay.show(
                            .continuation(suffix),
                            windowFrameCG: snapshot.windowFrameCG,
                            inputBoxFrameCG: snapshot.inputBoxFrameCG
                        )
                        self.syncHotkeyState()
                    }
                }
            }
            return
        }

        // Draft cleared -> clear continuation state
        if currentContinuation != nil || draftRewrite != nil {
            currentContinuation = nil
            clearDraftRewrite()
            continuationEngine.cancel()
            overlay.hide()
            syncHotkeyState()
        }

        guard !snapshot.chatName.isEmpty else { return }

        let activeTriggerKey = snapshot.conversationKey
        let switchedBetweenThreads = snapshot.isThread && activeTriggerWasThread
            && AXChatSnapshot.threadLinesDiffer(lastThreadVisibleMessages, snapshot.visibleMessages)
        let isChatSwitch = (activeTriggerKey != activeChatNameForTrigger)
            || (snapshot.isThread != activeTriggerWasThread)
            || switchedBetweenThreads
        if snapshot.isThread {
            lastThreadVisibleMessages = snapshot.visibleMessages
        } else {
            lastThreadVisibleMessages = []
        }
        if isChatSwitch {
            parkedPills = nil
            selfMessageGate.noteChatEntered(activeTriggerKey)
            activeChatNameForTrigger = activeTriggerKey
            activeTriggerWasThread = snapshot.isThread
            activeImpression = nil
            activeShownEventId = nil
            currentSuggestions = []
            lastTriggeredFingerprint = snapshot.contentFingerprint
            predictionGeneration &+= 1
            predictionTask?.cancel()
            predictionTask = nil
            fastReactionTask?.cancel()
            fastReactionTask = nil
            dualTrackState = DualTrackOverlayState()
            fastReactionContext = nil
            cancelDebounce()
            reactionFeedbackTask?.cancel()
            reactionFeedbackTask = nil
            pendingUndoReaction = nil
            currentResolvedContext = nil
            currentReactions = []
            currentReactionTargetMessageId = ""
            overlay.hide()
            syncHotkeyState()
            triggerPrediction(for: snapshot, manual: false, forceRefresh: false, isChatSwitch: true)
            return
        }

        // Preserve active reaction Undo toast from being clobbered by AX refreshes on same chat.
        if reactionFeedbackTask != nil {
            return
        }

        guard snapshot.contentFingerprint != lastTriggeredFingerprint else {
            returnParkedPills()
            return
        }
        parkedPills = nil

        if recentSelfSendGuard.matchesJustSentTail(
            chatKey: activeTriggerKey,
            visibleMessages: snapshot.visibleMessages,
            chatName: snapshot.chatName
        ) {
            lastTriggeredFingerprint = snapshot.contentFingerprint
            selfMessageGate.noteKnownSelfLast(fingerprint: snapshot.contentFingerprint)
            AppLog.info("Skipped post-send context fetch: AX tail matches just-sent draft")
            return
        }

        lastTriggeredFingerprint = snapshot.contentFingerprint
        let knownChatType: String = {
            if let resolved = currentResolvedContext {
                let resolvedKey = resolved.isThread
                    ? "thread:\(resolved.parentChatName.isEmpty ? resolved.chatName : resolved.parentChatName)"
                    : resolved.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
                if resolvedKey == activeTriggerKey {
                    return resolved.chatType
                }
            }
            return snapshot.isThread ? "thread" : "group"
        }()
        let axMentioned = BurstDebouncePolicy.detectOwnerMention(in: snapshot.visibleMessages, owner: cachedOwnerProfile)
        let debounceMs = BurstDebouncePolicy.delayMilliseconds(
            isChatSwitch: false,
            chatType: knownChatType,
            isOwnerMentioned: axMentioned,
            isPredictionInFlight: predictionTask != nil
        )
        let debounceNs = UInt64(max(0, debounceMs)) * 1_000_000
        cancelDebounce()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            self.triggerPrediction(for: snapshot, manual: false, forceRefresh: false, isChatSwitch: false)
        }
    }

    private func cancelDebounce() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func parkPills(for snapshot: AXChatSnapshot) {
        if predictionTask != nil || debounceTask != nil {
            // Any pills still on screen may answer an older message, so predict again instead of keeping them.
            parkedPills = ParkedPills(.unfinished, epoch: conversation.epoch, fingerprint: lastTriggeredFingerprint)
        } else if case .suggestions(let items, let reactions, let usedVisual, _, let ask) = overlay.displayState {
            parkedPills = ParkedPills(.shown(ShownPills(
                displayState: .suggestions(items, reactions: reactions, usedVisual: usedVisual, ask: ask),
                suggestions: currentSuggestions,
                reactions: currentReactions,
                reactionTargetMessageId: currentReactionTargetMessageId,
                eventId: activeShownEventId,
                impression: activeImpression
            )), epoch: suggestionsEpoch, fingerprint: lastTriggeredFingerprint)
        } else if fastReactionTask != nil {
            parkedPills = ParkedPills(.unfinished, epoch: conversation.epoch, fingerprint: lastTriggeredFingerprint)
        }
    }

    /// Waits a moment first: after a click on Feishu's send button the draft clears slightly before the sent message shows up.
    private func returnParkedPills() {
        guard parkedPills != nil else { return }
        cancelDebounce()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            guard let parked = self.parkedPills, let snapshot = self.currentSnapshot, self.axMonitor.isLarkFrontmost else { return }
            self.parkedPills = nil
            guard parked.canReturn(epoch: self.conversation.epoch, snapshot: snapshot, lastReturnAt: self.hotkeys.lastPlainReturnAt) else { return }
            switch parked.content {
            case .unfinished:
                self.triggerPrediction(for: snapshot, manual: false, forceRefresh: false)
            case .shown(let pills):
                self.currentSuggestions = pills.suggestions
                self.currentReactions = pills.reactions
                self.currentReactionTargetMessageId = pills.reactionTargetMessageId
                self.activeShownEventId = pills.eventId
                self.activeImpression = pills.impression
                self.overlay.show(pills.displayState, windowFrameCG: snapshot.windowFrameCG, inputBoxFrameCG: snapshot.inputBoxFrameCG)
                self.syncHotkeyState()
                AppLog.info("Overlay show state=suggestions source=parked")
            }
        }
    }

    private func gateReason(key: ImpressionGate.Key, chatId: String, chatType: String, mentioned: Bool,
                            policy: EffectiveChatPolicy, manual: Bool) -> GateReason? {
        let blocked = impressions.rejection(key, manual: manual)
        let quiet = quietTracker.isQuiet(key, chatId: chatId, chatType: chatType, policy: policy,
                                         mentioned: mentioned, manual: manual, capped: blocked == .messageCap)
        if let blocked { return blocked }
        if quiet { return .quietMode }
        return StrategyPolicy.shouldAutoTrigger(effectivePolicy: policy, chatType: chatType,
                                                isOwnerMentioned: mentioned, manual: manual) ? nil : .groupMentionGate
    }

    private func noteShown(_ key: ImpressionGate.Key, chatId: String, chatType: String,
                           policy: EffectiveChatPolicy, manual: Bool) {
        activeImpression = (key, chatId, policy)
        impressions.shown(key, manual: manual)
        quietTracker.shown(key, chatId: chatId, chatType: chatType, policy: policy)
    }

    private func finishImpression(_ interaction: ChatQuietTracker.Interaction) {
        guard let active = activeImpression else { return }
        impressions.dismiss(active.key)
        quietTracker.record(interaction, key: active.key, chatId: active.chatId, policy: active.policy)
        activeImpression = nil
    }

    private func triggerPrediction(
        for snapshot: AXChatSnapshot,
        manual: Bool,
        forceRefresh: Bool,
        isChatSwitch: Bool = false
    ) {
        let triggerStart = Date()
        predictionGeneration &+= 1
        let gen = predictionGeneration
        predictionTask?.cancel()
        // A pending automatic run would cancel the prediction the user asked for.
        if manual { cancelDebounce() }
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        fastReactionContext = nil
        currentContinuation = nil
        clearDraftRewrite()

        let preCheck = isSnapshotPreAllowed(snapshot)
        let syncPreAllowed = preCheck.allowed
        let deferThreadWhitelistCheck = preCheck.deferToPostResolve
        let fpKey = PredictionCache.FingerprintKey(
            chatName: snapshot.isThread ? "Thread:\(snapshot.parentChatName)" : snapshot.chatName,
            contentFingerprint: snapshot.contentFingerprint,
            model: config.model
        )
        let isKnownSelfLast = !manual && selfMessageGate.isKnownSelfLast(fingerprint: snapshot.contentFingerprint)
        let candidate = (syncPreAllowed && !config.mockMode && !forceRefresh && !manual && !isKnownSelfLast)
            ? cache.getByFingerprint(fpKey)
            : nil
        let swrBlock = candidate.flatMap { entry -> GateReason? in
            let key = ImpressionGate.Key(chatId: entry.chatId, threadId: entry.threadId, lastIncomingMsgId: entry.lastMessageId)
            let policy = activePolicy.effectivePolicy(forChatId: entry.chatId, chatName: entry.parentChatName.isEmpty ? snapshot.chatName : entry.parentChatName)
            let reason = gateReason(key: key, chatId: entry.chatId, chatType: entry.chatType,
                                    mentioned: entry.isOwnerMentioned, policy: policy, manual: false)
            if let reason { telemetryStore.recordGate(policyVersion: policy.policyVersion, chatId: entry.chatId, reason: reason) }
            return reason
        }
        let swrHit = swrBlock == nil ? candidate : nil

        if let swr = swrHit {
            currentChatAllowedState = true
            currentSuggestions = swr.suggestions
            let swrPolicy = activePolicy.effectivePolicy(forChatId: swr.chatId, chatName: swr.parentChatName.isEmpty ? snapshot.chatName : swr.parentChatName)
            let swrReactions: [ReactionSuggestion] = (config.emojiReactionsEnabled && swrPolicy.reactionEnabled && swr.lastMessageId.hasPrefix("om_"))
                ? Self.finalizeReactions(
                    swr.reactions,
                    chatType: swr.chatType,
                    lastMessageReactions: [],
                    effectivePolicy: swrPolicy
                )
                : []
            currentReactions = swrReactions
            currentReactionTargetMessageId = swr.lastMessageId
            noteShown(.init(chatId: swr.chatId, threadId: swr.threadId, lastIncomingMsgId: swr.lastMessageId),
                      chatId: swr.chatId, chatType: swr.chatType, policy: swrPolicy, manual: false)
            recordTelemetryRawShown(
                policyVersion: swrPolicy.policyVersion,
                chatId: swr.chatId,
                chatName: swr.parentChatName.isEmpty ? snapshot.chatName : "\(swr.parentChatName) · 话题",
                chatType: swr.chatType,
                triggerSource: "auto-swr",
                lastIncomingMsgId: swr.lastMessageId,
                incomingText: Self.selectCleanIncomingSnippet(messages: [], axFallback: snapshot.visibleMessages),
                pills: swr.suggestions.map(\.text),
                shownReactions: swrReactions.map(\.emojiType),
                latencyMs: 0,
                modelName: config.model,
                threadId: swr.threadId
            )
            overlay.show(
                .suggestions(swr.suggestions, reactions: swrReactions, usedVisual: swr.usedVisualContext,
                             ask: config.askLineEnabled ? swr.ask : nil),
                windowFrameCG: axMonitor.latestWindowFrameCG.width > 50 ? axMonitor.latestWindowFrameCG : snapshot.windowFrameCG,
                inputBoxFrameCG: axMonitor.latestInputFrameCG ?? snapshot.inputBoxFrameCG
            )
            syncHotkeyState()
            let elapsedMs = Int(Date().timeIntervalSince(triggerStart) * 1000)
            AppLog.info("Overlay show state=suggestions source=swr-fingerprint count=\(swr.suggestions.count) elapsedMs=\(elapsedMs)")
            onStateChanged?()
        } else if isKnownSelfLast {
            if syncPreAllowed {
                currentChatAllowedState = true
            }
            currentSuggestions = []
            currentReactions = []
            currentReactionTargetMessageId = ""
            activeShownEventId = nil
            if overlay.isVisible {
                overlay.hide()
                syncHotkeyState()
            }
        } else if syncPreAllowed && !config.mockMode && manual {
            currentChatAllowedState = true
            overlay.show(
                .loading,
                windowFrameCG: axMonitor.latestWindowFrameCG.width > 50 ? axMonitor.latestWindowFrameCG : snapshot.windowFrameCG,
                inputBoxFrameCG: axMonitor.latestInputFrameCG ?? snapshot.inputBoxFrameCG
            )
            syncHotkeyState()
            let elapsedMs = Int(Date().timeIntervalSince(triggerStart) * 1000)
            AppLog.info("Overlay show state=loading trigger=\(isChatSwitch ? "switch" : (manual ? "manual" : "update")) elapsedMs=\(elapsedMs)")
        }

        predictionTask = Task { [weak self] in
            guard let self else { return }
            if !syncPreAllowed && !deferThreadWhitelistCheck {
                let preAllowed = await self.isAllowed(chatName: snapshot.parentChatName.isEmpty ? snapshot.chatName : snapshot.parentChatName)
                guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else { return }
                self.currentChatAllowedState = preAllowed
                guard preAllowed else {
                    AppLog.info("Overlay hide reason=notAllowedPre")
                    self.predictionTask = nil
                    self.overlay.hide()
                    self.syncHotkeyState()
                    self.onStateChanged?()
                    return
                }
            if !self.config.mockMode && manual {
                    self.overlay.show(
                        .loading,
                        windowFrameCG: self.axMonitor.latestWindowFrameCG.width > 50 ? self.axMonitor.latestWindowFrameCG : snapshot.windowFrameCG,
                        inputBoxFrameCG: self.axMonitor.latestInputFrameCG ?? snapshot.inputBoxFrameCG
                    )
                    self.syncHotkeyState()
                    let elapsedMs = Int(Date().timeIntervalSince(triggerStart) * 1000)
                    AppLog.info("Overlay show state=loading trigger=\(isChatSwitch ? "switch" : (manual ? "manual" : "update")) elapsedMs=\(elapsedMs)")
                }
            }

            if self.config.mockMode {
                self.lastContextSource = "mock"
                self.predictionTask = nil
                self.showMockSuggestions(windowFrameCG: snapshot.windowFrameCG, inputBoxFrameCG: snapshot.inputBoxFrameCG)
                return
            }

            let prePolicy = self.activePolicy.effectivePolicy(
                forChatId: "",
                chatName: snapshot.parentChatName.isEmpty ? snapshot.chatName : snapshot.parentChatName
            )
            let wantReactionsForContext = self.config.emojiReactionsEnabled && prePolicy.reactionEnabled
            let specPid: pid_t? = {
                guard !isKnownSelfLast, swrHit == nil,
                      self.config.visualFallbackEnabled,
                      let pid = self.axMonitor.currentLarkPid else { return nil }
                switch prePolicy.visualFallbackMode {
                case .always: return pid
                case .onMiss: return snapshot.hasRecentMediaOrCard ? pid : nil
                case .off: return nil
                }
            }()
            let prepClockStart = ContinuousClock.now
            let specVisualTask: Task<(Data?, Int), Never>? = specPid.map { pid in
                Task { [screenCapture = self.screenCapture] in
                    let vStart = ContinuousClock.now
                    let jpeg = await screenCapture.captureBottomChatJPEG(larkPid: pid)
                    return (jpeg, Self.elapsedMs(since: vStart))
                }
            }
            defer { specVisualTask?.cancel() }

            let contextClockStart = ContinuousClock.now
            let resolved = await self.contextProvider.resolveContext(
                axSnapshot: snapshot,
                forceRefresh: forceRefresh,
                messageLimit: prePolicy.maxContextMessages,
                includeReactions: wantReactionsForContext
            )
            let contextMs = Self.elapsedMs(since: contextClockStart)
            guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else { return }

            self.currentResolvedContext = resolved
            self.lastContextSource = resolved.sourceDescription
            if resolved.isThread && !resolved.parentChatName.isEmpty {
                self.lastObservedChatName = resolved.chatName
            }
            let effectivePolicy = self.activePolicy.effectivePolicy(
                forChatId: resolved.chatId,
                chatName: resolved.parentChatName.isEmpty ? resolved.chatName : resolved.parentChatName
            )

            let postAllowed = self.isResolvedContextAllowed(resolved)
            self.currentChatAllowedState = postAllowed
            guard postAllowed else {
                AppLog.info("Overlay hide reason=notAllowedPost")
                self.predictionTask = nil
                self.overlay.hide()
                self.syncHotkeyState()
                self.onStateChanged?()
                return
            }

            if resolved.isLastMessageFromSelf {
                self.quietTracker.reset(resolved.chatId)
                self.selfMessageGate.noteKnownSelfLast(fingerprint: snapshot.contentFingerprint)
                self.cache.removeByFingerprint(fpKey)
            } else {
                self.selfMessageGate.clearKnownSelfLast(fingerprint: snapshot.contentFingerprint)
            }

            let effectiveConversationKey = resolved.threadId ?? resolved.chatId
            let effectiveGateKey = resolved.threadId ?? resolved.chatName.trimmingCharacters(in: .whitespacesAndNewlines)

            if self.selfMessageGate.shouldSuppressAutoPrediction(
                chatKey: effectiveGateKey,
                lastMessageId: resolved.lastMessageId,
                isLastMessageFromSelf: resolved.isLastMessageFromSelf,
                manual: manual
            ) {
                AppLog.info("Overlay hide reason=isSelf")
                self.predictionTask = nil
                self.currentSuggestions = []
                self.currentReactions = []
                self.currentReactionTargetMessageId = ""
                self.activeShownEventId = nil
                self.overlay.hide()
                self.syncHotkeyState()
                return
            }

            let key = ImpressionGate.Key(chatId: resolved.chatId, threadId: resolved.threadId, lastIncomingMsgId: resolved.lastMessageId)
            let sameMessage = candidate?.chatId == resolved.chatId && candidate?.threadId == resolved.threadId
                && candidate?.lastMessageId == resolved.lastMessageId
            // Revalidation is not a third impression, even if SWR just consumed the second slot.
            let unchanged = sameMessage && swrHit != nil && swrHit?.isOwnerMentioned == resolved.isOwnerMentioned
                && swrHit?.chatType == resolved.chatType && self.activeImpression?.policy == effectivePolicy
            if !unchanged, let reason = self.gateReason(key: key, chatId: resolved.chatId, chatType: resolved.chatType,
                                                        mentioned: resolved.isOwnerMentioned, policy: effectivePolicy, manual: manual) {
                if !sameMessage || swrBlock != reason {
                    self.telemetryStore.recordGate(policyVersion: effectivePolicy.policyVersion, chatId: resolved.chatId, reason: reason)
                }
                self.activeImpression = nil
                self.activeShownEventId = nil
                self.currentSuggestions = []
                self.currentReactions = []
                self.predictionTask = nil
                self.overlay.hide()
                self.syncHotkeyState()
                return
            }

            let cacheKey = PredictionCache.CacheKey(
                chatId: effectiveConversationKey,
                lastMessageId: resolved.lastMessageId,
                model: self.config.model
            )

            if let swr = swrHit, unchanged {
                self.predictionTask = nil
                self.cache.setByFingerprint(
                    fpKey,
                    suggestions: swr.suggestions,
                    reactions: swr.reactions,
                    usedVisualContext: swr.usedVisualContext,
                    ask: swr.ask,
                    chatId: resolved.chatId,
                    chatType: resolved.chatType,
                    lastMessageId: resolved.lastMessageId,
                    isOwnerMentioned: resolved.isOwnerMentioned,
                    threadId: resolved.threadId,
                    parentChatName: resolved.parentChatName
                )
                AppLog.info("SWR revalidate unchanged chatId=\(resolved.chatId) threadId=\(resolved.threadId ?? "none")")
                self.onStateChanged?()
                return
            }

            if !forceRefresh, let hit = self.cache.get(cacheKey) {
                self.predictionTask = nil
                let filteredReactions = self.filterReactions(
                    hit.reactions,
                    resolved: resolved,
                    effectivePolicy: effectivePolicy
                )
                self.currentSuggestions = hit.suggestions
                self.currentReactions = filteredReactions
                self.currentReactionTargetMessageId = resolved.lastMessageId
                if !resolved.isLastMessageFromSelf {
                    self.cache.setByFingerprint(
                        fpKey,
                        suggestions: hit.suggestions,
                        reactions: hit.reactions,
                        usedVisualContext: hit.usedVisualContext,
                        ask: hit.ask,
                        chatId: resolved.chatId,
                        chatType: resolved.chatType,
                        lastMessageId: resolved.lastMessageId,
                        isOwnerMentioned: resolved.isOwnerMentioned,
                        threadId: resolved.threadId,
                        parentChatName: resolved.parentChatName
                    )
                }
                self.noteShown(key, chatId: resolved.chatId, chatType: resolved.chatType, policy: effectivePolicy, manual: manual)
                self.recordTelemetryShown(
                    resolved: resolved,
                    axSnapshot: snapshot,
                    policyVersion: effectivePolicy.policyVersion,
                    triggerSource: manual ? "manual-cache" : "auto-cache",
                    pills: hit.suggestions.map(\.text),
                    shownReactions: filteredReactions.map(\.emojiType),
                    latencyMs: 0,
                    modelName: self.config.model
                )
                self.overlay.show(
                    .suggestions(hit.suggestions, reactions: filteredReactions, usedVisual: hit.usedVisualContext,
                                 ask: self.config.askLineEnabled ? hit.ask : nil),
                    windowFrameCG: self.axMonitor.latestWindowFrameCG.width > 50 ? self.axMonitor.latestWindowFrameCG : snapshot.windowFrameCG,
                    inputBoxFrameCG: self.axMonitor.latestInputFrameCG ?? snapshot.inputBoxFrameCG
                )
                AppLog.info("Overlay show state=suggestions source=\(swrHit != nil ? "swr-refresh-cache" : "cache") count=\(hit.suggestions.count) reactions=\(filteredReactions.count)")
                self.syncHotkeyState()
                self.onStateChanged?()
                return
            }

            if !manual && !isChatSwitch && swrHit == nil,
               let lastAt = self.lastPredictionAtByChat[effectiveConversationKey],
               Date().timeIntervalSince(lastAt) < effectivePolicy.cooldownSeconds {
                self.telemetryStore.recordGate(policyVersion: effectivePolicy.policyVersion, chatId: resolved.chatId, reason: .cooldown)
                AppLog.info("Overlay skip reason=cooldown(\(Int(effectivePolicy.cooldownSeconds))s)")
                self.predictionTask = nil
                // A newer message arrived: the visible pills answer the previous one.
                self.activeImpression = nil
                self.activeShownEventId = nil
                self.currentSuggestions = []
                self.currentReactions = []
                self.currentReactionTargetMessageId = ""
                self.overlay.hide()
                self.syncHotkeyState()
                self.retryAfterCooldown(effectivePolicy.cooldownSeconds - Date().timeIntervalSince(lastAt))
                return
            }

            let owner = await self.contextProvider.currentOwnerProfile()
            self.cachedOwnerProfile = owner
            guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else { return }

            let skipsText = !manual && NoReplyNeeded.applies(to: resolved.messages, owner: owner)
            if skipsText {
                self.telemetryStore.recordGate(policyVersion: effectivePolicy.policyVersion, chatId: resolved.chatId, reason: .noReplyNeeded)
                AppLog.info("Text track skipped reason=noReplyNeeded")
            }

            if swrHit == nil || skipsText {
                self.activeShownEventId = nil
                self.activeImpression = (key, resolved.chatId, effectivePolicy)
                self.currentSuggestions = []
                self.currentReactions = []
            }
            if skipsText {
                self.overlay.hide()
                self.syncHotkeyState()
            } else if swrHit == nil && self.overlay.displayState != .loading {
                self.overlay.show(
                    .loading,
                    windowFrameCG: self.axMonitor.latestWindowFrameCG.width > 50 ? self.axMonitor.latestWindowFrameCG : snapshot.windowFrameCG,
                    inputBoxFrameCG: self.axMonitor.latestInputFrameCG ?? snapshot.inputBoxFrameCG
                )
                self.syncHotkeyState()
            }

            let provider = self.config.mainModelProvider
            let geminiApiKey = try? self.keychain.loadSecret(
                service: self.config.keychainService,
                account: self.config.keychainAccount
            )
            self.cachedKeychainReady = (geminiApiKey != nil)

            let openRouterApiKey: String?
            if provider == .openRouter {
                openRouterApiKey = try? self.keychain.loadSecret(
                    service: self.config.openRouterKeychainService,
                    account: self.config.openRouterKeychainAccount
                )
                self.cachedOpenRouterKeychainReady = (openRouterApiKey != nil)
                guard openRouterApiKey != nil else {
                    AppLog.error("OpenRouter API key unavailable in Keychain service=\(self.config.openRouterKeychainService)")
                    self.predictionTask = nil
                    self.overlay.hide()
                    self.syncHotkeyState()
                    self.notifyStateChanged()
                    return
                }
            } else {
                openRouterApiKey = nil
                guard geminiApiKey != nil else {
                    AppLog.error("Gemini API key unavailable in Keychain")
                    self.predictionTask = nil
                    self.overlay.hide()
                    self.syncHotkeyState()
                    self.notifyStateChanged()
                    return
                }
            }

            var visualJPEG: Data? = nil
            var visualMs: Int? = nil
            let shouldCaptureVisual: Bool
            switch effectivePolicy.visualFallbackMode {
            case .off:
                shouldCaptureVisual = false
            case .always:
                shouldCaptureVisual = self.config.visualFallbackEnabled
            case .onMiss:
                shouldCaptureVisual = self.config.visualFallbackEnabled && resolved.shouldAttachVisualFallback
            }
            if shouldCaptureVisual && !skipsText {
                if let specTask = specVisualTask {
                    let specRes = await specTask.value
                    visualJPEG = specRes.0
                    if visualJPEG != nil {
                        visualMs = specRes.1
                    }
                } else if let pid = self.axMonitor.currentLarkPid {
                    let visStart = ContinuousClock.now
                    visualJPEG = await self.screenCapture.captureBottomChatJPEG(larkPid: pid)
                    if visualJPEG != nil {
                        visualMs = Self.elapsedMs(since: visStart)
                    }
                }
            } else {
                specVisualTask?.cancel()
            }
            let prepTotalMs = Self.elapsedMs(since: prepClockStart)
            guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else { return }

            // Guardrail: never call LLM when we have 0 real messages AND no screenshot attachment
            // (prevents hallucinating replies from chat headers, personal signatures, timestamps, or owner_context).
            let cleanAXFallback = AXTextCleaner.filterRealMessageLines(snapshot.visibleMessages, chatName: resolved.chatName)
            if resolved.messages.isEmpty && cleanAXFallback.isEmpty && visualJPEG == nil {
                AppLog.info("Overlay hide reason=noUsableContext source=\(resolved.sourceDescription)")
                self.predictionTask = nil
                if swrHit == nil {
                    self.overlay.hide()
                    self.syncHotkeyState()
                }
                self.onStateChanged?()
                return
            }

            let wantsAsk = self.config.askLineEnabled && AskLine.isWorthAsking(messages: resolved.messages, owner: owner)
            let systemPrompt = PromptBuilder.buildReplySystemInstruction(
                owner: owner,
                styleSamples: self.config.styleSamples,
                policy: effectivePolicy,
                chatType: resolved.chatType,
                includeReactions: false,
                includeAsk: wantsAsk
            )
            let userPrompt = PromptBuilder.buildReplyUserPrompt(
                chatName: resolved.chatName,
                messages: resolved.messages,
                axVisibleFallback: snapshot.visibleMessages,
                hasVisualAttachment: visualJPEG != nil,
                isLastMessageFromSelf: resolved.isLastMessageFromSelf,
                isThread: resolved.isThread,
                owner: owner
            )

            // Completely decoupled dual-track concurrency:
            // Track A (text replies) and Track B (emoji reactions) run independently without blocking or cancelling each other.
            let canRunDecisionReaction = self.config.decisionFastReactionsEnabled && (geminiApiKey != nil)
            let canRunGenericReaction = (geminiApiKey != nil) || (provider == .openRouter && openRouterApiKey != nil)
            let shouldRunReactions = self.config.emojiReactionsEnabled
                && effectivePolicy.reactionEnabled
                && !resolved.isLastMessageFromSelf
                && resolved.lastMessageId.hasPrefix("om_")
                && (canRunDecisionReaction || canRunGenericReaction)

            self.dualTrackState = DualTrackOverlayState(
                text: swrHit != nil ? .ready(swrHit!.suggestions, usedVisual: swrHit!.usedVisualContext) : .loading,
                reaction: shouldRunReactions
                    ? .loading
                    : (swrHit != nil ? .ready(self.currentReactions) : .disabled),
                ask: self.config.askLineEnabled ? swrHit?.ask : nil
            )
            if skipsText {
                self.dualTrackState = DualTrackOverlayState(reaction: shouldRunReactions ? .loading : .disabled)
            }
            self.dualTrackImpressionNotedGen = (swrHit != nil) ? gen : 0

            if shouldRunReactions {
                let decisionModel = self.config.decisionModel
                let fallbackReactionModel = (geminiApiKey != nil)
                    ? (self.config.continuationModel.isEmpty ? self.config.model : self.config.continuationModel)
                    : self.config.normalizedOpenRouterModelId
                let incomingSnippet = Self.selectCleanIncomingSnippet(messages: resolved.messages, axFallback: snapshot.visibleMessages)
                self.fastReactionTask?.cancel()
                self.fastReactionTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let rawReactions: [ReactionSuggestion]
                        let rxElapsedMs: Int
                        let rxModelName: String
                        let rxSourceLabel: String

                        if canRunDecisionReaction, let reactionGeminiKey = geminiApiKey {
                            let dec = try await self.gemini.decideReactions(
                                apiKey: reactionGeminiKey,
                                model: decisionModel,
                                owner: owner,
                                chatName: resolved.chatName,
                                chatType: resolved.chatType,
                                messages: resolved.messages,
                                axVisibleFallback: snapshot.visibleMessages,
                                policy: effectivePolicy
                            )
                            rawReactions = dec.selectedReactions
                            rxElapsedMs = dec.elapsedMs
                            rxModelName = decisionModel
                            rxSourceLabel = "decision-1"
                        } else {
                            let rxSys = PromptBuilder.buildReactionSystemInstruction(
                                owner: owner,
                                policy: effectivePolicy,
                                chatType: resolved.chatType
                            )
                            let rxUsr = PromptBuilder.buildReactionUserPrompt(
                                chatName: resolved.chatName,
                                messages: resolved.messages,
                                axVisibleFallback: snapshot.visibleMessages,
                                isThread: resolved.isThread,
                                owner: owner
                            )
                            var allowedPool = FeishuReactionCatalog.curatedSpecs(forChatType: resolved.chatType).map(\.emojiType)
                            for existing in resolved.messages.last?.reactions ?? [] {
                                if !existing.includesSelf,
                                   FeishuReactionCatalog.isAutoFollowAlongAllowed(existing.emojiType),
                                   !allowedPool.contains(existing.emojiType) {
                                    allowedPool.append(existing.emojiType)
                                }
                            }
                            if let gKey = geminiApiKey {
                                let res = try await self.gemini.predictReactions(
                                    apiKey: gKey,
                                    model: fallbackReactionModel,
                                    systemInstruction: rxSys,
                                    userPrompt: rxUsr,
                                    allowedEmojiTypes: allowedPool
                                )
                                rawReactions = res.reactions
                                rxElapsedMs = res.metrics.elapsedMs
                                rxModelName = fallbackReactionModel
                                rxSourceLabel = "gemini-reaction"
                            } else {
                                let res = try await self.openRouter.predictReactions(
                                    apiKey: openRouterApiKey ?? "",
                                    baseURL: self.config.openRouterBaseURL,
                                    model: fallbackReactionModel,
                                    systemInstruction: rxSys,
                                    userPrompt: rxUsr,
                                    allowedEmojiTypes: allowedPool
                                )
                                rawReactions = res.reactions
                                rxElapsedMs = res.metrics.elapsedMs
                                rxModelName = fallbackReactionModel
                                rxSourceLabel = "openrouter-reaction"
                            }
                        }

                        guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else {
                            return
                        }
                        self.fastReactionTask = nil
                        let filtered = self.filterReactions(
                            rawReactions,
                            resolved: resolved,
                            effectivePolicy: effectivePolicy
                        )
                        self.currentReactions = filtered
                        self.currentReactionTargetMessageId = resolved.lastMessageId
                        self.dualTrackState.reaction = .ready(filtered)
                        self.cache.updateReactions(cacheKey, reactions: rawReactions)
                        if !resolved.isLastMessageFromSelf {
                            self.cache.updateFingerprintReactions(fpKey, reactions: rawReactions)
                        }

                        if let existingEventId = self.activeShownEventId {
                            self.telemetryStore.updateShownReactions(
                                eventId: existingEventId,
                                shownReactions: filtered.map(\.emojiType),
                                reactionMs: rxElapsedMs
                            )
                            if let prevTimings = self.lastStageTimings {
                                self.lastStageTimings = PredictionStageTimings(
                                    contextMs: prevTimings.contextMs,
                                    visualMs: prevTimings.visualMs,
                                    llmMs: prevTimings.llmMs,
                                    reactionMs: rxElapsedMs
                                )
                            }
                        } else if !filtered.isEmpty {
                            if self.dualTrackImpressionNotedGen != gen {
                                self.dualTrackImpressionNotedGen = gen
                                self.noteShown(key, chatId: resolved.chatId, chatType: resolved.chatType, policy: effectivePolicy, manual: manual)
                            }
                            if self.dualTrackState.text == .failed || self.dualTrackState.text == .idle {
                                // Track A failed or was skipped while Track B succeeded -> materialize reaction-only telemetry immediately.
                                let rxTimings = PredictionStageTimings(
                                    contextMs: contextMs,
                                    visualMs: visualMs,
                                    llmMs: nil,
                                    reactionMs: rxElapsedMs
                                )
                                self.lastStageTimings = rxTimings
                                self.recordTelemetryRawShown(
                                    policyVersion: effectivePolicy.policyVersion,
                                    chatId: resolved.chatId,
                                    chatName: resolved.chatName,
                                    chatType: resolved.chatType,
                                    triggerSource: "reaction-only",
                                    lastIncomingMsgId: resolved.lastMessageId,
                                    incomingText: incomingSnippet,
                                    pills: [],
                                    shownReactions: filtered.map(\.emojiType),
                                    latencyMs: prepTotalMs + rxElapsedMs,
                                    modelName: rxModelName,
                                    threadId: resolved.threadId,
                                    stageTimings: rxTimings
                                )
                                self.fastReactionContext = nil
                            } else {
                                self.fastReactionContext = (
                                    chatId: resolved.chatId,
                                    chatName: resolved.chatName,
                                    chatType: resolved.chatType,
                                    lastMessageId: resolved.lastMessageId,
                                    incomingText: incomingSnippet,
                                    policyVersion: effectivePolicy.policyVersion,
                                    latencyMs: rxElapsedMs,
                                    modelName: rxModelName,
                                    threadId: resolved.threadId,
                                    contextMs: contextMs,
                                    visualMs: visualMs
                                )
                            }
                        }

                        self.renderDualTrackOverlay(fallbackSnapshot: snapshot)
                        AppLog.info("Reaction track ready source=\(rxSourceLabel) count=\(filtered.count) elapsedMs=\(rxElapsedMs) textState=\(self.dualTrackState.text == .loading ? "loading" : "settled")")
                    } catch where CancellationCheck.isCancelled(error) {
                        return
                    } catch {
                        guard gen == self.predictionGeneration else { return }
                        self.fastReactionTask = nil
                        self.dualTrackState.reaction = .failed
                        AppLog.error("Reaction track failed (text track unaffected): \(error.localizedDescription)")
                        self.renderDualTrackOverlay(fallbackSnapshot: snapshot)
                    }
                }
            }

            if skipsText {
                self.predictionTask = nil
                return
            }

            do {
                let result: (suggestions: [ReplySuggestion], reactions: [ReactionSuggestion], ask: String?, metrics: PredictionMetrics)
                switch provider {
                case .openRouter:
                    result = try await self.openRouter.predictReplies(
                        apiKey: openRouterApiKey ?? "",
                        baseURL: self.config.openRouterBaseURL,
                        model: self.config.normalizedOpenRouterModelId,
                        reasoningEffort: self.config.openRouterReasoningEffort,
                        systemInstruction: systemPrompt,
                        userPrompt: userPrompt,
                        jpegImageData: visualJPEG,
                        includeAsk: wantsAsk
                    )
                case .gemini:
                    result = try await self.gemini.predictReplies(
                        apiKey: geminiApiKey ?? "",
                        model: self.config.model,
                        systemInstruction: systemPrompt,
                        userPrompt: userPrompt,
                        jpegImageData: visualJPEG,
                        includeAsk: wantsAsk
                    )
                }
                guard gen == self.predictionGeneration, !Task.isCancelled, self.axMonitor.isLarkFrontmost else { return }

                // Zero waiting & zero cancelling of the independent reaction track!
                let earlyReactionMs = self.fastReactionContext?.latencyMs
                let endToEndLatencyMs = prepTotalMs + result.metrics.elapsedMs
                let stageTimings = PredictionStageTimings(
                    contextMs: contextMs,
                    visualMs: visualMs,
                    llmMs: result.metrics.elapsedMs,
                    reactionMs: earlyReactionMs
                )
                let incomingForSanitizer = Self.selectCleanIncomingSnippet(
                    messages: resolved.messages,
                    axFallback: snapshot.visibleMessages
                )
                let sanitized = SuggestionSanitizer.sanitize(
                    result.suggestions,
                    maxReplyChars: effectivePolicy.maxReplyChars,
                    incomingText: incomingForSanitizer,
                    limit: 3
                )
                let finalSuggestions = sanitized.isEmpty ? result.suggestions : sanitized

                self.predictionTask = nil
                self.fastReactionContext = nil
                self.lastLatencyMs = endToEndLatencyMs
                self.lastStageTimings = stageTimings
                self.lastPredictionAtByChat[effectiveConversationKey] = Date()

                let readyReactions = self.dualTrackState.reactions
                self.currentSuggestions = finalSuggestions
                self.dualTrackState.text = .ready(finalSuggestions, usedVisual: visualJPEG != nil)
                self.dualTrackState.ask = result.ask
                self.cache.set(
                    cacheKey,
                    suggestions: finalSuggestions,
                    reactions: readyReactions,
                    usedVisualContext: visualJPEG != nil,
                    ask: result.ask
                )
                if !resolved.isLastMessageFromSelf {
                    self.cache.setByFingerprint(
                        fpKey,
                        suggestions: finalSuggestions,
                        reactions: readyReactions,
                        usedVisualContext: visualJPEG != nil,
                        ask: result.ask,
                        chatId: resolved.chatId,
                        chatType: resolved.chatType,
                        lastMessageId: resolved.lastMessageId,
                        isOwnerMentioned: resolved.isOwnerMentioned,
                        threadId: resolved.threadId,
                        parentChatName: resolved.parentChatName
                    )
                }
                if self.dualTrackImpressionNotedGen != gen {
                    self.dualTrackImpressionNotedGen = gen
                    self.noteShown(key, chatId: resolved.chatId, chatType: resolved.chatType, policy: effectivePolicy, manual: manual)
                }
                self.recordTelemetryShown(
                    resolved: resolved,
                    axSnapshot: snapshot,
                    policyVersion: effectivePolicy.policyVersion,
                    triggerSource: manual ? "manual-live" : "auto-live",
                    pills: finalSuggestions.map(\.text),
                    shownReactions: readyReactions.map(\.emojiType),
                    latencyMs: endToEndLatencyMs,
                    modelName: self.config.model,
                    stageTimings: stageTimings
                )
                self.renderDualTrackOverlay(fallbackSnapshot: snapshot)
                AppLog.info("Text track ready source=\(swrHit != nil ? "swr-refresh-live" : "live") count=\(finalSuggestions.count) reactionsReady=\(readyReactions.count) reactionPending=\(self.dualTrackState.reaction == .loading) totalMs=\(endToEndLatencyMs) stages(ctx=\(contextMs)ms,vis=\(visualMs.map { "\($0)ms" } ?? "skip"),llm=\(result.metrics.elapsedMs)ms,rx=\(earlyReactionMs.map { "\($0)ms" } ?? "pending"))")
            } catch where CancellationCheck.isCancelled(error) {
                return
            } catch {
                guard gen == self.predictionGeneration else { return }
                self.predictionTask = nil
                self.dualTrackState.text = .failed
                // Dual-track telemetry completeness: if Track B droplets survive after Track A fails,
                // materialize the reaction-only shown event so dismiss/ignore/click is never leaked.
                if self.activeShownEventId == nil,
                   let fastCtx = self.fastReactionContext,
                   !self.dualTrackState.reactions.isEmpty {
                    let rxTimings = PredictionStageTimings(
                        contextMs: fastCtx.contextMs,
                        visualMs: fastCtx.visualMs,
                        llmMs: nil,
                        reactionMs: fastCtx.latencyMs
                    )
                    self.lastStageTimings = rxTimings
                    self.recordTelemetryRawShown(
                        policyVersion: fastCtx.policyVersion,
                        chatId: fastCtx.chatId,
                        chatName: fastCtx.chatName,
                        chatType: fastCtx.chatType,
                        triggerSource: "reaction-only",
                        lastIncomingMsgId: fastCtx.lastMessageId,
                        incomingText: fastCtx.incomingText,
                        pills: [],
                        shownReactions: self.dualTrackState.reactions.map(\.emojiType),
                        latencyMs: prepTotalMs + fastCtx.latencyMs,
                        modelName: fastCtx.modelName,
                        threadId: fastCtx.threadId,
                        stageTimings: rxTimings
                    )
                    self.fastReactionContext = nil
                }
                AppLog.error("Text track failed (reaction track unaffected): \(error.localizedDescription)")
                self.renderDualTrackOverlay(fallbackSnapshot: snapshot)
            }
        }
    }

    /// Predicts for the latest message once the cooldown ends. Uses `debounceTask`, so newer messages, typing,
    /// Return, dismissing and chat switches all replace or cancel it.
    private func retryAfterCooldown(_ remaining: TimeInterval) {
        cancelDebounce()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((max(0, remaining) + 0.05) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            guard let snapshot = self.currentSnapshot, !snapshot.chatName.isEmpty else { return }
            self.triggerPrediction(for: snapshot, manual: false, forceRefresh: false)
        }
    }

    private func renderDualTrackOverlay(fallbackSnapshot: AXChatSnapshot) {
        let nextState = dualTrackState.toOverlayDisplayState()
        if nextState == .hidden {
            AppLog.info("Overlay hide reason=dualTrackEmpty")
            overlay.hide()
        } else {
            let winFrame = axMonitor.latestWindowFrameCG.width > 50 ? axMonitor.latestWindowFrameCG : fallbackSnapshot.windowFrameCG
            let inputFrame = axMonitor.latestInputFrameCG ?? fallbackSnapshot.inputBoxFrameCG
            overlay.show(nextState, windowFrameCG: winFrame, inputBoxFrameCG: inputFrame)
        }
        syncHotkeyState()
        onStateChanged?()
    }

    private func showMockSuggestions(windowFrameCG: CGRect, inputBoxFrameCG: CGRect?) {
        let mocks = [
            ReplySuggestion(id: "mock-1", label: "确认", text: "收到，我这就看下"),
            ReplySuggestion(id: "mock-2", label: "追问", text: "这块具体影响范围确认了吗？"),
            ReplySuggestion(id: "mock-3", label: "推进", text: "等会儿拉个短会同步下结论"),
        ]
        currentSuggestions = mocks
        currentReactions = [
            ReactionSuggestion(emojiType: "THUMBSUP", label: "点赞"),
            ReactionSuggestion(emojiType: "OK", label: "收到"),
        ]
        currentReactionTargetMessageId = "mock_msg"
        currentContinuation = nil
        overlay.show(
            .suggestions(mocks, reactions: currentReactions, usedVisual: false),
            windowFrameCG: windowFrameCG,
            inputBoxFrameCG: inputBoxFrameCG
        )
        syncHotkeyState()
    }

    private func filterReactions(
        _ raw: [ReactionSuggestion],
        resolved: ResolvedChatContext,
        effectivePolicy: EffectiveChatPolicy
    ) -> [ReactionSuggestion] {
        guard config.emojiReactionsEnabled,
              effectivePolicy.reactionEnabled,
              !resolved.isLastMessageFromSelf,
              resolved.lastMessageId.hasPrefix("om_") else {
            return []
        }
        return Self.finalizeReactions(
            raw,
            chatType: resolved.chatType,
            lastMessageReactions: resolved.messages.last?.reactions ?? [],
            effectivePolicy: effectivePolicy
        )
    }

    private static func finalizeReactions(
        _ raw: [ReactionSuggestion],
        chatType: String,
        lastMessageReactions: [MessageReactionSummary],
        effectivePolicy: EffectiveChatPolicy
    ) -> [ReactionSuggestion] {
        let alreadySelfEmojis = Set(
            lastMessageReactions
                .filter(\.includesSelf)
                .compactMap { FeishuReactionCatalog.normalize($0.emojiType) }
        )
        let targetCount = min(3, max(1, effectivePolicy.maxReactions))
        var seen = Set<String>()
        var filtered: [ReactionSuggestion] = []

        func appendIfEligible(emojiType: String, label: String = "") {
            guard filtered.count < targetCount,
                  let norm = FeishuReactionCatalog.normalize(emojiType),
                  !alreadySelfEmojis.contains(norm),
                  seen.insert(norm).inserted else {
                return
            }
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            filtered.append(
                ReactionSuggestion(
                    emojiType: norm,
                    label: cleanLabel.isEmpty ? FeishuReactionCatalog.defaultLabel(for: norm) : cleanLabel
                )
            )
        }

        for item in raw {
            appendIfEligible(emojiType: item.emojiType, label: item.label)
            if filtered.count >= targetCount { break }
        }

        if effectivePolicy.alwaysShowReactions && filtered.count < targetCount {
            // 1. Safe colleague reactions on the latest message (follow-along priority).
            let colleagueSorted = lastMessageReactions
                .filter { !$0.includesSelf }
                .sorted { $0.count > $1.count }
            for rx in colleagueSorted {
                if filtered.count >= targetCount { break }
                guard let norm = FeishuReactionCatalog.normalize(rx.emojiType),
                      FeishuReactionCatalog.isAutoFollowAlongAllowed(norm) else {
                    continue
                }
                appendIfEligible(emojiType: norm)
            }
            // 2. Chat/global preferred emojis.
            for pref in effectivePolicy.preferredReactionEmojis {
                if filtered.count >= targetCount { break }
                appendIfEligible(emojiType: pref)
            }
            // 3. Chat-type curated defaults so every eligible chat reliably surfaces Top-N droplets.
            for spec in FeishuReactionCatalog.curatedSpecs(forChatType: chatType) {
                if filtered.count >= targetCount { break }
                appendIfEligible(emojiType: spec.emojiType)
            }
        }
        return filtered
    }

    private func adoptReaction(_ reaction: ReactionSuggestion) {
        AppLog.info("Reaction clicked emoji=\(reaction.emojiType) targetMsgId=\(currentReactionTargetMessageId.isEmpty ? "none" : String(currentReactionTargetMessageId.prefix(12)))")
        predictionGeneration &+= 1
        predictionTask?.cancel()
        predictionTask = nil
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        cancelDebounce()
        reactionFeedbackTask?.cancel()
        reactionFeedbackTask = nil
        pendingUndoReaction = nil

        let messageId = currentReactionTargetMessageId
        let isMock = config.mockMode && messageId == "mock_msg"
        guard isMock || messageId.hasPrefix("om_") else {
            fastReactionContext = nil
            overlay.show(
                .reactionFeedback(.failed(message: "未定位到目标消息 ID")),
                windowFrameCG: axMonitor.latestWindowFrameCG,
                inputBoxFrameCG: axMonitor.latestInputFrameCG
            )
            reactionFeedbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard !Task.isCancelled, let self else { return }
                self.reactionFeedbackTask = nil
                self.overlay.hide()
                self.syncHotkeyState()
            }
            return
        }

        finishImpression(.adopted)
        var eventId = activeShownEventId
        if eventId == nil, let fastCtx = fastReactionContext, !isMock {
            let newEventId = telemetryStore.recordShown(
                policyVersion: fastCtx.policyVersion,
                chatId: fastCtx.chatId,
                chatName: fastCtx.chatName,
                chatType: fastCtx.chatType,
                triggerSource: "fast-reaction",
                lastIncomingMsgId: fastCtx.lastMessageId,
                incomingText: fastCtx.incomingText,
                pills: [],
                shownReactions: currentReactions.map(\.emojiType),
                latencyMs: fastCtx.latencyMs,
                modelName: fastCtx.modelName,
                threadId: fastCtx.threadId,
                stageTimings: PredictionStageTimings(
                    contextMs: fastCtx.contextMs,
                    visualMs: fastCtx.visualMs,
                    llmMs: nil,
                    reactionMs: fastCtx.latencyMs
                )
            )
            eventId = newEventId
            activeShownEventId = newEventId
        }
        fastReactionContext = nil
        currentSuggestions = []
        currentReactions = []
        currentReactionTargetMessageId = ""
        let gen = predictionGeneration

        overlay.show(
            .reactionFeedback(.sending(emojiType: reaction.emojiType, glyph: reaction.displayGlyph)),
            windowFrameCG: axMonitor.latestWindowFrameCG,
            inputBoxFrameCG: axMonitor.latestInputFrameCG
        )
        syncHotkeyState()

        reactionFeedbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reactionId: String
                if isMock {
                    reactionId = "mock_rx"
                } else {
                    reactionId = try await self.contextProvider.addReaction(
                        messageId: messageId,
                        emojiType: reaction.emojiType
                    )
                }
                guard !Task.isCancelled else { return }
                if let eventId {
                    self.telemetryStore.recordReactionClicked(eventId: eventId, emojiType: reaction.emojiType)
                    self.refreshEvolutionState()
                }
                self.pendingUndoReaction = (eventId: eventId, messageId: messageId, reactionId: reactionId, emojiType: reaction.emojiType)
                AppLog.info("Added reaction emoji=\(reaction.emojiType) msgId=\(messageId) reactionId=\(reactionId)")

                self.overlay.show(
                    .reactionFeedback(
                        .applied(
                            messageId: messageId,
                            reactionId: reactionId,
                            emojiType: reaction.emojiType,
                            glyph: reaction.displayGlyph,
                            label: reaction.label
                        )
                    ),
                    windowFrameCG: self.axMonitor.latestWindowFrameCG,
                    inputBoxFrameCG: self.axMonitor.latestInputFrameCG
                )
                self.syncHotkeyState()

                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, gen == self.predictionGeneration else { return }
                self.reactionFeedbackTask = nil
                self.pendingUndoReaction = nil
                self.activeShownEventId = nil
                self.overlay.hide()
                self.syncHotkeyState()
            } catch where CancellationCheck.isCancelled(error) {
                return
            } catch {
                guard !Task.isCancelled, gen == self.predictionGeneration else { return }
                AppLog.error("Failed to add reaction emoji=\(reaction.emojiType): \(error.localizedDescription)")
                self.overlay.show(
                    .reactionFeedback(.failed(message: "表态发送失败")),
                    windowFrameCG: self.axMonitor.latestWindowFrameCG,
                    inputBoxFrameCG: self.axMonitor.latestInputFrameCG
                )
                try? await Task.sleep(nanoseconds: 2_400_000_000)
                guard !Task.isCancelled, gen == self.predictionGeneration else { return }
                self.reactionFeedbackTask = nil
                self.overlay.hide()
                self.syncHotkeyState()
            }
        }
    }

    private func undoReaction() {
        AppLog.info("Reaction undo requested")
        reactionFeedbackTask?.cancel()
        reactionFeedbackTask = nil
        guard let target = pendingUndoReaction else {
            overlay.hide()
            syncHotkeyState()
            return
        }
        pendingUndoReaction = nil
        if let eventId = target.eventId {
            telemetryStore.recordReactionUndone(eventId: eventId)
            refreshEvolutionState()
        }
        activeShownEventId = nil
        overlay.hide()
        syncHotkeyState()

        guard target.reactionId != "mock_rx" else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.contextProvider.deleteReaction(
                    messageId: target.messageId,
                    reactionId: target.reactionId
                )
                AppLog.info("Undid reaction emoji=\(target.emojiType) reactionId=\(target.reactionId)")
            } catch {
                AppLog.error("Failed to undo reaction reactionId=\(target.reactionId): \(error.localizedDescription)")
            }
        }
    }

    private func adoptSuggestion(_ suggestion: ReplySuggestion, shiftHeld: Bool) {
        // Read these before polling: the poll may already load the pills of the chat the user switched to.
        let epoch = suggestionsEpoch
        let shownEventId = activeShownEventId
        let idx = currentSuggestions.firstIndex(where: { $0.id == suggestion.id }) ?? 0
        guard isStillShowing(epoch: epoch) else {
            AppLog.info("Adopt skipped: conversation changed since the pills were shown")
            return
        }
        predictionGeneration &+= 1
        predictionTask?.cancel()
        predictionTask = nil
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        fastReactionContext = nil
        let shouldSend = AdoptPolicy.shouldSend(
            action: config.adoptAction,
            shiftHeld: shiftHeld,
            shiftClickSendEnabled: config.shiftClickSendEnabled
        )
        var pastedHandler: (() -> Void)?
        var sendResultHandler: ((Bool) -> Void)?
        let draftChatKey = currentDraftChatKey(for: currentSnapshot)
        if let eventId = shownEventId {
            let chosenText = suggestion.text
            pastedHandler = { [weak self, telemetryStore] in
                telemetryStore.recordPillClicked(
                    eventId: eventId,
                    chosenIndex: idx,
                    chosenText: chosenText,
                    shiftUsed: false
                )
                if !shouldSend {
                    self?.draftAdoptionTracker.beginTracking(
                        eventId: eventId,
                        chatKey: draftChatKey,
                        pastedText: chosenText
                    )
                } else {
                    self?.draftAdoptionTracker.reset()
                }
            }
            sendResultHandler = { [weak self, telemetryStore] sent in
                if sent {
                    telemetryStore.recordPillClicked(
                        eventId: eventId,
                        chosenIndex: idx,
                        chosenText: chosenText,
                        shiftUsed: true
                    )
                    Task { @MainActor [weak self] in
                        self?.draftAdoptionTracker.reset()
                        self?.recentSelfSendGuard.noteSent(chatKey: draftChatKey, draftText: chosenText)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.draftAdoptionTracker.beginTracking(
                            eventId: eventId,
                            chatKey: draftChatKey,
                            pastedText: chosenText
                        )
                    }
                }
            }
            activeShownEventId = nil
        }
        paster.paste(
            text: suggestion.text,
            intoLarkPid: axMonitor.currentLarkPid,
            inputElement: axMonitor.latestInputElement,
            inputBoxFrameCG: axMonitor.latestInputFrameCG,
            sendEnterAfterPaste: shouldSend,
            chatName: currentSnapshot?.chatName ?? "",
            isTargetCurrent: { [weak self] in self?.isStillShowing(epoch: epoch) ?? false },
            onPasted: pastedHandler,
            onSendResult: sendResultHandler
        )
        finishImpression(.adopted)
        currentSuggestions = []
        currentReactions = []
        overlay.hide()
        syncHotkeyState()
    }

    private func acceptContinuation(_ suffix: String) {
        let origin = continuationOrigin
        let isTargetCurrent = { [weak self] in
            guard let self else { return false }
            return self.isStillShowing(epoch: origin.epoch) && self.currentSnapshot?.draftText == origin.draft
        }
        guard currentContinuation == suffix, isTargetCurrent() else {
            AppLog.info("Continuation skipped: draft or conversation changed since it was shown")
            return
        }
        // Safety redline: Tab continuation ONLY pastes at the active caret (never clicks mid-box, never auto-sends).
        paster.paste(
            text: suffix,
            intoLarkPid: axMonitor.currentLarkPid,
            inputElement: axMonitor.latestInputElement,
            inputBoxFrameCG: axMonitor.latestInputFrameCG,
            sendEnterAfterPaste: false,
            preserveCaret: true,
            isTargetCurrent: isTargetCurrent
        )
        currentContinuation = nil
        overlay.hide()
        syncHotkeyState()
    }

    private func isDraftChatAllowed(_ snapshot: AXChatSnapshot) async -> Bool {
        if isSnapshotPreAllowed(snapshot).allowed { return true }
        if snapshot.isThread, let resolved = visibleChatContext, resolved.isThread {
            return isResolvedContextAllowed(resolved)
        }
        return await isAllowed(chatName: snapshot.parentChatName.isEmpty ? snapshot.chatName : snapshot.parentChatName)
    }

    /// Turns the keywords in the input box into one sentence. The draft only changes after the user accepts it.
    private func rewriteDraft(_ snapshot: AXChatSnapshot) {
        let epoch = conversation.epoch
        let draft = snapshot.draftText
        continuationEngine.cancel()
        currentContinuation = nil
        clearDraftRewrite()
        draftRewrite = (epoch, draft, nil)
        draftRewriteTask = Task { [weak self] in
            guard let self else { return }
            let isCurrent = { !Task.isCancelled && self.axMonitor.isLarkFrontmost && self.draftRewrite.map { $0.epoch == epoch && $0.draft == draft } ?? false }
            let allowed = await self.isDraftChatAllowed(snapshot)
            guard isCurrent() else { return }
            guard allowed else {
                AppLog.info("Skipped draft rewrite: chat not allowed by whitelist/mute policy")
                self.clearDraftRewrite()
                self.overlay.hide()
                self.syncHotkeyState()
                return
            }
            if let refusal = DraftComposer.refusal(draft: draft, hasRichContent: self.axMonitor.inputHasRichContent()) {
                await self.showDraftRewriteNote(refusal, snapshot: snapshot)
                return
            }
            self.showDraftRewrite(.working, snapshot: snapshot)
            do {
                let raw = try await self.requestSentence(for: snapshot)
                guard isCurrent() else { return }
                guard let sentence = DraftComposer.clean(raw, draft: draft) else {
                    await self.showDraftRewriteNote("没看懂这几个词，换个说法试试", snapshot: snapshot)
                    return
                }
                self.draftRewrite = (epoch, draft, sentence)
                self.showDraftRewrite(.ready(sentence), snapshot: snapshot)
                AppLog.info("Draft rewrite ready draftLen=\(draft.count) sentenceLen=\(sentence.count)")
            } catch {
                guard isCurrent(), !CancellationCheck.isCancelled(error) else { return }
                AppLog.error("Draft rewrite failed: \(error.localizedDescription)")
                await self.showDraftRewriteNote("这次没写出来，再按一次 ⌃⌥P 试试", snapshot: snapshot)
            }
        }
    }

    private func requestSentence(for snapshot: AXChatSnapshot) async throws -> String {
        if config.mockMode { return "\(snapshot.draftText)，你看行吗" }
        let owner = await contextProvider.currentOwnerProfile()
        let resolved = visibleChatContext
        let policy = activePolicy.effectivePolicy(
            forChatId: resolved?.chatId ?? "",
            chatName: snapshot.parentChatName.isEmpty ? snapshot.chatName : snapshot.parentChatName
        )
        let system = PromptBuilder.buildSentenceSystemInstruction(
            owner: owner, styleSamples: config.styleSamples + policy.extraStyleSamples, chatToneNote: policy.chatToneNote)
        let prompt = PromptBuilder.buildSentenceUserPrompt(
            chatName: snapshot.chatName, messages: resolved?.messages ?? Self.messagesOnScreen(snapshot),
            draftText: snapshot.draftText, owner: owner)
        switch config.mainModelProvider {
        case .openRouter:
            let key = try keychain.loadSecret(service: config.openRouterKeychainService, account: config.openRouterKeychainAccount)
            return try await openRouter.predictDraftText(
                task: .sentence, apiKey: key, baseURL: config.openRouterBaseURL, model: config.normalizedOpenRouterModelId,
                systemInstruction: system, userPrompt: prompt).text
        case .gemini:
            let key = try keychain.loadSecret(service: config.keychainService, account: config.keychainAccount)
            return try await gemini.predictDraftText(
                task: .sentence, apiKey: key, model: config.model, systemInstruction: system, userPrompt: prompt).text
        }
    }

    private func showDraftRewrite(_ state: DraftRewriteState, snapshot: AXChatSnapshot) {
        overlay.show(.draftRewrite(state), windowFrameCG: snapshot.windowFrameCG, inputBoxFrameCG: snapshot.inputBoxFrameCG)
        syncHotkeyState()
    }

    private func showDraftRewriteNote(_ note: String, snapshot: AXChatSnapshot) async {
        showDraftRewrite(.note(note), snapshot: snapshot)
        try? await Task.sleep(nanoseconds: 2_400_000_000)
        guard !Task.isCancelled else { return }
        clearDraftRewrite()
        overlay.hide()
        syncHotkeyState()
    }

    private func clearDraftRewrite() {
        draftRewriteTask?.cancel()
        draftRewriteTask = nil
        draftRewrite = nil
    }

    private func acceptDraftRewrite() {
        guard let rewrite = draftRewrite, let sentence = rewrite.sentence else { return }
        let isTargetCurrent = { [weak self] in
            guard let self else { return false }
            return self.isStillShowing(epoch: rewrite.epoch) && self.currentSnapshot?.draftText == rewrite.draft
        }
        guard isTargetCurrent() else {
            AppLog.info("Draft rewrite skipped: draft or conversation changed since it was shown")
            return
        }
        // Safety redline: replaces the draft only; sending stays with the user.
        paster.paste(
            text: sentence,
            intoLarkPid: axMonitor.currentLarkPid,
            inputElement: axMonitor.latestInputElement,
            inputBoxFrameCG: axMonitor.latestInputFrameCG,
            sendEnterAfterPaste: false,
            preserveCaret: true,
            replacingDraft: rewrite.draft,
            isTargetCurrent: isTargetCurrent,
            onPasted: { [weak self] in self?.continuationEngine.noteFinishedDraft(sentence) }
        )
        clearDraftRewrite()
        overlay.hide()
        syncHotkeyState()
    }

    private func handleLarkEnterPressed() {
        let snap = currentSnapshot
        let trimmedDraft = snap?.draftText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isInputFocused = snap?.isInputFocused ?? false
        // Guard against Enter in Cmd+K quick switcher, sidebar search, or modal dialogs when composer is unfocused & empty.
        guard isInputFocused || !trimmedDraft.isEmpty || draftAdoptionTracker.activeEventId != nil else {
            return
        }
        let chatKey = currentDraftChatKey(for: snap)
        if !trimmedDraft.isEmpty {
            recentSelfSendGuard.noteSent(chatKey: chatKey, draftText: trimmedDraft)
        }
        draftAdoptionTracker.noteEnterPressed(chatKey: chatKey)
        if let chatId = visibleChatContext?.chatId, !chatId.isEmpty {
            quietTracker.reset(chatId)
        }
        continuationEngine.cancel()
        currentContinuation = nil
        clearDraftRewrite()
        cancelDebounce()
        if reactionFeedbackTask == nil && (overlay.isVisible || predictionTask != nil || fastReactionTask != nil) {
            predictionGeneration &+= 1
            predictionTask?.cancel()
            predictionTask = nil
            fastReactionTask?.cancel()
            fastReactionTask = nil
            dualTrackState = DualTrackOverlayState()
            fastReactionContext = nil
            activeImpression = nil
            activeShownEventId = nil
            currentSuggestions = []
            currentReactions = []
            currentReactionTargetMessageId = ""
            overlay.hide()
            syncHotkeyState()
            AppLog.info("Overlay hidden immediately on Lark Enter send")
        }
    }

    private func currentDraftChatKey(for snapshot: AXChatSnapshot?) -> String {
        snapshot?.conversationKey ?? activeChatNameForTrigger
    }

    /// The fetched context, unless the user has moved on to another conversation since.
    private var visibleChatContext: ResolvedChatContext? {
        resolvedContextEpoch == conversation.epoch ? currentResolvedContext : nil
    }

    private static func messagesOnScreen(_ snapshot: AXChatSnapshot) -> [ChatMessage] {
        AXTextCleaner.filterRealMessageLines(snapshot.visibleMessages, chatName: snapshot.chatName).suffix(6).map {
            ChatMessage(id: "", chatId: "", senderId: "", senderName: "", senderType: "user", msgType: "text", text: $0, createdAt: 0)
        }
    }

    /// Re-reads Lark and checks that it still shows the conversation numbered `epoch`.
    private func isStillShowing(epoch: UInt64) -> Bool {
        guard axMonitor.pollNow() else { return false }
        return currentSnapshot.map { conversation.confirms(epoch, snapshot: $0) } ?? false
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return max(0, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }

    private func dismissCurrentOverlay() {
        if let eventId = activeShownEventId {
            telemetryStore.recordExplicitDismiss(eventId: eventId)
            activeShownEventId = nil
        }
        finishImpression(.dismissed)
        cancelDebounce()
        predictionTask?.cancel()
        predictionTask = nil
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        fastReactionContext = nil
        reactionFeedbackTask?.cancel()
        reactionFeedbackTask = nil
        pendingUndoReaction = nil
        continuationEngine.cancel()
        currentSuggestions = []
        currentReactions = []
        currentReactionTargetMessageId = ""
        currentContinuation = nil
        clearDraftRewrite()
        overlay.hide()
        syncHotkeyState()
    }

    private func cancelAllAndHide() {
        predictionGeneration &+= 1
        cancelDebounce()
        predictionTask?.cancel()
        predictionTask = nil
        parkedPills = nil
        fastReactionTask?.cancel()
        fastReactionTask = nil
        dualTrackState = DualTrackOverlayState()
        fastReactionContext = nil
        reactionFeedbackTask?.cancel()
        reactionFeedbackTask = nil
        pendingUndoReaction = nil
        continuationEngine.cancel()
        lastTriggeredFingerprint = ""
        activeChatNameForTrigger = ""
        activeTriggerWasThread = false
        lastThreadVisibleMessages = []
        selfMessageGate.reset()
        activeImpression = nil
        activeShownEventId = nil
        currentSuggestions = []
        currentReactions = []
        currentReactionTargetMessageId = ""
        currentContinuation = nil
        clearDraftRewrite()
        overlay.hide()
        syncHotkeyState()
    }

    // MARK: - Telemetry & Strategy Evolution

    private static func selectCleanIncomingSnippet(messages: [ChatMessage], axFallback: [String]) -> String {
        if let text = messages.last?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        let cleanLines = AXTextCleaner.filterRealMessageLines(axFallback)
        return cleanLines.last ?? ""
    }

    private func recordTelemetryShown(
        resolved: ResolvedChatContext,
        axSnapshot: AXChatSnapshot,
        policyVersion: Int,
        triggerSource: String,
        pills: [String],
        shownReactions: [String] = [],
        latencyMs: Int,
        modelName: String,
        stageTimings: PredictionStageTimings? = nil
    ) {
        let incoming = Self.selectCleanIncomingSnippet(
            messages: resolved.messages,
            axFallback: axSnapshot.visibleMessages
        )
        recordTelemetryRawShown(
            policyVersion: policyVersion,
            chatId: resolved.chatId,
            chatName: resolved.chatName,
            chatType: resolved.chatType,
            triggerSource: triggerSource,
            lastIncomingMsgId: resolved.lastMessageId,
            incomingText: incoming,
            pills: pills,
            shownReactions: shownReactions,
            latencyMs: latencyMs,
            modelName: modelName,
            threadId: resolved.threadId,
            stageTimings: stageTimings
        )
    }

    private func recordTelemetryRawShown(
        policyVersion: Int,
        chatId: String,
        chatName: String,
        chatType: String,
        triggerSource: String,
        lastIncomingMsgId: String,
        incomingText: String,
        pills: [String],
        shownReactions: [String] = [],
        latencyMs: Int,
        modelName: String,
        threadId: String? = nil,
        stageTimings: PredictionStageTimings? = nil
    ) {
        activeShownEventId = telemetryStore.recordShown(
            policyVersion: policyVersion,
            chatId: chatId,
            chatName: chatName,
            chatType: chatType,
            triggerSource: triggerSource,
            lastIncomingMsgId: lastIncomingMsgId,
            incomingText: incomingText,
            pills: pills,
            shownReactions: shownReactions,
            latencyMs: latencyMs,
            modelName: modelName,
            threadId: threadId,
            stageTimings: stageTimings
        )
        refreshEvolutionState()
    }

    private func startReconcileLoop() {
        reconcileLoopTask?.cancel()
        reconcileLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let self else { break }
                await self.reconcilePendingNow()
                await self.evaluateAutoEvolutionTrigger()
            }
        }
    }

    func reconcilePendingNow() async {
        let now = Date()
        let allPending = telemetryStore.fetchPendingReconciliation(olderThanSeconds: 0, now: now, limit: 2000)
        let pending = allPending.filter { now.timeIntervalSince($0.lastShownAt) >= 90 }.prefix(15)
        guard !pending.isEmpty else { return }

        let owner = await contextProvider.currentOwnerProfile()
        let apiKey: String? = (config.decisionSemanticGradingEnabled && !config.mockMode)
            ? (try? keychain.loadSecret(service: config.keychainService, account: config.keychainAccount))
            : nil
        var fetchedByChat: [String: [ChatMessage]] = [:]
        var matches: [String: ReconcileMatcher.Result] = [:]
        var consumed = telemetryStore.matchedSentMessageIds()
        var fetchedReactionsByMsg: [String: [MessageReactionRecord]] = [:]

        for item in pending {
            let fetchKey = "\(item.chatId)|\(item.threadId ?? "")"
            let messages: [ChatMessage]
            if let cachedMsgs = fetchedByChat[fetchKey] {
                messages = cachedMsgs
            } else {
                let liveMsgs = await contextProvider.fetchRecentMessagesDirect(
                    chatId: item.chatId,
                    threadId: item.threadId,
                    limit: 50
                )
                fetchedByChat[fetchKey] = liveMsgs
                messages = liveMsgs
                let group = allPending.filter { $0.chatId == item.chatId && $0.threadId == item.threadId }
                let groupMatches = ReconcileMatcher.match(
                    events: group,
                    messages: messages,
                    owner: owner,
                    consumed: consumed,
                    now: now
                )
                for (_, res) in groupMatches {
                    if case .matched(let reply) = res {
                        consumed.insert(reply.id)
                    }
                }
                matches.merge(groupMatches) { _, new in new }
            }

            let incomingMsg = messages.first(where: { $0.id == item.lastIncomingMsgId })
            // ER-2026-03 Part 2: Main-chat event whose incoming message spawned a thread (`incomingMsg.threadId`) ->
            // check inside that thread if the user replied via "Reply in Thread" instead of the main timeline.
            if item.threadId == nil,
               let spawnedTid = incomingMsg?.threadId?.trimmingCharacters(in: .whitespacesAndNewlines),
               spawnedTid.hasPrefix("omt_") || spawnedTid.hasPrefix("om_") {
                let currentResult = matches[item.eventId]
                let needsThreadCheck: Bool
                switch currentResult {
                case .matched, .superseded:
                    needsThreadCheck = false
                case .pending, .selectedUnverified, .unmatched, nil:
                    needsThreadCheck = true
                }
                if needsThreadCheck {
                    let threadKey = "\(item.chatId)|\(spawnedTid)"
                    let threadMsgs: [ChatMessage]
                    if let cachedThread = fetchedByChat[threadKey] {
                        threadMsgs = cachedThread
                    } else {
                        let liveThread = await contextProvider.fetchRecentMessagesDirect(
                            chatId: item.chatId,
                            threadId: spawnedTid,
                            limit: 20
                        )
                        fetchedByChat[threadKey] = liveThread
                        threadMsgs = liveThread
                    }
                    if !threadMsgs.isEmpty {
                        var combined = threadMsgs
                        if let incomingMsg, !combined.contains(where: { $0.id == incomingMsg.id }) {
                            combined.insert(incomingMsg, at: 0)
                        }
                        let threadMatches = ReconcileMatcher.match(
                            events: [item],
                            messages: combined,
                            owner: owner,
                            consumed: consumed,
                            now: now
                        )
                        if case .matched(let threadReply) = threadMatches[item.eventId] {
                            consumed.insert(threadReply.id)
                            matches[item.eventId] = .matched(threadReply)
                            AppLog.info("Reconciled main-chat event via spawned thread eventId=\(item.eventId) threadId=\(spawnedTid)")
                        }
                    }
                }
            }

            let ownerSent: ChatMessage?
            switch matches[item.eventId] {
            case .matched(let reply):
                ownerSent = reply
                self.quietTracker.reset(item.chatId)
            case .pending, nil: continue
            case .superseded:
                telemetryStore.markReconciled(eventId: item.eventId, actualSentText: nil, superseded: true, expected: item)
                continue
            case .selectedUnverified, .unmatched: ownerSent = nil
            }
            let window = ReconcileMatcher.window(item, incoming: incomingMsg)

            var actualUserReactions: [String] = []
            if item.lastIncomingMsgId.hasPrefix("om_") {
                let records: [MessageReactionRecord]
                if let cached = fetchedReactionsByMsg[item.lastIncomingMsgId] {
                    records = cached
                } else {
                    let live = await contextProvider.fetchMessageReactionsDirect(messageId: item.lastIncomingMsgId)
                    fetchedReactionsByMsg[item.lastIncomingMsgId] = live
                    records = live
                }
                let selfId = owner.selfId.trimmingCharacters(in: .whitespacesAndNewlines)
                if !selfId.isEmpty {
                    actualUserReactions = records
                        .filter { rec in
                            rec.operatorId == selfId &&
                            (rec.actionTime == 0 || (window.map { rec.actionTime >= $0.lowerBound - 2 && rec.actionTime <= $0.upperBound } ?? false))
                        }
                        .compactMap { rec in
                            let trimmed = rec.emojiType.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return nil }
                            return FeishuReactionCatalog.normalize(trimmed) ?? trimmed
                        }
                }
            }

            var semanticGrade: SemanticGradeResult? = nil
            if let apiKey,
               !item.pills.isEmpty,
               let actualText = ownerSent?.text.trimmingCharacters(in: .whitespacesAndNewlines),
               !actualText.isEmpty,
               !ReplyScopeClassifier.isNonTextPlaceholder(actualText),
               !ReplyScopeClassifier.isLongForm(actualText) {
                let effectiveIncoming: String = {
                    if let msgText = incomingMsg?.text.trimmingCharacters(in: .whitespacesAndNewlines), !msgText.isEmpty {
                        return msgText
                    }
                    return item.incomingSnippet
                }()
                do {
                    semanticGrade = try await gemini.gradeReplySemantics(
                        apiKey: apiKey,
                        model: config.decisionModel,
                        chatName: item.chatName,
                        chatType: item.chatType,
                        incomingSnippet: effectiveIncoming,
                        predictedPills: item.pills,
                        actualSentText: actualText
                    )
                } catch {
                    AppLog.error("Background semantic grading failed (falling back to Dice): \(error.localizedDescription)")
                }
            }

            telemetryStore.markReconciled(
                eventId: item.eventId,
                actualSentText: ownerSent?.text,
                actualUserReactions: actualUserReactions,
                semanticGrade: semanticGrade,
                matchedSentMsgId: ownerSent?.id,
                expected: item
            )
        }

        refreshEvolutionState()
        notifyStateChanged()
    }

    private func evaluateAutoEvolutionTrigger() async {
        guard config.strategyEvolutionEnabled, !config.mockMode, !isEvolutionRunning, isKeychainReady else {
            return
        }
        refreshEvolutionState()
        let score = telemetrySummary.versionScoreboard.first { $0.version == activePolicy.version }
        guard EvolutionGate.canAutoRun(score: score, effectiveSince: activePolicy.updatedAt,
                                       hasPendingProposal: evolutionRuns.contains { $0.proposalStatus == "pending" },
                                       lastAutoRun: telemetryStore.lastAutoEvolutionRunAt()) else { return }
        _ = await runStrategyEvolutionNow(triggerReason: score?.evaluable == true ? "auto:evaluable" : "auto:7days")
    }

    @discardableResult
    func runStrategyEvolutionNow(triggerReason: String = "manual") async -> StoredEvolutionRun? {
        guard !isEvolutionRunning else { return nil }
        isEvolutionRunning = true
        lastEvolutionError = nil
        notifyStateChanged()
        defer {
            isEvolutionRunning = false
            notifyStateChanged()
        }

        guard let apiKey = try? keychain.loadSecret(
            service: config.keychainService,
            account: config.keychainAccount
        ) else {
            cachedKeychainReady = false
            lastEvolutionError = "未找到 Keychain 中的 Gemini API 密钥"
            AppLog.error("Evolution aborted: Keychain API key missing")
            return nil
        }
        cachedKeychainReady = true

        refreshEvolutionState()
        let policy = activePolicy
        let summary = telemetrySummary
        let sufficient = summary.versionScoreboard.first { $0.version == policy.version }?.evaluable == true
        let owner = await contextProvider.currentOwnerProfile()
        let sysPrompt = StrategyExpertEngine.buildDiagnosisSystemInstruction()
        let userPrompt = StrategyExpertEngine.buildDiagnosisUserPrompt(
            summary: summary,
            policy: policy,
            owner: owner,
            triggerReason: triggerReason,
            snapshots: policyStore.recentSnapshots(),
            backlog: (try? String(contentsOf: backlogFileURL, encoding: .utf8)) ?? ""
        )

        do {
            let modelName = config.strategyExpertModel
            let thinkingLevel = GeminiClient.thinkingLevel(for: modelName)
            var result = try await gemini.diagnoseStrategy(
                apiKey: apiKey,
                model: modelName,
                systemInstruction: sysPrompt,
                userPrompt: userPrompt
            )

            func review(_ report: StrategyDiagnosisReport) -> ProposalReview? {
                guard let proposal = report.policyProposal, proposal.shouldUpdate else { return nil }
                return StrategyExpertEngine.validateProposalStructure(proposal, current: policy, sampleSufficient: sufficient)
            }
            let initialReview = review(result.report)
            let p1Global = result.report.policyProposal?.globalEdits?.count ?? -1
            let p1Chat = result.report.policyProposal?.chatEdits?.count ?? -1
            AppLog.info("Neon pass1 completed ms=\(result.latencyMs) thoughts=\(result.thoughtsTokens) valid=\(initialReview?.valid ?? true) errors=\(initialReview?.errors.count ?? 0) globalEdits=\(p1Global) chatEdits=\(p1Chat)")
            if let initial = initialReview, !initial.valid {
                AppLog.info("Neon proposal invalid (\(initial.errors.count)): \(initial.errors.joined(separator: "；")); running 1 auto-repair pass")
                let repairPrompt = StrategyExpertEngine.buildDiagnosisRepairPrompt(
                    originalUserPrompt: userPrompt, previousRawJSON: result.rawJSON, warnings: initial.errors
                )
                do {
                    let repaired = try await gemini.diagnoseStrategy(
                        apiKey: apiKey, model: modelName, systemInstruction: sysPrompt, userPrompt: repairPrompt
                    )
                    let repairedReview = review(repaired.report)
                    let remaining = repairedReview?.errors.count ?? 0
                    AppLog.info("Neon auto-repair completed ms=\(repaired.latencyMs) thoughts=\(repaired.thoughtsTokens) valid=\(repairedReview?.valid ?? true) remainingErrors=\(remaining)")
                    if (repairedReview?.valid ?? true) || remaining <= initial.errors.count {
                        result = repaired
                    }
                } catch {
                    AppLog.error("Neon auto-repair failed: \(error.localizedDescription)")
                }
            }

            var report = result.report
            report.insufficientSample = !sufficient
            let finalReview = review(report)
            let status = finalReview.map { $0.valid ? "pending" : "invalid" } ?? "none"
            let reportJSON = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
            let runId = UUID().uuidString
            let now = Date()
            let proposalsDir = URL(fileURLWithPath: config.strategyProposalsDir, isDirectory: true)
            let files = try StrategyExpertEngine.persistReport(
                report,
                runId: runId,
                createdAt: now,
                modelName: modelName,
                thinkingLevel: thinkingLevel,
                triggerReason: triggerReason,
                policyVersion: policy.version,
                summary: summary,
                proposalsDirectory: proposalsDir,
                review: finalReview
            )

            var digestSent = false
            if config.evolutionFeishuDigestEnabled && !config.mockMode {
                let md = StrategyExpertEngine.buildFeishuDigestMarkdown(
                    report: report,
                    summary: summary,
                    policyVersion: policy.version,
                    reportPath: files.reportURL.path,
                    backlogPath: files.backlogURL.path,
                    proposalInvalid: status == "invalid"
                )
                do {
                    try await contextProvider.sendOwnerDigest(
                        markdown: md,
                        idempotencyKey: "lp-evo-\(runId.prefix(24))"
                    )
                    digestSent = true
                } catch {
                    AppLog.error("Feishu self-digest failed: \(error.localizedDescription)")
                }
            }

            telemetryStore.saveEvolutionRun(
                runId: runId,
                createdAt: now,
                modelName: modelName,
                thinkingLevel: thinkingLevel,
                triggerReason: triggerReason,
                sampleCount: summary.reconciledTotal,
                policyVersion: policy.version,
                summary: (sufficient ? "" : "样本不足，仅供参考。") + report.summary,
                reportJSON: reportJSON,
                reportPath: files.reportURL.path,
                backlogPath: files.backlogURL.path,
                digestSent: digestSent,
                proposalStatus: status
            )

            AppLog.info("Neon diagnosis completed ms=\(result.latencyMs) thoughts=\(result.thoughtsTokens) status=\(status) reqs=\(result.report.engineeringRequirements.count)")
            refreshEvolutionState()
            return evolutionRuns.first(where: { $0.runId == runId })
        } catch {
            lastEvolutionError = "Neon 诊断失败：\(error.localizedDescription)"
            AppLog.error("Neon diagnosis failed: \(error.localizedDescription)")
            return nil
        }
    }

    func approveProposal(runId: String) -> Result<StrategyPolicy, Error> {
        refreshEvolutionState()
        guard let run = evolutionRuns.first(where: { $0.runId == runId }),
              run.proposalStatus == "pending",
              let proposal = run.report?.policyProposal,
              proposal.shouldUpdate else {
            return .failure(NSError(domain: "StrategyEvolution", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到可批准的 A 类策略提案"]))
        }

        let review = StrategyExpertEngine.validateProposalStructure(
            proposal, current: activePolicy, allowLegacy: true, sampleSufficient: run.report?.insufficientSample != true
        )
        guard review.valid, proposal.changes == nil || run.policyVersion == activePolicy.version else {
            telemetryStore.updateEvolutionProposalStatus(runId: runId, status: "invalid", appliedVersion: nil)
            refreshEvolutionState()
            return .failure(NSError(domain: "StrategyEvolution", code: 409, userInfo: [NSLocalizedDescriptionKey: "提案已失效或没有实际变更，请重新体检"]))
        }
        do {
            let next = try policyStore.applyNewVersion(
                review.candidate,
                updatedBy: "user-approved-neon",
                rationale: review.rationale
            )
            activePolicy = next
            cache.clear()
            telemetryStore.updateEvolutionProposalStatus(runId: runId, status: "approved", appliedVersion: next.version)
            refreshEvolutionState()
            notifyStateChanged()
            AppLog.info("Policy hot-updated to v\(next.version) via approved Neon proposal")
            return .success(next)
        } catch {
            return .failure(error)
        }
    }

    func dismissProposal(runId: String) {
        telemetryStore.updateEvolutionProposalStatus(runId: runId, status: "dismissed", appliedVersion: nil)
        refreshEvolutionState()
        notifyStateChanged()
    }

    func rollbackPolicy(toVersion targetVersion: Int? = nil) -> Result<StrategyPolicy, Error> {
        do {
            let restored = try policyStore.rollback(toVersion: targetVersion)
            activePolicy = restored
            cache.clear()
            refreshEvolutionState()
            notifyStateChanged()
            AppLog.info("Policy rolled back -> v\(restored.version)")
            return .success(restored)
        } catch {
            return .failure(error)
        }
    }

    func refreshEvolutionState() {
        activePolicy = policyStore.load()
        policyHistory = policyStore.listHistory()
        telemetrySummary = telemetryStore.buildSummary(
            activePolicyVersion: activePolicy.version, history: policyHistory,
            minInScope: config.evolutionMinInScopePerVersion, minImpressions: config.evolutionMinImpressionsPerVersion
        )
        let rows = telemetryStore.listEvolutionRunRows(limit: 20, includePending: true)
        let decoder = JSONDecoder()
        evolutionRuns = rows.map { row in
            let parsedReport = try? decoder.decode(StrategyDiagnosisReport.self, from: Data(row.reportJSON.utf8))
            return StoredEvolutionRun(
                runId: row.runId,
                createdAt: row.createdAt,
                modelName: row.modelName,
                thinkingLevel: row.thinkingLevel,
                triggerReason: row.triggerReason,
                sampleCount: row.sampleCount,
                policyVersion: row.policyVersion,
                summary: row.summary,
                report: parsedReport,
                reportPath: row.reportPath,
                backlogPath: row.backlogPath,
                digestSent: row.digestSent,
                proposalStatus: row.proposalStatus,
                appliedVersion: row.appliedVersion
            )
        }
    }

    func telemetrySummaryJSONData() -> Data {
        refreshEvolutionState()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(telemetrySummary)) ?? Data("{}".utf8)
    }

    func evolutionRunsSummaryJSONData() -> Data {
        refreshEvolutionState()
        struct Payload: Encodable {
            struct RunItem: Encodable {
                let runId: String
                let createdAt: String
                let modelName: String
                let policyVersion: Int
                let summary: String
                let proposalStatus: String
                let reportPath: String
                let backlogPath: String
            }
            let activePolicyVersion: Int
            let pendingProposals: Int
            let runs: [RunItem]
        }
        let iso = ISO8601DateFormatter()
        let payload = Payload(
            activePolicyVersion: activePolicy.version,
            pendingProposals: pendingProposalsCount,
            runs: evolutionRuns.map {
                Payload.RunItem(
                    runId: $0.runId,
                    createdAt: iso.string(from: $0.createdAt),
                    modelName: $0.modelName,
                    policyVersion: $0.policyVersion,
                    summary: $0.summary,
                    proposalStatus: $0.proposalStatus,
                    reportPath: $0.reportPath,
                    backlogPath: $0.backlogPath
                )
            }
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(payload)) ?? Data("{}".utf8)
    }

    private func syncHotkeyState() {
        hotkeys.updateState(
            enabled: config.enabled,
            isLarkFrontmost: axMonitor.isLarkFrontmost,
            isOverlayVisible: overlay.isVisible,
            suggestionCount: currentSuggestions.count,
            isContinuationVisible: currentContinuation != nil || draftRewrite?.sentence != nil
        )
    }
}
