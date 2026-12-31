import Foundation

/// Renders chat messages as prompt lines such as `[我 14:05]: 我看下`.
struct PromptTranscript {
    let owner: OwnerProfile
    let now: Date
    private let calendar: Calendar

    init(owner: OwnerProfile, now: Date, timeZone: TimeZone) {
        self.owner = owner
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    static let selfMarkNote = "（标「我」的是你本人说过的话。）"

    /// The newest messages may hold the actual question, so they get far more room than older ones.
    func lines(_ messages: ArraySlice<ChatMessage>, olderLimit: Int, newestLimit: Int) -> [String] {
        messages.enumerated().map { offset, message in
            line(message, limit: offset >= messages.count - 3 ? newestLimit : olderLimit)
        }
    }

    private func line(_ message: ChatMessage, limit: Int) -> String {
        let isSelf = owner.isSelf(senderId: message.senderId, senderName: message.senderName)
        let sender = isSelf ? "我" : (message.senderName.isEmpty ? "成员" : message.senderName)
        let time = timeLabel(message).map { " \($0)" } ?? ""
        let body = message.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return "[\(sender)\(time)]: \(body.isEmpty ? "[\(message.msgType)]" : Self.clip(body, limit: limit))"
    }

    /// Lines read off the screen carry made-up timestamps, so they get no time.
    private func timeLabel(_ message: ChatMessage) -> String? {
        guard message.createdAt > 0, !message.id.isEmpty, !message.id.hasPrefix("ax-") else { return nil }
        let date = Date(timeIntervalSince1970: message.createdAt)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        let day = "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        let isThisYear = parts.year == calendar.component(.year, from: now)
        return isThisYear ? "\(day) \(clock)" : "\(parts.year ?? 0)年\(day) \(clock)"
    }

    var currentTimeLine: String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][((parts.weekday ?? 1) - 1) % 7]
        return String(
            format: "现在是 %d年%d月%d日 星期%@ %02d:%02d。",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, weekday, parts.hour ?? 0, parts.minute ?? 0
        )
    }

    /// Keeps both ends: long messages usually put the background first and the question last.
    static func clip(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = limit / 2
        return "\(text.prefix(head))……（中间省略）……\(text.suffix(limit - head))"
    }
}
