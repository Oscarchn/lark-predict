import Foundation

public enum LarkCLIError: Error, LocalizedError {
    case binaryNotFound(String)
    case executionFailed(Int32, String)
    case invalidJSON
    case apiError(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let p): return "lark-cli not found at \(p)"
        case .executionFailed(let code, let stderr):
            return stderr.isEmpty ? "lark-cli exited with code \(code)" : "lark-cli exited \(code): \(stderr)"
        case .invalidJSON: return "lark-cli returned invalid JSON"
        case .apiError(let msg): return "lark-cli error: \(msg)"
        }
    }
}

/// A single thread-bearing message returned by `lark-cli im +messages-search`.
public struct ThreadSearchHit: Equatable, Sendable {
    public let messageId: String
    public let chatId: String
    public let chatName: String
    public let chatType: String
    public let threadId: String
    public let text: String
    public let createdAt: TimeInterval

    public init(
        messageId: String,
        chatId: String,
        chatName: String,
        chatType: String,
        threadId: String,
        text: String,
        createdAt: TimeInterval
    ) {
        self.messageId = messageId
        self.chatId = chatId
        self.chatName = chatName
        self.chatType = chatType
        self.threadId = threadId
        self.text = text
        self.createdAt = createdAt
    }
}

/// The latest messages of a chat or thread, in chronological order.
public struct ChatMessagePage: Equatable, Sendable {
    public let messages: [ChatMessage]
    /// Older messages exist that are not on this page.
    public let hasMore: Bool

    public init(messages: [ChatMessage], hasMore: Bool) {
        self.messages = messages
        self.hasMore = hasMore
    }
}

/// Async wrapper around `/opt/homebrew/bin/lark-cli --as user --format json` with proxy stripping and Task cancellation.
public final class LarkCLIClient: @unchecked Sendable {
    let binaryPath: String

    public init(binaryPath: String = "/opt/homebrew/bin/lark-cli") {
        self.binaryPath = binaryPath
    }

    /// Matches a group title from `+chat-search`, accepting exact match or ellipsis-truncated prefix match
    /// (Feishu truncates long auto-named multi-person group names with `"..."` / `"…"`).
    public static func matchesGroupTitle(query: String, candidate: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !c.isEmpty else { return false }
        let qLower = q.lowercased()
        let cLower = c.lowercased()
        if qLower == cLower { return true }

        func stripEllipsis(_ s: String) -> String? {
            if s.hasSuffix("...") {
                return String(s.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if s.hasSuffix("…") {
                return String(s.dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil
        }

        if let cPrefix = stripEllipsis(cLower), cPrefix.count >= 12, qLower.hasPrefix(cPrefix) {
            return true
        }
        if let qPrefix = stripEllipsis(qLower), qPrefix.count >= 12, cLower.hasPrefix(qPrefix) {
            return true
        }
        return false
    }

    /// Searches group chats by title query using `im +chat-search`.
    public func searchGroupChat(query: String) async throws -> (chatId: String, name: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let json = try await run(args: [
            "im", "+chat-search",
            "--query", trimmed,
            "--page-size", "10",
            "--as", "user",
            "--format", "json",
        ], timeoutSeconds: 12)

        guard let data = json["data"] as? [String: Any],
              let chats = data["chats"] as? [[String: Any]] else {
            return nil
        }

        // 1. Exact match
        if let exact = chats.first(where: { ($0["name"] as? String) == trimmed }),
           let id = exact["chat_id"] as? String {
            return (id, (exact["name"] as? String) ?? trimmed)
        }
        // 2. Case-insensitive exact match
        let lower = trimmed.lowercased()
        if let ciExact = chats.first(where: { (($0["name"] as? String) ?? "").lowercased() == lower }),
           let id = ciExact["chat_id"] as? String {
            return (id, (ciExact["name"] as? String) ?? trimmed)
        }
        // 3. Ellipsis-truncated auto-named group match (e.g. "A, B, C, D ..." vs "A, B, C, D")
        if let truncated = chats.first(where: { Self.matchesGroupTitle(query: trimmed, candidate: ($0["name"] as? String) ?? "") }),
           let id = truncated["chat_id"] as? String {
            return (id, (truncated["name"] as? String) ?? trimmed)
        }
        return nil
    }

    /// Lists recently active P2P single chats using `im +chat-list --types p2p --sort active_time`.
    public func listP2PChats(pageSize: Int = 100, maxPages: Int = 2) async throws -> [(chatId: String, name: String)] {
        let clampedSize = min(100, max(1, pageSize))
        let clampedPages = min(5, max(1, maxPages))
        var results: [(chatId: String, name: String)] = []
        var seenIds = Set<String>()
        var pageToken: String? = nil

        for page in 0..<clampedPages {
            var args = [
                "im", "+chat-list",
                "--types", "p2p",
                "--sort", "active_time",
                "--page-size", String(clampedSize),
                "--as", "user",
                "--format", "json",
            ]
            if let token = pageToken, !token.isEmpty {
                args.append(contentsOf: ["--page-token", token])
            }
            let json = try await run(args: args, timeoutSeconds: 12)
            guard let data = json["data"] as? [String: Any],
                  let chats = data["chats"] as? [[String: Any]] else {
                break
            }
            for item in chats {
                guard let id = item["chat_id"] as? String, !id.isEmpty else { continue }
                if seenIds.insert(id).inserted {
                    let name = (item["name"] as? String) ?? ""
                    results.append((id, name))
                }
            }
            let hasMore = (data["has_more"] as? Bool) ?? false
            let nextToken = (data["page_token"] as? String) ?? ""
            if !hasMore || nextToken.isEmpty || page + 1 >= clampedPages {
                break
            }
            pageToken = nextToken
        }
        return results
    }

    /// Resolves a P2P `chat_id` directly from a colleague's display name via `contact +search-user --has-chatted`,
    /// which returns `p2p_chat_id` (`oc_...`) even when the DM falls outside recent `+chat-list` pages.
    public func searchP2PChatByUserName(query: String) async throws -> (chatId: String, name: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ContextProvider.looksLikeMultiPersonGroupName(trimmed) else { return nil }

        var queries = [trimmed]
        for variant in ContextProvider.singlePersonNameVariants(trimmed) where variant.count >= 2 {
            if !queries.contains(where: { $0.lowercased() == variant.lowercased() }) {
                queries.append(variant)
            }
        }

        for q in queries.prefix(2) {
            let clippedQuery = String(q.prefix(50))
            let json = try await run(args: [
                "contact", "+search-user",
                "--query", clippedQuery,
                "--has-chatted",
                "--page-size", "10",
                "--as", "user",
                "--format", "json",
            ], timeoutSeconds: 12)

            guard let data = json["data"] as? [String: Any],
                  let users = data["users"] as? [[String: Any]] else {
                continue
            }

            let chatted: [(chatId: String, name: String)] = users.compactMap { u in
                guard let cid = u["p2p_chat_id"] as? String, cid.hasPrefix("oc_") else { return nil }
                let locName = ((u["localized_name"] as? String) ?? (u["name"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (cid, locName)
            }
            guard !chatted.isEmpty else { continue }

            // 1. Prefer strict name/variant match against localized_name
            if let exact = chatted.first(where: {
                !$0.name.isEmpty && ContextProvider.isExactP2PNameMatch(chatName: trimmed, candidateName: $0.name)
            }) {
                return (exact.chatId, exact.name.isEmpty ? trimmed : exact.name)
            }
            // 2. If only one chatted colleague matched this exact full display name query, accept it safely
            if chatted.count == 1 {
                return (chatted[0].chatId, chatted[0].name.isEmpty ? trimmed : chatted[0].name)
            }
        }
        return nil
    }

    /// Fetches the latest `limit` messages for a chat in chronological order.
    public func fetchChatMessages(
        chatId: String,
        limit: Int = 15,
        ownerSelfId: String = "",
        includeReactions: Bool = true
    ) async throws -> [ChatMessage] {
        guard !chatId.isEmpty else { return [] }
        return try await fetchChatMessagePage(
            chatId: chatId, limit: limit, ownerSelfId: ownerSelfId, includeReactions: includeReactions
        ).messages
    }

    /// Like `fetchChatMessages`, optionally ending at `before` instead of now.
    func fetchChatMessagePage(
        chatId: String,
        limit: Int,
        before: Date? = nil,
        ownerSelfId: String = "",
        includeReactions: Bool
    ) async throws -> ChatMessagePage {
        var args = [
            "im", "+chat-messages-list",
            "--chat-id", chatId,
            "--order", "desc",
            "--page-size", String(limit),
            "--as", "user",
            "--format", "json",
        ]
        if !includeReactions {
            args.insert("--no-reactions", at: 6)
        }
        if let before {
            args += ["--end", ISO8601DateFormatter().string(from: before)]
        }
        let json = try await run(args: args, timeoutSeconds: 15)
        return try Self.parseMessagePage(json, limit: limit) {
            Self.normalizeMessage($0, fallbackChatId: chatId, ownerSelfId: ownerSelfId)
        }
    }

    private static func parseMessagePage(
        _ json: [String: Any],
        limit: Int,
        normalize: ([String: Any]) -> ChatMessage?
    ) throws -> ChatMessagePage {
        // The list is present even when it is empty, so a missing one is a broken answer, not an empty chat.
        guard let data = json["data"] as? [String: Any],
              let raw = data["messages"] as? [[String: Any]] else {
            throw LarkCLIError.invalidJSON
        }
        return ChatMessagePage(
            messages: raw.compactMap(normalize).reversed(),
            hasMore: (data["has_more"] as? Bool) ?? (raw.count >= limit)
        )
    }

    /// Fetches the latest `limit` messages inside a Feishu thread (`omt_...` or `om_...`) in chronological order.
    public func fetchThreadMessages(
        threadId: String,
        limit: Int = 15,
        ownerSelfId: String = "",
        includeReactions: Bool = true
    ) async throws -> [ChatMessage] {
        let cleanThreadId = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanThreadId.hasPrefix("omt_") || cleanThreadId.hasPrefix("om_") else { return [] }
        return try await fetchThreadMessagePage(
            threadId: cleanThreadId, limit: limit, ownerSelfId: ownerSelfId, includeReactions: includeReactions
        ).messages
    }

    func fetchThreadMessagePage(
        threadId: String,
        limit: Int,
        ownerSelfId: String = "",
        includeReactions: Bool
    ) async throws -> ChatMessagePage {
        var args = [
            "im", "+threads-messages-list",
            "--thread", threadId,
            "--order", "desc",
            "--page-size", String(min(50, max(1, limit))),
            "--as", "user",
            "--format", "json",
        ]
        if !includeReactions {
            args.insert("--no-reactions", at: 6)
        }
        let json = try await run(args: args, timeoutSeconds: 15)

        return try Self.parseMessagePage(json, limit: limit) {
            Self.normalizeMessage($0, fallbackChatId: "", fallbackThreadId: threadId, ownerSelfId: ownerSelfId)
        }
    }

    /// Searches Feishu messages by keyword to discover a thread's `thread_id` (`omt_...`), parent `chat_id`, and `chat_name`.
    public func searchMessagesForThread(
        query: String,
        chatId: String? = nil,
        limit: Int = 10
    ) async throws -> [ThreadSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let clipped = String(trimmed.prefix(40))
        var args = [
            "im", "+messages-search",
            "--query", clipped,
            "--page-size", String(min(20, max(1, limit))),
            "--no-reactions",
            "--as", "user",
            "--format", "json",
        ]
        if let chatId, chatId.hasPrefix("oc_") {
            args.insert(contentsOf: ["--chat-id", chatId], at: 4)
        }
        let json = try await run(args: args, timeoutSeconds: 12)
        return Self.parseThreadSearchHits(from: json)
    }

    public static func parseThreadSearchHits(from json: [String: Any]) -> [ThreadSearchHit] {
        guard let data = json["data"] as? [String: Any],
              let rawMessages = data["messages"] as? [[String: Any]] else {
            return []
        }
        var hits: [ThreadSearchHit] = []
        for raw in rawMessages {
            if (raw["deleted"] as? Bool) == true { continue }
            guard let threadId = (raw["thread_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  threadId.hasPrefix("omt_") || threadId.hasPrefix("om_") else {
                continue
            }
            let messageId = (raw["message_id"] as? String) ?? ""
            let chatId = (raw["chat_id"] as? String) ?? ""
            guard !messageId.isEmpty, !chatId.isEmpty else { continue }
            let chatName = ((raw["chat_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let chatType = ((raw["chat_type"] as? String) ?? "group").trimmingCharacters(in: .whitespacesAndNewlines)
            let text: String
            if let str = raw["content"] as? String {
                text = str
            } else if let dict = raw["content"] as? [String: Any], let t = dict["text"] as? String {
                text = t
            } else {
                text = ""
            }
            let createdAt = parseCreateTime(raw["create_time"])
            hits.append(
                ThreadSearchHit(
                    messageId: messageId,
                    chatId: chatId,
                    chatName: chatName,
                    chatType: chatType.isEmpty ? "group" : chatType,
                    threadId: threadId,
                    text: text,
                    createdAt: createdAt
                )
            )
        }
        return hits.sorted { $0.createdAt > $1.createdAt }
    }

    public func addMessageReaction(messageId: String, emojiType: String) async throws -> String {
        guard let canonical = FeishuReactionCatalog.normalize(emojiType) else {
            throw LarkCLIError.apiError("不支持的飞书表情类型: \(emojiType)")
        }
        let paramsData = try JSONSerialization.data(withJSONObject: ["message_id": messageId])
        let bodyData = try JSONSerialization.data(withJSONObject: ["reaction_type": ["emoji_type": canonical]])
        guard let paramsJSON = String(data: paramsData, encoding: .utf8),
              let bodyJSON = String(data: bodyData, encoding: .utf8) else {
            throw LarkCLIError.invalidJSON
        }
        let res = try await run(args: [
            "im", "reactions", "create",
            "--params", paramsJSON,
            "--data", bodyJSON,
            "--as", "user",
            "--format", "json",
        ], timeoutSeconds: 12)

        guard let data = res["data"] as? [String: Any],
              let reactionId = data["reaction_id"] as? String,
              !reactionId.isEmpty else {
            throw LarkCLIError.apiError("未能获取到 reaction_id")
        }
        return reactionId
    }

    public func deleteMessageReaction(messageId: String, reactionId: String) async throws {
        let paramsData = try JSONSerialization.data(withJSONObject: [
            "message_id": messageId,
            "reaction_id": reactionId,
        ])
        guard let paramsJSON = String(data: paramsData, encoding: .utf8) else {
            throw LarkCLIError.invalidJSON
        }
        _ = try await run(args: [
            "im", "reactions", "delete",
            "--params", paramsJSON,
            "--as", "user",
            "--format", "json",
        ], timeoutSeconds: 12)
    }

    public func listMessageReactions(messageId: String) async throws -> [MessageReactionRecord] {
        let paramsData = try JSONSerialization.data(withJSONObject: [
            "message_id": messageId,
            "user_id_type": "open_id",
            "page_size": 50,
        ])
        guard let paramsJSON = String(data: paramsData, encoding: .utf8) else {
            throw LarkCLIError.invalidJSON
        }
        let res = try await run(args: [
            "im", "reactions", "list",
            "--params", paramsJSON,
            "--as", "user",
            "--format", "json",
        ], timeoutSeconds: 12)

        guard let data = res["data"] as? [String: Any] else { throw LarkCLIError.invalidJSON }
        // Unlike the message lists this is Feishu's raw answer, which may omit `items` when there are none.
        let items = data["items"] as? [[String: Any]] ?? []

        return items.compactMap { item in
            let reactionId = (item["reaction_id"] as? String) ?? ""
            let reactionType = item["reaction_type"] as? [String: Any]
            let rawEmoji = (reactionType?["emoji_type"] as? String) ?? ""
            let trimmedEmoji = rawEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedEmoji.isEmpty else { return nil }
            let emojiType = FeishuReactionCatalog.normalize(trimmedEmoji) ?? trimmedEmoji
            let op = item["operator"] as? [String: Any]
            let opId = (op?["operator_id"] as? String) ?? ""
            let opType = (op?["operator_type"] as? String) ?? "user"
            let actionTime = Self.parseCreateTime(item["action_time"])
            return MessageReactionRecord(
                reactionId: reactionId,
                emojiType: emojiType,
                operatorId: opId,
                operatorType: opType,
                actionTime: actionTime
            )
        }
    }

    /// Sends a concise self-DM digest to the owner (never used for third-party auto-replies).
    public func sendSelfDigest(
        userId: String,
        markdown: String,
        idempotencyKey: String
    ) async throws {
        let cleanUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserId.isEmpty else {
            throw LarkCLIError.apiError("owner self_id 为空，无法发送飞书自检摘要")
        }
        let clippedKey = String(idempotencyKey.prefix(50))
        _ = try await run(args: [
            "im", "+messages-send",
            "--user-id", cleanUserId,
            "--markdown", markdown,
            "--idempotency-key", clippedKey,
            "--as", "user",
            "--format", "json",
        ], timeoutSeconds: 20)
    }

    public static func sanitizedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env: [String: String] = [:]
        for (k, v) in base {
            let lower = k.lowercased()
            if lower == "http_proxy" || lower == "https_proxy" || lower == "all_proxy" {
                continue
            }
            env[k] = v
        }
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        var pathParts = existingPath.split(separator: ":").map(String.init)
        for requiredDir in ["/usr/local/bin", "/opt/homebrew/bin"] where !pathParts.contains(requiredDir) {
            pathParts.insert(requiredDir, at: 0)
        }
        env["PATH"] = pathParts.joined(separator: ":")
        env["LARKSUITE_CLI_NO_UPDATE_NOTIFIER"] = "1"
        env["LARKSUITE_CLI_NO_SKILLS_NOTIFIER"] = "1"
        return env
    }

    /// The account `lark-cli` is logged in with, or `nil` when there is none. Reads local state only, so it works offline.
    func loggedInUser() async throws -> OwnerProfile? {
        let output = try await runRaw(args: ["auth", "status", "--json"], timeoutSeconds: 8)
        return Self.parseLoggedInUser(from: output)
    }

    static func parseLoggedInUser(from output: Data) -> OwnerProfile? {
        guard let root = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else { return nil }
        let data = root["data"] as? [String: Any] ?? root
        guard let user = (data["identities"] as? [String: Any])?["user"] as? [String: Any] else { return nil }
        func field(_ keys: String...) -> String {
            keys.lazy.compactMap { user[$0] as? String }.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let profile = OwnerProfile(selfId: field("openId", "open_id"), selfName: field("userName", "name"))
        return profile.selfId.isEmpty ? nil : profile
    }

    private func run(args: [String], timeoutSeconds: TimeInterval) async throws -> [String: Any] {
        let output = try await runRaw(args: args, timeoutSeconds: timeoutSeconds)
        guard let obj = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            throw LarkCLIError.invalidJSON
        }
        let ok = (obj["ok"] as? Bool) ?? false
        let identity = (obj["identity"] as? String) ?? ""
        guard ok && identity == "user" else {
            throw LarkCLIError.apiError("ok=\(ok) identity=\(identity)")
        }
        return obj
    }

    private func runRaw(args: [String], timeoutSeconds: TimeInterval) async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw LarkCLIError.binaryNotFound(binaryPath)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = args
        process.environment = Self.sanitizedEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                final class DataBox: @unchecked Sendable {
                    private let lock = NSLock()
                    private var value = Data()
                    func set(_ d: Data) {
                        lock.lock()
                        value = d
                        lock.unlock()
                    }
                    func get() -> Data {
                        lock.lock()
                        defer { lock.unlock() }
                        return value
                    }
                }

                let finishLock = NSLock()
                var finished = false
                let outBox = DataBox()
                let errBox = DataBox()
                let ioGroup = DispatchGroup()

                let complete: (Result<Data, Error>) -> Void = { result in
                    finishLock.lock()
                    defer { finishLock.unlock() }
                    guard !finished else { return }
                    finished = true
                    continuation.resume(with: result)
                }

                let timeoutItem = DispatchWorkItem {
                    if process.isRunning {
                        process.terminate()
                    }
                    complete(.failure(LarkCLIError.apiError("timeout")))
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
                    ioGroup.leave()
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                    ioGroup.leave()
                }

                process.terminationHandler = { proc in
                    ioGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                        timeoutItem.cancel()
                        if Task.isCancelled {
                            complete(.failure(CancellationError()))
                            return
                        }
                        let outData = outBox.get()
                        let errData = errBox.get()
                        if proc.terminationStatus != 0 {
                            let errStr = String(data: errData, encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            complete(.failure(LarkCLIError.executionFailed(proc.terminationStatus, String(errStr.prefix(160)))))
                            return
                        }
                        complete(.success(outData))
                    }
                }

                do {
                    if Task.isCancelled {
                        timeoutItem.cancel()
                        complete(.failure(CancellationError()))
                        return
                    }
                    try process.run()
                } catch {
                    timeoutItem.cancel()
                    complete(.failure(error))
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private static func normalizeMessage(
        _ raw: [String: Any],
        fallbackChatId: String,
        fallbackThreadId: String? = nil,
        ownerSelfId: String = ""
    ) -> ChatMessage? {
        guard let messageId = raw["message_id"] as? String, !messageId.isEmpty else { return nil }
        if (raw["deleted"] as? Bool) == true { return nil }

        let sender = raw["sender"] as? [String: Any] ?? [:]
        let senderId = (sender["id"] as? String) ?? (sender["open_id"] as? String) ?? ""
        let senderName = (sender["name"] as? String) ?? ""
        let senderType = (sender["sender_type"] as? String) ?? "user"
        let msgType = (raw["msg_type"] as? String) ?? (raw["message_type"] as? String) ?? "text"

        let text: String
        if let str = raw["content"] as? String {
            text = str
        } else if let dict = raw["content"] as? [String: Any] {
            if let t = dict["text"] as? String {
                text = t
            } else if let data = try? JSONSerialization.data(withJSONObject: dict),
                      let s = String(data: data, encoding: .utf8) {
                text = s
            } else {
                text = ""
            }
        } else {
            text = ""
        }

        let createdAt = parseCreateTime(raw["create_time"])
        let isMedia = ["image", "file", "interactive", "media", "post", "sticker"].contains(msgType.lowercased())
            || AXTextCleaner.detectMediaOrCard(texts: [text], imageDescriptions: [])
        let reactions = parseMessageReactions(raw["reactions"], ownerSelfId: ownerSelfId)
        let rawThreadId = (raw["thread_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedThreadId = (rawThreadId?.isEmpty == false) ? rawThreadId : fallbackThreadId

        return ChatMessage(
            id: messageId,
            chatId: (raw["chat_id"] as? String) ?? fallbackChatId,
            senderId: senderId,
            senderName: senderName,
            senderType: senderType,
            msgType: msgType,
            text: text,
            createdAt: createdAt,
            isMediaOrCard: isMedia,
            reactions: reactions,
            threadId: resolvedThreadId
        )
    }

    private static func parseMessageReactions(_ raw: Any?, ownerSelfId: String) -> [MessageReactionSummary] {
        guard let rxDict = raw as? [String: Any] else { return [] }
        let cleanSelfId = ownerSelfId.trimmingCharacters(in: .whitespacesAndNewlines)

        var selfEmojis = Set<String>()
        var detailCounts: [String: Int] = [:]
        if let details = rxDict["details"] as? [[String: Any]] {
            for item in details {
                let rawEmoji = (item["emoji_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawEmoji.isEmpty else { continue }
                let emoji = FeishuReactionCatalog.normalize(rawEmoji) ?? rawEmoji
                detailCounts[emoji, default: 0] += 1
                if !cleanSelfId.isEmpty,
                   let op = item["operator"] as? [String: Any],
                   let opId = op["operator_id"] as? String,
                   opId == cleanSelfId {
                    selfEmojis.insert(emoji)
                }
            }
        }

        var countMap: [String: Int] = [:]
        var orderedEmojis: [String] = []
        if let counts = rxDict["counts"] as? [[String: Any]] {
            for item in counts {
                let rawEmoji = (item["reaction_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawEmoji.isEmpty else { continue }
                let emoji = FeishuReactionCatalog.normalize(rawEmoji) ?? rawEmoji
                let parsedCount: Int
                if let n = item["count"] as? Int {
                    parsedCount = n
                } else if let s = item["count"] as? String, let n = Int(s) {
                    parsedCount = n
                } else {
                    parsedCount = detailCounts[emoji] ?? 1
                }
                if countMap[emoji] == nil {
                    orderedEmojis.append(emoji)
                }
                countMap[emoji] = max(1, parsedCount)
            }
        }

        for (emoji, cnt) in detailCounts where countMap[emoji] == nil {
            orderedEmojis.append(emoji)
            countMap[emoji] = cnt
        }

        return orderedEmojis.map { emoji in
            MessageReactionSummary(
                emojiType: emoji,
                count: countMap[emoji] ?? 1,
                includesSelf: selfEmojis.contains(emoji)
            )
        }
    }

    private static func parseCreateTime(_ raw: Any?) -> TimeInterval {
        if let num = raw as? Double {
            return num > 1e11 ? num / 1000.0 : num
        }
        if let str = raw as? String {
            if let num = Double(str) {
                return num > 1e11 ? num / 1000.0 : num
            }
            let iso = ISO8601DateFormatter()
            if let d = iso.date(from: str) {
                return d.timeIntervalSince1970
            }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd HH:mm"
            if let d = df.date(from: str) {
                return d.timeIntervalSince1970
            }
        }
        return 0
    }
}
