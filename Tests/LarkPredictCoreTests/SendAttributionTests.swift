import XCTest
@testable import LarkPredictCore

final class SendAttributionTests: XCTestCase {
    // MARK: - DraftAdoptionTracker

    func testEnterKeyTimeSeenBeforeTheEmptyDraftCountsAsSent() {
        let pasted = Date(timeIntervalSince1970: 1_800_000_000)
        func tracker() -> DraftAdoptionTracker {
            var t = DraftAdoptionTracker()
            t.beginTracking(eventId: "e", chatKey: "张三", pastedText: "好的", at: pasted)
            _ = t.observeDraft("好的", chatKey: "张三", at: pasted.addingTimeInterval(0.2))
            return t
        }

        var sent = tracker()
        sent.noteEnterPressed(chatKey: "张三", at: pasted.addingTimeInterval(1))
        XCTAssertEqual(sent.observeDraft("", chatKey: "张三", at: pasted.addingTimeInterval(1.05)), .likelySent(eventId: "e"))

        var stale = tracker()
        stale.noteEnterPressed(chatKey: "张三", at: pasted.addingTimeInterval(-1))
        XCTAssertEqual(stale.observeDraft("", chatKey: "张三", at: pasted.addingTimeInterval(1)), .abandoned(eventId: "e"))
    }

    // MARK: - ReconcileMatcher with lark-cli's minute precision

    private let owner = OwnerProfile(selfId: "ou_me", selfName: "Alex")
    private let minute: TimeInterval = 1_798_700_400

    private func message(_ id: String, mine: Bool, _ text: String, at time: TimeInterval) -> ChatMessage {
        ChatMessage(id: id, chatId: "oc_1", senderId: mine ? "ou_me" : "ou_b", senderName: "", senderType: "user",
                    msgType: "text", text: text, createdAt: time)
    }

    private func event(_ id: String = "e", incoming: String = "in", shown: TimeInterval, chosen: TimeInterval? = nil,
                       text: String = "收到，我看下") -> PendingReconciliationItem {
        PendingReconciliationItem(
            eventId: id, shownAt: Date(timeIntervalSince1970: shown), chatId: "oc_1", chatName: "c", chatType: "p2p",
            lastIncomingMsgId: incoming, incomingSnippet: "", chosenIndex: chosen == nil ? nil : 0,
            chosenText: chosen == nil ? nil : text, shiftUsed: false, explicitDismissed: false, pills: [text],
            shownReactions: [], chosenReactionEmoji: nil, reactionUndone: false,
            chosenAt: chosen.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func match(_ events: [PendingReconciliationItem], _ messages: [ChatMessage]) -> [String: ReconcileMatcher.Result] {
        ReconcileMatcher.match(events: events, messages: messages, owner: owner, now: Date(timeIntervalSince1970: minute + 900))
    }

    func testReplyInTheSameMinuteAsTheClickIsMatched() {
        let incoming = message("in", mine: false, "看下这个", at: minute)
        let reply = message("r", mine: true, "收到，我看下", at: minute)
        XCTAssertEqual(match([event(shown: minute + 9, chosen: minute + 12)], [incoming, reply])["e"], .matched(reply))
        XCTAssertEqual(match([event(shown: minute + 40)], [incoming, reply])["e"], .matched(reply))
    }

    func testReplyFromBeforeTheIncomingMessageIsNotMatched() {
        let earlier = message("r", mine: true, "上一句的回复", at: minute)
        let incoming = message("in", mine: false, "看下这个", at: minute)
        XCTAssertEqual(match([event(shown: minute + 9, chosen: minute + 12)], [earlier, incoming])["e"], .selectedUnverified)
        // Without the incoming message there is no order to rely on.
        XCTAssertEqual(match([event(shown: minute + 9)], [earlier])["e"], .unmatched)
    }

    func testTwoRoundsWithinOneMinuteKeepTheirOwnReplies() {
        let messages = [
            message("in1", mine: false, "第一问", at: minute), message("r1", mine: true, "第一答", at: minute),
            message("in2", mine: false, "第二问", at: minute), message("r2", mine: true, "第二答", at: minute),
        ]
        let result = match([
            event("e1", incoming: "in1", shown: minute + 8, chosen: minute + 10, text: "第一答"),
            event("e2", incoming: "in2", shown: minute + 30, chosen: minute + 33, text: "第二答"),
        ], messages)
        XCTAssertEqual(result["e1"], .matched(messages[1]))
        XCTAssertEqual(result["e2"], .matched(messages[3]))
    }

    func testClickedTextDecidesBetweenRepliesInTheSameMinute() {
        let messages = [
            message("in", mine: false, "看下这个", at: minute), message("r1", mine: true, "稍等", at: minute),
            message("r2", mine: true, "收到，我看下", at: minute),
        ]
        XCTAssertEqual(match([event(shown: minute + 30, chosen: minute + 33)], messages)["e"], .matched(messages[2]))
    }

    func testMinutePrecisionDoesNotReachPastTheFiveMinuteWindow() {
        let incoming = message("in", mine: false, "看下这个", at: minute)
        let late = message("r", mine: true, "收到，我看下", at: minute + 360)
        XCTAssertEqual(match([event(shown: minute + 9)], [incoming, late])["e"], .unmatched)
    }
}
