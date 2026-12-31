import Foundation
import XCTest
@testable import LarkPredictCore

final class MacUpdaterAndSingleInstanceTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("lp-updater-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func makeFakeAppBundle(
        at appURL: URL,
        version: String,
        bundleId: String = "com.oscarchn.lark-predict",
        validMachO: Bool = true
    ) throws {
        let fm = FileManager.default
        let macosDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: macosDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleExecutable": "LarkPredict",
            "CFBundleIdentifier": bundleId,
            "CFBundleName": "LarkPredict",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "20261221000000",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        var binData = Data(count: 8192)
        if validMachO {
            // 64-bit little-endian Mach-O magic (0xCFFAEDFE -> bytes CF FA ED FE)
            binData[0] = 0xCF
            binData[1] = 0xFA
            binData[2] = 0xED
            binData[3] = 0xFE
        } else {
            binData[0] = 0x50
            binData[1] = 0x4B
            binData[2] = 0x03
            binData[3] = 0x04
        }
        let execURL = macosDir.appendingPathComponent("LarkPredict")
        try binData.write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
    }

    private func zipAppBundle(appURL: URL, to zipURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, zipURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
    }

    // MARK: - Manifest & SHA-256 Tests

    func testCanAutoUpdateAndUntrustedDownloadUrlRejected() {
        let validSha = String(repeating: "a", count: 64)
        let goodInfo = PlatformReleaseInfo(
            version: "0.2.2",
            notes: ["自动更新"],
            releaseUrl: "https://github.com/Oscarchn/lark-predict/releases/tag/v0.2.2",
            downloadUrl: "https://github.com/Oscarchn/lark-predict/releases/download/v0.2.2/LarkPredict-macOS-v0.2.2.zip",
            sha256: validSha,
            sizeBytes: 1_024_000
        )
        XCTAssertTrue(goodInfo.canAutoUpdate(allowLocalDev: false))

        let missingSha = PlatformReleaseInfo(
            version: "0.2.2",
            releaseUrl: goodInfo.releaseUrl,
            downloadUrl: goodInfo.downloadUrl,
            sha256: "short"
        )
        XCTAssertFalse(missingSha.canAutoUpdate(allowLocalDev: false))

        let evilDownload = PlatformReleaseInfo(
            version: "0.2.2",
            releaseUrl: "https://github.com/Oscarchn/lark-predict/releases/tag/v0.2.2",
            downloadUrl: "https://evil.example.com/LarkPredict.zip",
            sha256: validSha
        )
        let manifest = UpdateManifest(schemaVersion: 1, paused: false, macos: evilDownload)
        let res = UpdateChecker.evaluate(
            manifest: manifest,
            currentVersion: "0.2.1",
            skippedVersion: "",
            lastNotifiedVersion: "",
            manual: true
        )
        if case .failed = res {
            // Expected
        } else {
            XCTFail("Expected .failed for untrusted downloadUrl, got \(res)")
        }
    }

    func testSHA256VerificationAndMachOHeaderValidation() throws {
        let sampleURL = tempDir.appendingPathComponent("payload.bin")
        try Data("hello-lark-predict".utf8).write(to: sampleURL)

        let digest = try MacAppUpdater.computeFileSHA256Hex(at: sampleURL)
        XCTAssertEqual(digest.count, 64)
        XCTAssertTrue(MacAppUpdater.verifySHA256Match(fileURL: sampleURL, expectedHex: digest.uppercased()))
        XCTAssertFalse(MacAppUpdater.verifySHA256Match(fileURL: sampleURL, expectedHex: String(repeating: "0", count: 64)))

        let goodApp = tempDir.appendingPathComponent("Good.app")
        try makeFakeAppBundle(at: goodApp, version: "0.2.2", validMachO: true)
        XCTAssertTrue(MacAppUpdater.hasValidMachOHeader(at: goodApp.appendingPathComponent("Contents/MacOS/LarkPredict")))

        let badApp = tempDir.appendingPathComponent("Bad.app")
        try makeFakeAppBundle(at: badApp, version: "0.2.2", validMachO: false)
        XCTAssertFalse(MacAppUpdater.hasValidMachOHeader(at: badApp.appendingPathComponent("Contents/MacOS/LarkPredict")))
    }

    func testResolveInstallTargetHandlesInPlaceTranslocationAndDMG() throws {
        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let normalApp = fakeHome.appendingPathComponent("Applications/LarkPredict.app")
        XCTAssertEqual(
            MacAppUpdater.resolveInstallTarget(currentBundleURL: normalApp, homeDirectory: fakeHome),
            normalApp.standardizedFileURL
        )

        let systemApp = URL(fileURLWithPath: "/Applications/LarkPredict.app")
        XCTAssertEqual(
            MacAppUpdater.resolveInstallTarget(currentBundleURL: systemApp, homeDirectory: fakeHome),
            systemApp.standardizedFileURL
        )

        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/yy/T/AppTranslocation/ABC/d/LarkPredict.app")
        XCTAssertEqual(
            MacAppUpdater.resolveInstallTarget(currentBundleURL: translocated, homeDirectory: fakeHome)?.path,
            fakeHome.appendingPathComponent("Applications/LarkPredict.app").standardizedFileURL.path
        )

        let dmgApp = URL(fileURLWithPath: "/Volumes/LarkPredict/LarkPredict.app")
        XCTAssertEqual(
            MacAppUpdater.resolveInstallTarget(currentBundleURL: dmgApp, homeDirectory: fakeHome)?.path,
            fakeHome.appendingPathComponent("Applications/LarkPredict.app").standardizedFileURL.path
        )

        // Bare executable with no ~/Applications/LarkPredict.app returns nil (graceful manual fallback)
        let bareBin = tempDir.appendingPathComponent("LarkPredict")
        XCTAssertNil(MacAppUpdater.resolveInstallTarget(currentBundleURL: bareBin, homeDirectory: fakeHome))
    }

    func testExtractValidateAndAtomicSwapEndToEnd() throws {
        // 1. Build a v0.2.2 zip archive
        let srcDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let srcApp = srcDir.appendingPathComponent("LarkPredict.app", isDirectory: true)
        try makeFakeAppBundle(at: srcApp, version: "0.2.2")
        let zipURL = tempDir.appendingPathComponent("work/LarkPredict-update.zip")
        try FileManager.default.createDirectory(at: zipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try zipAppBundle(appURL: srcApp, to: zipURL)

        // Version mismatch must be rejected
        XCTAssertThrowsError(try MacAppUpdater.extractAndValidateApp(zipURL: zipURL, expectedVersion: "0.9.9"))

        // Matching version extracts cleanly
        let extractedApp = try MacAppUpdater.extractAndValidateApp(zipURL: zipURL, expectedVersion: "0.2.2")
        XCTAssertEqual(SingleInstancePolicy.readBundleVersion(bundleURL: extractedApp), "0.2.2")

        // 2. Prepare an existing v0.2.0 target bundle in a temp install directory (with spaces & apostrophe!)
        let installDir = tempDir.appendingPathComponent("User's Apps", isDirectory: true)
        let targetApp = installDir.appendingPathComponent("LarkPredict.app", isDirectory: true)
        try makeFakeAppBundle(at: targetApp, version: "0.2.0")
        XCTAssertEqual(SingleInstancePolicy.readBundleVersion(bundleURL: targetApp), "0.2.0")

        // 3. Run the generated swap script (with launchAfterSwap = false so no GUI launches during tests)
        let swapLog = tempDir.appendingPathComponent("updater.log")
        let script = MacAppUpdater.buildSwapShellScript(
            oldPid: 0,
            stagedAppPath: extractedApp.path,
            targetAppPath: targetApp.path,
            logFilePath: swapLog.path,
            launchAfterSwap: false
        )
        let scriptURL = tempDir.appendingPathComponent("apply-update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        // Target is now v0.2.2, and backup exists until next startup cleanup
        XCTAssertEqual(SingleInstancePolicy.readBundleVersion(bundleURL: targetApp), "0.2.2")
        let bakPath = targetApp.path + ".bak"
        XCTAssertTrue(FileManager.default.fileExists(atPath: bakPath))

        // Cleanup removes .bak cleanly
        MacAppUpdater.cleanupPreviousArtifacts(currentBundleURL: targetApp, updatesRoot: tempDir.appendingPathComponent("none"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bakPath))
    }

    func testSwapScriptRollsBackIfStagedAppMissing() throws {
        let installDir = tempDir.appendingPathComponent("RollbackApps", isDirectory: true)
        let targetApp = installDir.appendingPathComponent("LarkPredict.app", isDirectory: true)
        try makeFakeAppBundle(at: targetApp, version: "0.2.0")

        let missingStaged = tempDir.appendingPathComponent("does-not-exist/LarkPredict.app")
        let script = MacAppUpdater.buildSwapShellScript(
            oldPid: 0,
            stagedAppPath: missingStaged.path,
            targetAppPath: targetApp.path,
            logFilePath: tempDir.appendingPathComponent("rollback.log").path,
            launchAfterSwap: false
        )
        let scriptURL = tempDir.appendingPathComponent("rollback-update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertNotEqual(proc.terminationStatus, 0)

        // Original v0.2.0 must be restored intact!
        XCTAssertEqual(SingleInstancePolicy.readBundleVersion(bundleURL: targetApp), "0.2.0")
    }

    // MARK: - Single-Instance & Newer-Version Takeover Tests

    func testCrossBundleIdAppMatcher() {
        XCTAssertTrue(SingleInstancePolicy.isMatchingLarkPredictApp(
            bundleIdentifier: "com.oscarchn.lark-predict",
            bundleURL: nil,
            executableURL: nil,
            expectedBundleId: "com.oscarchn.lark-predict"
        ))
        // Different historical bundle ID, same app executable name
        XCTAssertTrue(SingleInstancePolicy.isMatchingLarkPredictApp(
            bundleIdentifier: "com.example.legacy-id",
            bundleURL: URL(fileURLWithPath: "/Users/alice/Applications/LarkPredict.app"),
            executableURL: URL(fileURLWithPath: "/Users/alice/Applications/LarkPredict.app/Contents/MacOS/LarkPredict"),
            expectedBundleId: "com.oscarchn.lark-predict"
        ))
        // Unrelated app must not match
        XCTAssertFalse(SingleInstancePolicy.isMatchingLarkPredictApp(
            bundleIdentifier: "com.apple.Finder",
            bundleURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
            executableURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            expectedBundleId: "com.oscarchn.lark-predict"
        ))
    }

    func testSingleInstanceVersionDecisionMatrix() {
        // 1. No other instances -> proceed
        XCTAssertEqual(
            SingleInstancePolicy.decide(currentVersion: "0.2.2", currentPid: 100, others: []),
            .proceed
        )

        // 2. Strictly newer version takes over older instance (even across different bundle IDs)
        let oldLegacy = RunningInstanceCandidate(
            pid: 50,
            version: "0.2.0",
            bundleId: "com.example.legacy",
            bundlePath: "/Users/alice/Applications/LarkPredict.app",
            controlPort: 43912
        )
        XCTAssertEqual(
            SingleInstancePolicy.decide(currentVersion: "0.2.2", currentPid: 100, others: [oldLegacy]),
            .takeOverOlder([oldLegacy])
        )

        // 3. Same version activates existing instead of double-running
        let sameVer = RunningInstanceCandidate(pid: 60, version: "0.2.2", bundleId: "com.oscarchn.lark-predict", controlPort: 43912)
        XCTAssertEqual(
            SingleInstancePolicy.decide(currentVersion: "0.2.2", currentPid: 100, others: [sameVer]),
            .activateExisting(sameVer)
        )

        // 4. Older version launching while newer is already running activates the newer one
        let newerRunning = RunningInstanceCandidate(pid: 70, version: "0.3.0", bundleId: "com.oscarchn.lark-predict", controlPort: 43912)
        XCTAssertEqual(
            SingleInstancePolicy.decide(currentVersion: "0.2.1", currentPid: 100, others: [oldLegacy, newerRunning]),
            .activateExisting(newerRunning)
        )

        // 5. Deduplicates same PID coming from both NSWorkspace and lock file
        let fromWorkspace = RunningInstanceCandidate(pid: 50, version: "0.2.0", bundleId: "com.example.legacy")
        let fromLock = RunningInstanceCandidate(pid: 50, version: "0.2.0", bundleId: "com.example.legacy", controlPort: 43912)
        let dedupDecision = SingleInstancePolicy.decide(
            currentVersion: "0.2.2",
            currentPid: 100,
            others: [fromWorkspace, fromLock]
        )
        XCTAssertEqual(
            dedupDecision,
            .takeOverOlder([RunningInstanceCandidate(pid: 50, version: "0.2.0", bundleId: "com.example.legacy", controlPort: 43912)])
        )
    }

    func testFlockExclusiveLockPreventsConcurrentAcquisition() {
        let lockURL = tempDir.appendingPathComponent("instance.lock")
        let info1 = InstanceLockInfo(
            pid: 1111,
            version: "0.2.1",
            bundleId: "com.oscarchn.lark-predict",
            bundlePath: "/Applications/LarkPredict.app",
            controlPort: 43912
        )
        let info2 = InstanceLockInfo(
            pid: 2222,
            version: "0.2.2",
            bundleId: "com.oscarchn.lark-predict",
            bundlePath: "/Users/alice/Applications/LarkPredict.app",
            controlPort: 43912
        )

        let (lock1, existing1) = SingleInstanceLock.tryAcquire(lockURL: lockURL, info: info1)
        XCTAssertNotNil(lock1)
        XCTAssertNil(existing1)

        // Second acquire while lock1 is held fails and reads info1
        let (lock2Fail, existing2) = SingleInstanceLock.tryAcquire(lockURL: lockURL, info: info2)
        XCTAssertNil(lock2Fail)
        XCTAssertEqual(existing2, info1)

        // Release lock1 -> second acquire now succeeds and writes info2
        lock1?.release()
        let (lock2Ok, existing3) = SingleInstanceLock.tryAcquire(lockURL: lockURL, info: info2)
        XCTAssertNotNil(lock2Ok)
        XCTAssertNil(existing3)
        XCTAssertEqual(SingleInstanceLock.readLockInfo(at: lockURL), info2)
        lock2Ok?.release()
    }
}
