import Foundation

/// Decides when the other side only closed the topic ("好的，谢谢"), so typing a reply is pointless.
/// Everything not on the short list counts as needing a reply.
public enum NoReplyNeeded {
    private static let closerRegex: NSRegularExpression? = {
        let phrases = [
            "好的", "好滴", "好嘞", "好哒", "好呢", "好吧", "好", "行", "可以", "没问题", "没事", "嗯", "哦", "噢",
            "收到", "了解", "明白", "知道了", "清楚了", "谢谢你", "谢谢您", "谢谢", "多谢", "感谢", "谢了", "谢啦",
            "辛苦你了", "辛苦", "不客气", "客气了", "晚安", "拜拜", "回聊",
            "ok", "okay", "okk", "got it", "noted", "thanks", "thank you", "thx", "no problem", "np", "sure", "cool",
        ]
        let fillers = ["了", "啦", "呀", "啊", "哈", "哒", "的", "老师", "大家", "\\[[^\\[\\]]{1,6}\\]"]
        let punctuation = "[\\s，,。.！!~～、…\\p{So}\\p{Sk}\\x{FE0F}\\x{200D}]"
        let phrase = phrases.sorted { $0.count > $1.count }.joined(separator: "|")
        let gap = "(?:\(fillers.joined(separator: "|"))|\(punctuation))*+"
        // Latin phrases must end at a word boundary: "ok" closes a topic, "okr" does not.
        return try? NSRegularExpression(pattern: "^\(gap)(?:(?:\(phrase))(?<![a-z](?=[a-z]))\(gap))+$")
    }()

    public static func isCloser(_ text: String) -> Bool {
        let cleaned = AXTextCleaner.stripInvisible(text).lowercased()
        guard !cleaned.isEmpty, cleaned.count <= 20, let closerRegex else { return false }
        return closerRegex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) != nil
    }

    /// True only when everything said since the owner's last message is a closer, and that last message asked nothing.
    /// An unanswered question before "谢谢" still needs a reply, and so does a chat where the owner's lines are unknown.
    public static func applies(to messages: [ChatMessage], owner: OwnerProfile) -> Bool {
        guard let last = messages.last, !owner.isSelf(senderId: last.senderId, senderName: last.senderName) else { return false }
        for message in messages.reversed() {
            if owner.isSelf(senderId: message.senderId, senderName: message.senderName) {
                return !asksSomething(message.text)
            }
            guard !message.isMediaOrCard, isCloser(message.text) else { return false }
        }
        return false
    }

    private static func asksSomething(_ text: String) -> Bool {
        text.contains("?") || text.contains("？") || text.contains("吗") || text.contains("要不要") || text.contains("行不行")
    }
}
