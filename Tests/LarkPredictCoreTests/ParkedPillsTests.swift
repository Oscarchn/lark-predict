import XCTest
@testable import LarkPredictCore

final class ParkedPillsTests: XCTestCase {
    private let parkedAt = Date(timeIntervalSince1970: 1_000)

    private func snapshot(draft: String = "", fingerprint: String = "李雷#在吗") -> AXChatSnapshot {
        AXChatSnapshot(windowFrameCG: .zero, inputBoxFrameCG: nil, chatName: "李雷", draftText: draft, isInputFocused: true,
                       visibleMessages: ["在吗"], hasRecentMediaOrCard: false, contentFingerprint: fingerprint)
    }

    private func canReturn(epoch: UInt64 = 3, _ snapshot: AXChatSnapshot, lastReturnAt: Date? = nil) -> Bool {
        ParkedPills<String>(.shown("pills"), epoch: 3, fingerprint: "李雷#在吗", at: parkedAt)
            .canReturn(epoch: epoch, snapshot: snapshot, lastReturnAt: lastReturnAt)
    }

    func testPillsReturnOnlyWhenTheDraftWasDeletedAndNothingElseChanged() {
        XCTAssertTrue(canReturn(snapshot()))
        XCTAssertTrue(canReturn(snapshot(), lastReturnAt: parkedAt.addingTimeInterval(-5)))
        XCTAssertFalse(canReturn(snapshot(), lastReturnAt: parkedAt.addingTimeInterval(2)), "sent with Return")
        XCTAssertFalse(canReturn(snapshot(draft: "好")), "still typing")
        XCTAssertFalse(canReturn(snapshot(fingerprint: "李雷#在吗|急")), "new message")
        XCTAssertFalse(canReturn(epoch: 5, snapshot()), "went to another chat and back")
    }
}
