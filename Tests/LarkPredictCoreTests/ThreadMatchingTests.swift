import XCTest
@testable import LarkPredictCore

final class ThreadMatchingTests: XCTestCase {
    private let login = "登录页的按钮颜色需要改一下"
    private let payment = "支付接口超时了要不要回滚"

    private func topic(_ lines: [String], parent: String = "项目群") -> AXChatSnapshot {
        FakeLarkCLI.snapshot("Thread", lines, thread: true, parent: parent)
    }

    /// Topic A (login) lives in `chatA`, topic B (payment) in `chatB`. `common` is a message both topics contain.
    private func twoTopics(chatA: String = "oc_g", chatB: String = "oc_g", common: String? = nil) throws -> FakeLarkCLI {
        let cli = try FakeLarkCLI(self)
        func body(_ key: String, _ chat: String, _ text: String) -> String {
            var items = [FakeLarkCLI.message("om_\(key)", chat: chat, thread: "omt_\(key)", text)]
            if let common { items.insert(FakeLarkCLI.message("om_\(key)2", chat: chat, thread: "omt_\(key)", common), at: 0) }
            return FakeLarkCLI.messages(items)
        }
        func hit(_ key: String, _ chat: String, _ text: String) -> String {
            FakeLarkCLI.messages([FakeLarkCLI.message("om_\(key)", chat: chat, chatName: "\(chat)-名", thread: "omt_\(key)", text)])
        }
        try cli.respond("""
        *messages-search*登录*) \(hit("A", chatA, login)) ;;
        *messages-search*支付*) \(hit("B", chatB, payment)) ;;
        *threads-messages-list*omt_A*) \(body("A", chatA, login)) ;;
        *threads-messages-list*omt_B*) \(body("B", chatB, payment)) ;;
        """)
        return cli
    }

    private func openBothTopics(shared: String, common: String? = nil) async throws -> ResolvedChatContext {
        let provider = try twoTopics(common: common).provider(chatIds: ["项目群": "oc_g"])
        let a = await provider.resolveContext(axSnapshot: topic([shared, login]))
        XCTAssertEqual(a.threadId, "omt_A")
        return await provider.resolveContext(axSnapshot: topic([shared, payment]))
    }

    // MARK: Topic B must not reuse topic A

    func testSharedSenderNameDoesNotReuseThePreviousTopic() async throws {
        for name in ["Mei Chen (陈梅)", "Mei Chen"] {
            let b = try await openBothTopics(shared: name)
            XCTAssertEqual(b.threadId, "omt_B", name)
            XCTAssertEqual(b.messages.map(\.text), [payment], name)
        }
    }

    func testSharedCommonPhraseDoesNotReuseThePreviousTopic() async throws {
        let b = try await openBothTopics(shared: "收到我看一下", common: "收到我看一下")
        XCTAssertEqual(b.threadId, "omt_B")
    }

    func testCachedTopicIsNotReusedWhenTheParentChatIsUnreadable() async throws {
        let shared = ["今天下班前给结论可以吗", "收到我看一下"]
        let cli = try twoTopics(chatA: "oc_1", chatB: "oc_2")
        let provider = try cli.provider()
        let a = await provider.resolveContext(axSnapshot: topic(shared + [login], parent: ""))
        XCTAssertEqual(a.chatId, "oc_1")
        let b = await provider.resolveContext(axSnapshot: topic(shared + [payment], parent: ""))
        XCTAssertEqual(b.chatId, "oc_2")
        XCTAssertEqual(b.threadId, "omt_B")
    }

    func testReopeningTheSameTopicStillSkipsTheSearch() async throws {
        let cli = try twoTopics()
        let provider = try cli.provider(chatIds: ["项目群": "oc_g"])
        _ = await provider.resolveContext(axSnapshot: topic(["Mei Chen", login]))
        let searches = cli.calls.filter { $0.contains("messages-search") }.count
        let again = await provider.resolveContext(axSnapshot: topic(["Mei Chen", login, "我下午改"]))
        XCTAssertEqual(again.threadId, "omt_A")
        XCTAssertTrue(again.sourceDescription.contains("thread-cache"))
        XCTAssertEqual(cli.calls.filter { $0.contains("messages-search") }.count, searches)
    }

    // MARK: A topic that cannot be found must not become another chat's topic

    private let secret = "年终奖名单请勿外传"

    private func onlySecretHits(text: String, chatName: String = "HR 群") throws -> FakeLarkCLI {
        let cli = try FakeLarkCLI(self)
        let item = FakeLarkCLI.message("om_z", chat: "oc_secret", chatName: chatName, thread: "omt_Z", text)
        try cli.respond("""
        *messages-search*--chat-id*) \(FakeLarkCLI.messages([])) ;;
        *messages-search*) \(FakeLarkCLI.messages([item])) ;;
        *threads-messages-list*omt_Z*) \(FakeLarkCLI.messages([item])) ;;
        """)
        return cli
    }

    private func assertOnScreenOnly(_ context: ResolvedChatContext, _ line: String, chatId: String, file: StaticString = #filePath, at sourceLine: UInt = #line) {
        XCTAssertNil(context.threadId, file: file, line: sourceLine)
        XCTAssertEqual(context.messages.map(\.text), [line], file: file, line: sourceLine)
        XCTAssertEqual(context.chatId, chatId, file: file, line: sourceLine)
        XCTAssertEqual(context.parentChatName, "项目群", file: file, line: sourceLine)
    }

    func testUnrelatedHitFromAnotherChatIsDropped() async throws {
        let line = "刚发的新话题还没被索引"
        let context = await (try onlySecretHits(text: secret).provider(chatIds: ["项目群": "oc_g"]))
            .resolveContext(axSnapshot: topic([line]))
        assertOnScreenOnly(context, line, chatId: "oc_g")
    }

    func testMatchingHitFromAnotherChatIsDropped() async throws {
        let context = await (try onlySecretHits(text: payment).provider(chatIds: ["项目群": "oc_g"]))
            .resolveContext(axSnapshot: topic([payment]))
        assertOnScreenOnly(context, payment, chatId: "oc_g")
    }

    /// The parent name was read but its id was not found: another chat's id must not be filed under that name.
    func testHitFromAnotherChatIsNotFiledUnderTheVisibleParentName() async throws {
        let cli = try onlySecretHits(text: payment)
        let context = await (try cli.provider()).resolveContext(axSnapshot: topic([payment]))
        assertOnScreenOnly(context, payment, chatId: "thread:项目群 · 话题")
        let saved = try String(contentsOf: cli.dir.appendingPathComponent("chat-id-cache.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("oc_secret"))
    }

    func testHitInTheNamedParentChatIsAcceptedWithoutAKnownId() async throws {
        let context = await (try onlySecretHits(text: payment, chatName: "项目群").provider())
            .resolveContext(axSnapshot: topic([payment]))
        XCTAssertEqual(context.threadId, "omt_Z")
        XCTAssertEqual(context.chatId, "oc_secret")
    }

    /// The parent chat's recent messages contain other topics; none of them is the one on screen.
    func testParentChatScanDoesNotPickAnUnrelatedTopic() async throws {
        let cli = try FakeLarkCLI(self)
        let other = FakeLarkCLI.message("om_A", chat: "oc_g", thread: "omt_A", login)
        try cli.respond("""
        *chat-messages-list*) \(FakeLarkCLI.messages([other])) ;;
        *threads-messages-list*) \(FakeLarkCLI.messages([other])) ;;
        """)
        let context = await (try cli.provider(chatIds: ["项目群": "oc_g"])).resolveContext(axSnapshot: topic([payment]))
        assertOnScreenOnly(context, payment, chatId: "oc_g")
    }

    func testParentChatScanFindsABrandNewTopic() async throws {
        let cli = try FakeLarkCLI(self)
        let root = FakeLarkCLI.message("om_B", chat: "oc_g", thread: "omt_B", payment)
        try cli.respond("""
        *chat-messages-list*) \(FakeLarkCLI.messages([root])) ;;
        *threads-messages-list*omt_B*) \(FakeLarkCLI.messages([root])) ;;
        """)
        let context = await (try cli.provider(chatIds: ["项目群": "oc_g"])).resolveContext(axSnapshot: topic([payment]))
        XCTAssertEqual(context.threadId, "omt_B")
    }

    // MARK: Evidence rule

    func testEvidenceRule() {
        func confirms(_ lines: [String], _ bodies: [String], names: Set<String> = []) -> Bool {
            ThreadEvidence(visibleLines: lines, names: names).confirms(bodies: bodies)
        }
        XCTAssertTrue(confirms([login], [login, "好的我下午改"]), "the only line on screen")
        XCTAssertTrue(confirms([login, "我下午改好发你"], [login]), "the only message in the topic")
        XCTAssertTrue(confirms([login, "我下午改好发你", payment], [login, "我下午改好发你", "辛苦大家了"]), "two messages")
        XCTAssertFalse(confirms([login, payment], [login, "我下午改好发你"]), "one line out of several")
        XCTAssertFalse(confirms(["收到我看一下"], ["收到我看一下"]), "one short line")
        XCTAssertFalse(confirms(["没问题没问题", "加油", "收到谢谢"], ["收到谢谢", "加油"]), "acknowledgements")
        XCTAssertFalse(confirms(["Christopher Montgomery"], ["@Christopher Montgomery 看下"], names: ["Christopher Montgomery"]), "a name")
        XCTAssertFalse(confirms(["测试环境", "线上环境"], ["测试环境好了，线上环境还没", "辛苦大家了"]), "fragments of one message")
        XCTAssertTrue(confirms(["1. 登录页的按钮颜色", "2. 支付接口超时"], ["1. 登录页的按钮颜色\n2. 支付接口超时", "我下午改好发你"]), "one message filling the screen")
        XCTAssertTrue(confirms(["看下 部署文档 然后告诉我结论"], ["看下 [部署文档](https://a.example/x) 然后告诉我结论"]), "links")
    }
}
