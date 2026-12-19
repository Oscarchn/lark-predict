import Foundation

public enum ReconcileMatcher {
    public static func awaitingSend(lastShownAt: Date, now: Date) -> Bool {
        // Compare in SQLite's epoch; a Date round trip can shift the 300s boundary by one ULP.
        now.timeIntervalSince1970 < lastShownAt.timeIntervalSince1970 + 300
    }

    public enum Result: Equatable {
        case matched(ChatMessage), superseded, pending, selectedUnverified, unmatched
    }

    public static func window(_ item: PendingReconciliationItem, incoming: ChatMessage?) -> ClosedRange<TimeInterval>? {
        let start = item.chosenAt.map { $0.timeIntervalSince1970 - 1 }
            ?? max(item.shownAt.timeIntervalSince1970 - 3, incoming?.createdAt ?? 0)
        let end = item.lastShownAt.timeIntervalSince1970 + 300
        return start <= end ? start...end : nil
    }

    // Include younger events from the same conversation so the 90s batch boundary cannot steal their replies.
    public static func match(events: [PendingReconciliationItem], messages: [ChatMessage], owner: OwnerProfile,
                             consumed: Set<String> = [], now: Date = Date()) -> [String: Result] {
        let replies = messages.filter {
            owner.isSelf(senderId: $0.senderId, senderName: $0.senderName)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.id.isEmpty
        }.sorted { $0.createdAt < $1.createdAt }
        // A sticker can explain an abandoned pill, but must not displace a real text reply.
        let texts = replies.filter {
            ["text", "post"].contains($0.msgType.lowercased()) && !ReplyScopeClassifier.isNonTextPlaceholder($0.text)
        }
        let candidates = texts + replies.filter { ReplyScopeClassifier.isNonTextPlaceholder($0.text) }
        let prioritized = events.sorted {
            if ($0.chosenAt != nil) != ($1.chosenAt != nil) { return $0.chosenAt != nil }
            return $0.shownAt > $1.shownAt
        }
        var results: [String: Result] = [:]
        var claimed = consumed
        for item in prioritized {
            let incoming = messages.first { $0.id == item.lastIncomingMsgId }
            if let range = window(item, incoming: incoming),
               let reply = candidates.first(where: {
                   let threadMatches: Bool
                   if let replyTid = $0.threadId, !replyTid.isEmpty {
                       threadMatches = (replyTid == item.threadId)
                           || (item.threadId == nil && incoming?.threadId == replyTid)
                   } else {
                       threadMatches = true
                   }
                   return $0.id != item.lastIncomingMsgId && range.contains($0.createdAt)
                       && item.shownAt.timeIntervalSince1970 <= $0.createdAt + 3
                       && ($0.chatId.isEmpty || $0.chatId == item.chatId)
                       && threadMatches
               }) {
                results[item.eventId] = claimed.insert(reply.id).inserted ? .matched(reply) : .superseded
            } else if item.chosenIndex != nil && !item.shiftUsed {
                results[item.eventId] = awaitingSend(lastShownAt: item.lastShownAt, now: now) ? .pending : .selectedUnverified
            } else {
                results[item.eventId] = .unmatched
            }
        }
        return results
    }
}
