import Foundation

public enum GateReason: String, Codable, Sendable {
    case messageCap, dismissedMessage, quietMode, groupMentionGate, cooldown, noReplyNeeded
}

public struct ImpressionGate {
    public struct Key: Hashable, Sendable {
        public let conversationKey: String
        public let lastIncomingMsgId: String

        public init(chatId: String, threadId: String? = nil, lastIncomingMsgId: String) {
            conversationKey = threadId ?? chatId
            self.lastIncomingMsgId = lastIncomingMsgId
        }
    }

    private struct Entry {
        var count = 0
        var dismissed = false
    }
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []

    public init() {}

    private mutating func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > 500 { entries.removeValue(forKey: order.removeFirst()) }
    }

    public mutating func rejection(_ key: Key, manual: Bool) -> GateReason? {
        guard !manual, let entry = entries[key] else { return nil }
        touch(key)
        if entry.dismissed { return .dismissedMessage }
        return entry.count >= 2 ? .messageCap : nil
    }

    public mutating func shown(_ key: Key, manual: Bool) {
        guard !manual else { return }
        entries[key, default: Entry()].count += 1
        touch(key)
    }

    public mutating func dismiss(_ key: Key) {
        entries[key, default: Entry()].dismissed = true
        touch(key)
    }
}

public struct ChatQuietTracker {
    public enum Interaction { case adopted, replied, dismissed, ignored }
    private struct State {
        var dismisses = 0
        var ignores = 0
        var until: Date?
        var pending: [String: ImpressionGate.Key] = [:]
    }
    private var chats: [String: State] = [:]

    public init() {}

    public mutating func reset(_ chatId: String) { chats[chatId] = nil }

    public mutating func shown(_ key: ImpressionGate.Key, chatId: String, chatType: String, policy: EffectiveChatPolicy) {
        guard policy.quietModeEnabled, StrategyPolicy.isGroup(chatType) else { return }
        chats[chatId, default: State()].pending[key.conversationKey] = key
    }

    public mutating func record(_ interaction: Interaction, key: ImpressionGate.Key, chatId: String,
                                policy: EffectiveChatPolicy, now: Date = Date()) {
        guard policy.quietModeEnabled, interaction != .adopted, interaction != .replied else {
            reset(chatId)
            return
        }
        guard var state = chats[chatId], state.pending[key.conversationKey] == key else { return }
        state.pending[key.conversationKey] = nil
        state.dismisses = interaction == .dismissed ? state.dismisses + 1 : 0
        state.ignores = interaction == .ignored ? state.ignores + 1 : 0
        if state.dismisses >= policy.quietAfterDismisses || state.ignores >= policy.quietAfterIgnores {
            state.until = now.addingTimeInterval(12 * 3600)
        }
        chats[chatId] = state
    }

    public mutating func isQuiet(_ key: ImpressionGate.Key, chatId: String, chatType: String,
                                 policy: EffectiveChatPolicy, mentioned: Bool, manual: Bool,
                                 capped: Bool = false, now: Date = Date()) -> Bool {
        guard policy.quietModeEnabled, StrategyPolicy.isGroup(chatType), !manual, !mentioned else {
            reset(chatId)
            return false
        }
        if let until = chats[chatId]?.until {
            if now < until { return true }
            reset(chatId)
        }
        if let previous = chats[chatId]?.pending[key.conversationKey], previous != key || capped {
            record(.ignored, key: previous, chatId: chatId, policy: policy, now: now)
        }
        return chats[chatId]?.until != nil
    }
}
