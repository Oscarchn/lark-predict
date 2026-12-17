import Foundation
import SQLite3
import XCTest
@testable import LarkPredictCore

final class StrategyEvolutionTests: XCTestCase {
    func testLongFormIsolationAndReplyOutcomeClassification() {
        XCTAssertTrue(ReplyScopeClassifier.isLongForm("这段超过四十个字的小作文用来测试是否能够被准确放进长文隔离桶里面防止污染短句命中率指标统计"))
        XCTAssertTrue(ReplyScopeClassifier.isLongForm("第一行\n第二行"))
        XCTAssertTrue(ReplyScopeClassifier.isLongForm("详见 https://example.com/doc"))
        XCTAssertFalse(ReplyScopeClassifier.isLongForm("收到，我看下排期"))

        let pills = ["收到，我看下", "这块今天能定吗", "等会拉会对齐"]

        let exact = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: 0,
            chosenText: "收到，我看下",
            shiftUsed: false,
            pills: pills,
            actualSentText: "收到，我看下",
            explicitDismissed: false
        )
        XCTAssertEqual(exact.outcome, .exactHit)
        XCTAssertFalse(exact.actualIsLongForm)

        let seed = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: 0,
            chosenText: "收到，我看下",
            shiftUsed: false,
            pills: pills,
            actualSentText: "收到，我看下，另外补充两点背景：\n1. 先对齐业务诉求\n2. 周三再看灰度",
            explicitDismissed: false
        )
        XCTAssertEqual(seed.outcome, .assistedSeed)
        XCTAssertTrue(seed.actualIsLongForm)

        let longOut = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: nil,
            chosenText: nil,
            shiftUsed: false,
            pills: pills,
            actualSentText: "总结了三段长文背景：第一部分分析业务诉求，第二部分对齐技术方案，第三部分看上线窗口安排。",
            explicitDismissed: false
        )
        XCTAssertEqual(longOut.outcome, .longFormOutOfScope)
        XCTAssertTrue(longOut.actualIsLongForm)

        let miss = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: nil,
            chosenText: nil,
            shiftUsed: false,
            pills: pills,
            actualSentText: "先切10%",
            explicitDismissed: false
        )
        XCTAssertEqual(miss.outcome, .shortMiss)
        XCTAssertFalse(miss.actualIsLongForm)
    }

    func testPolicyClampingOverridesAndRollback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-policy-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PolicyStore(
            policyURL: tempDir.appendingPathComponent("policy.json"),
            historyDirectoryURL: tempDir.appendingPathComponent("policy-history", isDirectory: true)
        )
        let v1 = store.load()
        XCTAssertEqual(v1.version, 1)
        XCTAssertEqual(v1.promptPolicy.maxReplyChars, 25)

        var candidate = v1
        candidate.promptPolicy.maxReplyChars = 99
        candidate.triggerPolicy.cooldownSeconds = 1.0
        candidate.perChatOverrides["oc_group_1"] = ChatPolicyOverride(
            chatName: "产研群",
            maxReplyChars: 50,
            suppressInGroupUnlessMentioned: true,
            toneNote: "直接说结论"
        )

        let v2 = try store.applyNewVersion(candidate, updatedBy: "test", rationale: "尝试放宽字数")
        XCTAssertEqual(v2.version, 2)
        XCTAssertEqual(v2.promptPolicy.maxReplyChars, 35)
        XCTAssertEqual(v2.triggerPolicy.cooldownSeconds, 3.0)

        let effective = v2.effectivePolicy(forChatId: "oc_group_1", chatName: "产研群")
        XCTAssertEqual(effective.maxReplyChars, 35)
        XCTAssertTrue(effective.suppressInGroupUnlessMentioned)
        XCTAssertEqual(effective.chatToneNote, "直接说结论")

        XCTAssertFalse(StrategyPolicy.shouldAutoTrigger(effectivePolicy: effective, chatType: "group", isOwnerMentioned: false, manual: false))
        XCTAssertTrue(StrategyPolicy.shouldAutoTrigger(effectivePolicy: effective, chatType: "group", isOwnerMentioned: true, manual: false))
        XCTAssertTrue(StrategyPolicy.shouldAutoTrigger(effectivePolicy: effective, chatType: "group", isOwnerMentioned: false, manual: true))

        let rolled = try store.rollback()
        XCTAssertEqual(rolled.version, 3)
        XCTAssertEqual(rolled.promptPolicy.maxReplyChars, 25)
        XCTAssertFalse(store.listHistory().isEmpty)
    }

    func testTelemetryAggregationAndRegressionWarning() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-telemetry-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = TelemetryStore(dbURL: tempDir.appendingPathComponent("telemetry.sqlite3"))
        let now = Date()

        // v1: 10 exact hits (100% hit rate)
        for i in 1...10 {
            let eid = "v1-\(i)"
            store.recordShown(
                eventId: eid,
                shownAt: now.addingTimeInterval(-Double(400 + i)),
                policyVersion: 1,
                chatId: "oc_a",
                chatName: "私聊A",
                chatType: "p2p",
                triggerSource: "auto-live",
                lastIncomingMsgId: "m-\(i)",
                incomingText: "看下方案吗？",
                pills: ["收到我看下", "没问题", "等会回复"],
                latencyMs: 500,
                modelName: "gemini-4-hydrogen"
            )
            store.recordPillClicked(eventId: eid, chosenIndex: 0, chosenText: "收到我看下", shiftUsed: false)
            store.markReconciled(eventId: eid, actualSentText: "收到我看下", reconciledAt: now.addingTimeInterval(-Double(300 + i)))
        }

        // v2: 10 short misses (0% hit rate) + 2 long-form out-of-scope
        for i in 1...10 {
            let eid = "v2-miss-\(i)"
            store.recordShown(
                eventId: eid,
                shownAt: now.addingTimeInterval(-Double(200 + i)),
                policyVersion: 2,
                chatId: "oc_b",
                chatName: "项目群B",
                chatType: "group",
                triggerSource: "auto-live",
                lastIncomingMsgId: "m2-\(i)",
                incomingText: "线上灰度多少",
                pills: ["好的", "收到", "没问题"],
                latencyMs: 600,
                modelName: "gemini-4-hydrogen"
            )
            store.markReconciled(eventId: eid, actualSentText: "先开10%", reconciledAt: now.addingTimeInterval(-Double(100 + i)))
        }

        let longEid = "v2-long-1"
        store.recordShown(
            eventId: longEid,
            shownAt: now.addingTimeInterval(-50),
            policyVersion: 2,
            chatId: "oc_b",
            chatName: "项目群B",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "ml-1",
            incomingText: "汇总原因",
            pills: ["好的", "收到", "没问题"],
            latencyMs: 550,
            modelName: "gemini-4-hydrogen"
        )
        store.markReconciled(
            eventId: longEid,
            actualSentText: "具体原因有三段，请看链接：\nhttps://example.com/root-cause",
            reconciledAt: now.addingTimeInterval(-10)
        )

        XCTAssertNil(store.buildSummary(activePolicyVersion: 2, now: now).regressionWarning)
        let summary = store.buildSummary(activePolicyVersion: 2, now: now, minInScope: 10)
        XCTAssertEqual(summary.exactHits, 10)
        XCTAssertEqual(summary.shortMisses, 10)
        XCTAssertEqual(summary.longFormOutOfScope, 1)
        XCTAssertEqual(summary.inScopeReplyCount, 20)
        XCTAssertEqual(summary.shortReplyHitRate, 0.5, accuracy: 0.001)
        XCTAssertEqual(summary.topShortMisses.count, 10)
        XCTAssertFalse(summary.topShortMisses.contains(where: { $0.actualShortReply.contains("https://example.com") }))
        XCTAssertNotNil(summary.regressionWarning)
        XCTAssertEqual(summary.regressionWarning?.previousVersion, 1)
        XCTAssertEqual(summary.regressionWarning?.currentVersion, 2)
    }

    func testStrategyProposalPatchAndMarkdownExport() throws {
        let base = StrategyPolicy()
        let proposal = PolicyProposal(
            shouldUpdate: true,
            rationale: "群聊噪音偏高，开启 @ 门控并限制字数",
            expectedLift: "预计短句命中率提升 15%",
            confidence: "high",
            patch: PolicyPatch(
                maxReplyChars: 60, // should clamp to 35
                suppressInGroupUnlessMentioned: true,
                intentPresets: ["确认", "反问", "拉齐"]
            )
        )
        let patched = StrategyExpertEngine.applyProposal(proposal, to: base)
        XCTAssertEqual(patched.promptPolicy.maxReplyChars, 35)
        XCTAssertTrue(patched.triggerPolicy.suppressInGroupUnlessMentioned)
        XCTAssertEqual(patched.promptPolicy.intentPresets, ["确认", "反问", "拉齐"])

        let report = StrategyDiagnosisReport(
            healthAssessment: "良好",
            summary: "短句口吻基本贴合，但群聊误触偏多",
            rootCauses: ["未被 @ 的大群频繁弹出建议"],
            blindSpots: ["报价卡片缺少 OCR 文本"],
            policyProposal: proposal,
            engineeringRequirements: [
                EngineeringRequirement(
                    id: "REQ-quote-card",
                    priority: "P1",
                    title: "识别飞书引用消息上下文",
                    targetArea: "ContextProvider",
                    problemEvidence: "引用回复场景短句命中率偏低",
                    suggestedDesign: "在 message list 解析 parent_id 引用原句"
                ),
            ]
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-export-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let files1 = try StrategyExpertEngine.persistReport(
            report,
            runId: "11111111-aaaa",
            createdAt: Date(),
            modelName: "gemini-4-neon",
            thinkingLevel: "HIGH",
            triggerReason: "test",
            policyVersion: 1,
            summary: .empty,
            proposalsDirectory: tempDir
        )
        let files2 = try StrategyExpertEngine.persistReport(
            report,
            runId: "22222222-bbbb",
            createdAt: Date(),
            modelName: "gemini-4-neon",
            thinkingLevel: "HIGH",
            triggerReason: "test",
            policyVersion: 1,
            summary: .empty,
            proposalsDirectory: tempDir
        )
        let backlog = try String(contentsOf: files2.backlogURL, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files1.reportURL.path))
        XCTAssertTrue(backlog.contains("REQ-quote-card"))
        // Deduplication ensures REQ-quote-card appears once
        XCTAssertEqual(backlog.components(separatedBy: "REQ-quote-card").count - 1, 1)
    }

    func testGeminiThinkingLevelForNeonIsHigh() {
        XCTAssertEqual(GeminiClient.thinkingLevel(for: "gemini-4-neon"), "HIGH")
        XCTAssertEqual(GeminiClient.thinkingLevel(for: "gemini-4-hydrogen"), "LOW")
        XCTAssertEqual(GeminiClient.thinkingLevel(for: "gemini-3.5-flash-lite"), "MINIMAL")
    }

    func testParseStrategyDiagnosisEnvelopeSkipsThoughtPartAndStripsFences() throws {
        let innerJSON = """
        ```json
        {
          "healthAssessment": "良好",
          "summary": "群聊场景需收敛噪音",
          "rootCauses": ["未@也触发"],
          "policyProposal": {
            "shouldUpdate": true,
            "rationale": "开启群聊@门控",
            "expectedLift": "+12%"
          },
          "engineeringRequirements": []
        }
        ```
        """
        let envelope: [String: Any] = [
            "candidates": [
                [
                    "finishReason": "STOP",
                    "content": [
                        "parts": [
                            ["thought": true, "text": "internal reasoning text"],
                            ["text": innerJSON],
                        ],
                    ],
                ],
            ],
            "usageMetadata": [
                "promptTokenCount": 500,
                "thoughtsTokenCount": 1400,
                "candidatesTokenCount": 220,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope)
        let parsed = try GeminiClient.parseStrategyDiagnosisEnvelope(from: data)
        XCTAssertEqual(parsed.report.healthAssessment, "良好")
        XCTAssertEqual(parsed.report.summary, "群聊场景需收敛噪音")
        XCTAssertEqual(parsed.report.policyProposal?.shouldUpdate, true)
        XCTAssertEqual(parsed.report.policyProposal?.confidence, "medium")
        XCTAssertEqual(parsed.report.blindSpots, [])
        XCTAssertEqual(parsed.thoughtsTokens, 1400)
        XCTAssertEqual(parsed.promptTokens, 500)
    }

    func testSelfMessageGateSuppressesAllAutoSelfLastAndAllowsManual() {
        var gate = SelfMessageGate()
        gate.noteChatEntered("核心项目产研沟通群")

        // Switching into a chat whose historical last message is from self -> suppress auto prediction
        XCTAssertTrue(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_hist_self",
            isLastMessageFromSelf: true,
            manual: false
        ))
        // Repeated check for the same self message -> still suppress
        XCTAssertTrue(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_hist_self",
            isLastMessageFromSelf: true,
            manual: false
        ))
        // Sending a brand-new self message in the same chat -> suppress auto overlay
        XCTAssertTrue(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_new_self",
            isLastMessageFromSelf: true,
            manual: false
        ))
        // Manual trigger (⌃⌥P) always allowed even when last message is from self
        XCTAssertFalse(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_new_self",
            isLastMessageFromSelf: true,
            manual: true
        ))
        // Other person replies -> allow auto prediction
        XCTAssertFalse(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_other",
            isLastMessageFromSelf: false,
            manual: false
        ))
        // Self replies afterwards -> suppress again
        XCTAssertTrue(gate.shouldSuppressAutoPrediction(
            chatKey: "核心项目产研沟通群",
            lastMessageId: "om_self_after_other",
            isLastMessageFromSelf: true,
            manual: false
        ))

        // Known self-last fingerprint memory survives app-focus reset and ignores unusable fingerprints
        let fp = "核心项目产研沟通群#好的 那我就把这个删掉了"
        gate.noteKnownSelfLast(fingerprint: fp)
        gate.noteKnownSelfLast(fingerprint: "核心项目产研沟通群#")
        XCTAssertTrue(gate.isKnownSelfLast(fingerprint: fp))
        XCTAssertFalse(gate.isKnownSelfLast(fingerprint: "核心项目产研沟通群#"))
        gate.reset()
        XCTAssertTrue(gate.isKnownSelfLast(fingerprint: fp))
        gate.clearKnownSelfLast(fingerprint: fp)
        XCTAssertFalse(gate.isKnownSelfLast(fingerprint: fp))
    }

    func testPredictionCacheRemoveByFingerprint() {
        let cache = PredictionCache(capacity: 8, ttlSeconds: 60)
        let now = Date()
        let key = PredictionCache.FingerprintKey(
            chatName: "核心项目产研沟通群",
            contentFingerprint: "核心项目产研沟通群#好的 那我就把这个删掉了",
            model: "gemini-3.5-flash-lite"
        )
        cache.setByFingerprint(
            key,
            suggestions: [ReplySuggestion(label: "补充", text: "我同步更新下文档")],
            usedVisualContext: false,
            chatId: "oc_1",
            chatType: "group",
            lastMessageId: "om_1",
            now: now
        )
        XCTAssertNotNil(cache.getByFingerprint(key, now: now))
        cache.removeByFingerprint(key)
        XCTAssertNil(cache.getByFingerprint(key, now: now))
    }

    func testReplyUserPromptIncludesSelfFollowUpHintWhenLastIsSelf() {
        let selfPrompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "Alice Lin (林晓)",
            messages: [],
            axVisibleFallback: ["明天同步下"],
            hasVisualAttachment: false,
            isLastMessageFromSelf: true
        )
        XCTAssertTrue(selfPrompt.contains("上一条消息是你本人之前发出的"))

        let normalPrompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "Alice Lin (林晓)",
            messages: [],
            axVisibleFallback: ["明天同步下"],
            hasVisualAttachment: false,
            isLastMessageFromSelf: false
        )
        XCTAssertFalse(normalPrompt.contains("上一条消息是你本人之前发出的"))
    }

    func testContextProviderPersistsAndLoadsChatIdCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-chat-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheURL = tempDir.appendingPathComponent("chat-id-cache.json")
        let seeded: [String: [String: String]] = [
            "Alice Lin (林晓)": ["chatId": "oc_cached_p2p", "chatType": "p2p"],
        ]
        let seedData = try JSONSerialization.data(withJSONObject: seeded, options: [.prettyPrinted])
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try seedData.write(to: cacheURL)

        var cfg = LarkPredictConfig()
        cfg.inboxSqlitePath = tempDir.appendingPathComponent("nonexistent.sqlite3").path
        cfg.larkCliPath = "/nonexistent/lark-cli"

        let provider = ContextProvider(config: cfg, chatIdCacheURL: cacheURL)
        let localId = await provider.resolveLocalChatId(chatName: "Alice Lin (林晓)")
        XCTAssertEqual(localId, "oc_cached_p2p")

        let ctx = await provider.resolveContext(
            axSnapshot: AXChatSnapshot(
                windowFrameCG: CGRect(x: 0, y: 0, width: 1000, height: 700),
                inputBoxFrameCG: CGRect(x: 200, y: 600, width: 500, height: 60),
                chatName: "Alice Lin (林晓)",
                draftText: "",
                isInputFocused: false,
                visibleMessages: ["hi"],
                hasRecentMediaOrCard: false,
                contentFingerprint: "Alice#hi"
            ),
            forceRefresh: false
        )
        XCTAssertEqual(ctx.chatId, "oc_cached_p2p")
        XCTAssertEqual(ctx.chatType, "p2p")
    }

    func testPredictionCacheFingerprintSWRHitExpiryAndClear() {
        let cache = PredictionCache(capacity: 4, ttlSeconds: 60)
        let now = Date()
        let key = PredictionCache.FingerprintKey(
            chatName: "产品答疑群",
            contentFingerprint: "产品答疑群#好的，今天上线",
            model: "gemini-4-hydrogen"
        )
        let suggestions = [
            ReplySuggestion(id: "s1", label: "确认", text: "收到，我这就看下"),
            ReplySuggestion(id: "s2", label: "追问", text: "灰度比例开多少？"),
        ]
        cache.setByFingerprint(
            key,
            suggestions: suggestions,
            usedVisualContext: true,
            chatId: "oc_group_1",
            chatType: "group",
            lastMessageId: "om_123",
            now: now
        )

        let hit = cache.getByFingerprint(key, now: now.addingTimeInterval(15))
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.suggestions, suggestions)
        XCTAssertEqual(hit?.chatId, "oc_group_1")
        XCTAssertEqual(hit?.chatType, "group")
        XCTAssertEqual(hit?.lastMessageId, "om_123")
        XCTAssertEqual(hit?.usedVisualContext, true)

        XCTAssertNil(cache.getByFingerprint(key, now: now.addingTimeInterval(61)))

        cache.setByFingerprint(
            key,
            suggestions: suggestions,
            usedVisualContext: false,
            chatId: "oc_group_1",
            chatType: "group",
            lastMessageId: "om_123",
            now: now
        )
        cache.clear()
        XCTAssertNil(cache.getByFingerprint(key, now: now))
    }

    func testPredictionCacheFingerprintRejectsEmptyTailAndSeparatesModels() {
        let cache = PredictionCache(capacity: 4, ttlSeconds: 60)
        let emptyTail = PredictionCache.FingerprintKey(
            chatName: "产品答疑群",
            contentFingerprint: "产品答疑群#   ",
            model: "gemini-4-hydrogen"
        )
        let suggestions = [ReplySuggestion(id: "s1", label: "确认", text: "收到")]
        cache.setByFingerprint(
            emptyTail,
            suggestions: suggestions,
            usedVisualContext: false,
            chatId: "oc_1",
            chatType: "group",
            lastMessageId: "om_1"
        )
        XCTAssertNil(cache.getByFingerprint(emptyTail))
        XCTAssertFalse(PredictionCache.isUsableFingerprint("产品答疑群#"))
        XCTAssertFalse(PredictionCache.isUsableFingerprint("no-hash-separator"))
        XCTAssertTrue(PredictionCache.isUsableFingerprint("产品答疑群#ok"))

        let keyH = PredictionCache.FingerprintKey(
            chatName: "产品答疑群",
            contentFingerprint: "产品答疑群#在吗",
            model: "gemini-4-hydrogen"
        )
        let keyF = PredictionCache.FingerprintKey(
            chatName: "产品答疑群",
            contentFingerprint: "产品答疑群#在吗",
            model: "gemini-3.5-flash-lite"
        )
        cache.setByFingerprint(
            keyH,
            suggestions: suggestions,
            usedVisualContext: false,
            chatId: "oc_1",
            chatType: "group",
            lastMessageId: "om_2"
        )
        XCTAssertNotNil(cache.getByFingerprint(keyH))
        XCTAssertNil(cache.getByFingerprint(keyF))
    }

    func testReactionCatalogAndPolicySanitizationAndOverrides() {
        XCTAssertEqual(FeishuReactionCatalog.normalize("thumbsup"), "THUMBSUP")
        XCTAssertEqual(FeishuReactionCatalog.normalize(" ok "), "OK")
        XCTAssertEqual(FeishuReactionCatalog.normalize("get"), "Get")
        XCTAssertNil(FeishuReactionCatalog.normalize("UNKNOWN_FAKE_EMOJI"))

        let policy = StrategyPolicy(
            reactionPolicy: ReactionPolicy(
                enabled: true,
                sensitivity: .balanced,
                maxReactions: 99,
                preferredEmojis: ["thumbsup", "UNKNOWN_FAKE", "OK", "thumbsup"],
                triggerHints: ["1", "2", "3", "4", "5", "6", "7"]
            ),
            perChatOverrides: [
                "oc_group_1": ChatPolicyOverride(
                    chatName: "研发群",
                    reactionSensitivity: .proactive,
                    preferredEmojis: ["DONE", "Get"]
                )
            ]
        )

        let effective = policy.effectivePolicy(forChatId: "oc_group_1", chatName: "研发群")
        XCTAssertTrue(effective.reactionEnabled)
        XCTAssertEqual(effective.maxReactions, 3)
        XCTAssertEqual(effective.reactionSensitivity, .proactive)
        XCTAssertEqual(Array(effective.preferredReactionEmojis.prefix(2)), ["DONE", "Get"])
        XCTAssertEqual(effective.reactionTriggerHints.count, 6)
    }

    func testGeminiParseReplyAndReactionsEnvelope() throws {
        let withReactions = """
        {
          "candidates": [{
            "content": {
              "parts": [{
                "text": "{\\"suggestions\\":[{\\"label\\":\\"确认\\",\\"text\\":\\"收到，我看下\\"},{\\"label\\":\\"推进\\",\\"text\\":\\"今晚对齐结论\\"}],\\"reactions\\":[{\\"emojiType\\":\\"thumbsup\\",\\"label\\":\\"赞\\"},{\\"emojiType\\":\\"INVALID_ONE\\",\\"label\\":\\"坏\\"},{\\"emojiType\\":\\"THUMBSUP\\",\\"label\\":\\"重复\\"},{\\"emojiType\\":\\"OK\\",\\"label\\":\\"收到\\"}]}"
              }]
            }
          }],
          "usageMetadata": { "promptTokenCount": 120, "thoughtsTokenCount": 40, "candidatesTokenCount": 30 }
        }
        """
        let parsed = try GeminiClient.parseReplyAndReactionsEnvelope(from: Data(withReactions.utf8))
        XCTAssertEqual(parsed.suggestions.count, 2)
        XCTAssertEqual(parsed.reactions.map(\.emojiType), ["THUMBSUP", "OK"])

        let withoutReactions = """
        {
          "candidates": [{
            "content": {
              "parts": [{
                "text": "{\\"suggestions\\":[{\\"label\\":\\"确认\\",\\"text\\":\\"好的马上处理\\"}]}"
              }]
            }
          }]
        }
        """
        let parsedNoReactions = try GeminiClient.parseReplyAndReactionsEnvelope(from: Data(withoutReactions.utf8))
        XCTAssertEqual(parsedNoReactions.suggestions.count, 1)
        XCTAssertTrue(parsedNoReactions.reactions.isEmpty)
    }

    func testTelemetrySQLiteMigrationAndMissedReactionClassification() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lp-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("legacy.sqlite3")

        var legacyDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &legacyDB), SQLITE_OK)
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
            latency_ms, model_name, outcome, reconciled_at
        ) VALUES (
            'legacy-1', strftime('%s', 'now') - 10, 1, 'oc_old', '历史群', 'group',
            'auto', 'om_old', '已上线', '["收到"]',
            200, 'gemini-4-hydrogen', 'exactHit', strftime('%s', 'now') - 5
        );
        """
        XCTAssertEqual(sqlite3_exec(legacyDB, legacySchema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(legacyDB)

        let store = TelemetryStore(dbURL: dbURL)
        let now = Date()

        store.recordShown(
            eventId: "miss-1",
            shownAt: now.addingTimeInterval(-120),
            policyVersion: 1,
            chatId: "oc_1",
            chatName: "产研同步群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_miss_1",
            incomingText: "新版本已经部署完成啦",
            pills: ["收到辛苦", "我去验证一下"],
            shownReactions: [],
            latencyMs: 300,
            modelName: "gemini-4-hydrogen"
        )
        store.recordShown(
            eventId: "miss-noncatalog",
            shownAt: now.addingTimeInterval(-115),
            policyVersion: 1,
            chatId: "oc_1",
            chatName: "产研同步群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_miss_2",
            incomingText: "大家辛苦了，明天继续",
            pills: ["辛苦了", "明早继续"],
            shownReactions: [],
            latencyMs: 280,
            modelName: "gemini-4-hydrogen"
        )
        store.recordShown(
            eventId: "wrong-1",
            shownAt: now.addingTimeInterval(-110),
            policyVersion: 1,
            chatId: "oc_1",
            chatName: "产研同步群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_wrong_1",
            incomingText: "这块我们提前做完了",
            pills: ["太棒了", "收到"],
            shownReactions: ["OK"],
            latencyMs: 250,
            modelName: "gemini-4-hydrogen"
        )
        store.recordShown(
            eventId: "hit-1",
            shownAt: now.addingTimeInterval(-105),
            policyVersion: 1,
            chatId: "oc_1",
            chatName: "产研同步群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_hit_1",
            incomingText: "搞定了",
            pills: ["收到", "好的"],
            shownReactions: ["THUMBSUP"],
            latencyMs: 240,
            modelName: "gemini-4-hydrogen"
        )
        store.recordReactionClicked(eventId: "hit-1", emojiType: "thumbsup")

        store.recordShown(
            eventId: "undo-1",
            shownAt: now.addingTimeInterval(-100),
            policyVersion: 1,
            chatId: "oc_1",
            chatName: "产研同步群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_undo_1",
            incomingText: "确认下文档链接",
            pills: ["我看看"],
            shownReactions: ["OK"],
            latencyMs: 240,
            modelName: "gemini-4-hydrogen"
        )
        store.recordReactionClicked(eventId: "undo-1", emojiType: "OK")
        store.recordReactionUndone(eventId: "undo-1")

        let pending = store.fetchPendingReconciliation(olderThanSeconds: 90, now: now, limit: 10)
        XCTAssertEqual(pending.count, 5)
        XCTAssertEqual(pending.first?.lastIncomingMsgId, "om_miss_1")

        XCTAssertEqual(store.markReconciled(eventId: "miss-1", actualSentText: nil, actualUserReactions: ["OK"], reconciledAt: now), .reactionMissedOpportunity)
        XCTAssertEqual(store.markReconciled(eventId: "miss-noncatalog", actualSentText: nil, actualUserReactions: ["JIAYI"], reconciledAt: now), .reactionMissedOpportunity)
        XCTAssertEqual(store.markReconciled(eventId: "wrong-1", actualSentText: nil, actualUserReactions: ["APPLAUSE"], reconciledAt: now), .reactionWrongEmoji)
        XCTAssertEqual(store.markReconciled(eventId: "hit-1", actualSentText: nil, actualUserReactions: ["THUMBSUP"], reconciledAt: now), .reactionHit)
        XCTAssertEqual(store.markReconciled(eventId: "undo-1", actualSentText: nil, actualUserReactions: [], reconciledAt: now), .reactionUndone)

        let summary = store.buildSummary(activePolicyVersion: 1, windowDays: 14, now: now)
        XCTAssertEqual(summary.exactHits, 1) // legacy row survived migration
        XCTAssertEqual(summary.reactionShownCount, 3)
        XCTAssertEqual(summary.reactionHits, 1)
        XCTAssertEqual(summary.reactionUndoneCount, 1)
        XCTAssertEqual(summary.reactionMissedOpportunities, 2)
        XCTAssertEqual(summary.reactionWrongEmojis, 1)
        XCTAssertEqual(summary.userEmojiHistogram["OK"], 1)
        XCTAssertEqual(summary.userEmojiHistogram["JIAYI"], 1)
        XCTAssertEqual(summary.userEmojiHistogram["APPLAUSE"], 1)
        XCTAssertEqual(summary.userEmojiHistogram["THUMBSUP"], 1)
        XCTAssertEqual(summary.topReactionMisses.count, 3)
    }

    func testStrategyExpertReactionPromptAndProposalApply() {
        let basePolicy = StrategyPolicy()
        let summary = TelemetrySummary(
            totalShown: 12,
            reconciledTotal: 10,
            pendingCount: 2,
            exactHits: 4,
            editedHits: 1,
            shortMisses: 1,
            explicitDismisses: 1,
            silentIgnores: 0,
            assistedSeeds: 0,
            longFormOutOfScope: 0,
            inScopeReplyCount: 6,
            shortReplyHitRate: 0.83,
            explicitDismissRate: 0.14,
            pillAdoptionRate: 0.60,
            longFormRatio: 0,
            reactionShownCount: 2,
            reactionHits: 1,
            reactionUndoneCount: 0,
            reactionMissedOpportunities: 2,
            reactionWrongEmojis: 1,
            reactionAdoptionRate: 0.5,
            userEmojiHistogram: ["OK": 3, "APPLAUSE": 2],
            topReactionMisses: [
                ReactionMissDiagnosticSample(
                    chatId: "oc_group_1",
                    chatName: "产研同步群",
                    chatType: "group",
                    incomingSnippet: "新版本已经上线",
                    shownReactions: [],
                    actualUserReactions: ["OK"],
                    outcomeKind: ReplyOutcome.reactionMissedOpportunity.rawValue
                )
            ],
            avgLatencyMs: 320,
            newReconciledSinceLastEvolution: 5,
            perChatStats: [],
            topShortMisses: [],
            topEditedHits: [],
            regressionWarning: nil
        )

        let prompt = StrategyExpertEngine.buildDiagnosisUserPrompt(
            summary: summary,
            policy: basePolicy,
            owner: OwnerProfile(selfId: "ou_me", selfName: "我", ownerContext: "开发"),
            triggerReason: "manual"
        )
        XCTAssertTrue(prompt.contains("reactionMissedOpportunity"))
        XCTAssertTrue(prompt.contains("新版本已经上线"))
        XCTAssertTrue(prompt.contains("OK(👌)x3"))

        let proposal = PolicyProposal(
            shouldUpdate: true,
            rationale: "提高发布通知场景的表情漏召回覆盖",
            expectedLift: "+15% 表情命中",
            confidence: "high",
            patch: PolicyPatch(
                reactionEnabled: true,
                reactionSensitivity: "proactive",
                maxReactions: 3,
                preferredReactionEmojis: ["OK", "APPLAUSE", "THUMBSUP"],
                reactionTriggerHints: ["对方同步发布/上线进展时优先出 OK 或 APPLAUSE 水滴"],
                perChatOverrides: [
                    PerChatOverridePatch(
                        chatId: "oc_group_1",
                        chatName: "产研同步群",
                        reactionSensitivity: "proactive",
                        preferredEmojis: ["APPLAUSE", "OK"]
                    )
                ]
            )
        )

        let updated = StrategyExpertEngine.applyProposal(proposal, to: basePolicy)
        XCTAssertEqual(updated.reactionPolicy.sensitivity, .proactive)
        XCTAssertEqual(updated.reactionPolicy.maxReactions, 3)
        XCTAssertEqual(updated.reactionPolicy.preferredEmojis, ["OK", "APPLAUSE", "THUMBSUP"])
        XCTAssertEqual(updated.perChatOverrides["oc_group_1"]?.reactionSensitivity, .proactive)
        XCTAssertEqual(updated.perChatOverrides["oc_group_1"]?.preferredEmojis, ["APPLAUSE", "OK"])
    }

    func testPredictionCacheReactionRoundTrip() {
        let cache = PredictionCache(capacity: 4, ttlSeconds: 60)
        let now = Date()
        let suggestions = [ReplySuggestion(id: "s1", label: "确认", text: "收到，马上看")]
        let reactions = [ReactionSuggestion(emojiType: "OK", label: "收到"), ReactionSuggestion(emojiType: "THUMBSUP", label: "赞")]

        let cKey = PredictionCache.CacheKey(chatId: "oc_1", lastMessageId: "om_1", model: "gemini-4-hydrogen")
        cache.set(cKey, suggestions: suggestions, reactions: reactions, usedVisualContext: false, now: now)
        let cHit = cache.get(cKey, now: now)
        XCTAssertEqual(cHit?.reactions, reactions)

        let fpKey = PredictionCache.FingerprintKey(chatName: "研发群", contentFingerprint: "研发群#上线了", model: "gemini-4-hydrogen")
        cache.setByFingerprint(
            fpKey,
            suggestions: suggestions,
            reactions: reactions,
            usedVisualContext: true,
            chatId: "oc_1",
            chatType: "group",
            lastMessageId: "om_1",
            now: now
        )
        let fpHit = cache.getByFingerprint(fpKey, now: now)
        XCTAssertEqual(fpHit?.reactions, reactions)
        XCTAssertEqual(fpHit?.usedVisualContext, true)
    }

    func testGeminiDecisionReactionRequestAndEnvelopeParsing() throws {
        let policyBalanced = EffectiveChatPolicy(alwaysShowReactions: false, reactionSensitivity: .balanced, maxReactions: 2)
        let policyConservative = EffectiveChatPolicy(alwaysShowReactions: false, reactionSensitivity: .conservative, maxReactions: 2)
        let policyProactive = EffectiveChatPolicy(alwaysShowReactions: false, reactionSensitivity: .proactive, maxReactions: 2)

        XCTAssertEqual(GeminiClient.reactionDecisionThreshold(for: .conservative), 0.78, accuracy: 0.001)
        XCTAssertEqual(GeminiClient.reactionDecisionThreshold(for: .balanced), 0.60, accuracy: 0.001)
        XCTAssertEqual(GeminiClient.reactionDecisionThreshold(for: .proactive), 0.45, accuracy: 0.001)
        XCTAssertEqual(FeishuReactionCatalog.normalize("SaluteFace"), "SALUTE")
        XCTAssertTrue(ReactionPolicy().alwaysShow)
        XCTAssertTrue(ReactionPolicy().preferredEmojis.contains("LAUGH"))
        XCTAssertTrue(ReactionPolicy().preferredEmojis.contains("SALUTE"))

        let bodyData = try GeminiClient.buildReactionDecisionRequestBody(
            owner: OwnerProfile(selfId: "ou_me", selfName: "Alex Chen", ownerContext: "产品经理"),
            chatName: "产研沟通群",
            chatType: "group",
            messages: [
                ChatMessage(
                    id: "om_1",
                    chatId: "oc_1",
                    senderId: "ou_other",
                    senderName: "研发",
                    senderType: "user",
                    msgType: "text",
                    text: "@Alex Chen 重新跑完了",
                    createdAt: 100
                ),
            ],
            axVisibleFallback: [],
            policy: policyBalanced
        )
        let reqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(reqObj["model"] as? String, "gemini-decision-1")
        let qs = try XCTUnwrap(reqObj["questions"] as? [String: Any])
        XCTAssertNotNil(qs["should_show_reaction"])
        let bestQ = try XCTUnwrap(qs["best_reaction"] as? [String: Any])
        let criteria = try XCTUnwrap(bestQ["criteria"] as? [String: String])
        XCTAssertGreaterThanOrEqual(criteria.count, FeishuReactionCatalog.workCuratedSpecs.count)
        XCTAssertNil(criteria["ClownFace"]) // Casual banter emojis stay out of default work groups

        // Competitive top-2 (OK=0.26, THUMBSUP=0.24) with pShow=0.72 -> passes balanced (0.60), fails conservative (0.78)
        let competitiveJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.72, "confidence": 0.72 },
            "best_reaction": {
              "type": "choice",
              "choice": "OK",
              "probabilities": { "OK": 0.26, "THUMBSUP": 0.24, "LAUGH": 0.05 }
            }
          },
          "usage": { "total_input_tokens": 420, "total_output_tokens": 0 }
        }
        """
        let parsedBal = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(competitiveJSON.utf8),
            policy: policyBalanced,
            alreadySelfEmojis: []
        )
        XCTAssertEqual(parsedBal.selectedReactions.map(\.emojiType), ["OK", "THUMBSUP"])
        XCTAssertEqual(parsedBal.inputTokens, 420)

        // Skipping already self-reacted emoji
        let parsedSkipSelf = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(competitiveJSON.utf8),
            policy: policyBalanced,
            alreadySelfEmojis: ["OK"]
        )
        XCTAssertEqual(parsedSkipSelf.selectedReactions.map(\.emojiType), ["THUMBSUP"])

        // Conservative threshold rejects 0.72 < 0.78
        let parsedCons = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(competitiveJSON.utf8),
            policy: policyConservative
        )
        XCTAssertTrue(parsedCons.selectedReactions.isEmpty)

        // Dominant top-1 (LAUGH=0.90, SALUTE=0.03) with pShow=0.52 passes proactive (0.45) and surfaces 1 crisp droplet in gated mode
        let dominantJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.52, "confidence": 0.52 },
            "best_reaction": {
              "type": "choice",
              "choice": "LAUGH",
              "probabilities": { "LAUGH": 0.90, "SALUTE": 0.03, "SMILE": 0.02 }
            }
          }
        }
        """
        let parsedPro = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(dominantJSON.utf8),
            policy: policyProactive
        )
        XCTAssertEqual(parsedPro.selectedReactions.map(\.emojiType), ["LAUGH"])

        // Global thresholdOverride=0.10 applies uniformly across sensitivities (even conservative + low pShow=0.14)
        let lowThresholdPolicy = EffectiveChatPolicy(
            alwaysShowReactions: false,
            reactionSensitivity: .conservative,
            reactionThresholdOverride: 0.10,
            maxReactions: 2
        )
        XCTAssertEqual(GeminiClient.effectiveReactionThreshold(for: lowThresholdPolicy), 0.10, accuracy: 0.001)
        let lowScoreJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.14, "confidence": 0.14 },
            "best_reaction": {
              "type": "choice",
              "choice": "OK",
              "probabilities": { "OK": 0.40, "THUMBSUP": 0.25 }
            }
          }
        }
        """
        let parsedLow = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(lowScoreJSON.utf8),
            policy: lowThresholdPolicy
        )
        XCTAssertEqual(parsedLow.threshold, 0.10, accuracy: 0.001)
        XCTAssertEqual(parsedLow.selectedReactions.map(\.emojiType), ["OK", "THUMBSUP"])
    }

    func testExpandedFeishuReactionCatalogThreeTiersAndFollowAlong() {
        XCTAssertEqual(FeishuReactionCatalog.officialSpecs.count, 182)
        XCTAssertEqual(FeishuReactionCatalog.curatedSpecs.count, 42)
        XCTAssertEqual(FeishuReactionCatalog.workCuratedSpecs.count, 28)
        XCTAssertEqual(FeishuReactionCatalog.allowedEmojiTypes.count, 42)
        XCTAssertEqual(FeishuReactionCatalog.curatedSpecs(forChatType: "group").count, 28)
        XCTAssertEqual(FeishuReactionCatalog.curatedSpecs(forChatType: "thread").count, 28)
        XCTAssertEqual(FeishuReactionCatalog.curatedSpecs(forChatType: "p2p").count, 42)

        // Extended official emojis are normalized and rendered with accurate glyphs/labels
        XCTAssertEqual(FeishuReactionCatalog.normalize("facepalm"), "FACEPALM")
        XCTAssertEqual(FeishuReactionCatalog.normalize("husky"), "HUSKY")
        XCTAssertEqual(FeishuReactionCatalog.normalize("beer"), "BEER")
        XCTAssertEqual(FeishuReactionCatalog.normalize("okr"), "OKR")
        XCTAssertEqual(FeishuReactionCatalog.glyph(for: "HUSKY"), "🐶")
        XCTAssertEqual(FeishuReactionCatalog.glyph(for: "BEER"), "🍺")
        XCTAssertEqual(FeishuReactionCatalog.defaultLabel(for: "FACEPALM"), "捂脸")
        XCTAssertNil(FeishuReactionCatalog.normalize("NOT_A_REAL_EMOJI"))

        // Group criteria merges safe colleague follow-along emojis while blocking unsafe/status icons
        let groupCriteria = FeishuReactionCatalog.decisionCriteriaMap(
            chatType: "group",
            preferredEmojis: ["OK", "THUMBSUP"],
            colleagueEmojis: ["BEER", "ROSE", "POOP", "18X", "CLEAVER", "GeneralInMeetingBusy"]
        )
        XCTAssertNotNil(groupCriteria["BEER"])
        XCTAssertNotNil(groupCriteria["ROSE"])
        XCTAssertNil(groupCriteria["POOP"])
        XCTAssertNil(groupCriteria["18X"])
        XCTAssertNil(groupCriteria["CLEAVER"])
        XCTAssertNil(groupCriteria["GeneralInMeetingBusy"])
        XCTAssertNil(groupCriteria["ClownFace"])

        // P2P criteria unlocks full curated banter pool
        let p2pCriteria = FeishuReactionCatalog.decisionCriteriaMap(chatType: "p2p")
        XCTAssertEqual(p2pCriteria.count, 42)
        XCTAssertNotNil(p2pCriteria["HUSKY"])
        XCTAssertNotNil(p2pCriteria["ClownFace"])
        XCTAssertNotNil(p2pCriteria["TOASTED"])
    }

    func testAlwaysShowTop2ReactionsAndPreferenceBoost() throws {
        // Default policy has alwaysShowReactions = true -> always surfaces Top-2 regardless of pShow or <0.18 gap
        let alwaysPolicy = EffectiveChatPolicy(
            alwaysShowReactions: true,
            reactionSensitivity: .conservative,
            maxReactions: 2,
            preferredReactionEmojis: ["OK", "THUMBSUP", "HUSKY"],
            perChatPreferredReactionEmojis: ["HUSKY"]
        )
        let lowPShowDominantJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.05, "confidence": 0.95 },
            "best_reaction": {
              "type": "choice",
              "choice": "LAUGH",
              "probabilities": { "LAUGH": 0.88, "FACEPALM": 0.04, "SMILE": 0.02 }
            }
          }
        }
        """
        let parsedAlways = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(lowPShowDominantJSON.utf8),
            policy: alwaysPolicy
        )
        XCTAssertEqual(parsedAlways.selectedReactions.map(\.emojiType), ["LAUGH", "FACEPALM"])

        // Skipping self-reacted top-1 still surfaces 2 eligible emojis
        let parsedSkipTop = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(lowPShowDominantJSON.utf8),
            policy: alwaysPolicy,
            alreadySelfEmojis: ["LAUGH"]
        )
        XCTAssertEqual(parsedSkipTop.selectedReactions.map(\.emojiType), ["FACEPALM", "SMILE"])

        // Mild preference boost breaks close ties without overriding a clear context winner
        let tieBreakJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.40 },
            "best_reaction": {
              "type": "choice",
              "choice": "FACEPALM",
              "probabilities": { "FACEPALM": 0.25, "HUSKY": 0.23, "WOW": 0.20 }
            }
          }
        }
        """
        let parsedBoost = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(tieBreakJSON.utf8),
            policy: alwaysPolicy
        )
        // HUSKY (0.23 * 1.20 = 0.276) beats FACEPALM (0.25 * 1.0 = 0.25)
        XCTAssertEqual(parsedBoost.selectedReactions.map(\.emojiType), ["HUSKY", "FACEPALM"])

        // Clear context winner (THINKING 0.62) still beats preferred HUSKY (0.20 * 1.20 = 0.24)
        let strongContextJSON = """
        {
          "answers": {
            "should_show_reaction": { "type": "noul", "noul": 0.30 },
            "best_reaction": {
              "type": "choice",
              "choice": "THINKING",
              "probabilities": { "THINKING": 0.62, "HUSKY": 0.20, "OK": 0.10 }
            }
          }
        }
        """
        let parsedContextWins = try GeminiClient.parseReactionDecisionEnvelope(
            from: Data(strongContextJSON.utf8),
            policy: alwaysPolicy
        )
        XCTAssertEqual(parsedContextWins.selectedReactions.map(\.emojiType), ["THINKING", "HUSKY"])

        // Decoupled PromptBuilder: text reply prompt omits reaction instructions; reaction prompt reflects pool split & always-on Top-2
        let textOnlyPrompt = PromptBuilder.buildReplySystemInstruction(owner: .init(), styleSamples: [], policy: alwaysPolicy, chatType: "group")
        XCTAssertFalse(textOnlyPrompt.contains("工作群安全精选池"))
        XCTAssertFalse(textOnlyPrompt.contains("必须返回恰好 2 个"))

        let groupPrompt = PromptBuilder.buildReactionSystemInstruction(owner: .init(), policy: alwaysPolicy, chatType: "group")
        let p2pPrompt = PromptBuilder.buildReactionSystemInstruction(owner: .init(), policy: alwaysPolicy, chatType: "p2p")
        XCTAssertTrue(groupPrompt.contains("必须返回恰好 2 个"))
        XCTAssertTrue(groupPrompt.contains("工作群安全精选池"))
        XCTAssertFalse(groupPrompt.contains("ClownFace"))
        XCTAssertTrue(p2pPrompt.contains("私聊全量精选池"))
        XCTAssertTrue(p2pPrompt.contains("HUSKY"))
    }

    func testDecoupledDualTrackOverlayStateAndIndependentReactionRequests() throws {
        let pills = [ReplySuggestion(id: "s1", label: "收到", text: "好的马上看")]
        let rx = [ReactionSuggestion(emojiType: "OK", label: "收到"), ReactionSuggestion(emojiType: "THUMBSUP", label: "赞")]

        // 1. Both loading -> .loading
        var state = DualTrackOverlayState(text: .loading, reaction: .loading)
        XCTAssertEqual(state.toOverlayDisplayState(), .loading)

        // 2. Reactions arrive first while text is loading -> immediately show droplets + text loading
        state.reaction = .ready(rx)
        XCTAssertEqual(state.toOverlayDisplayState(), .loadingWithReactions(rx))

        // 3. Text arrives first while reactions are still loading -> immediately show text + non-shifting reaction loading slot
        var textFirst = DualTrackOverlayState(text: .loading, reaction: .loading)
        textFirst.text = .ready(pills, usedVisual: false)
        XCTAssertEqual(textFirst.toOverlayDisplayState(), .suggestions(pills, reactions: [], usedVisual: false, reactionsLoading: true))

        // 4. Late reactions land cleanly in-place
        textFirst.reaction = .ready(rx)
        XCTAssertEqual(textFirst.toOverlayDisplayState(), .suggestions(pills, reactions: rx, usedVisual: false, reactionsLoading: false))

        // 5. Reaction failure does not hide text
        var rxFail = DualTrackOverlayState(text: .ready(pills, usedVisual: true), reaction: .failed)
        XCTAssertEqual(rxFail.toOverlayDisplayState(), .suggestions(pills, reactions: [], usedVisual: true, reactionsLoading: false))

        // 6. Text failure does not hide ready reactions
        let textFail = DualTrackOverlayState(text: .failed, reaction: .ready(rx))
        XCTAssertEqual(textFail.toOverlayDisplayState(), .suggestions([], reactions: rx, usedVisual: false, reactionsLoading: false))

        // 7. Both failed -> hidden
        rxFail.text = .failed
        XCTAssertEqual(rxFail.toOverlayDisplayState(), .hidden)

        // 8. Decoupled Gemini & OpenRouter schemas omit reactions from reply requests and support standalone reaction requests
        let gReplyBody = try GeminiClient.buildReplyRequestBody(model: "gemini-4-hydrogen", systemInstruction: "sys", userPrompt: "usr", jpegImageData: nil)
        let gReplyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: gReplyBody) as? [String: Any])
        let gReplySchema = try XCTUnwrap((gReplyJSON["generationConfig"] as? [String: Any])?["responseSchema"] as? [String: Any])
        let gReplyProps = try XCTUnwrap(gReplySchema["properties"] as? [String: Any])
        XCTAssertNotNil(gReplyProps["suggestions"])
        XCTAssertNil(gReplyProps["reactions"])

        let gRxBody = try GeminiClient.buildReactionRequestBody(model: "gemini-3.5-flash-lite", systemInstruction: "sys", userPrompt: "usr")
        let gRxJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: gRxBody) as? [String: Any])
        let gRxSchema = try XCTUnwrap((gRxJSON["generationConfig"] as? [String: Any])?["responseSchema"] as? [String: Any])
        let gRxProps = try XCTUnwrap(gRxSchema["properties"] as? [String: Any])
        XCTAssertNotNil(gRxProps["reactions"])
        XCTAssertNil(gRxProps["suggestions"])

        let fakeGeminiRxResp = """
        {"candidates":[{"content":{"parts":[{"text":"{\\"reactions\\":[{\\"emojiType\\":\\"OK\\",\\"label\\":\\"收到\\"},{\\"emojiType\\":\\"SaluteFace\\",\\"label\\":\\"致敬\\"}]}"}]}}]}
        """
        let parsedGRx = try GeminiClient.parseReactionsEnvelope(from: Data(fakeGeminiRxResp.utf8))
        XCTAssertEqual(parsedGRx.reactions.map(\.emojiType), ["OK", "SALUTE"])

        let orReplyBody = try OpenRouterClient.buildReplyRequestBody(model: "meta/muse-ember-1.1:free", systemInstruction: "sys", userPrompt: "usr", jpegImageData: nil)
        let orReplyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: orReplyBody) as? [String: Any])
        let orReplySchema = try XCTUnwrap(((orReplyJSON["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let orReplyProps = try XCTUnwrap(orReplySchema["properties"] as? [String: Any])
        XCTAssertNotNil(orReplyProps["suggestions"])
        XCTAssertNil(orReplyProps["reactions"])

        let fakeOrRxResp = """
        {"choices":[{"message":{"role":"assistant","content":"{\\"reactions\\":[{\\"emojiType\\":\\"THINKING\\",\\"label\\":\\"思考\\"}]}"}}]}
        """
        let parsedOrRx = try OpenRouterClient.parseChatCompletionsReactionsEnvelope(from: Data(fakeOrRxResp.utf8))
        XCTAssertEqual(parsedOrRx.reactions.map(\.emojiType), ["THINKING"])

        // 9. Cache late reaction update preserves text suggestions
        let cache = PredictionCache()
        let ck = PredictionCache.CacheKey(chatId: "oc_1", lastMessageId: "om_1", model: "gemini-4-hydrogen")
        cache.set(ck, suggestions: pills, reactions: [], usedVisualContext: false)
        cache.updateReactions(ck, reactions: rx)
        XCTAssertEqual(cache.get(ck)?.suggestions.count, 1)
        XCTAssertEqual(cache.get(ck)?.reactions.map(\.emojiType), ["OK", "THUMBSUP"])
    }

    func testTelemetryReactionClickWithFollowUpTextAndReshowProtection() throws {
        // Clicking a reaction droplet then also sending a short text counts as reactionHit (not shortMiss)
        let classified = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: nil,
            chosenText: nil,
            shiftUsed: false,
            pills: ["收到", "好的"],
            actualSentText: "哈哈太真实了",
            explicitDismissed: false,
            shownReactions: ["LAUGH", "HUSKY"],
            chosenReactionEmoji: "LAUGH",
            reactionUndone: false,
            actualUserReactions: ["LAUGH"]
        )
        XCTAssertEqual(classified.outcome, .reactionHit)

        // Re-showing the same message after a reaction was clicked must preserve shown_reactions_json
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-rx-reshow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("telemetry.sqlite3")
        let store = TelemetryStore(dbURL: dbURL)

        let id = try XCTUnwrap(store.recordShown(
            policyVersion: 9,
            chatId: "oc_test",
            chatName: "测试群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_123",
            incomingText: "发版完成",
            pills: ["赞"],
            shownReactions: ["THUMBSUP", "PARTY"],
            latencyMs: 300,
            modelName: "gemini-3.5-flash-lite"
        ))
        store.recordReactionClicked(eventId: id, emojiType: "THUMBSUP")
        // Re-show with empty reactions must NOT wipe shown_reactions_json
        _ = store.recordShown(
            policyVersion: 9,
            chatId: "oc_test",
            chatName: "测试群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_123",
            incomingText: "发版完成",
            pills: ["赞"],
            shownReactions: [],
            latencyMs: 300,
            modelName: "gemini-3.5-flash-lite"
        )
        let pending = store.fetchPendingReconciliation(olderThanSeconds: 0)
        XCTAssertEqual(pending.first?.shownReactions, ["THUMBSUP", "PARTY"])
        XCTAssertEqual(pending.first?.chosenReactionEmoji, "THUMBSUP")
    }

    func testGeminiSemanticGradeRequestAndEnvelopeParsing() throws {
        let bodyData = try GeminiClient.buildSemanticGradeRequestBody(
            chatName: "私聊测试",
            chatType: "p2p",
            incomingSnippet: "头晕眼花低能量中",
            predictedPills: ["那赶紧摸鱼休息吧", "带病还要远程捞我，泪目", "行，那我先去顺了，谢啦"],
            actualSentText: "带病坚持战斗，太敬业了"
        )
        let reqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let input = try XCTUnwrap(reqObj["input"] as? String)
        // Must not inject click/chosen metadata that biases semantic grading
        XCTAssertFalse(input.contains("点击行为"))
        XCTAssertFalse(input.contains("点选了"))

        let respJSON = """
        {
          "answers": {
            "semantic_match": { "type": "score", "score": 2.15, "confidence": 0.72 },
            "is_non_text_or_mismatched": { "type": "noul", "noul": 0.11, "confidence": 0.89 },
            "miss_category": { "type": "choice", "choice": "semantic_hit", "confidence": 0.76 }
          },
          "usage": { "total_input_tokens": 510, "total_output_tokens": 0 }
        }
        """
        let grade = try GeminiClient.parseSemanticGradeEnvelope(from: Data(respJSON.utf8), elapsedMs: 412)
        XCTAssertEqual(grade.semanticScore, 2.15, accuracy: 0.001)
        XCTAssertEqual(grade.noiseOrMismatchProbability, 0.11, accuracy: 0.001)
        XCTAssertEqual(grade.category, .semanticHit)
        XCTAssertEqual(grade.elapsedMs, 412)
        XCTAssertEqual(grade.inputTokens, 510)
    }

    func testNonTextPlaceholderAndSemanticGradingOutcomeClassification() {
        XCTAssertTrue(ReplyScopeClassifier.isNonTextPlaceholder("[Sticker]"))
        XCTAssertTrue(ReplyScopeClassifier.isNonTextPlaceholder("  [Image] "))
        XCTAssertTrue(ReplyScopeClassifier.isNonTextPlaceholder("![Image](img_v3_abc123)"))
        XCTAssertFalse(ReplyScopeClassifier.isNonTextPlaceholder("看下这张图 ![Image](img_v3_abc123)"))

        let pills = ["那赶紧摸鱼休息吧", "带病还要远程捞我，泪目", "行，那我先去顺了，谢啦"]

        // 1. Deterministic ENG-001 sticker isolation (unclicked vs clicked)
        let stickerUnclicked = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: nil,
            chosenText: nil,
            shiftUsed: false,
            pills: pills,
            actualSentText: "[Sticker]",
            explicitDismissed: false
        )
        XCTAssertEqual(stickerUnclicked.outcome, .nonTextOutOfScope)
        XCTAssertFalse(stickerUnclicked.outcome.isShortReplyInScope)

        let stickerClicked = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: 1,
            chosenText: pills[1],
            shiftUsed: false,
            pills: pills,
            actualSentText: "[Sticker]",
            explicitDismissed: false
        )
        XCTAssertEqual(stickerClicked.outcome, .selectedThenAbandoned)
        XCTAssertFalse(stickerClicked.outcome.isShortReplyInScope)

        // 2. Semantic rescue: low Dice (0.11) but semanticScore=2.15 -> editedHit instead of shortMiss
        let rescued = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: nil,
            chosenText: nil,
            shiftUsed: false,
            pills: pills,
            actualSentText: "带病坚持战斗，太敬业了",
            explicitDismissed: false,
            semanticGrade: SemanticGradeResult(
                semanticScore: 2.15,
                noiseOrMismatchProbability: 0.11,
                category: .semanticHit
            )
        )
        XCTAssertEqual(rescued.outcome, .editedHit)

        // 3. Opposite-decision catch: clicked pill #0 ("统一都传") but sent opposite ("不传不展示") -> shortMiss
        let flipped = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: 0,
            chosenText: "行，那就统一都传默认状态吧",
            shiftUsed: false,
            pills: ["行，那就统一都传默认状态吧", "我晚点再确认下", "直接按这个口径推进"],
            actualSentText: "行，那就不传不展示吧，我改下@Sam Liu (刘森)",
            explicitDismissed: false,
            semanticGrade: SemanticGradeResult(
                semanticScore: 0.20,
                noiseOrMismatchProbability: 0.35,
                category: .wrongDirectionOrDecision
            )
        )
        XCTAssertEqual(flipped.outcome, .shortMiss)

        // 4. Reconcile mismatch isolation
        let mismatched = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: 0,
            chosenText: "行，我这就点合并走流水线",
            shiftUsed: false,
            pills: ["行，我这就点合并走流水线", "我这就点合并"],
            actualSentText: "@Kevin Sun (孙凯) 有同步的",
            explicitDismissed: false,
            semanticGrade: SemanticGradeResult(
                semanticScore: 0.74,
                noiseOrMismatchProbability: 0.69,
                category: .reconcileMismatch
            )
        )
        XCTAssertEqual(mismatched.outcome, .reconcileMismatch)
        XCTAssertFalse(mismatched.outcome.isShortReplyInScope)
    }

    func testTelemetrySemanticStorageAndNeonPromptBreakdown() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-sem-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(dbURL: dir.appendingPathComponent("telemetry.sqlite3"))
        let now = Date()

        // Rescued semantic hit
        store.recordShown(
            eventId: "sem-hit",
            shownAt: now.addingTimeInterval(-130),
            policyVersion: 2,
            chatId: "oc_dm",
            chatName: "私聊同事",
            chatType: "p2p",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_1",
            incomingText: "头晕眼花低能量中",
            pills: ["带病还要远程捞我，泪目"],
            latencyMs: 500,
            modelName: "gemini-4-hydrogen"
        )
        XCTAssertEqual(
            store.markReconciled(
                eventId: "sem-hit",
                actualSentText: "带病坚持战斗，太敬业了",
                semanticGrade: SemanticGradeResult(semanticScore: 2.15, noiseOrMismatchProbability: 0.11, category: .semanticHit),
                reconciledAt: now
            ),
            .editedHit
        )

        // Opposite-decision miss with semantic tag
        store.recordShown(
            eventId: "sem-flip",
            shownAt: now.addingTimeInterval(-120),
            policyVersion: 2,
            chatId: "oc_grp",
            chatName: "产研群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_2",
            incomingText: "不要或者都传都可",
            pills: ["行，那就统一都传吧"],
            latencyMs: 600,
            modelName: "gemini-4-hydrogen"
        )
        store.recordPillClicked(eventId: "sem-flip", chosenIndex: 0, chosenText: "行，那就统一都传吧", shiftUsed: false)
        XCTAssertEqual(
            store.markReconciled(
                eventId: "sem-flip",
                actualSentText: "行，那就不传不展示吧",
                semanticGrade: SemanticGradeResult(semanticScore: 0.20, noiseOrMismatchProbability: 0.35, category: .wrongDirectionOrDecision),
                reconciledAt: now
            ),
            .shortMiss
        )

        // Isolated sticker & reconcile mismatch
        store.recordShown(
            eventId: "sem-sticker",
            shownAt: now.addingTimeInterval(-115),
            policyVersion: 2,
            chatId: "oc_dm",
            chatName: "私聊同事",
            chatType: "p2p",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_3",
            incomingText: "哈哈",
            pills: ["确实"],
            latencyMs: 400,
            modelName: "gemini-4-hydrogen"
        )
        XCTAssertEqual(store.markReconciled(eventId: "sem-sticker", actualSentText: "[Sticker]", reconciledAt: now), .nonTextOutOfScope)

        store.recordShown(
            eventId: "sem-mis",
            shownAt: now.addingTimeInterval(-110),
            policyVersion: 2,
            chatId: "oc_grp",
            chatName: "产研群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_4",
            incomingText: "你点下合并",
            pills: ["行，我这就点合并"],
            latencyMs: 450,
            modelName: "gemini-4-hydrogen"
        )
        XCTAssertEqual(
            store.markReconciled(
                eventId: "sem-mis",
                actualSentText: "有同步的",
                semanticGrade: SemanticGradeResult(semanticScore: 0.74, noiseOrMismatchProbability: 0.69, category: .reconcileMismatch),
                reconciledAt: now
            ),
            .reconcileMismatch
        )

        let summary = store.buildSummary(activePolicyVersion: 2, now: now)
        XCTAssertEqual(summary.editedHits, 1)
        XCTAssertEqual(summary.shortMisses, 1)
        XCTAssertEqual(summary.nonTextOutOfScopeCount, 1)
        XCTAssertEqual(summary.reconcileMismatchCount, 1)
        XCTAssertEqual(summary.inScopeReplyCount, 2)
        XCTAssertEqual(summary.semanticMissBreakdown["wrong_direction_or_decision"], 1)
        XCTAssertEqual(summary.topShortMisses.first?.semanticCategory, "wrong_direction_or_decision")

        let prompt = StrategyExpertEngine.buildDiagnosisUserPrompt(
            summary: summary,
            policy: StrategyPolicy(),
            owner: OwnerProfile(selfId: "ou_me", selfName: "Alex", ownerContext: "PM"),
            triggerReason: "test"
        )
        XCTAssertTrue(prompt.contains("噪点隔离桶（Decision 1 语义判卷）"))
        XCTAssertTrue(prompt.contains("方向/决策猜反"))
    }

    func testConfigBackwardCompatibilityForDecisionDefaults() throws {
        let legacyJSON = """
        {
          "enabled": true,
          "model": "gemini-4-hydrogen",
          "emojiReactionsEnabled": true
        }
        """
        let decoded = try JSONDecoder().decode(LarkPredictConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.decisionModel, "gemini-decision-1")
        XCTAssertTrue(decoded.decisionFastReactionsEnabled)
        XCTAssertTrue(decoded.decisionSemanticGradingEnabled)
    }

    func testNeonProposalConsistencyValidatorAndAliasPatchDecoding() throws {
        // Reproduces exact v3/v4 omission bug: rationale promises LAUGH/SALUTE + triggerHints + per-chat override, patch omits all of them
        let hollowProposal = PolicyProposal(
            shouldUpdate: true,
            rationale: "补齐用户高频使用的LAUGH/SALUTE表情并扩展闲聊吐槽触发提示，针对林晓私聊提高表态灵敏度；同步拉长全局冷却。",
            expectedLift: "+15%",
            confidence: "high",
            patch: PolicyPatch(cooldownSeconds: 35, visualFallbackMode: "onMiss")
        )
        let warnings = StrategyExpertEngine.validateProposalConsistency(hollowProposal)
        XCTAssertEqual(warnings.count, 3)
        XCTAssertTrue(warnings.contains(where: { $0.contains("LAUGH") && $0.contains("preferredReactionEmojis") }))
        XCTAssertTrue(warnings.contains(where: { $0.contains("reactionTriggerHints") }))
        XCTAssertTrue(warnings.contains(where: { $0.contains("perChatOverrides") }))

        // Complete proposal passes with 0 warnings
        let completeProposal = PolicyProposal(
            shouldUpdate: true,
            rationale: "补齐用户高频使用的LAUGH/SALUTE表情并扩展闲聊吐槽触发提示，针对林晓私聊提高表态灵敏度。",
            expectedLift: "+15%",
            confidence: "high",
            patch: PolicyPatch(
                preferredReactionEmojis: ["OK", "THUMBSUP", "LAUGH", "SALUTE"],
                reactionTriggerHints: ["闲聊吐槽积极推 LAUGH/SALUTE"],
                perChatOverrides: [
                    PerChatOverridePatch(
                        chatId: "oc_dm_1",
                        chatName: "Alice Lin (林晓)",
                        reactionSensitivity: "proactive",
                        preferredEmojis: ["LAUGH", "SALUTE"]
                    ),
                ]
            )
        )
        XCTAssertTrue(StrategyExpertEngine.validateProposalConsistency(completeProposal).isEmpty)

        // Resilient decoding when a model nests reaction fields under `reactionPolicy` or uses short aliases
        let nestedJSON = """
        {
          "cooldownSeconds": 20,
          "reactionPolicy": {
            "enabled": true,
            "sensitivity": "proactive",
            "maxReactions": 2,
            "preferredEmojis": ["OK", "LAUGH", "SALUTE"],
            "triggerHints": ["闲聊接梗推 LAUGH"]
          }
        }
        """
        let decodedPatch = try JSONDecoder().decode(PolicyPatch.self, from: Data(nestedJSON.utf8))
        XCTAssertEqual(decodedPatch.reactionSensitivity, "proactive")
        XCTAssertEqual(decodedPatch.preferredReactionEmojis, ["OK", "LAUGH", "SALUTE"])
        XCTAssertEqual(decodedPatch.reactionTriggerHints, ["闲聊接梗推 LAUGH"])
        XCTAssertTrue(decodedPatch.hasAnyReactionChange)
    }

    func testFeishuThreadHelpersSearchRankingAndTelemetryPersistence() throws {
        // 1. Thread header, subtitle, placeholder, and search query selection
        XCTAssertTrue(AXTextCleaner.isThreadHeaderTitle("Thread"))
        XCTAssertTrue(AXTextCleaner.isThreadHeaderTitle("话题"))
        XCTAssertTrue(AXTextCleaner.isThreadHeaderTitle("话题详情"))
        XCTAssertFalse(AXTextCleaner.isThreadHeaderTitle("核心项目产研沟通群"))

        XCTAssertEqual(
            AXTextCleaner.extractParentChatNameFromThreadSubtitle("From PROJ-1024-看板"),
            "PROJ-1024-看板"
        )
        XCTAssertEqual(
            AXTextCleaner.extractParentChatNameFromThreadSubtitle("来自 核心项目产研沟通群"),
            "核心项目产研沟通群"
        )
        XCTAssertEqual(AXTextCleaner.extractUnsentDraft(value: "Reply in thread", placeholder: nil, chatName: "Thread"), "")
        XCTAssertEqual(AXTextCleaner.extractUnsentDraft(value: "回复话题", placeholder: nil, chatName: "话题"), "")
        XCTAssertEqual(AXTextCleaner.extractUnsentDraft(value: "收到我看下", placeholder: "Reply in thread", chatName: "Thread"), "收到我看下")

        let threadLines = [
            "Thread",
            "Kevin Sun (孙凯)",
            "预计明天吧 刚才又有代码进release ui自动化流程要重跑",
            "Alex Chen (陈明)",
            "ok",
            "192.0.2.10",
            "ok 加油",
        ]
        let queries = AXTextCleaner.selectThreadSearchQueries(
            from: threadLines,
            owner: OwnerProfile(selfId: "ou_me", selfName: "Alex Chen (陈明)", selfAliases: ["Alex Chen"])
        )
        XCTAssertFalse(queries.isEmpty)
        XCTAssertTrue(queries.contains(where: { $0.contains("预计明天吧") }))
        XCTAssertTrue(queries.contains(where: { $0.contains("192.0.2.10") }))
        XCTAssertFalse(queries.contains(where: { $0.contains("Kevin Sun") || $0 == "ok 加油" }))

        // 2. Parsing & ranking `im +messages-search` thread hits
        let searchPayload: [String: Any] = [
            "ok": true,
            "data": [
                "messages": [
                    [
                        "message_id": "om_non_thread",
                        "chat_id": "oc_old",
                        "chat_name": "旧群",
                        "content": "预计明天吧",
                        "create_time": "2026-03-23 13:29",
                        "deleted": false,
                    ],
                    [
                        "message_id": "om_other_thread",
                        "chat_id": "oc_other",
                        "chat_name": "其他群",
                        "thread_id": "omt_other",
                        "content": "预计明天吧别的讨论",
                        "create_time": "2026-12-08 10:00",
                        "deleted": false,
                    ],
                    [
                        "message_id": "om_target_thread",
                        "chat_id": "oc_target",
                        "chat_name": "PROJ-1024-看板",
                        "chat_type": "group",
                        "thread_id": "omt_demo_thread_01",
                        "content": "预计明天吧 刚才又有代码进release ui自动化流程要重跑",
                        "create_time": "2026-12-09 17:48",
                        "deleted": false,
                    ],
                ],
            ],
        ]
        let hits = LarkCLIClient.parseThreadSearchHits(from: searchPayload)
        XCTAssertEqual(hits.count, 2) // non-thread filtered out
        let best = ContextProvider.selectBestThreadSearchHit(hits, visibleLines: threadLines, preferredChatId: "oc_target")
        XCTAssertEqual(best?.threadId, "omt_demo_thread_01")
        XCTAssertEqual(best?.chatName, "PROJ-1024-看板")

        // 3. Prompt & Decision body include explicit Thread context
        let promptText = PromptBuilder.buildReplyUserPrompt(
            chatName: "PROJ-1024 · 话题",
            messages: [],
            axVisibleFallback: threadLines,
            hasVisualAttachment: false,
            isLastMessageFromSelf: false,
            isThread: true
        )
        XCTAssertTrue(promptText.contains("[飞书话题 Thread]"))

        let decBody = try GeminiClient.buildReactionDecisionRequestBody(
            owner: OwnerProfile(selfId: "ou_me", selfName: "Alex Chen"),
            chatName: "PROJ-1024 · 话题",
            chatType: "thread",
            messages: [],
            axVisibleFallback: threadLines,
            policy: EffectiveChatPolicy()
        )
        let decObj = try XCTUnwrap(JSONSerialization.jsonObject(with: decBody) as? [String: Any])
        XCTAssertTrue(((decObj["input"] as? String) ?? "").contains("话题串 (thread)"))

        // 4. TelemetryStore persists & returns `threadId` for 90s thread reconciliation
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp-thread-tel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TelemetryStore(dbURL: dir.appendingPathComponent("telemetry.sqlite3"))
        let past = Date().addingTimeInterval(-120)
        store.recordShown(
            eventId: "th-evt-1",
            shownAt: past,
            policyVersion: 5,
            chatId: "oc_target",
            chatName: "PROJ-1024 · 话题",
            chatType: "thread",
            triggerSource: "auto-live",
            lastIncomingMsgId: "om_target_thread",
            incomingText: "预计明天吧",
            pills: ["好的辛苦", "收到"],
            latencyMs: 600,
            modelName: "gemini-3.5-flash-lite",
            threadId: "omt_demo_thread_01"
        )
        let pending = store.fetchPendingReconciliation(olderThanSeconds: 90)
        XCTAssertEqual(pending.first?.threadId, "omt_demo_thread_01")
        XCTAssertEqual(pending.first?.chatType, "thread")
    }
}
