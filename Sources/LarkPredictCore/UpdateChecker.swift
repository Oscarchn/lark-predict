import Foundation

/// Lightweight SemVer parser & comparator supporting `v0.2.0`, `0.2.0-alpha.1`, `1.10.0+meta`.
public struct SemVer: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        if let p = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            self.prerelease = p
        } else {
            self.prerelease = nil
        }
    }

    public init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        guard !s.isEmpty else { return nil }
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        var pre: String?
        if let dashIdx = s.firstIndex(of: "-") {
            pre = String(s[s.index(after: dashIdx)...])
            s = String(s[..<dashIdx])
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 3,
              let maj = Int(parts[0]), maj >= 0,
              let min = Int(parts[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }
        self.init(major: maj, minor: min, patch: pat, prerelease: pre)
    }

    public var description: String {
        if let pre = prerelease {
            return "\(major).\(minor).\(patch)-\(pre)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // Prerelease is always lower precedence than the corresponding stable release.
            return true
        case (nil, _?):
            return false
        case let (lp?, rp?):
            let lParts = lp.split(separator: ".")
            let rParts = rp.split(separator: ".")
            let count = max(lParts.count, rParts.count)
            for i in 0..<count {
                if i >= lParts.count { return true }
                if i >= rParts.count { return false }
                let a = String(lParts[i])
                let b = String(rParts[i])
                if a == b { continue }
                if let ai = Int(a), let bi = Int(b) {
                    return ai < bi
                }
                if Int(a) != nil { return true }
                if Int(b) != nil { return false }
                return a < b
            }
            return false
        }
    }
}

public struct PlatformReleaseInfo: Codable, Equatable, Sendable {
    public let version: String
    public let minSupportedVersion: String?
    public let notes: [String]
    public let releaseUrl: String?
    public let downloadUrl: String?
    public let sha256: String?
    public let sizeBytes: Int64?
    public let upgradeCommand: String?

    public init(
        version: String,
        minSupportedVersion: String? = nil,
        notes: [String] = [],
        releaseUrl: String? = nil,
        downloadUrl: String? = nil,
        sha256: String? = nil,
        sizeBytes: Int64? = nil,
        upgradeCommand: String? = nil
    ) {
        self.version = version
        self.minSupportedVersion = minSupportedVersion
        self.notes = notes
        self.releaseUrl = releaseUrl
        self.downloadUrl = downloadUrl
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.upgradeCommand = upgradeCommand
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        minSupportedVersion = try c.decodeIfPresent(String.self, forKey: .minSupportedVersion)
        notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
        releaseUrl = try c.decodeIfPresent(String.self, forKey: .releaseUrl)
        downloadUrl = try c.decodeIfPresent(String.self, forKey: .downloadUrl)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        upgradeCommand = try c.decodeIfPresent(String.self, forKey: .upgradeCommand)
    }

    /// Preferred direct archive URL for in-app macOS update.
    public var preferredDownloadURLString: String? {
        if let d = downloadUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d
        }
        return nil
    }

    /// Preferred page URL to open as manual fallback ("去网页下载").
    public var preferredWebURLString: String? {
        if let r = releaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            return r
        }
        if let d = downloadUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d
        }
        return nil
    }

    /// True when the release manifest contains a valid HTTPS archive URL and 64-char SHA-256 for in-app update.
    public func canAutoUpdate(allowLocalDev: Bool = false) -> Bool {
        guard let dl = preferredDownloadURLString,
              UpdateChecker.isAllowedReleaseURL(dl, allowLocalDev: allowLocalDev),
              let sha = sha256,
              UpdateChecker.isValidSHA256Hex(sha) else {
            return false
        }
        return true
    }
}

public struct UpdateManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let publishedAt: String?
    public let paused: Bool
    public let windows: PlatformReleaseInfo?
    public let macos: PlatformReleaseInfo?

    public init(
        schemaVersion: Int = 1,
        publishedAt: String? = nil,
        paused: Bool = false,
        windows: PlatformReleaseInfo? = nil,
        macos: PlatformReleaseInfo? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.publishedAt = publishedAt
        self.paused = paused
        self.windows = windows
        self.macos = macos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        windows = try c.decodeIfPresent(PlatformReleaseInfo.self, forKey: .windows)
        macos = try c.decodeIfPresent(PlatformReleaseInfo.self, forKey: .macos)
    }
}

public enum UpdateCheckStatus: Equatable, Sendable {
    case upToDate(current: String)
    case paused
    case updateAvailable(PlatformReleaseInfo, isImportant: Bool, shouldShowProactively: Bool)
    case failed(String)
}

public enum UpdateChecker {
    public static let fallbackVersion = "0.2.1"
    public static let defaultManifestURL = URL(string: "https://github.com/Oscarchn/lark-predict/releases/latest/download/manifest.json")!
    public static let defaultUpgradeCommand = "git -C ~/Projects/lark-predict pull && ~/Projects/lark-predict/scripts/build_and_install.sh"

    private static let allowedRepoPrefix = "/oscarchn/lark-predict/"

    public static func currentAppVersion(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let envVer = environment["LARK_PREDICT_CURRENT_VERSION"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           SemVer(envVer) != nil {
            return envVer
        }
        if let bundleVer = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           SemVer(bundleVer) != nil {
            return bundleVer
        }
        return fallbackVersion
    }

    public static func manifestURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (url: URL, isLocalDevOverride: Bool) {
        if let raw = environment["LARK_PREDICT_UPDATE_MANIFEST_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let u = URL(string: raw) {
            let host = (u.host ?? "").lowercased()
            let isLocal = (host == "127.0.0.1" || host == "localhost")
            return (u, isLocal)
        }
        return (defaultManifestURL, false)
    }

    /// Strict 64-char lowercase/uppercase hex SHA-256 validator.
    public static func isValidSHA256Hex(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 64 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 70) // A-F
                || (scalar.value >= 97 && scalar.value <= 102) // a-f
        }
    }

    /// Strict HTTPS allowlist preventing arbitrary third-party redirects or HTTP downgrades.
    public static func isAllowedReleaseURL(_ raw: String, allowLocalDev: Bool = false) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), let host = url.host?.lowercased() else {
            return false
        }
        let scheme = (url.scheme ?? "").lowercased()
        if allowLocalDev && (scheme == "http" || scheme == "https") && (host == "127.0.0.1" || host == "localhost") {
            return true
        }
        guard scheme == "https" else { return false }
        if host == "github.com" {
            return url.path.lowercased().hasPrefix(allowedRepoPrefix)
        }
        if host == "objects.githubusercontent.com" || host == "release-assets.githubusercontent.com" {
            return true
        }
        return false
    }

    public static func evaluate(
        manifest: UpdateManifest,
        currentVersion: String,
        skippedVersion: String,
        lastNotifiedVersion: String,
        manual: Bool,
        allowLocalDev: Bool = false
    ) -> UpdateCheckStatus {
        if manifest.paused {
            return .paused
        }
        guard let info = manifest.macos,
              let remoteVer = SemVer(info.version),
              let localVer = SemVer(currentVersion) else {
            return .upToDate(current: currentVersion)
        }
        if remoteVer <= localVer {
            return .upToDate(current: currentVersion)
        }
        if let dlURL = info.preferredDownloadURLString {
            guard isAllowedReleaseURL(dlURL, allowLocalDev: allowLocalDev) else {
                return .failed("更新链接暂时不可用，请稍后再试。")
            }
        }
        if let webURL = info.preferredWebURLString {
            guard isAllowedReleaseURL(webURL, allowLocalDev: allowLocalDev) else {
                return .failed("更新链接暂时不可用，请稍后再试。")
            }
        } else {
            return .failed("更新链接暂时不可用，请稍后再试。")
        }

        var isImportant = false
        if let minRaw = info.minSupportedVersion,
           let minVer = SemVer(minRaw),
           localVer < minVer {
            isImportant = true
        }

        let cleanSkipped = skippedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotified = lastNotifiedVersion.trimmingCharacters(in: .whitespacesAndNewlines)

        if !manual && !isImportant && !cleanSkipped.isEmpty,
           let skippedVer = SemVer(cleanSkipped),
           skippedVer == remoteVer {
            return .upToDate(current: currentVersion)
        }

        let alreadyNotifiedThisVersion: Bool
        if !cleanNotified.isEmpty, let notifiedVer = SemVer(cleanNotified), notifiedVer == remoteVer {
            alreadyNotifiedThisVersion = true
        } else {
            alreadyNotifiedThisVersion = false
        }

        let shouldShow = manual || isImportant || !alreadyNotifiedThisVersion
        return .updateAvailable(info, isImportant: isImportant, shouldShowProactively: shouldShow)
    }

    public static func fetchLatest(
        currentVersion: String = currentAppVersion(),
        skippedVersion: String,
        lastNotifiedVersion: String,
        manual: Bool,
        session: URLSession = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> UpdateCheckStatus {
        let resolved = manifestURL(environment: environment)
        var req = URLRequest(url: resolved.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("LarkPredict/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 {
                    // No release manifest published yet -> treat calmly as up to date
                    return .upToDate(current: currentVersion)
                }
                guard (200...299).contains(http.statusCode) else {
                    AppLog.error("Update check HTTP \(http.statusCode)")
                    return .failed("暂时无法连接到更新服务，请稍后再试。")
                }
            }
            let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
            return evaluate(
                manifest: manifest,
                currentVersion: currentVersion,
                skippedVersion: skippedVersion,
                lastNotifiedVersion: lastNotifiedVersion,
                manual: manual,
                allowLocalDev: resolved.isLocalDevOverride
            )
        } catch is DecodingError {
            AppLog.error("Update manifest decode failed")
            return .failed("更新信息读取失败，请稍后再试。")
        } catch {
            AppLog.error("Update check error: \(error.localizedDescription)")
            return .failed("暂时连不上网络，请稍后再试。")
        }
    }
}
