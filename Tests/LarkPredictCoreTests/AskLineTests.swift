import XCTest
@testable import LarkPredictCore

final class AskLineTests: XCTestCase {
    private let owner = OwnerProfile(selfId: "ou_me", selfName: "陈一")

    private func message(_ sender: String, _ text: String, id: String = "om_1") -> ChatMessage {
        ChatMessage(id: id, chatId: "oc_1", senderId: sender, senderName: sender == "ou_me" ? "陈一" : "李雷",
                    senderType: "user", msgType: "text", text: text, createdAt: 1)
    }

    func testAskIsOnlyRequestedForLongMessagesFromSomeoneElse() {
        let long = String(repeating: "很长的背景", count: 30)
        XCTAssertTrue(AskLine.isWorthAsking(messages: [message("ou_bob", long)], owner: owner))
        XCTAssertTrue(AskLine.isWorthAsking(messages: [message("ou_bob", long), message("ou_bob", "急")], owner: owner))
        XCTAssertFalse(AskLine.isWorthAsking(messages: [message("ou_bob", "进度怎么样")], owner: owner))
        XCTAssertFalse(AskLine.isWorthAsking(messages: [message("ou_me", long)], owner: owner))
        XCTAssertFalse(AskLine.isWorthAsking(messages: [message("ou_bob", long), message("ou_me", "好"), message("ou_bob", "急")], owner: owner))
        XCTAssertFalse(AskLine.isWorthAsking(messages: [message("ou_bob", long, id: "ax-1")], owner: owner))
    }

    func testAskLineIsCleanedAndKeptShort() {
        XCTAssertEqual(AskLine.clean("要你：周三前确认预算。"), "周三前确认预算")
        XCTAssertEqual(AskLine.clean("「周三前确认预算」"), "周三前确认预算")
        XCTAssertNil(AskLine.clean(nil))
        XCTAssertNil(AskLine.clean("  "))
        XCTAssertNil(AskLine.clean("无需"))
        XCTAssertEqual(AskLine.clean(String(repeating: "字", count: 60))?.count, AskLine.maxChars)
    }

    func testBothClientsRequestAndParseAskOnlyWhenWanted() throws {
        for wanted in [true, false] {
            let bodies = [
                try GeminiClient.buildReplyRequestBody(model: "gemini-4-hydrogen", systemInstruction: "s", userPrompt: "u", jpegImageData: nil, includeAsk: wanted),
                try OpenRouterClient.buildReplyRequestBody(model: "m/x", systemInstruction: "s", userPrompt: "u", jpegImageData: nil, includeAsk: wanted),
            ]
            for body in bodies {
                XCTAssertEqual(String(decoding: body, as: UTF8.self).contains("\"ask\""), wanted)
            }
        }
        let content = #"{\"suggestions\":[{\"label\":\"确认\",\"text\":\"好，周三前给你\"}],\"ask\":\"周三前确认预算\"}"#
        let openRouter = try OpenRouterClient.parseChatCompletionsReplyEnvelope(from: Data(#"{"choices":[{"message":{"content":"\#(content)"}}]}"#.utf8))
        XCTAssertEqual(openRouter.ask, "周三前确认预算")
        let gemini = try GeminiClient.parseReplyAndReactionsEnvelope(from: Data(#"{"candidates":[{"content":{"parts":[{"text":"\#(content)"}]}}]}"#.utf8))
        XCTAssertEqual(gemini.ask, "周三前确认预算")
    }

    func testCacheKeepsAskWhenReactionsArriveLater() {
        let cache = PredictionCache()
        let pills = [ReplySuggestion(id: "1", label: "确认", text: "好")]
        let key = PredictionCache.CacheKey(chatId: "oc_1", lastMessageId: "om_1", model: "m")
        cache.set(key, suggestions: pills, usedVisualContext: false, ask: "确认预算")
        cache.updateReactions(key, reactions: [ReactionSuggestion(emojiType: "OK", label: "收到")])
        XCTAssertEqual(cache.get(key)?.ask, "确认预算")
        let state = DualTrackOverlayState(text: .ready(pills, usedVisual: false), ask: "确认预算")
        XCTAssertEqual(state.toOverlayDisplayState(), .suggestions(pills, usedVisual: false, ask: "确认预算"))
    }
}
