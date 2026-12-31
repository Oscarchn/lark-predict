import Foundation

/// The one-line "要你：……" shown above the pills when the other side sent a long message.
public enum AskLine {
    public static let longMessageChars = 120
    public static let maxChars = 24

    /// Looks at the last few messages in a row from the latest sender: people often follow a long message with "急" or "在吗".
    public static func isWorthAsking(messages: [ChatMessage], owner: OwnerProfile) -> Bool {
        guard let last = messages.last, !last.id.isEmpty, !last.id.hasPrefix("ax-"),
              !owner.isSelf(senderId: last.senderId, senderName: last.senderName) else { return false }
        return messages.suffix(3).reversed()
            .prefix { $0.senderId == last.senderId && $0.senderName == last.senderName }
            .contains { $0.text.filter { !$0.isWhitespace }.count > longMessageChars }
    }

    static let promptRule = """
    对方这次发了长消息，另外填写 `ask`：用不超过 20 个字说清对方要「你本人」做什么，有期限就带上期限，例如「周三前确认预算」。\
    只写消息里明确说了的要求；要求是给别人的，或者只是同步信息，就返回空字符串。不要写「要你」这类开头。
    """

    public static func clean(_ raw: String?) -> String? {
        var text = SuggestionSanitizer.cleanText(raw ?? "", maxChars: 200)
        for prefix in ["要你：", "要你:", "要你", "需要你", "请你"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        while let last = text.last, "。.；;，,".contains(last) { text.removeLast() }
        guard text.count >= 2, !["没有", "无需", "空字符串", "null", "none"].contains(text.lowercased()) else { return nil }
        return text.count > maxChars ? text.prefix(maxChars - 1) + "…" : text
    }
}
