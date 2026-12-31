import CoreGraphics
import Foundation
import SQLite3
import XCTest
@testable import LarkPredictCore

final class LarkPredictCoreTests: XCTestCase {
    // MARK: - OverlayGeometryTests

    func testCGRectToAppKitConversion() {
        let mainHeight: CGFloat = 1080
        let cg = CGRect(x: 400, y: 800, width: 600, height: 80)
        let appKit = OverlayGeometry.cgRectToAppKit(cg, mainDisplayHeight: mainHeight)
        XCTAssertEqual(appKit.origin.x, 400)
        XCTAssertEqual(appKit.origin.y, 200)
        XCTAssertEqual(appKit.width, 600)
        XCTAssertEqual(appKit.height, 80)
    }

    func testOverlayAnchoredAboveValidInputBox() {
        let winCG = CGRect(x: 100, y: 100, width: 1000, height: 700)
        let inputCG = CGRect(x: 420, y: 690, width: 640, height: 80)
        let screen = CGRect(x: 0, y: 30, width: 1920, height: 1020)

        let frame = OverlayGeometry.computeOverlayFrame(
            windowFrameCG: winCG,
            inputBoxFrameCG: inputCG,
            panelSize: CGSize(width: 500, height: 44),
            verticalOffset: 10,
            mainDisplayHeight: 1080,
            screenVisibleFramesAppKit: [screen]
        )

        // inputCG maxY = 770 -> AppKit minY = 1080 - 770 = 310 -> AppKit maxY = 310 + 80 = 390
        XCTAssertEqual(frame.origin.x, 420)
        XCTAssertEqual(frame.origin.y, 400)
    }

    func testOverlayUsesFallbackAnchorAndClampsToScreen() {
        let winCG = CGRect(x: 1500, y: 50, width: 800, height: 600)
        let screen = CGRect(x: 0, y: 30, width: 1920, height: 1020)

        let frame = OverlayGeometry.computeOverlayFrame(
            windowFrameCG: winCG,
            inputBoxFrameCG: nil,
            panelSize: CGSize(width: 560, height: 44),
            verticalOffset: 10,
            mainDisplayHeight: 1080,
            screenVisibleFramesAppKit: [screen]
        )

        // Clamped within right screen boundary (1920 - 560 - 8 = 1352)
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX - 8)
        XCTAssertGreaterThanOrEqual(frame.minY, screen.minY + 8)
    }

    func testThemeClassifierMatchesWindowsThreshold() {
        XCTAssertTrue(ThemeClassifier.isDarkSurface(r: 30, g: 30, b: 32))
        XCTAssertTrue(ThemeClassifier.isDarkSurface(r: 100, g: 100, b: 100))
        XCTAssertFalse(ThemeClassifier.isDarkSurface(r: 130, g: 130, b: 130))
        XCTAssertFalse(ThemeClassifier.isDarkSurface(r: 245, g: 245, b: 245))
        XCTAssertTrue(ThemeClassifier.majorityIsDark([true, true, false, false, true]))
        XCTAssertFalse(ThemeClassifier.majorityIsDark([true, false, false, false, true]))
        XCTAssertFalse(ThemeClassifier.majorityIsDark([]))
    }

    func testEmptyCaptureIsNotADarkTheme() {
        let empty = ThemeClassifier.Pixel(r: 0, g: 0, b: 0, a: 0)
        let white = ThemeClassifier.Pixel(r: 216, g: 216, b: 216, a: 216)
        let dark = ThemeClassifier.Pixel(r: 30, g: 30, b: 32, a: 255)
        XCTAssertNil(ThemeClassifier.isDark(premultiplied: Array(repeating: empty, count: 5)))
        XCTAssertEqual(ThemeClassifier.isDark(premultiplied: [empty, empty, empty, white, white]), false)
        XCTAssertEqual(ThemeClassifier.isDark(premultiplied: [dark, dark, dark, white, empty]), true)
    }

    func testOverlayPanelBottomNeverDipsIntoInputTextLine() {
        // Plan A (slim gutter fit): production passes verticalOffset - breathingMargin = 0 net,
        // so the panel bottom edge must land exactly on the input anchor's top edge — never below it,
        // which would overlap the input text line and swallow focus clicks.
        let winCG = CGRect(x: 18, y: 102, width: 1865, height: 1095)
        let inputCG = CGRect(x: 924, y: 1134, width: 663, height: 22)
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1200)

        let frame = OverlayGeometry.computeOverlayFrame(
            windowFrameCG: winCG,
            inputBoxFrameCG: inputCG,
            panelSize: CGSize(width: 540, height: 30),
            verticalOffset: 0,
            mainDisplayHeight: 1200,
            screenVisibleFramesAppKit: [screen]
        )

        // inputCG top edge (CG y=1134) -> AppKit maxY = 1200 - 1134 = 66.
        // Panel bottom edge (AppKit origin.y) must equal 66 exactly.
        XCTAssertEqual(frame.origin.y, 66, accuracy: 0.5)
        XCTAssertEqual(frame.origin.x, 924)
    }

    func testOverlayVerticalOffsetDefaultsToPlanAGutterGap() {
        XCTAssertEqual(LarkPredictConfig().overlayVerticalOffset, 3)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-offset-test-\(UUID().uuidString)")
        let cfgURL = tmpDir.appendingPathComponent("config.json")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try? Data("{\"model\":\"x\"}".utf8).write(to: cfgURL)
        XCTAssertEqual(ConfigStore.load(from: cfgURL).overlayVerticalOffset, 3)
    }

    // MARK: - AXTextCleanerTests

    func testStripInvisibleAndDraftExtraction() {
        let emptyLarkText = "Message 产品答疑群\n\u{200B}\n\u{200B}"
        XCTAssertEqual(AXTextCleaner.extractChatNameFromPlaceholder(emptyLarkText), "产品答疑群")
        XCTAssertEqual(
            AXTextCleaner.extractUnsentDraft(
                value: emptyLarkText,
                placeholder: "Message 产品答疑群",
                chatName: "产品答疑群"
            ),
            ""
        )
        XCTAssertEqual(
            AXTextCleaner.extractUnsentDraft(
                value: "\u{200B}收到，我看下",
                placeholder: "Message 产品答疑群",
                chatName: "产品答疑群"
            ),
            "收到，我看下"
        )
    }

    func testMediaOrCardDetection() {
        XCTAssertTrue(AXTextCleaner.detectMediaOrCard(texts: ["发了一张截图", "[Image]"], imageDescriptions: []))
        XCTAssertTrue(AXTextCleaner.detectMediaOrCard(texts: ["周报数据.xlsx"], imageDescriptions: []))
        XCTAssertTrue(AXTextCleaner.detectMediaOrCard(texts: [], imageDescriptions: ["/image?resource_type=image&key=abc"]))
        XCTAssertFalse(AXTextCleaner.detectMediaOrCard(texts: ["好的收到"], imageDescriptions: ["doubao avatar"]))
    }

    func testContinuationOverlapStripping() {
        XCTAssertEqual(
            AXTextCleaner.stripDraftOverlap(draft: "收到，我这就", continuation: "我这就去看一下。"),
            "去看一下。"
        )
        XCTAssertEqual(
            AXTextCleaner.stripDraftOverlap(draft: "好的，", continuation: "好的，没问题"),
            "没问题"
        )
    }

    // MARK: - PredictionCacheTests

    func testLRUCacheEvictionAndTTL() {
        let cache = PredictionCache(capacity: 2, ttlSeconds: 60)
        let t0 = Date(timeIntervalSince1970: 1000)

        let k1 = PredictionCache.CacheKey(chatId: "c1", lastMessageId: "m1", model: "gemini-4-hydrogen")
        let k2 = PredictionCache.CacheKey(chatId: "c2", lastMessageId: "m2", model: "gemini-4-hydrogen")
        let k3 = PredictionCache.CacheKey(chatId: "c3", lastMessageId: "m3", model: "gemini-4-hydrogen")

        let s1 = [ReplySuggestion(label: "确认", text: "收到")]
        cache.set(k1, suggestions: s1, usedVisualContext: false, now: t0)
        cache.set(k2, suggestions: s1, usedVisualContext: false, now: t0)
        // Touch k1 so k2 becomes LRU
        XCTAssertNotNil(cache.get(k1, now: t0.addingTimeInterval(5)))

        cache.set(k3, suggestions: s1, usedVisualContext: true, now: t0.addingTimeInterval(10))
        XCTAssertEqual(cache.count, 2)
        XCTAssertNotNil(cache.get(k1, now: t0.addingTimeInterval(15)))
        XCTAssertNil(cache.get(k2, now: t0.addingTimeInterval(15)))
        XCTAssertNotNil(cache.get(k3, now: t0.addingTimeInterval(15)))

        // TTL expiry
        XCTAssertNil(cache.get(k1, now: t0.addingTimeInterval(61)))
    }

    // MARK: - GeminiClientTests

    func testThinkingLevelEnforcementAndSchema() throws {
        XCTAssertEqual(GeminiClient.thinkingLevel(for: "gemini-4-hydrogen"), "LOW")
        XCTAssertNotEqual(GeminiClient.thinkingLevel(for: "gemini-4-hydrogen"), "MINIMAL")
        XCTAssertEqual(GeminiClient.thinkingLevel(for: "gemini-3.5-flash-lite"), "MINIMAL")

        let fakeImg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let body = try GeminiClient.buildReplyRequestBody(
            model: "gemini-4-hydrogen",
            systemInstruction: "sys",
            userPrompt: "usr",
            jpegImageData: fakeImg
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let genCfg = try XCTUnwrap(json["generationConfig"] as? [String: Any])
        let thinking = try XCTUnwrap(genCfg["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking["thinkingLevel"] as? String, "LOW")
        XCTAssertEqual(genCfg["responseMimeType"] as? String, "application/json")

        let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotNil(parts[1]["inlineData"])
    }

    func testParseSuggestionsEnvelope() throws {
        let raw: [String: Any] = [
            "candidates": [
                [
                    "content": [
                        "parts": [
                            [
                                "text": "{\"suggestions\":[{\"label\":\"确认\",\"text\":\" 收到，这就看 \"},{\"label\":\"追问\",\"text\":\"大概几点发布？\"},{\"label\":\"拉人\",\"text\":\"我拉一下研发\"},{\"label\":\"多余\",\"text\":\"不该超过三条\"}]}",
                            ],
                        ],
                    ],
                ],
            ],
            "usageMetadata": [
                "promptTokenCount": 120,
                "thoughtsTokenCount": 300,
                "candidatesTokenCount": 42,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let parsed = try GeminiClient.parseSuggestionsEnvelope(from: data)
        XCTAssertEqual(parsed.suggestions.count, 3)
        XCTAssertEqual(parsed.suggestions[0].label, "确认")
        XCTAssertEqual(parsed.suggestions[0].text, "收到，这就看")
        XCTAssertEqual(parsed.thoughtsTokens, 300)
    }

    // MARK: - ConfigAndContextTests

    func testConfigStoreRoundTripAndDefaults() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-test-\(UUID().uuidString)")
        let cfgURL = tmpDir.appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var cfg = LarkPredictConfig()
        XCTAssertFalse(cfg.shiftClickSendEnabled)
        XCTAssertEqual(cfg.model, "gemini-4-hydrogen")
        cfg.mutedChats = ["EBK信息oncall群", "oc_123"]
        cfg.styleSamples = ["收到，我看下"]
        XCTAssertTrue(ConfigStore.save(cfg, to: cfgURL))

        let loaded = ConfigStore.load(from: cfgURL)
        XCTAssertEqual(loaded, cfg)

        // Verify partial JSON gracefully inherits defaults
        let partial = Data("{\"model\":\"gemini-3.5-flash-lite\"}".utf8)
        try partial.write(to: cfgURL)
        let partialLoaded = ConfigStore.load(from: cfgURL)
        XCTAssertEqual(partialLoaded.model, "gemini-3.5-flash-lite")
        XCTAssertFalse(partialLoaded.shiftClickSendEnabled)
        XCTAssertTrue(partialLoaded.enabled)
    }

    func testAdoptActionDefaultsAndBackwardCompatibility() throws {
        XCTAssertEqual(LarkPredictConfig().adoptAction, .fill)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-adopt-test-\(UUID().uuidString)")
        let cfgURL = tmpDir.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try Data("{\"model\":\"x\"}".utf8).write(to: cfgURL)
        XCTAssertEqual(ConfigStore.load(from: cfgURL).adoptAction, .fill)

        try Data("{\"adoptAction\":\"send\"}".utf8).write(to: cfgURL)
        XCTAssertEqual(ConfigStore.load(from: cfgURL).adoptAction, .send)

        try Data("{\"adoptAction\":\"bogus\"}".utf8).write(to: cfgURL)
        let bogusLoaded = ConfigStore.load(from: cfgURL)
        XCTAssertEqual(bogusLoaded.adoptAction, .fill)
        XCTAssertTrue(bogusLoaded.enabled)

        var cfg = LarkPredictConfig()
        cfg.adoptAction = .send
        XCTAssertTrue(ConfigStore.save(cfg, to: cfgURL))
        XCTAssertEqual(ConfigStore.load(from: cfgURL).adoptAction, .send)
    }

    func testAdoptPolicyShouldSendTruthTable() {
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .fill, shiftHeld: false, shiftClickSendEnabled: false))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .fill, shiftHeld: false, shiftClickSendEnabled: true))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .fill, shiftHeld: true, shiftClickSendEnabled: false))
        XCTAssertTrue(AdoptPolicy.shouldSend(action: .fill, shiftHeld: true, shiftClickSendEnabled: true))
        XCTAssertTrue(AdoptPolicy.shouldSend(action: .send, shiftHeld: false, shiftClickSendEnabled: false))
        XCTAssertTrue(AdoptPolicy.shouldSend(action: .send, shiftHeld: false, shiftClickSendEnabled: true))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .send, shiftHeld: true, shiftClickSendEnabled: false))
        XCTAssertFalse(AdoptPolicy.shouldSend(action: .send, shiftHeld: true, shiftClickSendEnabled: true))
    }

    func testAdoptPolicySendGuard() {
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "照常开，3 点见", pastedText: "照常开，3 点见"), .send)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: " 照常开，3 点见\n", pastedText: "照常开，3 点见"), .send)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "\u{200B}照常开，3 点见", pastedText: "照常开，3 点见"), .send)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: nil, pastedText: "照常开，3 点见"), .wait)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "", pastedText: "照常开，3 点见"), .wait)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "我先说一句照常开，3 点见", pastedText: "照常开，3 点见"), .abort)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "照常开", pastedText: "照常开，3 点见"), .abort)
        XCTAssertEqual(AdoptPolicy.sendGuard(draftAfterPaste: "x", pastedText: "  "), .abort)
    }

    func testMutedAndSelfDetection() {
        XCTAssertTrue(ContextProvider.isMuted(chatId: "oc_abc", chatName: "日常群", mutedChats: ["oc_abc"]))
        XCTAssertTrue(ContextProvider.isMuted(chatId: "oc_xyz", chatName: "服务告警oncall群", mutedChats: ["oncall"]))
        XCTAssertFalse(ContextProvider.isMuted(chatId: "oc_xyz", chatName: "产品答疑群", mutedChats: ["oncall"]))

        let owner = OwnerProfile(
            selfId: "ou_demo_owner_01",
            selfName: "Alex Chen (陈明)",
            selfAliases: ["Alex Chen", "陈明", "Alex"]
        )
        XCTAssertTrue(owner.isSelf(senderId: "ou_demo_owner_01", senderName: "Other"))
        XCTAssertTrue(owner.isSelf(senderId: "", senderName: "Alex Chen"))
        XCTAssertFalse(owner.isSelf(senderId: "ou_other", senderName: "David Wu (吴达)"))
    }

    func testLarkCLIEnvStripsProxies() {
        let env = LarkCLIClient.sanitizedEnvironment(base: [
            "PATH": "/usr/bin",
            "http_proxy": "http://127.0.0.1:7890",
            "HTTPS_PROXY": "http://127.0.0.1:7890",
            "all_proxy": "socks5://127.0.0.1:7891",
        ])
        XCTAssertNil(env["http_proxy"])
        XCTAssertNil(env["HTTPS_PROXY"])
        XCTAssertNil(env["all_proxy"])
        XCTAssertEqual(env["LARKSUITE_CLI_NO_UPDATE_NOTIFIER"], "1")
        XCTAssertEqual(env["LARKSUITE_CLI_NO_SKILLS_NOTIFIER"], "1")
        let pathParts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(pathParts.contains("/opt/homebrew/bin"))
        XCTAssertTrue(pathParts.contains("/usr/local/bin"))
        XCTAssertTrue(pathParts.contains("/usr/bin"))
    }

    func testSQLiteInboxReaderHandlesWALDatabaseWithoutSHM() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-sql-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("inbox.sqlite3")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        guard let db else { return }

        let setupSQL = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE messages (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL);
            CREATE TABLE context_cache (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL, cached_at REAL NOT NULL);
            CREATE TABLE profiles (chat_id TEXT PRIMARY KEY, version INTEGER NOT NULL, data TEXT NOT NULL, expires_at REAL NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO messages (id, chat_id, payload, created_at) VALUES (
                'om_1',
                'oc_test_wal',
                '{"id":"om_1","chat_id":"oc_test_wal","chat_name":"测试群","chat_type":"group","sender_id":"ou_2","sender_name":"同事","sender_type":"user","type":"text","text":"今天几点对齐？","created_at":1793863140.0}',
                1793863140.0
            );
            """
        XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)

        let reader = SQLiteInboxReader(dbPath: dbURL.path)
        let hit = reader.lookupChat(byName: "测试群")
        XCTAssertEqual(hit?.chatId, "oc_test_wal")
        XCTAssertEqual(hit?.chatType, "group")

        let fetched = reader.fetchRecentMessages(chatId: "oc_test_wal", limit: 5)
        XCTAssertEqual(fetched.messages.count, 1)
        XCTAssertEqual(fetched.messages.first?.text, "今天几点对齐？")
    }

    func testWhitelistDefaultsAndBackwardCompatibility() throws {
        let cfg = LarkPredictConfig()
        XCTAssertTrue(cfg.whitelistOnly)
        XCTAssertEqual(cfg.allowedChats, [])

        // Legacy config JSON missing whitelistOnly / allowedChats should safely default to whitelistOnly=true, allowedChats=[]
        let legacyData = Data("{\"model\":\"gemini-4-hydrogen\",\"mutedChats\":[\"oncall\"]}".utf8)
        let decoded = try JSONDecoder().decode(LarkPredictConfig.self, from: legacyData)
        XCTAssertTrue(decoded.whitelistOnly)
        XCTAssertEqual(decoded.allowedChats, [])
        XCTAssertEqual(decoded.mutedChats, ["oncall"])
    }

    func testWhitelistPolicyMatchingAndPrecedence() {
        // Empty whitelist blocks everything when whitelistOnly = true
        XCTAssertFalse(ContextProvider.isChatAllowed(
            chatId: "oc_123",
            chatName: "产品答疑群",
            whitelistOnly: true,
            allowedChats: [],
            mutedChats: []
        ))

        // Blank entries must not match anything
        XCTAssertFalse(ContextProvider.isChatAllowed(
            chatId: "oc_123",
            chatName: "产品答疑群",
            whitelistOnly: true,
            allowedChats: ["", "   \n  "],
            mutedChats: []
        ))

        // Substring (case-insensitive) and exact chatId match
        XCTAssertTrue(ContextProvider.isChatAllowed(
            chatId: "",
            chatName: "Q4 Project Launch 需求预审群",
            whitelistOnly: true,
            allowedChats: ["project launch"],
            mutedChats: []
        ))
        XCTAssertTrue(ContextProvider.isChatAllowed(
            chatId: "oc_target_999",
            chatName: "未匹配标题",
            whitelistOnly: true,
            allowedChats: ["oc_target_999"],
            mutedChats: []
        ))
        XCTAssertFalse(ContextProvider.isChatAllowed(
            chatId: "oc_other",
            chatName: "闲聊水群",
            whitelistOnly: true,
            allowedChats: ["产品答疑", "oc_target_999"],
            mutedChats: []
        ))

        // Explicit mute overrides whitelist
        XCTAssertFalse(ContextProvider.isChatAllowed(
            chatId: "oc_target_999",
            chatName: "服务告警oncall群",
            whitelistOnly: true,
            allowedChats: ["oc_target_999", "服务告警"],
            mutedChats: ["oncall"]
        ))

        // When whitelistOnly = false, non-muted chats are allowed and muted chats are blocked
        XCTAssertTrue(ContextProvider.isChatAllowed(
            chatId: "oc_any",
            chatName: "随便一个群",
            whitelistOnly: false,
            allowedChats: [],
            mutedChats: ["oncall"]
        ))
        XCTAssertFalse(ContextProvider.isChatAllowed(
            chatId: "oc_any",
            chatName: "服务告警oncall群",
            whitelistOnly: false,
            allowedChats: [],
            mutedChats: ["oncall"]
        ))
    }

    func testSQLiteLookupDoesNotFuzzyMatchGroupForP2PName() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-sql-exact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("inbox.sqlite3")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        guard let db else { return }

        let setupSQL = """
            CREATE TABLE messages (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL);
            CREATE TABLE context_cache (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL, cached_at REAL NOT NULL);
            CREATE TABLE profiles (chat_id TEXT PRIMARY KEY, version INTEGER NOT NULL, data TEXT NOT NULL, expires_at REAL NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO messages (id, chat_id, payload, created_at) VALUES (
                'om_group',
                'oc_group_1',
                '{"id":"om_group","chat_id":"oc_group_1","chat_name":"Mei Li (李梅), Alex Chen (陈明)","chat_type":"group","sender_id":"ou_2","sender_name":"Mei Li (李梅)","sender_type":"user","type":"text","text":"旧群聊消息","created_at":1700000000.0}',
                1700000000.0
            );
            """
        XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)

        let reader = SQLiteInboxReader(dbPath: dbURL.path)
        XCTAssertNil(reader.lookupChat(byName: "Mei Li (李梅)"))
        XCTAssertEqual(reader.lookupChat(byName: "Mei Li (李梅), Alex Chen (陈明)")?.chatId, "oc_group_1")
    }

    func testStaleSQLiteMessagesFallBackToLiveAX() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("inbox.sqlite3")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        guard let db else { return }

        let staleTimestamp = Date().timeIntervalSince1970 - 7200.0
        let setupSQL = """
            CREATE TABLE messages (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL);
            CREATE TABLE context_cache (id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL, cached_at REAL NOT NULL);
            CREATE TABLE profiles (chat_id TEXT PRIMARY KEY, version INTEGER NOT NULL, data TEXT NOT NULL, expires_at REAL NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO messages (id, chat_id, payload, created_at) VALUES (
                'om_old',
                'oc_p2p_stale',
                '{"id":"om_old","chat_id":"oc_p2p_stale","chat_name":"测试私聊","chat_type":"p2p","sender_id":"ou_other","sender_name":"测试同学","sender_type":"user","type":"text","text":"两小时前的旧话题","created_at":\(staleTimestamp)}',
                \(staleTimestamp)
            );
            """
        XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)

        var cfg = LarkPredictConfig()
        cfg.inboxSqlitePath = dbURL.path
        cfg.larkCliPath = tmpDir.appendingPathComponent("nonexistent-lark-cli").path

        let provider = ContextProvider(config: cfg)
        let snap = AXChatSnapshot(
            windowFrameCG: CGRect(x: 0, y: 0, width: 1000, height: 700),
            inputBoxFrameCG: CGRect(x: 350, y: 600, width: 600, height: 80),
            chatName: "测试私聊",
            draftText: "",
            isInputFocused: false,
            visibleMessages: ["我试试看，谢啦"],
            hasRecentMediaOrCard: false,
            contentFingerprint: "测试私聊#我试试看，谢啦"
        )

        let resolved = await provider.resolveContext(axSnapshot: snap, forceRefresh: false)
        XCTAssertEqual(resolved.sourceDescription, "ax-visible")
        XCTAssertEqual(resolved.messages.count, 1)
        XCTAssertTrue(resolved.messages.first?.text.contains("我试试看，谢啦") == true)
        XCTAssertFalse(resolved.messages.first?.text.contains("两小时前的旧话题") == true)
    }

    func testCancellationCheckRecognizesURLCancelledAndSwiftCancellation() {
        XCTAssertTrue(CancellationCheck.isCancelled(CancellationError()))
        XCTAssertTrue(CancellationCheck.isCancelled(URLError(.cancelled)))
        XCTAssertFalse(CancellationCheck.isCancelled(URLError(.timedOut)))
    }

    func testChromeAndNoiseLineFilteringAndMessageFingerprint() {
        let noisyAX = [
            "Victor Zhao (赵维)",
            "Chat",
            "Docs",
            "Pinned",
            "Jun 17",
            "2:38 PM",
            "12:06 AM",
            "1 reply",
            "Unread",
            "New",
            "Default emojis",
            "Message Victor Zhao (赵维)",
            "Shift + Enter to add a new line",
        ]
        XCTAssertEqual(
            AXTextCleaner.filterRealMessageLines(noisyAX, chatName: "Victor Zhao (赵维)"),
            []
        )

        let chromeOnlyFP = AXTextCleaner.buildMessageFingerprint(
            chatName: "Victor Zhao (赵维)",
            visibleMessages: noisyAX
        )
        XCTAssertEqual(chromeOnlyFP, "Victor Zhao (赵维)#")
        XCTAssertFalse(PredictionCache.isUsableFingerprint(chromeOnlyFP))
        XCTAssertFalse(PredictionCache.isUsableFingerprint("Paul He (何鹏)#12:21 AM|Shift + Enter to add a new line"))
        XCTAssertFalse(PredictionCache.isUsableFingerprint("核心项目产研沟通群#12:06 AM|Unread|Pinned"))

        let mixedAX = noisyAX + [
            "了解，那应该有更好的方法，可以直接让策略平台小助手帮你们总结",
            "https://internal-tool.example.com/",
            "可以尝试下",
            "Reply to Victor Zhao (赵维): 好滴",
        ]
        let cleaned = AXTextCleaner.filterRealMessageLines(mixedAX, chatName: "Victor Zhao (赵维)")
        XCTAssertEqual(cleaned.count, 4)
        XCTAssertEqual(cleaned.first, "了解，那应该有更好的方法，可以直接让策略平台小助手帮你们总结")
        XCTAssertEqual(cleaned.last, "Reply to Victor Zhao (赵维): 好滴")

        let usableFP = AXTextCleaner.buildMessageFingerprint(
            chatName: "Victor Zhao (赵维)",
            visibleMessages: mixedAX
        )
        XCTAssertTrue(PredictionCache.isUsableFingerprint(usableFP))
    }

    func testStrictP2PNameMatchingAndGroupTitleEllipsis() {
        let fourPersonGroup = "Alice Lin (林晓), Grace Zhou (周若), Alex Chen (陈明), Nina Sun (孙宁)"
        XCTAssertTrue(ContextProvider.looksLikeMultiPersonGroupName(fourPersonGroup))
        XCTAssertFalse(ContextProvider.looksLikeMultiPersonGroupName("Victor Zhao (赵维)"))

        // Must never bind a multi-person group to a 1v1 P2P colleague
        XCTAssertFalse(ContextProvider.isExactP2PNameMatch(chatName: fourPersonGroup, candidateName: "Alice Lin (林晓)"))
        XCTAssertFalse(ContextProvider.isExactP2PNameMatch(chatName: "Alice Lin (林晓)", candidateName: fourPersonGroup))

        // Valid single-person exact & bilingual variant matching
        XCTAssertTrue(ContextProvider.isExactP2PNameMatch(chatName: "Victor Zhao (赵维)", candidateName: "Victor Zhao (赵维)"))
        XCTAssertTrue(ContextProvider.isExactP2PNameMatch(chatName: "Victor Zhao (赵维)", candidateName: "赵维"))
        XCTAssertTrue(ContextProvider.isExactP2PNameMatch(chatName: "Victor Zhao (赵维)", candidateName: "victor zhao"))
        XCTAssertFalse(ContextProvider.isExactP2PNameMatch(chatName: "Victor Zhao (赵维)", candidateName: "Zhao"))

        // Truncated group title matching from Feishu `+chat-search`
        XCTAssertTrue(LarkCLIClient.matchesGroupTitle(
            query: fourPersonGroup,
            candidate: "Alice Lin (林晓), Grace Zhou (周若), Alex Chen (陈明), Nina Sun ..."
        ))
        // Must not match a P2P name against a truncated multi-person group containing that name
        XCTAssertFalse(LarkCLIClient.matchesGroupTitle(
            query: "Victor Zhao (赵维)",
            candidate: "Grace Zhou (周若), Alex Chen (陈明), Mei Li (李梅), Victor ..."
        ))
    }

    func testChatIdCacheHealsCorruptedMultiPersonP2PEntryOnLoad() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-heal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cacheURL = tmpDir.appendingPathComponent("chat-id-cache.json")
        let fourPersonGroup = "Alice Lin (林晓), Grace Zhou (周若), Alex Chen (陈明), Nina Sun (孙宁)"
        let seeded: [String: [String: String]] = [
            fourPersonGroup: ["chatId": "oc_wrong_p2p", "chatType": "p2p"],
            "Victor Zhao (赵维)": ["chatId": "oc_valid_victor", "chatType": "p2p"],
        ]
        try JSONSerialization.data(withJSONObject: seeded, options: [.prettyPrinted]).write(to: cacheURL)

        var cfg = LarkPredictConfig()
        cfg.inboxSqlitePath = tmpDir.appendingPathComponent("missing.sqlite3").path
        cfg.larkCliPath = "/nonexistent/lark-cli"

        let provider = ContextProvider(config: cfg, chatIdCacheURL: cacheURL)
        let healedGroupId = await provider.resolveLocalChatId(chatName: fourPersonGroup)
        let validP2PId = await provider.resolveLocalChatId(chatName: "Victor Zhao (赵维)")
        XCTAssertEqual(healedGroupId, "")
        XCTAssertEqual(validP2PId, "oc_valid_victor")
    }

    func testContextProviderRejectsChromeOnlyAXAndPreservesMultipleRealAXMessages() async {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-ax-empty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var cfg = LarkPredictConfig()
        cfg.inboxSqlitePath = tmpDir.appendingPathComponent("missing.sqlite3").path
        cfg.larkCliPath = "/nonexistent/lark-cli"
        let provider = ContextProvider(config: cfg, chatIdCacheURL: tmpDir.appendingPathComponent("cache.json"))

        // Chrome-only AX snapshot -> must produce 0 messages (`ax-empty`), never fabricate a message from Shift+Enter
        let chromeSnap = AXChatSnapshot(
            windowFrameCG: CGRect(x: 0, y: 0, width: 1000, height: 700),
            inputBoxFrameCG: CGRect(x: 350, y: 600, width: 600, height: 80),
            chatName: "Victor Zhao (赵维)",
            draftText: "",
            isInputFocused: false,
            visibleMessages: ["Jun 17", "2:38 PM", "Shift + Enter to add a new line"],
            hasRecentMediaOrCard: false,
            contentFingerprint: "Victor Zhao (赵维)#"
        )
        let emptyResolved = await provider.resolveContext(axSnapshot: chromeSnap, forceRefresh: false)
        XCTAssertEqual(emptyResolved.messages.count, 0)
        XCTAssertEqual(emptyResolved.sourceDescription, "ax-empty")
        XCTAssertTrue(emptyResolved.shouldAttachVisualFallback)

        // Multi-line real AX messages -> separate chronological ChatMessages so latest message is always last
        let realSnap = AXChatSnapshot(
            windowFrameCG: CGRect(x: 0, y: 0, width: 1000, height: 700),
            inputBoxFrameCG: CGRect(x: 350, y: 600, width: 600, height: 80),
            chatName: "Victor Zhao (赵维)",
            draftText: "",
            isInputFocused: false,
            visibleMessages: [
                "Jun 17",
                "可以直接让策略平台小助手帮你们总结",
                "https://internal-tool.example.com/",
                "可以尝试下",
                "Shift + Enter to add a new line",
            ],
            hasRecentMediaOrCard: false,
            contentFingerprint: "Victor Zhao (赵维)#可以尝试下"
        )
        let realResolved = await provider.resolveContext(axSnapshot: realSnap, forceRefresh: false)
        XCTAssertEqual(realResolved.sourceDescription, "ax-visible")
        XCTAssertEqual(realResolved.messages.count, 3)
        XCTAssertEqual(realResolved.messages.last?.text, "可以尝试下")
        XCTAssertTrue(realResolved.messages.last?.id.hasPrefix("ax-") == true)
    }

    func testPromptBuilderTailClipsAXFallbackAndFiltersChrome() {
        let oldPrefix = String(repeating: "旧消息内容", count: 80)
        let latestTail = "可以直接让策略平台小助手帮你们总结 可以尝试下"
        let axMsg = ChatMessage(
            id: "ax-12345",
            chatId: "ax:test",
            senderId: "",
            senderName: "",
            senderType: "user",
            msgType: "text",
            text: oldPrefix + " " + latestTail,
            createdAt: 1000
        )
        let prompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "Victor Zhao (赵维)",
            messages: [axMsg],
            axVisibleFallback: [],
            hasVisualAttachment: false
        )
        XCTAssertTrue(prompt.contains(latestTail))

        let fallbackPrompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "Paul He (何鹏)",
            messages: [],
            axVisibleFallback: ["12:21 AM", "Shift + Enter to add a new line"],
            hasVisualAttachment: false
        )
        XCTAssertFalse(fallbackPrompt.contains("Shift + Enter"))
        XCTAssertTrue(fallbackPrompt.contains("暂无历史文本"))
    }

    // MARK: - OpenRouterClient & Keychain Write Tests

    func testMainModelProviderDetectionAndConfigDefaults() throws {
        XCTAssertEqual(MainModelProvider.detect(for: "gemini-4-hydrogen"), .gemini)
        XCTAssertEqual(MainModelProvider.detect(for: "gemini-3.5-flash-lite"), .gemini)
        XCTAssertEqual(MainModelProvider.detect(for: "meta/muse-ember-1.1:free"), .openRouter)
        XCTAssertEqual(MainModelProvider.detect(for: "deepseek/deepseek-chat"), .openRouter)

        // Legacy config JSON missing OpenRouter fields must preserve defaults cleanly
        let legacy = Data("{\"model\":\"gemini-3.5-flash-lite\"}".utf8)
        let decoded = try JSONDecoder().decode(LarkPredictConfig.self, from: legacy)
        XCTAssertEqual(decoded.mainModelProvider, .gemini)
        XCTAssertEqual(decoded.openRouterBaseURL, "https://openrouter.ai/api/v1")
        XCTAssertEqual(decoded.openRouterKeychainService, "LarkPredict.OPENROUTER_API_KEY")
        XCTAssertEqual(decoded.openRouterKeychainAccount, "LarkPredict")
        XCTAssertEqual(decoded.openRouterReasoningEffort, "low")

        var orCfg = decoded
        orCfg.model = "meta/muse-ember-1.1:free"
        XCTAssertEqual(orCfg.mainModelProvider, .openRouter)
        XCTAssertEqual(orCfg.normalizedOpenRouterModelId, "meta/muse-ember-1.1:free")

        var legacyAliasCfg = decoded
        legacyAliasCfg.model = "muse-ember-1.1-free"
        XCTAssertEqual(legacyAliasCfg.mainModelProvider, .openRouter)
        XCTAssertEqual(legacyAliasCfg.normalizedOpenRouterModelId, "meta/muse-ember-1.1:free")
    }

    func testOpenRouterChatCompletionsRequestBodyAndEndpoints() throws {
        XCTAssertEqual(
            OpenRouterClient.chatCompletionsURL(baseURL: "https://openrouter.ai/api/v1/")?.absoluteString,
            "https://openrouter.ai/api/v1/chat/completions"
        )
        XCTAssertEqual(
            OpenRouterClient.chatCompletionsURL(baseURL: "https://openrouter.ai/api/v1/chat/completions")?.absoluteString,
            "https://openrouter.ai/api/v1/chat/completions"
        )
        XCTAssertEqual(OpenRouterClient.normalizedReasoningEffort("MINIMAL"), "minimal")
        XCTAssertEqual(OpenRouterClient.normalizedReasoningEffort("invalid"), "low")

        let fakeImg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let body = try OpenRouterClient.buildReplyRequestBody(
            model: "meta/muse-ember-1.1:free",
            systemInstruction: "sys",
            userPrompt: "usr",
            jpegImageData: fakeImg,
            reasoningEffort: "low"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "meta/muse-ember-1.1:free")
        let reasoning = try XCTUnwrap(json["reasoning"] as? [String: Any])
        XCTAssertEqual(reasoning["effort"] as? String, "low")

        let respFmt = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(respFmt["type"] as? String, "json_schema")
        let schemaWrap = try XCTUnwrap(respFmt["json_schema"] as? [String: Any])
        XCTAssertEqual(schemaWrap["strict"] as? Bool, true)

        let msgs = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(msgs.count, 2)
        let userParts = try XCTUnwrap(msgs[1]["content"] as? [[String: Any]])
        XCTAssertEqual(userParts.count, 2)
        XCTAssertEqual(userParts[0]["type"] as? String, "text")
        XCTAssertEqual(userParts[1]["type"] as? String, "image_url")
        let imgObj = try XCTUnwrap(userParts[1]["image_url"] as? [String: Any])
        XCTAssertTrue((imgObj["url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
    }

    func testOpenRouterParseChatCompletionsEnvelopeExtractsJSONAndUsage() throws {
        let raw: [String: Any] = [
            "id": "gen-123",
            "choices": [
                [
                    "message": [
                        "role": "assistant",
                        "reasoning": "internal chain of thought...",
                        "content": "```json\n{\"suggestions\":[{\"label\":\"确认\",\"text\":\" 收到，我马上看下 \"},{\"label\":\"追问\",\"text\":\"大概几点发布？\"},{\"label\":\"推进\",\"text\":\"好，待会同步\"},{\"label\":\"溢出\",\"text\":\"不应保留第四条\"}],\"reactions\":[{\"emojiType\":\"THUMBSUP\",\"label\":\"赞\"},{\"emojiType\":\"INVALID_EMOJI\",\"label\":\"无效\"}]}\n```",
                    ],
                ],
            ],
            "usage": [
                "prompt_tokens": 210,
                "completion_tokens": 68,
                "completion_tokens_details": [
                    "reasoning_tokens": 25,
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let parsed = try OpenRouterClient.parseChatCompletionsReplyEnvelope(from: data)
        XCTAssertEqual(parsed.suggestions.count, 3)
        XCTAssertEqual(parsed.suggestions[0].label, "确认")
        XCTAssertEqual(parsed.suggestions[0].text, "收到，我马上看下")
        XCTAssertEqual(parsed.reactions.count, 1)
        XCTAssertEqual(parsed.reactions[0].emojiType, "THUMBSUP")
        XCTAssertEqual(parsed.promptTokens, 210)
        XCTAssertEqual(parsed.thoughtsTokens, 25)
        XCTAssertEqual(parsed.candidateTokens, 68)
    }

    func testKeychainInteractiveUpsertCommandUsesHexEncodingAndRejectsUnsafeNames() throws {
        let cmd = try KeychainClient.buildSecurityInteractiveUpsertCommand(
            secret: "sk-or-v1-test\"$!@#",
            service: "LarkPredict.OPENROUTER_API_KEY",
            account: "LarkPredict"
        )
        XCTAssertTrue(cmd.hasPrefix("add-generic-password -U -a \"LarkPredict\" -s \"LarkPredict.OPENROUTER_API_KEY\" -T /usr/bin/security -X "))
        XCTAssertFalse(cmd.contains("sk-or-v1"))
        XCTAssertTrue(cmd.hasSuffix("\n"))

        XCTAssertThrowsError(try KeychainClient.buildSecurityInteractiveUpsertCommand(
            secret: "   ",
            service: "LarkPredict.OPENROUTER_API_KEY",
            account: "LarkPredict"
        ))
        XCTAssertThrowsError(try KeychainClient.buildSecurityInteractiveUpsertCommand(
            secret: "abc",
            service: "bad\"service",
            account: "LarkPredict"
        ))
    }

    func testAXWebAccessibilityWakePolicyIncludesChromiumAttributeAndThrottlesPerPid() {
        XCTAssertTrue(AXWebAccessibilityWakePolicy.wakeAttributes.contains("AXEnhancedUserInterface"))
        XCTAssertTrue(AXWebAccessibilityWakePolicy.wakeAttributes.contains("AXManualAccessibility"))
        XCTAssertEqual(AXWebAccessibilityWakePolicy.wakeAttributes.first, "AXEnhancedUserInterface")

        var policy = AXWebAccessibilityWakePolicy(retryIntervalSeconds: 2.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let first = policy.shouldWake(pid: 5326, force: false, now: t0)
        XCTAssertTrue(first.shouldSend)
        XCTAssertTrue(first.shouldLog)

        let throttled = policy.shouldWake(pid: 5326, force: false, now: t0.addingTimeInterval(0.5))
        XCTAssertFalse(throttled.shouldSend)
        XCTAssertFalse(throttled.shouldLog)

        let forced = policy.shouldWake(pid: 5326, force: true, now: t0.addingTimeInterval(0.6))
        XCTAssertTrue(forced.shouldSend)
        XCTAssertFalse(forced.shouldLog)

        let afterInterval = policy.shouldWake(pid: 5326, force: false, now: t0.addingTimeInterval(2.7))
        XCTAssertTrue(afterInterval.shouldSend)
        XCTAssertFalse(afterInterval.shouldLog)

        policy.clear(pid: 5326)
        let afterRestart = policy.shouldWake(pid: 5326, force: false, now: t0.addingTimeInterval(2.8))
        XCTAssertTrue(afterRestart.shouldSend)
        XCTAssertTrue(afterRestart.shouldLog)
    }
}
