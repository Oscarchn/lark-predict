import Foundation

public extension AXChatSnapshot {
    /// Stable per-chat key; every thread of the same parent chat shares one key. Empty when the chat name is unreadable.
    var conversationKey: String {
        let name = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isThread else { return name }
        let parent = parentChatName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "thread:\(parent.isEmpty ? name : parent)"
    }

    /// Threads of one parent chat share a title, so two reads without a single common line are different threads.
    /// Returns `false` when either side has no comparable lines, because that proves nothing.
    static func threadLinesDiffer(_ previous: [String], _ current: [String]) -> Bool {
        let before = Set(previous.filter { $0.count >= 4 })
        let after = Set(current.filter { $0.count >= 4 })
        return !before.isEmpty && !after.isEmpty && before.isDisjoint(with: after)
    }
}

/// Numbers each visit to a conversation, so pills, continuations and fetched context can be tied to the visit they
/// were made for. Going A -> B -> A yields a new epoch: nothing prepared during the first visit is trusted again.
public struct ConversationTracker: Equatable, Sendable {
    public private(set) var epoch: UInt64 = 0
    private var key: String = ""
    private var threadLines: [String] = []

    public init() {}

    /// A read without a chat name says nothing about which chat is open, so it keeps the current epoch.
    public mutating func observe(_ snapshot: AXChatSnapshot) {
        guard !snapshot.chatName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let newKey = snapshot.conversationKey
        let sameThread = !snapshot.isThread
            || !AXChatSnapshot.threadLinesDiffer(threadLines, snapshot.visibleMessages)
        if newKey != key || !sameThread {
            epoch &+= 1
            key = newKey
            threadLines = []
        }
        // Compare with the latest readable lines: scrolling a long thread step by step stays in the same thread.
        if snapshot.isThread, snapshot.visibleMessages.contains(where: { $0.count >= 4 }) {
            threadLines = snapshot.visibleMessages
        }
    }

    /// Whether `snapshot` positively shows the conversation numbered `epoch`. Call after `observe(snapshot)`.
    public func confirms(_ epoch: UInt64, snapshot: AXChatSnapshot) -> Bool {
        epoch == self.epoch
            && !snapshot.chatName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && snapshot.conversationKey == key
    }
}
