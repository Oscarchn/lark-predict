import Foundation

/// Deterministic output guardrail for predicted short reply pills across all LLM providers:
/// - Strips wrapping quotes, list numbering/bullets, and collapses accidental multiline breaks.
/// - Deduplicates identical and near-duplicate pills (`textSimilarity >= 0.90`).
/// - Filters verbatim echoes of the latest incoming message (while never emptying an otherwise valid list).
/// - Soft-clamps overlong replies cleanly at punctuation boundaries.
public enum SuggestionSanitizer {
    // Only match single-digit list numbering (1-9) with whitespace after '.'/':'/'：' so times/decimals/dates
    // like "3:30 见", "10:00 可以", "2.5 小时", or "12.20 发版" are never stripped.
    private static let leadingPrefixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:[1-9](?:[、\)）]\s*|[\.\:：]\s+)|[-•·\*]\s+)"#,
        options: []
    )

    private static let quotePairs: [(Character, Character)] = [
        ("\"", "\""),
        ("“", "”"),
        ("「", "」"),
        ("『", "』"),
        ("'", "'"),
        ("‘", "’"),
    ]

    public static func cleanLabel(_ raw: String, fallback: String = "回复") -> String {
        var s = AXTextCleaner.stripInvisible(raw)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let brackets: [(Character, Character)] = [("[", "]"), ("【", "】"), ("(", ")"), ("（", "）")] + quotePairs
        var stripped = true
        while stripped && s.count >= 2 {
            stripped = false
            for (open, close) in brackets where s.first == open && s.last == close {
                s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
                break
            }
        }
        guard !s.isEmpty else { return fallback }
        return String(s.prefix(6))
    }

    public static func cleanText(_ raw: String, maxChars: Int = 45) -> String {
        var s = AXTextCleaner.stripInvisible(raw)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // Strip leading markdown/list numbering prefixes (up to 2 passes).
        if let regex = leadingPrefixRegex {
            for _ in 0..<2 {
                let range = NSRange(s.startIndex..<s.endIndex, in: s)
                guard let match = regex.firstMatch(in: s, options: [], range: range),
                      let swiftRange = Range(match.range, in: s) else {
                    break
                }
                s.removeSubrange(swiftRange)
                s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Strip matching outer quotes.
        var unwrapped = true
        while unwrapped && s.count >= 2 {
            unwrapped = false
            for (open, close) in quotePairs where s.first == open && s.last == close {
                s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                unwrapped = true
                break
            }
        }

        // Collapse consecutive spaces.
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        let cap = max(20, maxChars)
        if s.count <= cap {
            return s
        }
        return softClamp(s, maxChars: cap)
    }

    public static func sanitize(
        _ items: [ReplySuggestion],
        maxReplyChars: Int = 35,
        incomingText: String = "",
        limit: Int = 3
    ) -> [ReplySuggestion] {
        guard !items.isEmpty, limit > 0 else { return [] }
        let hardCap = max(35, min(50, maxReplyChars + 10))

        var deduped: [ReplySuggestion] = []
        var seenNormalized: [String] = []

        for item in items {
            let text = cleanText(item.text, maxChars: hardCap)
            guard !text.isEmpty else { continue }
            let norm = ReplyScopeClassifier.normalizeForSimilarity(text)
            let isDuplicate: Bool = {
                if !norm.isEmpty && seenNormalized.contains(norm) {
                    return true
                }
                return deduped.contains { existing in
                    ReplyScopeClassifier.textSimilarity(existing.text, text) >= 0.90
                }
            }()
            if isDuplicate { continue }

            let label = cleanLabel(item.label)
            deduped.append(ReplySuggestion(id: item.id, label: label, text: text))
            if !norm.isEmpty {
                seenNormalized.append(norm)
            }
        }

        let normIncoming = ReplyScopeClassifier.normalizeForSimilarity(incomingText)
        if normIncoming.count >= 6 {
            let withoutEcho = deduped.filter { item in
                ReplyScopeClassifier.normalizeForSimilarity(item.text) != normIncoming
            }
            if !withoutEcho.isEmpty {
                return Array(withoutEcho.prefix(limit))
            }
        }
        return Array(deduped.prefix(limit))
    }

    private static func softClamp(_ text: String, maxChars: Int) -> String {
        let chars = Array(text)
        guard chars.count > maxChars else { return text }
        let minBreak = max(12, (maxChars * 65) / 100)
        let breakChars: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "，", ",", " "]
        for idx in stride(from: maxChars - 1, through: minBreak, by: -1) {
            if breakChars.contains(chars[idx]) {
                let end = (chars[idx] == " " || chars[idx] == "，" || chars[idx] == "," || chars[idx] == "；" || chars[idx] == ";")
                    ? idx
                    : (idx + 1)
                let candidate = String(chars[0..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }
        return String(chars[0..<maxChars]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
