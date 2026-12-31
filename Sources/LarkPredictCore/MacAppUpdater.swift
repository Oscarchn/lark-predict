import CryptoKit
import Darwin
import Foundation

public struct UpdateInstallOutcome: Equatable, Sendable {
    public let launchedHotSwap: Bool
    public let needsManualReplace: Bool
    public let fallbackFolderPath: String?
    public let friendlyMessage: String

    public init(
        launchedHotSwap: Bool,
        needsManualReplace: Bool,
        fallbackFolderPath: String? = nil,
        friendlyMessage: String
    ) {
        self.launchedHotSwap = launchedHotSwap
        self.needsManualReplace = needsManualReplace
        self.fallbackFolderPath = fallbackFolderPath
        self.friendlyMessage = friendlyMessage
    }
}

public enum MacUpdateError: Error, LocalizedError, Equatable, Sendable {
    case invalidDownloadURL
    case incompleteManifest
    case blockedRedirect
    case downloadFailed(String)
    case integrityMismatch
    case extractionFailed
    case invalidBundle(String)
    case launcherFailed

    public var errorDescription: String? {
        switch self {
        case .invalidDownloadURL:
            return "更新链接暂时不可用，请稍后再试。"
        case .incompleteManifest:
            return "新版本信息还不完整，请稍后再试。"
        case .blockedRedirect:
            return "更新链接异常，已自动取消下载。"
        case .downloadFailed(let detail):
            return detail.isEmpty ? "下载新版本失败，请稍后再试。" : detail
        case .integrityMismatch:
            return "下载的安装包不完整，请再试一次。"
        case .extractionFailed:
            return "解压新版本失败，请再试一次。"
        case .invalidBundle:
            return "新版安装包结构异常，已自动取消更新。"
        case .launcherFailed:
            return "自动替换启动失败，请再试一次或手动安装。"
        }
    }
}

private final class AllowlistDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let allowLocalDev: Bool
    let destinationURL: URL
    let fallbackTotalBytes: Int64
    let onProgress: (@Sendable (Int, String) -> Void)?

    private let lock = NSLock()
    private var _blockedRedirect = false
    private var _lastPct = 5
    private var _moveError: Error?
    private var _continuation: CheckedContinuation<URLResponse, Error>?
    private var _finished = false

    var blockedRedirect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _blockedRedirect
    }

    init(
        allowLocalDev: Bool,
        destinationURL: URL,
        fallbackTotalBytes: Int64,
        onProgress: (@Sendable (Int, String) -> Void)?
    ) {
        self.allowLocalDev = allowLocalDev
        self.destinationURL = destinationURL
        self.fallbackTotalBytes = fallbackTotalBytes
        self.onProgress = onProgress
    }

    func setContinuation(_ cont: CheckedContinuation<URLResponse, Error>) {
        lock.lock()
        _continuation = cont
        lock.unlock()
    }

    private func finish(with result: Result<URLResponse, Error>) {
        lock.lock()
        guard !_finished, let cont = _continuation else {
            lock.unlock()
            return
        }
        _finished = true
        _continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url?.absoluteString,
              UpdateChecker.isAllowedReleaseURL(target, allowLocalDev: allowLocalDev) else {
            lock.lock()
            _blockedRedirect = true
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackTotalBytes
        guard total > 0 else { return }
        let pct = min(80, 5 + Int((totalBytesWritten * 75) / total))
        lock.lock()
        let shouldReport = pct > _lastPct
        if shouldReport { _lastPct = pct }
        lock.unlock()
        if shouldReport {
            onProgress?(pct, "正在下载新版本…")
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Must move the temporary file synchronously before this callback returns.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return
        }
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: destinationURL)
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            _moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
            return
        }
        lock.lock()
        let moveErr = _moveError
        lock.unlock()
        if let moveErr {
            finish(with: .failure(moveErr))
            return
        }
        if let response = task.response {
            finish(with: .success(response))
        } else {
            finish(with: .failure(MacUpdateError.downloadFailed("下载新版本失败，请稍后再试。")))
        }
    }
}

/// Native macOS in-app updater mirroring Windows `UpdateChecker.cs`:
/// - Streams release zip via `URLSession` with strict redirect allowlist enforcement
/// - Verifies SHA-256 via `CryptoKit`, extracts via `/usr/bin/ditto`, validates Mach-O + version
/// - Strips quarantine xattr and preserves local persistent code-signing certificate so macOS TCC
///   (Accessibility & Screen Recording) permissions remain intact across updates
/// - Launches a detached swapper (`launchctl bootstrap` one-shot job when available) that atomically
///   replaces the installed `.app` with `.bak` rollback safety and cleanly relaunches the new version.
public enum MacAppUpdater {
    public static var defaultUpdatesRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/updates", isDirectory: true)
    }

    public static var defaultSigningDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/signing", isDirectory: true)
    }

    public static var defaultUpdaterLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/logs/updater.log")
    }

    /// Streams a file in 64KB chunks and computes lowercase hex SHA-256.
    public static func computeFileSHA256Hex(at fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func verifySHA256Match(fileURL: URL, expectedHex: String) -> Bool {
        let clean = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard UpdateChecker.isValidSHA256Hex(clean) else { return false }
        guard let actual = try? computeFileSHA256Hex(at: fileURL) else { return false }
        return actual == clean
    }

    /// Checks minimum binary size and valid Mach-O / Universal Fat header magic bytes.
    public static func hasValidMachOHeader(at binaryURL: URL) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: binaryURL.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value >= 4096 else {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: binaryURL) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let magic: UInt32 = (UInt32(head[0]) << 24)
            | (UInt32(head[1]) << 16)
            | (UInt32(head[2]) << 8)
            | UInt32(head[3])
        switch magic {
        case 0xFEEDFACE, 0xCEFAEDFE, // 32-bit Mach-O (BE / LE)
             0xFEEDFACF, 0xCFFAEDFE, // 64-bit Mach-O (BE / LE)
             0xCAFEBABE, 0xBEBAFECA, // Universal Fat (32)
             0xCAFEBABF, 0xBFBAFECA: // Universal Fat (64)
            return true
        default:
            return false
        }
    }

    public static func canWriteToDirectory(_ dirURL: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let probe = dirURL.appendingPathComponent(".lp_write_probe_\(UUID().uuidString)")
        do {
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try? fm.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }

    /// Resolves where the updated `.app` should be installed:
    /// - Normally replaces the currently running `.app` bundle in place.
    /// - If running from App Translocation or a mounted read-only volume (`/Volumes/...`),
    ///   targets `~/Applications/LarkPredict.app` so the user gets a persistent writable install.
    /// - If running as a bare SwiftPM executable (not inside `.app`), targets an existing
    ///   `~/Applications/LarkPredict.app` if present, otherwise returns `nil` for manual fallback.
    public static func resolveInstallTarget(
        currentBundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let standardized = currentBundleURL.standardizedFileURL
        let path = standardized.path
        let isAppBundle = standardized.pathExtension.lowercased() == "app"
        let isTranslocated = path.contains("/AppTranslocation/")
        let isMountedVolume = path.hasPrefix("/Volumes/")

        if isAppBundle && !isTranslocated && !isMountedVolume {
            return standardized
        }

        let userAppsDir = homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        let userApp = userAppsDir.appendingPathComponent("LarkPredict.app", isDirectory: true)
        if isAppBundle && (isTranslocated || isMountedVolume) {
            try? FileManager.default.createDirectory(at: userAppsDir, withIntermediateDirectories: true)
            return userApp
        }

        if FileManager.default.fileExists(atPath: userApp.path) {
            return userApp
        }
        return nil
    }

    public static func sanitizePathToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
        return cleaned.isEmpty ? "0" : cleaned
    }

    public static func shellSingleQuoted(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// Downloads the release archive to a staging directory with live progress and strict SHA-256 verification.
    public static func downloadAndVerifyZip(
        info: PlatformReleaseInfo,
        currentVersion: String = UpdateChecker.currentAppVersion(),
        allowLocalDev: Bool = false,
        updatesRoot: URL = defaultUpdatesRoot,
        onProgress: (@Sendable (Int, String) -> Void)? = nil
    ) async throws -> URL {
        guard let rawURL = info.preferredDownloadURLString,
              UpdateChecker.isAllowedReleaseURL(rawURL, allowLocalDev: allowLocalDev),
              let url = URL(string: rawURL) else {
            throw MacUpdateError.invalidDownloadURL
        }
        guard let expectedSha = info.sha256, UpdateChecker.isValidSHA256Hex(expectedSha) else {
            throw MacUpdateError.incompleteManifest
        }

        let fm = FileManager.default
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let workDir = updatesRoot.appendingPathComponent(
            "v\(sanitizePathToken(info.version))_\(stamp)",
            isDirectory: true
        )
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let zipURL = workDir.appendingPathComponent("LarkPredict-update.zip")

        onProgress?(5, "正在下载新版本…")

        let delegate = AllowlistDownloadDelegate(
            allowLocalDev: allowLocalDev,
            destinationURL: zipURL,
            fallbackTotalBytes: info.sizeBytes ?? 0,
            onProgress: onProgress
        )
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("LarkPredict/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")

        let downloadTask = session.downloadTask(with: req)
        do {
            let response: URLResponse = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    delegate.setContinuation(cont)
                    downloadTask.resume()
                }
            } onCancel: {
                downloadTask.cancel()
            }

            if delegate.blockedRedirect {
                throw MacUpdateError.blockedRedirect
            }
            if let finalURL = response.url?.absoluteString,
               !UpdateChecker.isAllowedReleaseURL(finalURL, allowLocalDev: allowLocalDev) {
                throw MacUpdateError.blockedRedirect
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                AppLog.error("macOS update download HTTP \(http.statusCode)")
                throw MacUpdateError.downloadFailed("下载新版本失败，请稍后再试。")
            }
            guard fm.fileExists(atPath: zipURL.path) else {
                throw MacUpdateError.downloadFailed("下载新版本失败，请稍后再试。")
            }
        } catch is CancellationError {
            try? fm.removeItem(at: workDir)
            throw CancellationError()
        } catch let err as MacUpdateError {
            try? fm.removeItem(at: workDir)
            throw err
        } catch {
            try? fm.removeItem(at: workDir)
            if delegate.blockedRedirect {
                throw MacUpdateError.blockedRedirect
            }
            if CancellationCheck.isCancelled(error) {
                throw CancellationError()
            }
            AppLog.error("macOS update download error: \(error.localizedDescription)")
            throw MacUpdateError.downloadFailed("暂时连不上网络，请稍后再试。")
        }

        try Task.checkCancellation()
        onProgress?(86, "正在检查安装包是否完整…")

        guard verifySHA256Match(fileURL: zipURL, expectedHex: expectedSha) else {
            try? fm.removeItem(at: zipURL)
            AppLog.error("macOS update zip SHA-256 mismatch; deleted staged archive.")
            throw MacUpdateError.integrityMismatch
        }

        return zipURL
    }

    /// Extracts the zip with `/usr/bin/ditto`, validates `Info.plist` & Mach-O header, and clears quarantine.
    public static func extractAndValidateApp(
        zipURL: URL,
        expectedVersion: String? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let stageDir = zipURL.deletingLastPathComponent().appendingPathComponent("extracted", isDirectory: true)
        try? fm.removeItem(at: stageDir)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        let extractRes = runSubprocess("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, stageDir.path])
        guard extractRes.exitCode == 0 else {
            AppLog.error("ditto extract failed code=\(extractRes.exitCode)")
            throw MacUpdateError.extractionFailed
        }

        guard let stagedApp = findExtractedAppBundle(in: stageDir) else {
            throw MacUpdateError.invalidBundle("LarkPredict.app missing from archive")
        }

        let plistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let execName = (plist["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !execName.isEmpty,
              let bundleId = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleId.isEmpty else {
            throw MacUpdateError.invalidBundle("Invalid Info.plist")
        }

        if let expectedVersion, let expectedSem = SemVer(expectedVersion) {
            guard let rawBundleVer = plist["CFBundleShortVersionString"] as? String,
                  let bundleSem = SemVer(rawBundleVer),
                  bundleSem == expectedSem else {
                throw MacUpdateError.invalidBundle("Bundle version mismatch")
            }
        }

        let execURL = stagedApp.appendingPathComponent("Contents/MacOS/\(execName)")
        guard hasValidMachOHeader(at: execURL) else {
            throw MacUpdateError.invalidBundle("Invalid Mach-O executable")
        }

        // Remove quarantine attribute if present so Gatekeeper won't block relaunch.
        _ = runSubprocess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedApp.path])

        return stagedApp
    }

    /// Re-signs `stagedApp` with the persistent local signing certificate if available (creating it silently
    /// on first run when possible) so macOS TCC Accessibility & Screen Recording permissions persist across updates.
    /// Falls back safely to preserving a valid ad-hoc signature if local cert signing is unavailable.
    @discardableResult
    public static func reSignForTCCPreservation(
        appURL: URL,
        signingDir: URL = defaultSigningDir
    ) -> Bool {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let bundleId: String = {
            if let data = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let bid = plist["CFBundleIdentifier"] as? String,
               !bid.isEmpty {
                return bid
            }
            return "com.oscarchn.lark-predict"
        }()

        if let signer = ensurePersistentLocalSigner(signingDir: signingDir) {
            let reqStr = "designated => identifier \"\(bundleId)\" and certificate leaf = H\"\(signer.sha1)\""
            let signRes = runSubprocess(
                "/usr/bin/codesign",
                arguments: [
                    "--force", "--deep",
                    "--keychain", signer.keychainPath,
                    "--sign", signer.sha1,
                    "--identifier", bundleId,
                    "-r=\(reqStr)",
                    appURL.path,
                ]
            )
            if signRes.exitCode == 0 {
                let verifyRes = runSubprocess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
                if verifyRes.exitCode == 0 {
                    AppLog.info("macOS updater re-signed staged app with persistent local cert (\(signer.sha1.prefix(8))...)")
                    return true
                }
            }
            AppLog.error("macOS updater persistent re-sign failed (code=\(signRes.exitCode)); falling back to ad-hoc")
            _ = runSubprocess("/usr/bin/codesign", arguments: ["--force", "--deep", "-s", "-", "--identifier", bundleId, appURL.path])
            return false
        }

        // Verify the shipped ad-hoc signature is intact; re-sign ad-hoc only if needed.
        let verifyExisting = runSubprocess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
        if verifyExisting.exitCode != 0 {
            _ = runSubprocess("/usr/bin/codesign", arguments: ["--force", "--deep", "-s", "-", "--identifier", bundleId, appURL.path])
        }
        return false
    }

    /// Generates the detached bash swap script with backup, atomic swap, automatic rollback,
    /// LaunchServices refresh, and LaunchAgent-aware relaunch.
    public static func buildSwapShellScript(
        oldPid: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        logFilePath: String = defaultUpdaterLogURL.path,
        launchAfterSwap: Bool = true,
        selfJobLabel: String? = nil,
        selfPlistPath: String? = nil
    ) -> String {
        let qStaged = shellSingleQuoted(stagedAppPath)
        let qTarget = shellSingleQuoted(targetAppPath)
        let qBak = shellSingleQuoted(targetAppPath + ".bak")
        let qLog = shellSingleQuoted(logFilePath)
        let qSelfLabel = shellSingleQuoted(selfJobLabel ?? "")
        let qSelfPlist = shellSingleQuoted(selfPlistPath ?? "")
        let launchFlag = launchAfterSwap ? "true" : "false"

        return """
        #!/usr/bin/env bash
        set -u
        trap '' HUP

        OLD_PID=\(oldPid)
        STAGED_APP=\(qStaged)
        TARGET_APP=\(qTarget)
        BAK_APP=\(qBak)
        LOG_FILE=\(qLog)
        LAUNCH_AFTER=\(launchFlag)
        SELF_LABEL=\(qSelfLabel)
        SELF_PLIST=\(qSelfPlist)
        UID_NUM="$(id -u)"

        mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
        log_msg() {
          printf '[%s] [UPDATER] %s\\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG_FILE" 2>/dev/null || true
        }

        cleanup_self_job() {
          if [[ -n "$SELF_PLIST" ]]; then
            rm -f "$SELF_PLIST" 2>/dev/null || true
          fi
          if [[ -n "$SELF_LABEL" ]]; then
            /bin/launchctl bootout "gui/${UID_NUM}/${SELF_LABEL}" >/dev/null 2>&1 || true
          fi
        }
        trap cleanup_self_job EXIT

        log_msg "Starting swap old_pid=${OLD_PID} target=${TARGET_APP}"

        # 1. Wait for current process to exit cleanly (exit code 0 keeps launchd quiet)
        if [[ "$OLD_PID" -gt 0 ]]; then
          for _ in $(seq 1 75); do
            if ! kill -0 "$OLD_PID" 2>/dev/null; then
              break
            fi
            sleep 0.2
          done
          if kill -0 "$OLD_PID" 2>/dev/null; then
            log_msg "Old pid still alive after 15s; requesting TERM"
            kill -TERM "$OLD_PID" 2>/dev/null || true
            sleep 1.0
          fi
        fi

        # 2. Discover any LaunchAgent managing LarkPredict.app (without hardcoding private labels)
        STAGED_BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "${STAGED_APP}/Contents/Info.plist" 2>/dev/null || true)"
        MATCHED_PLIST=""
        MATCHED_LABEL=""
        LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
        if [[ -d "$LAUNCH_AGENTS_DIR" ]]; then
          for plist in "$LAUNCH_AGENTS_DIR"/*.plist; do
            [[ -f "$plist" ]] || continue
            if grep -q 'LarkPredict.app/Contents/MacOS/LarkPredict' "$plist" 2>/dev/null; then
              lbl="$(/usr/bin/plutil -extract Label raw -o - "$plist" 2>/dev/null || true)"
              if [[ -n "$lbl" ]]; then
                if [[ "$LAUNCH_AFTER" == "true" ]]; then
                  /bin/launchctl bootout "gui/${UID_NUM}/${lbl}" >/dev/null 2>&1 || true
                fi
                if [[ -z "$MATCHED_PLIST" || ( -n "$STAGED_BUNDLE_ID" && "$lbl" == "$STAGED_BUNDLE_ID" ) ]]; then
                  MATCHED_PLIST="$plist"
                  MATCHED_LABEL="$lbl"
                fi
              fi
            fi
          done
        fi

        # 3. Backup existing bundle and swap in staged bundle atomically (with rollback on error)
        TARGET_PARENT="$(dirname "$TARGET_APP")"
        mkdir -p "$TARGET_PARENT" 2>/dev/null || true
        rm -rf "$BAK_APP" 2>/dev/null || true

        HAD_TARGET=false
        if [[ -e "$TARGET_APP" ]]; then
          HAD_TARGET=true
          if ! mv "$TARGET_APP" "$BAK_APP"; then
            log_msg "ERROR: failed to move existing app to backup"
            exit 1
          fi
        fi

        SWAP_OK=false
        if mv "$STAGED_APP" "$TARGET_APP" 2>/dev/null; then
          SWAP_OK=true
        elif /usr/bin/ditto "$STAGED_APP" "$TARGET_APP" 2>/dev/null; then
          rm -rf "$STAGED_APP" 2>/dev/null || true
          SWAP_OK=true
        fi

        if [[ "$SWAP_OK" != "true" ]]; then
          log_msg "ERROR: swap failed; rolling back backup"
          rm -rf "$TARGET_APP" 2>/dev/null || true
          if [[ "$HAD_TARGET" == "true" && -e "$BAK_APP" ]]; then
            mv "$BAK_APP" "$TARGET_APP" 2>/dev/null || true
          fi
          if [[ "$LAUNCH_AFTER" == "true" && -e "$TARGET_APP" ]]; then
            /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
          fi
          exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" >/dev/null 2>&1 || true
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if [[ -x "$LSREGISTER" ]]; then
          "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
        fi
        log_msg "Swap succeeded for ${TARGET_APP}"

        # 4. Relaunch new version (syncing LaunchAgent path if present)
        if [[ "$LAUNCH_AFTER" == "true" ]]; then
          RELAUNCHED=false
          if [[ -n "$MATCHED_PLIST" && -n "$MATCHED_LABEL" && -f "$MATCHED_PLIST" ]]; then
            NEW_EXEC="${TARGET_APP}/Contents/MacOS/LarkPredict"
            /usr/bin/plutil -replace ProgramArguments.0 -string "$NEW_EXEC" "$MATCHED_PLIST" >/dev/null 2>&1 || true
            if /bin/launchctl bootstrap "gui/${UID_NUM}" "$MATCHED_PLIST" >/dev/null 2>&1; then
              /bin/launchctl kickstart -k "gui/${UID_NUM}/${MATCHED_LABEL}" >/dev/null 2>&1 || true
              RELAUNCHED=true
              log_msg "Relaunched via LaunchAgent ${MATCHED_LABEL}"
            fi
          fi
          if [[ "$RELAUNCHED" != "true" ]]; then
            /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
            log_msg "Relaunched via open ${TARGET_APP}"
          fi
        fi
        """
    }

    /// Extracts, validates, preserves local signing, checks write permissions, and launches the detached swapper.
    public static func stageAndLaunchUpdater(
        zipURL: URL,
        version: String,
        targetAppOverride: URL? = nil,
        signingDir: URL = defaultSigningDir,
        launchAfterSwap: Bool = true,
        onProgress: (@Sendable (Int, String) -> Void)? = nil
    ) throws -> UpdateInstallOutcome {
        onProgress?(90, "正在解压新版本…")
        let stagedApp = try extractAndValidateApp(zipURL: zipURL, expectedVersion: version)

        onProgress?(94, "正在准备无缝替换…")
        _ = reSignForTCCPreservation(appURL: stagedApp, signingDir: signingDir)

        guard let targetApp = targetAppOverride ?? resolveInstallTarget() else {
            return UpdateInstallOutcome(
                launchedHotSwap: false,
                needsManualReplace: true,
                fallbackFolderPath: stagedApp.deletingLastPathComponent().path,
                friendlyMessage: "已为你下载好新版本，点下面按钮打开文件夹，将 LarkPredict 拖进「应用程序」即可。"
            )
        }

        let targetParent = targetApp.deletingLastPathComponent()
        if !canWriteToDirectory(targetParent) {
            return UpdateInstallOutcome(
                launchedHotSwap: false,
                needsManualReplace: true,
                fallbackFolderPath: stagedApp.deletingLastPathComponent().path,
                friendlyMessage: "当前安装文件夹暂时没有写入权限，已为你把新版本下载好了，点下面按钮打开文件夹手动替换即可。"
            )
        }

        let workDir = zipURL.deletingLastPathComponent()
        let scriptURL = workDir.appendingPathComponent("apply-update.sh")
        let nonce = String(UUID().uuidString.prefix(8)).lowercased()
        let jobLabel = "com.oscarchn.lark-predict.updater.\(nonce)"
        let jobPlistURL = workDir.appendingPathComponent("\(jobLabel).plist")

        let currentPid = launchAfterSwap ? ProcessInfo.processInfo.processIdentifier : 0
        let scriptContent = buildSwapShellScript(
            oldPid: currentPid,
            stagedAppPath: stagedApp.path,
            targetAppPath: targetApp.path,
            launchAfterSwap: launchAfterSwap,
            selfJobLabel: launchAfterSwap ? jobLabel : nil,
            selfPlistPath: launchAfterSwap ? jobPlistURL.path : nil
        )
        try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        onProgress?(98, "准备好了，正在更新并重新打开…")

        let launched = launchDetachedSwapScript(
            scriptURL: scriptURL,
            jobLabel: jobLabel,
            jobPlistURL: jobPlistURL,
            preferLaunchctlJob: launchAfterSwap
        )
        guard launched else {
            throw MacUpdateError.launcherFailed
        }

        AppLog.info("Launched detached macOS updater script for v\(version) -> \(targetApp.path)")
        return UpdateInstallOutcome(
            launchedHotSwap: true,
            needsManualReplace: false,
            fallbackFolderPath: nil,
            friendlyMessage: "准备好了，正在为你更新并重新打开…"
        )
    }

    /// Cleans up `.bak` backup bundle left by a successful swap and old staging directories (> 2 min old).
    public static func cleanupPreviousArtifacts(
        currentBundleURL: URL = Bundle.main.bundleURL,
        updatesRoot: URL = defaultUpdatesRoot
    ) {
        let fm = FileManager.default
        if currentBundleURL.pathExtension.lowercased() == "app" {
            let bakURL = URL(fileURLWithPath: currentBundleURL.standardizedFileURL.path + ".bak")
            if fm.fileExists(atPath: bakURL.path) {
                try? fm.removeItem(at: bakURL)
            }
        }
        guard let entries = try? fm.contentsOfDirectory(
            at: updatesRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-120)
        for dir in entries {
            if let vals = try? dir.resourceValues(forKeys: [.contentModificationDateKey]),
               let mod = vals.contentModificationDate,
               mod < cutoff {
                try? fm.removeItem(at: dir)
            }
        }
    }

    // MARK: - Internal Helpers

    private static func findExtractedAppBundle(in stageDir: URL) -> URL? {
        let fm = FileManager.default
        let direct = stageDir.appendingPathComponent("LarkPredict.app", isDirectory: true)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        guard let top = try? fm.contentsOfDirectory(at: stageDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        for item in top {
            if item.pathExtension.lowercased() == "app" && item.lastPathComponent == "LarkPredict.app" {
                return item
            }
            let nested = item.appendingPathComponent("LarkPredict.app", isDirectory: true)
            if fm.fileExists(atPath: nested.path) {
                return nested
            }
        }
        return nil
    }

    private struct LocalSignerIdentity {
        let keychainPath: String
        let sha1: String
    }

    private static func ensurePersistentLocalSigner(signingDir: URL) -> LocalSignerIdentity? {
        let fm = FileManager.default
        let kcPath = signingDir.appendingPathComponent("lark-predict-signing.keychain-db").path
        let passPath = signingDir.appendingPathComponent(".keychain-pass").path
        let certCN = "LarkPredict Local Signer"

        if fm.fileExists(atPath: kcPath),
           fm.fileExists(atPath: passPath),
           let rawPass = try? String(contentsOfFile: passPath, encoding: .utf8) {
            let pass = rawPass.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pass.isEmpty {
                let unlock = runSubprocess("/usr/bin/security", arguments: ["unlock-keychain", "-p", pass, kcPath])
                if unlock.exitCode == 0, let sha1 = extractSigningCertSHA1(certCN: certCN, keychainPath: kcPath) {
                    return LocalSignerIdentity(keychainPath: kcPath, sha1: sha1)
                }
            }
        }

        // First-time silent creation (mirrors scripts/ensure_local_signing_cert.sh)
        let opensslBin = fm.isExecutableFile(atPath: "/opt/homebrew/bin/openssl")
            ? "/opt/homebrew/bin/openssl"
            : "/usr/bin/openssl"
        guard fm.isExecutableFile(atPath: opensslBin) else { return nil }

        do {
            try fm.createDirectory(at: signingDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: signingDir.path)
        } catch {
            return nil
        }

        let kcPass = randomHex(byteCount: 32)
        let p12Pass = randomHex(byteCount: 24)
        let workDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("lp-sign-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: workDir) }

        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
            let cnf = """
            [req]
            distinguished_name = dn
            x509_extensions = v3_codesign
            prompt = no

            [dn]
            CN = \(certCN)

            [v3_codesign]
            basicConstraints = critical, CA:FALSE
            keyUsage = critical, digitalSignature
            extendedKeyUsage = critical, codeSigning
            subjectKeyIdentifier = hash
            """
            let cnfURL = workDir.appendingPathComponent("cert.cnf")
            let keyURL = workDir.appendingPathComponent("signer.key")
            let crtURL = workDir.appendingPathComponent("signer.crt")
            let p12URL = workDir.appendingPathComponent("signer.p12")
            let p12PassURL = workDir.appendingPathComponent("p12.pass")
            try cnf.write(to: cnfURL, atomically: true, encoding: .utf8)
            try p12Pass.write(to: p12PassURL, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12PassURL.path)

            let reqRes = runSubprocess(opensslBin, arguments: [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
                "-config", cnfURL.path, "-keyout", keyURL.path, "-out", crtURL.path,
            ])
            guard reqRes.exitCode == 0 else { return nil }

            let verRes = runSubprocess(opensslBin, arguments: ["version"])
            var p12Args = [
                "pkcs12", "-export",
                "-in", crtURL.path, "-inkey", keyURL.path, "-out", p12URL.path,
                "-passout", "file:\(p12PassURL.path)",
            ]
            if verRes.stdout.hasPrefix("OpenSSL 3") {
                p12Args.append("-legacy")
            }
            let p12Res = runSubprocess(opensslBin, arguments: p12Args)
            guard p12Res.exitCode == 0 else { return nil }

            try? fm.removeItem(atPath: kcPath)
            guard runSubprocess("/usr/bin/security", arguments: ["create-keychain", "-p", kcPass, kcPath]).exitCode == 0 else {
                return nil
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kcPath)
            _ = runSubprocess("/usr/bin/security", arguments: ["set-keychain-settings", kcPath])
            guard runSubprocess("/usr/bin/security", arguments: ["unlock-keychain", "-p", kcPass, kcPath]).exitCode == 0 else {
                return nil
            }
            guard runSubprocess("/usr/bin/security", arguments: [
                "import", p12URL.path, "-k", kcPath, "-P", p12Pass, "-T", "/usr/bin/codesign",
            ]).exitCode == 0 else {
                return nil
            }
            guard runSubprocess("/usr/bin/security", arguments: [
                "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", kcPass, kcPath,
            ]).exitCode == 0 else {
                return nil
            }

            try kcPass.write(toFile: passPath, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: passPath)

            if let sha1 = extractSigningCertSHA1(certCN: certCN, keychainPath: kcPath) {
                return LocalSignerIdentity(keychainPath: kcPath, sha1: sha1)
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func extractSigningCertSHA1(certCN: String, keychainPath: String) -> String? {
        let certRes = runSubprocess("/usr/bin/security", arguments: ["find-certificate", "-c", certCN, "-Z", keychainPath])
        guard certRes.exitCode == 0 else { return nil }
        let sha1 = certRes.stdout
            .split(separator: "\n")
            .first(where: { $0.contains("SHA-1 hash:") })?
            .split(separator: " ")
            .last
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        guard let sha1, sha1.count == 40 else { return nil }
        let identRes = runSubprocess("/usr/bin/security", arguments: ["find-identity", "-p", "codesigning", keychainPath])
        guard identRes.exitCode == 0, identRes.stdout.uppercased().contains(sha1) else { return nil }
        return sha1
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func launchDetachedSwapScript(
        scriptURL: URL,
        jobLabel: String,
        jobPlistURL: URL,
        preferLaunchctlJob: Bool
    ) -> Bool {
        if preferLaunchctlJob {
            let plistDict: [String: Any] = [
                "Label": jobLabel,
                "ProgramArguments": ["/bin/bash", scriptURL.path],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Background",
                "StandardOutPath": defaultUpdaterLogURL.path,
                "StandardErrorPath": defaultUpdaterLogURL.path,
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0),
               (try? data.write(to: jobPlistURL, options: .atomic)) != nil {
                let uid = getuid()
                let bootRes = runSubprocess("/bin/launchctl", arguments: ["bootstrap", "gui/\(uid)", jobPlistURL.path])
                if bootRes.exitCode == 0 {
                    return true
                }
                AppLog.error("launchctl bootstrap updater job failed (code=\(bootRes.exitCode)); falling back to detached bash")
                try? FileManager.default.removeItem(at: jobPlistURL)
            }
        }

        // Detached background shell fallback (also used in headless/test runs)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "nohup /bin/bash \(shellSingleQuoted(scriptURL.path)) >/dev/null 2>&1 </dev/null &"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            AppLog.error("Failed to launch detached updater fallback: \(error.localizedDescription)")
            return false
        }
    }

    private struct SubprocessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runSubprocess(_ executable: String, arguments: [String]) -> SubprocessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return SubprocessResult(
                exitCode: proc.terminationStatus,
                stdout: String(decoding: outData, as: UTF8.self),
                stderr: String(decoding: errData, as: UTF8.self)
            )
        } catch {
            return SubprocessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
    }
}
