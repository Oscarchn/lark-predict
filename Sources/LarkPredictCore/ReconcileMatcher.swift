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

    /// `lark-cli` prints `create_time` as `yyyy-MM-dd HH:mm`, so a minute-aligned timestamp only says
    /// "some time within this minute".
    static func latestPossibleTime(_ createdAt: TimeInterval) -> TimeInterval {
        createdAt > 0 && createdAt.truncatingRemainder(dividingBy: 60) == 0 ? createdAt + 59.999 : createdAt
    }

    // Include younger events from the same conversation so the 90s batch boundary cannot steal their replies.
    public static func match(events: [PendingReconciliationItem], messages: [ChatMessage], owner: OwnerProfile,
                             consumed: Set<String> = [], now: Date = Date()) -> [String: Result] {
        // Messages within one minute can share a timestamp, so ties keep the chronological order they were fetched in.
        let ordered = messages.enumerated().sorted {
            ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset)
        }.map(\.element)
        let position = Dictionary(ordered.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let replies = ordered.filter {
            owner.isSelf(senderId: $0.senderId, senderName: $0.senderName)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.id.isEmpty
        }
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
            let incomingPosition = position[item.lastIncomingMsgId]
            let range = window(item, incoming: incoming)
            let eligible = candidates.filter { reply in
                guard let range, reply.id != item.lastIncomingMsgId else { return false }
                let threadMatches: Bool
                if let replyTid = reply.threadId, !replyTid.isEmpty {
                    threadMatches = (replyTid == item.threadId)
                        || (item.threadId == nil && incoming?.threadId == replyTid)
                } else {
                    threadMatches = true
                }
                // Widen a minute-precision time only when the fetched order proves the reply came after the incoming message.
                let followsIncoming = incomingPosition.map { (position[reply.id] ?? -1) > $0 } ?? false
                let latest = followsIncoming ? latestPossibleTime(reply.createdAt) : reply.createdAt
                return latest >= range.lowerBound && reply.createdAt <= range.upperBound
                    && item.shownAt.timeIntervalSince1970 <= latest + 3
                    && (reply.chatId.isEmpty || reply.chatId == item.chatId)
                    && threadMatches
            }
            if let range, let first = eligible.first {
                // Several replies in the minute of the click: only the text can tell which one was the pill.
                let sameMinute = first.createdAt < range.lowerBound ? eligible.filter { $0.createdAt == first.createdAt } : []
                let reply = sameMinute.first { $0.text == item.chosenText } ?? first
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
