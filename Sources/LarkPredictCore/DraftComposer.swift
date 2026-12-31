import Foundation

/// The single text field a draft-writing request asks the model for.
public enum DraftTextTask: String, Sendable {
    /// Text to append to the draft.
    case continuation
    /// One sentence that replaces a draft made of keywords.
    case sentence

    var openRouterContract: String {
        let fields: String
        switch self {
        case .continuation:
            fields = """
            {"continuation":"紧接在草稿末尾的简短续写片段"}
            若无需续写请返回 {"continuation":""}。
            """
        case .sentence:
            fields = """
            {"sentence":"用关键词写成的一句话"}
            看不懂关键词请返回 {"sentence":""}。
            """
        }
        return "\n\n请严格只输出一个合法 JSON 对象（不要 Markdown 代码块、不要额外解释），格式：\n" + fields
    }
}

/// Turns a draft made of keywords ("不行 周四 资源不够") into one sentence the user can send.
public enum DraftComposer {
    public static let maxDraftChars = 40
    static let maxSentenceChars = 60

    /// Replacing the whole draft would destroy anything that is not plain text, so such drafts are left alone.
    public static func refusal(draft: String, hasRichContent: Bool) -> String? {
        if hasRichContent || draft.contains(where: { $0.isNewline || $0 == "@" || $0 == "＠" || $0 == "\u{FFFC}" }) {
            return "草稿里有 @、图片或换行，这段先不动"
        }
        if draft.count > maxDraftChars { return "草稿超过 \(maxDraftChars) 个字，这段先不动" }
        if draft.count < 2 { return "再多打几个字，才能连成一句" }
        return nil
    }

    public static func clean(_ raw: String, draft: String) -> String? {
        // A cut-off sentence could say something else than intended, so an overlong one is dropped instead.
        guard raw.count <= maxSentenceChars * 2 else { return nil }
        let text = SuggestionSanitizer.cleanText(raw, maxChars: maxSentenceChars * 2)
        return text.isEmpty || text == draft ? nil : text
    }
}

public extension PromptBuilder {
    static func buildSentenceSystemInstruction(owner: OwnerProfile, styleSamples: [String], chatToneNote: String? = nil) -> String {
        let name = owner.selfName.isEmpty ? "用户本人" : owner.selfName
        var lines = ["\(name) 在飞书输入框里只打了几个关键词。请替他写成一句可以直接发出去的话。"]
        let samples = PromptPolicy.cleanStringList(styleSamples, limit: 6, maxLen: 50)
        if !samples.isEmpty { lines.append("本人常用口吻参考：\(samples.joined(separator: " / "))") }
        if let note = chatToneNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append("当前会话语气备注：\(note)")
        }
        lines.append(contentsOf: [
            "规则：",
            "1. 每个关键词的意思都要写进去。同意、拒绝或犹豫的态度必须和关键词一致，不能弱化，也不能反过来。",
            "2. 只能用关键词和对话里已有的信息。不要添加关键词里没有的理由、时间、数字、人名、承诺或道歉。",
            "3. 只写一句，最多 \(DraftComposer.maxSentenceChars) 个字，像同事聊天一样口语。不要客套话、Markdown、编号和引号。",
            "4. 语言跟随关键词。看不懂关键词就返回空字符串，不要猜。",
        ])
        return lines.joined(separator: "\n")
    }

    static func buildSentenceUserPrompt(
        chatName: String,
        messages: [ChatMessage],
        draftText: String,
        owner: OwnerProfile,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let transcript = PromptTranscript(owner: owner, now: now, timeZone: timeZone)
        var lines = ["会话：\(chatName)", transcript.currentTimeLine]
        if !messages.isEmpty {
            lines.append("最近几句上下文，只用来理解关键词在说什么：")
            lines.append(contentsOf: transcript.lines(messages.suffix(8), olderLimit: 200, newestLimit: 600))
            lines.append(PromptTranscript.selfMarkNote)
        }
        lines.append("")
        lines.append("关键词：「\(draftText)」")
        lines.append("请返回写好的那句话（sentence 字段）。")
        return lines.joined(separator: "\n")
    }
}
