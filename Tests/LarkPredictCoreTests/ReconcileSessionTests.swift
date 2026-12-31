import XCTest
@testable import LarkPredictCore

final class ReconcileSessionTests: XCTestCase {
    private let owner = OwnerProfile(selfId: "ou_me", selfName: "Alex Lin")
    private let offline = "echo 'network unreachable' >&2; exit 1"
    private let shownAt = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)
    private var cli: FakeLarkCLI!
    private var store: TelemetryStore!

    override func setUpWithError() throws {
        cli = try FakeLarkCLI(self)
        store = cli.store()
    }

    @discardableResult
    private func show(_ incoming: String = "om_1", chat: String = "oc_g", name: String = "项目群", type: String = "group",
                      thread: String? = nil, at: Date? = nil) throws -> String {
        try XCTUnwrap(store.recordShown(shownAt: at ?? shownAt, policyVersion: 1, chatId: chat, chatName: name, chatType: type,
                                        triggerSource: "auto", lastIncomingMsgId: incoming, incomingText: "在吗",
                                        pills: ["好的我看下"], latencyMs: 1, modelName: "m", threadId: thread))
    }

    private func time(_ offset: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: shownAt.addingTimeInterval(offset))
    }

    private func incoming(_ id: String = "om_1", chat: String = "oc_g", thread: String? = nil) -> String {
        FakeLarkCLI.message(id, chat: chat, thread: thread, "在吗", at: time(-60), senderId: "ou_x")
    }

    private func reply(_ id: String = "om_r", chat: String = "oc_g", thread: String? = nil, at offset: TimeInterval = 60) -> String {
        FakeLarkCLI.message(id, chat: chat, thread: thread, "好的我看下", at: time(offset), senderId: "ou_me", senderName: "Alex Lin")
    }

    private func check(_ id: String, provider: ContextProvider? = nil, owner: OwnerProfile? = nil) async throws -> ReconcileSession.Verdict {
        let pending = store.fetchPendingReconciliation()
        let session = ReconcileSession(provider: try provider ?? cli.provider(), owner: owner ?? self.owner, pending: pending, consumed: [])
        return await session.check(try XCTUnwrap(pending.first { $0.eventId == id }))
    }

    private func replyId(_ verdict: ReconcileSession.Verdict) -> String? {
        guard case .settled(let reply, _, _) = verdict else { return nil }
        return reply?.id
    }

    private func assertNoReply(_ verdict: ReconcileSession.Verdict, file: StaticString = #filePath, line: UInt = #line) {
        guard case .settled(nil, _, let reactions) = verdict else { return XCTFail("\(verdict)", file: file, line: line) }
        XCTAssertEqual(reactions, [], file: file, line: line)
    }

    // MARK: A failed read is not "no reply"

    func testOfflineEventStaysPendingAndIsSettledOnceOnline() async throws {
        let id = try show()
        try cli.respond("*) \(offline) ;;")
        let offlineVerdict = try await check(id)
        XCTAssertEqual(offlineVerdict, .unknown(retryKey: "oc_g|"))
        XCTAssertEqual(store.fetchPendingReconciliation().map(\.eventId), [id])

        try cli.respond("*chat-messages-list*) \(FakeLarkCLI.messages([reply(), incoming()])) ;;")
        let onlineVerdict = try await check(id)
        XCTAssertEqual(replyId(onlineVerdict), "om_r")
    }

    func testBrokenAnswersAreNotAnEmptyChat() async throws {
        let id = try show()
        for answer in ["echo '{\"ok\":false,\"identity\":\"user\"}'", FakeLarkCLI.ok("{}"), "echo ''"] {
            try cli.respond("*chat-messages-list*) \(answer) ;;")
            let verdict = try await check(id)
            XCTAssertEqual(verdict, .unknown(retryKey: "oc_g|"), answer)
        }
    }

    func testAReadChatWithoutAReplyIsStillNoReply() async throws {
        let id = try show()
        try cli.respond("*chat-messages-list*) \(FakeLarkCLI.messages([incoming()])) ;;")
        assertNoReply(try await check(id))
    }

    func testFailedReactionLookupIsNotNoReaction() async throws {
        let id = try show()
        let list = "*chat-messages-list*) \(FakeLarkCLI.messages([incoming()])) ;;"
        try cli.respond("\(list)\n*\"reactions list\"*) \(offline) ;;")
        let failed = try await check(id)
        XCTAssertEqual(failed, .unknown(retryKey: id))

        let reaction = "{\"items\":[{\"reaction_id\":\"r\",\"reaction_type\":{\"emoji_type\":\"OK\"},\"operator\":{\"operator_id\":\"ou_me\"}}]}"
        try cli.respond("\(list)\n*\"reactions list\"*) \(FakeLarkCLI.ok(reaction)) ;;")
        let found = try await check(id)
        guard case .settled(nil, _, let reactions) = found else { return XCTFail("\(found)") }
        XCTAssertEqual(reactions, ["OK"])
    }

    func testFailedReactionLookupDoesNotHoldBackAFoundReply() async throws {
        let id = try show()
        try cli.respond("*chat-messages-list*) \(FakeLarkCLI.messages([reply(), incoming()])) ;;\n*\"reactions list\"*) \(offline) ;;")
        let verdict = try await check(id)
        XCTAssertEqual(replyId(verdict), "om_r")
    }

    func testFailedLookupOfAThreadSpawnedByTheMessageIsUnknown() async throws {
        let id = try show()
        let list = "*chat-messages-list*) \(FakeLarkCLI.messages([incoming(thread: "omt_1")])) ;;"
        try cli.respond("\(list)\n*threads-messages-list*) \(offline) ;;")
        let failed = try await check(id)
        XCTAssertEqual(failed, .unknown(retryKey: id))

        try cli.respond("\(list)\n*threads-messages-list*) \(FakeLarkCLI.messages([reply(thread: "omt_1"), incoming(thread: "omt_1")])) ;;")
        let found = try await check(id)
        XCTAssertEqual(replyId(found), "om_r")
    }

    // MARK: Chats and topics without an id

    func testUnresolvedChatWaitsUntilItsIdIsFound() async throws {
        let id = try show("ax-1", chat: "name:项目群")
        let unresolved = try await check(id)
        XCTAssertEqual(unresolved, .unknown(retryKey: "name:项目群|"))

        try cli.respond("""
        *chat-search*) \(FakeLarkCLI.ok("{\"chats\":[{\"chat_id\":\"oc_g\",\"name\":\"项目群\"}]}")) ;;
        *chat-messages-list*oc_g*) \(FakeLarkCLI.messages([reply(), incoming()])) ;;
        """)
        let resolved = try await check(id)
        XCTAssertEqual(replyId(resolved), "om_r")
    }

    func testTopicWithoutAThreadIdIsNotCheckedAgainstTheMainChat() async throws {
        let id = try show(type: "thread")
        try cli.respond("*chat-messages-list*) \(FakeLarkCLI.messages([incoming()])) ;;")
        let verdict = try await check(id)
        XCTAssertEqual(verdict, .unknown(retryKey: "oc_g|"))
    }

    func testUnknownOwnerCannotProveNoReply() async throws {
        let id = try show()
        try cli.respond("*chat-messages-list*) \(FakeLarkCLI.messages([reply(), incoming()])) ;;")
        let verdict = try await check(id, owner: OwnerProfile())
        XCTAssertEqual(verdict, .unknown(retryKey: nil))
    }

    // MARK: Late retries

    private func busyChat() -> [String] {
        (0..<50).map { FakeLarkCLI.message("om_new\($0)", chat: "oc_g", "后来的消息\($0)", at: time(1800)) }
    }

    func testLateRetryReadsThePageAroundTheEvent() async throws {
        let id = try show()
        try cli.respond("""
        *chat-messages-list*--end*) \(FakeLarkCLI.messages([reply(), incoming()], hasMore: true)) ;;
        *chat-messages-list*) \(FakeLarkCLI.messages(busyChat(), hasMore: true)) ;;
        """)
        let verdict = try await check(id)
        XCTAssertEqual(replyId(verdict), "om_r")
        let end = ISO8601DateFormatter().string(from: shownAt.addingTimeInterval(360))
        XCTAssertTrue(cli.calls.contains { $0.contains("--end \(end)") }, cli.calls.joined(separator: "\n"))
    }

    func testEventOutOfReachIsUnknown() async throws {
        let main = try show()
        let topic = try show("om_2", type: "thread", thread: "omt_2")
        try cli.respond("*-messages-list*) \(FakeLarkCLI.messages(busyChat(), hasMore: true)) ;;")
        let mainVerdict = try await check(main)
        XCTAssertEqual(mainVerdict, .unknown(retryKey: main))
        let topicVerdict = try await check(topic)
        XCTAssertEqual(topicVerdict, .unknown(retryKey: topic))
    }

    // MARK: Retry schedule and upper bound

    func testFailingEventsStepAsideForNewerOnes() throws {
        let now = Date()
        for i in 0..<20 { try show("om_\(i)", chat: "oc_broken", at: now.addingTimeInterval(-1000 + Double(i))) }
        let newer = try show("om_ok", chat: "oc_fine", at: now.addingTimeInterval(-200))
        let pending = store.fetchPendingReconciliation(limit: 2000)
        var retry = ReconcileRetryPolicy()
        XCTAssertFalse(retry.due(pending, now: now).contains { $0.eventId == newer })

        for item in retry.due(pending, now: now) { retry.noteFailure(item.conversationKey, now: now) }
        XCTAssertEqual(retry.due(pending, now: now).map(\.eventId), [newer])
        XCTAssertEqual(retry.due(pending, now: now.addingTimeInterval(61)).count, 15, "one failed pass delays by one minute")
    }

    func testRetryDelayGrowsUpToHalfAnHourAndResets() throws {
        try show()
        let item = try XCTUnwrap(store.fetchPendingReconciliation().first)
        var retry = ReconcileRetryPolicy()
        var now = Date()
        func delay() -> Double {
            retry.noteFailure(item.eventId, now: now)
            let start = now
            while retry.due([item], now: now).isEmpty { now += 30 }
            return now.timeIntervalSince(start)
        }
        XCTAssertEqual((0..<8).map { _ in delay() }, [60, 120, 240, 480, 960, 1800, 1800, 1800])
        retry.noteChecked(item)
        XCTAssertEqual(delay(), 60)
    }

    func testGivingUpCountsAsNothing() throws {
        let ids = try (0..<4).map { try show("om_\($0)", chat: "oc_\($0)") }
        store.recordPillClicked(eventId: ids[1], chosenIndex: 0, chosenText: "好的我看下", shiftUsed: false)
        store.recordPillClicked(eventId: ids[2], chosenIndex: 0, chosenText: "好的我看下", shiftUsed: true)
        let item = try XCTUnwrap(store.fetchPendingReconciliation().first)
        XCTAssertFalse(ReconcileRetryPolicy.shouldGiveUp(item, now: item.lastShownAt.addingTimeInterval(71 * 3600)))
        XCTAssertTrue(ReconcileRetryPolicy.shouldGiveUp(item, now: item.lastShownAt.addingTimeInterval(72 * 3600)))

        XCTAssertEqual(store.markReconciled(eventId: ids[0], actualSentText: nil, unverifiable: true), .unverifiable)
        XCTAssertEqual(store.markReconciled(eventId: ids[1], actualSentText: nil, unverifiable: true), .unverifiable)
        XCTAssertEqual(store.markReconciled(eventId: ids[2], actualSentText: nil, unverifiable: true), .exactHit, "sent by the app itself")
        store.markReconciled(eventId: ids[3], actualSentText: nil)

        let summary = store.buildSummary(activePolicyVersion: 1)
        let score = try XCTUnwrap(summary.versionScoreboard.first)
        XCTAssertEqual(score.impressions, 2)
        XCTAssertEqual(score.noReplyRate, 0.5)
        XCTAssertEqual(summary.reconciledTotal, 2)
        XCTAssertEqual(summary.pendingCount, 0)
    }

    func testUnverifiableEventsChangeNoRate() throws {
        let store = cli.store()
        func show(_ index: Int) -> String {
            store.recordShown(eventId: "e\(index)", policyVersion: 1, chatId: "oc_g", chatName: "项目群", chatType: "group",
                              triggerSource: "test", lastIncomingMsgId: "om_\(index)", incomingText: "收到了吗",
                              pills: ["收到"], shownReactions: ["OK"], latencyMs: 1, modelName: "m")
            return "e\(index)"
        }
        XCTAssertEqual(store.markReconciled(eventId: show(0), actualSentText: nil, actualUserReactions: ["OK"]), .reactionHit)
        XCTAssertEqual(store.markReconciled(eventId: show(1), actualSentText: "收到"), .editedHit)
        XCTAssertEqual(store.markReconciled(eventId: show(2), actualSentText: nil), .silentIgnore)
        let dismissed = show(3)
        store.recordExplicitDismiss(eventId: dismissed)
        XCTAssertEqual(store.markReconciled(eventId: dismissed, actualSentText: nil), .explicitDismiss)
        let before = store.buildSummary(activePolicyVersion: 1)

        for index in 4..<13 {
            let id = show(index)
            if index % 3 == 1 { store.recordExplicitDismiss(eventId: id) }
            if index % 3 == 2 { store.recordPillClicked(eventId: id, chosenIndex: 0, chosenText: "收到", shiftUsed: false) }
            XCTAssertEqual(store.markReconciled(eventId: id, actualSentText: nil, unverifiable: true), .unverifiable)
        }
        let after = store.buildSummary(activePolicyVersion: 1)

        XCTAssertEqual(before.reactionAdoptionRate, 0.25)
        XCTAssertEqual(after.reactionAdoptionRate, before.reactionAdoptionRate)
        XCTAssertEqual(after.reactionShownCount, before.reactionShownCount)
        XCTAssertEqual(after.pillAdoptionRate, before.pillAdoptionRate)
        XCTAssertEqual(after.explicitDismissRate, before.explicitDismissRate)
        XCTAssertEqual(after.shortReplyHitRate, before.shortReplyHitRate)
        XCTAssertEqual(after.longFormRatio, before.longFormRatio)
        XCTAssertEqual(after.versionScoreboard, before.versionScoreboard)
        XCTAssertEqual(after.newReconciledSinceLastEvolution, before.newReconciledSinceLastEvolution)
        XCTAssertEqual(after.totalShown, 13)
    }
}
