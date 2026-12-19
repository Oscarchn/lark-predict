import Foundation
import SQLite3
import XCTest
@testable import LarkPredictCore

final class ReliabilityAndAttributionTests: XCTestCase {
    // MARK: - ENG-002: Smart Group Burst Debounce

    func testBurstDebouncePolicyDelays() {
        // Chat switch is always instantaneous
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: true, chatType: "group", isOwnerMentioned: false, isPredictionInFlight: true),
            0
        )
        // P2P chats stay snappy
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "p2p", isOwnerMentioned: false, isPredictionInFlight: false),
            200
        )
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "single", isOwnerMentioned: false, isPredictionInFlight: true),
            550
        )
        // Direct @mention in group bypasses burst wait
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "group", isOwnerMentioned: true, isPredictionInFlight: false),
            200
        )
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "group", isOwnerMentioned: true, isPredictionInFlight: true),
            550
        )
        // Group/thread non-mention bursts debounce to let rapid messages settle
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "group", isOwnerMentioned: false, isPredictionInFlight: false),
            1200
        )
        XCTAssertEqual(
            BurstDebouncePolicy.delayMilliseconds(isChatSwitch: false, chatType: "thread", isOwnerMentioned: false, isPredictionInFlight: true),
            1500
        )
    }

    func testBurstDebounceOwnerMentionDetection() {
        let owner = OwnerProfile(selfId: "ou_test", selfName: "Alex Chen", selfAliases: ["Alex", "小A", "X"])

        XCTAssertTrue(BurstDebouncePolicy.detectOwnerMention(in: ["普通消息", "@Alex 看下这个问题"], owner: owner))
        XCTAssertTrue(BurstDebouncePolicy.detectOwnerMention(in: ["@所有人 请今天下班前确认"], owner: owner))
        XCTAssertTrue(BurstDebouncePolicy.detectOwnerMention(in: ["@All please review"], owner: owner))
        XCTAssertTrue(BurstDebouncePolicy.detectOwnerMention(in: ["麻烦 @小a 确认一下"], owner: owner))
        // 1-char alias "X" is ignored to avoid false positives; older line beyond suffix(2) is ignored
        XCTAssertFalse(BurstDebouncePolicy.detectOwnerMention(in: ["@Alex 老消息", "消息2", "消息3"], owner: owner))
        XCTAssertFalse(BurstDebouncePolicy.detectOwnerMention(in: ["随便聊聊 @X"], owner: owner))
    }

    // MARK: - ER-2026-03: Draft Adoption Lifecycle Tracker

    func testDraftAdoptionTrackerAbandonVsEnterSend() {
        var tracker = DraftAdoptionTracker()
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)

        // 1. Fill mode -> draft appears -> cleared without Enter -> abandoned
        tracker.beginTracking(eventId: "ev-abandon", chatKey: "ProjectGroup", pastedText: "好的我马上看", at: t0)
        // Empty before paste lands within grace window stays tracking
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ProjectGroup", at: t0.addingTimeInterval(0.1)), .stayTracking)
        // Draft appears
        XCTAssertEqual(tracker.observeDraft("好的我马上看", chatKey: "ProjectGroup", at: t0.addingTimeInterval(0.2)), .stayTracking)
        // User deletes draft without pressing Enter
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ProjectGroup", at: t0.addingTimeInterval(1.0)), .abandoned(eventId: "ev-abandon"))
        XCTAssertNil(tracker.activeEventId)

        // 2. Fill mode -> draft appears -> Enter pressed -> cleared -> likelySent
        tracker.beginTracking(eventId: "ev-sent", chatKey: "ProjectGroup", pastedText: "收到", at: t0)
        XCTAssertEqual(tracker.observeDraft("收到，晚点发你", chatKey: "ProjectGroup", at: t0.addingTimeInterval(0.3)), .stayTracking)
        tracker.noteEnterPressed(chatKey: "ProjectGroup", at: t0.addingTimeInterval(2.0))
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ProjectGroup", at: t0.addingTimeInterval(2.4)), .likelySent(eventId: "ev-sent"))
        XCTAssertNil(tracker.activeEventId)

        // 3. Switching chats clears tracking WITHOUT falsely marking abandoned (Feishu keeps drafts per chat)
        tracker.beginTracking(eventId: "ev-switch", chatKey: "ChatA", pastedText: "收到", at: t0)
        XCTAssertEqual(tracker.observeDraft("收到", chatKey: "ChatA", at: t0.addingTimeInterval(0.2)), .stayTracking)
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ChatB", at: t0.addingTimeInterval(1.2)), .cleared)
        XCTAssertNil(tracker.activeEventId)

        // 4. Stale Enter (draft stayed non-empty > 2.5s after Enter) does not mask later abandonment
        tracker.beginTracking(eventId: "ev-stale-enter", chatKey: "ChatA", pastedText: "第一行", at: t0)
        XCTAssertEqual(tracker.observeDraft("第一行", chatKey: "ChatA", at: t0.addingTimeInterval(0.2)), .stayTracking)
        tracker.noteEnterPressed(chatKey: "ChatA", at: t0.addingTimeInterval(1.0))
        // Draft still present 4s later -> stale Enter cleared
        XCTAssertEqual(tracker.observeDraft("第一行\n第二行", chatKey: "ChatA", at: t0.addingTimeInterval(5.0)), .stayTracking)
        // User then clears everything without pressing Enter -> abandoned
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ChatA", at: t0.addingTimeInterval(6.0)), .abandoned(eventId: "ev-stale-enter"))

        // 5. Paste never appears within 3s -> expires cleanly
        tracker.beginTracking(eventId: "ev-nopaste", chatKey: "ChatA", pastedText: "收到", at: t0)
        XCTAssertEqual(tracker.observeDraft("", chatKey: "ChatA", at: t0.addingTimeInterval(3.5)), .expired)
    }

    // MARK: - TelemetryStore: Stage Timings, Legacy DB Migration & Draft Abandoned

    func testTelemetryStageTimingsMigrationAggregationAndNeonPrompt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-stage-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("telemetry.sqlite3")

        // Create a pre-migration DB missing context_ms / visual_ms / llm_ms / reaction_ms
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let legacySchema = """
        CREATE TABLE prediction_events (
            event_id TEXT PRIMARY KEY,
            shown_at REAL NOT NULL,
            policy_version INTEGER NOT NULL,
            chat_id TEXT NOT NULL,
            chat_name TEXT NOT NULL,
            chat_type TEXT NOT NULL,
            trigger_source TEXT NOT NULL,
            last_incoming_msg_id TEXT NOT NULL,
            incoming_snippet TEXT NOT NULL,
            pills_json TEXT NOT NULL,
            latency_ms INTEGER NOT NULL,
            model_name TEXT NOT NULL,
            chosen_index INTEGER,
            chosen_text TEXT,
            shift_used INTEGER NOT NULL DEFAULT 0,
            explicit_dismissed INTEGER NOT NULL DEFAULT 0,
            actual_sent_text TEXT,
            actual_sent_is_long_form INTEGER NOT NULL DEFAULT 0,
            similarity REAL,
            outcome TEXT NOT NULL DEFAULT 'pending',
            reconciled_at REAL
        );
        INSERT INTO prediction_events (
            event_id, shown_at, policy_version, chat_id, chat_name, chat_type,
            trigger_source, last_incoming_msg_id, incoming_snippet, pills_json,
            latency_ms, model_name, outcome
        ) VALUES (
            'legacy-row', \(Date().timeIntervalSince1970 - 60), 1, 'oc_legacy', 'LegacyChat', 'group',
            'auto-live', 'om_legacy', 'hi', '["收到"]', 1800, 'gemini-4-hydrogen', 'silentIgnore'
        );
        PRAGMA user_version = 1;
        """
        XCTAssertEqual(sqlite3_exec(rawDB, legacySchema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // Opening TelemetryStore must idempotently migrate the 4 stage latency columns
        let store = TelemetryStore(dbURL: dbURL)
        let now = Date()

        let ev1 = try XCTUnwrap(store.recordShown(
            eventId: "ev-stage-1",
            shownAt: now.addingTimeInterval(-30),
            policyVersion: 2,
            chatId: "oc_1",
            chatName: "TeamChat",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_1",
            incomingText: "发版好了吗？",
            pills: ["好了", "马上"],
            shownReactions: ["OK"],
            latencyMs: 2000,
            modelName: "gemini-4-hydrogen",
            stageTimings: PredictionStageTimings(contextMs: 300, visualMs: 200, llmMs: 1500, reactionMs: nil)
        ))
        // Late reaction track updates reaction_ms
        store.updateShownReactions(eventId: ev1, shownReactions: ["OK", "THUMBSUP"], reactionMs: 600)

        _ = try XCTUnwrap(store.recordShown(
            eventId: "ev-stage-2",
            shownAt: now.addingTimeInterval(-20),
            policyVersion: 2,
            chatId: "oc_1",
            chatName: "TeamChat",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_2",
            incomingText: "明早开会？",
            pills: ["可以", "十点行吗"],
            shownReactions: ["THUMBSUP"],
            latencyMs: 1600,
            modelName: "gemini-4-hydrogen",
            stageTimings: PredictionStageTimings(contextMs: 500, visualMs: nil, llmMs: 1100, reactionMs: 400)
        ))

        let summary = store.buildSummary(activePolicyVersion: 2, now: now)
        // Legacy row has NULL stage columns, so averages only consider non-NULL rows:
        // context: (300 + 500)/2 = 400, visual: 200/1 = 200, llm: (1500 + 1100)/2 = 1300, reaction: (600 + 400)/2 = 500
        XCTAssertEqual(summary.avgContextMs, 400)
        XCTAssertEqual(summary.avgVisualMs, 200)
        XCTAssertEqual(summary.avgLlmMs, 1300)
        XCTAssertEqual(summary.avgReactionMs, 500)

        let prompt = StrategyExpertEngine.buildDiagnosisUserPrompt(
            summary: summary,
            policy: StrategyPolicy(version: 2),
            owner: OwnerProfile(selfName: "TestUser"),
            triggerReason: "manual"
        )
        XCTAssertTrue(prompt.contains("上下文 400ms"))
        XCTAssertTrue(prompt.contains("截图 200ms"))
        XCTAssertTrue(prompt.contains("文本模型 1300ms"))
        XCTAssertTrue(prompt.contains("表情轨 500ms"))
    }

    func testTelemetryRecordDraftAbandonedGuards() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-abandon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(dbURL: dir.appendingPathComponent("telemetry.sqlite3"))
        let now = Date()

        // 1. Fill-mode clicked pill -> recordDraftAbandoned transitions pending -> selectedThenAbandoned
        let fillId = try XCTUnwrap(store.recordShown(
            eventId: "ev-fill",
            shownAt: now.addingTimeInterval(-10),
            policyVersion: 3,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_10",
            incomingText: "看下文档",
            pills: ["收到我看下"],
            latencyMs: 900,
            modelName: "gemini-4-hydrogen"
        ))
        store.recordPillClicked(eventId: fillId, chosenIndex: 0, chosenText: "收到我看下", shiftUsed: false)
        XCTAssertTrue(store.recordDraftAbandoned(eventId: fillId, abandonedAt: now))
        // Idempotent: second call returns false because row is no longer pending
        XCTAssertFalse(store.recordDraftAbandoned(eventId: fillId, abandonedAt: now))

        // 2. Shift-sent event must NEVER be marked abandoned
        let sendId = try XCTUnwrap(store.recordShown(
            eventId: "ev-send",
            shownAt: now.addingTimeInterval(-10),
            policyVersion: 3,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_11",
            incomingText: "确认下",
            pills: ["没问题"],
            latencyMs: 900,
            modelName: "gemini-4-hydrogen"
        ))
        store.recordPillClicked(eventId: sendId, chosenIndex: 0, chosenText: "没问题", shiftUsed: true)
        XCTAssertFalse(store.recordDraftAbandoned(eventId: sendId, abandonedAt: now))

        // 3. Unclicked event must NOT be marked abandoned
        let unclickedId = try XCTUnwrap(store.recordShown(
            eventId: "ev-unclicked",
            shownAt: now.addingTimeInterval(-10),
            policyVersion: 3,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_12",
            incomingText: "午饭吃啥",
            pills: ["随便"],
            latencyMs: 900,
            modelName: "gemini-4-hydrogen"
        ))
        XCTAssertFalse(store.recordDraftAbandoned(eventId: unclickedId, abandonedAt: now))

        let summary = store.buildSummary(activePolicyVersion: 3, now: now)
        XCTAssertEqual(summary.selectedThenAbandonedCount, 1)
    }

    // MARK: - OpenRouter Continuation + Reaction Token Headroom

    func testOpenRouterContinuationRequestParsingAndTokenHeadroom() throws {
        let rxData = try OpenRouterClient.buildReactionRequestBody(
            model: LarkPredictConfig.openRouterMuseEmberFreeModel,
            systemInstruction: "sys",
            userPrompt: "usr"
        )
        let rxRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: rxData) as? [String: Any])
        XCTAssertEqual(rxRoot["max_tokens"] as? Int, 1024)

        let contData = try OpenRouterClient.buildContinuationRequestBody(
            model: LarkPredictConfig.openRouterMuseEmberFreeModel,
            systemInstruction: PromptBuilder.buildContinuationSystemInstruction(
                owner: OwnerProfile(selfName: "Alex"),
                styleSamples: ["收到，我马上看"],
                chatToneNote: "群内偏干脆"
            ),
            userPrompt: "草稿：明天下午"
        )
        let contRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: contData) as? [String: Any])
        XCTAssertEqual(contRoot["max_tokens"] as? Int, 512)
        let rf = try XCTUnwrap(contRoot["response_format"] as? [String: Any])
        let js = try XCTUnwrap(rf["json_schema"] as? [String: Any])
        XCTAssertEqual(js["strict"] as? Bool, true)
        let messages = try XCTUnwrap(contRoot["messages"] as? [[String: Any]])
        let sysContent = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(sysContent.contains("收到，我马上看"))
        XCTAssertTrue(sysContent.contains("群内偏干脆"))

        let fakeResp = """
        {"choices":[{"message":{"role":"assistant","content":"```json\\n{\\"continuation\\":\\"三点我同步下进度\\"}\\n```"}}],"usage":{"prompt_tokens":80,"completion_tokens":14}}
        """
        let parsed = try OpenRouterClient.parseChatCompletionsContinuationEnvelope(from: Data(fakeResp.utf8))
        XCTAssertEqual(parsed.continuation, "三点我同步下进度")
        XCTAssertEqual(parsed.promptTokens, 80)
        XCTAssertEqual(parsed.candidateTokens, 14)
    }

    // MARK: - Gemini 4 Token Headroom & MAX_TOKENS Truncation Handling

    func testGeminiTokenHeadroomAndMaxTokensError() throws {
        let diagData = try GeminiClient.buildStrategyDiagnosisRequestBody(
            model: "gemini-4-neon",
            systemInstruction: "sys",
            userPrompt: "usr"
        )
        let diagRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: diagData) as? [String: Any])
        let diagGen = try XCTUnwrap(diagRoot["generationConfig"] as? [String: Any])
        XCTAssertEqual(diagGen["maxOutputTokens"] as? Int, 65536)
        let thinking = try XCTUnwrap(diagGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking["thinkingLevel"] as? String, "HIGH")

        let rxData = try GeminiClient.buildReactionRequestBody(
            model: "gemini-3.5-flash-lite",
            systemInstruction: "sys",
            userPrompt: "usr"
        )
        let rxRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: rxData) as? [String: Any])
        let rxGen = try XCTUnwrap(rxRoot["generationConfig"] as? [String: Any])
        XCTAssertEqual(rxGen["maxOutputTokens"] as? Int, 1024)

        // Truncated JSON with finishReason=MAX_TOKENS must throw .truncatedMaxTokens
        let truncatedDiag = """
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"{\\"healthAssessment\\":\\"良好\\",\\"summary\\":\\"被截断"}]}}]}
        """
        XCTAssertThrowsError(try GeminiClient.parseStrategyDiagnosisEnvelope(from: Data(truncatedDiag.utf8))) { err in
            XCTAssertEqual(err as? GeminiClientError, .truncatedMaxTokens)
        }

        // Thought-only candidate with finishReason=MAX_TOKENS must NOT treat thinking text as JSON; must throw .truncatedMaxTokens
        let thoughtOnlyDiag = """
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"thought":true,"text":"Let me think deeply about this..."}]}}]}
        """
        XCTAssertThrowsError(try GeminiClient.parseStrategyDiagnosisEnvelope(from: Data(thoughtOnlyDiag.utf8))) { err in
            XCTAssertEqual(err as? GeminiClientError, .truncatedMaxTokens)
        }

        let truncatedRx = """
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"{\\"reactions\\":[{\\"emojiType\\":\\"OK"}]}}]}
        """
        XCTAssertThrowsError(try GeminiClient.parseReactionsEnvelope(from: Data(truncatedRx.utf8))) { err in
            XCTAssertEqual(err as? GeminiClientError, .truncatedMaxTokens)
        }
    }

    // MARK: - Shift Hotkey / AdoptPolicy Parity Matrix

    func testAdoptPolicyShiftHotkeyMatrix() {
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .fill, shiftHeld: false, shiftClickSendEnabled: false))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .fill, shiftHeld: true, shiftClickSendEnabled: false))
        XCTAssertTrue(AdoptPolicy.shouldSend(action: .fill, shiftHeld: true, shiftClickSendEnabled: true))
        XCTAssertTrue(AdoptPolicy.shouldSend(action: .send, shiftHeld: false, shiftClickSendEnabled: false))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .send, shiftHeld: true, shiftClickSendEnabled: false))
    }

    // MARK: - Round 2: SuggestionSanitizer, RecentSelfSendGuard, Negative Cache & Main-to-Thread Reconcile

    func testSuggestionSanitizerCleansDeduplicatesFiltersEchoAndSoftClamps() {
        let raw: [ReplySuggestion] = [
            ReplySuggestion(id: "1", label: "【确认】", text: "1. 「好的，我马上看」"),
            ReplySuggestion(id: "2", label: "确认", text: "好的我马上看"),
            ReplySuggestion(id: "3", label: "", text: "明天下午三点方便对齐一下吗"),
            ReplySuggestion(id: "4", label: "推进进度说明很长标签", text: "- 可以，\n三点会议室见"),
            ReplySuggestion(id: "5", label: "详情", text: "好的收到，我先核对下线上指标和日志情况，稍后把完整排查结论发到群里同步大家确认一下吧。"),
        ]

        let sanitized = SuggestionSanitizer.sanitize(
            raw,
            maxReplyChars: 25,
            incomingText: "明天下午三点方便对齐一下吗？",
            limit: 3
        )
        XCTAssertEqual(sanitized.count, 3)
        XCTAssertEqual(sanitized[0].label, "确认")
        XCTAssertEqual(sanitized[0].text, "好的，我马上看")
        XCTAssertEqual(sanitized[1].label, "推进进度说明")
        XCTAssertEqual(sanitized[1].text, "可以， 三点会议室见")
        XCTAssertTrue(sanitized[2].text.count <= 35, "Overlong reply must be soft-clamped within hardCap (35)")
        XCTAssertFalse(sanitized[2].text.contains("\n"))

        // If every suggestion echoes the incoming text, fallback keeps the cleaned list rather than returning empty
        let onlyEcho = SuggestionSanitizer.sanitize(
            [ReplySuggestion(id: "e1", label: "确认", text: "明天下午三点对齐")],
            maxReplyChars: 25,
            incomingText: "明天下午三点对齐",
            limit: 3
        )
        XCTAssertEqual(onlyEcho.count, 1)
    }

    func testRecentSelfSendGuardMatchesOwnTailAndClearsOnColleagueReply() {
        var guardState = RecentSelfSendGuard()
        let t0 = Date(timeIntervalSince1970: 1_766_100_000)

        guardState.noteSent(chatKey: "ProjectGroup", draftText: "好的，我马上看！", at: t0)

        // Exact normalized match within 3s skips redundant lark-cli fetch
        XCTAssertTrue(
            guardState.matchesJustSentTail(
                chatKey: "ProjectGroup",
                visibleMessages: ["ProjectGroup", "同事：帮看下", "好的我马上看"],
                chatName: "ProjectGroup",
                at: t0.addingTimeInterval(0.4)
            )
        )

        // Colleague replies quickly with different text -> returns false and clears guard
        XCTAssertFalse(
            guardState.matchesJustSentTail(
                chatKey: "ProjectGroup",
                visibleMessages: ["好的我马上看", "谢谢辛苦啦"],
                chatName: "ProjectGroup",
                at: t0.addingTimeInterval(0.8)
            )
        )

        // Expired after 3s window -> returns false
        guardState.noteSent(chatKey: "ProjectGroup", draftText: "收到", at: t0)
        XCTAssertFalse(
            guardState.matchesJustSentTail(
                chatKey: "ProjectGroup",
                visibleMessages: ["收到"],
                chatName: "ProjectGroup",
                at: t0.addingTimeInterval(3.5)
            )
        )
    }

    func testContextProviderNegativeCacheDecision() {
        let now: TimeInterval = 1000
        XCTAssertTrue(ContextProvider.shouldSkipNegativeCachedMiss(missedAt: 950, now: now, ttl: 120, forceRefresh: false))
        XCTAssertFalse(ContextProvider.shouldSkipNegativeCachedMiss(missedAt: 950, now: now, ttl: 120, forceRefresh: true))
        XCTAssertFalse(ContextProvider.shouldSkipNegativeCachedMiss(missedAt: 850, now: now, ttl: 120, forceRefresh: false))
        XCTAssertFalse(ContextProvider.shouldSkipNegativeCachedMiss(missedAt: nil, now: now, ttl: 120, forceRefresh: false))
    }

    func testReconcileMatcherMatchesMainChatEventRepliedInsideSpawnedThread() {
        let start = Date(timeIntervalSince1970: 1_766_200_000)
        let owner = OwnerProfile(selfId: "ou_me", selfName: "Alex")

        // Event was shown in the main group chat (threadId == nil) on incoming message `om_root`.
        let mainEvent = PendingReconciliationItem(
            eventId: "ev-main-to-thread",
            shownAt: start,
            chatId: "oc_group",
            chatName: "TeamGroup",
            chatType: "group",
            lastIncomingMsgId: "om_root",
            incomingSnippet: "这个需求能今天合吗？",
            chosenIndex: 0,
            chosenText: "可以，下午合完同步",
            shiftUsed: false,
            explicitDismissed: false,
            pills: ["可以，下午合完同步"],
            shownReactions: ["OK"],
            chosenReactionEmoji: nil,
            reactionUndone: false,
            threadId: nil,
            lastShownAt: start,
            chosenAt: start.addingTimeInterval(2)
        )

        // Incoming message later spawned thread `omt_spawned`, and user replied inside `omt_spawned`.
        let incomingRoot = ChatMessage(
            id: "om_root",
            chatId: "oc_group",
            senderId: "ou_colleague",
            senderName: "Bob",
            senderType: "user",
            msgType: "text",
            text: "这个需求能今天合吗？",
            createdAt: start.timeIntervalSince1970 - 2,
            threadId: "omt_spawned"
        )
        let unrelatedThreadReply = ChatMessage(
            id: "om_other_thread_reply",
            chatId: "oc_group",
            senderId: "ou_me",
            senderName: "Alex",
            senderType: "user",
            msgType: "text",
            text: "另一个话题的回复",
            createdAt: start.timeIntervalSince1970 + 4,
            threadId: "omt_unrelated"
        )
        let spawnedThreadReply = ChatMessage(
            id: "om_spawned_reply",
            chatId: "oc_group",
            senderId: "ou_me",
            senderName: "Alex",
            senderType: "user",
            msgType: "text",
            text: "可以，下午合完同步",
            createdAt: start.timeIntervalSince1970 + 8,
            threadId: "omt_spawned"
        )

        let results = ReconcileMatcher.match(
            events: [mainEvent],
            messages: [incomingRoot, unrelatedThreadReply, spawnedThreadReply],
            owner: owner,
            now: start.addingTimeInterval(100)
        )
        XCTAssertEqual(results[mainEvent.eventId], .matched(spawnedThreadReply))
    }

    // MARK: - Diff-Review Regression Tests

    func testSuggestionSanitizerPreservesTimesDecimalsAndDates() {
        let raw: [ReplySuggestion] = [
            ReplySuggestion(id: "t1", label: "时间", text: "3:30 会议室见"),
            ReplySuggestion(id: "t2", label: "整点", text: "10:00 可以"),
            ReplySuggestion(id: "t3", label: "工期", text: "2.5 小时搞定"),
            ReplySuggestion(id: "t4", label: "排期", text: "12.20 发版"),
            ReplySuggestion(id: "t5", label: "编号", text: "1. 好的收到"),
            ReplySuggestion(id: "t6", label: "顿号", text: "2、没问题"),
            ReplySuggestion(id: "t7", label: "冒号列表", text: "3: 我来跟进"),
            ReplySuggestion(id: "t8", label: "项目符号", text: "- 马上处理"),
        ]
        let sanitized = SuggestionSanitizer.sanitize(raw, maxReplyChars: 30, limit: 8)
        XCTAssertEqual(sanitized.map(\.text), [
            "3:30 会议室见",
            "10:00 可以",
            "2.5 小时搞定",
            "12.20 发版",
            "好的收到",
            "没问题",
            "我来跟进",
            "马上处理",
        ])
    }

    func testTelemetryRecordShownReuseUpdatesLatencyOnLiveRefreshAndPreservesOnCacheReshow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-reuse-lat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(dbURL: dir.appendingPathComponent("telemetry.sqlite3"))
        let now = Date()

        // 1. Track B fast reaction-only impression
        let ev1 = try XCTUnwrap(store.recordShown(
            eventId: "ev-rx-first",
            shownAt: now.addingTimeInterval(-10),
            policyVersion: 2,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "reaction-only",
            lastIncomingMsgId: "om_100",
            incomingText: "发版好了吗",
            pills: [],
            shownReactions: ["OK"],
            latencyMs: 600,
            modelName: "gemini-3.5-flash-lite",
            stageTimings: PredictionStageTimings(contextMs: 200, visualMs: nil, llmMs: nil, reactionMs: 400)
        ))

        // 2. Track A live text refresh reuses the same unacted-on row and updates latency_ms + stage timings
        let ev2 = try XCTUnwrap(store.recordShown(
            eventId: "ev-live-refresh",
            shownAt: now.addingTimeInterval(-8),
            policyVersion: 2,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_100",
            incomingText: "发版好了吗",
            pills: ["好了", "马上发"],
            shownReactions: ["OK"],
            latencyMs: 2200,
            modelName: "gemini-4-hydrogen",
            stageTimings: PredictionStageTimings(contextMs: 200, visualMs: 180, llmMs: 1820, reactionMs: nil)
        ))
        XCTAssertEqual(ev1, ev2)

        // 3. Subsequent cache reshow passes latencyMs = 0 and nil stageTimings -> must preserve 2200ms and stage metrics
        let ev3 = try XCTUnwrap(store.recordShown(
            eventId: "ev-cache-reshow",
            shownAt: now.addingTimeInterval(-3),
            policyVersion: 2,
            chatId: "oc_1",
            chatName: "Group",
            chatType: "group",
            triggerSource: "auto-cache",
            lastIncomingMsgId: "om_100",
            incomingText: "发版好了吗",
            pills: ["好了", "马上发"],
            shownReactions: ["OK"],
            latencyMs: 0,
            modelName: "gemini-4-hydrogen",
            stageTimings: nil
        ))
        XCTAssertEqual(ev1, ev3)

        let summary = store.buildSummary(activePolicyVersion: 2, now: now)
        XCTAssertEqual(summary.totalShown, 1)
        XCTAssertEqual(summary.avgLatencyMs, 2200)
        XCTAssertEqual(summary.avgContextMs, 200)
        XCTAssertEqual(summary.avgVisualMs, 180)
        XCTAssertEqual(summary.avgLlmMs, 1820)
        XCTAssertEqual(summary.avgReactionMs, 400)
    }

    func testGeminiParseContinuationEnvelopeFencesAndMaxTokens() throws {
        let fenced = """
        {"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"```json\\n{\\"continuation\\":\\"三点对齐下进度\\"}\\n```"}]}}],"usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":9}}
        """
        let parsed = try GeminiClient.parseContinuationEnvelope(from: Data(fenced.utf8))
        XCTAssertEqual(parsed.continuation, "三点对齐下进度")
        XCTAssertEqual(parsed.promptTokens, 40)
        XCTAssertEqual(parsed.candidateTokens, 9)

        let truncated = """
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"{\\"continuation\\":\\"被截断"}]}}]}
        """
        XCTAssertThrowsError(try GeminiClient.parseContinuationEnvelope(from: Data(truncated.utf8))) { err in
            XCTAssertEqual(err as? GeminiClientError, .truncatedMaxTokens)
        }
    }
}
