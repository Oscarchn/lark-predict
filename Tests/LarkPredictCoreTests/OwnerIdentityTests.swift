import XCTest
@testable import LarkPredictCore

final class OwnerIdentityTests: XCTestCase {
    func testIdsDecideWhenBothSidesHaveOne() {
        let owner = OwnerProfile(selfId: "ou_me", selfName: "Alex Lin", selfAliases: ["Alex"])
        XCTAssertFalse(owner.isSelf(senderId: "ou_other", senderName: "Alex Lin"))
        XCTAssertFalse(owner.isSelf(senderId: "ou_other", senderName: "Alexandra Wu"))
        XCTAssertTrue(owner.isSelf(senderId: "ou_me", senderName: "改名了"))
    }

    func testOnlyWholeNamesMatchWithoutAnId() {
        let owner = OwnerProfile(selfId: "ou_me", selfName: "Alex Lin (林明)", selfAliases: ["Alex", "小明"])
        for name in ["Alex Lin (林明)", "alex lin（林明）", "Alex Lin", "林明", "小明", " Alex "] {
            XCTAssertTrue(owner.isSelf(senderId: "", senderName: name), name)
        }
        for name in ["Alexandra Wu", "Alex Wong", "Alex (王强)", "林明亮", "小明明", "Alex Lin, Bob Wu", "Sam Lin (林明)", ""] {
            XCTAssertFalse(owner.isSelf(senderId: "", senderName: name), name)
        }
        XCTAssertFalse(OwnerProfile().isSelf(senderId: "ou_x", senderName: "Alex"))
        XCTAssertTrue(OwnerProfile(selfName: "Chen, Alex").isSelf(senderId: "", senderName: "Chen, Alex"))
    }

    func testOnlyWholeNamesAreMentions() {
        let owner = OwnerProfile(selfId: "ou_me", selfName: "陈明", selfAliases: ["Alex"])
        for text in ["@陈明 看下", "麻烦 @alex", "@Alex, 看下", "@陈明", "@所有人 开会", "@All 开会", "@陈明亮 和 @陈明 看下"] {
            XCTAssertTrue(owner.isMentioned(in: text), text)
        }
        for text in ["@陈明亮 看下", "@Alexandra 看下", "@Allen 看下", "陈明 看下", "随便聊聊"] {
            XCTAssertFalse(owner.isMentioned(in: text), text)
        }
    }
}
