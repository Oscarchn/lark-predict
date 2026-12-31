import XCTest
@testable import LarkPredictCore

/// A shell script standing in for `lark-cli`, plus builders for the JSON it prints. Nothing here reaches Feishu.
final class FakeLarkCLI {
    let dir: URL

    init(_ test: XCTestCase) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lp-fake-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        test.addTeardownBlock { [dir] in try? FileManager.default.removeItem(at: dir) }
        try respond("")
    }

    var path: String { dir.appendingPathComponent("lark-cli").path }

    /// Every command line the app ran so far.
    var calls: [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// `cases` is the body of `case "$*" in`; anything it does not list succeeds with empty data. Can be called again to change answers.
    func respond(_ cases: String) throws {
        let script = """
        #!/bin/sh
        echo "$*" >> "\(dir.path)/calls.log"
        case "$*" in
        \(cases)
        *"auth status"*) echo '{"identities":{"user":{"status":"missing","available":false}},"identity":"none"}' ;;
        *) echo '{"ok":true,"identity":"user","data":{"chats":[],"users":[],"messages":[],"items":[]}}' ;;
        esac
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    func provider(chatIds: [String: String] = [:], configure: (inout LarkPredictConfig) -> Void = { _ in }) throws -> ContextProvider {
        let cache = dir.appendingPathComponent("chat-id-cache.json")
        try JSONSerialization.data(withJSONObject: chatIds.mapValues { ["chatId": $0, "chatType": "group"] }).write(to: cache)
        return ContextProvider(config: config(configure), chatIdCacheURL: cache)
    }

    func config(_ configure: (inout LarkPredictConfig) -> Void = { _ in }) -> LarkPredictConfig {
        var config = LarkPredictConfig()
        config.larkCliPath = path
        config.inboxSqlitePath = dir.appendingPathComponent("none.sqlite3").path
        config.feishuConfigPath = ""
        configure(&config)
        return config
    }

    func store() -> TelemetryStore { TelemetryStore(dbURL: dir.appendingPathComponent("telemetry.sqlite3")) }

    static func ok(_ data: String) -> String { "echo '{\"ok\":true,\"identity\":\"user\",\"data\":\(data)}'" }

    static func messages(_ items: [String], hasMore: Bool = false) -> String {
        ok("{\"messages\":[\(items.joined(separator: ","))],\"has_more\":\(hasMore)}")
    }

    static func message(_ id: String, chat: String, chatName: String = "", thread: String? = nil, _ text: String,
                        at time: String = "2026-12-31 10:00", senderId: String = "ou_x", senderName: String = "Mei Chen") -> String {
        let threadField = thread.map { "\"thread_id\":\"\($0)\"," } ?? ""
        return "{\"message_id\":\"\(id)\",\"chat_id\":\"\(chat)\",\"chat_name\":\"\(chatName)\",\(threadField)\"msg_type\":\"text\","
            + "\"content\":\"\(text)\",\"create_time\":\"\(time)\","
            + "\"sender\":{\"id\":\"\(senderId)\",\"name\":\"\(senderName)\",\"sender_type\":\"user\"}}"
    }

    static func snapshot(_ name: String, _ lines: [String], thread: Bool = false, parent: String = "") -> AXChatSnapshot {
        AXChatSnapshot(windowFrameCG: .zero, inputBoxFrameCG: nil, chatName: name, draftText: "", isInputFocused: false,
                       visibleMessages: lines, hasRecentMediaOrCard: false, contentFingerprint: name + lines.joined(),
                       isThread: thread, parentChatName: parent)
    }
}
