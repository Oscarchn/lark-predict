import Foundation
import XCTest
@testable import LarkPredictCore

final class UpdateCheckerTests: XCTestCase {
    func testSemVerParsingAndOrdering() throws {
        let v010Alpha = try XCTUnwrap(SemVer("0.1.0-alpha"))
        let v010 = try XCTUnwrap(SemVer("0.1.0"))
        let v020 = try XCTUnwrap(SemVer("v0.2.0"))
        let v021 = try XCTUnwrap(SemVer("0.2.1"))
        let v0100 = try XCTUnwrap(SemVer("0.10.0"))
        let v100 = try XCTUnwrap(SemVer("1.0.0+build.5"))

        XCTAssertTrue(v010Alpha < v010)
        XCTAssertTrue(v010 < v020)
        XCTAssertTrue(v020 < v021)
        XCTAssertTrue(v021 < v0100)
        XCTAssertTrue(v0100 < v100)
        XCTAssertNil(SemVer(""))
        XCTAssertNil(SemVer("not-a-version"))
    }

    func testURLAllowlistRejectsUntrustedOrHttp() {
        XCTAssertTrue(UpdateChecker.isAllowedReleaseURL("https://github.com/Oscarchn/lark-predict/releases/tag/v0.2.1"))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseURL("https://github.com/Oscarchn/lark-predict/releases/download/v0.2.1/LarkPredict-macOS-v0.2.1.zip"))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseURL("https://objects.githubusercontent.com/github-production-release-asset-123/file.zip"))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseURL("https://release-assets.githubusercontent.com/some-asset.zip"))

        XCTAssertFalse(UpdateChecker.isAllowedReleaseURL("http://github.com/Oscarchn/lark-predict/releases/tag/v0.2.1"))
        XCTAssertFalse(UpdateChecker.isAllowedReleaseURL("https://github.com/evil/lark-predict/releases/tag/v0.2.1"))
        XCTAssertFalse(UpdateChecker.isAllowedReleaseURL("https://evil.example.com/LarkPredict.zip"))
        XCTAssertFalse(UpdateChecker.isAllowedReleaseURL("http://127.0.0.1:8080/manifest.json", allowLocalDev: false))
        XCTAssertTrue(UpdateChecker.isAllowedReleaseURL("http://127.0.0.1:8080/manifest.json", allowLocalDev: true))
    }

    func testEvaluateHandlesPausedSkipAndImportant() {
        let info = PlatformReleaseInfo(
            version: "0.2.1",
            minSupportedVersion: "0.2.0",
            notes: ["更快更稳"],
            releaseUrl: "https://github.com/Oscarchn/lark-predict/releases/tag/v0.2.1",
            downloadUrl: "https://github.com/Oscarchn/lark-predict/releases/download/v0.2.1/LarkPredict-macOS-v0.2.1.zip"
        )
        let manifest = UpdateManifest(schemaVersion: 1, publishedAt: "2026-12-18T00:00:00Z", paused: false, macos: info)

        // Normal newer version -> proactively shown
        let res1 = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.0",
            skippedVersion: "",
            lastNotifiedVersion: "",
            manual: false
        )
        XCTAssertEqual(res1, .updateAvailable(info, isImportant: false, shouldShowProactively: true))

        // Already notified once -> still available in menu, but no proactive re-pop
        let res2 = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.0",
            skippedVersion: "",
            lastNotifiedVersion: "0.2.1",
            manual: false
        )
        XCTAssertEqual(res2, .updateAvailable(info, isImportant: false, shouldShowProactively: false))

        // Manual check overrides already-notified suppression
        let res2Manual = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.0",
            skippedVersion: "0.2.1",
            lastNotifiedVersion: "0.2.1",
            manual: true
        )
        XCTAssertEqual(res2Manual, .updateAvailable(info, isImportant: false, shouldShowProactively: true))

        // Skipped version suppressed on automatic check
        let resSkipped = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.0",
            skippedVersion: "0.2.1",
            lastNotifiedVersion: "",
            manual: false
        )
        XCTAssertEqual(resSkipped, .upToDate(current: "0.2.0"))

        // Below minSupportedVersion -> important update bypasses skip!
        let resImportant = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.1.5",
            skippedVersion: "0.2.1",
            lastNotifiedVersion: "0.2.1",
            manual: false
        )
        XCTAssertEqual(resImportant, .updateAvailable(info, isImportant: true, shouldShowProactively: true))

        // Paused manifest suppresses update
        let pausedManifest = UpdateManifest(schemaVersion: 1, publishedAt: nil, paused: true, macos: info)
        let resPaused = UpdateChecker.evaluate(
            manifest: pausedManifest,
            currentVersion: "0.2.0",
            skippedVersion: "",
            lastNotifiedVersion: "",
            manual: true
        )
        XCTAssertEqual(resPaused, .paused)

        // Same or newer local version -> upToDate
        let resSame = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.1",
            skippedVersion: "",
            lastNotifiedVersion: "",
            manual: true
        )
        XCTAssertEqual(resSame, .upToDate(current: "0.2.1"))
    }
}
