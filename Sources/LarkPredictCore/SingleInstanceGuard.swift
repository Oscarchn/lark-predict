import Darwin
import Foundation

@_silgen_name("flock")
private func bsdFlock(_ fd: Int32, _ operation: Int32) -> Int32

/// Metadata written into `~/.config/lark-predict/instance.lock` while held under `flock`.
public struct InstanceLockInfo: Codable, Equatable, Sendable {
    public let pid: Int32
    public let version: String
    public let bundleId: String
    public let bundlePath: String
    public let controlPort: Int
    public let startedAt: TimeInterval

    public init(
        pid: Int32,
        version: String,
        bundleId: String,
        bundlePath: String,
        controlPort: Int,
        startedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.pid = pid
        self.version = version
        self.bundleId = bundleId
        self.bundlePath = bundlePath
        self.controlPort = controlPort
        self.startedAt = startedAt
    }
}

/// Another running LarkPredict instance discovered via lock file or `NSWorkspace`.
public struct RunningInstanceCandidate: Equatable, Sendable {
    public let pid: Int32
    public let version: String?
    public let bundleId: String?
    public let bundlePath: String?
    public let controlPort: Int?

    public init(
        pid: Int32,
        version: String? = nil,
        bundleId: String? = nil,
        bundlePath: String? = nil,
        controlPort: Int? = nil
    ) {
        self.pid = pid
        self.version = version
        self.bundleId = bundleId
        self.bundlePath = bundlePath
        self.controlPort = controlPort
    }
}

public enum SingleInstanceDecision: Equatable, Sendable {
    case proceed
    case takeOverOlder([RunningInstanceCandidate])
    case activateExisting(RunningInstanceCandidate)
}

/// Pure single-instance coordinator & OS-level `flock` lock manager.
/// Guarantees at most one LarkPredict instance runs across different install paths or bundle IDs,
/// and lets a strictly newer version gracefully replace an older running version.
public final class SingleInstanceLock: @unchecked Sendable {
    public static var defaultLockURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/instance.lock")
    }

    private let fdLock = NSLock()
    private var fd: Int32
    public let lockURL: URL

    private init(fd: Int32, lockURL: URL) {
        self.fd = fd
        self.lockURL = lockURL
    }

    deinit {
        release()
    }

    public func release() {
        fdLock.lock()
        let current = fd
        fd = -1
        fdLock.unlock()
        if current >= 0 {
            _ = bsdFlock(current, LOCK_UN)
            _ = Darwin.close(current)
        }
    }

    /// Attempts a non-blocking exclusive `flock` on `lockURL`.
    /// On success, writes `info` into the file and returns `(lock, nil)`.
    /// If already held by another live process, reads and returns `(nil, existingInfo)`.
    public static func tryAcquire(
        lockURL: URL = defaultLockURL,
        info: InstanceLockInfo
    ) -> (lock: SingleInstanceLock?, existingInfo: InstanceLockInfo?) {
        let fm = FileManager.default
        try? fm.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            return (nil, readLockInfo(at: lockURL))
        }

        if bsdFlock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = Darwin.ftruncate(fd, 0)
            _ = Darwin.lseek(fd, 0, SEEK_SET)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            if let data = try? enc.encode(info) {
                data.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        _ = Darwin.write(fd, base, data.count)
                    }
                }
                _ = Darwin.fsync(fd)
            }
            return (SingleInstanceLock(fd: fd, lockURL: lockURL), nil)
        }

        let existing = readLockInfo(at: lockURL)
        _ = Darwin.close(fd)
        return (nil, existing)
    }

    public static func readLockInfo(at lockURL: URL = defaultLockURL) -> InstanceLockInfo? {
        guard let data = try? Data(contentsOf: lockURL), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(InstanceLockInfo.self, from: data)
    }
}

public enum SingleInstancePolicy {
    /// Generic cross-bundle-ID matcher recognizing any LarkPredict app bundle or executable.
    public static func isMatchingLarkPredictApp(
        bundleIdentifier: String?,
        bundleURL: URL?,
        executableURL: URL?,
        expectedBundleId: String
    ) -> Bool {
        if let bid = bundleIdentifier, !bid.isEmpty, bid == expectedBundleId {
            return true
        }
        if executableURL?.lastPathComponent == "LarkPredict" {
            return true
        }
        if bundleURL?.lastPathComponent == "LarkPredict.app" {
            return true
        }
        return false
    }

    /// Reads `CFBundleShortVersionString` from a bundle directory's `Contents/Info.plist`.
    public static func readBundleVersion(bundleURL: URL?) -> String? {
        guard let bundleURL else { return nil }
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let ver = plist["CFBundleShortVersionString"] as? String else {
            return nil
        }
        let trimmed = ver.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Decides whether the launching process should proceed, gracefully take over strictly older instances,
    /// or activate an already-running same/newer instance and exit.
    public static func decide(
        currentVersion: String,
        currentPid: Int32,
        others: [RunningInstanceCandidate]
    ) -> SingleInstanceDecision {
        // Deduplicate by PID, preferring entries with parsed version / controlPort metadata.
        var byPid: [Int32: RunningInstanceCandidate] = [:]
        for item in others where item.pid > 0 && item.pid != currentPid {
            if let existing = byPid[item.pid] {
                byPid[item.pid] = RunningInstanceCandidate(
                    pid: item.pid,
                    version: existing.version ?? item.version,
                    bundleId: existing.bundleId ?? item.bundleId,
                    bundlePath: existing.bundlePath ?? item.bundlePath,
                    controlPort: existing.controlPort ?? item.controlPort
                )
            } else {
                byPid[item.pid] = item
            }
        }

        let uniqueOthers = Array(byPid.values).sorted { $0.pid < $1.pid }
        guard !uniqueOthers.isEmpty else {
            return .proceed
        }

        guard let myVer = SemVer(currentVersion) else {
            return .activateExisting(uniqueOthers[0])
        }

        var equalOrNewer: [RunningInstanceCandidate] = []
        var strictlyOlder: [RunningInstanceCandidate] = []

        for other in uniqueOthers {
            if let rawOther = other.version, let otherVer = SemVer(rawOther) {
                if otherVer < myVer {
                    strictlyOlder.append(other)
                } else {
                    equalOrNewer.append(other)
                }
            } else {
                // Unknown version (e.g., unbundled binary): conservatively treat as same version to avoid unexpected kills.
                equalOrNewer.append(other)
            }
        }

        if let bestExisting = equalOrNewer.max(by: { lhs, rhs in
            let lv = lhs.version.flatMap(SemVer.init) ?? SemVer(major: 0, minor: 0, patch: 0)
            let rv = rhs.version.flatMap(SemVer.init) ?? SemVer(major: 0, minor: 0, patch: 0)
            return lv < rv
        }) {
            return .activateExisting(bestExisting)
        }

        return .takeOverOlder(strictlyOlder)
    }

    /// Sends a lightweight synchronous HTTP POST to `127.0.0.1:<port><path>` (e.g. `/open` or `/quit`).
    @discardableResult
    public static func sendLocalControlPost(port: Int, path: String, timeoutMs: Int = 800) -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }

        var tv = timeval(
            tv_sec: timeoutMs / 1000,
            tv_usec: __darwin_suseconds_t((timeoutMs % 1000) * 1000)
        )
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        guard Darwin.inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) == 1 else { return false }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return false }

        let req = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        let reqData = Data(req.utf8)
        let sent = reqData.withUnsafeBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return Darwin.send(fd, base, reqData.count, 0)
        }
        guard sent == reqData.count else { return false }

        var buf = [UInt8](repeating: 0, count: 256)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return false }
        let respHead = String(decoding: buf.prefix(n), as: UTF8.self)
        return respHead.hasPrefix("HTTP/1.1 200") || respHead.hasPrefix("HTTP/1.0 200")
    }
}
