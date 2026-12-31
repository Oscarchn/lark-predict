import Foundation

/// Helpers for cleaning Lark Electron AX text, extracting chat titles, unsent drafts, and media markers.
public enum AXTextCleaner {
    private static let invisibleCharacters = CharacterSet(charactersIn: "\u{200B}\u{FEFF}\u{200C}\u{200D}")

    public static func stripInvisible(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !invisibleCharacters.contains($0) }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recognizes Feishu Thread drawer / Threads tab header titles (English & Chinese).
    public static func isThreadHeaderTitle(_ raw: String) -> Bool {
        let lower = stripInvisible(raw).lowercased()
        guard !lower.isEmpty else { return false }
        let exactTitles: Set<String> = [
            "thread", "threads", "thread details", "topic", "topics",
            "话题", "话题详情", "回复话题", "话题回复",
        ]
        if exactTitles.contains(lower) {
            return true
        }
        return false
    }

    /// Extracts parent group/chat name from Thread header subtitles such as `"From PROJ-1024"` or `"来自 产品研发沟通群"`.
    public static func extractParentChatNameFromThreadSubtitle(_ raw: String) -> String? {
        let cleaned = stripInvisible(raw)
        guard !cleaned.isEmpty else { return nil }
        let prefixes = ["From ", "from ", "In ", "来自群聊 ", "来自群 ", "来自 ", "来自："]
        for prefix in prefixes where cleaned.hasPrefix(prefix) {
            let rest = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty && !isThreadHeaderTitle(rest) {
                return rest
            }
        }
        return nil
    }

    /// Recognizes Feishu Thread composer placeholders so empty Thread inputs are never treated as unsent drafts.
    public static func isThreadReplyPlaceholder(_ raw: String) -> Bool {
        let lower = stripInvisible(raw).lowercased()
        guard !lower.isEmpty else { return false }
        let exact: Set<String> = [
            "reply", "reply...", "reply…", "reply in thread", "reply to thread",
            "reply to this thread", "add a reply", "write a reply",
            "回复", "回复...", "回复…", "回复话题", "回复该话题", "在话题中回复", "回复主题",
        ]
        if exact.contains(lower) {
            return true
        }
        if lower.hasPrefix("reply in ") || lower.hasPrefix("reply to thread") || lower.hasPrefix("回复话题") {
            return true
        }
        return false
    }

    /// Extracts chat name from Lark input box placeholder/value strings such as `"Message 产品答疑群"`.
    public static func extractChatNameFromPlaceholder(_ raw: String) -> String? {
        let cleaned = stripInvisible(raw)
        if isThreadReplyPlaceholder(cleaned) {
            return nil
        }
        let prefixes = ["Message ", "发送给 ", "发消息给 ", "Reply to "]
        for prefix in prefixes where cleaned.hasPrefix(prefix) {
            let rest = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty && !isThreadHeaderTitle(rest) {
                return rest
            }
        }
        return nil
    }

    /// Returns the actual user-typed unsent draft text, filtering out Lark's placeholder string and zero-width spaces.
    public static func extractUnsentDraft(value: String?, placeholder: String?, chatName: String) -> String {
        guard let rawValue = value else { return "" }
        let cleaned = stripInvisible(rawValue)
        if cleaned.isEmpty { return "" }
        if isThreadReplyPlaceholder(cleaned) { return "" }

        if let ph = placeholder {
            let cleanedPH = stripInvisible(ph)
            if !cleanedPH.isEmpty && cleaned == cleanedPH {
                return ""
            }
        }

        if let extracted = extractChatNameFromPlaceholder(cleaned),
           extracted == stripInvisible(chatName) || !chatName.isEmpty && cleaned.hasPrefix("Message \(chatName)") {
            return ""
        }
        if cleaned == "Message \(chatName)" || cleaned == "发送给 \(chatName)" || cleaned == "发消息给 \(chatName)" {
            return ""
        }
        return cleaned
    }

    /// Detects whether recent visible AX messages or images contain pictures, files, or document cards
    /// that warrant multimodal ScreenCaptureKit fallback.
    public static func detectMediaOrCard(texts: [String], imageDescriptions: [String]) -> Bool {
        let textMarkers = [
            "[Image]", "[图片]", "[File]", "[文件]", "[Video]", "[视频]",
            ".xlsx", ".xls", ".csv", ".pptx", ".pdf", "[Link]", "Shared a ",
        ]
        for text in texts {
            let lower = text.lowercased()
            for marker in textMarkers where lower.contains(marker.lowercased()) {
                return true
            }
        }
        for desc in imageDescriptions {
            let lower = desc.lowercased()
            if lower.contains("/image?resource_type=image") || lower.contains("resource_type=image") {
                return true
            }
        }
        return false
    }

    /// Strips accidental prefix overlap when a completion model repeats the end of the user's draft.
    public static func stripDraftOverlap(draft: String, continuation: String) -> String {
        let cleaned = stripInvisible(continuation)
        guard !cleaned.isEmpty else { return "" }
        let trimmedDraft = stripInvisible(draft)
        if !trimmedDraft.isEmpty && cleaned.hasPrefix(trimmedDraft) {
            return String(cleaned.dropFirst(trimmedDraft.count)).trimmingCharacters(in: .newlines)
        }
        // Check suffix/prefix overlap up to 16 characters
        let maxOverlap = min(trimmedDraft.count, cleaned.count, 16)
        if maxOverlap > 0 {
            for len in stride(from: maxOverlap, through: 1, by: -1) {
                let suffix = trimmedDraft.suffix(len)
                if cleaned.hasPrefix(suffix) {
                    return String(cleaned.dropFirst(len))
                }
            }
        }
        return cleaned
    }

    private static let exactChromeTokens: Set<String> = [
        "chat", "docs", "files", "pin", "pinned", "tabs", "unread", "new", "delete",
        "default emojis", "more", "all", "search", "history", "messages", "mentions",
        "thread", "threads", "thread details", "reply in thread", "also send to chat",
        "following", "follow thread", "original message", "view in chat",
        "消息", "云文档", "文件", "置顶", "未读", "新消息", "历史消息", "以下为新消息",
        "加载更多", "回复话题", "展开", "收起", "查看全文", "已折叠", "群公告", "搜索",
        "默认表情", "全部", "话题", "话题详情", "同时发送到群聊", "已关注", "关注话题",
        "原消息", "在会话中查看", "公告", "已读", "未读消息",
    ]

    private static let dateDividerRegexes: [NSRegularExpression] = {
        let patterns = [
            #"^\d{1,2}:\d{2}(\s*[AP]M)?$"#,
            #"^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}(\s*,?\s*\d{4})?(\s+\d{1,2}:\d{2}(\s*[AP]M)?)?$"#,
            #"^(Today|Yesterday|Mon|Tue|Wed|Thu|Fri|Sat|Sun|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)(\s+\d{1,2}:\d{2}(\s*[AP]M)?)?$"#,
            #"^(今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])(\s*\d{1,2}:\d{2})?$"#,
            #"^\d{1,2}月\d{1,2}日(\s*\d{1,2}:\d{2})?$"#,
            #"^\d{4}[-/年]\d{1,2}[-/月]\d{1,2}日?(\s*\d{1,2}:\d{2})?$"#,
            #"^\d+\s+repl(y|ies)$"#,
            #"^\d+\s*条回复$"#,
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }()

    /// Returns true if a visible AX text line is Feishu UI chrome, composer hint, or standalone timestamp divider
    /// rather than an actual chat message body.
    public static func isChromeOrNoiseLine(_ raw: String, chatName: String = "") -> Bool {
        let cleaned = stripInvisible(raw)
        if cleaned.isEmpty { return true }

        let lower = cleaned.lowercased()
        let cleanChat = stripInvisible(chatName).lowercased()
        if !cleanChat.isEmpty && lower == cleanChat {
            return true
        }
        if exactChromeTokens.contains(lower) || isThreadReplyPlaceholder(cleaned) {
            return true
        }
        if lower.contains("shift + enter")
            || lower.contains("enter to add a new line")
            || lower.contains("enter 发送")
            || lower.contains("按 enter") {
            return true
        }
        if !cleanChat.isEmpty {
            let placeholderMatches = [
                "message \(cleanChat)",
                "发送给 \(cleanChat)",
                "发消息给 \(cleanChat)",
            ]
            if placeholderMatches.contains(lower) {
                return true
            }
        }
        // Generic empty-composer placeholder prefixes (do not filter quoted "Reply to Name: body")
        if (lower.hasPrefix("message ") || lower.hasPrefix("发送给 ") || lower.hasPrefix("发消息给 ")) && !cleaned.contains(":") && !cleaned.contains("：") {
            if cleanChat.isEmpty || lower.contains(cleanChat) {
                return true
            }
        }

        let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        for regex in dateDividerRegexes {
            if regex.firstMatch(in: cleaned, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }

    /// Filters visible AX lines down to actual message-like text lines, removing UI chrome, placeholders, and date dividers.
    public static func filterRealMessageLines(_ lines: [String], chatName: String = "") -> [String] {
        lines.compactMap { raw in
            let cleaned = stripInvisible(raw)
            guard !cleaned.isEmpty, !isChromeOrNoiseLine(cleaned, chatName: chatName) else { return nil }
            return cleaned
        }
    }

    /// Builds a stable content fingerprint strictly from real message text lines.
    /// Returns `"<chatName>#"` (rejected by SWR cache) when no real message lines are visible.
    public static func buildMessageFingerprint(chatName: String, visibleMessages: [String]) -> String {
        let real = filterRealMessageLines(visibleMessages, chatName: chatName)
        let tailSignature = real.suffix(8).joined(separator: "|")
        return "\(chatName)#\(tailSignature)"
    }

    private static let genericAcknowledgements: Set<String> = [
        "ok", "好的", "收到", "明白", "理解", "谢谢", "嗯", "嗯嗯", "行", "好", "哈哈", "哈哈哈",
        "加油", "ok 加油", "没问题", "可以", "收到谢谢", "感谢",
    ]

    static func isGenericAcknowledgement(_ line: String) -> Bool {
        genericAcknowledgements.contains(line.lowercased())
    }

    /// Picks up to 2 high-signal search queries from visible Thread AX lines for `lark-cli im +messages-search`
    /// (one earlier/indexed anchor line and one recent line, skipping sender-only names, ultra-short acks, and media placeholders).
    public static func selectThreadSearchQueries(from visibleLines: [String], owner: OwnerProfile = OwnerProfile()) -> [String] {
        let real = filterRealMessageLines(visibleLines)
        guard !real.isEmpty else { return [] }

        let candidates: [(index: Int, query: String, score: Int)] = real.enumerated().compactMap { idx, raw in
            let line = stripInvisible(raw)
            guard line.count >= 4 else { return nil }
            if owner.isSelf(senderId: "", senderName: line) && line.count <= 24 {
                return nil
            }
            if ReplyScopeClassifier.isNonTextPlaceholder(line) {
                return nil
            }
            if isGenericAcknowledgement(line) {
                return nil
            }
            // Skip bilingual sender header lines like "Alex Lin (林明)" or "Mei Chen (陈梅)"
            if isLikelyBilingualSenderHeader(line) {
                return nil
            }
            if line.hasPrefix("@") && !line.contains(" ") && line.count <= 20 {
                return nil
            }

            // Trim very long paragraphs to a crisp 24-char search keyword window without leading @mention noise
            var snippet = line
            if snippet.hasPrefix("@"), let spaceIdx = snippet.firstIndex(of: " ") {
                let after = String(snippet[snippet.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if after.count >= 4 {
                    snippet = after
                }
            }
            if snippet.count > 26 {
                snippet = String(snippet.prefix(26)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard snippet.count >= 4 else { return nil }

            var score = min(snippet.count, 24)
            // Digits / identifiers / technical tokens are super selective in Feishu search
            if snippet.rangeOfCharacter(from: .decimalDigits) != nil {
                score += 8
            }
            if snippet.count >= 8 {
                score += 6
            }
            return (idx, snippet, score)
        }

        guard !candidates.isEmpty else { return [] }

        // Prefer 1 older/middle distinctive line (already indexed in Feishu search!) + 1 newer distinctive line.
        var picked: [String] = []
        let splitIdx = max(1, (candidates.count + 1) / 2)
        let earlierHalf = Array(candidates.prefix(splitIdx))
        let laterHalf = Array(candidates.dropFirst(splitIdx))

        if let bestEarlier = earlierHalf.max(by: { $0.score < $1.score }) {
            picked.append(bestEarlier.query)
        }
        if let bestLater = laterHalf.max(by: { $0.score < $1.score }),
           !picked.contains(bestLater.query) {
            picked.append(bestLater.query)
        }
        if picked.count < 2,
           let fallback = candidates.sorted(by: { $0.score > $1.score }).first(where: { !picked.contains($0.query) }) {
            picked.append(fallback.query)
        }
        return Array(picked.prefix(2))
    }

    static func isLikelyBilingualSenderHeader(_ line: String) -> Bool {
        guard line.count <= 32,
              !line.contains("，"), !line.contains("。"), !line.contains("？"), !line.contains("?"),
              !line.contains("！"), !line.contains("!") else {
            return false
        }
        let pattern = #"^[A-Za-z][A-Za-z .'-]{1,20}\s*[\(（][\u{4E00}-\u{9FFF}]{2,5}[\)）]$"#
        return line.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Controls waking Chromium/Electron webview accessibility (`AXWebArea`) on macOS.
/// Lark desktop runs a custom Chromium runtime (`Lark Framework`) that responds to
/// `AXEnhancedUserInterface` rather than Electron's `AXManualAccessibility`; both are set
/// for cross-client compatibility.
public struct AXWebAccessibilityWakePolicy: Sendable {
    public static let wakeAttributes: [String] = [
        "AXEnhancedUserInterface",
        "AXManualAccessibility",
    ]

    public let retryIntervalSeconds: TimeInterval
    private var lastWakeAtByPid: [Int32: Date] = [:]
    private var loggedPids: Set<Int32> = []

    public init(retryIntervalSeconds: TimeInterval = 2.0) {
        self.retryIntervalSeconds = retryIntervalSeconds
    }

    public mutating func shouldWake(pid: Int32, force: Bool, now: Date = Date()) -> (shouldSend: Bool, shouldLog: Bool) {
        if !force, let last = lastWakeAtByPid[pid], now.timeIntervalSince(last) < retryIntervalSeconds {
            return (false, false)
        }
        lastWakeAtByPid[pid] = now
        let shouldLog = !loggedPids.contains(pid)
        loggedPids.insert(pid)
        return (true, shouldLog)
    }

    public mutating func clear(pid: Int32) {
        lastWakeAtByPid.removeValue(forKey: pid)
        loggedPids.remove(pid)
    }
}
