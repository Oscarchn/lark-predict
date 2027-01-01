import XCTest
@testable import LarkPredictCore

final class ReplyNeedShadowTests: XCTestCase {
    private let owner = OwnerProfile(selfId: "ou_me", selfName: "陈一")

    private func message(_ sender: String, _ text: String, id: String) -> ChatMessage {
        ChatMessage(id: id, chatId: "oc_1", senderId: sender, senderName: sender == "ou_me" ? "陈一" : "李雷",
                    senderType: "user", msgType: "text", text: text, createdAt: 1, isMediaOrCard: false)
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("shadow-\(UUID().uuidString).jsonl")
    }

    func testRequestAsksOneYesNoQuestion() throws {
        let data = try ReplyNeedShadow.buildRequestBody(
            model: "", owner: owner, chatName: "项目群", chatType: "group",
            messages: [message("ou_bob", "周四能给我么", id: "om_1")])
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["model"] as? String, "gemini-decision-1")
        XCTAssertTrue((root["input"] as? String ?? "").contains("周四能给我么"))
        XCTAssertEqual((root["questions"] as? [String: Any])?.keys.sorted(), ["needs_text_reply"])
    }

    func testParseReadsProbability() throws {
        let data = Data(#"{"answers":{"needs_text_reply":{"noul":0.12}},"usage":{"total_input_tokens":90}}"#.utf8)
        let parsed = try ReplyNeedShadow.parse(data)
        XCTAssertEqual(parsed.probability, 0.12, accuracy: 0.0001)
        XCTAssertEqual(parsed.inputTokens, 90)
        XCTAssertThrowsError(try ReplyNeedShadow.parse(Data(#"{"answers":{}}"#.utf8)))
    }

    func testStoreRecordsTheLaterReplyOnceAndSurvivesRestartWithoutText() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ReplyNeedShadowStore(url: url)
        XCTAssertTrue(store.claim(messageId: "om_1"))
        XCTAssertFalse(store.claim(messageId: "om_1"))
        store.append(ReplyNeedShadowRecord(kind: .judgement, at: 1, chatId: "oc_1", messageId: "om_1", needsReplyProbability: 0.9))

        let reopened = ReplyNeedShadowStore(url: url)
        XCTAssertFalse(reopened.claim(messageId: "om_1"))
        let messages = [message("ou_bob", "合同发我", id: "om_1"), message("ou_me", "好的", id: "om_2")]
        reopened.observe(chatId: "oc_1", messages: messages, owner: owner)
        reopened.observe(chatId: "oc_1", messages: messages, owner: owner)

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertTrue(text.contains("\"replyWasCloser\":true"))
        XCTAssertFalse(text.contains("合同"))
    }

    func testShadowIsOffByDefault() throws {
        XCTAssertFalse(LarkPredictConfig().replyNeedShadowEnabled)
        XCTAssertFalse(try JSONDecoder().decode(LarkPredictConfig.self, from: Data("{}".utf8)).replyNeedShadowEnabled)
    }
}
