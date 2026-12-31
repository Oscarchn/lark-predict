import XCTest
@testable import LarkPredictCore

final class OwnerIdentityTests: XCTestCase {
    private var cli: FakeLarkCLI!

    override func setUpWithError() throws { cli = try FakeLarkCLI(self) }

    private func status(id: String = "ou_me", name: String = "陈明", state: String = "ready") -> String {
        "*\"auth status\"*) echo '{\"identities\":{\"bot\":{\"openId\":\"ou_bot\"},\"user\":{\"status\":\"\(state)\",\"available\":\(state == "ready"),"
            + "\"userName\":\"\(name)\",\"openId\":\"\(id)\"}},\"identity\":\"user\"}' ;;"
    }

    private var statusCalls: Int { cli.calls.filter { $0.contains("auth status") }.count }

    // MARK: Detection

    func testDetectsTheOwnerFromTheLoggedInAccount() async throws {
        try cli.respond(status())
        let owner = await (try cli.provider()).identifiedOwnerProfile()
        XCTAssertEqual(owner.selfId, "ou_me")
        XCTAssertEqual(owner.selfName, "陈明")
        XCTAssertFalse(cli.calls.contains { $0.contains("--verify") }, "must also work offline")
    }

    func testDetectionMakesTheUsersOwnLastMessageRecognisable() async throws {
        try cli.respond("""
        \(status())
        *chat-messages-list*) \(FakeLarkCLI.messages([FakeLarkCLI.message("om_1", chat: "oc_g", "我来改", senderId: "ou_me", senderName: "陈明")])) ;;
        """)
        let provider = try cli.provider(chatIds: ["项目群": "oc_g"])
        _ = await provider.identifiedOwnerProfile()
        let context = await provider.resolveContext(axSnapshot: FakeLarkCLI.snapshot("项目群", ["我来改"]))
        XCTAssertTrue(context.isLastMessageFromSelf)
    }

    func testPredictionsStartDetectionWithoutWaitingForIt() async throws {
        try cli.respond("*\"auth status\"*) sleep 2; \(status().replacingOccurrences(of: "*\"auth status\"*) ", with: ""))")
        let provider = try cli.provider(chatIds: ["项目群": "oc_g"])
        let start = Date()
        _ = await provider.resolveContext(axSnapshot: FakeLarkCLI.snapshot("项目群", ["在吗在吗"]))
        let first = await provider.currentOwnerProfile()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        XCTAssertFalse(first.isIdentified)
        let later = await provider.identifiedOwnerProfile()
        XCTAssertEqual(later.selfId, "ou_me")
        XCTAssertEqual(statusCalls, 1, "waiting joins the running detection")
    }

    func testConfiguredIdentityKeepsPriority() async throws {
        try cli.respond(status())
        let file = cli.dir.appendingPathComponent("config.local.json")
        try Data(#"{"self_id":"ou_configured","self_name":"Alex Chen"}"#.utf8).write(to: file)
        let owner = await (try cli.provider { $0.feishuConfigPath = file.path }).identifiedOwnerProfile()
        XCTAssertEqual(owner.selfId, "ou_configured")
        XCTAssertEqual(statusCalls, 0)
    }

    func testOwnerContextIsKeptWithADetectedIdentity() async throws {
        try cli.respond(status())
        let owner = await (try cli.provider { $0.ownerContextOverride = "负责支付" }).identifiedOwnerProfile()
        XCTAssertEqual(owner.selfId, "ou_me")
        XCTAssertEqual(owner.ownerContext, "负责支付")
    }

    func testFailedDetectionIsRetriedLater() async throws {
        let failures = ["echo offline >&2; exit 1", "echo '{\"ok\":false,\"error\":{\"subtype\":\"not_configured\"}}'",
                        "echo '{\"identities\":{\"user\":{\"status\":\"missing\"}},\"identity\":\"none\"}'"]
        for failure in failures {
            try cli.respond("*\"auth status\"*) \(failure) ;;")
            let provider = try cli.provider()
            let now = Date()
            let before = statusCalls
            let unknown = await provider.identifiedOwnerProfile(now: now)
            XCTAssertFalse(unknown.isIdentified)
            _ = await provider.identifiedOwnerProfile(now: now.addingTimeInterval(30))
            XCTAssertEqual(statusCalls, before + 1, "not on every call")

            try cli.respond(status())
            let known = await provider.identifiedOwnerProfile(now: now.addingTimeInterval(61))
            XCTAssertEqual(known.selfId, "ou_me", failure)
        }
    }

    func testSwitchingAccountsIsNoticedAndAFailedRefreshKeepsTheKnownOwner() async throws {
        try cli.respond(status())
        let provider = try cli.provider()
        let now = Date()
        _ = await provider.identifiedOwnerProfile(now: now)
        try cli.respond("*\"auth status\"*) exit 1 ;;")
        let kept = await provider.identifiedOwnerProfile(now: now.addingTimeInterval(3601))
        XCTAssertEqual(kept.selfId, "ou_me")
        try cli.respond(status(id: "ou_other", name: "王强"))
        let switched = await provider.identifiedOwnerProfile(now: now.addingTimeInterval(3700))
        XCTAssertEqual(switched.selfId, "ou_other")
    }

    /// Knowing who the user is must not turn on messages they never received before.
    func testDetectedIdentityIsNotUsedToSendTheDigest() async throws {
        try cli.respond(status())
        let provider = try cli.provider()
        _ = await provider.identifiedOwnerProfile()
        do {
            try await provider.sendOwnerDigest(markdown: "x", idempotencyKey: "k")
            XCTFail("sent")
        } catch {}
        XCTAssertFalse(cli.calls.contains { $0.contains("messages-send") })
    }

    // MARK: Who is the user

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

    /// With a known name, an older own message on screen must not hide the colleague's newer one.
    func testOnScreenOwnerNameOnlyCountsForTheLastMessage() async throws {
        let owner = "陈明"
        try cli.respond(status(name: owner))
        let provider = try cli.provider()
        _ = await provider.identifiedOwnerProfile()
        func isSelf(_ lines: [String]) async -> Bool {
            await provider.resolveContext(axSnapshot: FakeLarkCLI.snapshot("项目群", lines)).isLastMessageFromSelf
        }
        let own = await isSelf(["Mei Chen (陈梅)", "今天能上线吗", owner, "可以的下午发"])
        XCTAssertTrue(own)
        let theirs = await isSelf([owner, "可以的下午发", "Mei Chen (陈梅)", "那我等你消息"])
        XCTAssertFalse(theirs)
    }
}
