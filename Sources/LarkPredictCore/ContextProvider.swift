import Foundation

public struct ResolvedChatContext: Equatable, Sendable {
    public let chatId: String
    public let chatName: String
    public let messages: [ChatMessage]
    public let lastMessageId: String
    public let isLastMessageFromSelf: Bool
    public let shouldAttachVisualFallback: Bool
    public let sourceDescription: String
    public let chatType: String
    public let isOwnerMentioned: Bool
    public let threadId: String?
    public let parentChatName: String

    public var isThread: Bool {
        (threadId?.isEmpty == false) || chatType == "thread"
    }

    public init(
        chatId: String,
        chatName: String,
        messages: [ChatMessage],
        lastMessageId: String,
        isLastMessageFromSelf: Bool,
        shouldAttachVisualFallback: Bool,
        sourceDescription: String,
        chatType: String = "unknown",
        isOwnerMentioned: Bool = false,
        threadId: String? = nil,
        parentChatName: String = ""
    ) {
        self.chatId = chatId
        self.chatName = chatName
        self.messages = messages
        self.lastMessageId = lastMessageId
        self.isLastMessageFromSelf = isLastMessageFromSelf
        self.shouldAttachVisualFallback = shouldAttachVisualFallback
        self.sourceDescription = sourceDescription
        self.chatType = chatType
        self.isOwnerMentioned = isOwnerMentioned
        self.threadId = threadId
        self.parentChatName = parentChatName
    }
}

/// Hybrid 3-layer context provider: persistent chatId cache + read-only SQLite + live `lark-cli --as user` + AX visible fallback.
public actor ContextProvider {
    private struct CachedChatRef: Codable {
        let chatId: String
        let chatType: String
        let updatedAt: TimeInterval?
    }

    private struct CachedThreadRef {
        let threadId: String
        let parentChatId: String
        let parentChatName: String
        let parentChatType: String
        let bodies: [String]
        let senderNames: Set<String>
        let updatedAt: TimeInterval
    }

    private var sqliteReader: SQLiteInboxReader
    private var larkCLI: LarkCLIClient
    private var configuredOwner: OwnerProfile
    private var detectedOwner: OwnerProfile?
    private var ownerDetection: Task<Void, Never>?
    private var nextOwnerDetectionAt = Date.distantPast
    private let chatIdCacheURL: URL

    private var chatIdCache: [String: (chatId: String, chatType: String)] = [:]
    private var chatIdMissCache: [String: TimeInterval] = [:]
    private var p2pCache: [(chatId: String, name: String)] = []
    private var p2pCacheTime: TimeInterval = 0
    private var lastNonThreadChat: (chatId: String, chatName: String, chatType: String, updatedAt: TimeInterval)? = nil
    private var cachedThreads: [CachedThreadRef] = []

    public init(
        config: LarkPredictConfig,
        chatIdCacheURL: URL = ConfigStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("chat-id-cache.json")
    ) {
        self.sqliteReader = SQLiteInboxReader(dbPath: config.inboxSqlitePath)
        self.larkCLI = LarkCLIClient(binaryPath: config.larkCliPath)
        self.configuredOwner = OwnerProfileLoader.load(
            from: config.feishuConfigPath,
            contextOverride: config.ownerContextOverride
        )
        self.chatIdCacheURL = chatIdCacheURL
        self.chatIdCache = Self.loadChatIdCacheFromDisk(from: chatIdCacheURL)
    }

    public static func defaultChatIdCacheURL() -> URL {
        ConfigStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("chat-id-cache.json")
    }

    /// Detects auto-named multi-person group titles like `"Alice (甲), Bob (乙), Carol (丙)"`
    /// so they are never bound to a single participant's 1v1 P2P `chat_id`.
    public static func looksLikeMultiPersonGroupName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.contains(", ") || trimmed.contains("，") || trimmed.contains("、")
    }

    /// Extracts canonical single-person name variants from Feishu display names like `"Alex Lin (林明)"`
    /// -> `["Alex Lin (林明)", "Alex Lin", "林明"]`.
    public static func singlePersonNameVariants(_ name: String) -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !looksLikeMultiPersonGroupName(trimmed) else { return [] }
        var out: [String] = [trimmed]

        let openParens: [(Character, Character)] = [("(", ")"), ("（", "）")]
        for (open, close) in openParens {
            if let openIdx = trimmed.firstIndex(of: open),
               let closeIdx = trimmed.lastIndex(of: close),
               openIdx < closeIdx {
                let before = String(trimmed[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                let inside = String(trimmed[trimmed.index(after: openIdx)..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty { out.append(before) }
                if !inside.isEmpty { out.append(inside) }
            }
        }
        var dedup: [String] = []
        var seen = Set<String>()
        for v in out {
            let key = v.lowercased()
            if seen.insert(key).inserted {
                dedup.append(v)
            }
        }
        return dedup
    }

    /// Strict P2P name matching: rejects multi-person group names and matches only exact full names
    /// or exact single-person bilingual variants (never arbitrary substring `contains`).
    public static func isExactP2PNameMatch(chatName: String, candidateName: String) -> Bool {
        let a = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = candidateName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        guard !looksLikeMultiPersonGroupName(a), !looksLikeMultiPersonGroupName(b) else { return false }
        if a.lowercased() == b.lowercased() { return true }

        let variantsA = Set(singlePersonNameVariants(a).map { $0.lowercased() }.filter { $0.count >= 2 })
        let variantsB = Set(singlePersonNameVariants(b).map { $0.lowercased() }.filter { $0.count >= 2 })
        return !variantsA.isDisjoint(with: variantsB)
    }

    private static func loadChatIdCacheFromDisk(from url: URL) -> [String: (chatId: String, chatType: String)] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: CachedChatRef].self, from: data) else {
            return [:]
        }
        var out: [String: (chatId: String, chatType: String)] = [:]
        for (name, ref) in decoded where !ref.chatId.isEmpty {
            // Heal legacy corrupted cache entries where a multi-person group name was misbound to a 1v1 P2P chat_id
            if ref.chatType == "p2p" && looksLikeMultiPersonGroupName(name) {
                continue
            }
            out[name] = (ref.chatId, ref.chatType)
        }
        return out
    }

    private func saveChatIdCacheToDisk() {
        var payload: [String: CachedChatRef] = [:]
        let now = Date().timeIntervalSince1970
        for (name, val) in chatIdCache {
            payload[name] = CachedChatRef(chatId: val.chatId, chatType: val.chatType, updatedAt: now)
        }
        let fm = FileManager.default
        let dir = chatIdCacheURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(payload)
            try data.write(to: chatIdCacheURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: chatIdCacheURL.path)
        } catch {
            AppLog.error("Failed to save chatIdCache: \(error.localizedDescription)")
        }
    }

    public static let chatIdMissTTLSeconds: TimeInterval = 120.0

    public static func shouldSkipNegativeCachedMiss(
        missedAt: TimeInterval?,
        now: TimeInterval,
        ttl: TimeInterval = chatIdMissTTLSeconds,
        forceRefresh: Bool
    ) -> Bool {
        guard !forceRefresh, let missedAt else { return false }
        let age = now - missedAt
        return age >= 0 && age < ttl
    }

    /// Pre-warms `chatIdCache` for whitelisted chat names & recently active P2P chats so switching chats skips serial lookups.
    public func warmChatIdCache(for chatNames: [String]) async {
        chatIdMissCache.removeAll()
        var dirty = false
        let now = Date().timeIntervalSince1970
        if p2pCache.isEmpty || (now - p2pCacheTime > 300) {
            if let list = try? await larkCLI.listP2PChats(pageSize: 100, maxPages: 2) {
                p2pCache = list
                p2pCacheTime = now
                for item in list {
                    let cleanName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanName.isEmpty, !item.chatId.isEmpty else { continue }
                    if chatIdCache[cleanName] == nil {
                        chatIdCache[cleanName] = (item.chatId, "p2p")
                        dirty = true
                    }
                }
            }
        }

        for raw in chatNames {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix("oc_"), !AXTextCleaner.isThreadHeaderTitle(name) else { continue }
            if let existing = chatIdCache[name],
               !(existing.chatType == "p2p" && Self.looksLikeMultiPersonGroupName(name)) {
                continue
            }

            if let sqlHit = sqliteReader.lookupChat(byName: name) {
                chatIdCache[name] = sqlHit
                dirty = true
                continue
            }

            if !Self.looksLikeMultiPersonGroupName(name),
               let p2pMatch = p2pCache.first(where: { Self.isExactP2PNameMatch(chatName: name, candidateName: $0.name) }) {
                chatIdCache[name] = (p2pMatch.chatId, "p2p")
                dirty = true
                continue
            }

            if let groupHit = try? await larkCLI.searchGroupChat(query: name) {
                chatIdCache[name] = (groupHit.chatId, "group")
                dirty = true
                continue
            }

            if !Self.looksLikeMultiPersonGroupName(name),
               let contactHit = try? await larkCLI.searchP2PChatByUserName(query: name) {
                chatIdCache[name] = (contactHit.chatId, "p2p")
                dirty = true
            }
        }

        if dirty {
            saveChatIdCacheToDisk()
        }
    }

    public func updateConfig(_ config: LarkPredictConfig) {
        sqliteReader = SQLiteInboxReader(dbPath: config.inboxSqlitePath)
        if larkCLI.binaryPath != config.larkCliPath {
            larkCLI = LarkCLIClient(binaryPath: config.larkCliPath)
            detectedOwner = nil
            ownerDetection = nil
            nextOwnerDetectionAt = .distantPast
        }
        configuredOwner = OwnerProfileLoader.load(
            from: config.feishuConfigPath,
            contextOverride: config.ownerContextOverride
        )
    }

    private var ownerProfile: OwnerProfile {
        guard !configuredOwner.isIdentified, let detectedOwner else { return configuredOwner }
        return OwnerProfile(
            selfId: detectedOwner.selfId,
            selfName: detectedOwner.selfName,
            ownerContext: configuredOwner.ownerContext
        )
    }

    /// Returns what is known now; a missing identity is looked up in the background so predictions never wait for it.
    public func currentOwnerProfile() -> OwnerProfile {
        startOwnerDetectionIfNeeded(now: Date())
        return ownerProfile
    }

    /// Like `currentOwnerProfile`, but waits for the lookup.
    public func identifiedOwnerProfile(now: Date = Date()) async -> OwnerProfile {
        startOwnerDetectionIfNeeded(now: now)
        await ownerDetection?.value
        return ownerProfile
    }

    /// Asks `lark-cli` who is logged in, unless the configuration already says who the user is.
    /// Neither the identity nor the error text is logged, because both can contain the user's name or id.
    private func startOwnerDetectionIfNeeded(now: Date) {
        guard !configuredOwner.isIdentified, ownerDetection == nil, now >= nextOwnerDetectionAt else { return }
        let client = larkCLI
        ownerDetection = Task {
            let user = try? await client.loggedInUser()
            // The configuration switched to another lark-cli while this one was running.
            guard client === larkCLI else { return }
            ownerDetection = nil
            // Known: look again after an hour in case the account changed. Unknown: retry soon.
            nextOwnerDetectionAt = now.addingTimeInterval(user == nil ? 60 : 3600)
            if let user { detectedOwner = user }
            AppLog.info("ContextProvider owner detection \(user == nil ? "failed" : "succeeded")")
        }
    }

    public static func isMuted(chatId: String, chatName: String, mutedChats: [String]) -> Bool {
        matchesChatList(chatId: chatId, chatName: chatName, entries: mutedChats)
    }

    public static func isChatAllowed(
        chatId: String,
        chatName: String,
        whitelistOnly: Bool,
        allowedChats: [String],
        mutedChats: [String]
    ) -> Bool {
        if isMuted(chatId: chatId, chatName: chatName, mutedChats: mutedChats) {
            return false
        }
        guard whitelistOnly else {
            return true
        }
        return matchesChatList(chatId: chatId, chatName: chatName, entries: allowedChats)
    }

    private static func matchesChatList(chatId: String, chatName: String, entries: [String]) -> Bool {
        let idTrimmed = chatId.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameLower = chatName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for entry in entries {
            let e = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !e.isEmpty else { continue }
            if !idTrimmed.isEmpty && e == idTrimmed { return true }
            if !nameLower.isEmpty && nameLower.contains(e.lowercased()) { return true }
        }
        return false
    }

    /// Resolves `chatId` strictly from in-memory cache and local SQLite without calling `lark-cli`.
    public func resolveLocalChatId(chatName: String) -> String {
        let trimmed = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let cached = chatIdCache[trimmed] {
            return cached.chatId
        }
        if let sqlHit = sqliteReader.lookupChat(byName: trimmed) {
            chatIdCache[trimmed] = sqlHit
            return sqlHit.chatId
        }
        return ""
    }

    /// Direct message fetch used for 90s ground-truth telemetry reconciliation (supports both chats and Feishu threads).
    /// Throws when the messages could not be read, so callers never mistake that for a chat without a reply.
    /// Always skips reaction hydration because per-message reactions are queried separately via `fetchMessageReactionsDirect`.
    public func fetchRecentMessagesDirect(
        chatId: String,
        threadId: String? = nil,
        limit: Int = 12,
        before: Date? = nil
    ) async throws -> ChatMessagePage {
        if let cleanThread = threadId?.trimmingCharacters(in: .whitespacesAndNewlines),
           cleanThread.hasPrefix("omt_") || cleanThread.hasPrefix("om_") {
            return try await larkCLI.fetchThreadMessagePage(
                threadId: cleanThread,
                limit: limit,
                ownerSelfId: ownerProfile.selfId,
                includeReactions: false
            )
        }
        guard ReconcileSession.isRealChatId(chatId) else {
            throw LarkCLIError.apiError("chat id unresolved")
        }
        if before == nil {
            let sql = sqliteReader.fetchRecentMessages(chatId: chatId, limit: limit)
            if !sql.messages.isEmpty && (Date().timeIntervalSince1970 - sql.latestTimestamp <= 30.0) {
                return ChatMessagePage(messages: sql.messages, hasMore: sql.messages.count >= limit)
            }
        }
        return try await larkCLI.fetchChatMessagePage(
            chatId: chatId,
            limit: limit,
            before: before,
            ownerSelfId: ownerProfile.selfId,
            includeReactions: false
        )
    }

    public func addReaction(messageId: String, emojiType: String) async throws -> String {
        try await larkCLI.addMessageReaction(messageId: messageId, emojiType: emojiType)
    }

    public func deleteReaction(messageId: String, reactionId: String) async throws {
        try await larkCLI.deleteMessageReaction(messageId: messageId, reactionId: reactionId)
    }

    public func fetchMessageReactionsDirect(messageId: String) async throws -> [MessageReactionRecord] {
        guard messageId.hasPrefix("om_") else { return [] }
        return try await larkCLI.listMessageReactions(messageId: messageId)
    }

    public func sendOwnerDigest(markdown: String, idempotencyKey: String) async throws {
        try await larkCLI.sendSelfDigest(
            // A detected identity is for recognising messages only; it must not start sending any.
            userId: configuredOwner.selfId,
            markdown: markdown,
            idempotencyKey: idempotencyKey
        )
    }

    public func resolveContext(
        axSnapshot: AXChatSnapshot,
        forceRefresh: Bool = false,
        messageLimit: Int = 15,
        includeReactions: Bool = true
    ) async -> ResolvedChatContext {
        startOwnerDetectionIfNeeded(now: Date())
        let clampedLimit = min(30, max(5, messageLimit))
        let chatName = axSnapshot.chatName.trimmingCharacters(in: .whitespacesAndNewlines)

        if axSnapshot.isThread || AXTextCleaner.isThreadHeaderTitle(chatName) {
            return await resolveThreadContext(
                axSnapshot: axSnapshot,
                forceRefresh: forceRefresh,
                messageLimit: clampedLimit,
                includeReactions: includeReactions
            )
        }

        var resolvedChatId = ""
        var resolvedChatType = "unknown"
        var messages: [ChatMessage] = []
        var sourceParts: [String] = []
        var usedAXFallback = false

        if !chatName.isEmpty {
            resolvedChatId = await resolveChatId(chatName: chatName, forceRefresh: forceRefresh) ?? ""
            resolvedChatType = chatIdCache[chatName]?.chatType ?? "unknown"
            if resolvedChatId.hasPrefix("oc_") {
                lastNonThreadChat = (resolvedChatId, chatName, resolvedChatType, Date().timeIntervalSince1970)
            }
        }

        if !resolvedChatId.isEmpty {
            let sqliteResult = sqliteReader.fetchRecentMessages(chatId: resolvedChatId, limit: clampedLimit)
            let now = Date().timeIntervalSince1970
            let isFresh = !sqliteResult.messages.isEmpty && (now - sqliteResult.latestTimestamp <= 60.0)
            let isRecentFallback = !sqliteResult.messages.isEmpty && (now - sqliteResult.latestTimestamp <= 1800.0)

            if isFresh && !forceRefresh {
                messages = sqliteResult.messages
                sourceParts.append("sqlite-fresh")
            } else {
                do {
                    let liveMessages = try await larkCLI.fetchChatMessages(
                        chatId: resolvedChatId,
                        limit: clampedLimit,
                        ownerSelfId: ownerProfile.selfId,
                        includeReactions: includeReactions
                    )
                    if !liveMessages.isEmpty {
                        messages = liveMessages
                        sourceParts.append("lark-cli")
                    } else if isRecentFallback {
                        messages = sqliteResult.messages
                        sourceParts.append("sqlite-recent")
                    }
                } catch is CancellationError {
                    return ResolvedChatContext(
                        chatId: resolvedChatId,
                        chatName: chatName,
                        messages: [],
                        lastMessageId: "",
                        isLastMessageFromSelf: false,
                        shouldAttachVisualFallback: false,
                        sourceDescription: "cancelled",
                        chatType: resolvedChatType,
                        isOwnerMentioned: false
                    )
                } catch {
                    AppLog.error("ContextProvider lark-cli failed: \(error.localizedDescription)")
                    if isRecentFallback {
                        messages = sqliteResult.messages
                        sourceParts.append("sqlite-fallback")
                    }
                }
            }
        }

        // If no API/SQLite messages were retrieved, synthesize individual ChatMessage items ONLY from cleaned real AX message lines.
        // Never feed header signatures, pinned doc tabs, standalone timestamps, or Shift+Enter composer hints into Gemini.
        let cleanedAXLines = AXTextCleaner.filterRealMessageLines(axSnapshot.visibleMessages, chatName: chatName)
        if messages.isEmpty {
            usedAXFallback = true
            if !cleanedAXLines.isEmpty {
                sourceParts.append("ax-visible")
                let recentAX = Array(cleanedAXLines.suffix(12))
                let baseTs = Date().timeIntervalSince1970
                let effectiveFallbackChatId = resolvedChatId.isEmpty ? "ax:\(chatName)" : resolvedChatId
                let lastFpId = "ax-\(axSnapshot.contentFingerprint.hashValue)"
                messages = recentAX.enumerated().map { idx, line in
                    let isLast = (idx == recentAX.count - 1)
                    return ChatMessage(
                        id: isLast ? lastFpId : "ax-line-\(idx)",
                        chatId: effectiveFallbackChatId,
                        senderId: "",
                        senderName: "",
                        senderType: "user",
                        msgType: (isLast && axSnapshot.hasRecentMediaOrCard) ? "image" : "text",
                        text: line,
                        createdAt: baseTs - Double(recentAX.count - 1 - idx),
                        isMediaOrCard: isLast && axSnapshot.hasRecentMediaOrCard
                    )
                }
            } else {
                sourceParts.append("ax-empty")
            }
        }

        let effectiveChatId = resolvedChatId.isEmpty ? "name:\(chatName)" : resolvedChatId
        let lastMsg = messages.last
        let lastId = lastMsg?.id ?? axSnapshot.contentFingerprint

        let isSelf: Bool
        if let lastMsg, !usedAXFallback {
            isSelf = ownerProfile.isSelf(senderId: lastMsg.senderId, senderName: lastMsg.senderName)
        } else {
            isSelf = detectSelfInAXTail(axSnapshot.visibleMessages)
        }

        let recentSlice = messages.suffix(2)
        let apiHasMedia = recentSlice.contains(where: { $0.isMediaOrCard })
        let shouldVisual = axSnapshot.hasRecentMediaOrCard || apiHasMedia || usedAXFallback

        let sourceDesc = sourceParts.isEmpty ? "empty" : sourceParts.joined(separator: "+")
        AppLog.info("ContextProvider source=\(sourceDesc) count=\(messages.count) isSelf=\(isSelf)")

        let ownerMentioned = detectOwnerMentioned(messages: messages, axLines: axSnapshot.visibleMessages)

        return ResolvedChatContext(
            chatId: effectiveChatId,
            chatName: chatName,
            messages: messages,
            lastMessageId: lastId,
            isLastMessageFromSelf: isSelf,
            shouldAttachVisualFallback: shouldVisual,
            sourceDescription: sourceDesc,
            chatType: resolvedChatType,
            isOwnerMentioned: ownerMentioned
        )
    }

    /// The thread whose hits explain the visible lines best, or `nil` when none of them shares a line with the screen.
    public static func selectBestThreadSearchHit(
        _ hits: [ThreadSearchHit],
        visibleLines: [String],
        preferredChatId: String? = nil
    ) -> ThreadSearchHit? {
        rankThreadSearchHits(hits, evidence: ThreadEvidence(visibleLines: visibleLines), preferredChatId: preferredChatId).first
    }

    /// One hit per thread, best match first. Threads that share nothing with the screen are left out.
    private static func rankThreadSearchHits(
        _ hits: [ThreadSearchHit],
        evidence: ThreadEvidence,
        preferredChatId: String?
    ) -> [ThreadSearchHit] {
        Dictionary(grouping: hits, by: \.threadId).values
            .compactMap { group -> (hit: ThreadSearchHit, score: ThreadEvidence.Score, preferred: Int)? in
                let score = evidence.score(bodies: group.map(\.text))
                guard score > .none, let newest = group.max(by: { $0.createdAt < $1.createdAt }) else { return nil }
                return (newest, score, newest.chatId == preferredChatId ? 1 : 0)
            }
            .sorted { ($0.score, $0.preferred, $0.hit.createdAt) > ($1.score, $1.preferred, $1.hit.createdAt) }
            .map(\.hit)
    }

    private struct ConfirmedThread {
        let hit: ThreadSearchHit
        let messages: [ChatMessage]
    }

    /// Opens the best-ranked threads and returns the first one whose messages are the ones on screen.
    private func openConfirmedThread(
        among hits: [ThreadSearchHit],
        visibleLines: [String],
        preferredChatId: String?,
        messageLimit: Int,
        includeReactions: Bool,
        opened: inout Set<String>
    ) async throws -> ConfirmedThread? {
        let evidence = ThreadEvidence(visibleLines: visibleLines, names: ownerNames)
        let ranked = Self.rankThreadSearchHits(hits, evidence: evidence, preferredChatId: preferredChatId)
        for hit in ranked.filter({ !opened.contains($0.threadId) }).prefix(2) {
            opened.insert(hit.threadId)
            let messages = try await larkCLI.fetchThreadMessages(
                threadId: hit.threadId,
                limit: messageLimit,
                ownerSelfId: ownerProfile.selfId,
                includeReactions: includeReactions
            )
            let knownBodies = hits.filter { $0.threadId == hit.threadId }.map(\.text)
            let fullEvidence = ThreadEvidence(
                visibleLines: visibleLines,
                names: ownerNames.union(messages.map(\.senderName))
            )
            if !messages.isEmpty,
               messages.allSatisfy({ $0.chatId.isEmpty || $0.chatId == hit.chatId }),
               fullEvidence.confirms(bodies: knownBodies + messages.map(\.text)) {
                return ConfirmedThread(hit: hit, messages: messages)
            }
        }
        return nil
    }

    private func resolveThreadContext(
        axSnapshot: AXChatSnapshot,
        forceRefresh: Bool,
        messageLimit: Int,
        includeReactions: Bool = true
    ) async -> ResolvedChatContext {
        let cleanedAXLines = AXTextCleaner.filterRealMessageLines(axSnapshot.visibleMessages, chatName: axSnapshot.chatName)
        var parentChatName = axSnapshot.parentChatName.trimmingCharacters(in: .whitespacesAndNewlines)
        var parentChatId = ""
        var parentChatType = "group"
        var resolvedThreadId = ""
        var sourceParts: [String] = []

        if AXTextCleaner.isThreadHeaderTitle(parentChatName) { parentChatName = "" }
        if !parentChatName.isEmpty {
            parentChatId = await resolveChatId(chatName: parentChatName, forceRefresh: forceRefresh) ?? ""
            if let cachedRef = chatIdCache[parentChatName] {
                parentChatType = cachedRef.chatType
            }
        }

        let now = Date().timeIntervalSince1970
        let visibleParentId = parentChatId
        let visibleParentName = parentChatName
        let recentChatId = lastNonThreadChat.flatMap { now - $0.updatedAt <= 900 ? $0.chatId : nil }
        // The chat the user came from is only a guess, so it is used when the header names no chat at all.
        let likelyParentId: String? = !visibleParentId.isEmpty ? visibleParentId : (visibleParentName.isEmpty ? recentChatId : nil)

        // A topic of another chat must never be used under the visible chat's name.
        func belongsToVisibleParent(_ hit: ThreadSearchHit) -> Bool {
            if !visibleParentId.isEmpty { return hit.chatId == visibleParentId }
            return visibleParentName.isEmpty
                || LarkCLIClient.matchesGroupTitle(query: visibleParentName, candidate: hit.chatName)
        }

        var confirmed: ConfirmedThread?
        var opened = Set<String>()

        // 1. Local anchor cache across recently active threads
        if let cached = matchCachedThread(visibleLines: cleanedAXLines, parentChatId: visibleParentId, now: now) {
            let hits = cached.bodies.map {
                ThreadSearchHit(messageId: "", chatId: cached.parentChatId, chatName: cached.parentChatName,
                                chatType: cached.parentChatType, threadId: cached.threadId, text: $0, createdAt: 0)
            }
            do {
                confirmed = try await openConfirmedThread(
                    among: hits, visibleLines: cleanedAXLines, preferredChatId: likelyParentId,
                    messageLimit: messageLimit, includeReactions: includeReactions, opened: &opened
                )
            } catch is CancellationError {
                return cancelledThreadContext(parentChatName: parentChatName)
            } catch {
                // Its cached messages already matched the screen; only the refresh failed.
                resolvedThreadId = cached.threadId
                AppLog.error("ContextProvider fetchThreadMessages failed threadId=\(cached.threadId): \(error.localizedDescription)")
            }
            if confirmed != nil || !resolvedThreadId.isEmpty { sourceParts.append("thread-cache") }
        }

        // 2. Discover `thread_id` (`omt_...`) via `lark-cli im +messages-search`
        if confirmed == nil, resolvedThreadId.isEmpty {
            let queries = AXTextCleaner.selectThreadSearchQueries(from: cleanedAXLines, owner: ownerProfile)
            for q in queries where confirmed == nil {
                if Task.isCancelled {
                    return cancelledThreadContext(parentChatName: parentChatName)
                }
                do {
                    let hits = try await larkCLI.searchMessagesForThread(
                        query: q,
                        chatId: visibleParentId.isEmpty ? nil : visibleParentId,
                        limit: 10
                    )
                    confirmed = try await openConfirmedThread(
                        among: hits.filter(belongsToVisibleParent), visibleLines: cleanedAXLines, preferredChatId: likelyParentId,
                        messageLimit: messageLimit, includeReactions: includeReactions, opened: &opened
                    )
                } catch is CancellationError {
                    return cancelledThreadContext(parentChatName: parentChatName)
                } catch {
                    AppLog.error("ContextProvider thread search failed: \(error.localizedDescription)")
                }
            }
        }

        // 3. Fallback for brand-new unindexed threads when parent chat ID is known: scan recent chat messages for `thread_id`
        if confirmed == nil, resolvedThreadId.isEmpty, let candidateChatId = likelyParentId, candidateChatId.hasPrefix("oc_") {
            do {
                let parentMsgs = try await larkCLI.fetchChatMessages(
                    chatId: candidateChatId,
                    limit: 20,
                    ownerSelfId: ownerProfile.selfId,
                    includeReactions: false
                )
                let threadedHits: [ThreadSearchHit] = parentMsgs.compactMap { m in
                    guard let tid = m.threadId, tid.hasPrefix("omt_") || tid.hasPrefix("om_") else { return nil }
                    return ThreadSearchHit(
                        messageId: m.id,
                        chatId: candidateChatId,
                        chatName: parentChatName.isEmpty ? (lastNonThreadChat?.chatName ?? "") : parentChatName,
                        chatType: parentChatType,
                        threadId: tid,
                        text: m.text,
                        createdAt: m.createdAt
                    )
                }
                confirmed = try await openConfirmedThread(
                    among: threadedHits, visibleLines: cleanedAXLines, preferredChatId: candidateChatId,
                    messageLimit: messageLimit, includeReactions: includeReactions, opened: &opened
                )
            } catch is CancellationError {
                return cancelledThreadContext(parentChatName: parentChatName)
            } catch {
                AppLog.error("ContextProvider parent-chat thread fallback failed: \(error.localizedDescription)")
            }
        }

        // 4. Without a confirmed thread, the lines on screen are the only trustworthy context.
        var messages: [ChatMessage] = []
        var usedAXFallback = false
        if let confirmed {
            messages = confirmed.messages
            resolvedThreadId = confirmed.hit.threadId
            if parentChatId.isEmpty { parentChatId = confirmed.hit.chatId }
            if parentChatName.isEmpty { parentChatName = confirmed.hit.chatName }
            if !confirmed.hit.chatType.isEmpty { parentChatType = confirmed.hit.chatType }
            sourceParts.append("lark-cli-thread")
            if !parentChatName.isEmpty && parentChatId.hasPrefix("oc_") && chatIdCache[parentChatName] == nil {
                chatIdCache[parentChatName] = (parentChatId, parentChatType)
                saveChatIdCacheToDisk()
            }
            rememberCachedThread(
                CachedThreadRef(
                    threadId: resolvedThreadId,
                    parentChatId: parentChatId,
                    parentChatName: parentChatName,
                    parentChatType: parentChatType,
                    bodies: messages.map(\.text),
                    senderNames: Set(messages.map(\.senderName)),
                    updatedAt: Date().timeIntervalSince1970
                )
            )
        }

        let displayChatName = parentChatName.isEmpty ? "Thread" : "\(parentChatName) · 话题"
        if messages.isEmpty {
            usedAXFallback = true
            if !cleanedAXLines.isEmpty {
                sourceParts.append("ax-visible-thread")
                let recentAX = Array(cleanedAXLines.suffix(12))
                let baseTs = Date().timeIntervalSince1970
                let effectiveFallbackChatId = parentChatId.isEmpty ? "thread:\(displayChatName)" : parentChatId
                let lastFpId = "ax-\(axSnapshot.contentFingerprint.hashValue)"
                messages = recentAX.enumerated().map { idx, line in
                    let isLast = (idx == recentAX.count - 1)
                    return ChatMessage(
                        id: isLast ? lastFpId : "ax-thread-line-\(idx)",
                        chatId: effectiveFallbackChatId,
                        senderId: "",
                        senderName: "",
                        senderType: "user",
                        msgType: (isLast && axSnapshot.hasRecentMediaOrCard) ? "image" : "text",
                        text: line,
                        createdAt: baseTs - Double(recentAX.count - 1 - idx),
                        isMediaOrCard: isLast && axSnapshot.hasRecentMediaOrCard,
                        threadId: resolvedThreadId.isEmpty ? nil : resolvedThreadId
                    )
                }
            } else {
                sourceParts.append("ax-empty-thread")
            }
        }

        let effectiveChatId = !parentChatId.isEmpty
            ? parentChatId
            : (resolvedThreadId.isEmpty ? "thread:\(displayChatName)" : "thread:\(resolvedThreadId)")
        let lastMsg = messages.last
        let lastId = lastMsg?.id ?? axSnapshot.contentFingerprint

        let isSelf: Bool
        if let lastMsg, !usedAXFallback {
            isSelf = ownerProfile.isSelf(senderId: lastMsg.senderId, senderName: lastMsg.senderName)
        } else {
            isSelf = detectSelfInAXTail(axSnapshot.visibleMessages)
        }

        let recentSlice = messages.suffix(2)
        let apiHasMedia = recentSlice.contains(where: { $0.isMediaOrCard })
        let shouldVisual = axSnapshot.hasRecentMediaOrCard || apiHasMedia || usedAXFallback

        let sourceDesc = sourceParts.isEmpty ? "thread-empty" : sourceParts.joined(separator: "+")
        AppLog.info("ContextProvider thread source=\(sourceDesc) threadId=\(resolvedThreadId.isEmpty ? "none" : resolvedThreadId) count=\(messages.count) isSelf=\(isSelf)")

        let ownerMentioned = detectOwnerMentioned(messages: messages, axLines: axSnapshot.visibleMessages)
        return ResolvedChatContext(
            chatId: effectiveChatId,
            chatName: displayChatName,
            messages: messages,
            lastMessageId: lastId,
            isLastMessageFromSelf: isSelf,
            shouldAttachVisualFallback: shouldVisual,
            sourceDescription: sourceDesc,
            chatType: "thread",
            isOwnerMentioned: ownerMentioned,
            threadId: resolvedThreadId.isEmpty ? nil : resolvedThreadId,
            parentChatName: parentChatName
        )
    }

    private func cancelledThreadContext(parentChatName: String) -> ResolvedChatContext {
        ResolvedChatContext(
            chatId: "",
            chatName: parentChatName.isEmpty ? "Thread" : "\(parentChatName) · 话题",
            messages: [],
            lastMessageId: "",
            isLastMessageFromSelf: false,
            shouldAttachVisualFallback: false,
            sourceDescription: "cancelled",
            chatType: "thread",
            isOwnerMentioned: false,
            threadId: nil,
            parentChatName: parentChatName
        )
    }

    /// Only for a known parent chat: without it, a match could come from another group.
    private func matchCachedThread(
        visibleLines: [String],
        parentChatId: String,
        now: TimeInterval
    ) -> CachedThreadRef? {
        guard !parentChatId.isEmpty else { return nil }
        let recent = cachedThreads.filter { now - $0.updatedAt <= 1800 && $0.parentChatId == parentChatId }
        let evidence = ThreadEvidence(
            visibleLines: visibleLines,
            names: recent.reduce(into: ownerNames) { $0.formUnion($1.senderNames) }
        )
        let ranked = recent
            .filter { evidence.confirms(bodies: $0.bodies) }
            .map { (ref: $0, score: evidence.score(bodies: $0.bodies)) }
            .sorted { $0.score > $1.score }
        // Two topics that explain the screen equally well: let the search decide.
        if ranked.count > 1, ranked[0].score == ranked[1].score { return nil }
        return ranked.first?.ref
    }

    private var ownerNames: Set<String> {
        Set([ownerProfile.selfName] + ownerProfile.selfAliases)
    }

    private func rememberCachedThread(_ ref: CachedThreadRef) {
        cachedThreads.removeAll { $0.threadId == ref.threadId }
        cachedThreads.insert(ref, at: 0)
        if cachedThreads.count > 24 {
            cachedThreads = Array(cachedThreads.prefix(24))
        }
    }

    private func detectOwnerMentioned(messages: [ChatMessage], axLines: [String]) -> Bool {
        (messages.suffix(3).map(\.text) + axLines.suffix(4)).contains(where: ownerProfile.isMentioned)
    }

    func resolveChatId(chatName: String, forceRefresh: Bool = false) async -> String? {
        if let cached = chatIdCache[chatName] {
            if !(cached.chatType == "p2p" && Self.looksLikeMultiPersonGroupName(chatName)) {
                return cached.chatId
            }
            chatIdCache.removeValue(forKey: chatName)
        }
        let now = Date().timeIntervalSince1970
        if Self.shouldSkipNegativeCachedMiss(missedAt: chatIdMissCache[chatName], now: now, forceRefresh: forceRefresh) {
            return nil
        }
        if let sqlHit = sqliteReader.lookupChat(byName: chatName) {
            chatIdCache[chatName] = sqlHit
            chatIdMissCache.removeValue(forKey: chatName)
            saveChatIdCacheToDisk()
            return sqlHit.chatId
        }

        let isMultiPerson = Self.looksLikeMultiPersonGroupName(chatName)
        let needP2PRefresh = !isMultiPerson && (p2pCache.isEmpty || (now - p2pCacheTime > 120))
        async let groupTask = try? larkCLI.searchGroupChat(query: chatName)
        async let p2pTask: [(chatId: String, name: String)]? = needP2PRefresh
            ? (try? larkCLI.listP2PChats(pageSize: 100, maxPages: 1))
            : nil

        let groupHit = await groupTask
        let refreshedP2P = await p2pTask

        var dirty = false
        if let refreshedP2P {
            p2pCache = refreshedP2P
            p2pCacheTime = Date().timeIntervalSince1970
            for item in refreshedP2P {
                let cleanName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanName.isEmpty, !item.chatId.isEmpty else { continue }
                if chatIdCache[cleanName] == nil {
                    chatIdCache[cleanName] = (item.chatId, "p2p")
                    chatIdMissCache.removeValue(forKey: cleanName)
                    dirty = true
                }
            }
        }

        if let groupHit {
            chatIdCache[chatName] = (groupHit.chatId, "group")
            chatIdMissCache.removeValue(forKey: chatName)
            saveChatIdCacheToDisk()
            return groupHit.chatId
        }

        if !isMultiPerson {
            if let p2pMatch = p2pCache.first(where: { Self.isExactP2PNameMatch(chatName: chatName, candidateName: $0.name) }) {
                chatIdCache[chatName] = (p2pMatch.chatId, "p2p")
                chatIdMissCache.removeValue(forKey: chatName)
                saveChatIdCacheToDisk()
                return p2pMatch.chatId
            }
            // Direct contact lookup fallback: resolves any chatted colleague's `p2p_chat_id` even beyond top-100 active DMs
            if let contactHit = try? await larkCLI.searchP2PChatByUserName(query: chatName) {
                chatIdCache[chatName] = (contactHit.chatId, "p2p")
                chatIdMissCache.removeValue(forKey: chatName)
                saveChatIdCacheToDisk()
                return contactHit.chatId
            }
        }

        if dirty {
            saveChatIdCacheToDisk()
        }
        chatIdMissCache[chatName] = Date().timeIntervalSince1970
        if chatIdMissCache.count > 128 {
            let expireBefore = Date().timeIntervalSince1970 - Self.chatIdMissTTLSeconds
            chatIdMissCache = chatIdMissCache.filter { $0.value >= expireBefore }
        }
        AppLog.error("ContextProvider resolveChatId miss chatNameLen=\(chatName.count) multiPerson=\(isMultiPerson)")
        return nil
    }

    /// Whether the last sender name on screen is the user's.
    private func detectSelfInAXTail(_ lines: [String]) -> Bool {
        let recent = lines.suffix(5)
        guard let own = recent.lastIndex(where: { !$0.hasPrefix("@") && ownerProfile.isSelf(senderId: "", senderName: $0) }) else {
            return false
        }
        let knownNames = cachedThreads.reduce(into: Set(p2pCache.map(\.name))) { $0.formUnion($1.senderNames) }
        return !recent[(own + 1)...].contains { AXTextCleaner.isLikelyBilingualSenderHeader($0) || knownNames.contains($0) }
    }
}
