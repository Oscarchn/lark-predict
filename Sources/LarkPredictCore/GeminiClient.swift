import Foundation

public enum GeminiClientError: Error, LocalizedError, Equatable {
    case invalidEndpoint
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case malformedJSON
    case truncatedMaxTokens

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Invalid Gemini endpoint URL"
        case .httpError(let code, let msg): return "Gemini HTTP \(code): \(msg)"
        case .emptyResponse: return "Gemini returned no candidates"
        case .malformedJSON: return "Gemini structured JSON parsing failed"
        case .truncatedMaxTokens: return "Gemini output hit MAX_TOKENS limit before completing JSON"
        }
    }
}

/// Async client for Gemini REST `generateContent` and `v1beta/decisions` (`gemini-decision-1`) endpoints.
public final class GeminiClient: @unchecked Sendable {
    public static let decisionsEndpointURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!

    private let session: URLSession
    private let strategySession: URLSession
    private let decisionSession: URLSession

    public init(
        timeoutSeconds: TimeInterval = 18.0,
        strategyTimeoutSeconds: TimeInterval = 120.0,
        decisionTimeoutSeconds: TimeInterval = 8.0
    ) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds + 4.0
        self.session = URLSession(configuration: cfg)

        let strategyCfg = URLSessionConfiguration.ephemeral
        strategyCfg.timeoutIntervalForRequest = strategyTimeoutSeconds
        strategyCfg.timeoutIntervalForResource = strategyTimeoutSeconds + 15.0
        self.strategySession = URLSession(configuration: strategyCfg)

        let decisionCfg = URLSessionConfiguration.ephemeral
        decisionCfg.timeoutIntervalForRequest = decisionTimeoutSeconds
        decisionCfg.timeoutIntervalForResource = decisionTimeoutSeconds + 3.0
        self.decisionSession = URLSession(configuration: decisionCfg)
    }

    /// Enforces required thinkingLevel per model:
    /// - `gemini-4-neon`: `"HIGH"` for deep offline strategy diagnosis.
    /// - `gemini-4-hydrogen`: MUST be `"LOW"` (never omit, never pass `"MINIMAL"`).
    /// - `gemini-3.5-flash-lite`: `"MINIMAL"`.
    public static func thinkingLevel(for model: String) -> String {
        let lower = model.lowercased()
        if lower.contains("neon") {
            return "HIGH"
        }
        if lower.contains("flash-lite") {
            return "MINIMAL"
        }
        return "LOW"
    }

    public static func endpointURL(for model: String) -> URL? {
        let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        return URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent")
    }

    public static func buildReplyRequestBody(
        model: String,
        systemInstruction: String,
        userPrompt: String,
        jpegImageData: Data?,
        includeReactions: Bool = false,
        includeAsk: Bool = false
    ) throws -> Data {
        var userParts: [[String: Any]] = [["text": userPrompt]]
        if let jpegImageData, !jpegImageData.isEmpty {
            userParts.append([
                "inlineData": [
                    "mimeType": "image/jpeg",
                    "data": jpegImageData.base64EncodedString(),
                ],
            ])
        }

        var schemaProperties: [String: Any] = [
            "suggestions": [
                "type": "ARRAY",
                "items": [
                    "type": "OBJECT",
                    "properties": [
                        "label": ["type": "STRING"],
                        "text": ["type": "STRING"],
                    ],
                    "required": ["label", "text"],
                ],
            ],
        ]
        var schemaRequired: [String] = ["suggestions"]
        if includeReactions {
            schemaProperties["reactions"] = [
                "type": "ARRAY",
                "items": [
                    "type": "OBJECT",
                    "properties": [
                        "emojiType": [
                            "type": "STRING",
                            "enum": FeishuReactionCatalog.allowedEmojiTypes,
                        ],
                        "label": ["type": "STRING"],
                    ],
                    "required": ["emojiType", "label"],
                ],
            ]
            schemaRequired.append("reactions")
        }
        if includeAsk {
            schemaProperties["ask"] = ["type": "STRING"]
            schemaRequired.append("ask")
        }

        let payload: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": systemInstruction]],
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": userParts,
                ],
            ],
            "generationConfig": [
                "temperature": 0.45,
                "thinkingConfig": [
                    "thinkingLevel": thinkingLevel(for: model),
                ],
                "responseMimeType": "application/json",
                "responseSchema": [
                    "type": "OBJECT",
                    "properties": schemaProperties,
                    "required": schemaRequired,
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func buildReactionRequestBody(
        model: String,
        systemInstruction: String,
        userPrompt: String,
        allowedEmojiTypes: [String] = FeishuReactionCatalog.allowedEmojiTypes
    ) throws -> Data {
        let emojiEnum = allowedEmojiTypes.isEmpty ? FeishuReactionCatalog.allowedEmojiTypes : allowedEmojiTypes
        let payload: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": systemInstruction]],
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [["text": userPrompt]],
                ],
            ],
            "generationConfig": [
                "temperature": 0.2,
                "maxOutputTokens": 1024,
                "thinkingConfig": [
                    "thinkingLevel": thinkingLevel(for: model),
                ],
                "responseMimeType": "application/json",
                "responseSchema": [
                    "type": "OBJECT",
                    "properties": [
                        "reactions": [
                            "type": "ARRAY",
                            "items": [
                                "type": "OBJECT",
                                "properties": [
                                    "emojiType": [
                                        "type": "STRING",
                                        "enum": emojiEnum,
                                    ],
                                    "label": ["type": "STRING"],
                                ],
                                "required": ["emojiType", "label"],
                            ],
                        ],
                    ],
                    "required": ["reactions"],
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func buildDraftTextRequestBody(
        task: DraftTextTask = .continuation,
        model: String,
        systemInstruction: String,
        userPrompt: String
    ) throws -> Data {
        let payload: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": systemInstruction]],
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [["text": userPrompt]],
                ],
            ],
            "generationConfig": [
                "temperature": 0.25,
                "thinkingConfig": [
                    "thinkingLevel": thinkingLevel(for: model),
                ],
                "responseMimeType": "application/json",
                "responseSchema": [
                    "type": "OBJECT",
                    "properties": [
                        task.rawValue: ["type": "STRING"],
                    ],
                    "required": [task.rawValue],
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public func predictReplies(
        apiKey: String,
        model: String,
        systemInstruction: String,
        userPrompt: String,
        jpegImageData: Data? = nil,
        includeAsk: Bool = false
    ) async throws -> (suggestions: [ReplySuggestion], reactions: [ReactionSuggestion], ask: String?, metrics: PredictionMetrics) {
        guard let url = Self.endpointURL(for: model) else {
            throw GeminiClientError.invalidEndpoint
        }
        let bodyData = try Self.buildReplyRequestBody(
            model: model,
            systemInstruction: systemInstruction,
            userPrompt: userPrompt,
            jpegImageData: jpegImageData,
            includeAsk: includeAsk
        )

        let started = ContinuousClock.now
        let (data, statusCode) = try await post(url: url, apiKey: apiKey, bodyData: bodyData)
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseReplyAndReactionsEnvelope(from: data)
        let metrics = PredictionMetrics(
            model: model,
            thinkingLevel: Self.thinkingLevel(for: model),
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: jpegImageData != nil
        )
        AppLog.info("Gemini reply model=\(metrics.model) level=\(metrics.thinkingLevel) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms reactions=\(parsed.reactions.count) visual=\(metrics.usedVisualContext) tokens(p=\(metrics.promptTokens),t=\(metrics.thoughtsTokens),c=\(metrics.candidateTokens))")
        return (parsed.suggestions, parsed.reactions, includeAsk ? parsed.ask : nil, metrics)
    }

    public func predictReactions(
        apiKey: String,
        model: String,
        systemInstruction: String,
        userPrompt: String,
        allowedEmojiTypes: [String] = FeishuReactionCatalog.allowedEmojiTypes
    ) async throws -> (reactions: [ReactionSuggestion], metrics: PredictionMetrics) {
        guard let url = Self.endpointURL(for: model) else {
            throw GeminiClientError.invalidEndpoint
        }
        let bodyData = try Self.buildReactionRequestBody(
            model: model,
            systemInstruction: systemInstruction,
            userPrompt: userPrompt,
            allowedEmojiTypes: allowedEmojiTypes
        )

        let started = ContinuousClock.now
        let (data, statusCode) = try await post(url: url, apiKey: apiKey, bodyData: bodyData)
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseReactionsEnvelope(from: data)
        let metrics = PredictionMetrics(
            model: model,
            thinkingLevel: Self.thinkingLevel(for: model),
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: false
        )
        AppLog.info("Gemini reactions model=\(metrics.model) level=\(metrics.thinkingLevel) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms count=\(parsed.reactions.count)")
        return (parsed.reactions, metrics)
    }

    public func predictDraftText(
        task: DraftTextTask = .continuation,
        apiKey: String,
        model: String,
        systemInstruction: String,
        userPrompt: String
    ) async throws -> (text: String, metrics: PredictionMetrics) {
        guard let url = Self.endpointURL(for: model) else {
            throw GeminiClientError.invalidEndpoint
        }
        let bodyData = try Self.buildDraftTextRequestBody(
            task: task,
            model: model,
            systemInstruction: systemInstruction,
            userPrompt: userPrompt
        )

        let started = ContinuousClock.now
        let (data, statusCode) = try await post(url: url, apiKey: apiKey, bodyData: bodyData)
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseDraftTextEnvelope(from: data, task: task)
        let metrics = PredictionMetrics(
            model: model,
            thinkingLevel: Self.thinkingLevel(for: model),
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: false
        )
        AppLog.info("Gemini \(task.rawValue) model=\(metrics.model) level=\(metrics.thinkingLevel) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms")
        return (parsed.text, metrics)
    }

    public static func buildStrategyDiagnosisRequestBody(
        model: String = "gemini-4-neon",
        systemInstruction: String,
        userPrompt: String
    ) throws -> Data {
        let allowedEmojisHint = FeishuReactionCatalog.allowedEmojiTypes.joined(separator: "/")
        let responseSchema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "healthAssessment": ["type": "STRING"],
                "summary": ["type": "STRING"],
                "rootCauses": [
                    "type": "ARRAY",
                    "items": ["type": "STRING"],
                ],
                "blindSpots": [
                    "type": "ARRAY",
                    "items": ["type": "STRING"],
                ],
                "policyProposal": [
                    "type": "OBJECT",
                    "properties": [
                        "shouldUpdate": ["type": "BOOLEAN"],
                        "globalEdits": [
                            "type": "ARRAY",
                            "description": "全局策略原子改动数组（按任意重要性顺序输出，只包含真正要改的字段；不改或 shouldUpdate=false 时返回 []）。",
                            "items": [
                                "type": "OBJECT",
                                "properties": [
                                    "field": [
                                        "type": "STRING",
                                        "enum": PolicyPatch.globalFieldNames,
                                    ],
                                    "value": [
                                        "type": "STRING",
                                        "description": "标量字段的新值字符串（如 \"true\"、\"3\"、\"45\"、\"proactive\"、\"onMiss\"）；列表字段填 \"\"。",
                                    ],
                                    "values": [
                                        "type": "ARRAY",
                                        "description": "列表字段（toneDirectives/avoidPhrases/intentPresets/extraStyleSamples/preferredReactionEmojis/reactionTriggerHints）的完整非空新列表；标量字段填 []。表情合法值：\(allowedEmojisHint)。",
                                        "items": ["type": "STRING"],
                                    ],
                                    "reason": [
                                        "type": "STRING",
                                        "description": "修改该全局字段的简明业务依据",
                                    ],
                                ],
                                "required": ["field", "value", "values", "reason"],
                                "propertyOrdering": ["field", "value", "values", "reason"],
                            ],
                        ],
                        "chatEdits": [
                            "type": "ARRAY",
                            "description": "单会话定制原子改动数组（按任意顺序输出；同一 chatId 改多个字段就写多条；不改或 shouldUpdate=false 时返回 []）。",
                            "items": [
                                "type": "OBJECT",
                                "properties": [
                                    "chatId": [
                                        "type": "STRING",
                                        "description": "必须使用提示词中出现的真实 oc_... 会话 ID",
                                    ],
                                    "chatName": ["type": "STRING"],
                                    "field": [
                                        "type": "STRING",
                                        "enum": PerChatOverridePatch.editableFieldNames,
                                    ],
                                    "value": [
                                        "type": "STRING",
                                        "description": "标量字段的新值字符串（如 \"true\"、\"proactive\" 或 toneNote 文本）；列表字段填 \"\"。",
                                    ],
                                    "values": [
                                        "type": "ARRAY",
                                        "description": "列表字段（preferredEmojis/extraAvoidPhrases）的完整非空新列表；标量字段填 []。表情合法值：\(allowedEmojisHint)。",
                                        "items": ["type": "STRING"],
                                    ],
                                    "reason": [
                                        "type": "STRING",
                                        "description": "修改该会话此项配置的简明依据",
                                    ],
                                ],
                                "required": ["chatId", "chatName", "field", "value", "values", "reason"],
                                "propertyOrdering": ["chatId", "chatName", "field", "value", "values", "reason"],
                            ],
                        ],
                        "rationale": [
                            "type": "STRING",
                            "description": "概括上面 globalEdits 与 chatEdits 中实际列出的改动，严禁提及未出现在两数组中的字段。",
                        ],
                        "expectedLift": ["type": "STRING"],
                        "confidence": [
                            "type": "STRING",
                            "enum": ["high", "medium", "low"],
                        ],
                    ],
                    "required": ["shouldUpdate", "globalEdits", "chatEdits", "rationale", "expectedLift", "confidence"],
                    "propertyOrdering": ["shouldUpdate", "globalEdits", "chatEdits", "rationale", "expectedLift", "confidence"],
                ],
                "engineeringRequirements": [
                    "type": "ARRAY",
                    "items": [
                        "type": "OBJECT",
                        "properties": [
                            "id": ["type": "STRING"],
                            "priority": [
                                "type": "STRING",
                                "enum": ["P0", "P1", "P2"],
                            ],
                            "title": ["type": "STRING"],
                            "targetArea": ["type": "STRING"],
                            "problemEvidence": ["type": "STRING"],
                            "suggestedDesign": ["type": "STRING"],
                        ],
                        "required": ["id", "priority", "title", "targetArea", "problemEvidence", "suggestedDesign"],
                        "propertyOrdering": ["id", "priority", "title", "targetArea", "problemEvidence", "suggestedDesign"],
                    ],
                ],
            ],
            "required": [
                "healthAssessment",
                "summary",
                "rootCauses",
                "blindSpots",
                "policyProposal",
                "engineeringRequirements",
            ],
            "propertyOrdering": [
                "healthAssessment",
                "summary",
                "rootCauses",
                "blindSpots",
                "policyProposal",
                "engineeringRequirements",
            ],
        ]

        let body: [String: Any] = [
            "systemInstruction": [
                "parts": [
                    ["text": systemInstruction],
                ],
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": userPrompt],
                    ],
                ],
            ],
            "generationConfig": [
                "temperature": 0.2,
                "maxOutputTokens": 65536,
                "responseMimeType": "application/json",
                "responseSchema": responseSchema,
                "thinkingConfig": [
                    "thinkingLevel": Self.thinkingLevel(for: model),
                ],
            ],
        ]

        return try JSONSerialization.data(withJSONObject: body)
    }

    public func diagnoseStrategy(
        apiKey: String,
        model: String = "gemini-4-neon",
        systemInstruction: String,
        userPrompt: String
    ) async throws -> (
        report: StrategyDiagnosisReport,
        rawJSON: String,
        latencyMs: Int,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.httpError(statusCode: 401, message: "Missing Gemini API key")
        }

        let start = Date()
        guard let url = Self.endpointURL(for: model) else {
            throw GeminiClientError.invalidEndpoint
        }
        let bodyData = try Self.buildStrategyDiagnosisRequestBody(
            model: model,
            systemInstruction: systemInstruction,
            userPrompt: userPrompt
        )
        let (data, statusCode) = try await post(url: url, apiKey: trimmedKey, bodyData: bodyData, useStrategySession: true)
        let latencyMs = Int(Date().timeIntervalSince(start) * 1000)

        let finishReason = Self.extractFinishReason(from: data)
        let parsed = try Self.parseStrategyDiagnosisEnvelope(from: data)
        AppLog.info("Gemini strategy diagnosis model=\(model) status=\(statusCode) finishReason=\(finishReason) elapsed=\(latencyMs)ms tokens(p=\(parsed.promptTokens),t=\(parsed.thoughtsTokens),c=\(parsed.candidateTokens))")
        return (parsed.report, parsed.rawJSON, latencyMs, parsed.promptTokens, parsed.thoughtsTokens, parsed.candidateTokens)
    }

    // MARK: - Gemini Decisions API (`gemini-decision-1`, 0 output tokens)

    /// Calibrated probability threshold for showing fast reaction droplets per policy sensitivity.
    public static func reactionDecisionThreshold(for sensitivity: ReactionSensitivity) -> Double {
        switch sensitivity {
        case .conservative: return 0.78
        case .balanced: return 0.60
        case .proactive: return 0.45
        }
    }

    /// Effective probability threshold for a chat, honoring any global `thresholdOverride` in `StrategyPolicy`.
    public static func effectiveReactionThreshold(for policy: EffectiveChatPolicy) -> Double {
        if let override = policy.reactionThresholdOverride {
            return min(0.95, max(0.05, override))
        }
        return reactionDecisionThreshold(for: policy.reactionSensitivity)
    }

    public static func buildReactionDecisionRequestBody(
        model: String = "gemini-decision-1",
        owner: OwnerProfile,
        chatName: String,
        chatType: String,
        messages: [ChatMessage],
        axVisibleFallback: [String],
        policy: EffectiveChatPolicy
    ) throws -> Data {
        let ownerName = owner.selfName.isEmpty ? "用户本人" : owner.selfName
        let chatTypeDesc: String
        switch chatType {
        case "group": chatTypeDesc = "群聊 (group)"
        case "p2p": chatTypeDesc = "单聊 (p2p)"
        case "thread": chatTypeDesc = "话题串 (thread)"
        default: chatTypeDesc = chatType
        }

        var inputLines: [String] = [
            "用户身份：\(ownerName)",
        ]
        if !owner.ownerContext.isEmpty {
            inputLines.append("职责背景：\(owner.ownerContext)")
        }
        inputLines.append("当前飞书会话：\(chatName.isEmpty ? "未命名会话" : chatName) [\(chatTypeDesc)]")
        inputLines.append("近期对话记录（按时间正序）：")

        if !messages.isEmpty {
            let transcript = PromptTranscript(owner: owner, now: Date(), timeZone: .current)
            inputLines.append(contentsOf: transcript.lines(messages.suffix(8), olderLimit: 220, newestLimit: 600))
            inputLines.append(PromptTranscript.selfMarkNote)
            if let lastRx = messages.last?.reactions, !lastRx.isEmpty {
                let summary = lastRx.map { rx in
                    let selfTag = rx.includesSelf ? "(我已点)" : ""
                    return "\(rx.emojiType)\(FeishuReactionCatalog.glyph(for: rx.emojiType))×\(rx.count)\(selfTag)"
                }.joined(separator: "、")
                inputLines.append("最后一条消息已有同事表态：\(summary)")
            }
        } else if !axVisibleFallback.isEmpty {
            inputLines.append(contentsOf: axVisibleFallback.suffix(6))
        }

        inputLines.append("当前表态灵敏度：\(policy.reactionSensitivity.rawValue)")
        if !policy.preferredReactionEmojis.isEmpty {
            inputLines.append("用户偏好常用表情：\(policy.preferredReactionEmojis.joined(separator: ", "))")
        }
        if !policy.reactionTriggerHints.isEmpty {
            inputLines.append("表态策略线索：\(policy.reactionTriggerHints.prefix(3).joined(separator: "；"))")
        }

        let colleagueEmojis = (messages.last?.reactions ?? [])
            .filter { !$0.includesSelf }
            .sorted { $0.count > $1.count }
            .compactMap { FeishuReactionCatalog.normalize($0.emojiType) }
        let criteriaMap = FeishuReactionCatalog.decisionCriteriaMap(
            chatType: chatType,
            preferredEmojis: policy.preferredReactionEmojis,
            perChatPreferredEmojis: policy.perChatPreferredReactionEmojis,
            colleagueEmojis: colleagueEmojis
        )

        let payload: [String: Any] = [
            "model": model.isEmpty ? "gemini-decision-1" : model,
            "input": inputLines.joined(separator: "\n"),
            "questions": [
                "should_show_reaction": [
                    "type": "noul",
                    "instructions": "站在 \(ownerName) 的视角（平时习惯「能用表情表态就先表态」），最后一条消息适合展示「一键飞书表情表态水滴（Reaction）」吗？适合场景：1) 工作确认类——对方同步进展/已完成/已上线/发来文档或环境信息、拜托顺手流转或处理、表达感谢致意；2) 闲聊与情绪共鸣类——私聊或熟人群里的好笑吐槽、幽默接梗、自嘲/打工人共情（LAUGH/LOL/HUSKY/FACEPALM/SALUTE/SMILE/HEART）、值得点赞或附议的观点。不适合场景：需要回答具体开放性业务/数据/排期问题的提问、别人互相 @ 且与本人无关的群内讨论、拉人入群等系统消息、本人自己发的消息。",
                ],
                "best_reaction": [
                    "type": "choice",
                    "instructions": "如果 \(ownerName) 要给最后一条消息点一个飞书表情表态，以下 \(criteriaMap.count) 个官方表情里最贴合当前语境与情绪的是哪一个？请依据对话语气、动作意图与同事已有表态准确区分细微差别。",
                    "criteria": criteriaMap,
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func parseReactionDecisionEnvelope(
        from data: Data,
        policy: EffectiveChatPolicy,
        alreadySelfEmojis: Set<String> = [],
        colleagueReactionCounts: [String: Int] = [:],
        elapsedMs: Int = 0
    ) throws -> DecisionReactionResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any] else {
            throw GeminiClientError.malformedJSON
        }

        let shouldShowAns = answers["should_show_reaction"] as? [String: Any]
        let shouldShowProb = (shouldShowAns?["noul"] as? Double) ?? 0.0

        let bestAns = answers["best_reaction"] as? [String: Any]
        let probsDict = bestAns?["probabilities"] as? [String: Double] ?? [:]

        var ranked: [(emojiType: String, probability: Double)] = []
        var seenNorm = Set<String>()
        for (rawKey, prob) in probsDict.sorted(by: { $0.value > $1.value }) {
            guard let canonical = FeishuReactionCatalog.normalize(rawKey),
                  seenNorm.insert(canonical).inserted else {
                continue
            }
            ranked.append((emojiType: canonical, probability: prob))
        }
        if ranked.isEmpty, let topChoice = bestAns?["choice"] as? String,
           let canonical = FeishuReactionCatalog.normalize(topChoice) {
            let conf = (bestAns?["confidence"] as? Double) ?? 1.0
            ranked.append((emojiType: canonical, probability: conf))
        }

        let usage = root["usage"] as? [String: Any] ?? [:]
        let inputTokens = (usage["total_input_tokens"] as? Int) ?? (usage["total_tokens"] as? Int) ?? 0

        let threshold = effectiveReactionThreshold(for: policy)
        let selected = selectReactions(
            shouldShowProbability: shouldShowProb,
            threshold: threshold,
            rankedEmojis: ranked,
            maxReactions: policy.maxReactions,
            alreadySelfEmojis: alreadySelfEmojis,
            alwaysShow: policy.alwaysShowReactions,
            preferredEmojis: policy.preferredReactionEmojis,
            perChatPreferredEmojis: Set(policy.perChatPreferredReactionEmojis),
            colleagueReactionCounts: colleagueReactionCounts
        )

        return DecisionReactionResult(
            shouldShowProbability: shouldShowProb,
            threshold: threshold,
            rankedEmojis: ranked,
            selectedReactions: selected,
            elapsedMs: elapsedMs,
            inputTokens: inputTokens
        )
    }

    public static func selectReactions(
        shouldShowProbability: Double,
        threshold: Double,
        rankedEmojis: [(emojiType: String, probability: Double)],
        maxReactions: Int,
        alreadySelfEmojis: Set<String> = [],
        alwaysShow: Bool = false,
        preferredEmojis: [String] = [],
        perChatPreferredEmojis: Set<String> = [],
        colleagueReactionCounts: [String: Int] = [:]
    ) -> [ReactionSuggestion] {
        guard maxReactions > 0 else { return [] }
        if !alwaysShow {
            guard shouldShowProbability >= threshold else {
                return []
            }
        }

        let globalPreferredSet = Set(preferredEmojis.compactMap { FeishuReactionCatalog.normalize($0) })
        let chatPreferredSet = Set(perChatPreferredEmojis.compactMap { FeishuReactionCatalog.normalize($0) })
        var normalizedColleagueCounts: [String: Int] = [:]
        for (raw, cnt) in colleagueReactionCounts where cnt > 0 {
            if let norm = FeishuReactionCatalog.normalize(raw) {
                normalizedColleagueCounts[norm, default: 0] += cnt
            }
        }

        let scored: [(emojiType: String, rawProbability: Double, adjustedScore: Double)] = rankedEmojis
            .filter { !alreadySelfEmojis.contains($0.emojiType) }
            .map { item in
                var weight = 1.0
                if chatPreferredSet.contains(item.emojiType) {
                    weight *= 1.20
                } else if globalPreferredSet.contains(item.emojiType) {
                    weight *= 1.10
                }
                if let cnt = normalizedColleagueCounts[item.emojiType], cnt > 0 {
                    weight *= (cnt >= 2 ? 1.25 : 1.15)
                }
                return (item.emojiType, item.probability, item.probability * weight)
            }
            .sorted { lhs, rhs in
                if abs(lhs.adjustedScore - rhs.adjustedScore) > 1e-9 {
                    return lhs.adjustedScore > rhs.adjustedScore
                }
                return lhs.rawProbability > rhs.rawProbability
            }

        guard let top = scored.first else { return [] }
        let limit = min(3, max(1, maxReactions))

        if alwaysShow {
            return scored.prefix(limit).map { item in
                ReactionSuggestion(
                    emojiType: item.emojiType,
                    label: FeishuReactionCatalog.defaultLabel(for: item.emojiType)
                )
            }
        }

        var chosen: [ReactionSuggestion] = [
            ReactionSuggestion(
                emojiType: top.emojiType,
                label: FeishuReactionCatalog.defaultLabel(for: top.emojiType)
            ),
        ]
        for candidate in scored.dropFirst() {
            if chosen.count >= limit { break }
            // In threshold-gated mode, only surface secondary/tertiary droplets when meaningfully competitive (>= 0.18).
            if candidate.rawProbability >= 0.18 {
                chosen.append(
                    ReactionSuggestion(
                        emojiType: candidate.emojiType,
                        label: FeishuReactionCatalog.defaultLabel(for: candidate.emojiType)
                    )
                )
            }
        }
        return chosen
    }

    public func decideReactions(
        apiKey: String,
        model: String = "gemini-decision-1",
        owner: OwnerProfile,
        chatName: String,
        chatType: String,
        messages: [ChatMessage],
        axVisibleFallback: [String],
        policy: EffectiveChatPolicy
    ) async throws -> DecisionReactionResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.httpError(statusCode: 401, message: "Missing Gemini API key")
        }

        let bodyData = try Self.buildReactionDecisionRequestBody(
            model: model,
            owner: owner,
            chatName: chatName,
            chatType: chatType,
            messages: messages,
            axVisibleFallback: axVisibleFallback,
            policy: policy
        )

        let started = ContinuousClock.now
        let (data, statusCode) = try await post(
            url: Self.decisionsEndpointURL,
            apiKey: trimmedKey,
            bodyData: bodyData,
            sessionKind: .decision
        )
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let alreadySelf = Set(
            (messages.last?.reactions ?? [])
                .filter(\.includesSelf)
                .compactMap { FeishuReactionCatalog.normalize($0.emojiType) }
        )
        var colleagueCounts: [String: Int] = [:]
        for rx in (messages.last?.reactions ?? []) where !rx.includesSelf {
            if let norm = FeishuReactionCatalog.normalize(rx.emojiType) {
                colleagueCounts[norm, default: 0] += max(1, rx.count)
            }
        }
        let result = try Self.parseReactionDecisionEnvelope(
            from: data,
            policy: policy,
            alreadySelfEmojis: alreadySelf,
            colleagueReactionCounts: colleagueCounts,
            elapsedMs: elapsedMs
        )
        let topSummary = result.rankedEmojis.prefix(3)
            .map { "\($0.emojiType):\(String(format: "%.2f", $0.probability))" }
            .joined(separator: ",")
        AppLog.info("Gemini decision reactions status=\(statusCode) elapsed=\(elapsedMs)ms always=\(policy.alwaysShowReactions) chatType=\(chatType) pShow=\(String(format: "%.2f", result.shouldShowProbability)) th=\(String(format: "%.2f", result.threshold)) selected=\(result.selectedReactions.map(\.emojiType).joined(separator: ",")) top=[\(topSummary)] inTokens=\(result.inputTokens)")
        return result
    }

    /// Shadow-only judgement; see `ReplyNeedShadow`.
    public func decideReplyNeed(
        apiKey: String,
        model: String,
        owner: OwnerProfile,
        chatName: String,
        chatType: String,
        messages: [ChatMessage]
    ) async throws -> (probability: Double, inputTokens: Int, elapsedMs: Int) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.httpError(statusCode: 401, message: "Missing Gemini API key")
        }
        let bodyData = try ReplyNeedShadow.buildRequestBody(
            model: model, owner: owner, chatName: chatName, chatType: chatType, messages: messages
        )
        let started = ContinuousClock.now
        let (data, _) = try await post(
            url: Self.decisionsEndpointURL,
            apiKey: trimmedKey,
            bodyData: bodyData,
            sessionKind: .decision
        )
        let elapsed = started.duration(to: .now).components
        let elapsedMs = Int(elapsed.seconds * 1000) + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        let parsed = try ReplyNeedShadow.parse(data)
        return (parsed.probability, parsed.inputTokens, elapsedMs)
    }

    /// Builds a click-unbiased semantic grading request for 90s background reconciliation.
    /// Intentionally excludes click/chosen pill metadata so semantic similarity is not biased by abandoned clicks.
    public static func buildSemanticGradeRequestBody(
        model: String = "gemini-decision-1",
        chatName: String,
        chatType: String,
        incomingSnippet: String,
        predictedPills: [String],
        actualSentText: String
    ) throws -> Data {
        let pillsBlock = predictedPills.enumerated()
            .map { "  \($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        let cleanIncoming = incomingSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingLine = cleanIncoming.isEmpty ? "（无来信摘要）" : String(cleanIncoming.prefix(200))
        let cleanActual = String(actualSentText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220))

        let inputText = [
            "会话：\(chatName) (\(chatType))",
            "对方最新来信：\(incomingLine)",
            "AI 当时给出的候选短回复：",
            pillsBlock,
            "用户实际发出的消息：\(cleanActual)",
        ].joined(separator: "\n")

        let payload: [String: Any] = [
            "model": model.isEmpty ? "gemini-decision-1" : model,
            "input": inputText,
            "questions": [
                "semantic_match": [
                    "type": "score",
                    "instructions": "请纯粹对比「用户实际发出的消息」与「AI 候选短回复中最接近的一条」在核心语义和沟通意图上的匹配度（忽略标点、口头禅及@全名格式差异）。",
                    "criteria": [
                        "0分-无关或反向：用户实际回复与候选建议语义完全无关，或做出了相反决定（例如建议说统一都传，用户决定不传；或用户发的是纯表情包[Sticker]）",
                        "1分-弱相关/方向偏差：聊的是同一话题，但具体诉求、动作或决定明显不同",
                        "2分-核心意图命中（换了说法）：用户实际想表达的意思/情绪/动作与至少一条建议高度一致，只是换了本人更习惯的口语表达、微调词句或补充了@某人",
                        "3分-几乎完全一致：核心含义和动作与某条建议基本等价，可直接替换",
                    ],
                ],
                "is_non_text_or_mismatched": [
                    "type": "noul",
                    "instructions": "这条对答案样本是否存在明显归因噪点（例如：用户实际发的只是 [Sticker]/[Image] 非文本，或者用户实际发的话明显是在回应另一条无关消息而非当前展示的来信）？",
                ],
                "miss_category": [
                    "type": "choice",
                    "instructions": "将这条样本放进离线策略复盘时，最准确的诊断归因类别是哪一种？",
                    "criteria": [
                        SemanticMissCategory.semanticHit.rawValue: "语义已命中或高度接近（有效预测或仅措辞微调）",
                        SemanticMissCategory.nonTextSticker.rawValue: "非文本表情包/纯图回复（如 [Sticker]），应隔离不计入文字短句错题",
                        SemanticMissCategory.longFormEssay.rawValue: "长文/多行/带链接小作文，超出 25 字短句预测边界",
                        SemanticMissCategory.reconcileMismatch.rawValue: "90秒对答案时间戳错位（用户实际回复明显对应前后另一条消息，非当前来信）",
                        SemanticMissCategory.wrongDirectionOrDecision.rawValue: "意图或业务决策猜错/猜反（如该不传猜成都传、该跳过猜成确认）",
                        SemanticMissCategory.missingExternalFact.rawValue: "缺少外部业务知识/排期/个人私有事实，单看聊天上下文无法猜出",
                    ],
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func parseSemanticGradeEnvelope(
        from data: Data,
        elapsedMs: Int = 0
    ) throws -> SemanticGradeResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any] else {
            throw GeminiClientError.malformedJSON
        }
        let semAns = answers["semantic_match"] as? [String: Any]
        let score = (semAns?["score"] as? Double) ?? 0.0

        let noiseAns = answers["is_non_text_or_mismatched"] as? [String: Any]
        let noiseProb = (noiseAns?["noul"] as? Double) ?? 0.0

        let catAns = answers["miss_category"] as? [String: Any]
        let catRaw = (catAns?["choice"] as? String) ?? SemanticMissCategory.wrongDirectionOrDecision.rawValue
        let category = SemanticMissCategory(rawValue: catRaw) ?? .wrongDirectionOrDecision
        let catConf = (catAns?["confidence"] as? Double) ?? 0.0

        let usage = root["usage"] as? [String: Any] ?? [:]
        let inputTokens = (usage["total_input_tokens"] as? Int) ?? (usage["total_tokens"] as? Int) ?? 0

        return SemanticGradeResult(
            semanticScore: score,
            noiseOrMismatchProbability: noiseProb,
            category: category,
            categoryConfidence: catConf,
            elapsedMs: elapsedMs,
            inputTokens: inputTokens
        )
    }

    public func gradeReplySemantics(
        apiKey: String,
        model: String = "gemini-decision-1",
        chatName: String,
        chatType: String,
        incomingSnippet: String,
        predictedPills: [String],
        actualSentText: String
    ) async throws -> SemanticGradeResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.httpError(statusCode: 401, message: "Missing Gemini API key")
        }

        let bodyData = try Self.buildSemanticGradeRequestBody(
            model: model,
            chatName: chatName,
            chatType: chatType,
            incomingSnippet: incomingSnippet,
            predictedPills: predictedPills,
            actualSentText: actualSentText
        )

        let started = ContinuousClock.now
        let (data, statusCode) = try await post(
            url: Self.decisionsEndpointURL,
            apiKey: trimmedKey,
            bodyData: bodyData,
            sessionKind: .decision
        )
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let grade = try Self.parseSemanticGradeEnvelope(from: data, elapsedMs: elapsedMs)
        AppLog.info("Gemini semantic grade status=\(statusCode) elapsed=\(elapsedMs)ms score=\(String(format: "%.2f", grade.semanticScore)) noise=\(String(format: "%.2f", grade.noiseOrMismatchProbability)) cat=\(grade.category.rawValue) inTokens=\(grade.inputTokens)")
        return grade
    }

    private enum SessionKind {
        case realtime
        case strategy
        case decision
    }

    private func post(
        url: URL,
        apiKey: String,
        bodyData: Data,
        useStrategySession: Bool = false
    ) async throws -> (Data, Int) {
        try await post(
            url: url,
            apiKey: apiKey,
            bodyData: bodyData,
            sessionKind: useStrategySession ? .strategy : .realtime
        )
    }

    private func post(
        url: URL,
        apiKey: String,
        bodyData: Data,
        sessionKind: SessionKind
    ) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = bodyData

        let targetSession: URLSession
        switch sessionKind {
        case .realtime: targetSession = session
        case .strategy: targetSession = strategySession
        case .decision: targetSession = decisionSession
        }
        let (data, response) = try await targetSession.data(for: req)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(httpStatus) else {
            let errText = Self.extractErrorMessage(from: data)
            throw GeminiClientError.httpError(statusCode: httpStatus, message: errText)
        }
        return (data, httpStatus)
    }

    // MARK: - Response Parsing

    private struct RawSuggestionsJSON: Decodable {
        struct Item: Decodable {
            let label: String
            let text: String
        }
        struct ReactionItem: Decodable {
            let emojiType: String
            let label: String?
        }
        let suggestions: [Item]
        let reactions: [ReactionItem]?
        let ask: String?
    }

    private struct RawReactionsOnlyJSON: Decodable {
        let reactions: [RawSuggestionsJSON.ReactionItem]?
    }

    public static func parseReactionsEnvelope(from data: Data) throws -> (
        reactions: [ReactionSuggestion],
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (text, promptTokens, thoughtsTokens, candidateTokens) = try extractFirstTextPart(from: data)
        let cleanedText = stripMarkdownCodeFences(text)
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawReactionsOnlyJSON.self, from: innerData) else {
            if extractFinishReason(from: data) == "MAX_TOKENS" {
                throw GeminiClientError.truncatedMaxTokens
            }
            throw GeminiClientError.malformedJSON
        }

        var seenEmojis = Set<String>()
        var reactions: [ReactionSuggestion] = []
        for item in decoded.reactions ?? [] {
            guard let canonical = FeishuReactionCatalog.normalize(item.emojiType),
                  seenEmojis.insert(canonical).inserted else {
                continue
            }
            reactions.append(ReactionSuggestion(emojiType: canonical, label: item.label))
            if reactions.count >= 3 { break }
        }
        return (reactions, promptTokens, thoughtsTokens, candidateTokens)
    }

    public static func parseSuggestionsEnvelope(from data: Data) throws -> (
        suggestions: [ReplySuggestion],
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let full = try parseReplyAndReactionsEnvelope(from: data)
        return (full.suggestions, full.promptTokens, full.thoughtsTokens, full.candidateTokens)
    }

    public static func parseReplyAndReactionsEnvelope(from data: Data) throws -> (
        suggestions: [ReplySuggestion],
        reactions: [ReactionSuggestion],
        ask: String?,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (text, promptTokens, thoughtsTokens, candidateTokens) = try extractFirstTextPart(from: data)
        let cleanedText = stripMarkdownCodeFences(text)
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawSuggestionsJSON.self, from: innerData) else {
            if extractFinishReason(from: data) == "MAX_TOKENS" {
                throw GeminiClientError.truncatedMaxTokens
            }
            throw GeminiClientError.malformedJSON
        }

        let rawSuggestions: [ReplySuggestion] = decoded.suggestions.enumerated().map { idx, item in
            ReplySuggestion(id: "sug-\(idx)-\(item.text.hashValue)", label: item.label, text: item.text)
        }
        let cleaned = SuggestionSanitizer.sanitize(rawSuggestions, maxReplyChars: 35, limit: 3)
        guard !cleaned.isEmpty else {
            throw GeminiClientError.emptyResponse
        }

        var seenEmojis = Set<String>()
        var reactions: [ReactionSuggestion] = []
        for item in decoded.reactions ?? [] {
            guard let canonical = FeishuReactionCatalog.normalize(item.emojiType),
                  seenEmojis.insert(canonical).inserted else {
                continue
            }
            reactions.append(ReactionSuggestion(emojiType: canonical, label: item.label))
            if reactions.count >= 3 { break }
        }

        return (cleaned, reactions, AskLine.clean(decoded.ask), promptTokens, thoughtsTokens, candidateTokens)
    }

    public static func parseDraftTextEnvelope(from data: Data, task: DraftTextTask = .continuation) throws -> (
        text: String,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (text, promptTokens, thoughtsTokens, candidateTokens) = try extractFirstTextPart(from: data)
        let cleanedText = stripMarkdownCodeFences(text)
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any],
              let draftText = decoded[task.rawValue] as? String else {
            if extractFinishReason(from: data) == "MAX_TOKENS" {
                throw GeminiClientError.truncatedMaxTokens
            }
            throw GeminiClientError.malformedJSON
        }
        return (draftText.trimmingCharacters(in: .newlines), promptTokens, thoughtsTokens, candidateTokens)
    }

    public static func parseStrategyDiagnosisEnvelope(from data: Data) throws -> (
        report: StrategyDiagnosisReport,
        rawJSON: String,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let finishReason = extractFinishReason(from: data)
        let (rawText, promptTokens, thoughtsTokens, candidateTokens) = try extractFirstTextPart(from: data)
        let cleaned = stripMarkdownCodeFences(rawText)
        guard let innerData = cleaned.data(using: .utf8) else {
            AppLog.error("Neon parse failed: UTF-8 conversion failed finishReason=\(finishReason)")
            throw finishReason == "MAX_TOKENS" ? GeminiClientError.truncatedMaxTokens : GeminiClientError.malformedJSON
        }
        do {
            let decoded = try JSONDecoder().decode(StrategyDiagnosisReport.self, from: innerData)
            return (decoded, cleaned, promptTokens, thoughtsTokens, candidateTokens)
        } catch {
            AppLog.error("Neon parse failed: finishReason=\(finishReason) error=\(error)")
            if finishReason == "MAX_TOKENS" {
                throw GeminiClientError.truncatedMaxTokens
            }
            throw GeminiClientError.malformedJSON
        }
    }

    private static func stripMarkdownCodeFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            } else {
                text = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func extractFinishReason(from data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let reason = first["finishReason"] as? String else {
            return "unknown"
        }
        return reason
    }

    private static func extractFirstTextPart(from data: Data) throws -> (String, Int, Int, Int) {
        let finishReason = extractFinishReason(from: data)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            if finishReason == "MAX_TOKENS" {
                throw GeminiClientError.truncatedMaxTokens
            }
            throw GeminiClientError.emptyResponse
        }
        let nonThoughtText = parts.first(where: { ($0["thought"] as? Bool) != true && ($0["text"] as? String) != nil })?["text"] as? String
        if nonThoughtText == nil && finishReason == "MAX_TOKENS" {
            throw GeminiClientError.truncatedMaxTokens
        }
        guard let text = nonThoughtText ?? parts.compactMap({ $0["text"] as? String }).first else {
            throw finishReason == "MAX_TOKENS" ? GeminiClientError.truncatedMaxTokens : GeminiClientError.emptyResponse
        }
        let usage = root["usageMetadata"] as? [String: Any] ?? [:]
        let promptTokens = (usage["promptTokenCount"] as? Int) ?? 0
        let thoughtsTokens = (usage["thoughtsTokenCount"] as? Int) ?? 0
        let candidateTokens = (usage["candidatesTokenCount"] as? Int) ?? 0
        return (text, promptTokens, thoughtsTokens, candidateTokens)
    }

    private static func extractErrorMessage(from data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = root["error"] as? [String: Any],
              let msg = err["message"] as? String else {
            return "unknown error"
        }
        return String(msg.prefix(240))
    }
}
