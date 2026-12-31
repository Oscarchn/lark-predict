import XCTest
@testable import LarkPredictCore

final class ReplyNeedTests: XCTestCase {
    private let owner = OwnerProfile(selfId: "ou_me", selfName: "陈一")

    private func message(_ sender: String, _ text: String, id: String = "om_1", media: Bool = false) -> ChatMessage {
        ChatMessage(id: id, chatId: "oc_1", senderId: sender, senderName: sender == "ou_me" ? "陈一" : "李雷",
                    senderType: "user", msgType: "text", text: text, createdAt: 1, isMediaOrCard: media)
    }

    func testClosersAreRecognized() {
        for text in ["好的", "好的，谢谢", "好的谢谢！", "收到，谢谢老师～", "嗯嗯", "好好好", "OK", "ok 谢谢", "辛苦啦 👍", "明白了", "thanks!", "Got it, thank you", "收到[赞]", "👌好的"] {
            XCTAssertTrue(NoReplyNeeded.isCloser(text), text)
        }
    }

    func testAnythingThatMayNeedAnAnswerIsNotACloser() {
        for text in ["好的？", "好的，周四给你", "行，那你改一下", "收到，3点见", "可以吗", "谢谢，明天再说", "好的 @陈一", "okr", "sureness", "👍", "！", "", "好的那我先走了哈你记得发我"] {
            XCTAssertFalse(NoReplyNeeded.isCloser(text), text)
        }
    }

    func testCloserAfterTheOwnersStatementNeedsNoReply() {
        XCTAssertTrue(NoReplyNeeded.applies(to: [message("ou_bob", "发我一下"), message("ou_me", "发你了"), message("ou_bob", "好的"), message("ou_bob", "谢谢")], owner: owner))
    }

    func testCloserStillNeedsAReplyWhenSomethingIsOpen() {
        let open: [[ChatMessage]] = [
            [message("ou_me", "发你了"), message("ou_bob", "合同呢？"), message("ou_bob", "谢谢")],
            [message("ou_me", "要我现在发你吗"), message("ou_bob", "好的，谢谢")],
            [message("ou_me", "发你了"), message("ou_bob", "[图片]", media: true), message("ou_bob", "谢谢")],
            [message("ou_bob", "好的"), message("ou_bob", "谢谢")],
            [message("ou_bob", "谢谢"), message("ou_me", "好的")],
            [],
        ]
        for messages in open {
            XCTAssertFalse(NoReplyNeeded.applies(to: messages, owner: owner), "\(messages.map(\.text))")
        }
    }
}
