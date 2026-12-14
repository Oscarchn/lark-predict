import Foundation
import SQLite3

/// Read-only SQLite query helper for an optional local Feishu inbox SQLite cache (`inbox.sqlite3`).
public final class SQLiteInboxReader: @unchecked Sendable {
    private let dbPath: String

    public init(dbPath: String) {
        self.dbPath = dbPath
    }

    /// Resolves a `chat_id` and `chat_type` by exact or partial chat name from `messages` or `profiles`.
    public func lookupChat(byName name: String) -> (chatId: String, chatType: String)? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let db = openReadOnlyDatabase() else { return nil }
        defer { sqlite3_close(db) }

        let exactSQL = """
            SELECT chat_id, COALESCE(json_extract(payload, '$.chat_type'), '')
            FROM messages
            WHERE json_extract(payload, '$.chat_name') = ?
            ORDER BY created_at DESC
            LIMIT 1;
            """
        if let hit = queryFirstChat(db: db, sql: exactSQL, bind: trimmed) {
            return hit
        }

        let profileSQL = """
            SELECT chat_id, 'group'
            FROM profiles
            WHERE json_extract(data, '$.purpose') = ?
            ORDER BY updated_at DESC
            LIMIT 1;
            """
        return queryFirstChat(db: db, sql: profileSQL, bind: trimmed)
    }

    /// Fetches up to `limit` chronological messages for `chatId` from `messages` + `context_cache`.
    public func fetchRecentMessages(chatId: String, limit: Int = 15) -> (messages: [ChatMessage], latestTimestamp: TimeInterval) {
        guard !chatId.isEmpty, let db = openReadOnlyDatabase() else {
            return ([], 0)
        }
        defer { sqlite3_close(db) }

        let sql = """
            SELECT payload, created_at FROM (
                SELECT payload, created_at FROM messages WHERE chat_id = ?
                UNION ALL
                SELECT payload, created_at FROM context_cache WHERE chat_id = ?
            )
            ORDER BY created_at DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return ([], 0)
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, chatId, -1, transient)
        sqlite3_bind_text(stmt, 2, chatId, -1, transient)
        sqlite3_bind_int(stmt, 3, Int32(max(limit * 2, limit)))

        var seenIds = Set<String>()
        var parsed: [ChatMessage] = []
        var latestTs: TimeInterval = 0

        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowTs = sqlite3_column_double(stmt, 1)
            if rowTs > latestTs { latestTs = rowTs }
            guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
            let jsonStr = String(cString: cStr)
            if let msg = decodePayload(jsonStr), !seenIds.contains(msg.id) {
                seenIds.insert(msg.id)
                parsed.append(msg)
                if parsed.count >= limit { break }
            }
        }

        parsed.sort { $0.createdAt < $1.createdAt }
        return (parsed, latestTs)
    }

    private func openReadOnlyDatabase() -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }

        // 1. Standard read-only open
        var db: OpaquePointer?
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db {
            sqlite3_busy_timeout(db, 500)
            if probeSchema(db) { return db }
            sqlite3_close(db)
        }

        // 2. WAL database without live -wal/-shm files: open as immutable read-only URI
        let walExists = FileManager.default.fileExists(atPath: dbPath + "-wal")
        if !walExists,
           let encoded = dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            let uri = "file:\(encoded)?immutable=1"
            var immDB: OpaquePointer?
            if sqlite3_open_v2(uri, &immDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
               let immDB {
                sqlite3_busy_timeout(immDB, 500)
                if probeSchema(immDB) { return immDB }
                sqlite3_close(immDB)
            }
        }

        // 3. Fallback when live -wal exists without readable -shm: open read-write but enforce query_only = ON
        var rwDB: OpaquePointer?
        if sqlite3_open_v2(dbPath, &rwDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let rwDB {
            sqlite3_busy_timeout(rwDB, 500)
            if sqlite3_exec(rwDB, "PRAGMA query_only = ON;", nil, nil, nil) == SQLITE_OK, probeSchema(rwDB) {
                return rwDB
            }
            sqlite3_close(rwDB)
        }
        return nil
    }

    private func probeSchema(_ db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        sqlite3_finalize(stmt)
        return true
    }

    private func queryFirstChat(db: OpaquePointer, sql: String, bind: String) -> (String, String)? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, bind, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW, let c0 = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        let chatId = String(cString: c0)
        let chatType = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
        return chatId.isEmpty ? nil : (chatId, chatType)
    }

    private struct RawSQLitePayload: Decodable {
        let id: String?
        let chat_id: String?
        let sender_id: String?
        let sender_name: String?
        let sender_type: String?
        let type: String?
        let text: String?
        let created_at: Double?
        let deleted: Bool?
    }

    private func decodePayload(_ jsonStr: String) -> ChatMessage? {
        guard let data = jsonStr.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawSQLitePayload.self, from: data),
              let id = raw.id, !id.isEmpty,
              raw.deleted != true else {
            return nil
        }
        let msgType = raw.type ?? "text"
        let text = raw.text ?? ""
        let isMedia = ["image", "file", "interactive", "media", "post", "sticker"].contains(msgType.lowercased())
            || AXTextCleaner.detectMediaOrCard(texts: [text], imageDescriptions: [])
        return ChatMessage(
            id: id,
            chatId: raw.chat_id ?? "",
            senderId: raw.sender_id ?? "",
            senderName: raw.sender_name ?? "",
            senderType: raw.sender_type ?? "user",
            msgType: msgType,
            text: text,
            createdAt: raw.created_at ?? 0,
            isMediaOrCard: isMedia
        )
    }
}
