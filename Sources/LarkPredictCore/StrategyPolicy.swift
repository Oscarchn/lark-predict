import Foundation

public enum VisualFallbackMode: String, Codable, Equatable, Sendable, CaseIterable {
    case onMiss
    case always
    case off
}

public struct TriggerPolicy: Codable, Equatable, Sendable {
    public var cooldownSeconds: Double
    public var minContextMessages: Int
    public var maxContextMessages: Int
    public var suppressInGroupUnlessMentioned: Bool
    public var quietModeEnabled: Bool
    public var quietAfterDismisses: Int
    public var quietAfterIgnores: Int
    public var visualFallbackMode: VisualFallbackMode

    public init(
        cooldownSeconds: Double = 8.0,
        minContextMessages: Int = 5,
        maxContextMessages: Int = 15,
        suppressInGroupUnlessMentioned: Bool = false,
        quietModeEnabled: Bool = true,
        quietAfterDismisses: Int = 2,
        quietAfterIgnores: Int = 4,
        visualFallbackMode: VisualFallbackMode = .onMiss
    ) {
        self.cooldownSeconds = cooldownSeconds
        self.minContextMessages = minContextMessages
        self.maxContextMessages = maxContextMessages
        self.suppressInGroupUnlessMentioned = suppressInGroupUnlessMentioned
        self.quietModeEnabled = quietModeEnabled
        self.quietAfterDismisses = quietAfterDismisses
        self.quietAfterIgnores = quietAfterIgnores
        self.visualFallbackMode = visualFallbackMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TriggerPolicy()
        self.cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? d.cooldownSeconds
        self.minContextMessages = try c.decodeIfPresent(Int.self, forKey: .minContextMessages) ?? d.minContextMessages
        self.maxContextMessages = try c.decodeIfPresent(Int.self, forKey: .maxContextMessages) ?? d.maxContextMessages
        self.suppressInGroupUnlessMentioned = try c.decodeIfPresent(Bool.self, forKey: .suppressInGroupUnlessMentioned) ?? d.suppressInGroupUnlessMentioned
        quietModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietModeEnabled) ?? d.quietModeEnabled
        quietAfterDismisses = try c.decodeIfPresent(Int.self, forKey: .quietAfterDismisses) ?? d.quietAfterDismisses
        quietAfterIgnores = try c.decodeIfPresent(Int.self, forKey: .quietAfterIgnores) ?? d.quietAfterIgnores
        self.visualFallbackMode = try c.decodeIfPresent(VisualFallbackMode.self, forKey: .visualFallbackMode) ?? d.visualFallbackMode
    }

    public func sanitized() -> TriggerPolicy {
        var copy = self
        copy.cooldownSeconds = min(60.0, max(3.0, copy.cooldownSeconds))
        copy.quietAfterDismisses = min(5, max(1, copy.quietAfterDismisses))
        copy.quietAfterIgnores = min(10, max(2, copy.quietAfterIgnores))
        copy.minContextMessages = min(15, max(2, copy.minContextMessages))
        copy.maxContextMessages = min(30, max(max(5, copy.minContextMessages), copy.maxContextMessages))
        return copy
    }
}

public struct PromptPolicy: Codable, Equatable, Sendable {
    public var maxReplyChars: Int
    public var toneDirectives: [String]
    public var avoidPhrases: [String]
    public var intentPresets: [String]
    public var extraStyleSamples: [String]

    public init(
        maxReplyChars: Int = 25,
        toneDirectives: [String] = [
            "像真实同事或朋友在飞书里秒回一样口语化、有明确态度或下一步动作",
            "若最后一条在问具体结论/排期，优先给出推进或确认动作，不空泛敷衍",
        ],
        avoidPhrases: [String] = [
            "好的，没问题！我明白了",
            "非常感谢您的反馈",
            "请问有什么我可以帮您的",
            "好的收到，辛苦了",
        ],
        intentPresets: [String] = ["确认", "追问", "推进"],
        extraStyleSamples: [String] = []
    ) {
        self.maxReplyChars = maxReplyChars
        self.toneDirectives = toneDirectives
        self.avoidPhrases = avoidPhrases
        self.intentPresets = intentPresets
        self.extraStyleSamples = extraStyleSamples
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PromptPolicy()
        self.maxReplyChars = try c.decodeIfPresent(Int.self, forKey: .maxReplyChars) ?? d.maxReplyChars
        self.toneDirectives = try c.decodeIfPresent([String].self, forKey: .toneDirectives) ?? d.toneDirectives
        self.avoidPhrases = try c.decodeIfPresent([String].self, forKey: .avoidPhrases) ?? d.avoidPhrases
        self.intentPresets = try c.decodeIfPresent([String].self, forKey: .intentPresets) ?? d.intentPresets
        self.extraStyleSamples = try c.decodeIfPresent([String].self, forKey: .extraStyleSamples) ?? d.extraStyleSamples
    }

    public func sanitized() -> PromptPolicy {
        var copy = self
        copy.maxReplyChars = min(35, max(8, copy.maxReplyChars))
        copy.toneDirectives = Self.cleanStringList(copy.toneDirectives, limit: 6, maxLen: 80)
        copy.avoidPhrases = Self.cleanStringList(copy.avoidPhrases, limit: 12, maxLen: 40)
        copy.intentPresets = Self.cleanStringList(copy.intentPresets, limit: 4, maxLen: 12)
        if copy.intentPresets.isEmpty {
            copy.intentPresets = ["确认", "追问", "推进"]
        }
        copy.extraStyleSamples = Self.cleanStringList(copy.extraStyleSamples, limit: 6, maxLen: 60)
        return copy
    }

    static func cleanStringList(_ items: [String], limit: Int, maxLen: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let bounded = String(trimmed.prefix(maxLen))
            if seen.insert(bounded).inserted {
                result.append(bounded)
            }
            if result.count >= limit { break }
        }
        return result
    }
}

public enum ReactionSensitivity: String, Codable, Equatable, Sendable, CaseIterable {
    case conservative
    case balanced
    case proactive
}

public struct ReactionPolicy: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var alwaysShow: Bool
    public var sensitivity: ReactionSensitivity
    public var thresholdOverride: Double?
    public var maxReactions: Int
    public var preferredEmojis: [String]
    public var triggerHints: [String]

    public init(
        enabled: Bool = true,
        alwaysShow: Bool = true,
        sensitivity: ReactionSensitivity = .balanced,
        thresholdOverride: Double? = nil,
        maxReactions: Int = 2,
        preferredEmojis: [String] = ["OK", "THUMBSUP", "DONE", "Get", "JIAYI", "THANKS", "OnIt", "APPLAUSE", "LAUGH", "SALUTE", "FACEPALM", "MUSCLE"],
        triggerHints: [String] = [
            "所有会话优先挑出与最新消息上下文最贴合的 2 个表情：工作同步/确认选 OK/THUMBSUP/DONE/Get/OnIt/Pin/THANKS/LGTM，推进鼓励选 MUSCLE/FISTBUMP/Fire/AWESOMEN",
            "私聊或轻松氛围的吐槽、接梗、打工人共情与情绪表达，积极结合当前可选表情池挑出最传神的情绪或玩梗表情",
        ]
    ) {
        self.enabled = enabled
        self.alwaysShow = alwaysShow
        self.sensitivity = sensitivity
        self.thresholdOverride = thresholdOverride
        self.maxReactions = maxReactions
        self.preferredEmojis = preferredEmojis
        self.triggerHints = triggerHints
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReactionPolicy()
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        self.alwaysShow = try c.decodeIfPresent(Bool.self, forKey: .alwaysShow) ?? d.alwaysShow
        self.sensitivity = try c.decodeIfPresent(ReactionSensitivity.self, forKey: .sensitivity) ?? d.sensitivity
        self.thresholdOverride = try c.decodeIfPresent(Double.self, forKey: .thresholdOverride)
        self.maxReactions = try c.decodeIfPresent(Int.self, forKey: .maxReactions) ?? d.maxReactions
        self.preferredEmojis = try c.decodeIfPresent([String].self, forKey: .preferredEmojis) ?? d.preferredEmojis
        self.triggerHints = try c.decodeIfPresent([String].self, forKey: .triggerHints) ?? d.triggerHints
    }

    public func sanitized() -> ReactionPolicy {
        var copy = self
        if let threshold = copy.thresholdOverride {
            copy.thresholdOverride = min(0.95, max(0.05, threshold))
        }
        copy.maxReactions = min(3, max(1, copy.maxReactions))
        let normalized = Self.cleanPreferredEmojis(copy.preferredEmojis, limit: 16)
        copy.preferredEmojis = normalized.isEmpty ? ReactionPolicy().preferredEmojis : normalized
        copy.triggerHints = PromptPolicy.cleanStringList(copy.triggerHints, limit: 6, maxLen: 80)
        return copy
    }

    static func cleanPreferredEmojis(_ raw: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            guard let canonical = FeishuReactionCatalog.normalize(item) else { continue }
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
            if result.count >= limit { break }
        }
        return result
    }
}

public struct ChatPolicyOverride: Codable, Equatable, Sendable {
    public var chatName: String
    public var maxReplyChars: Int?
    public var suppressInGroupUnlessMentioned: Bool?
    public var quietModeEnabled: Bool?
    public var maxContextMessages: Int?
    public var toneNote: String?
    public var extraAvoidPhrases: [String]
    public var reactionSensitivity: ReactionSensitivity?
    public var preferredEmojis: [String]

    public init(
        chatName: String = "",
        maxReplyChars: Int? = nil,
        suppressInGroupUnlessMentioned: Bool? = nil,
        quietModeEnabled: Bool? = nil,
        maxContextMessages: Int? = nil,
        toneNote: String? = nil,
        extraAvoidPhrases: [String] = [],
        reactionSensitivity: ReactionSensitivity? = nil,
        preferredEmojis: [String] = []
    ) {
        self.chatName = chatName
        self.maxReplyChars = maxReplyChars
        self.suppressInGroupUnlessMentioned = suppressInGroupUnlessMentioned
        self.quietModeEnabled = quietModeEnabled
        self.maxContextMessages = maxContextMessages
        self.toneNote = toneNote
        self.extraAvoidPhrases = extraAvoidPhrases
        self.reactionSensitivity = reactionSensitivity
        self.preferredEmojis = preferredEmojis
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.chatName = try c.decodeIfPresent(String.self, forKey: .chatName) ?? ""
        self.maxReplyChars = try c.decodeIfPresent(Int.self, forKey: .maxReplyChars)
        self.suppressInGroupUnlessMentioned = try c.decodeIfPresent(Bool.self, forKey: .suppressInGroupUnlessMentioned)
        quietModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietModeEnabled)
        self.maxContextMessages = try c.decodeIfPresent(Int.self, forKey: .maxContextMessages)
        self.toneNote = try c.decodeIfPresent(String.self, forKey: .toneNote)
        self.extraAvoidPhrases = try c.decodeIfPresent([String].self, forKey: .extraAvoidPhrases) ?? []
        self.reactionSensitivity = try c.decodeIfPresent(ReactionSensitivity.self, forKey: .reactionSensitivity)
        self.preferredEmojis = try c.decodeIfPresent([String].self, forKey: .preferredEmojis) ?? []
    }

    public func sanitized() -> ChatPolicyOverride {
        var copy = self
        copy.chatName = copy.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let maxChars = copy.maxReplyChars {
            copy.maxReplyChars = min(35, max(8, maxChars))
        }
        if let maxMsgs = copy.maxContextMessages {
            copy.maxContextMessages = min(30, max(4, maxMsgs))
        }
        if let note = copy.toneNote {
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.toneNote = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
        }
        copy.extraAvoidPhrases = PromptPolicy.cleanStringList(copy.extraAvoidPhrases, limit: 8, maxLen: 40)
        copy.preferredEmojis = ReactionPolicy.cleanPreferredEmojis(copy.preferredEmojis, limit: 10)
        return copy
    }
}

public struct EffectiveChatPolicy: Equatable, Sendable {
    public let policyVersion: Int
    public let cooldownSeconds: Double
    public let minContextMessages: Int
    public let maxContextMessages: Int
    public let suppressInGroupUnlessMentioned: Bool
    public let quietModeEnabled: Bool
    public let quietAfterDismisses: Int
    public let quietAfterIgnores: Int
    public let visualFallbackMode: VisualFallbackMode
    public let maxReplyChars: Int
    public let toneDirectives: [String]
    public let avoidPhrases: [String]
    public let intentPresets: [String]
    public let extraStyleSamples: [String]
    public let chatToneNote: String?
    public let reactionEnabled: Bool
    public let alwaysShowReactions: Bool
    public let reactionSensitivity: ReactionSensitivity
    public let reactionThresholdOverride: Double?
    public let maxReactions: Int
    public let preferredReactionEmojis: [String]
    public let perChatPreferredReactionEmojis: [String]
    public let reactionTriggerHints: [String]

    public init(
        policyVersion: Int = 1,
        cooldownSeconds: Double = 8.0,
        minContextMessages: Int = 5,
        maxContextMessages: Int = 15,
        suppressInGroupUnlessMentioned: Bool = false,
        quietModeEnabled: Bool = true,
        quietAfterDismisses: Int = 2,
        quietAfterIgnores: Int = 4,
        visualFallbackMode: VisualFallbackMode = .onMiss,
        maxReplyChars: Int = 25,
        toneDirectives: [String] = PromptPolicy().toneDirectives,
        avoidPhrases: [String] = PromptPolicy().avoidPhrases,
        intentPresets: [String] = PromptPolicy().intentPresets,
        extraStyleSamples: [String] = [],
        chatToneNote: String? = nil,
        reactionEnabled: Bool = true,
        alwaysShowReactions: Bool = true,
        reactionSensitivity: ReactionSensitivity = .balanced,
        reactionThresholdOverride: Double? = nil,
        maxReactions: Int = 2,
        preferredReactionEmojis: [String] = ReactionPolicy().preferredEmojis,
        perChatPreferredReactionEmojis: [String] = [],
        reactionTriggerHints: [String] = ReactionPolicy().triggerHints
    ) {
        self.policyVersion = policyVersion
        self.cooldownSeconds = cooldownSeconds
        self.minContextMessages = minContextMessages
        self.maxContextMessages = max(minContextMessages, maxContextMessages)
        self.suppressInGroupUnlessMentioned = suppressInGroupUnlessMentioned
        self.quietModeEnabled = quietModeEnabled
        self.quietAfterDismisses = quietAfterDismisses
        self.quietAfterIgnores = quietAfterIgnores
        self.visualFallbackMode = visualFallbackMode
        self.maxReplyChars = min(35, max(8, maxReplyChars))
        self.toneDirectives = toneDirectives
        self.avoidPhrases = avoidPhrases
        self.intentPresets = intentPresets
        self.extraStyleSamples = extraStyleSamples
        self.chatToneNote = chatToneNote
        self.reactionEnabled = reactionEnabled
        self.alwaysShowReactions = alwaysShowReactions
        self.reactionSensitivity = reactionSensitivity
        self.reactionThresholdOverride = reactionThresholdOverride.map { min(0.95, max(0.05, $0)) }
        self.maxReactions = min(3, max(1, maxReactions))
        self.preferredReactionEmojis = preferredReactionEmojis
        self.perChatPreferredReactionEmojis = perChatPreferredReactionEmojis
        self.reactionTriggerHints = reactionTriggerHints
    }
}

public struct StrategyPolicy: Codable, Equatable, Sendable {
    public var version: Int
    public var updatedAt: Date
    public var updatedBy: String
    public var rationale: String
    public var triggerPolicy: TriggerPolicy
    public var promptPolicy: PromptPolicy
    public var reactionPolicy: ReactionPolicy
    public var perChatOverrides: [String: ChatPolicyOverride]

    public init(
        version: Int = 1,
        updatedAt: Date = Date(),
        updatedBy: String = "default",
        rationale: String = "初始默认策略（简短口语 25 字内，适合快回场景）",
        triggerPolicy: TriggerPolicy = TriggerPolicy(),
        promptPolicy: PromptPolicy = PromptPolicy(),
        reactionPolicy: ReactionPolicy = ReactionPolicy(),
        perChatOverrides: [String: ChatPolicyOverride] = [:]
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.rationale = rationale
        self.triggerPolicy = triggerPolicy
        self.promptPolicy = promptPolicy
        self.reactionPolicy = reactionPolicy
        self.perChatOverrides = perChatOverrides
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StrategyPolicy()
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? d.version
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? d.updatedAt
        self.updatedBy = try c.decodeIfPresent(String.self, forKey: .updatedBy) ?? d.updatedBy
        self.rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? d.rationale
        self.triggerPolicy = try c.decodeIfPresent(TriggerPolicy.self, forKey: .triggerPolicy) ?? d.triggerPolicy
        self.promptPolicy = try c.decodeIfPresent(PromptPolicy.self, forKey: .promptPolicy) ?? d.promptPolicy
        self.reactionPolicy = try c.decodeIfPresent(ReactionPolicy.self, forKey: .reactionPolicy) ?? d.reactionPolicy
        self.perChatOverrides = try c.decodeIfPresent([String: ChatPolicyOverride].self, forKey: .perChatOverrides) ?? d.perChatOverrides
    }

    public func sanitized() -> StrategyPolicy {
        var copy = self
        copy.version = max(1, copy.version)
        copy.updatedBy = copy.updatedBy.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.updatedBy.isEmpty { copy.updatedBy = "user" }
        copy.rationale = copy.rationale.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.triggerPolicy = copy.triggerPolicy.sanitized()
        copy.promptPolicy = copy.promptPolicy.sanitized()
        copy.reactionPolicy = copy.reactionPolicy.sanitized()

        var cleanOverrides: [String: ChatPolicyOverride] = [:]
        for (rawKey, override) in copy.perChatOverrides {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            cleanOverrides[key] = override.sanitized()
            if cleanOverrides.count >= 30 { break }
        }
        copy.perChatOverrides = cleanOverrides
        return copy
    }

    public func effectivePolicy(forChatId chatId: String, chatName: String) -> EffectiveChatPolicy {
        let clean = sanitized()
        let normalizedId = chatId.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedName = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = clean.perChatOverrides[normalizedId]
            ?? clean.perChatOverrides.values.first(where: { !$0.chatName.isEmpty && $0.chatName == normalizedName })

        let maxReplyChars = min(35, max(8, override?.maxReplyChars ?? clean.promptPolicy.maxReplyChars))
        let maxContext = min(
            30,
            max(
                clean.triggerPolicy.minContextMessages,
                override?.maxContextMessages ?? clean.triggerPolicy.maxContextMessages
            )
        )
        let suppress = override?.suppressInGroupUnlessMentioned ?? clean.triggerPolicy.suppressInGroupUnlessMentioned
        var avoids = clean.promptPolicy.avoidPhrases
        if let extraAvoids = override?.extraAvoidPhrases {
            avoids = PromptPolicy.cleanStringList(avoids + extraAvoids, limit: 16, maxLen: 40)
        }
        let reactionSensitivity = override?.reactionSensitivity ?? clean.reactionPolicy.sensitivity
        let perChatPreferredEmojis = override?.preferredEmojis ?? []
        let preferredEmojis: [String]
        if !perChatPreferredEmojis.isEmpty {
            preferredEmojis = ReactionPolicy.cleanPreferredEmojis(perChatPreferredEmojis + clean.reactionPolicy.preferredEmojis, limit: 16)
        } else {
            preferredEmojis = clean.reactionPolicy.preferredEmojis
        }

        return EffectiveChatPolicy(
            policyVersion: clean.version,
            cooldownSeconds: clean.triggerPolicy.cooldownSeconds,
            minContextMessages: clean.triggerPolicy.minContextMessages,
            maxContextMessages: maxContext,
            suppressInGroupUnlessMentioned: suppress,
            quietModeEnabled: clean.triggerPolicy.quietModeEnabled && (override?.quietModeEnabled ?? true),
            quietAfterDismisses: clean.triggerPolicy.quietAfterDismisses,
            quietAfterIgnores: clean.triggerPolicy.quietAfterIgnores,
            visualFallbackMode: clean.triggerPolicy.visualFallbackMode,
            maxReplyChars: maxReplyChars,
            toneDirectives: clean.promptPolicy.toneDirectives,
            avoidPhrases: avoids,
            intentPresets: clean.promptPolicy.intentPresets,
            extraStyleSamples: clean.promptPolicy.extraStyleSamples,
            chatToneNote: override?.toneNote,
            reactionEnabled: clean.reactionPolicy.enabled,
            alwaysShowReactions: clean.reactionPolicy.alwaysShow,
            reactionSensitivity: reactionSensitivity,
            reactionThresholdOverride: clean.reactionPolicy.thresholdOverride,
            maxReactions: clean.reactionPolicy.maxReactions,
            preferredReactionEmojis: preferredEmojis,
            perChatPreferredReactionEmojis: perChatPreferredEmojis,
            reactionTriggerHints: clean.reactionPolicy.triggerHints
        )
    }

    public static func shouldAutoTrigger(
        effectivePolicy: EffectiveChatPolicy,
        chatType: String,
        isOwnerMentioned: Bool,
        manual: Bool
    ) -> Bool {
        if manual { return true }
        guard effectivePolicy.suppressInGroupUnlessMentioned else { return true }
        return !isGroup(chatType) || isOwnerMentioned
    }

    static func isGroup(_ chatType: String) -> Bool {
        let lower = chatType.lowercased()
        return lower.contains("group") || lower == "topic" || lower == "thread"
    }
}

public struct PolicyHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { version }
    public let version: Int
    public let updatedAt: Date
    public let updatedBy: String
    public let rationale: String
    public let maxReplyChars: Int
    public let cooldownSeconds: Double
    public let filePath: String

    public init(
        version: Int,
        updatedAt: Date,
        updatedBy: String,
        rationale: String,
        maxReplyChars: Int,
        cooldownSeconds: Double,
        filePath: String
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.rationale = rationale
        self.maxReplyChars = maxReplyChars
        self.cooldownSeconds = cooldownSeconds
        self.filePath = filePath
    }
}

public final class PolicyStore: @unchecked Sendable {
    public let policyURL: URL
    public let historyDirectoryURL: URL
    private let fm = FileManager.default
    private let lock = NSLock()

    public init(
        policyURL: URL = ConfigStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("policy.json"),
        historyDirectoryURL: URL = ConfigStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("policy-history", isDirectory: true)
    ) {
        self.policyURL = policyURL
        self.historyDirectoryURL = historyDirectoryURL
    }

    public func load() -> StrategyPolicy {
        lock.lock()
        defer { lock.unlock() }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: policyURL),
           let decoded = try? decoder.decode(StrategyPolicy.self, from: data) {
            let clean = decoded.sanitized()
            ensureSnapshotLocked(for: clean)
            return clean
        }

        let initial = StrategyPolicy().sanitized()
        try? saveLocked(initial, snapshot: true)
        return initial
    }

    @discardableResult
    public func applyNewVersion(_ candidate: StrategyPolicy, updatedBy: String, rationale: String) throws -> StrategyPolicy {
        lock.lock()
        defer { lock.unlock() }

        let current = loadCurrentLocked() ?? StrategyPolicy().sanitized()
        ensureSnapshotLocked(for: current)

        var next = candidate
        next.version = max(current.version + 1, candidate.version)
        next.updatedAt = Date()
        next.updatedBy = updatedBy
        next.rationale = rationale
        next = next.sanitized()

        try saveLocked(next, snapshot: true)
        return next
    }

    public func listHistory() -> [PolicyHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }

        guard let files = try? fm.contentsOfDirectory(
            at: historyDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [PolicyHistoryEntry] = []

        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let policy = try? decoder.decode(StrategyPolicy.self, from: data) else {
                continue
            }
            let clean = policy.sanitized()
            entries.append(
                PolicyHistoryEntry(
                    version: clean.version,
                    updatedAt: clean.updatedAt,
                    updatedBy: clean.updatedBy,
                    rationale: clean.rationale,
                    maxReplyChars: clean.promptPolicy.maxReplyChars,
                    cooldownSeconds: clean.triggerPolicy.cooldownSeconds,
                    filePath: file.path
                )
            )
        }

        return entries.sorted { $0.version > $1.version }
    }

    public func recentSnapshots(limit: Int = 4) -> [StrategyPolicy] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return listHistory().prefix(limit).compactMap { entry in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: entry.filePath)) else { return nil }
            return try? decoder.decode(StrategyPolicy.self, from: data).sanitized()
        }
    }

    @discardableResult
    public func rollback(toVersion targetVersion: Int? = nil) throws -> StrategyPolicy {
        lock.lock()
        defer { lock.unlock() }

        let current = loadCurrentLocked() ?? StrategyPolicy().sanitized()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let files = try? fm.contentsOfDirectory(
            at: historyDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            throw NSError(domain: "PolicyStore", code: 404, userInfo: [NSLocalizedDescriptionKey: "没有可回滚的历史策略版本"])
        }

        let snapshots: [StrategyPolicy] = files.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let decoded = try? decoder.decode(StrategyPolicy.self, from: data) else {
                return nil
            }
            return decoded.sanitized()
        }.sorted { $0.version > $1.version }

        let chosen: StrategyPolicy?
        if let targetVersion {
            chosen = snapshots.first(where: { $0.version == targetVersion })
        } else {
            chosen = snapshots.first(where: { $0.version < current.version }) ?? snapshots.first
        }

        guard var restored = chosen else {
            throw NSError(domain: "PolicyStore", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到指定的历史策略版本"])
        }

        ensureSnapshotLocked(for: current)
        restored.version = current.version + 1
        restored.updatedAt = Date()
        restored.updatedBy = "rollback"
        restored.rationale = "回滚至 v\(chosen?.version ?? 1) 参数"
        restored = restored.sanitized()
        try saveLocked(restored, snapshot: true)
        return restored
    }

    private func loadCurrentLocked() -> StrategyPolicy? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: policyURL),
              let decoded = try? decoder.decode(StrategyPolicy.self, from: data) else {
            return nil
        }
        return decoded.sanitized()
    }

    private func ensureSnapshotLocked(for policy: StrategyPolicy) {
        let snapURL = historyDirectoryURL.appendingPathComponent("v\(policy.version).json")
        guard !fm.fileExists(atPath: snapURL.path) else { return }
        try? writeJSONLocked(policy, to: snapURL)
    }

    private func saveLocked(_ policy: StrategyPolicy, snapshot: Bool) throws {
        try writeJSONLocked(policy, to: policyURL)
        if snapshot {
            let snapURL = historyDirectoryURL.appendingPathComponent("v\(policy.version).json")
            try writeJSONLocked(policy, to: snapURL)
        }
    }

    private func writeJSONLocked(_ policy: StrategyPolicy, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(policy)
        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
