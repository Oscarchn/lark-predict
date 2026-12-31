import Foundation

/// Outcome produced by `DraftAdoptionTracker` when observing Lark's input draft after a fill-mode pill click.
public enum DraftAdoptionTransition: Equatable, Sendable {
    case stayTracking
    case likelySent(eventId: String)
    case abandoned(eventId: String)
    case cleared
    case expired
}

/// Tracks the post-click lifecycle of a fill-mode pill adoption (`ER-2026-03`) to separate:
/// - user pasted pill -> edited/kept -> pressed Enter (`.likelySent`, handed off to normal send reconciliation), vs.
/// - user pasted pill -> draft appeared in input box -> cleared draft to empty WITHOUT pressing Enter (`.abandoned`).
/// Switching chats stops active tracking without marking abandoned because Feishu preserves unsent drafts per chat.
public struct DraftAdoptionTracker: Equatable, Sendable {
    public struct PendingAdoption: Equatable, Sendable {
        public let eventId: String
        public let chatKey: String
        public let pastedText: String
        public let pastedAt: Date
        public var sawDraftNonEmpty: Bool
        public var lastNonEmptyDraftAt: Date?
        public var enterPressedAt: Date?

        public init(
            eventId: String,
            chatKey: String,
            pastedText: String,
            pastedAt: Date,
            sawDraftNonEmpty: Bool = false,
            lastNonEmptyDraftAt: Date? = nil,
            enterPressedAt: Date? = nil
        ) {
            self.eventId = eventId
            self.chatKey = chatKey
            self.pastedText = pastedText
            self.pastedAt = pastedAt
            self.sawDraftNonEmpty = sawDraftNonEmpty
            self.lastNonEmptyDraftAt = lastNonEmptyDraftAt
            self.enterPressedAt = enterPressedAt
        }
    }

    public static let minPasteGraceSeconds: TimeInterval = 0.35
    public static let enterSendWindowSeconds: TimeInterval = 2.5
    public static let pasteAppearTimeoutSeconds: TimeInterval = 3.0
    public static let maxTrackingWindowSeconds: TimeInterval = 180.0

    public private(set) var pending: PendingAdoption?

    public init() {}

    public var activeEventId: String? { pending?.eventId }

    public mutating func beginTracking(
        eventId: String,
        chatKey: String,
        pastedText: String,
        at now: Date = Date()
    ) {
        let cleanId = eventId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanChat = chatKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = AXTextCleaner.stripInvisible(pastedText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, !cleanChat.isEmpty, !cleanText.isEmpty else {
            pending = nil
            return
        }
        pending = PendingAdoption(
            eventId: cleanId,
            chatKey: cleanChat,
            pastedText: cleanText,
            pastedAt: now
        )
    }

    public mutating func noteEnterPressed(chatKey: String = "", at now: Date = Date()) {
        guard var current = pending else { return }
        let cleanChat = chatKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanChat.isEmpty && cleanChat != current.chatKey {
            return
        }
        // An Enter from before the paste cannot have sent the pasted pill.
        guard now >= current.pastedAt else { return }
        current.enterPressedAt = now
        pending = current
    }

    public mutating func observeDraft(
        _ draftText: String,
        chatKey: String,
        at now: Date = Date()
    ) -> DraftAdoptionTransition {
        guard var current = pending else {
            return .stayTracking
        }

        let cleanChat = chatKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanChat.isEmpty && cleanChat != current.chatKey {
            pending = nil
            return .cleared
        }

        let elapsedSincePaste = now.timeIntervalSince(current.pastedAt)
        if elapsedSincePaste > Self.maxTrackingWindowSeconds {
            pending = nil
            return .expired
        }

        let cleanDraft = AXTextCleaner.stripInvisible(draftText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDraft.isEmpty {
            current.sawDraftNonEmpty = true
            current.lastNonEmptyDraftAt = now
            // If Enter was pressed earlier and the draft is STILL non-empty (e.g. Shift+Enter newline or blocked send),
            // clear stale enterPressedAt once the send window has passed.
            if let enterAt = current.enterPressedAt, now.timeIntervalSince(enterAt) > Self.enterSendWindowSeconds {
                current.enterPressedAt = nil
            }
            pending = current
            return .stayTracking
        }

        // Draft is currently empty.
        if let enterAt = current.enterPressedAt,
           now.timeIntervalSince(enterAt) <= Self.enterSendWindowSeconds {
            pending = nil
            return .likelySent(eventId: current.eventId)
        }

        if current.sawDraftNonEmpty && elapsedSincePaste >= Self.minPasteGraceSeconds {
            pending = nil
            return .abandoned(eventId: current.eventId)
        }

        if !current.sawDraftNonEmpty && elapsedSincePaste > Self.pasteAppearTimeoutSeconds {
            pending = nil
            return .expired
        }

        return .stayTracking
    }

    public mutating func reset() {
        pending = nil
    }
}

/// Short-lived (3s) guard remembering the exact draft the user just submitted via Enter in Lark.
/// When the next AX snapshot reflects that exact sentence at the bottom of the same chat,
/// the coordinator immediately recognizes `isLastMessageFromSelf` without spawning a redundant `lark-cli` fetch.
public struct RecentSelfSendGuard: Equatable, Sendable {
    public static let windowSeconds: TimeInterval = 3.0

    private struct Entry: Equatable, Sendable {
        let chatKey: String
        let normalizedText: String
        let sentAt: Date
    }

    private var lastEntry: Entry?

    public init() {}

    public mutating func noteSent(chatKey: String, draftText: String, at now: Date = Date()) {
        let cleanChat = chatKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = ReplyScopeClassifier.normalizeForSimilarity(AXTextCleaner.stripInvisible(draftText))
        guard !cleanChat.isEmpty, norm.count >= 2 else {
            lastEntry = nil
            return
        }
        lastEntry = Entry(chatKey: cleanChat, normalizedText: norm, sentAt: now)
    }

    /// Returns `true` ONLY when `visibleMessages` ends with the exact normalized sentence just sent by the user
    /// in the same chat within `windowSeconds`. Clears the guard if expired or superseded by a different message.
    public mutating func matchesJustSentTail(
        chatKey: String,
        visibleMessages: [String],
        chatName: String,
        at now: Date = Date()
    ) -> Bool {
        guard let entry = lastEntry else { return false }
        let cleanChat = chatKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanChat == entry.chatKey else {
            lastEntry = nil
            return false
        }
        let elapsed = now.timeIntervalSince(entry.sentAt)
        guard elapsed >= 0 && elapsed <= Self.windowSeconds else {
            lastEntry = nil
            return false
        }
        guard let tail = AXTextCleaner.filterRealMessageLines(visibleMessages, chatName: chatName).last else {
            return false
        }
        let tailNorm = ReplyScopeClassifier.normalizeForSimilarity(tail)
        guard !tailNorm.isEmpty else { return false }
        if tailNorm == entry.normalizedText {
            return true
        }
        // A genuinely different bubble appeared after the user's send (e.g. colleague replied quickly) -> clear immediately.
        lastEntry = nil
        return false
    }

    public mutating func reset() {
        lastEntry = nil
    }
}
