import Foundation

/// Thread-safe in-memory LRU cache keyed by `(chatId, lastMessageId, model)` with TTL expiration.
public final class PredictionCache: @unchecked Sendable {
    public struct CacheKey: Hashable, Sendable {
        public let chatId: String
        public let lastMessageId: String
        public let model: String

        public init(chatId: String, lastMessageId: String, model: String) {
            self.chatId = chatId
            self.lastMessageId = lastMessageId
            self.model = model
        }
    }

    public struct FingerprintKey: Hashable, Sendable {
        public let chatName: String
        public let contentFingerprint: String
        public let model: String

        public init(chatName: String, contentFingerprint: String, model: String) {
            self.chatName = chatName
            self.contentFingerprint = contentFingerprint
            self.model = model
        }
    }

    public struct Entry: Equatable, Sendable {
        public let suggestions: [ReplySuggestion]
        public let reactions: [ReactionSuggestion]
        public let usedVisualContext: Bool
        public let ask: String?
        public let storedAt: Date
    }

    public struct FingerprintEntry: Equatable, Sendable {
        public let suggestions: [ReplySuggestion]
        public let reactions: [ReactionSuggestion]
        public let usedVisualContext: Bool
        public let ask: String?
        public let chatId: String
        public let chatType: String
        public let isOwnerMentioned: Bool
        public let lastMessageId: String
        public let threadId: String?
        public let parentChatName: String
        public let storedAt: Date
    }

    private let capacity: Int
    private let ttlSeconds: TimeInterval
    private let lock = NSLock()
    private var entries: [CacheKey: Entry] = [:]
    private var accessOrder: [CacheKey] = []
    private var fingerprintEntries: [FingerprintKey: FingerprintEntry] = [:]
    private var fingerprintAccessOrder: [FingerprintKey] = []

    public init(capacity: Int = 64, ttlSeconds: TimeInterval = 1800) {
        self.capacity = max(1, capacity)
        self.ttlSeconds = ttlSeconds
    }

    public static func isUsableFingerprint(_ fingerprint: String) -> Bool {
        guard let hashIdx = fingerprint.firstIndex(of: "#") else { return false }
        let chatName = String(fingerprint[..<hashIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = fingerprint[fingerprint.index(after: hashIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return false }
        let segments = tail.split(separator: "|", omittingEmptySubsequences: true).map(String.init)
        return !AXTextCleaner.filterRealMessageLines(segments, chatName: chatName).isEmpty
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func get(_ key: CacheKey, now: Date = Date()) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        if now.timeIntervalSince(entry.storedAt) > ttlSeconds {
            entries.removeValue(forKey: key)
            accessOrder.removeAll { $0 == key }
            return nil
        }
        touchLocked(key)
        return entry
    }

    public func set(
        _ key: CacheKey,
        suggestions: [ReplySuggestion],
        reactions: [ReactionSuggestion] = [],
        usedVisualContext: Bool,
        ask: String? = nil,
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = Entry(suggestions: suggestions, reactions: reactions, usedVisualContext: usedVisualContext, ask: ask, storedAt: now)
        touchLocked(key)
        while accessOrder.count > capacity {
            let evicted = accessOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    public func getByFingerprint(_ key: FingerprintKey, now: Date = Date()) -> FingerprintEntry? {
        guard Self.isUsableFingerprint(key.contentFingerprint) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = fingerprintEntries[key] else { return nil }
        if now.timeIntervalSince(entry.storedAt) > ttlSeconds {
            fingerprintEntries.removeValue(forKey: key)
            fingerprintAccessOrder.removeAll { $0 == key }
            return nil
        }
        touchFingerprintLocked(key)
        return entry
    }

    public func setByFingerprint(
        _ key: FingerprintKey,
        suggestions: [ReplySuggestion],
        reactions: [ReactionSuggestion] = [],
        usedVisualContext: Bool,
        ask: String? = nil,
        chatId: String,
        chatType: String,
        lastMessageId: String,
        isOwnerMentioned: Bool = false,
        threadId: String? = nil,
        parentChatName: String = "",
        now: Date = Date()
    ) {
        guard Self.isUsableFingerprint(key.contentFingerprint), !suggestions.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        fingerprintEntries[key] = FingerprintEntry(
            suggestions: suggestions,
            reactions: reactions,
            usedVisualContext: usedVisualContext,
            ask: ask,
            chatId: chatId,
            chatType: chatType,
            isOwnerMentioned: isOwnerMentioned,
            lastMessageId: lastMessageId,
            threadId: threadId,
            parentChatName: parentChatName,
            storedAt: now
        )
        touchFingerprintLocked(key)
        while fingerprintAccessOrder.count > capacity {
            let evicted = fingerprintAccessOrder.removeFirst()
            fingerprintEntries.removeValue(forKey: evicted)
        }
    }

    public func remove(_ key: CacheKey) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: key)
        accessOrder.removeAll { $0 == key }
    }

    /// Updates reactions on an existing cache entry when the decoupled reaction track finishes after text.
    public func updateReactions(_ key: CacheKey, reactions: [ReactionSuggestion]) {
        lock.lock()
        defer { lock.unlock() }
        guard let existing = entries[key] else { return }
        entries[key] = Entry(
            suggestions: existing.suggestions,
            reactions: reactions,
            usedVisualContext: existing.usedVisualContext,
            ask: existing.ask,
            storedAt: existing.storedAt
        )
    }

    /// Updates reactions on an existing SWR fingerprint entry when the decoupled reaction track finishes after text.
    public func updateFingerprintReactions(_ key: FingerprintKey, reactions: [ReactionSuggestion]) {
        lock.lock()
        defer { lock.unlock() }
        guard let existing = fingerprintEntries[key] else { return }
        fingerprintEntries[key] = FingerprintEntry(
            suggestions: existing.suggestions,
            reactions: reactions,
            usedVisualContext: existing.usedVisualContext,
            ask: existing.ask,
            chatId: existing.chatId,
            chatType: existing.chatType,
            isOwnerMentioned: existing.isOwnerMentioned,
            lastMessageId: existing.lastMessageId,
            threadId: existing.threadId,
            parentChatName: existing.parentChatName,
            storedAt: existing.storedAt
        )
    }

    public func removeByFingerprint(_ key: FingerprintKey) {
        lock.lock()
        defer { lock.unlock() }
        fingerprintEntries.removeValue(forKey: key)
        fingerprintAccessOrder.removeAll { $0 == key }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        accessOrder.removeAll()
        fingerprintEntries.removeAll()
        fingerprintAccessOrder.removeAll()
    }

    private func touchLocked(_ key: CacheKey) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private func touchFingerprintLocked(_ key: FingerprintKey) {
        fingerprintAccessOrder.removeAll { $0 == key }
        fingerprintAccessOrder.append(key)
    }
}
