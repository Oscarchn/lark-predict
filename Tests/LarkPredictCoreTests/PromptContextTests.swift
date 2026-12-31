import XCTest
@testable import LarkPredictCore

final class PromptContextTests: XCTestCase {
    private let owner = OwnerProfile(selfId: "ou_me", selfName: "陈一")
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    /// 2026-12-31 (Thursday) 22:05 in Shanghai.
    private let now = Date(timeIntervalSince1970: 1_798_725_900)

    private func message(_ id: String, _ sender: String, _ name: String, _ text: String, secondsAgo: TimeInterval = 60) -> ChatMessage {
        ChatMessage(id: id, chatId: "oc_1", senderId: sender, senderName: name, senderType: "user", msgType: "text",
                    text: text, createdAt: now.timeIntervalSince1970 - secondsAgo)
    }

    private func replyPrompt(_ messages: [ChatMessage]) -> String {
        PromptBuilder.buildReplyUserPrompt(chatName: "评审群", messages: messages, axVisibleFallback: [],
                                           hasVisualAttachment: false, owner: owner, now: now, timeZone: shanghai)
    }

    func testReplyPromptSaysWhatDayItIsAndWhenEachMessageWasSent() {
        let prompt = replyPrompt([
            message("om_1", "ou_bob", "李雷", "周五前给我", secondsAgo: 86_400),
            message("om_2", "ou_bob", "李雷", "进度怎么样", secondsAgo: 300),
        ])
        XCTAssertTrue(prompt.contains("现在是 2026年12月31日 星期四 22:05。"), prompt)
        XCTAssertTrue(prompt.contains("[李雷 12月30日 22:05]: 周五前给我"), prompt)
        XCTAssertTrue(prompt.contains("[李雷 22:00]: 进度怎么样"), prompt)
    }

    func testScreenLinesGetNoInventedTime() {
        let prompt = replyPrompt([message("ax-line-0", "", "", "屏幕上读到的一句")])
        XCTAssertTrue(prompt.contains("[成员]: 屏幕上读到的一句"), prompt)
    }

    func testOwnMessagesAreMarkedInEveryPrompt() throws {
        let messages = [message("om_1", "ou_me", "陈一", "我来改"), message("om_2", "ou_bob", "李雷", "改好了吗")]
        let continuation = PromptBuilder.buildContinuationUserPrompt(
            chatName: "评审群", messages: messages, draftText: "还没", owner: owner, now: now, timeZone: shanghai)
        let reaction = PromptBuilder.buildReactionUserPrompt(
            chatName: "评审群", messages: messages, axVisibleFallback: [], owner: owner, now: now, timeZone: shanghai)
        let decision = try GeminiClient.buildReactionDecisionRequestBody(
            owner: owner, chatName: "评审群", chatType: "group", messages: messages, axVisibleFallback: [], policy: EffectiveChatPolicy())
        for prompt in [replyPrompt(messages), continuation, reaction, String(decoding: decision, as: UTF8.self)] {
            XCTAssertTrue(prompt.contains("[我 "), prompt)
            XCTAssertFalse(prompt.contains("[陈一"), prompt)
            XCTAssertTrue(prompt.contains("[李雷 "), prompt)
        }
    }

    func testLongMessageKeepsTheQuestionAtItsEnd() {
        let long = "背景开头" + String(repeating: "铺垫", count: 900) + "所以你周三前能确认预算吗"
        for messages in [
            [message("om_1", "ou_bob", "李雷", long)],
            [message("om_1", "ou_bob", "李雷", long), message("om_2", "ou_bob", "李雷", "急"), message("om_3", "ou_bob", "李雷", "在吗"),
             message("om_4", "ou_me", "陈一", "在")],
        ] {
            let prompt = replyPrompt(messages)
            XCTAssertTrue(prompt.contains("背景开头"))
            XCTAssertTrue(prompt.contains("所以你周三前能确认预算吗"))
            XCTAssertLessThan(prompt.count, 2_000)
        }
    }
}
