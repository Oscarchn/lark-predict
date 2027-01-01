import CoreGraphics
import Foundation

/// A single predicted reply suggestion displayed as a clickable pill.
public struct ReplySuggestion: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let text: String

    public init(id: String = UUID().uuidString, label: String, text: String) {
        self.id = id
        self.label = label
        self.text = text
    }
}

/// `FeishuReactionCatalog` now lives in `FeishuReactionCatalog.swift` (182 official codes + 42 curated active pool).

/// Root-cause category returned by `gemini-decision-1` during 90s background semantic grading.
public enum SemanticMissCategory: String, Codable, Equatable, Sendable, CaseIterable {
    case semanticHit = "semantic_hit"
    case nonTextSticker = "non_text_sticker"
    case longFormEssay = "long_form_essay"
    case reconcileMismatch = "reconcile_mismatch"
    case wrongDirectionOrDecision = "wrong_direction_or_decision"
    case missingExternalFact = "missing_external_fact"

    public var displayLabel: String {
        switch self {
        case .semanticHit: return "语义命中"
        case .nonTextSticker: return "纯表情包"
        case .longFormEssay: return "长文小作文"
        case .reconcileMismatch: return "对答案错位"
        case .wrongDirectionOrDecision: return "方向/决策猜反"
        case .missingExternalFact: return "缺外部事实"
        }
    }
}

/// Result of `gemini-decision-1` semantic ground-truth grading (0 output tokens).
public struct SemanticGradeResult: Codable, Equatable, Sendable {
    public let semanticScore: Double
    public let noiseOrMismatchProbability: Double
    public let category: SemanticMissCategory
    public let categoryConfidence: Double
    public let elapsedMs: Int
    public let inputTokens: Int

    public init(
        semanticScore: Double,
        noiseOrMismatchProbability: Double,
        category: SemanticMissCategory,
        categoryConfidence: Double = 0,
        elapsedMs: Int = 0,
        inputTokens: Int = 0
    ) {
        self.semanticScore = semanticScore
        self.noiseOrMismatchProbability = noiseOrMismatchProbability
        self.category = category
        self.categoryConfidence = categoryConfidence
        self.elapsedMs = elapsedMs
        self.inputTokens = inputTokens
    }
}

/// Result of `gemini-decision-1` fast-path reaction decision (0 output tokens).
public struct DecisionReactionResult: Equatable, Sendable {
    public let shouldShowProbability: Double
    public let threshold: Double
    public let rankedEmojis: [(emojiType: String, probability: Double)]
    public let selectedReactions: [ReactionSuggestion]
    public let elapsedMs: Int
    public let inputTokens: Int

    public init(
        shouldShowProbability: Double,
        threshold: Double,
        rankedEmojis: [(emojiType: String, probability: Double)],
        selectedReactions: [ReactionSuggestion],
        elapsedMs: Int,
        inputTokens: Int
    ) {
        self.shouldShowProbability = shouldShowProbability
        self.threshold = threshold
        self.rankedEmojis = rankedEmojis
        self.selectedReactions = selectedReactions
        self.elapsedMs = elapsedMs
        self.inputTokens = inputTokens
    }

    public static func == (lhs: DecisionReactionResult, rhs: DecisionReactionResult) -> Bool {
        lhs.shouldShowProbability == rhs.shouldShowProbability &&
            lhs.threshold == rhs.threshold &&
            lhs.selectedReactions == rhs.selectedReactions &&
            lhs.elapsedMs == rhs.elapsedMs &&
            lhs.inputTokens == rhs.inputTokens &&
            lhs.rankedEmojis.count == rhs.rankedEmojis.count &&
            zip(lhs.rankedEmojis, rhs.rankedEmojis).allSatisfy { $0.emojiType == $1.emojiType && $0.probability == $1.probability }
    }
}

public struct ReactionSuggestion: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let emojiType: String
    public let displayGlyph: String
    public let label: String

    public init(id: String? = nil, emojiType: String, displayGlyph: String? = nil, label: String? = nil) {
        let canonical = FeishuReactionCatalog.normalize(emojiType) ?? emojiType
        self.emojiType = canonical
        self.displayGlyph = displayGlyph ?? FeishuReactionCatalog.glyph(for: canonical)
        let cleanLabel = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = cleanLabel.isEmpty ? FeishuReactionCatalog.defaultLabel(for: canonical) : String(cleanLabel.prefix(8))
        self.id = id ?? "rx-\(canonical)"
    }
}

public struct MessageReactionSummary: Codable, Equatable, Sendable {
    public let emojiType: String
    public let count: Int
    public let includesSelf: Bool

    public init(emojiType: String, count: Int, includesSelf: Bool = false) {
        self.emojiType = FeishuReactionCatalog.normalize(emojiType) ?? emojiType
        self.count = max(1, count)
        self.includesSelf = includesSelf
    }
}

public struct MessageReactionRecord: Codable, Equatable, Sendable {
    public let reactionId: String
    public let emojiType: String
    public let operatorId: String
    public let operatorType: String
    public let actionTime: TimeInterval

    public init(
        reactionId: String,
        emojiType: String,
        operatorId: String,
        operatorType: String,
        actionTime: TimeInterval
    ) {
        self.reactionId = reactionId
        self.emojiType = FeishuReactionCatalog.normalize(emojiType) ?? emojiType
        self.operatorId = operatorId
        self.operatorType = operatorType
        self.actionTime = actionTime
    }
}

public enum ReactionFeedbackState: Equatable, Sendable {
    case sending(emojiType: String, glyph: String)
    case applied(messageId: String, reactionId: String, emojiType: String, glyph: String, label: String)
    case failed(message: String)
}

/// Normalized Lark chat message used for prompt construction and self-message detection.
public struct ChatMessage: Codable, Equatable, Sendable {
    public let id: String
    public let chatId: String
    public let senderId: String
    public let senderName: String
    public let senderType: String
    public let msgType: String
    public let text: String
    public let createdAt: TimeInterval
    public let isMediaOrCard: Bool
    public let reactions: [MessageReactionSummary]
    public let threadId: String?

    public init(
        id: String,
        chatId: String,
        senderId: String,
        senderName: String,
        senderType: String,
        msgType: String,
        text: String,
        createdAt: TimeInterval,
        isMediaOrCard: Bool = false,
        reactions: [MessageReactionSummary] = [],
        threadId: String? = nil
    ) {
        self.id = id
        self.chatId = chatId
        self.senderId = senderId
        self.senderName = senderName
        self.senderType = senderType
        self.msgType = msgType
        self.text = text
        self.createdAt = createdAt
        self.isMediaOrCard = isMediaOrCard
        self.reactions = reactions
        self.threadId = threadId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.chatId = try c.decode(String.self, forKey: .chatId)
        self.senderId = try c.decode(String.self, forKey: .senderId)
        self.senderName = try c.decode(String.self, forKey: .senderName)
        self.senderType = try c.decode(String.self, forKey: .senderType)
        self.msgType = try c.decode(String.self, forKey: .msgType)
        self.text = try c.decode(String.self, forKey: .text)
        self.createdAt = try c.decode(TimeInterval.self, forKey: .createdAt)
        self.isMediaOrCard = try c.decodeIfPresent(Bool.self, forKey: .isMediaOrCard) ?? false
        self.reactions = try c.decodeIfPresent([MessageReactionSummary].self, forKey: .reactions) ?? []
        self.threadId = try c.decodeIfPresent(String.self, forKey: .threadId)
    }
}

/// Snapshot of the active Lark chat extracted via macOS Accessibility API.
public struct AXChatSnapshot: Equatable, Sendable {
    public let windowFrameCG: CGRect
    public let inputBoxFrameCG: CGRect?
    public let chatName: String
    public let draftText: String
    public let isInputFocused: Bool
    public let visibleMessages: [String]
    public let hasRecentMediaOrCard: Bool
    public let contentFingerprint: String
    public let isThread: Bool
    public let parentChatName: String

    public init(
        windowFrameCG: CGRect,
        inputBoxFrameCG: CGRect?,
        chatName: String,
        draftText: String,
        isInputFocused: Bool,
        visibleMessages: [String],
        hasRecentMediaOrCard: Bool,
        contentFingerprint: String,
        isThread: Bool = false,
        parentChatName: String = ""
    ) {
        self.windowFrameCG = windowFrameCG
        self.inputBoxFrameCG = inputBoxFrameCG
        self.chatName = chatName
        self.draftText = draftText
        self.isInputFocused = isInputFocused
        self.visibleMessages = visibleMessages
        self.hasRecentMediaOrCard = hasRecentMediaOrCard
        self.contentFingerprint = contentFingerprint
        self.isThread = isThread
        self.parentChatName = parentChatName
    }
}

/// Owner identity and context loaded from the existing Feishu automation configuration.
public struct OwnerProfile: Codable, Equatable, Sendable {
    public var selfId: String
    public var selfName: String
    public var selfAliases: [String]
    public var ownerContext: String

    public init(
        selfId: String = "",
        selfName: String = "",
        selfAliases: [String] = [],
        ownerContext: String = ""
    ) {
        self.selfId = selfId
        self.selfName = selfName
        self.selfAliases = selfAliases
        self.ownerContext = ownerContext
    }

    /// Without an id or a name, none of the user's own messages can be recognised.
    public var isIdentified: Bool {
        !([selfId, selfName] + selfAliases).allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Ids decide when both sides have one. Otherwise the whole name must match: a colleague's name may contain the user's.
    public func isSelf(senderId: String, senderName: String) -> Bool {
        let ownId = selfId.trimmingCharacters(in: .whitespacesAndNewlines)
        let otherId = senderId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ownId.isEmpty, !otherId.isEmpty { return ownId == otherId }

        let name = senderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return false }
        let ownNames = Set(([selfName] + selfAliases).flatMap { own in
            [own.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
                + ContextProvider.singlePersonNameVariants(own.lowercased())
        })
        if ownNames.contains(name) { return true }
        // "Alex Lin (林明)": every part has to be the user's, "Alex (王强)" only shares the first one.
        let parts = ContextProvider.singlePersonNameVariants(name).dropFirst()
        return !parts.isEmpty && ownNames.isSuperset(of: parts)
    }

    /// Whether `text` mentions the user or everyone. "@Alexandra" does not mention "Alex".
    public func isMentioned(in text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("@所有人") { return true }
        let names = (["all", selfName] + selfAliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return names.contains { name in
            let endsInLetter = name.last?.isLetter == true || name.last?.isNumber == true
            var rest = lower[...]
            while let match = rest.range(of: "@" + name) {
                rest = rest[match.upperBound...]
                guard endsInLetter, let next = rest.first, next.isLetter || next.isNumber else { return true }
            }
            return false
        }
    }
}

/// Stage-by-stage latency breakdown for a single prediction cycle (`ENG-002`).
public struct PredictionStageTimings: Codable, Equatable, Sendable {
    public let contextMs: Int?
    public let visualMs: Int?
    public let llmMs: Int?
    public let reactionMs: Int?

    public init(
        contextMs: Int? = nil,
        visualMs: Int? = nil,
        llmMs: Int? = nil,
        reactionMs: Int? = nil
    ) {
        self.contextMs = contextMs.map { max(0, $0) }
        self.visualMs = visualMs.map { max(0, $0) }
        self.llmMs = llmMs.map { max(0, $0) }
        self.reactionMs = reactionMs.map { max(0, $0) }
    }

    public var hasAny: Bool {
        contextMs != nil || visualMs != nil || llmMs != nil || reactionMs != nil
    }
}

/// Performance and token telemetry for a single Gemini inference request (never includes message text or secrets).
public struct PredictionMetrics: Codable, Equatable, Sendable {
    public let model: String
    public let thinkingLevel: String
    public let elapsedMs: Int
    public let httpStatus: Int
    public let promptTokens: Int
    public let thoughtsTokens: Int
    public let candidateTokens: Int
    public let usedVisualContext: Bool

    public init(
        model: String,
        thinkingLevel: String,
        elapsedMs: Int,
        httpStatus: Int,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int,
        usedVisualContext: Bool
    ) {
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.elapsedMs = elapsedMs
        self.httpStatus = httpStatus
        self.promptTokens = promptTokens
        self.thoughtsTokens = thoughtsTokens
        self.candidateTokens = candidateTokens
        self.usedVisualContext = usedVisualContext
    }
}

/// Shared cancellation predicate recognizing both Swift `CancellationError` and `URLError.cancelled`.
public enum CancellationCheck {
    public static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlErr = error as? URLError, urlErr.code == .cancelled { return true }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }
}

/// Independent status of the text suggestion track.
public enum TextTrackState: Equatable, Sendable {
    case idle
    case loading
    case ready([ReplySuggestion], usedVisual: Bool)
    case failed
}

/// Independent status of the emoji reaction droplet track.
public enum ReactionTrackState: Equatable, Sendable {
    case disabled
    case loading
    case ready([ReactionSuggestion])
    case failed
}

/// Decoupled dual-track state allowing text suggestions and reaction droplets
/// to arrive, render, and fail independently without blocking or cancelling each other.
public struct DualTrackOverlayState: Equatable, Sendable {
    public var text: TextTrackState
    public var reaction: ReactionTrackState
    /// What the other side wants, for long messages. Shown with the text pills.
    public var ask: String?

    public init(text: TextTrackState = .idle, reaction: ReactionTrackState = .disabled, ask: String? = nil) {
        self.text = text
        self.reaction = reaction
        self.ask = ask
    }

    public var suggestions: [ReplySuggestion] {
        if case .ready(let items, _) = text { return items }
        return []
    }

    public var reactions: [ReactionSuggestion] {
        if case .ready(let items) = reaction { return items }
        return []
    }

    public var usedVisual: Bool {
        if case .ready(_, let vis) = text { return vis }
        return false
    }

    public var isAnyLoading: Bool {
        text == .loading || reaction == .loading
    }

    public var isVisible: Bool {
        toOverlayDisplayState() != .hidden
    }

    public func toOverlayDisplayState() -> OverlayDisplayState {
        let readyReactions = reactions
        let reactionLoading = (reaction == .loading)

        switch text {
        case .ready(let items, let vis) where !items.isEmpty:
            return .suggestions(items, reactions: readyReactions, usedVisual: vis, reactionsLoading: reactionLoading, ask: ask)
        case .loading:
            if !readyReactions.isEmpty {
                return .loadingWithReactions(readyReactions)
            }
            return .loading
        case .idle, .failed, .ready:
            if !readyReactions.isEmpty {
                return .suggestions([], reactions: readyReactions, usedVisual: false, reactionsLoading: false)
            }
            if reactionLoading {
                return .loading
            }
            return .hidden
        }
    }
}

/// Progress of turning a keyword draft into one sentence.
public enum DraftRewriteState: Equatable, Sendable {
    case working
    case ready(String)
    /// Why there is no sentence.
    case note(String)
}

/// Overlay display state rendered by `OverlayPanelController`.
public enum OverlayDisplayState: Equatable, Sendable {
    case hidden
    case loading
    case loadingWithReactions([ReactionSuggestion])
    case suggestions([ReplySuggestion], reactions: [ReactionSuggestion] = [], usedVisual: Bool, reactionsLoading: Bool = false, ask: String? = nil)
    case continuation(String)
    case draftRewrite(DraftRewriteState)
    case reactionFeedback(ReactionFeedbackState)
}

/// Manages self-last suppression:
/// - Any automatic prediction when the latest message is from self is suppressed (both on chat switch and in-chat sends).
/// - Explicit manual triggers (e.g. `⌃⌥P` or refresh) remain allowed to generate follow-up suggestions.
/// - Remembers fingerprints confirmed to end with a self message so re-entering avoids flashing a loading pill.
public struct SelfMessageGate: Equatable, Sendable {
    public private(set) var activeChatKey: String = ""
    private var knownSelfLastFingerprints: Set<String> = []
    private var knownSelfLastOrder: [String] = []
    private let maxKnownFingerprints: Int = 128

    public init() {}

    public mutating func noteChatEntered(_ chatKey: String) {
        activeChatKey = chatKey
    }

    public mutating func reset() {
        activeChatKey = ""
    }

    public mutating func noteKnownSelfLast(fingerprint: String) {
        guard PredictionCache.isUsableFingerprint(fingerprint) else { return }
        if knownSelfLastFingerprints.insert(fingerprint).inserted {
            knownSelfLastOrder.append(fingerprint)
            while knownSelfLastOrder.count > maxKnownFingerprints {
                let evicted = knownSelfLastOrder.removeFirst()
                knownSelfLastFingerprints.remove(evicted)
            }
        }
    }

    public mutating func clearKnownSelfLast(fingerprint: String) {
        if knownSelfLastFingerprints.remove(fingerprint) != nil {
            knownSelfLastOrder.removeAll { $0 == fingerprint }
        }
    }

    public func isKnownSelfLast(fingerprint: String) -> Bool {
        guard PredictionCache.isUsableFingerprint(fingerprint) else { return false }
        return knownSelfLastFingerprints.contains(fingerprint)
    }

    public mutating func shouldSuppressAutoPrediction(
        chatKey: String,
        lastMessageId: String,
        isLastMessageFromSelf: Bool,
        manual: Bool
    ) -> Bool {
        if manual {
            return false
        }
        return isLastMessageFromSelf
    }
}

/// Active LLM provider for main reply prediction.
public enum MainModelProvider: String, Codable, Equatable, Sendable {
    case gemini
    case openRouter = "openrouter"

    public static func detect(for model: String) -> MainModelProvider {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.contains("/") || trimmed.contains(":free") || trimmed.hasPrefix("muse-") {
            return .openRouter
        }
        return .gemini
    }
}

/// What happens after the user picks a suggestion pill.
public enum AdoptAction: String, Codable, Equatable, Sendable {
    case fill
    case send
}

/// Pure decision helpers for adopting a suggestion (unit-tested; no side effects).
public enum AdoptPolicy {
    public enum SendGuard: Equatable, Sendable { case send, wait, abort }

    /// Whether adopting should press Enter after pasting.
    public static func shouldSend(action: AdoptAction, shiftHeld: Bool, shiftClickSendEnabled: Bool) -> Bool {
        switch action {
        case .fill: return shiftClickSendEnabled && shiftHeld
        case .send: return !shiftHeld
        }
    }

    /// Post-paste safety check. `draftAfterPaste` is the unsent draft currently read from the input box
    /// (nil = unreadable). Only `.send` may press Enter.
    public static func sendGuard(draftAfterPaste: String?, pastedText: String) -> SendGuard {
        let pasted = AXTextCleaner.stripInvisible(pastedText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else { return .abort }
        guard let draftAfterPaste else { return .wait }
        let draft = AXTextCleaner.stripInvisible(draftAfterPaste).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return .wait }
        return draft == pasted ? .send : .abort
    }
}

/// Persistent user configuration stored at `~/.config/lark-predict/config.json`.
public struct LarkPredictConfig: Codable, Equatable, Sendable {
    public static let openRouterMuseEmberFreeModel = "meta/muse-ember-1.1:free"
    public static let defaultOpenRouterBaseURL = "https://openrouter.ai/api/v1"
    public static let defaultOpenRouterKeychainService = "LarkPredict.OPENROUTER_API_KEY"
    public static let defaultOpenRouterKeychainAccount = "LarkPredict"

    public var enabled: Bool
    public var model: String
    public var continuationModel: String
    public var keychainService: String
    public var keychainAccount: String
    public var openRouterBaseURL: String
    public var openRouterKeychainService: String
    public var openRouterKeychainAccount: String
    public var openRouterReasoningEffort: String
    public var larkBundleIds: [String]
    public var inboxSqlitePath: String
    public var feishuConfigPath: String
    public var larkCliPath: String
    public var visualFallbackEnabled: Bool
    public var typingContinuationEnabled: Bool
    public var askLineEnabled: Bool
    public var typingPauseMs: Int
    public var shiftClickSendEnabled: Bool
    public var adoptAction: AdoptAction
    public var mockMode: Bool
    public var whitelistOnly: Bool
    public var allowedChats: [String]
    public var mutedChats: [String]
    public var styleSamples: [String]
    public var ownerContextOverride: String
    public var overlayVerticalOffset: Double
    public var controlPort: Int
    public var strategyEvolutionEnabled: Bool
    public var strategyExpertModel: String
    public var evolutionMinSamples: Int
    public var evolutionMinInScopePerVersion: Int
    public var evolutionMinImpressionsPerVersion: Int
    public var evolutionDailyHour: Int
    public var evolutionFeishuDigestEnabled: Bool
    public var strategyProposalsDir: String
    public var emojiReactionsEnabled: Bool
    public var decisionModel: String
    public var decisionFastReactionsEnabled: Bool
    public var decisionSemanticGradingEnabled: Bool
    /// Records the decision model's "needs a reply" judgement without changing the overlay. Off by default.
    public var replyNeedShadowEnabled: Bool
    public var skippedUpdateVersion: String
    public var lastNotifiedUpdateVersion: String

    public var mainModelProvider: MainModelProvider {
        MainModelProvider.detect(for: model)
    }

    public var normalizedOpenRouterModelId: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Self.openRouterMuseEmberFreeModel
        }
        let lower = trimmed.lowercased()
        if lower == "muse-ember-1.1-free" || lower == "opencode/muse-ember-1.1-free" {
            return Self.openRouterMuseEmberFreeModel
        }
        return trimmed
    }

    public init(
        enabled: Bool = true,
        model: String = "gemini-4-hydrogen",
        continuationModel: String = "gemini-3.5-flash-lite",
        keychainService: String = "LarkPredict.GEMINI_API_KEY",
        keychainAccount: String = "LarkPredict",
        openRouterBaseURL: String = LarkPredictConfig.defaultOpenRouterBaseURL,
        openRouterKeychainService: String = LarkPredictConfig.defaultOpenRouterKeychainService,
        openRouterKeychainAccount: String = LarkPredictConfig.defaultOpenRouterKeychainAccount,
        openRouterReasoningEffort: String = "low",
        larkBundleIds: [String] = [
            "com.bytedance.macos.feishu",
            "com.bytedance.lark",
            "com.electron.lark",
        ],
        inboxSqlitePath: String = LarkPredictConfig.defaultInboxSqlitePath,
        feishuConfigPath: String = LarkPredictConfig.defaultFeishuConfigPath,
        larkCliPath: String = "/opt/homebrew/bin/lark-cli",
        visualFallbackEnabled: Bool = true,
        typingContinuationEnabled: Bool = true,
        askLineEnabled: Bool = true,
        typingPauseMs: Int = 400,
        shiftClickSendEnabled: Bool = false,
        adoptAction: AdoptAction = .fill,
        mockMode: Bool = false,
        whitelistOnly: Bool = true,
        allowedChats: [String] = [],
        mutedChats: [String] = [],
        styleSamples: [String] = [],
        ownerContextOverride: String = "",
        overlayVerticalOffset: Double = 3,
        controlPort: Int = 43912,
        strategyEvolutionEnabled: Bool = true,
        strategyExpertModel: String = "gemini-4-neon",
        evolutionMinSamples: Int = 25,
        evolutionMinInScopePerVersion: Int = 20,
        evolutionMinImpressionsPerVersion: Int = 60,
        evolutionDailyHour: Int = 22,
        evolutionFeishuDigestEnabled: Bool = true,
        strategyProposalsDir: String = LarkPredictConfig.defaultStrategyProposalsDir,
        emojiReactionsEnabled: Bool = true,
        decisionModel: String = "gemini-decision-1",
        decisionFastReactionsEnabled: Bool = true,
        decisionSemanticGradingEnabled: Bool = true,
        replyNeedShadowEnabled: Bool = false,
        skippedUpdateVersion: String = "",
        lastNotifiedUpdateVersion: String = ""
    ) {
        self.enabled = enabled
        self.model = model
        self.continuationModel = continuationModel
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
        self.openRouterBaseURL = openRouterBaseURL
        self.openRouterKeychainService = openRouterKeychainService
        self.openRouterKeychainAccount = openRouterKeychainAccount
        self.openRouterReasoningEffort = openRouterReasoningEffort
        self.larkBundleIds = larkBundleIds
        self.inboxSqlitePath = inboxSqlitePath
        self.feishuConfigPath = feishuConfigPath
        self.larkCliPath = larkCliPath
        self.visualFallbackEnabled = visualFallbackEnabled
        self.typingContinuationEnabled = typingContinuationEnabled
        self.askLineEnabled = askLineEnabled
        self.typingPauseMs = typingPauseMs
        self.shiftClickSendEnabled = shiftClickSendEnabled
        self.adoptAction = adoptAction
        self.mockMode = mockMode
        self.whitelistOnly = whitelistOnly
        self.allowedChats = allowedChats
        self.mutedChats = mutedChats
        self.styleSamples = styleSamples
        self.ownerContextOverride = ownerContextOverride
        self.overlayVerticalOffset = overlayVerticalOffset
        self.controlPort = controlPort
        self.strategyEvolutionEnabled = strategyEvolutionEnabled
        self.strategyExpertModel = strategyExpertModel
        self.evolutionMinSamples = evolutionMinSamples
        self.evolutionMinInScopePerVersion = max(1, evolutionMinInScopePerVersion)
        self.evolutionMinImpressionsPerVersion = max(1, evolutionMinImpressionsPerVersion)
        self.evolutionDailyHour = evolutionDailyHour
        self.evolutionFeishuDigestEnabled = evolutionFeishuDigestEnabled
        self.strategyProposalsDir = strategyProposalsDir
        self.emojiReactionsEnabled = emojiReactionsEnabled
        self.decisionModel = decisionModel
        self.decisionFastReactionsEnabled = decisionFastReactionsEnabled
        self.decisionSemanticGradingEnabled = decisionSemanticGradingEnabled
        self.replyNeedShadowEnabled = replyNeedShadowEnabled
        self.skippedUpdateVersion = skippedUpdateVersion
        self.lastNotifiedUpdateVersion = lastNotifiedUpdateVersion
    }

    public static var defaultStrategyProposalsDir: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/strategy-proposals").path
    }

    public static var defaultInboxSqlitePath: String {
        ""
    }

    public static var defaultFeishuConfigPath: String {
        ""
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LarkPredictConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        continuationModel = try c.decodeIfPresent(String.self, forKey: .continuationModel) ?? d.continuationModel
        keychainService = try c.decodeIfPresent(String.self, forKey: .keychainService) ?? d.keychainService
        keychainAccount = try c.decodeIfPresent(String.self, forKey: .keychainAccount) ?? d.keychainAccount
        openRouterBaseURL = try c.decodeIfPresent(String.self, forKey: .openRouterBaseURL) ?? d.openRouterBaseURL
        openRouterKeychainService = try c.decodeIfPresent(String.self, forKey: .openRouterKeychainService) ?? d.openRouterKeychainService
        openRouterKeychainAccount = try c.decodeIfPresent(String.self, forKey: .openRouterKeychainAccount) ?? d.openRouterKeychainAccount
        openRouterReasoningEffort = try c.decodeIfPresent(String.self, forKey: .openRouterReasoningEffort) ?? d.openRouterReasoningEffort
        larkBundleIds = try c.decodeIfPresent([String].self, forKey: .larkBundleIds) ?? d.larkBundleIds
        inboxSqlitePath = try c.decodeIfPresent(String.self, forKey: .inboxSqlitePath) ?? d.inboxSqlitePath
        feishuConfigPath = try c.decodeIfPresent(String.self, forKey: .feishuConfigPath) ?? d.feishuConfigPath
        larkCliPath = try c.decodeIfPresent(String.self, forKey: .larkCliPath) ?? d.larkCliPath
        visualFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .visualFallbackEnabled) ?? d.visualFallbackEnabled
        typingContinuationEnabled = try c.decodeIfPresent(Bool.self, forKey: .typingContinuationEnabled) ?? d.typingContinuationEnabled
        askLineEnabled = try c.decodeIfPresent(Bool.self, forKey: .askLineEnabled) ?? d.askLineEnabled
        typingPauseMs = try c.decodeIfPresent(Int.self, forKey: .typingPauseMs) ?? d.typingPauseMs
        shiftClickSendEnabled = try c.decodeIfPresent(Bool.self, forKey: .shiftClickSendEnabled) ?? d.shiftClickSendEnabled
        adoptAction = (try c.decodeIfPresent(String.self, forKey: .adoptAction)).flatMap(AdoptAction.init(rawValue:)) ?? d.adoptAction
        mockMode = try c.decodeIfPresent(Bool.self, forKey: .mockMode) ?? d.mockMode
        whitelistOnly = try c.decodeIfPresent(Bool.self, forKey: .whitelistOnly) ?? d.whitelistOnly
        allowedChats = try c.decodeIfPresent([String].self, forKey: .allowedChats) ?? d.allowedChats
        mutedChats = try c.decodeIfPresent([String].self, forKey: .mutedChats) ?? d.mutedChats
        styleSamples = try c.decodeIfPresent([String].self, forKey: .styleSamples) ?? d.styleSamples
        ownerContextOverride = try c.decodeIfPresent(String.self, forKey: .ownerContextOverride) ?? d.ownerContextOverride
        overlayVerticalOffset = try c.decodeIfPresent(Double.self, forKey: .overlayVerticalOffset) ?? d.overlayVerticalOffset
        controlPort = try c.decodeIfPresent(Int.self, forKey: .controlPort) ?? d.controlPort
        strategyEvolutionEnabled = try c.decodeIfPresent(Bool.self, forKey: .strategyEvolutionEnabled) ?? d.strategyEvolutionEnabled
        strategyExpertModel = try c.decodeIfPresent(String.self, forKey: .strategyExpertModel) ?? d.strategyExpertModel
        evolutionMinSamples = try c.decodeIfPresent(Int.self, forKey: .evolutionMinSamples) ?? d.evolutionMinSamples
        evolutionMinInScopePerVersion = max(1, try c.decodeIfPresent(Int.self, forKey: .evolutionMinInScopePerVersion) ?? d.evolutionMinInScopePerVersion)
        evolutionMinImpressionsPerVersion = max(1, try c.decodeIfPresent(Int.self, forKey: .evolutionMinImpressionsPerVersion) ?? d.evolutionMinImpressionsPerVersion)
        evolutionDailyHour = try c.decodeIfPresent(Int.self, forKey: .evolutionDailyHour) ?? d.evolutionDailyHour
        evolutionFeishuDigestEnabled = try c.decodeIfPresent(Bool.self, forKey: .evolutionFeishuDigestEnabled) ?? d.evolutionFeishuDigestEnabled
        strategyProposalsDir = try c.decodeIfPresent(String.self, forKey: .strategyProposalsDir) ?? d.strategyProposalsDir
        emojiReactionsEnabled = try c.decodeIfPresent(Bool.self, forKey: .emojiReactionsEnabled) ?? d.emojiReactionsEnabled
        decisionModel = try c.decodeIfPresent(String.self, forKey: .decisionModel) ?? d.decisionModel
        decisionFastReactionsEnabled = try c.decodeIfPresent(Bool.self, forKey: .decisionFastReactionsEnabled) ?? d.decisionFastReactionsEnabled
        decisionSemanticGradingEnabled = try c.decodeIfPresent(Bool.self, forKey: .decisionSemanticGradingEnabled) ?? d.decisionSemanticGradingEnabled
        replyNeedShadowEnabled = try c.decodeIfPresent(Bool.self, forKey: .replyNeedShadowEnabled) ?? d.replyNeedShadowEnabled
        skippedUpdateVersion = try c.decodeIfPresent(String.self, forKey: .skippedUpdateVersion) ?? d.skippedUpdateVersion
        lastNotifiedUpdateVersion = try c.decodeIfPresent(String.self, forKey: .lastNotifiedUpdateVersion) ?? d.lastNotifiedUpdateVersion
    }
}

/// Reads and persists `LarkPredictConfig` at `~/.config/lark-predict/config.json` with 0600 permissions.
public enum ConfigStore {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/config.json")
    }

    public static func load(from url: URL = defaultURL) -> LarkPredictConfig {
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(LarkPredictConfig.self, from: data) else {
            return LarkPredictConfig()
        }
        return cfg
    }

    @discardableResult
    public static func save(_ config: LarkPredictConfig, to url: URL = defaultURL) -> Bool {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(config)
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            AppLog.error("Failed to save config: \(error.localizedDescription)")
            return false
        }
    }
}
