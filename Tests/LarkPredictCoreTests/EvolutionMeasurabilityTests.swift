import XCTest
import SQLite3
@testable import LarkPredictCore

final class EvolutionMeasurabilityTests: XCTestCase {
    func testAutoGateAndLegacyConfig() throws {
        let config = try JSONDecoder().decode(LarkPredictConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(config.evolutionMinInScopePerVersion, 20)
        XCTAssertEqual(config.evolutionMinImpressionsPerVersion, 60)
        let now = Date()
        func allowed(_ replies: Int, _ impressions: Int, days: Int = 1, pending: Bool = false, hours: Int = 20) -> Bool {
            let counts = VersionScore.Counts(impressions: impressions, inScope: replies)
            let row = VersionScore.scoreboard([9: counts], minInScope: 20, minImpressions: 60).first
            return EvolutionGate.canAutoRun(score: row, effectiveSince: now.addingTimeInterval(-Double(days * 86400)),
                                            hasPendingProposal: pending, lastAutoRun: now.addingTimeInterval(-Double(hours * 3600)), now: now)
        }
        XCTAssertFalse(allowed(20, 60, pending: true))
        XCTAssertFalse(allowed(19, 59))
        XCTAssertFalse(allowed(0, 9, days: 7))
        XCTAssertFalse(allowed(20, 20, hours: 19))
        XCTAssertTrue(allowed(0, 10, days: 7))
        XCTAssertTrue(allowed(20, 20))
        XCTAssertTrue(allowed(0, 60))
    }

    func testStructuredPatchReviewAndLegacyJSON() throws {
        let current = StrategyPolicy()
        let quiet = PolicyChange(field: "quietAfterDismisses", reason: "减少打扰")
        func review(_ patch: PolicyPatch, _ changes: [PolicyChange]) -> ProposalReview {
            let proposal = PolicyProposal(shouldUpdate: true, rationale: "非结构化建议", expectedLift: "", confidence: "",
                                          patch: patch, changes: changes)
            return StrategyExpertEngine.validateProposalStructure(proposal, current: current)
        }
        XCTAssertFalse(review(.init(cooldownSeconds: 20), [quiet]).valid)
        XCTAssertFalse(review(.init(quietAfterDismisses: 2), [quiet]).valid)
        XCTAssertFalse(review(.init(quietAfterDismisses: 3, quietAfterIgnores: 6), [quiet]).valid)
        let patch = PolicyPatch(quietAfterDismisses: 9, visualFallbackMode: "onMiss", perChatOverrides: [
            .init(chatId: "g", chatName: "G", quietModeEnabled: false)
        ])
        XCTAssertFalse(review(patch, [quiet, .init(field: "perChatOverrides", chatId: "wrong", reason: "test")]).valid)
        let valid = review(patch, [quiet, .init(field: "perChatOverrides", chatId: "g", reason: "重要群")])
        XCTAssertTrue(valid.valid)
        XCTAssertTrue(valid.rationale.contains("quietAfterDismisses：2 → 5｜减少打扰"))
        XCTAssertTrue(valid.rationale.contains("quietModeEnabled：true → false｜重要群"))
        XCTAssertFalse(valid.rationale.contains("visualFallbackMode"))
        XCTAssertFalse(valid.rationale.contains("非结构化建议"))
        XCTAssertEqual(valid.candidate.triggerPolicy.quietAfterDismisses, 5)
        XCTAssertEqual(valid.candidate.perChatOverrides["g"]?.quietModeEnabled, false)
        let legacy = try JSONDecoder().decode(PolicyProposal.self, from: Data(#"{"shouldUpdate":true,"patch":{"cooldownSeconds":11}}"#.utf8))
        XCTAssertNil(legacy.changes)
        XCTAssertFalse(StrategyExpertEngine.validateProposalStructure(legacy, current: current).valid)
        XCTAssertTrue(StrategyExpertEngine.validateProposalStructure(legacy, current: current, allowLegacy: true).valid)
    }

    func testVersionedDiagnosisAndInsufficientReport() throws {
        let url = try tempDatabase()
        let store = TelemetryStore(dbURL: url)
        let active = StrategyPolicy(version: 2, triggerPolicy: .init(quietAfterIgnores: 6))
        for version in [2, 1] {
            for i in 1...(version == 2 ? 1 : 15) {
                let id = try shown(store, "msg\(i)", version: version)
                store.markReconciled(eventId: id, actualSentText: "different")
            }
        }
        let summary = store.buildSummary(activePolicyVersion: 2)
        XCTAssertEqual(summary.topShortMisses.first?.policyVersion, 2)
        let backlog = "## [P0] 过滤占位符 · `AX-1`\n- **状态**：Done（昨天）\n- **问题证据**：不要上传"
        let prompt = StrategyExpertEngine.buildDiagnosisUserPrompt(summary: summary, policy: active, owner: .init(),
            triggerReason: "manual", snapshots: [StrategyPolicy(), active], backlog: backlog)
        for text in ["[v1]", "[v2]", "改动 quietAfterIgnores →", "evaluable=false", "AX-1 / 过滤占位符 / Done"] {
            XCTAssertTrue(prompt.contains(text), text)
        }
        XCTAssertFalse(prompt.contains("不要上传"))
        var report = StrategyDiagnosisReport(healthAssessment: "", summary: "", rootCauses: [], blindSpots: [],
                                             policyProposal: nil, engineeringRequirements: [])
        report.insufficientSample = true
        let files = try StrategyExpertEngine.persistReport(report, runId: "test", createdAt: Date(), modelName: "neon",
            thinkingLevel: "LOW", triggerReason: "manual", policyVersion: 2, summary: summary, proposalsDirectory: url.deletingLastPathComponent())
        XCTAssertTrue(try String(contentsOf: files.reportURL, encoding: .utf8).contains("样本不足，仅供参考"))
    }

    func testScoreboardCountsComparisonAndJSON() throws {
        let store = TelemetryStore(dbURL: try tempDatabase())
        let before = Date().addingTimeInterval(-400)
        for version in [1, 2, 3, 4, 5, 6] {
            let n = version == 2 ? 1 : (version == 6 ? 60 : 20)
            for i in 1...n {
                let id = try shown(store, "\(i)", at: before, version: version, model: version < 3 ? "A" : "B")
                let hits = [4: 18, 5: 15, 6: 0][version] ?? 20
                store.markReconciled(eventId: id, actualSentText: version == 6 ? nil : (i <= hits ? "ok" : "different"))
            }
        }
        let unverified = try shown(store, "click", at: before, version: 2)
        store.recordPillClicked(eventId: unverified, chosenIndex: 0, chosenText: "ok", shiftUsed: false, chosenAt: before)
        store.markReconciled(eventId: unverified, actualSentText: nil)
        let silent = try shown(store, "silent", version: 2)
        store.markReconciled(eventId: silent, actualSentText: nil)
        let duplicate = try shown(store, "dup", version: 2)
        store.markReconciled(eventId: duplicate, actualSentText: nil, superseded: true)
        store.recordGate(policyVersion: 2, chatId: "group", reason: .messageCap)
        store.recordGate(policyVersion: 2, chatId: "group", reason: .quietMode)
        let summary = store.buildSummary(activePolicyVersion: 5)
        let rows = Dictionary(uniqueKeysWithValues: summary.versionScoreboard.map { ($0.version, $0) })
        let row = try XCTUnwrap(rows[2])
        XCTAssertEqual(row.impressions, 3)
        XCTAssertEqual(row.noReplyRate, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(row.adoptionRate, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(row.inScope, 1)
        XCTAssertEqual(row.verifiedHits, 1)
        XCTAssertEqual(row.selectedUnverified, 1)
        XCTAssertEqual(row.gateSuppressed, ["messageCap": 1, "quietMode": 1])
        XCTAssertEqual(row.conclusion, .insufficient)
        XCTAssertEqual(rows[3]?.comparedTo, 1)
        XCTAssertEqual(rows[3]?.conclusion, .modelChanged)
        XCTAssertEqual(rows[4]?.conclusion, .worse)
        XCTAssertNil(store.buildSummary(activePolicyVersion: 4).regressionWarning)
        XCTAssertEqual(summary.regressionWarning?.previousVersion, 4)
        XCTAssertTrue(rows[6]?.evaluable == true)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any]
        XCTAssertEqual((json?["versionScoreboard"] as? [Any])?.count, 6)
    }

    private func tempDatabase() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("telemetry.sqlite3")
    }

    private func query(_ url: URL, _ sql: String) throws -> String {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &raw, nil), SQLITE_OK)
        let stmt = try XCTUnwrap(raw)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        return String(cString: try XCTUnwrap(sqlite3_column_text(stmt, 0)))
    }

    @discardableResult
    private func shown(_ store: TelemetryStore, _ id: String, at date: Date = Date(), version: Int = 1,
                       thread: String? = nil, model: String = "model") throws -> String {
        try XCTUnwrap(store.recordShown(shownAt: date, policyVersion: version, chatId: "group", chatName: "G",
                                        chatType: "group", triggerSource: "auto", lastIncomingMsgId: id,
                                        incomingText: "test", pills: ["ok"], latencyMs: 1, modelName: model, threadId: thread))
    }

    func testUnverifiedSelectionAndLowSimilarity() {
        func classify(_ text: String?, shift: Bool = false) -> ReplyOutcome {
            ReplyScopeClassifier.classifyOutcome(chosenPillIndex: 0, chosenText: "ok", shiftUsed: shift,
                                                 pills: ["ok"], actualSentText: text, explicitDismissed: false).outcome
        }
        XCTAssertEqual(classify(nil), .selectedUnverified)
        XCTAssertEqual(classify("no way"), .shortMiss)
        XCTAssertEqual(classify(nil, shift: true), .exactHit)
        for outcome in [ReplyOutcome.selectedUnverified, .superseded] {
            XCTAssertTrue(outcome.isReconciled)
            XCTAssertFalse(outcome.isShortReplyInScope)
        }
    }

    func testDedupAndReopenAcrossReshows() throws {
        let url = try tempDatabase()
        let store = TelemetryStore(dbURL: url)
        let first = try shown(store, "m")
        store.markReconciled(eventId: first, actualSentText: nil)
        XCTAssertEqual(try shown(store, "m"), first)
        XCTAssertEqual(try query(url, "SELECT count(*) || ':' || reshow_count || ':' || outcome FROM prediction_events"), "1:1:pending")
        XCTAssertNotEqual(try shown(store, "n"), first)
        XCTAssertEqual(try query(url, "SELECT count(*) FROM prediction_events"), "2")
        XCTAssertNotEqual(try shown(store, "m", version: 2), first)
        XCTAssertNotEqual(try shown(store, "m", thread: "other"), first)
        XCTAssertNotEqual(try shown(store, ""), try shown(store, ""))
        store.recordPillClicked(eventId: first, chosenIndex: 0, chosenText: "ok", shiftUsed: false)
        store.markReconciled(eventId: first, actualSentText: "ok", matchedSentMsgId: "sent")
        XCTAssertEqual(try shown(store, "m"), first)
        XCTAssertTrue(store.matchedSentMessageIds().contains("sent"))
        XCTAssertEqual(try query(url, "SELECT outcome FROM prediction_events WHERE chosen_index = 0"), "exactHit")
    }

    func testOwnershipOrderAndTimeout() throws {
        let store = TelemetryStore(dbURL: try tempDatabase())
        let start = Date().addingTimeInterval(-600)
        let owner = OwnerProfile(selfId: "me")
        func reply(_ seconds: Int) -> ChatMessage {
            .init(id: "r\(seconds)", chatId: "group", senderId: "me", senderName: "", senderType: "user",
                  msgType: "text", text: "ok", createdAt: start.timeIntervalSince1970 + Double(seconds))
        }
        let older = try shown(store, "m1", at: start)
        let newer = try shown(store, "m2", at: start.addingTimeInterval(5))
        var pending = store.fetchPendingReconciliation()
        let first = ReconcileMatcher.match(events: pending, messages: [reply(15), reply(10)], owner: owner)
        XCTAssertEqual(first[older], .superseded)
        XCTAssertEqual(first[newer], .matched(reply(10)))
        let sticker = ChatMessage(id: "sticker", chatId: "group", senderId: "me", senderName: "", senderType: "user",
                                  msgType: "sticker", text: "[Sticker]", createdAt: start.timeIntervalSince1970 + 8)
        let mixed = ReconcileMatcher.match(events: pending, messages: [reply(15), sticker, reply(10)], owner: owner)
        XCTAssertEqual(mixed[newer], .matched(reply(10)))
        let laterBatch = ReconcileMatcher.match(events: [pending[0]], messages: [reply(15), reply(10)], owner: owner, consumed: ["r10"])
        XCTAssertEqual(laterBatch[older], .superseded)
        store.recordPillClicked(eventId: older, chosenIndex: 0, chosenText: "ok", shiftUsed: false, chosenAt: start.addingTimeInterval(7))
        pending = store.fetchPendingReconciliation()
        XCTAssertEqual(ReconcileMatcher.match(events: pending, messages: [reply(10)], owner: owner)[older], .matched(reply(10)))
        for seconds in [299, 300] {
            let date = start.addingTimeInterval(Double(seconds))
            let result = ReconcileMatcher.match(events: pending, messages: [], owner: owner, now: date)
            XCTAssertEqual(result[older], seconds == 299 ? .pending : .selectedUnverified)
            XCTAssertEqual(store.markReconciled(eventId: older, actualSentText: nil, reconciledAt: date),
                           seconds == 299 ? .pending : .selectedUnverified)
        }
        var ids: [String] = []
        for i in 1...5 {
            let event = try shown(store, "pair\(i)", at: start.addingTimeInterval(Double(i * 5)))
            store.recordPillClicked(eventId: event, chosenIndex: 0, chosenText: "ok", shiftUsed: false,
                                    chosenAt: start.addingTimeInterval(Double(i * 5 + 1)))
            ids.append(event)
        }
        let matched = ReconcileMatcher.match(events: store.fetchPendingReconciliation(),
                                            messages: (1...5).reversed().map { reply($0 * 5 + 3) }, owner: owner)
        for (i, id) in ids.enumerated() { XCTAssertEqual(matched[id], .matched(reply((i + 1) * 5 + 3))) }
    }

    func testLegacyReclassificationBacksUpOnce() throws {
        let url = try tempDatabase()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
        CREATE TABLE prediction_events(event_id TEXT PRIMARY KEY, shown_at REAL, chat_id TEXT, last_incoming_msg_id TEXT,
            policy_version INTEGER, outcome TEXT, chosen_index INTEGER, similarity REAL, actual_sent_text TEXT);
        INSERT INTO prediction_events VALUES ('a', 1, 'g', 'x', 1, 'editedHit', 0, 0.75, NULL),
            ('b', 2, 'g', 'y', 1, 'editedHit', 0, 0.1, 'no');
        """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        func backups() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("telemetry.backup-") && $0.pathExtension == "sqlite3" }
        }
        _ = TelemetryStore(dbURL: url)
        let backup = try XCTUnwrap(backups().first)
        XCTAssertEqual(try query(backup, "SELECT count(*) FROM prediction_events WHERE outcome='editedHit'"), "2")
        XCTAssertEqual(try query(url, "SELECT outcome FROM prediction_events WHERE event_id='a'"), "selectedUnverified")
        XCTAssertEqual(try query(url, "SELECT outcome FROM prediction_events WHERE event_id='b'"), "shortMiss")
        _ = TelemetryStore(dbURL: url)
        XCTAssertEqual(try backups().count, 1)
        XCTAssertEqual(try query(url, "PRAGMA user_version"), "1")
    }

    private func key(_ id: Int, thread: String? = nil) -> ImpressionGate.Key {
        .init(chatId: "group", threadId: thread, lastIncomingMsgId: "m\(id)")
    }

    func testThreadMentionAndManual() {
        let policy = EffectiveChatPolicy(suppressInGroupUnlessMentioned: true)
        for (mention, manual, allowed) in [(false, false, false), (true, false, true), (false, true, true)] {
            XCTAssertEqual(StrategyPolicy.shouldAutoTrigger(effectivePolicy: policy, chatType: "thread",
                                                           isOwnerMentioned: mention, manual: manual), allowed)
        }
    }

    func testImpressionCapDismissalAndLRU() {
        var gate = ImpressionGate()
        gate.shown(key(1), manual: true)
        for _ in 0..<2 {
            XCTAssertNil(gate.rejection(key(1), manual: false))
            gate.shown(key(1), manual: false)
        }
        XCTAssertEqual(gate.rejection(key(1), manual: false), .messageCap)
        XCTAssertNil(gate.rejection(key(1), manual: true))
        gate.dismiss(key(2))
        gate.shown(key(2, thread: "other"), manual: false)
        XCTAssertEqual(gate.rejection(key(2), manual: false), .dismissedMessage)
        XCTAssertNil(gate.rejection(key(2), manual: true))
        XCTAssertNil(gate.rejection(key(3), manual: false))
        for i in 3...499 { gate.dismiss(key(i)) }
        XCTAssertEqual(gate.rejection(key(1), manual: false), .messageCap)
        gate.dismiss(key(500))
        XCTAssertNil(gate.rejection(key(2, thread: "other"), manual: false))
    }

    func testQuietStreaksAndResets() {
        let policy = EffectiveChatPolicy()
        var tracker = ChatQuietTracker()
        let now = Date()
        func quiet(_ i: Int, manual: Bool = false, mention: Bool = false, offset: Double = 0) -> Bool {
            tracker.isQuiet(key(i), chatId: "group", chatType: "group", policy: policy,
                            mentioned: mention, manual: manual, now: now.addingTimeInterval(offset))
        }
        for i in 1...4 {
            XCTAssertFalse(quiet(i))
            tracker.shown(key(i), chatId: "group", chatType: "group", policy: policy)
        }
        XCTAssertTrue(quiet(5))
        XCTAssertTrue(quiet(5, offset: 43199))
        XCTAssertFalse(quiet(5, offset: 43200))
        for i in 1...4 {
            for j in 1...2 {
                let k = key(j, thread: "t\(j)")
                tracker.shown(k, chatId: "group", chatType: "thread", policy: policy)
                tracker.record(.dismissed, key: k, chatId: "group", policy: policy, now: now)
                XCTAssertEqual(quiet(6), j == 2)
            }
            switch i {
            case 1: tracker.record(.adopted, key: key(6), chatId: "group", policy: policy)
            case 2: tracker.record(.replied, key: key(6), chatId: "group", policy: policy)
            case 3: XCTAssertFalse(quiet(6, manual: true))
            default: XCTAssertFalse(quiet(6, mention: true))
            }
            XCTAssertFalse(quiet(6))
        }
    }

    func testQuietDisabledAndPrivate() {
        for (global, local, type) in [(false, true, "group"), (true, false, "thread"), (true, true, "p2p")] {
            let p = StrategyPolicy(triggerPolicy: .init(quietModeEnabled: global, quietAfterDismisses: 1),
                                   perChatOverrides: ["group": .init(quietModeEnabled: local)])
                .effectivePolicy(forChatId: "group", chatName: "")
            var tracker = ChatQuietTracker()
            tracker.shown(key(1), chatId: "group", chatType: type, policy: p)
            tracker.record(.dismissed, key: key(1), chatId: "group", policy: p)
            XCTAssertFalse(tracker.isQuiet(key(2), chatId: "group", chatType: type, policy: p, mentioned: false, manual: false))
        }
    }

    func testOldPolicyAndQuietClamping() throws {
        let json = #"{"version":9,"triggerPolicy":{"cooldownSeconds":9},"perChatOverrides":{"g":{"suppressInGroupUnlessMentioned":true}}}"#
        var p = try JSONDecoder().decode(StrategyPolicy.self, from: Data(json.utf8))
        XCTAssertTrue(p.triggerPolicy.quietModeEnabled)
        XCTAssertEqual(p.triggerPolicy.quietAfterDismisses, 2)
        XCTAssertEqual(p.triggerPolicy.quietAfterIgnores, 4)
        XCTAssertNil(p.perChatOverrides["g"]?.quietModeEnabled)
        p.triggerPolicy.quietAfterDismisses = 0
        p.triggerPolicy.quietAfterIgnores = 12
        XCTAssertEqual(p.sanitized().triggerPolicy.quietAfterDismisses, 1)
        XCTAssertEqual(p.sanitized().triggerPolicy.quietAfterIgnores, 10)
    }

    func testAtomicEditArrayDecodingReverseAlphabeticalOrderAndRoundTrip() throws {
        // Reproduces 2026-12-14 exact scenario: suppressInGroupUnlessMentioned (#17) -> quietAfterIgnores (#12) -> perChatOverrides (#9)
        // plus reverse-alphabetical nested fields: reactionSensitivity -> preferredEmojis -> toneNote
        let json = """
        {
          "shouldUpdate": true,
          "globalEdits": [
            {
              "field": "suppressInGroupUnlessMentioned",
              "value": "true",
              "values": [],
              "reason": "全局开启群@门控压降94%没回复率"
            },
            {
              "field": "quietAfterIgnores",
              "value": "3",
              "values": [],
              "reason": "连续无视3次即自动安静"
            }
          ],
          "chatEdits": [
            {
              "chatId": "oc_demo_dm_01",
              "chatName": "Bob Chen (陈博)",
              "field": "reactionSensitivity",
              "value": "proactive",
              "values": [],
              "reason": "高频私聊提高表情灵敏度"
            },
            {
              "chatId": "oc_demo_dm_01",
              "chatName": "Bob Chen (陈博)",
              "field": "preferredEmojis",
              "value": "",
              "values": ["LAUGH", "THUMBSUP", "OK", "Get"],
              "reason": "补充高频私聊表情偏好"
            },
            {
              "chatId": "oc_demo_dm_01",
              "chatName": "Bob Chen (陈博)",
              "field": "toneNote",
              "value": "熟人私聊，轻松接梗不端着",
              "values": [],
              "reason": "减少闲聊过度发散"
            }
          ],
          "rationale": "开启全局群@门控、收紧无视安静阈值至3，并为高频私聊定制表情与口吻。",
          "expectedLift": "没回复率降至60%以下",
          "confidence": "high"
        }
        """
        let current = StrategyPolicy()
        let decoded = try JSONDecoder().decode(PolicyProposal.self, from: Data(json.utf8))
        let review = StrategyExpertEngine.validateProposalStructure(decoded, current: current)
        XCTAssertTrue(review.valid, "Expected valid review, got errors: \(review.errors)")
        XCTAssertTrue(review.errors.isEmpty)
        XCTAssertEqual(review.candidate.triggerPolicy.suppressInGroupUnlessMentioned, true)
        XCTAssertEqual(review.candidate.triggerPolicy.quietAfterIgnores, 3)
        let chat = try XCTUnwrap(review.candidate.perChatOverrides["oc_demo_dm_01"])
        XCTAssertEqual(chat.chatName, "Bob Chen (陈博)")
        XCTAssertEqual(chat.reactionSensitivity, .proactive)
        XCTAssertEqual(chat.preferredEmojis, ["LAUGH", "THUMBSUP", "OK", "Get"])
        XCTAssertEqual(chat.toneNote, "熟人私聊，轻松接梗不端着")
        // Verify existing toneDirectives were NOT touched or cleared
        XCTAssertEqual(review.candidate.promptPolicy.toneDirectives, current.sanitized().promptPolicy.toneDirectives)
        // Verify each sub-field got its own specific reason in UI diff lines
        XCTAssertTrue(review.rationale.contains("全局开启群@门控压降94%没回复率"))
        XCTAssertTrue(review.rationale.contains("连续无视3次即自动安静"))
        XCTAssertTrue(review.rationale.contains("高频私聊提高表情灵敏度"))
        XCTAssertTrue(review.rationale.contains("补充高频私聊表情偏好"))
        XCTAssertTrue(review.rationale.contains("减少闲聊过度发散"))

        // Round-trip persistence (encode to DB JSON -> decode back) preserves full validity & diffs
        let reencoded = try JSONEncoder().encode(decoded)
        let reloaded = try JSONDecoder().decode(PolicyProposal.self, from: reencoded)
        let reloadedReview = StrategyExpertEngine.validateProposalStructure(reloaded, current: current)
        XCTAssertTrue(reloadedReview.valid, "Reloaded review errors: \(reloadedReview.errors)")
        XCTAssertEqual(reloadedReview.differences, review.differences)
    }

    func testAtomicEditArrayValidationErrorsAndEmptyListProtection() throws {
        // 1. Empty list / bad emoji / bad int / duplicate field must fail validation
        let badJSON = """
        {
          "shouldUpdate": true,
          "globalEdits": [
            { "field": "toneDirectives", "value": "", "values": [], "reason": "误填为空" },
            { "field": "quietAfterIgnores", "value": "not-an-int", "values": [], "reason": "坏数字" },
            { "field": "suppressInGroupUnlessMentioned", "value": "true", "values": [], "reason": "r1" },
            { "field": "suppressInGroupUnlessMentioned", "value": "false", "values": [], "reason": "r2" }
          ],
          "chatEdits": [
            { "chatId": "oc_1", "chatName": "A", "field": "preferredEmojis", "value": "", "values": ["FAKE_EMOJI"], "reason": "坏表情" }
          ],
          "rationale": "bad",
          "expectedLift": "",
          "confidence": "low"
        }
        """
        let current = StrategyPolicy(
            perChatOverrides: [
                "oc_1": ChatPolicyOverride(chatName: "A", extraAvoidPhrases: ["套话"], preferredEmojis: ["LAUGH", "OK"])
            ]
        )
        let decoded = try JSONDecoder().decode(PolicyProposal.self, from: Data(badJSON.utf8))
        let review = StrategyExpertEngine.validateProposalStructure(decoded, current: current)
        XCTAssertFalse(review.valid)
        XCTAssertTrue(review.errors.contains(where: { $0.contains("toneDirectives") && $0.contains("不能为空列表") }))
        XCTAssertTrue(review.errors.contains(where: { $0.contains("quietAfterIgnores") && $0.contains("整数") }))
        XCTAssertTrue(review.errors.contains(where: { $0.contains("suppressInGroupUnlessMentioned") && $0.contains("重复") }))
        XCTAssertTrue(review.errors.contains(where: { $0.contains("FAKE_EMOJI") }))

        // 2. applyProposal itself must NEVER wipe existing lists when handed empty arrays
        let wipePatch = PolicyPatch(
            toneDirectives: [],
            avoidPhrases: [],
            intentPresets: [],
            preferredReactionEmojis: [],
            reactionTriggerHints: [],
            perChatOverrides: [
                PerChatOverridePatch(chatId: "oc_1", chatName: "A", extraAvoidPhrases: [], preferredEmojis: [])
            ]
        )
        let applied = StrategyExpertEngine.applyProposal(
            PolicyProposal(shouldUpdate: true, rationale: "", expectedLift: "", confidence: "low", patch: wipePatch),
            to: current
        )
        XCTAssertEqual(applied.promptPolicy.toneDirectives, current.sanitized().promptPolicy.toneDirectives)
        XCTAssertEqual(applied.promptPolicy.avoidPhrases, current.sanitized().promptPolicy.avoidPhrases)
        XCTAssertEqual(applied.reactionPolicy.preferredEmojis, current.sanitized().reactionPolicy.preferredEmojis)
        XCTAssertEqual(applied.reactionPolicy.triggerHints, current.sanitized().reactionPolicy.triggerHints)
        XCTAssertEqual(applied.perChatOverrides["oc_1"]?.preferredEmojis, ["LAUGH", "OK"])
        XCTAssertEqual(applied.perChatOverrides["oc_1"]?.extraAvoidPhrases, ["套话"])
    }

    func testDiagnosisResponseSchemaHasZeroOptionalPropertiesAndEditArraysBeforeRationale() throws {
        let data = try GeminiClient.buildStrategyDiagnosisRequestBody(
            model: "gemini-4-neon",
            systemInstruction: "sys",
            userPrompt: "usr"
        )
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let genCfg = try XCTUnwrap(root["generationConfig"] as? [String: Any])
        let schema = try XCTUnwrap(genCfg["responseSchema"] as? [String: Any])

        // Recursively assert every OBJECT node has 0 optional properties, propertyOrdering == required, and no minimum/maximum
        func verifySchemaNode(_ node: [String: Any], path: String) {
            XCTAssertNil(node["minimum"], "\(path) should not use minimum constraint in responseSchema")
            XCTAssertNil(node["maximum"], "\(path) should not use maximum constraint in responseSchema")
            if (node["type"] as? String) == "OBJECT" {
                let props = (node["properties"] as? [String: Any]) ?? [:]
                let req = (node["required"] as? [String]) ?? []
                let ordering = (node["propertyOrdering"] as? [String]) ?? []
                XCTAssertEqual(Set(props.keys), Set(req), "\(path) must have zero optional properties")
                XCTAssertEqual(ordering, req, "\(path) propertyOrdering must match required order")
                for (k, v) in props {
                    if let child = v as? [String: Any] {
                        verifySchemaNode(child, path: "\(path).\(k)")
                    }
                }
            } else if (node["type"] as? String) == "ARRAY", let items = node["items"] as? [String: Any] {
                verifySchemaNode(items, path: "\(path)[]")
            }
        }
        verifySchemaNode(schema, path: "root")

        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        let proposal = try XCTUnwrap(props["policyProposal"] as? [String: Any])
        let proposalOrdering = try XCTUnwrap(proposal["propertyOrdering"] as? [String])
        XCTAssertFalse(proposalOrdering.contains("patch"), "Legacy 19-optional-key patch object must not be in responseSchema")
        let globalIdx = try XCTUnwrap(proposalOrdering.firstIndex(of: "globalEdits"))
        let chatIdx = try XCTUnwrap(proposalOrdering.firstIndex(of: "chatEdits"))
        let rationaleIdx = try XCTUnwrap(proposalOrdering.firstIndex(of: "rationale"))
        XCTAssertLessThan(globalIdx, rationaleIdx)
        XCTAssertLessThan(chatIdx, rationaleIdx)
    }
}
