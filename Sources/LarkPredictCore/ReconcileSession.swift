import Foundation

public extension PendingReconciliationItem {
    /// Events with the same key are checked against the same message list.
    var conversationKey: String { "\(chatId)|\(threadId ?? "")" }
}

/// Decides when an event that could not be checked is tried again, and when to stop trying.
public struct ReconcileRetryPolicy: Sendable {
    /// Long enough to survive a weekend offline.
    public static let giveUpAfter: TimeInterval = 72 * 3600
    static let firstDelay: TimeInterval = 60
    static let maxDelay: TimeInterval = 1800

    private var failures: [String: (count: Int, retryAt: Date)] = [:]

    public init() {}

    /// The oldest events that are ready to check. Failed ones step aside so they cannot block newer events.
    public func due(_ pending: [PendingReconciliationItem], now: Date, limit: Int = 15) -> [PendingReconciliationItem] {
        Array(pending.lazy.filter { item in
            now.timeIntervalSince(item.lastShownAt) >= 90
                && ![item.conversationKey, item.eventId].contains { now < (failures[$0]?.retryAt ?? .distantPast) }
        }.prefix(limit))
    }

    /// `key` is a conversation key or an event id. Several events failing for one reason in one pass count once.
    public mutating func noteFailure(_ key: String, now: Date) {
        let previous = failures[key]
        if let previous, now < previous.retryAt { return }
        let count = (previous?.count ?? 0) + 1
        let delay = min(Self.maxDelay, Self.firstDelay * pow(2, Double(min(count, 10) - 1)))
        failures[key] = (count, now.addingTimeInterval(delay))
    }

    public mutating func noteChecked(_ item: PendingReconciliationItem) {
        failures[item.conversationKey] = nil
        failures[item.eventId] = nil
    }

    public static func shouldGiveUp(_ item: PendingReconciliationItem, now: Date) -> Bool {
        now.timeIntervalSince(item.lastShownAt) >= giveUpAfter
    }
}

/// One pass over pending events. Every read either succeeds or makes the event `.unknown`;
/// a failed read never looks like "the user did not reply".
public actor ReconcileSession {
    public enum Verdict: Equatable, Sendable {
        case settled(reply: ChatMessage?, incoming: ChatMessage?, reactions: [String])
        case superseded
        /// A clicked pill may still be sent.
        case waiting
        /// Could not be checked. `retryKey` is what to back off from; `nil` when no event can be checked right now.
        case unknown(retryKey: String?)
    }

    private struct Unknown: Error { let retryKey: String }

    private let provider: ContextProvider
    private let owner: OwnerProfile
    private let pending: [PendingReconciliationItem]
    private let now: Date
    private var consumed: Set<String>
    private var pages: [String: ChatMessagePage?] = [:]
    private var chatIds: [String: String?] = [:]
    private var matches: [String: ReconcileMatcher.Result] = [:]
    private var reactions: [String: [MessageReactionRecord]?] = [:]

    public init(provider: ContextProvider, owner: OwnerProfile, pending: [PendingReconciliationItem],
                consumed: Set<String>, now: Date = Date()) {
        self.provider = provider
        self.owner = owner
        self.pending = pending
        self.consumed = consumed
        self.now = now
    }

    public func check(_ original: PendingReconciliationItem) async -> Verdict {
        guard owner.isIdentified else { return .unknown(retryKey: nil) }
        do {
            return try await verdict(for: original)
        } catch {
            return .unknown(retryKey: (error as? Unknown)?.retryKey ?? original.conversationKey)
        }
    }

    private func verdict(for original: PendingReconciliationItem) async throws -> Verdict {
        // Main-chat lists contain only the first message of a topic, so a topic without an id cannot be checked.
        if original.chatType == "thread", original.threadId == nil { throw Unknown(retryKey: original.conversationKey) }

        let chatId = try await resolvedChatId(for: original)
        let page = try await page(chatId: chatId, threadId: original.threadId, retryKey: original.conversationKey)
        // The chat id of a topic can be missing while its thread id is known.
        let effectiveChatId = Self.isRealChatId(chatId) ? chatId : (page.messages.last?.chatId ?? chatId)
        let item = original.inChat(effectiveChatId)
        let conversation = pending.filter { $0.conversationKey == original.conversationKey }.map { $0.inChat(effectiveChatId) }

        let messages: [ChatMessage]
        var result: ReconcileMatcher.Result?
        if page.reaches(item) {
            messages = page.messages
            if matches[item.eventId] == nil {
                let found = match(conversation.filter(page.reaches), messages)
                matches.merge(found) { _, new in new }
                for case .matched(let reply) in found.values { consumed.insert(reply.id) }
            }
            result = matches[item.eventId]
        } else {
            guard item.threadId == nil else { throw Unknown(retryKey: item.eventId) }
            // Newer messages pushed this event off the latest page: read the page that ends with its reply window.
            let end = item.lastShownAt.addingTimeInterval(360)
            guard let older = try? await provider.fetchRecentMessagesDirect(chatId: chatId, limit: 50, before: end) else {
                throw Unknown(retryKey: original.conversationKey)
            }
            messages = older.messages
            result = match(conversation.filter { $0.eventId == item.eventId || older.reaches($0) }, messages)[item.eventId]
            if case .matched(let reply) = result {
                consumed.insert(reply.id)
            } else if !older.reaches(item) {
                throw Unknown(retryKey: item.eventId)
            }
        }

        let incoming = messages.first { $0.id == item.lastIncomingMsgId }
        if let reply = try await replyInsideSpawnedThread(item, incoming: incoming, current: result) {
            result = .matched(reply)
        }

        let reply: ChatMessage?
        switch result {
        case .matched(let message): reply = message
        case .superseded: return .superseded
        case .pending, nil: return .waiting
        case .selectedUnverified, .unmatched: reply = nil
        }
        return .settled(reply: reply, incoming: incoming, reactions: try await ownReactions(item, incoming: incoming, reply: reply))
    }

    private func match(_ events: [PendingReconciliationItem], _ messages: [ChatMessage]) -> [String: ReconcileMatcher.Result] {
        ReconcileMatcher.match(events: events, messages: messages, owner: owner, consumed: consumed, now: now)
    }

    /// The user may have answered with "Reply in Thread" instead of in the main chat.
    private func replyInsideSpawnedThread(_ item: PendingReconciliationItem, incoming: ChatMessage?,
                                          current: ReconcileMatcher.Result?) async throws -> ChatMessage? {
        switch current {
        case .matched, .superseded: return nil
        case .pending, .selectedUnverified, .unmatched, nil: break
        }
        guard item.threadId == nil, let incoming,
              let threadId = incoming.threadId?.trimmingCharacters(in: .whitespacesAndNewlines),
              threadId.hasPrefix("omt_") || threadId.hasPrefix("om_") else { return nil }

        let page = try await page(chatId: item.chatId, threadId: threadId, retryKey: item.eventId)
        var messages = page.messages
        if !messages.contains(where: { $0.id == incoming.id }) { messages.insert(incoming, at: 0) }
        if case .matched(let reply) = match([item], messages)[item.eventId] {
            consumed.insert(reply.id)
            return reply
        }
        guard page.reaches(item) else { throw Unknown(retryKey: item.eventId) }
        return nil
    }

    private func ownReactions(_ item: PendingReconciliationItem, incoming: ChatMessage?, reply: ChatMessage?) async throws -> [String] {
        guard item.lastIncomingMsgId.hasPrefix("om_") else { return [] }
        let known: [MessageReactionRecord]?
        if let cached = reactions[item.lastIncomingMsgId] {
            known = cached
        } else {
            known = try? await provider.fetchMessageReactionsDirect(messageId: item.lastIncomingMsgId)
            reactions[item.lastIncomingMsgId] = .some(known)
        }
        // Someone reacted, but without the user's id there is no telling who.
        let selfId = owner.selfId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let records = known, !selfId.isEmpty || records.isEmpty else {
            // A reply or a click already decides the outcome; only "no reply" depends on the reactions.
            let decidedWithoutReactions = reply != nil || item.chosenIndex != nil || item.shiftUsed
                || (item.chosenReactionEmoji != nil && !item.reactionUndone)
            if decidedWithoutReactions { return [] }
            throw Unknown(retryKey: item.eventId)
        }
        let window = ReconcileMatcher.window(item, incoming: incoming)
        return records.filter { record in
            record.operatorId == selfId
                && (record.actionTime == 0 || (window.map { record.actionTime >= $0.lowerBound - 2 && record.actionTime <= $0.upperBound } ?? false))
        }.compactMap { ReplyScopeClassifier.normalizeObservedReaction($0.emojiType) }
    }

    private func resolvedChatId(for item: PendingReconciliationItem) async throws -> String {
        if item.threadId != nil || Self.isRealChatId(item.chatId) { return item.chatId }
        let id: String?
        if let cached = chatIds[item.chatId] {
            id = cached
        } else {
            id = await provider.resolveChatId(chatName: item.chatName)
            chatIds[item.chatId] = .some(id)
        }
        guard let id else { throw Unknown(retryKey: item.conversationKey) }
        return id
    }

    private func page(chatId: String, threadId: String?, retryKey: String) async throws -> ChatMessagePage {
        let key = "\(chatId)|\(threadId ?? "")"
        let page: ChatMessagePage?
        if let cached = pages[key] {
            page = cached
        } else {
            page = try? await provider.fetchRecentMessagesDirect(chatId: chatId, threadId: threadId, limit: 50)
            pages[key] = .some(page)
        }
        guard let page else { throw Unknown(retryKey: retryKey) }
        return page
    }

    static func isRealChatId(_ id: String) -> Bool {
        !id.isEmpty && !["ax:", "name:", "thread:"].contains { id.hasPrefix($0) }
    }
}

private extension ChatMessagePage {
    /// Whether the page goes back far enough to hold every reply to this event.
    func reaches(_ item: PendingReconciliationItem) -> Bool {
        !hasMore
            || messages.contains { $0.id == item.lastIncomingMsgId }
            || messages.contains { $0.createdAt > 0 && $0.createdAt <= item.shownAt.timeIntervalSince1970 - 60 }
    }
}
