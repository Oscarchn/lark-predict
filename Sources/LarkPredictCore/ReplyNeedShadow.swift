import Foundation

/// Shadow evaluation of "does the owner still need to type a reply?" with a Gemini decision model.
/// Results are only written to a local file; nothing here may change what the overlay shows.
public enum ReplyNeedShadow {
    static let questionKey = "needs_text_reply"

    public static func buildRequestBody(
        model: String,
        owner: OwnerProfile,
        chatName: String,
        chatType: String,
        messages: [ChatMessage]
    ) throws -> Data {
        let ownerName = owner.selfName.isEmpty ? "用户本人" : owner.selfName
        let transcript = PromptTranscript(owner: owner, now: Date(), timeZone: .current)
        var lines = [
            "用户身份：\(ownerName)",
            "当前飞书会话：\(chatName.isEmpty ? "未命名会话" : chatName) [\(chatType)]",
            "近期对话记录（按时间正序）：",
        ]
        lines += transcript.lines(messages.suffix(8), olderLimit: 220, newestLimit: 600)
        lines.append(PromptTranscript.selfMarkNote)
        let payload: [String: Any] = [
            "model": model.isEmpty ? "gemini-decision-1" : model,
            "input": lines.joined(separator: "\n"),
            "questions": [
                questionKey: [
                    "type": "noul",
                    "instructions": "看完对话后，\(ownerName) 现在还需要回复一条文字消息吗？需要：对方在提问、请求、催促、等待确认或决定，或之前的问题还没回答。不需要：话题已经收尾（例如只是道谢、确认收到），点个表情或不回应都很自然。",
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    public static func parse(_ data: Data) throws -> (probability: Double, inputTokens: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any],
              let answer = answers[questionKey] as? [String: Any],
              let probability = answer["noul"] as? Double else {
            throw GeminiClientError.malformedJSON
        }
        let usage = root["usage"] as? [String: Any] ?? [:]
        return (probability, (usage["total_input_tokens"] as? Int) ?? (usage["total_tokens"] as? Int) ?? 0)
    }
}

/// One line of the shadow file. Holds ids and numbers only, never message text or names.
public struct ReplyNeedShadowRecord: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The model judged an incoming message.
        case judgement
        /// The owner was later seen sending a message after the judged one.
        case replied
    }

    public var kind: Kind
    public var at: TimeInterval
    public var chatId: String
    public var messageId: String
    public var chatType: String?
    public var model: String?
    public var needsReplyProbability: Double?
    /// What the shipped `NoReplyNeeded` rule did for the same message.
    public var ruleSkippedText: Bool?
    public var ownerKnown: Bool?
    public var latencyMs: Int?
    public var inputTokens: Int?
    /// On `replied`: the owner's answer was itself only a closer such as "好的".
    public var replyWasCloser: Bool?

    public init(
        kind: Kind, at: TimeInterval, chatId: String, messageId: String, chatType: String? = nil,
        model: String? = nil, needsReplyProbability: Double? = nil, ruleSkippedText: Bool? = nil,
        ownerKnown: Bool? = nil, latencyMs: Int? = nil, inputTokens: Int? = nil, replyWasCloser: Bool? = nil
    ) {
        self.kind = kind
        self.at = at
        self.chatId = chatId
        self.messageId = messageId
        self.chatType = chatType
        self.model = model
        self.needsReplyProbability = needsReplyProbability
        self.ruleSkippedText = ruleSkippedText
        self.ownerKnown = ownerKnown
        self.latencyMs = latencyMs
        self.inputTokens = inputTokens
        self.replyWasCloser = replyWasCloser
    }
}

/// Append-only JSONL store. Remembers which messages were judged and which still await a reply.
public final class ReplyNeedShadowStore: @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/reply-need-shadow.jsonl")
    }

    private let url: URL
    private let lock = NSLock()
    private var claimed = Set<String>()
    /// messageId -> chatId of judgements with no reply seen yet.
    private var pending: [String: String] = [:]

    public init(url: URL = ReplyNeedShadowStore.defaultURL) {
        self.url = url
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let record = try? JSONDecoder().decode(ReplyNeedShadowRecord.self, from: Data(line.utf8)) else { continue }
            claimed.insert(record.messageId)
            pending[record.messageId] = record.kind == .judgement ? record.chatId : nil
        }
    }

    /// True once per message, so repeated triggers do not call the model again.
    public func claim(messageId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed.insert(messageId).inserted
    }

    /// Gives a claim back after a failed request.
    public func release(messageId: String) {
        lock.lock()
        defer { lock.unlock() }
        claimed.remove(messageId)
    }

    public func append(_ record: ReplyNeedShadowRecord) {
        lock.lock()
        defer { lock.unlock() }
        write(record)
        if record.kind == .judgement { pending[record.messageId] = record.chatId }
    }

    /// Records a `replied` line for every pending judgement that now has an owner message after it.
    public func observe(chatId: String, messages: [ChatMessage], owner: OwnerProfile) {
        lock.lock()
        defer { lock.unlock() }
        for (messageId, pendingChatId) in pending where pendingChatId == chatId {
            guard let index = messages.firstIndex(where: { $0.id == messageId }),
                  let reply = messages[(index + 1)...].first(where: {
                      owner.isSelf(senderId: $0.senderId, senderName: $0.senderName)
                  }) else { continue }
            write(ReplyNeedShadowRecord(
                kind: .replied, at: reply.createdAt, chatId: chatId, messageId: messageId,
                replyWasCloser: !reply.isMediaOrCard && NoReplyNeeded.isCloser(reply.text)
            ))
            pending[messageId] = nil
        }
    }

    private func write(_ record: ReplyNeedShadowRecord) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
