import Foundation

public struct PerChatOverridePatch: Codable, Equatable, Sendable {
    public static let editableFieldNames: [String] = [
        "maxReplyChars",
        "suppressInGroupUnlessMentioned",
        "quietModeEnabled",
        "maxContextMessages",
        "toneNote",
        "extraAvoidPhrases",
        "reactionSensitivity",
        "preferredEmojis",
    ]

    public let chatId: String
    public let chatName: String
    public let maxReplyChars: Int?
    public let suppressInGroupUnlessMentioned: Bool?
    public let quietModeEnabled: Bool?
    public let maxContextMessages: Int?
    public let toneNote: String?
    public let extraAvoidPhrases: [String]?
    public let reactionSensitivity: String?
    public let preferredEmojis: [String]?

    public init(
        chatId: String,
        chatName: String,
        maxReplyChars: Int? = nil,
        suppressInGroupUnlessMentioned: Bool? = nil,
        quietModeEnabled: Bool? = nil,
        maxContextMessages: Int? = nil,
        toneNote: String? = nil,
        extraAvoidPhrases: [String]? = nil,
        reactionSensitivity: String? = nil,
        preferredEmojis: [String]? = nil
    ) {
        self.chatId = chatId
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
        self.chatId = try c.decodeIfPresent(String.self, forKey: .chatId) ?? ""
        self.chatName = try c.decodeIfPresent(String.self, forKey: .chatName) ?? ""
        self.maxReplyChars = try c.decodeIfPresent(Int.self, forKey: .maxReplyChars)
        self.suppressInGroupUnlessMentioned = try c.decodeIfPresent(Bool.self, forKey: .suppressInGroupUnlessMentioned)
        quietModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietModeEnabled)
        self.maxContextMessages = try c.decodeIfPresent(Int.self, forKey: .maxContextMessages)
        self.toneNote = try c.decodeIfPresent(String.self, forKey: .toneNote)
        self.extraAvoidPhrases = try c.decodeIfPresent([String].self, forKey: .extraAvoidPhrases)
        self.reactionSensitivity = try c.decodeIfPresent(String.self, forKey: .reactionSensitivity)
        self.preferredEmojis = try c.decodeIfPresent([String].self, forKey: .preferredEmojis)
    }
}

public struct PolicyPatch: Codable, Equatable, Sendable {
    public static let globalFieldNames: [String] = [
        "maxReplyChars",
        "cooldownSeconds",
        "minContextMessages",
        "maxContextMessages",
        "suppressInGroupUnlessMentioned",
        "quietModeEnabled",
        "quietAfterDismisses",
        "quietAfterIgnores",
        "visualFallbackMode",
        "toneDirectives",
        "avoidPhrases",
        "intentPresets",
        "extraStyleSamples",
        "reactionEnabled",
        "reactionSensitivity",
        "maxReactions",
        "preferredReactionEmojis",
        "reactionTriggerHints",
    ]

    enum CodingKeys: String, CodingKey, CaseIterable {
        case maxReplyChars, cooldownSeconds, minContextMessages, maxContextMessages, suppressInGroupUnlessMentioned
        case quietModeEnabled, quietAfterDismisses, quietAfterIgnores, visualFallbackMode
        case toneDirectives, avoidPhrases, intentPresets, extraStyleSamples
        case reactionEnabled, reactionSensitivity, maxReactions, preferredReactionEmojis, reactionTriggerHints
        case perChatOverrides
    }

    public let maxReplyChars: Int?
    public let cooldownSeconds: Double?
    public let minContextMessages: Int?
    public let maxContextMessages: Int?
    public let suppressInGroupUnlessMentioned: Bool?
    public let quietModeEnabled: Bool?
    public let quietAfterDismisses: Int?
    public let quietAfterIgnores: Int?
    public let visualFallbackMode: String?
    public let toneDirectives: [String]?
    public let avoidPhrases: [String]?
    public let intentPresets: [String]?
    public let extraStyleSamples: [String]?
    public let reactionEnabled: Bool?
    public let reactionSensitivity: String?
    public let maxReactions: Int?
    public let preferredReactionEmojis: [String]?
    public let reactionTriggerHints: [String]?
    public let perChatOverrides: [PerChatOverridePatch]?

    public init(
        maxReplyChars: Int? = nil,
        cooldownSeconds: Double? = nil,
        minContextMessages: Int? = nil,
        maxContextMessages: Int? = nil,
        suppressInGroupUnlessMentioned: Bool? = nil,
        quietModeEnabled: Bool? = nil,
        quietAfterDismisses: Int? = nil,
        quietAfterIgnores: Int? = nil,
        visualFallbackMode: String? = nil,
        toneDirectives: [String]? = nil,
        avoidPhrases: [String]? = nil,
        intentPresets: [String]? = nil,
        extraStyleSamples: [String]? = nil,
        reactionEnabled: Bool? = nil,
        reactionSensitivity: String? = nil,
        maxReactions: Int? = nil,
        preferredReactionEmojis: [String]? = nil,
        reactionTriggerHints: [String]? = nil,
        perChatOverrides: [PerChatOverridePatch]? = nil
    ) {
        self.maxReplyChars = maxReplyChars
        self.cooldownSeconds = cooldownSeconds
        self.minContextMessages = minContextMessages
        self.maxContextMessages = maxContextMessages
        self.suppressInGroupUnlessMentioned = suppressInGroupUnlessMentioned
        self.quietModeEnabled = quietModeEnabled
        self.quietAfterDismisses = quietAfterDismisses
        self.quietAfterIgnores = quietAfterIgnores
        self.visualFallbackMode = visualFallbackMode
        self.toneDirectives = toneDirectives
        self.avoidPhrases = avoidPhrases
        self.intentPresets = intentPresets
        self.extraStyleSamples = extraStyleSamples
        self.reactionEnabled = reactionEnabled
        self.reactionSensitivity = reactionSensitivity
        self.maxReactions = maxReactions
        self.preferredReactionEmojis = preferredReactionEmojis
        self.reactionTriggerHints = reactionTriggerHints
        self.perChatOverrides = perChatOverrides
    }

    private enum AliasCodingKeys: String, CodingKey {
        case reactionPolicy
        case preferredEmojis
        case triggerHints
        case sensitivity
        case enabled
    }

    private struct NestedReactionPatch: Decodable {
        let enabled: Bool?
        let sensitivity: String?
        let maxReactions: Int?
        let preferredEmojis: [String]?
        let preferredReactionEmojis: [String]?
        let triggerHints: [String]?
        let reactionTriggerHints: [String]?
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let alias = try decoder.container(keyedBy: AliasCodingKeys.self)
        let nested = try alias.decodeIfPresent(NestedReactionPatch.self, forKey: .reactionPolicy)

        self.maxReplyChars = try c.decodeIfPresent(Int.self, forKey: .maxReplyChars)
        self.cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds)
        self.minContextMessages = try c.decodeIfPresent(Int.self, forKey: .minContextMessages)
        self.maxContextMessages = try c.decodeIfPresent(Int.self, forKey: .maxContextMessages)
        self.suppressInGroupUnlessMentioned = try c.decodeIfPresent(Bool.self, forKey: .suppressInGroupUnlessMentioned)
        quietModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietModeEnabled)
        quietAfterDismisses = try c.decodeIfPresent(Int.self, forKey: .quietAfterDismisses)
        quietAfterIgnores = try c.decodeIfPresent(Int.self, forKey: .quietAfterIgnores)
        self.visualFallbackMode = try c.decodeIfPresent(String.self, forKey: .visualFallbackMode)
        self.toneDirectives = try c.decodeIfPresent([String].self, forKey: .toneDirectives)
        self.avoidPhrases = try c.decodeIfPresent([String].self, forKey: .avoidPhrases)
        self.intentPresets = try c.decodeIfPresent([String].self, forKey: .intentPresets)
        self.extraStyleSamples = try c.decodeIfPresent([String].self, forKey: .extraStyleSamples)
        self.reactionEnabled = try c.decodeIfPresent(Bool.self, forKey: .reactionEnabled)
            ?? (try alias.decodeIfPresent(Bool.self, forKey: .enabled))
            ?? nested?.enabled
        self.reactionSensitivity = try c.decodeIfPresent(String.self, forKey: .reactionSensitivity)
            ?? (try alias.decodeIfPresent(String.self, forKey: .sensitivity))
            ?? nested?.sensitivity
        self.maxReactions = try c.decodeIfPresent(Int.self, forKey: .maxReactions)
            ?? nested?.maxReactions
        self.preferredReactionEmojis = try c.decodeIfPresent([String].self, forKey: .preferredReactionEmojis)
            ?? (try alias.decodeIfPresent([String].self, forKey: .preferredEmojis))
            ?? nested?.preferredReactionEmojis
            ?? nested?.preferredEmojis
        self.reactionTriggerHints = try c.decodeIfPresent([String].self, forKey: .reactionTriggerHints)
            ?? (try alias.decodeIfPresent([String].self, forKey: .triggerHints))
            ?? nested?.reactionTriggerHints
            ?? nested?.triggerHints
        self.perChatOverrides = try c.decodeIfPresent([PerChatOverridePatch].self, forKey: .perChatOverrides)
    }

    public var hasAnyFieldChange: Bool {
        maxReplyChars != nil
            || cooldownSeconds != nil
            || minContextMessages != nil
            || maxContextMessages != nil
            || suppressInGroupUnlessMentioned != nil
            || quietModeEnabled != nil || quietAfterDismisses != nil || quietAfterIgnores != nil
            || visualFallbackMode != nil
            || !(toneDirectives ?? []).isEmpty
            || !(avoidPhrases ?? []).isEmpty
            || !(intentPresets ?? []).isEmpty
            || !(extraStyleSamples ?? []).isEmpty
            || reactionEnabled != nil
            || reactionSensitivity != nil
            || maxReactions != nil
            || !(preferredReactionEmojis ?? []).isEmpty
            || !(reactionTriggerHints ?? []).isEmpty
            || !(perChatOverrides ?? []).isEmpty
    }

    public var hasAnyReactionChange: Bool {
        reactionEnabled != nil
            || reactionSensitivity != nil
            || maxReactions != nil
            || !(preferredReactionEmojis ?? []).isEmpty
            || !(reactionTriggerHints ?? []).isEmpty
            || (perChatOverrides ?? []).contains(where: { $0.reactionSensitivity != nil || !($0.preferredEmojis ?? []).isEmpty })
    }
}

public struct GlobalPolicyEdit: Codable, Equatable, Sendable {
    public let field: String
    public let value: String
    public let values: [String]
    public let reason: String

    public init(field: String, value: String = "", values: [String] = [], reason: String) {
        self.field = field
        self.value = value
        self.values = values
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.field = try c.decodeIfPresent(String.self, forKey: .field) ?? ""
        self.value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        self.values = try c.decodeIfPresent([String].self, forKey: .values) ?? []
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
}

public struct ChatPolicyEdit: Codable, Equatable, Sendable {
    public let chatId: String
    public let chatName: String
    public let field: String
    public let value: String
    public let values: [String]
    public let reason: String

    public init(chatId: String, chatName: String, field: String, value: String = "", values: [String] = [], reason: String) {
        self.chatId = chatId
        self.chatName = chatName
        self.field = field
        self.value = value
        self.values = values
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.chatId = try c.decodeIfPresent(String.self, forKey: .chatId) ?? ""
        self.chatName = try c.decodeIfPresent(String.self, forKey: .chatName) ?? ""
        self.field = try c.decodeIfPresent(String.self, forKey: .field) ?? ""
        self.value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        self.values = try c.decodeIfPresent([String].self, forKey: .values) ?? []
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
}

public struct PolicyChange: Codable, Equatable, Sendable {
    public let field: String
    public let chatId: String?
    public let chatField: String?
    public let reason: String

    public init(field: String, chatId: String? = nil, chatField: String? = nil, reason: String) {
        self.field = field
        self.chatId = chatId
        self.chatField = chatField
        self.reason = reason
    }
}

public struct PolicyProposal: Codable, Equatable, Sendable {
    public let shouldUpdate: Bool
    public let rationale: String
    public let expectedLift: String
    public let confidence: String
    public let patch: PolicyPatch?
    public let changes: [PolicyChange]?
    public let globalEdits: [GlobalPolicyEdit]?
    public let chatEdits: [ChatPolicyEdit]?
    public let editAssemblyErrors: [String]?

    public init(
        shouldUpdate: Bool,
        rationale: String,
        expectedLift: String,
        confidence: String,
        patch: PolicyPatch?,
        changes: [PolicyChange]? = nil,
        globalEdits: [GlobalPolicyEdit]? = nil,
        chatEdits: [ChatPolicyEdit]? = nil,
        editAssemblyErrors: [String]? = nil
    ) {
        self.shouldUpdate = shouldUpdate
        self.rationale = rationale
        self.expectedLift = expectedLift
        self.confidence = confidence
        self.patch = patch
        self.changes = changes
        self.globalEdits = globalEdits
        self.chatEdits = chatEdits
        self.editAssemblyErrors = editAssemblyErrors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shouldUpdate = try c.decodeIfPresent(Bool.self, forKey: .shouldUpdate) ?? false
        self.rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? ""
        self.expectedLift = try c.decodeIfPresent(String.self, forKey: .expectedLift) ?? ""
        self.confidence = try c.decodeIfPresent(String.self, forKey: .confidence) ?? "medium"
        let decodedPatch = try c.decodeIfPresent(PolicyPatch.self, forKey: .patch)
        let decodedChanges = try c.decodeIfPresent([PolicyChange].self, forKey: .changes)
        let decodedGlobalEdits = try c.decodeIfPresent([GlobalPolicyEdit].self, forKey: .globalEdits)
        let decodedChatEdits = try c.decodeIfPresent([ChatPolicyEdit].self, forKey: .chatEdits)
        let decodedErrors = try c.decodeIfPresent([String].self, forKey: .editAssemblyErrors)

        self.globalEdits = decodedGlobalEdits
        self.chatEdits = decodedChatEdits

        if decodedPatch == nil && decodedChanges == nil && (decodedGlobalEdits != nil || decodedChatEdits != nil) {
            let assembled = StrategyExpertEngine.assembleProposalEdits(
                globalEdits: decodedGlobalEdits ?? [],
                chatEdits: decodedChatEdits ?? []
            )
            self.patch = assembled.patch
            self.changes = assembled.changes
            self.editAssemblyErrors = assembled.errors.isEmpty ? nil : assembled.errors
        } else {
            self.patch = decodedPatch
            self.changes = decodedChanges
            self.editAssemblyErrors = decodedErrors
        }
    }
}

public struct EngineeringRequirement: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let priority: String
    public let title: String
    public let targetArea: String
    public let problemEvidence: String
    public let suggestedDesign: String

    public init(
        id: String,
        priority: String,
        title: String,
        targetArea: String,
        problemEvidence: String,
        suggestedDesign: String
    ) {
        self.id = id
        self.priority = priority
        self.title = title
        self.targetArea = targetArea
        self.problemEvidence = problemEvidence
        self.suggestedDesign = suggestedDesign
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? "REQ-\(UUID().uuidString.prefix(6))"
        self.priority = try c.decodeIfPresent(String.self, forKey: .priority) ?? "P2"
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.targetArea = try c.decodeIfPresent(String.self, forKey: .targetArea) ?? ""
        self.problemEvidence = try c.decodeIfPresent(String.self, forKey: .problemEvidence) ?? ""
        self.suggestedDesign = try c.decodeIfPresent(String.self, forKey: .suggestedDesign) ?? ""
    }
}

public struct StrategyDiagnosisReport: Codable, Equatable, Sendable {
    public var insufficientSample: Bool?
    public let healthAssessment: String
    public let summary: String
    public let rootCauses: [String]
    public let blindSpots: [String]
    public let policyProposal: PolicyProposal?
    public let engineeringRequirements: [EngineeringRequirement]

    public init(
        healthAssessment: String,
        summary: String,
        rootCauses: [String],
        blindSpots: [String],
        policyProposal: PolicyProposal?,
        engineeringRequirements: [EngineeringRequirement]
    ) {
        self.healthAssessment = healthAssessment
        self.summary = summary
        self.rootCauses = rootCauses
        self.blindSpots = blindSpots
        self.policyProposal = policyProposal
        self.engineeringRequirements = engineeringRequirements
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.healthAssessment = try c.decodeIfPresent(String.self, forKey: .healthAssessment) ?? "未知"
        insufficientSample = try c.decodeIfPresent(Bool.self, forKey: .insufficientSample)
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.rootCauses = try c.decodeIfPresent([String].self, forKey: .rootCauses) ?? []
        self.blindSpots = try c.decodeIfPresent([String].self, forKey: .blindSpots) ?? []
        self.policyProposal = try c.decodeIfPresent(PolicyProposal.self, forKey: .policyProposal)
        self.engineeringRequirements = try c.decodeIfPresent([EngineeringRequirement].self, forKey: .engineeringRequirements) ?? []
    }
}

public struct StoredEvolutionRun: Equatable, Sendable, Identifiable {
    public var id: String { runId }
    public let runId: String
    public let createdAt: Date
    public let modelName: String
    public let thinkingLevel: String
    public let triggerReason: String
    public let sampleCount: Int
    public let policyVersion: Int
    public let summary: String
    public let report: StrategyDiagnosisReport?
    public let reportPath: String
    public let backlogPath: String
    public let digestSent: Bool
    public let proposalStatus: String
    public let appliedVersion: Int?

    public init(
        runId: String,
        createdAt: Date,
        modelName: String,
        thinkingLevel: String,
        triggerReason: String,
        sampleCount: Int,
        policyVersion: Int,
        summary: String,
        report: StrategyDiagnosisReport?,
        reportPath: String,
        backlogPath: String,
        digestSent: Bool,
        proposalStatus: String,
        appliedVersion: Int?
    ) {
        self.runId = runId
        self.createdAt = createdAt
        self.modelName = modelName
        self.thinkingLevel = thinkingLevel
        self.triggerReason = triggerReason
        self.sampleCount = sampleCount
        self.policyVersion = policyVersion
        self.summary = summary
        self.report = report
        self.reportPath = reportPath
        self.backlogPath = backlogPath
        self.digestSent = digestSent
        self.proposalStatus = proposalStatus
        self.appliedVersion = appliedVersion
    }
}

public enum StrategyExpertEngine {
    public static func buildDiagnosisSystemInstruction() -> String {
        [
            "你是 LarkPredict 项目的「离线策略运营专家」（Gemini 4 Neon）。",
            "你的唯一职责是：基于本地遥测统计与脱敏样本进行深度策略诊断，并产出两类结构化输出：",
            "1. A 类（可热更新策略提案 policyProposal）：仅允许调整既有 `StrategyPolicy` 策略旋钮（包含冷却时间、上下文消息数、群聊 @ 门控、最大回复字数 <= 35、语气指令、禁用套话、意图标签、单会话覆盖，以及表情表态 `reactionEnabled`/`reactionSensitivity`/`maxReactions`/`preferredReactionEmojis`/`reactionTriggerHints` 与单会话 `reactionSensitivity`/`preferredEmojis`）。",
            "2. B 类（工程需求提案 engineeringRequirements）：当问题无法通过改写 Prompt/参数解决、必须修改 Swift 代码/UI/上下文抓取逻辑时，提出结构化研发需求（由开发者 Antigravity 在用户审批后排期开发上线）。",
            "",
            "严格边界与纪律：",
            "- 群和话题自动安静：quietModeEnabled（全局开关，单会话可关闭），quietAfterDismisses（连续关闭 1–5 次）、quietAfterIgnores（连续无视 2–10 次），安静期间仅被 @ 才自动弹，最长 12 小时。",
            "- 噪声与长文隔离原则：超过 40 字/多行/带链接的长文已归入 `longFormOutOfScope`/`assistedSeed`；纯表情包/图片已归入 `nonTextOutOfScope`；点选填框后清空草稿弃用或改发非文本归入 `selectedThenAbandoned`；90 秒对答案错位已由 `gemini-decision-1` 隔离至 `reconcileMismatch`。短句药丸聚焦 8~35 字以内的“快回短句”，**绝对不要**为了迎合长文把 `maxReplyChars` 调高超过 35，也不要把已隔离的噪点当成短句未命中。",
            "- 全链路耗时分段透明：遥测已提供均值总延迟及分段均值（上下文拉取 / 视觉截图 / 文本模型 / 表情轨），定位响应慢或打扰原因时请据此区分瓶颈。",
            "- 语义判卷归因利用：短句错题已附带 `gemini-decision-1` 给出的语义分（0–3）与归因标签（如 `wrong_direction_or_decision` 决策猜反、`missing_external_fact` 缺外部事实），请优先针对 `wrong_direction_or_decision` 调优 Prompt 方向与口吻，避免因为 `missing_external_fact`（聊天记录里本来没有的外部事实）盲目大改策略。",
            "- 表情表态（Reaction Droplet）自进化原则：",
            "  - 当前系统采用「182 官方全量识别跟队 + 42 精选互斥池（工作群 28 / 私聊 42）」，且默认 `alwaysShowReactions=true`（所有符合条件的非本人来信均展示匹配度最高的 Top-2 表情水滴）。当 `alwaysShowReactions=true` 时，重点通过调整 `preferredReactionEmojis`（最多 16 项）、单会话 `perChatOverrides.preferredEmojis` 与 `reactionTriggerHints` 来优化排序偏好，不必试图调高阈值压低水滴出现率。",
            "  - `reactionMissedOpportunity`（系统未展示表情水滴，但用户最终在飞书手动添加了表情表态）是最强漏召回信号；`reactionWrongEmoji` 与 `userEmojiHistogram` 反映用户真实偏好的飞书官方 `emoji_type`（如 THUMBSUP/OK/Get/APPLAUSE/LAUGH/SALUTE/FACEPALM/HUSKY/HEART），应据此更新 `preferredReactionEmojis`（传入完整保留+新增后的数组，最多 16 项）或单会话 `preferredEmojis`；仅可使用精选池合法官方枚举值（\(FeishuReactionCatalog.allowedEmojiTypes.joined(separator: ", "))）。",
            "  - 若 `reactionUndoneCount` 明显偏高，应通过 `reactionTriggerHints` 与 `preferredReactionEmojis` 校准表态分寸。",
            "- **改动清单规范（`globalEdits` + `chatEdits` 与 `rationale` 严格一致，极重要！）**：",
            "  - 不再输出分散的 `patch` 宽对象；每一项策略改动都以原子条目写入 `globalEdits`（全局参数）或 `chatEdits`（单会话覆盖），按任意重要性顺序排列即可：",
            "    * 全局标量字段（`suppressInGroupUnlessMentioned`、`quietModeEnabled`、`reactionEnabled`、`maxReplyChars`、`cooldownSeconds`、`minContextMessages`、`maxContextMessages`、`quietAfterDismisses`、`quietAfterIgnores`、`maxReactions`、`visualFallbackMode`、`reactionSensitivity`）：填 `value`（如 `\"true\"`、`\"3\"`、`\"45\"`、`\"proactive\"`），`values` 填 `[]`；",
            "    * 全局列表字段（`toneDirectives`、`avoidPhrases`、`intentPresets`、`extraStyleSamples`、`preferredReactionEmojis`、`reactionTriggerHints`）：填完整非空列表到 `values`，`value` 填 `\"\"`；不要为了不改动而输出空列表 `[]`；",
            "    * 单会话定制（`chatEdits`）：每个需要改动的会话字段写一条（带真实 `oc_...` `chatId`、`chatName`、`field`、`value`/`values`、`reason`）；同一会话要改多项（如同时改 `reactionSensitivity`、`preferredEmojis`、`toneNote`）就写多条 `chatEdits`；",
            "    * 未打算修改的字段绝对不要写入 `globalEdits` 或 `chatEdits`；`rationale` 必须忠实概括 `globalEdits` 与 `chatEdits` 中实际列出的改动，严禁在 `rationale` 里口头承诺但没写进改动数组！",
            "- 最新一次改动（当前生效版）没有足够样本验证时，policyProposal.shouldUpdate 必须为 false，globalEdits 与 chatEdits 均返回空数组 `[]`。不得拿跨版本总量替代当前版本样本。",
            "- 主指标是采纳率提高、没回复率降低，核实命中率为辅。主模型不同不可直接比较；点选未核实不算命中或没回复。",
            "- 工程需求与现有 Backlog 对照，同一问题复用原 ID，已 Done 的不再提。engineeringRequirements 可为空数组。",
            "- 输出必须是严格符合 Schema 的 JSON，使用清晰简洁的简体中文。",
            "- 保持精炼：summary 控制在 80 字内，rootCauses/blindSpots 最多各 3 条，engineeringRequirements 最多 2 条，每条简明扼要，避免长篇大论。",
            "- 禁止臆造不存在的配置字段，禁止包含任何私钥、敏感路径或完整长篇原文。",
        ].joined(separator: "\n")
    }

    public static func backlogIndex(_ markdown: String) -> [String] {
        var result: [String] = []
        var heading: String?
        for raw in markdown.components(separatedBy: .newlines) {
            if raw.hasPrefix("## ["), let title = raw.range(of: "] "), let id = raw.range(of: " · `"),
               title.upperBound < id.lowerBound {
                heading = "\(raw[id.upperBound...].prefix { $0 != "`" }) / \(raw[title.upperBound..<id.lowerBound])"
            } else if raw.hasPrefix("- **状态**："), let entry = heading {
                let status = raw.dropFirst("- **状态**：".count).prefix { $0 != "（" && !$0.isWhitespace }
                result.append("\(entry) / \(status)")
                heading = nil
            }
        }
        return result
    }

    public static func buildDiagnosisUserPrompt(
        summary: TelemetrySummary,
        policy: StrategyPolicy,
        owner: OwnerProfile,
        triggerReason: String,
        snapshots: [StrategyPolicy] = [],
        backlog: String = ""
    ) -> String {
        let hitPct = Int((summary.shortReplyHitRate * 100).rounded())
        let adoptPct = Int((summary.pillAdoptionRate * 100).rounded())
        let dismissPct = Int((summary.explicitDismissRate * 100).rounded())
        let longPct = Int((summary.longFormRatio * 100).rounded())
        let reactAdoptPct = Int((summary.reactionAdoptionRate * 100).rounded())
        let emojiHistText = summary.userEmojiHistogram
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map { "\($0.key)(\(FeishuReactionCatalog.glyph(for: $0.key)))x\($0.value)" }
            .joined(separator: ", ")

        var stageParts: [String] = []
        if summary.avgContextMs > 0 { stageParts.append("上下文 \(summary.avgContextMs)ms") }
        if summary.avgVisualMs > 0 { stageParts.append("截图 \(summary.avgVisualMs)ms") }
        if summary.avgLlmMs > 0 { stageParts.append("文本模型 \(summary.avgLlmMs)ms") }
        if summary.avgReactionMs > 0 { stageParts.append("表情轨 \(summary.avgReactionMs)ms") }
        let stageBreakdownSuffix = stageParts.isEmpty ? "" : "｜分段：" + stageParts.joined(separator: " / ")

        var lines: [String] = [
            "触发原因：\(triggerReason)",
            "使用者角色：\(owner.selfName.isEmpty ? "用户本人" : owner.selfName) | 背景：\(owner.ownerContext.isEmpty ? "办公高频沟通" : owner.ownerContext)",
            "",
            "一、当前生效策略（v\(policy.version)）：",
            "- cooldownSeconds: \(policy.triggerPolicy.cooldownSeconds)",
            "- minContextMessages: \(policy.triggerPolicy.minContextMessages), maxContextMessages: \(policy.triggerPolicy.maxContextMessages)",
            "- suppressInGroupUnlessMentioned: \(policy.triggerPolicy.suppressInGroupUnlessMentioned)",
            "- quietModeEnabled: \(policy.triggerPolicy.quietModeEnabled), quietAfterDismisses: \(policy.triggerPolicy.quietAfterDismisses), quietAfterIgnores: \(policy.triggerPolicy.quietAfterIgnores)",
            "- visualFallbackMode: \(policy.triggerPolicy.visualFallbackMode.rawValue)",
            "- maxReplyChars: \(policy.promptPolicy.maxReplyChars) (硬上限 35)",
            "- intentPresets: \(policy.promptPolicy.intentPresets.joined(separator: "、"))",
            "- toneDirectives: \(policy.promptPolicy.toneDirectives.joined(separator: "；"))",
            "- avoidPhrases: \(policy.promptPolicy.avoidPhrases.joined(separator: " / "))",
            "- reactionEnabled: \(policy.reactionPolicy.enabled), alwaysShowReactions: \(policy.reactionPolicy.alwaysShow), reactionSensitivity: \(policy.reactionPolicy.sensitivity.rawValue)\(policy.reactionPolicy.thresholdOverride.map { String(format: ", thresholdOverride: %.2f", $0) } ?? ""), maxReactions: \(policy.reactionPolicy.maxReactions)",
            "- preferredReactionEmojis: \(policy.reactionPolicy.preferredEmojis.joined(separator: ", "))",
            "- reactionTriggerHints: [\(policy.reactionPolicy.triggerHints.joined(separator: "；"))]",
            "- perChatOverrides 数量: \(policy.perChatOverrides.count)\(policy.perChatOverrides.isEmpty ? "" : " (" + policy.perChatOverrides.map { "\($0.key):\($0.value.chatName)" }.sorted().prefix(8).joined(separator: ", ") + ")")",
            "",
            "二、近 14 天遥测指标（短句域内精确对齐，长文已单独隔离）：",
            "- 总展示次数: \(summary.totalShown)（已核对 \(summary.reconciledTotal)，待核对 \(summary.pendingCount)，均值延迟 \(summary.avgLatencyMs)ms\(stageBreakdownSuffix)）",
            "- 域内短句样本（<=40字/单行/无链接）: \(summary.inScopeReplyCount)（exactHit=\(summary.exactHits), editedHit=\(summary.editedHits), shortMiss=\(summary.shortMisses)）",
            "- 短句综合命中率: \(hitPct)% | 药丸总采纳率（含长文起手种子与表态）: \(adoptPct)% | 主动关闭率: \(dismissPct)%",
            "- 长文（小作文）隔离桶: 独立长文 \(summary.longFormOutOfScope) 条，药丸起手转长文 \(summary.assistedSeeds) 条（长文占比 \(longPct)%）",
            "- 噪点隔离桶（Decision 1 语义判卷）: 纯表情包/非文本 \(summary.nonTextOutOfScopeCount) 条，点选后清空草稿/改发非文本 \(summary.selectedThenAbandonedCount) 条，对答案时间戳错位 \(summary.reconcileMismatchCount) 条",
            "- 表情表态（Reaction）遥测: 展示水滴 \(summary.reactionShownCount) 次，表态命中 \(summary.reactionHits)（采纳率 \(reactAdoptPct)%），3s 撤销 \(summary.reactionUndoneCount)，未出表情但用户手点漏召回 \(summary.reactionMissedOpportunities)，表情选错 \(summary.reactionWrongEmojis)",
            "- 用户实际使用表情分布: \(emojiHistText.isEmpty ? "暂无" : emojiHistText)",
        ]

        lines.append("版本成绩单（每行单独计量）：")
        let recent = snapshots.sorted { $0.version > $1.version }
        for score in summary.versionScoreboard {
            var changed = ""
            if let index = recent.prefix(3).firstIndex(where: { $0.version == score.version }) {
                if index + 1 < recent.count {
                    let fields = changedFields(from: recent[index + 1], to: recent[index])
                    changed = "改动 \(fields.isEmpty ? "无" : fields.joined(separator: ",")) → "
                } else {
                    changed = "初始版 → "
                }
            }
            let gates = score.gateSuppressed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            let rates = String(format: "采纳率 %.1f%%，没回复率 %.1f%%", score.adoptionRate * 100, score.noReplyRate * 100)
            lines.append("- v\(score.version) \(changed)展示 \(score.impressions)，\(rates)，核实命中 \(score.verifiedHits)/\(score.inScope)，点选未核实 \(score.selectedUnverified)，拦截 [\(gates)]，主模型 \(score.dominantModel)，evaluable=\(score.evaluable)，结论 \(score.conclusion.rawValue)")
        }
        lines.append("Backlog（ID / 标题 / 状态）：")
        lines.append(contentsOf: backlogIndex(backlog))
        if !summary.semanticMissBreakdown.isEmpty {
            let breakdown = summary.semanticMissBreakdown
                .sorted { $0.value > $1.value }
                .map { k, v in
                    let label = SemanticMissCategory(rawValue: k)?.displayLabel ?? k
                    return "\(label)(\(k))×\(v)"
                }
                .joined(separator: "，")
            lines.append("- 短句错题语义归因分布（Decision 1）: \(breakdown)")
        }

        if let reg = summary.regressionWarning {
            lines.append("- ⚠️ 回归告警: \(reg.message)")
        }

        if !summary.perChatStats.isEmpty {
            lines.append("")
            lines.append("三、活跃会话表现（按展示量）：")
            for stat in summary.perChatStats.prefix(8) {
                let pct = Int((stat.shortHitRate * 100).rounded())
                let idPart = stat.chatId.isEmpty ? "" : " (\(stat.chatId))"
                lines.append("- \(stat.chatName)\(idPart) [\(stat.chatType)]：展示 \(stat.totalShown)，短句命中 \(pct)%（hit=\(stat.exactHits + stat.editedHits), miss=\(stat.shortMisses)），关闭 \(stat.explicitDismisses)，长文隔离 \(stat.longFormOutOfScope)")
            }
        }

        if !summary.topShortMisses.isEmpty {
            lines.append("")
            lines.append("四、典型域内短句未命中样本（仅包含 <=40 字短句，已排除长文/表情包/错位噪音）：")
            for (idx, miss) in summary.topShortMisses.prefix(8).enumerated() {
                let semTag: String
                if let score = miss.semanticScore {
                    let catStr = miss.semanticCategory.flatMap { SemanticMissCategory(rawValue: $0)?.displayLabel ?? $0 } ?? ""
                    semTag = " | 语义分: \(String(format: "%.2f", score))/3.0\(catStr.isEmpty ? "" : "(\(catStr))")"
                } else {
                    semTag = ""
                }
                lines.append("\(idx + 1). [v\(miss.policyVersion ?? policy.version)] 会话「\(miss.chatName)」[\(miss.chatType)] | 来信: \(miss.incomingSnippet) | 预测: \(miss.predictedPills.joined(separator: " / ")) | 实际短回: \(miss.actualShortReply) | 相似度: \(String(format: "%.2f", miss.similarity))\(semTag)")
            }
        }

        if !summary.topEditedHits.isEmpty {
            lines.append("")
            lines.append("五、用户点选后微调改写样本：")
            for (idx, edited) in summary.topEditedHits.prefix(6).enumerated() {
                lines.append("\(idx + 1). [v\(edited.policyVersion ?? policy.version)] 会话「\(edited.chatName)」| 选中: \(edited.chosenPill) -> 实际发出: \(edited.actualReply)")
            }
        }

        if !summary.topReactionMisses.isEmpty {
            lines.append("")
            lines.append("六、表情表态漏召回与表情偏差样本（重点：系统未出表情水滴但用户主动添加了表情）：")
            for (idx, rMiss) in summary.topReactionMisses.prefix(8).enumerated() {
                let shownText = rMiss.shownReactions.isEmpty ? "无（未展示表情水滴）" : rMiss.shownReactions.joined(separator: "/")
                let actualText = rMiss.actualUserReactions.map { "\($0)(\(FeishuReactionCatalog.glyph(for: $0)))" }.joined(separator: ", ")
                lines.append("\(idx + 1). [v\(rMiss.policyVersion ?? policy.version)] [\(rMiss.outcomeKind)] 会话「\(rMiss.chatName)」(\(rMiss.chatId)) [\(rMiss.chatType)] | 来信: \(rMiss.incomingSnippet) | 推荐表情: \(shownText) | 用户实际表情: \(actualText)")
            }
        }

        lines.append("")
        lines.append("请给出诊断结论、A 类策略热更新提案（如有必要）与 B 类工程需求列表（如有必要）。")
        return lines.joined(separator: "\n")
    }

    /// Detects silent rationale-vs-patch omissions where Neon promised reaction or per-chat edits in `rationale`
    /// but forgot to populate the corresponding JSON keys in `patch`.
    public static func validateProposalConsistency(_ proposal: PolicyProposal) -> [String] {
        guard proposal.shouldUpdate else { return [] }
        guard let patch = proposal.patch, patch.hasAnyFieldChange else {
            return ["proposal.shouldUpdate=true 但 patch 为空，缺少任何实际策略字段变更"]
        }

        var warnings: [String] = []
        let rationale = proposal.rationale
        let upperRationale = rationale.uppercased()

        let mentionedEmojis = FeishuReactionCatalog.allowedEmojiTypes.filter { emoji in
            guard emoji.count >= 3 else { return false }
            let escaped = NSRegularExpression.escapedPattern(for: emoji.uppercased())
            let pattern = "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
            return upperRationale.range(of: pattern, options: .regularExpression) != nil
        }
        let hasPreferredInPatch = !(patch.preferredReactionEmojis ?? []).isEmpty
            || (patch.perChatOverrides ?? []).contains(where: { !($0.preferredEmojis ?? []).isEmpty })
        if !mentionedEmojis.isEmpty && !hasPreferredInPatch {
            warnings.append("rationale 提到调整表情 \(mentionedEmojis.joined(separator: "/"))，但 patch 遗漏了 preferredReactionEmojis 或 perChatOverrides.preferredEmojis")
        }

        if (rationale.contains("触发提示") || rationale.contains("触发线索") || rationale.contains("表态提示"))
            && (patch.reactionTriggerHints ?? []).isEmpty {
            warnings.append("rationale 提到更新表态触发提示，但 patch 遗漏了 reactionTriggerHints")
        }

        let mentionsPerChatReaction = (
            rationale.contains("针对")
                || rationale.contains("单会话")
                || rationale.contains("特定私聊")
                || rationale.contains("已知私聊")
                || rationale.contains("私聊会话")
                || rationale.contains("具体会话")
                || rationale.contains("对应会话")
                || rationale.contains("该私聊")
        ) && (
            rationale.contains("灵敏度")
                || rationale.contains("表态")
                || rationale.contains("覆盖")
                || rationale.contains("降噪")
                || rationale.contains("表情策略")
                || rationale.contains("更积极")
        )
        if mentionsPerChatReaction && (patch.perChatOverrides ?? []).isEmpty {
            warnings.append("rationale 提到针对具体会话做定制覆盖，但 patch 遗漏了 perChatOverrides")
        } else if rationale.contains("灵敏度")
            && patch.reactionSensitivity == nil
            && !(patch.perChatOverrides ?? []).contains(where: { $0.reactionSensitivity != nil }) {
            warnings.append("rationale 提到调整表态灵敏度，但 patch 既未填写 reactionSensitivity 也未填写 perChatOverrides.reactionSensitivity")
        }

        return warnings
    }

    /// Assembles atomic `globalEdits` + `chatEdits` arrays into a deterministic `PolicyPatch` + `PolicyChange` list.
    /// Eliminates Gemini `responseSchema` one-way alphabetical FSM skipping traps on wide optional objects.
    public static func assembleProposalEdits(
        globalEdits: [GlobalPolicyEdit],
        chatEdits: [ChatPolicyEdit]
    ) -> (patch: PolicyPatch?, changes: [PolicyChange], errors: [String]) {
        var errors: [String] = []
        var changes: [PolicyChange] = []

        var maxReplyChars: Int?
        var cooldownSeconds: Double?
        var minContextMessages: Int?
        var maxContextMessages: Int?
        var suppressInGroupUnlessMentioned: Bool?
        var quietModeEnabled: Bool?
        var quietAfterDismisses: Int?
        var quietAfterIgnores: Int?
        var visualFallbackMode: String?
        var toneDirectives: [String]?
        var avoidPhrases: [String]?
        var intentPresets: [String]?
        var extraStyleSamples: [String]?
        var reactionEnabled: Bool?
        var reactionSensitivity: String?
        var maxReactions: Int?
        var preferredReactionEmojis: [String]?
        var reactionTriggerHints: [String]?

        func parseBool(_ raw: String, field: String) -> Bool? {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default:
                errors.append("\(field) 必须为布尔值 true 或 false（当前：\(raw)）")
                return nil
            }
        }

        func parseInt(_ raw: String, field: String) -> Int? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exact = Int(trimmed) { return exact }
            if let dbl = Double(trimmed), dbl.isFinite, dbl.rounded() == dbl {
                return Int(dbl)
            }
            errors.append("\(field) 必须为整数（当前：\(raw)）")
            return nil
        }

        func parseDouble(_ raw: String, field: String) -> Double? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let dbl = Double(trimmed), dbl.isFinite { return dbl }
            errors.append("\(field) 必须为数字（当前：\(raw)）")
            return nil
        }

        func parseStringList(value: String, values: [String], field: String) -> [String]? {
            var cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if cleaned.isEmpty {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("["),
                   let data = trimmed.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([String].self, from: data) {
                    cleaned = decoded.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
            }
            guard !cleaned.isEmpty else {
                errors.append("\(field) 不能为空列表（如不想修改该字段请不要写入改动清单）")
                return nil
            }
            return cleaned
        }

        func parseEmojiList(value: String, values: [String], field: String) -> [String]? {
            guard let rawList = parseStringList(value: value, values: values, field: field) else { return nil }
            var normalized: [String] = []
            var invalid: [String] = []
            var seen = Set<String>()
            for raw in rawList {
                if let canonical = FeishuReactionCatalog.normalize(raw) {
                    if seen.insert(canonical).inserted { normalized.append(canonical) }
                } else {
                    invalid.append(raw)
                }
            }
            if !invalid.isEmpty {
                errors.append("\(field) 包含不支持的飞书表情枚举：\(invalid.joined(separator: ", "))")
                return nil
            }
            return normalized
        }

        var seenGlobalFields = Set<String>()
        for edit in globalEdits {
            let field = edit.field.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = edit.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !field.isEmpty else {
                errors.append("globalEdits 存在空 field")
                continue
            }
            guard seenGlobalFields.insert(field).inserted else {
                errors.append("globalEdits 中字段 \(field) 重复")
                continue
            }
            if reason.isEmpty {
                errors.append("\(field) 必须填写一条变更原因")
            }

            var parsedOK = false
            switch field {
            case "maxReplyChars":
                if let v = parseInt(edit.value, field: field) { maxReplyChars = v; parsedOK = true }
            case "cooldownSeconds":
                if let v = parseDouble(edit.value, field: field) { cooldownSeconds = v; parsedOK = true }
            case "minContextMessages":
                if let v = parseInt(edit.value, field: field) { minContextMessages = v; parsedOK = true }
            case "maxContextMessages":
                if let v = parseInt(edit.value, field: field) { maxContextMessages = v; parsedOK = true }
            case "suppressInGroupUnlessMentioned":
                if let v = parseBool(edit.value, field: field) { suppressInGroupUnlessMentioned = v; parsedOK = true }
            case "quietModeEnabled":
                if let v = parseBool(edit.value, field: field) { quietModeEnabled = v; parsedOK = true }
            case "quietAfterDismisses":
                if let v = parseInt(edit.value, field: field) { quietAfterDismisses = v; parsedOK = true }
            case "quietAfterIgnores":
                if let v = parseInt(edit.value, field: field) { quietAfterIgnores = v; parsedOK = true }
            case "visualFallbackMode":
                let v = edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if VisualFallbackMode(rawValue: v) != nil {
                    visualFallbackMode = v; parsedOK = true
                } else {
                    errors.append("visualFallbackMode 取值无效（当前：\(edit.value)）")
                }
            case "toneDirectives":
                if let v = parseStringList(value: edit.value, values: edit.values, field: field) { toneDirectives = v; parsedOK = true }
            case "avoidPhrases":
                if let v = parseStringList(value: edit.value, values: edit.values, field: field) { avoidPhrases = v; parsedOK = true }
            case "intentPresets":
                if let v = parseStringList(value: edit.value, values: edit.values, field: field) { intentPresets = v; parsedOK = true }
            case "extraStyleSamples":
                if let v = parseStringList(value: edit.value, values: edit.values, field: field) { extraStyleSamples = v; parsedOK = true }
            case "reactionEnabled":
                if let v = parseBool(edit.value, field: field) { reactionEnabled = v; parsedOK = true }
            case "reactionSensitivity":
                let v = edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if ReactionSensitivity(rawValue: v) != nil {
                    reactionSensitivity = v; parsedOK = true
                } else {
                    errors.append("reactionSensitivity 取值无效（当前：\(edit.value)）")
                }
            case "maxReactions":
                if let v = parseInt(edit.value, field: field) { maxReactions = v; parsedOK = true }
            case "preferredReactionEmojis":
                if let v = parseEmojiList(value: edit.value, values: edit.values, field: field) { preferredReactionEmojis = v; parsedOK = true }
            case "reactionTriggerHints":
                if let v = parseStringList(value: edit.value, values: edit.values, field: field) { reactionTriggerHints = v; parsedOK = true }
            default:
                errors.append("globalEdits 包含未知字段：\(field)")
            }

            if parsedOK {
                changes.append(PolicyChange(field: field, reason: reason))
            }
        }

        struct ChatAccumulator {
            let chatId: String
            var chatName: String
            var maxReplyChars: Int?
            var suppressInGroupUnlessMentioned: Bool?
            var quietModeEnabled: Bool?
            var maxContextMessages: Int?
            var toneNote: String?
            var extraAvoidPhrases: [String]?
            var reactionSensitivity: String?
            var preferredEmojis: [String]?
        }

        var chatOrder: [String] = []
        var chatMap: [String: ChatAccumulator] = [:]
        var seenChatFieldKeys = Set<String>()

        for edit in chatEdits {
            let chatId = edit.chatId.trimmingCharacters(in: .whitespacesAndNewlines)
            let chatName = edit.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
            let field = edit.field.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = edit.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chatId.isEmpty else {
                errors.append("chatEdits 必须提供唯一 chatId")
                continue
            }
            guard !field.isEmpty else {
                errors.append("chatEdits[\(chatId)] 存在空 field")
                continue
            }
            let dedupKey = "\(chatId)::\(field)"
            guard seenChatFieldKeys.insert(dedupKey).inserted else {
                errors.append("chatEdits 中 \(chatId).\(field) 重复")
                continue
            }
            if reason.isEmpty {
                errors.append("perChatOverrides[\(chatId)].\(field) 必须填写一条变更原因")
            }

            if chatMap[chatId] == nil {
                chatOrder.append(chatId)
                chatMap[chatId] = ChatAccumulator(chatId: chatId, chatName: chatName)
            } else if chatMap[chatId]?.chatName.isEmpty == true, !chatName.isEmpty {
                chatMap[chatId]?.chatName = chatName
            }

            let label = "perChatOverrides[\(chatId)].\(field)"
            var parsedOK = false
            switch field {
            case "maxReplyChars":
                if let v = parseInt(edit.value, field: label) { chatMap[chatId]?.maxReplyChars = v; parsedOK = true }
            case "suppressInGroupUnlessMentioned":
                if let v = parseBool(edit.value, field: label) { chatMap[chatId]?.suppressInGroupUnlessMentioned = v; parsedOK = true }
            case "quietModeEnabled":
                if let v = parseBool(edit.value, field: label) { chatMap[chatId]?.quietModeEnabled = v; parsedOK = true }
            case "maxContextMessages":
                if let v = parseInt(edit.value, field: label) { chatMap[chatId]?.maxContextMessages = v; parsedOK = true }
            case "toneNote":
                let v = edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty {
                    chatMap[chatId]?.toneNote = v; parsedOK = true
                } else {
                    errors.append("\(label) 必须填写非空文本")
                }
            case "extraAvoidPhrases":
                if let v = parseStringList(value: edit.value, values: edit.values, field: label) { chatMap[chatId]?.extraAvoidPhrases = v; parsedOK = true }
            case "reactionSensitivity":
                let v = edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if ReactionSensitivity(rawValue: v) != nil {
                    chatMap[chatId]?.reactionSensitivity = v; parsedOK = true
                } else {
                    errors.append("\(label) reactionSensitivity 取值无效（当前：\(edit.value)）")
                }
            case "preferredEmojis":
                if let v = parseEmojiList(value: edit.value, values: edit.values, field: label) { chatMap[chatId]?.preferredEmojis = v; parsedOK = true }
            default:
                errors.append("chatEdits[\(chatId)] 包含未知字段：\(field)")
            }

            if parsedOK {
                changes.append(PolicyChange(field: "perChatOverrides", chatId: chatId, chatField: field, reason: reason))
            }
        }

        let assembledOverrides: [PerChatOverridePatch]? = chatOrder.isEmpty ? nil : chatOrder.compactMap { id in
            guard let acc = chatMap[id] else { return nil }
            let hasAny = acc.maxReplyChars != nil
                || acc.suppressInGroupUnlessMentioned != nil
                || acc.quietModeEnabled != nil
                || acc.maxContextMessages != nil
                || acc.toneNote != nil
                || acc.extraAvoidPhrases != nil
                || acc.reactionSensitivity != nil
                || acc.preferredEmojis != nil
            guard hasAny else { return nil }
            return PerChatOverridePatch(
                chatId: acc.chatId,
                chatName: acc.chatName,
                maxReplyChars: acc.maxReplyChars,
                suppressInGroupUnlessMentioned: acc.suppressInGroupUnlessMentioned,
                quietModeEnabled: acc.quietModeEnabled,
                maxContextMessages: acc.maxContextMessages,
                toneNote: acc.toneNote,
                extraAvoidPhrases: acc.extraAvoidPhrases,
                reactionSensitivity: acc.reactionSensitivity,
                preferredEmojis: acc.preferredEmojis
            )
        }

        let candidatePatch = PolicyPatch(
            maxReplyChars: maxReplyChars,
            cooldownSeconds: cooldownSeconds,
            minContextMessages: minContextMessages,
            maxContextMessages: maxContextMessages,
            suppressInGroupUnlessMentioned: suppressInGroupUnlessMentioned,
            quietModeEnabled: quietModeEnabled,
            quietAfterDismisses: quietAfterDismisses,
            quietAfterIgnores: quietAfterIgnores,
            visualFallbackMode: visualFallbackMode,
            toneDirectives: toneDirectives,
            avoidPhrases: avoidPhrases,
            intentPresets: intentPresets,
            extraStyleSamples: extraStyleSamples,
            reactionEnabled: reactionEnabled,
            reactionSensitivity: reactionSensitivity,
            maxReactions: maxReactions,
            preferredReactionEmojis: preferredReactionEmojis,
            reactionTriggerHints: reactionTriggerHints,
            perChatOverrides: (assembledOverrides?.isEmpty ?? true) ? nil : assembledOverrides
        )

        return (candidatePatch.hasAnyFieldChange ? candidatePatch : nil, changes, errors)
    }

    /// Builds a targeted follow-up repair prompt when Neon's first pass failed structural validation.
    public static func buildDiagnosisRepairPrompt(
        originalUserPrompt: String,
        previousRawJSON: String,
        warnings: [String]
    ) -> String {
        [
            originalUserPrompt,
            "",
            "---",
            "【自检修正要求（上一次提案未通过校验，请修正以下问题并确保 globalEdits/chatEdits 与 rationale 一致；若无有效变更则 shouldUpdate=false 且两数组均返回 []，重新输出完整 JSON）】：",
            warnings.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"),
            "",
            "你上一次输出的 JSON（请保留合理诊断，按上述报错精确修正 globalEdits / chatEdits）：",
            String(previousRawJSON.prefix(3500)),
        ].joined(separator: "\n")
    }

    public static func applyProposal(
        _ proposal: PolicyProposal,
        to current: StrategyPolicy
    ) -> StrategyPolicy {
        var next = current
        guard let patch = proposal.patch else { return next.sanitized() }

        if let cooldown = patch.cooldownSeconds {
            next.triggerPolicy.cooldownSeconds = cooldown
        }
        if let enabled = patch.quietModeEnabled { next.triggerPolicy.quietModeEnabled = enabled }
        if let count = patch.quietAfterDismisses { next.triggerPolicy.quietAfterDismisses = count }
        if let count = patch.quietAfterIgnores { next.triggerPolicy.quietAfterIgnores = count }
        if let minCtx = patch.minContextMessages {
            next.triggerPolicy.minContextMessages = minCtx
        }
        if let maxCtx = patch.maxContextMessages {
            next.triggerPolicy.maxContextMessages = maxCtx
        }
        if let suppress = patch.suppressInGroupUnlessMentioned {
            next.triggerPolicy.suppressInGroupUnlessMentioned = suppress
        }
        if let visualRaw = patch.visualFallbackMode,
           let mode = VisualFallbackMode(rawValue: visualRaw) {
            next.triggerPolicy.visualFallbackMode = mode
        }

        if let maxChars = patch.maxReplyChars {
            next.promptPolicy.maxReplyChars = maxChars
        }
        if let directives = patch.toneDirectives, !directives.isEmpty {
            next.promptPolicy.toneDirectives = directives
        }
        if let avoids = patch.avoidPhrases, !avoids.isEmpty {
            next.promptPolicy.avoidPhrases = avoids
        }
        if let intents = patch.intentPresets, !intents.isEmpty {
            next.promptPolicy.intentPresets = intents
        }
        if let samples = patch.extraStyleSamples, !samples.isEmpty {
            next.promptPolicy.extraStyleSamples = samples
        }

        if let reactionEnabled = patch.reactionEnabled {
            next.reactionPolicy.enabled = reactionEnabled
        }
        if let sensRaw = patch.reactionSensitivity,
           let sens = ReactionSensitivity(rawValue: sensRaw) {
            next.reactionPolicy.sensitivity = sens
        }
        if let maxReactions = patch.maxReactions {
            next.reactionPolicy.maxReactions = maxReactions
        }
        if let preferredEmojis = patch.preferredReactionEmojis, !preferredEmojis.isEmpty {
            next.reactionPolicy.preferredEmojis = preferredEmojis
        }
        if let hints = patch.reactionTriggerHints, !hints.isEmpty {
            next.reactionPolicy.triggerHints = hints
        }

        if let chatPatches = patch.perChatOverrides {
            for item in chatPatches {
                let key = !item.chatId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? item.chatId.trimmingCharacters(in: .whitespacesAndNewlines)
                    : item.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                let old = next.perChatOverrides[key] ?? ChatPolicyOverride(chatName: item.chatName)
                var existing = old
                let effective = current.effectivePolicy(forChatId: key, chatName: item.chatName)
                if let maxChars = item.maxReplyChars, min(35, max(8, maxChars)) != effective.maxReplyChars {
                    existing.maxReplyChars = maxChars
                }
                if let suppress = item.suppressInGroupUnlessMentioned, suppress != effective.suppressInGroupUnlessMentioned {
                    existing.suppressInGroupUnlessMentioned = suppress
                }
                if let enabled = item.quietModeEnabled, enabled != effective.quietModeEnabled, next.triggerPolicy.quietModeEnabled {
                    existing.quietModeEnabled = enabled
                }
                if let maxCtx = item.maxContextMessages, min(30, max(4, effective.minContextMessages, maxCtx)) != effective.maxContextMessages {
                    existing.maxContextMessages = maxCtx
                }
                if let toneNote = item.toneNote {
                    existing.toneNote = toneNote
                }
                if let extraAvoids = item.extraAvoidPhrases, !extraAvoids.isEmpty {
                    existing.extraAvoidPhrases = extraAvoids
                }
                if let sensRaw = item.reactionSensitivity,
                   let sens = ReactionSensitivity(rawValue: sensRaw), sens != effective.reactionSensitivity {
                    existing.reactionSensitivity = sens
                }
                if let emojis = item.preferredEmojis, !emojis.isEmpty {
                    existing.preferredEmojis = emojis
                }
                if existing.sanitized() != old { next.perChatOverrides[key] = existing.sanitized() }
            }
        }

        return next.sanitized()
    }

    public static func persistReport(
        _ report: StrategyDiagnosisReport,
        runId: String,
        createdAt: Date,
        modelName: String,
        thinkingLevel: String,
        triggerReason: String,
        policyVersion: Int,
        summary: TelemetrySummary,
        proposalsDirectory: URL,
        review: ProposalReview? = nil
    ) throws -> (reportURL: URL, backlogURL: URL) {
        let fm = FileManager.default
        try fm.createDirectory(at: proposalsDirectory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
        formatter.dateFormat = "yyyy-MM-dd"
        let dateStr = formatter.string(from: createdAt)
        let shortId = String(runId.prefix(8))

        let reportURL = proposalsDirectory.appendingPathComponent("\(dateStr)-\(shortId).md")
        let backlogURL = proposalsDirectory.appendingPathComponent("backlog.md")

        let hitPct = Int((summary.shortReplyHitRate * 100).rounded())
        let adoptPct = Int((summary.pillAdoptionRate * 100).rounded())
        let longPct = Int((summary.longFormRatio * 100).rounded())

        var md: [String] = [
            "# Neon 策略诊断报告（\(dateStr) / \(shortId)）",
            "",
            "- **模型**：`\(modelName)`（`thinkingLevel: \(thinkingLevel)`）",
            "- **触发原因**：\(triggerReason)",
            "- **评估策略版本**：v\(policyVersion)",
            report.insufficientSample == true ? "> 样本不足，仅供参考" : "",
            "- **健康度评估**：\(report.healthAssessment)",
            "- **指标快照**：展示 \(summary.totalShown)｜核对 \(summary.reconciledTotal)｜短句命中率 \(hitPct)%｜采纳率 \(adoptPct)%｜长文隔离 \(longPct)%",
            "",
            "## 总结",
            report.summary,
            "",
            "## 根因定位",
        ]
        if report.rootCauses.isEmpty {
            md.append("- 暂无明显系统性根因。")
        } else {
            md.append(contentsOf: report.rootCauses.map { "- \($0)" })
        }

        if !report.blindSpots.isEmpty {
            md.append("")
            md.append("## 观测盲区")
            md.append(contentsOf: report.blindSpots.map { "- \($0)" })
        }

        md.append("")
        md.append("## A 类：可热更新策略提案（需人工审批）")
        if let proposal = report.policyProposal, proposal.shouldUpdate {
            md.append("- **信心 / 预期收益**：\(proposal.confidence) / \(proposal.expectedLift)")
            md.append("- **调整依据**：\(proposal.rationale)")
            if let review { md.append(contentsOf: review.differences.map { "- \($0)" }) }
            let warnings = review?.errors ?? (proposal.changes == nil ? validateProposalConsistency(proposal) : [])
            if !warnings.isEmpty {
                md.append("- **⚠️ 补丁一致性提醒**：\(warnings.joined(separator: "；"))")
            }
            if let patch = proposal.patch,
               let data = try? JSONEncoder.prettySortedEncoder.encode(patch),
               let jsonStr = String(data: data, encoding: .utf8) {
                md.append("")
                md.append("```json")
                md.append(jsonStr)
                md.append("```")
            }
        } else {
            md.append("- 本轮无需热更新策略参数。")
        }

        md.append("")
        md.append("## B 类：工程研发需求（需开发与上线）")
        if report.engineeringRequirements.isEmpty {
            md.append("- 本轮无新增工程需求。")
        } else {
            for req in report.engineeringRequirements {
                md.append("### [\(req.priority)] \(req.title) (`\(req.id)`)")
                md.append("- **目标模块**：`\(req.targetArea)`")
                md.append("- **问题证据**：\(req.problemEvidence)")
                md.append("- **建议方案**：\(req.suggestedDesign)")
                md.append("")
            }
        }

        try md.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)

        // Append deduplicated Class B requirements into backlog.md
        if !report.engineeringRequirements.isEmpty {
            let existing = (try? String(contentsOf: backlogURL, encoding: .utf8)) ?? "# LarkPredict 策略工程需求 Backlog（Neon 提需 -> Antigravity 研发）\n\n"
            var updated = existing
            var appendedAny = false
            for req in report.engineeringRequirements {
                let marker = "[\(req.priority)] \(req.title)"
                if updated.contains("`\(req.id)`") || updated.contains(marker) {
                    continue
                }
                if !appendedAny && !updated.hasSuffix("\n\n") {
                    updated += "\n"
                }
                appendedAny = true
                updated += """
                ## \(marker) · `\(req.id)`
                - **状态**：Pending（来源：`\(dateStr)-\(shortId).md`）
                - **目标模块**：`\(req.targetArea)`
                - **问题证据**：\(req.problemEvidence)
                - **建议方案**：\(req.suggestedDesign)

                """
            }
            if appendedAny || !fm.fileExists(atPath: backlogURL.path) {
                try updated.write(to: backlogURL, atomically: true, encoding: .utf8)
            }
        } else if !fm.fileExists(atPath: backlogURL.path) {
            let header = "# LarkPredict 策略工程需求 Backlog（Neon 提需 -> Antigravity 研发）\n\n（暂无待办需求）\n"
            try header.write(to: backlogURL, atomically: true, encoding: .utf8)
        }

        return (reportURL, backlogURL)
    }

    /// Privacy-safe self-DM digest: aggregate metrics & action status ONLY, zero user chat text.
    public static func buildFeishuDigestMarkdown(
        report: StrategyDiagnosisReport,
        summary: TelemetrySummary,
        policyVersion: Int,
        reportPath: String,
        backlogPath: String,
        proposalInvalid: Bool = false
    ) -> String {
        let hitPct = Int((summary.shortReplyHitRate * 100).rounded())
        let adoptPct = Int((summary.pillAdoptionRate * 100).rounded())
        let longPct = Int((summary.longFormRatio * 100).rounded())

        var lines: [String] = [
            "**LarkPredict · Neon 策略巡检简报**",
            "- 策略版本：v\(policyVersion)｜健康度：\(report.healthAssessment)",
            "- 短句命中率：\(hitPct)%（样本 \(summary.inScopeReplyCount)）｜采纳率：\(adoptPct)%｜长文隔离：\(longPct)%",
            "- 结论：\(report.summary)",
        ]
        if report.insufficientSample == true { lines.append("- 样本不足，仅供参考") }
        if proposalInvalid {
            lines.append("- A 类策略提案：校验未通过，不能批准")
        } else if let proposal = report.policyProposal, proposal.shouldUpdate {
            lines.append("- A 类策略提案：**待你审批**（预期：\(proposal.expectedLift)）")
        } else {
            lines.append("- A 类策略提案：本轮暂无需调参")
        }
        if !report.engineeringRequirements.isEmpty {
            let titles = report.engineeringRequirements.prefix(3).map { "[\($0.priority)] \($0.title)" }
            lines.append("- B 类工程需求（\(report.engineeringRequirements.count) 项）：\(titles.joined(separator: "；"))")
        }
        if !summary.semanticMissBreakdown.isEmpty {
            let breakdown = summary.semanticMissBreakdown
                .sorted { $0.value > $1.value }
                .map { k, v in
                    let label = SemanticMissCategory(rawValue: k)?.displayLabel ?? k
                    return "\(label)(\(k))×\(v)"
                }
                .joined(separator: "，")
            lines.append("- 短句错题语义归因分布（Decision 1）: \(breakdown)")
        }

        if let reg = summary.regressionWarning {
            lines.append("- ⚠️ \(reg.message)")
        }
        lines.append("- 请在状态栏 **策略进化中心** 查看或审批；报告：`\(URL(fileURLWithPath: reportPath).lastPathComponent)` / Backlog：`\(URL(fileURLWithPath: backlogPath).lastPathComponent)`")
        return lines.joined(separator: "\n")
    }
}

private extension JSONEncoder {
    static var prettySortedEncoder: JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }
}
