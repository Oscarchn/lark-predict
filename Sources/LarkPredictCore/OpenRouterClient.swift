import Foundation

public enum OpenRouterClientError: Error, LocalizedError {
    case invalidEndpoint
    case missingAPIKey
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case malformedJSON

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid OpenRouter endpoint URL"
        case .missingAPIKey:
            return "OpenRouter API Key 未配置（请先存入 Keychain）"
        case .httpError(let code, let msg):
            return "OpenRouter HTTP \(code): \(msg)"
        case .emptyResponse:
            return "OpenRouter returned empty response content"
        case .malformedJSON:
            return "OpenRouter structured JSON parsing failed"
        }
    }
}

public struct OpenRouterConnectionTestResult: Equatable, Sendable {
    public let ok: Bool
    public let elapsedMs: Int
    public let httpStatus: Int
    public let message: String

    public init(ok: Bool, elapsedMs: Int, httpStatus: Int, message: String) {
        self.ok = ok
        self.elapsedMs = elapsedMs
        self.httpStatus = httpStatus
        self.message = message
    }
}

/// Async client for OpenRouter Chat Completions API (`/chat/completions`),
/// supporting `meta/muse-ember-1.1:free` (multimodal text+image, unified `reasoning.effort`,
/// strict `response_format` JSON schema with graceful fallback, and 1x transient TLS retry).
public final class OpenRouterClient: @unchecked Sendable {
    public static let allowedReasoningEfforts: [String] = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    private let session: URLSession

    public init(timeoutSeconds: TimeInterval = 24.0) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds + 6.0
        self.session = URLSession(configuration: cfg)
    }

    public static func normalizedModelId(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LarkPredictConfig.openRouterMuseEmberFreeModel
        }
        let lower = trimmed.lowercased()
        if lower == "muse-ember-1.1-free" || lower == "opencode/muse-ember-1.1-free" {
            return LarkPredictConfig.openRouterMuseEmberFreeModel
        }
        return trimmed
    }

    public static func normalizedReasoningEffort(_ effort: String) -> String {
        let lower = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedReasoningEfforts.contains(lower) ? lower : "low"
    }

    public static func chatCompletionsURL(baseURL: String) -> URL? {
        var clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            clean = LarkPredictConfig.defaultOpenRouterBaseURL
        }
        while clean.hasSuffix("/") {
            clean.removeLast()
        }
        if clean.lowercased().hasSuffix("/chat/completions") {
            return URL(string: clean)
        }
        return URL(string: clean + "/chat/completions")
    }

    public static func buildReplyRequestBody(
        model: String,
        systemInstruction: String,
        userPrompt: String,
        jpegImageData: Data?,
        reasoningEffort: String = "low",
        useStructuredSchema: Bool = true,
        includeReasoning: Bool = true,
        includeTemperature: Bool = true,
        includeReactions: Bool = false,
        includeAsk: Bool = false
    ) throws -> Data {
        let modelId = normalizedModelId(model)
        let effort = normalizedReasoningEffort(reasoningEffort)

        let askField = includeAsk ? #","ask":"对方要你做的事，没有就留空""# : ""
        let jsonContract: String
        if includeReactions {
            jsonContract = """

            请严格只输出一个合法 JSON 对象（不要 Markdown 代码块、不要额外解释），字段格式如下：
            {"suggestions":[{"label":"2到4字意图","text":"简短自然口语回复"}],"reactions":[{"emojiType":"OK","label":"收到"}]\(askField)}
            其中 reactions 在无需表情表态时返回空数组 []。
            """
        } else {
            jsonContract = """

            请严格只输出一个合法 JSON 对象（不要 Markdown 代码块、不要额外解释），字段格式如下：
            {"suggestions":[{"label":"2到4字意图","text":"简短自然口语回复"}]\(askField)}
            """
        }
        let fullSystemPrompt = systemInstruction + jsonContract

        let userContent: Any
        if let jpegImageData, !jpegImageData.isEmpty {
            userContent = [
                [
                    "type": "text",
                    "text": userPrompt,
                ],
                [
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/jpeg;base64,\(jpegImageData.base64EncodedString())",
                    ],
                ],
            ]
        } else {
            userContent = userPrompt
        }

        var payload: [String: Any] = [
            "model": modelId,
            "messages": [
                [
                    "role": "system",
                    "content": fullSystemPrompt,
                ],
                [
                    "role": "user",
                    "content": userContent,
                ],
            ],
            "max_tokens": 2048,
        ]

        if includeTemperature {
            payload["temperature"] = 0.45
        }
        if includeReasoning {
            payload["reasoning"] = [
                "effort": effort,
            ]
        }
        if useStructuredSchema {
            var properties: [String: Any] = [
                "suggestions": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "label": ["type": "string"],
                            "text": ["type": "string"],
                        ],
                        "required": ["label", "text"],
                    ],
                ],
            ]
            var required: [String] = ["suggestions"]
            if includeReactions {
                properties["reactions"] = [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "emojiType": [
                                "type": "string",
                                "enum": FeishuReactionCatalog.allowedEmojiTypes,
                            ],
                            "label": ["type": "string"],
                        ],
                        "required": ["emojiType", "label"],
                    ],
                ]
                required.append("reactions")
            }
            if includeAsk {
                properties["ask"] = ["type": "string"]
                required.append("ask")
            }
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": [
                    "name": "lark_reply_predictions",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": properties,
                        "required": required,
                    ],
                ],
            ]
        }

        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func buildReactionRequestBody(
        model: String,
        systemInstruction: String,
        userPrompt: String,
        allowedEmojiTypes: [String] = FeishuReactionCatalog.allowedEmojiTypes,
        useStructuredSchema: Bool = true,
        includeReasoning: Bool = true,
        includeTemperature: Bool = true
    ) throws -> Data {
        let modelId = normalizedModelId(model)
        let emojiEnum = allowedEmojiTypes.isEmpty ? FeishuReactionCatalog.allowedEmojiTypes : allowedEmojiTypes
        let jsonContract = """

        请严格只输出一个合法 JSON 对象（不要 Markdown 代码块、不要额外解释），格式：
        {"reactions":[{"emojiType":"OK","label":"收到"}]}
        """
        var payload: [String: Any] = [
            "model": modelId,
            "messages": [
                ["role": "system", "content": systemInstruction + jsonContract],
                ["role": "user", "content": userPrompt],
            ],
            "max_tokens": 1024,
        ]
        if includeTemperature {
            payload["temperature"] = 0.2
        }
        if includeReasoning {
            payload["reasoning"] = ["effort": "minimal"]
        }
        if useStructuredSchema {
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": [
                    "name": "lark_reaction_predictions",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "reactions": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "additionalProperties": false,
                                    "properties": [
                                        "emojiType": [
                                            "type": "string",
                                            "enum": emojiEnum,
                                        ],
                                        "label": ["type": "string"],
                                    ],
                                    "required": ["emojiType", "label"],
                                ],
                            ],
                        ],
                        "required": ["reactions"],
                    ],
                ],
            ]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func buildContinuationRequestBody(
        model: String,
        systemInstruction: String,
        userPrompt: String,
        useStructuredSchema: Bool = true,
        includeReasoning: Bool = true,
        includeTemperature: Bool = true
    ) throws -> Data {
        let modelId = normalizedModelId(model)
        let jsonContract = """

        请严格只输出一个合法 JSON 对象（不要 Markdown 代码块、不要额外解释），格式：
        {"continuation":"紧接在草稿末尾的简短续写片段"}
        若无需续写请返回 {"continuation":""}。
        """
        var payload: [String: Any] = [
            "model": modelId,
            "messages": [
                ["role": "system", "content": systemInstruction + jsonContract],
                ["role": "user", "content": userPrompt],
            ],
            "max_tokens": 512,
        ]
        if includeTemperature {
            payload["temperature"] = 0.25
        }
        if includeReasoning {
            payload["reasoning"] = ["effort": "minimal"]
        }
        if useStructuredSchema {
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": [
                    "name": "lark_typing_continuation",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "continuation": ["type": "string"],
                        ],
                        "required": ["continuation"],
                    ],
                ],
            ]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public func predictReplies(
        apiKey: String,
        baseURL: String = LarkPredictConfig.defaultOpenRouterBaseURL,
        model: String = LarkPredictConfig.openRouterMuseEmberFreeModel,
        reasoningEffort: String = "low",
        systemInstruction: String,
        userPrompt: String,
        jpegImageData: Data? = nil,
        includeAsk: Bool = false
    ) async throws -> (suggestions: [ReplySuggestion], reactions: [ReactionSuggestion], ask: String?, metrics: PredictionMetrics) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw OpenRouterClientError.missingAPIKey
        }
        guard let url = Self.chatCompletionsURL(baseURL: baseURL) else {
            throw OpenRouterClientError.invalidEndpoint
        }

        let modelId = Self.normalizedModelId(model)
        let effort = Self.normalizedReasoningEffort(reasoningEffort)

        var attachImage = (jpegImageData != nil && !(jpegImageData?.isEmpty ?? true))
        var useSchema = true
        var includeReasoning = true
        var includeTemp = true

        let started = ContinuousClock.now
        var responseData: Data?
        var statusCode = 0

        for attempt in 0..<4 {
            let bodyData = try Self.buildReplyRequestBody(
                model: modelId,
                systemInstruction: systemInstruction,
                userPrompt: userPrompt,
                jpegImageData: attachImage ? jpegImageData : nil,
                reasoningEffort: effort,
                useStructuredSchema: useSchema,
                includeReasoning: includeReasoning,
                includeTemperature: includeTemp,
                includeAsk: includeAsk
            )
            do {
                let (data, code) = try await postWithTransientRetry(url: url, apiKey: trimmedKey, bodyData: bodyData)
                responseData = data
                statusCode = code
                break
            } catch let OpenRouterClientError.httpError(code, msg) where code == 400 && attempt < 3 {
                let lower = msg.lowercased()
                if attachImage && (lower.contains("image") || lower.contains("vision") || lower.contains("multimodal")) {
                    AppLog.info("OpenRouter rejected image attachment, retrying text-only")
                    attachImage = false
                    continue
                }
                if useSchema && (lower.contains("schema") || lower.contains("response_format") || lower.contains("strict")) {
                    AppLog.info("OpenRouter rejected strict json_schema, retrying plain JSON instructions")
                    useSchema = false
                    continue
                }
                if includeReasoning && lower.contains("reasoning") {
                    AppLog.info("OpenRouter rejected reasoning parameter, retrying without reasoning config")
                    includeReasoning = false
                    continue
                }
                if includeTemp && lower.contains("temperature") {
                    AppLog.info("OpenRouter rejected temperature parameter, retrying without temperature")
                    includeTemp = false
                    continue
                }
                if attachImage {
                    attachImage = false
                    continue
                }
                throw OpenRouterClientError.httpError(statusCode: code, message: msg)
            }
        }

        guard let data = responseData else {
            throw OpenRouterClientError.emptyResponse
        }

        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseChatCompletionsReplyEnvelope(from: data)
        let metrics = PredictionMetrics(
            model: modelId,
            thinkingLevel: effort.uppercased(),
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: attachImage
        )
        AppLog.info("OpenRouter reply model=\(metrics.model) effort=\(effort) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms reactions=\(parsed.reactions.count) visual=\(metrics.usedVisualContext) tokens(p=\(metrics.promptTokens),t=\(metrics.thoughtsTokens),c=\(metrics.candidateTokens))")
        return (parsed.suggestions, parsed.reactions, includeAsk ? parsed.ask : nil, metrics)
    }

    public func predictReactions(
        apiKey: String,
        baseURL: String = LarkPredictConfig.defaultOpenRouterBaseURL,
        model: String = LarkPredictConfig.openRouterMuseEmberFreeModel,
        systemInstruction: String,
        userPrompt: String,
        allowedEmojiTypes: [String] = FeishuReactionCatalog.allowedEmojiTypes
    ) async throws -> (reactions: [ReactionSuggestion], metrics: PredictionMetrics) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw OpenRouterClientError.missingAPIKey
        }
        guard let url = Self.chatCompletionsURL(baseURL: baseURL) else {
            throw OpenRouterClientError.invalidEndpoint
        }

        let modelId = Self.normalizedModelId(model)
        var useSchema = true
        var includeReasoning = true
        var includeTemp = true
        let started = ContinuousClock.now
        var responseData: Data?
        var statusCode = 0

        for attempt in 0..<4 {
            let bodyData = try Self.buildReactionRequestBody(
                model: modelId,
                systemInstruction: systemInstruction,
                userPrompt: userPrompt,
                allowedEmojiTypes: allowedEmojiTypes,
                useStructuredSchema: useSchema,
                includeReasoning: includeReasoning,
                includeTemperature: includeTemp
            )
            do {
                let (data, code) = try await postWithTransientRetry(url: url, apiKey: trimmedKey, bodyData: bodyData)
                responseData = data
                statusCode = code
                break
            } catch let OpenRouterClientError.httpError(code, msg) where code == 400 && attempt < 3 {
                let lower = msg.lowercased()
                if useSchema && (lower.contains("schema") || lower.contains("response_format") || lower.contains("strict")) {
                    useSchema = false
                    continue
                }
                if includeReasoning && lower.contains("reasoning") {
                    includeReasoning = false
                    continue
                }
                if includeTemp && lower.contains("temperature") {
                    includeTemp = false
                    continue
                }
                throw OpenRouterClientError.httpError(statusCode: code, message: msg)
            }
        }

        guard let data = responseData else {
            throw OpenRouterClientError.emptyResponse
        }
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseChatCompletionsReactionsEnvelope(from: data)
        let metrics = PredictionMetrics(
            model: modelId,
            thinkingLevel: "MINIMAL",
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: false
        )
        AppLog.info("OpenRouter reactions model=\(metrics.model) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms count=\(parsed.reactions.count)")
        return (parsed.reactions, metrics)
    }

    public func predictContinuation(
        apiKey: String,
        baseURL: String = LarkPredictConfig.defaultOpenRouterBaseURL,
        model: String = LarkPredictConfig.openRouterMuseEmberFreeModel,
        systemInstruction: String,
        userPrompt: String
    ) async throws -> (continuation: String, metrics: PredictionMetrics) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw OpenRouterClientError.missingAPIKey
        }
        guard let url = Self.chatCompletionsURL(baseURL: baseURL) else {
            throw OpenRouterClientError.invalidEndpoint
        }

        let modelId = Self.normalizedModelId(model)
        var useSchema = true
        var includeReasoning = true
        var includeTemp = true
        let started = ContinuousClock.now
        var responseData: Data?
        var statusCode = 0

        for attempt in 0..<4 {
            let bodyData = try Self.buildContinuationRequestBody(
                model: modelId,
                systemInstruction: systemInstruction,
                userPrompt: userPrompt,
                useStructuredSchema: useSchema,
                includeReasoning: includeReasoning,
                includeTemperature: includeTemp
            )
            do {
                let (data, code) = try await postWithTransientRetry(url: url, apiKey: trimmedKey, bodyData: bodyData)
                responseData = data
                statusCode = code
                break
            } catch let OpenRouterClientError.httpError(code, msg) where code == 400 && attempt < 3 {
                let lower = msg.lowercased()
                if useSchema && (lower.contains("schema") || lower.contains("response_format") || lower.contains("strict")) {
                    useSchema = false
                    continue
                }
                if includeReasoning && lower.contains("reasoning") {
                    includeReasoning = false
                    continue
                }
                if includeTemp && lower.contains("temperature") {
                    includeTemp = false
                    continue
                }
                throw OpenRouterClientError.httpError(statusCode: code, message: msg)
            }
        }

        guard let data = responseData else {
            throw OpenRouterClientError.emptyResponse
        }
        let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
            + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

        let parsed = try Self.parseChatCompletionsContinuationEnvelope(from: data)
        let metrics = PredictionMetrics(
            model: modelId,
            thinkingLevel: "MINIMAL",
            elapsedMs: elapsedMs,
            httpStatus: statusCode,
            promptTokens: parsed.promptTokens,
            thoughtsTokens: parsed.thoughtsTokens,
            candidateTokens: parsed.candidateTokens,
            usedVisualContext: false
        )
        AppLog.info("OpenRouter continuation model=\(metrics.model) status=\(metrics.httpStatus) elapsed=\(metrics.elapsedMs)ms")
        return (parsed.continuation, metrics)
    }

    public func testConnection(
        apiKey: String,
        baseURL: String = LarkPredictConfig.defaultOpenRouterBaseURL,
        model: String = LarkPredictConfig.openRouterMuseEmberFreeModel
    ) async -> OpenRouterConnectionTestResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return OpenRouterConnectionTestResult(ok: false, elapsedMs: 0, httpStatus: 0, message: "请先输入或存入 OpenRouter API Key")
        }
        guard let url = Self.chatCompletionsURL(baseURL: baseURL) else {
            return OpenRouterConnectionTestResult(ok: false, elapsedMs: 0, httpStatus: 0, message: "OpenRouter 接口地址无效")
        }

        let modelId = Self.normalizedModelId(model)
        let payload: [String: Any] = [
            "model": modelId,
            "messages": [
                ["role": "system", "content": "你是连通性测试助手。"],
                ["role": "user", "content": "请仅回复 OK 两个字母。"],
            ],
            "reasoning": ["effort": "minimal"],
            "max_tokens": 128,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return OpenRouterConnectionTestResult(ok: false, elapsedMs: 0, httpStatus: 0, message: "请求体构造失败")
        }

        let started = ContinuousClock.now
        do {
            let (data, statusCode) = try await postWithTransientRetry(url: url, apiKey: trimmedKey, bodyData: bodyData)
            let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
                + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
            let (rawText, _, _, _) = try Self.extractContentAndUsage(from: data)
            let preview = rawText
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = preview.count > 24 ? String(preview.prefix(24)) + "…" : preview
            AppLog.info("OpenRouter testConnection ok model=\(modelId) status=\(statusCode) elapsed=\(elapsedMs)ms")
            return OpenRouterConnectionTestResult(
                ok: true,
                elapsedMs: elapsedMs,
                httpStatus: statusCode,
                message: "连接成功 (\(elapsedMs) ms) · \(modelId) 返回：\(clipped.isEmpty ? "OK" : clipped)"
            )
        } catch let OpenRouterClientError.httpError(code, msg) {
            let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
                + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
            AppLog.error("OpenRouter testConnection failed model=\(modelId) http=\(code) err=\(msg)")
            let friendly: String
            if code == 401 {
                friendly = "API Key 鉴权失败 (HTTP 401)：\(msg)"
            } else if code == 404 && msg.lowercased().contains("data policy") {
                friendly = "免费模型需在 OpenRouter Privacy 设置开启 Free model publication：\(msg)"
            } else {
                friendly = "HTTP \(code)：\(msg)"
            }
            return OpenRouterConnectionTestResult(ok: false, elapsedMs: elapsedMs, httpStatus: code, message: friendly)
        } catch {
            let elapsedMs = Int(started.duration(to: .now).components.seconds * 1000)
                + Int(started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
            AppLog.error("OpenRouter testConnection failed model=\(modelId) err=\(error.localizedDescription)")
            return OpenRouterConnectionTestResult(ok: false, elapsedMs: elapsedMs, httpStatus: 0, message: "连接失败：\(error.localizedDescription)")
        }
    }

    private func postWithTransientRetry(url: URL, apiKey: String, bodyData: Data) async throws -> (Data, Int) {
        do {
            return try await post(url: url, apiKey: apiKey, bodyData: bodyData)
        } catch where Self.isTransientNetworkError(error) && !Task.isCancelled {
            AppLog.info("OpenRouter transient TLS/network error, retrying once: \(error.localizedDescription)")
            try await Task.sleep(nanoseconds: 250_000_000)
            return try await post(url: url, apiKey: apiKey, bodyData: bodyData)
        }
    }

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlErr = error as? URLError else { return false }
        switch urlErr.code {
        case .networkConnectionLost, .secureConnectionFailed, .cannotConnectToHost, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private func post(url: URL, apiKey: String, bodyData: Data) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("https://github.com/Oscarchn/lark-predict", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("LarkPredict", forHTTPHeaderField: "X-Title")
        req.httpBody = bodyData

        let (data, response) = try await session.data(for: req)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(httpStatus) else {
            let errText = Self.extractErrorMessage(from: data)
            throw OpenRouterClientError.httpError(statusCode: httpStatus, message: errText)
        }
        return (data, httpStatus)
    }

    // MARK: - Response Parsing

    private struct RawSuggestionsJSON: Decodable {
        struct Item: Decodable {
            let label: String?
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

    public static func parseChatCompletionsReplyEnvelope(from data: Data) throws -> (
        suggestions: [ReplySuggestion],
        reactions: [ReactionSuggestion],
        ask: String?,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (rawText, promptTokens, thoughtsTokens, candidateTokens) = try extractContentAndUsage(from: data)
        let cleanedText = extractJSONObject(stripMarkdownCodeFences(rawText))
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawSuggestionsJSON.self, from: innerData) else {
            throw OpenRouterClientError.malformedJSON
        }

        let rawSuggestions: [ReplySuggestion] = decoded.suggestions.enumerated().map { idx, item in
            ReplySuggestion(id: "or-\(idx)-\(item.text.hashValue)", label: item.label ?? "", text: item.text)
        }
        let cleaned = SuggestionSanitizer.sanitize(rawSuggestions, maxReplyChars: 35, limit: 3)
        guard !cleaned.isEmpty else {
            throw OpenRouterClientError.emptyResponse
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

    private struct RawReactionsOnlyJSON: Decodable {
        let reactions: [RawSuggestionsJSON.ReactionItem]?
    }

    public static func parseChatCompletionsReactionsEnvelope(from data: Data) throws -> (
        reactions: [ReactionSuggestion],
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (rawText, promptTokens, thoughtsTokens, candidateTokens) = try extractContentAndUsage(from: data)
        let cleanedText = extractJSONObject(stripMarkdownCodeFences(rawText))
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawReactionsOnlyJSON.self, from: innerData) else {
            throw OpenRouterClientError.malformedJSON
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

    private struct RawContinuationJSON: Decodable {
        let continuation: String?
        let suffix: String?
    }

    public static func parseChatCompletionsContinuationEnvelope(from data: Data) throws -> (
        continuation: String,
        promptTokens: Int,
        thoughtsTokens: Int,
        candidateTokens: Int
    ) {
        let (rawText, promptTokens, thoughtsTokens, candidateTokens) = try extractContentAndUsage(from: data)
        let cleanedText = extractJSONObject(stripMarkdownCodeFences(rawText))
        guard let innerData = cleanedText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawContinuationJSON.self, from: innerData) else {
            throw OpenRouterClientError.malformedJSON
        }
        let rawContinuation = decoded.continuation ?? decoded.suffix ?? ""
        return (rawContinuation.trimmingCharacters(in: .newlines), promptTokens, thoughtsTokens, candidateTokens)
    }

    public static func extractContentAndUsage(from data: Data) throws -> (String, Int, Int, Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OpenRouterClientError.malformedJSON
        }

        var extractedText = ""
        if let choices = root["choices"] as? [[String: Any]],
           let first = choices.first,
           let msg = first["message"] as? [String: Any] {
            if let str = msg["content"] as? String {
                extractedText = str
            } else if let parts = msg["content"] as? [[String: Any]] {
                extractedText = parts.compactMap { part -> String? in
                    let t = (part["type"] as? String)?.lowercased() ?? ""
                    if t == "reasoning" || t == "thinking" { return nil }
                    return part["text"] as? String
                }.joined()
            }
        }

        guard !extractedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OpenRouterClientError.emptyResponse
        }

        let usage = root["usage"] as? [String: Any] ?? [:]
        let promptTokens = (usage["prompt_tokens"] as? Int) ?? (usage["input_tokens"] as? Int) ?? 0
        let completionDetails = usage["completion_tokens_details"] as? [String: Any] ?? [:]
        let thoughtsTokens = (completionDetails["reasoning_tokens"] as? Int) ?? 0
        let candidateTokens = (usage["completion_tokens"] as? Int) ?? (usage["output_tokens"] as? Int) ?? 0

        return (extractedText, promptTokens, thoughtsTokens, candidateTokens)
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

    private static func extractJSONObject(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else {
            return trimmed
        }
        return String(trimmed[start...end])
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = root["error"] as? [String: Any] {
                let msg = (err["message"] as? String) ?? ""
                if let meta = err["metadata"] as? [String: Any],
                   let raw = meta["raw"] as? String,
                   !raw.isEmpty,
                   raw != msg {
                    return String("\(msg) (\(raw))".prefix(260))
                }
                if !msg.isEmpty {
                    return String(msg.prefix(240))
                }
            }
            if let err = root["error"] as? String {
                return String(err.prefix(240))
            }
            if let msg = root["message"] as? String {
                return String(msg.prefix(240))
            }
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return String(raw.prefix(200))
        }
        return "unknown error"
    }
}
