import Foundation

/// Lightweight thread-safe rotating file logger writing to `~/.config/lark-predict/logs/lark-predict.log`.
/// Strictly logs operational diagnostics and latency numbers only; never log API keys or message text.
public enum AppLog {
    private static let lock = NSLock()
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/lark-predict/logs/lark-predict.log")
    }

    public static func info(_ message: String) {
        write(level: "INFO", message: message)
    }

    public static func error(_ message: String) {
        write(level: "ERROR", message: message)
    }

    private static func write(level: String, message: String) {
        let line = "[\(formatter.string(from: Date()))] [\(level)] \(message)\n"
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 5 * 1024 * 1024 {
            let rotated = dir.appendingPathComponent("lark-predict.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logURL, to: rotated)
        }

        if let data = line.data(using: .utf8) {
            if fm.fileExists(atPath: logURL.path),
               let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}
