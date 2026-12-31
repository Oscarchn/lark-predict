import XCTest
@testable import LarkPredictCore

final class ConversationTrackerTests: XCTestCase {
    private func snapshot(_ chat: String, draft: String = "", lines: [String] = [], thread: Bool = false,
                          parent: String = "") -> AXChatSnapshot {
        AXChatSnapshot(windowFrameCG: .zero, inputBoxFrameCG: nil, chatName: chat, draftText: draft, isInputFocused: true,
                       visibleMessages: lines, hasRecentMediaOrCard: false, contentFingerprint: "", isThread: thread,
                       parentChatName: parent)
    }

    func testEpochSurvivesTypingAndNewMessagesInTheSameChat() {
        var tracker = ConversationTracker()
        tracker.observe(snapshot("张三", lines: ["今天能合吗"]))
        let epoch = tracker.epoch
        let later = snapshot(" 张三 ", draft: "可以", lines: ["今天能合吗", "在吗在吗"])
        tracker.observe(later)
        XCTAssertTrue(tracker.confirms(epoch, snapshot: later))
    }

    func testSwitchingChatInvalidatesTheOldEpochEvenAfterComingBack() {
        var tracker = ConversationTracker()
        tracker.observe(snapshot("张三"))
        let epoch = tracker.epoch
        let other = snapshot("李四", draft: "没发完的草稿")
        tracker.observe(other)
        XCTAssertFalse(tracker.confirms(epoch, snapshot: other))
        let back = snapshot("张三")
        tracker.observe(back)
        XCTAssertFalse(tracker.confirms(epoch, snapshot: back))
    }

    func testUnreadableChatNameKeepsTheEpochButConfirmsNothing() {
        var tracker = ConversationTracker()
        let chat = snapshot("张三")
        tracker.observe(chat)
        let epoch = tracker.epoch
        let unreadable = snapshot("  ")
        tracker.observe(unreadable)
        XCTAssertFalse(tracker.confirms(epoch, snapshot: unreadable))
        tracker.observe(chat)
        XCTAssertTrue(tracker.confirms(epoch, snapshot: chat))
    }

    func testThreadsOfOneGroupAreToldApartByTheirLines() {
        var tracker = ConversationTracker()
        func thread(_ lines: [String]) -> AXChatSnapshot { snapshot("话题", lines: lines, thread: true, parent: "项目群") }

        tracker.observe(snapshot("项目群", lines: ["第一条消息"]))
        let group = tracker.epoch
        tracker.observe(thread(["第一条消息", "第二条消息"]))
        let first = tracker.epoch
        XCTAssertNotEqual(first, group)

        tracker.observe(thread(["第二条消息", "第三条消息"]))
        tracker.observe(thread(["第三条消息", "第四条消息"]))
        XCTAssertEqual(tracker.epoch, first, "scrolling must not look like another thread")

        tracker.observe(thread([]))
        XCTAssertEqual(tracker.epoch, first)
        tracker.observe(thread(["完全不同的话题"]))
        XCTAssertNotEqual(tracker.epoch, first)
    }
}
