import XCTest
@testable import LarkPredictCore

final class DraftComposerTests: XCTestCase {
    func testOnlyShortPlainDraftsAreRewritten() {
        XCTAssertNil(DraftComposer.refusal(draft: "不行 周四 资源不够", hasRichContent: false))
        XCTAssertNil(DraftComposer.refusal(draft: String(repeating: "字", count: 40), hasRichContent: false))
        XCTAssertNotNil(DraftComposer.refusal(draft: "不行 周四", hasRichContent: true))
        for draft in ["@李雷 不行", "不行\n周四", "不行\u{FFFC}", String(repeating: "字", count: 41), "不"] {
            XCTAssertNotNil(DraftComposer.refusal(draft: draft, hasRichContent: false), draft)
        }
    }

    func testCleanDropsUselessOrOverlongAnswers() {
        XCTAssertEqual(DraftComposer.clean("「周四不行，资源不够」", draft: "不行 周四"), "周四不行，资源不够")
        XCTAssertNil(DraftComposer.clean("  ", draft: "不行"))
        XCTAssertNil(DraftComposer.clean("不行 周四", draft: "不行 周四"))
        XCTAssertNil(DraftComposer.clean(String(repeating: "很长，", count: 60), draft: "不行"))
    }

    func testPromptCarriesKeywordsAndForbidsInventing() {
        let owner = OwnerProfile(selfId: "ou_me", selfName: "陈一")
        let system = PromptBuilder.buildSentenceSystemInstruction(owner: owner, styleSamples: ["好嘞"], chatToneNote: "偏干脆")
        XCTAssertTrue(system.contains("不要添加关键词里没有的理由、时间、数字、人名、承诺或道歉"))
        XCTAssertTrue(system.contains("好嘞"))
        XCTAssertTrue(system.contains("偏干脆"))
        let prompt = PromptBuilder.buildSentenceUserPrompt(chatName: "李雷", messages: [], draftText: "不行 周四", owner: owner)
        XCTAssertTrue(prompt.contains("关键词：「不行 周四」"))
    }

    func testBothClientsAskForTheSentenceField() throws {
        let gemini = try GeminiClient.buildDraftTextRequestBody(task: .sentence, model: "gemini-4-hydrogen", systemInstruction: "s", userPrompt: "u")
        let openRouter = try OpenRouterClient.buildDraftTextRequestBody(task: .sentence, model: "m/x", systemInstruction: "s", userPrompt: "u")
        for body in [gemini, openRouter].map({ String(decoding: $0, as: UTF8.self) }) {
            XCTAssertTrue(body.contains("sentence"))
            XCTAssertFalse(body.contains("continuation"))
        }
        XCTAssertTrue(String(decoding: gemini, as: UTF8.self).contains("LOW"))
        let content = #"{\"sentence\":\"周四不行\"}"#
        XCTAssertEqual(try GeminiClient.parseDraftTextEnvelope(from: Data(#"{"candidates":[{"content":{"parts":[{"text":"\#(content)"}]}}]}"#.utf8), task: .sentence).text, "周四不行")
        XCTAssertEqual(try OpenRouterClient.parseChatCompletionsDraftTextEnvelope(from: Data(#"{"choices":[{"message":{"content":"\#(content)"}}]}"#.utf8), task: .sentence).text, "周四不行")
    }
}
