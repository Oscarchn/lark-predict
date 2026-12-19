import Foundation

/// Builds structured system & user prompts for reply prediction and draft continuation.
public enum PromptBuilder {
    public static func buildReplySystemInstruction(
        owner: OwnerProfile,
        styleSamples: [String]
    ) -> String {
        buildReplySystemInstruction(
            owner: owner,
            styleSamples: styleSamples,
            policy: EffectiveChatPolicy()
        )
    }

    public static func buildReplySystemInstruction(
        owner: OwnerProfile,
        styleSamples: [String],
        policy: EffectiveChatPolicy,
        chatType: String = "group",
        includeReactions: Bool = false
    ) -> String {
        let clampedChars = min(35, max(8, policy.maxReplyChars))
        let intents = policy.intentPresets.isEmpty ? ["确认", "追问", "推进"] : policy.intentPresets
        let mergedStyles = PromptPolicy.cleanStringList(styleSamples + policy.extraStyleSamples, limit: 12, maxLen: 60)

        var parts: [String] = [
            "你是一个专为飞书（Lark）办公与日常沟通设计的「本人嘴替」回复预测助手。",
            "你的唯一任务是站在说话人本人视角，根据对话上下文生成 3 条简短、自然、可直接发出的候选回复。",
            "",
            "说话人身份：",
            "- 姓名：\(owner.selfName.isEmpty ? "用户本人" : owner.selfName)",
        ]
        if !owner.ownerContext.isEmpty {
            parts.append("- 职责与背景：\(owner.ownerContext)")
        }
        if !mergedStyles.isEmpty {
            parts.append("- 本人常用口吻参考：\(mergedStyles.joined(separator: " / "))")
        }
        if let toneNote = policy.chatToneNote, !toneNote.isEmpty {
            parts.append("- 当前会话专属语气备注：\(toneNote)")
        }
        parts.append(contentsOf: [
            "",
            "严格输出规范：",
            "1. 必须输出 3 条候选回复，分别代表不同意图（如：\(intents.joined(separator: "、"))），标签控制在 2–4 个字。",
            "2. 每条回复严格控制在 \(clampedChars) 个字以内（越自然精炼越好，只生成快回短句；即使对方/用户平时会写长文，也绝不输出多行长文或小作文）。",
            "3. 去 AI 味：像真实同事/朋友在飞书群里秒回一样口语化。禁止使用「\(policy.avoidPhrases.prefix(6).joined(separator: "」「"))」等客服/大模型腔调；禁止 Markdown 符号、编号或引号。",
            "4. 若最后一条消息在问具体数据/排期/结论，给出切实推进或确认动作的选项，不要空泛敷衍。",
            "5. 跟随当前会话语言（中文会话用中文，英文会话用英文）。",
        ])
        for directive in policy.toneDirectives.prefix(4) {
            parts.append("- 额外策略偏好：\(directive)")
        }
        if includeReactions {
            parts.append(contentsOf: buildReactionRulesLines(policy: policy, chatType: chatType))
        }
        return parts.joined(separator: "\n")
    }

    /// Dedicated system prompt for the independent emoji reaction track (decoupled from text replies).
    public static func buildReactionSystemInstruction(
        owner: OwnerProfile,
        policy: EffectiveChatPolicy,
        chatType: String = "group"
    ) -> String {
        var parts: [String] = [
            "你是一个专为飞书（Lark）设计的极速消息表情表态（Reaction）匹配助手。",
            "你的唯一任务是站在说话人本人（\(owner.selfName.isEmpty ? "用户本人" : owner.selfName)）视角，为对方最后一条消息挑选最贴切的飞书表情表态，不生成任何文字回复。",
        ]
        if let toneNote = policy.chatToneNote, !toneNote.isEmpty {
            parts.append("- 当前会话氛围：\(toneNote)")
        }
        parts.append(contentsOf: buildReactionRulesLines(policy: policy, chatType: chatType))
        return parts.joined(separator: "\n")
    }

    private static func buildReactionRulesLines(
        policy: EffectiveChatPolicy,
        chatType: String
    ) -> [String] {
        guard policy.reactionEnabled else {
            return ["- 当前已关闭表情表态推荐，请固定返回 `reactions: []`。"]
        }
        let isCasual = FeishuReactionCatalog.isCasualChatType(chatType)
        let poolSpecs = FeishuReactionCatalog.curatedSpecs(forChatType: chatType)
        let poolList = poolSpecs.map { "\($0.emojiType)(\($0.defaultLabel))" }.joined(separator: "、")
        let allowedSet = Set(poolSpecs.map(\.emojiType)).union(policy.perChatPreferredReactionEmojis)
        let visiblePreferred = policy.preferredReactionEmojis.filter { allowedSet.contains($0) }
        let preferredDisplay = (visiblePreferred.isEmpty ? policy.preferredReactionEmojis : visiblePreferred).joined(separator: ", ")

        var parts: [String] = []
        if policy.alwaysShowReactions {
            let exampleEmojis = isCasual
                ? "思考 `THINKING`、记下了 `Pin`、跟进中 `OnIt`、收到 `OK`、捂脸 `FACEPALM`、狗头 `HUSKY`"
                : "思考 `THINKING`、记下了 `Pin`、跟进中 `OnIt`、收到 `OK`、捂脸 `FACEPALM`、加油 `MUSCLE`"
            parts.append(contentsOf: [
                "",
                "飞书表情表态（Reaction）决策规范（所有非本人消息固定输出匹配度最高的 \(policy.maxReactions) 个）：",
                "- 可选表情池（\(isCasual ? "私聊全量精选池" : "工作群安全精选池")）：\(poolList)。",
                "- 用户高频偏好参考（优先考虑，但以当前语境匹配度为准）：\(preferredDisplay)。",
                "- 必出原则：只要最后一条消息不是你本人发出，**必须返回恰好 \(policy.maxReactions) 个**与当前上下文语义和情绪匹配度最高的 `reactions`（按匹配度从高到低排，禁止返回空数组；`label` 控制 2–4 字）。哪怕对方在问具体问题或讨论方案，也要选出最贴合当前语境/态度的 \(policy.maxReactions) 个表情（例如\(exampleEmojis)等）。",
                "- 仅当最后一条消息是你本人发出时，返回空数组 `reactions: []`。",
            ])
        } else {
            let sensitivityDesc: String
            switch policy.reactionSensitivity {
            case .conservative:
                sensitivityDesc = "保守（仅当明显无需文字、只需点头/确认时才给表情）"
            case .balanced:
                sensitivityDesc = "均衡（收到同步、完成通知、感谢、无歧义指令时积极给表态）"
            case .proactive:
                sensitivityDesc = "积极（只要能先用表情表态传递已知晓/认同，哪怕同时给补充文字也优先附带表情）"
            }
            parts.append(contentsOf: [
                "",
                "飞书表情表态（Reaction）决策规范（按需动态给出，最多 \(policy.maxReactions) 个）：",
                "- 当前灵敏度：\(sensitivityDesc)。",
                "- 可选表情池（\(isCasual ? "私聊全量精选池" : "工作群安全精选池")）：\(poolList)。",
                "- 偏好 `emojiType`：\(preferredDisplay)。",
                "- 触发原则：若最后一条消息属于进度同步、通知已发布/已修复、感谢致意、日常闲聊认同等无需长篇文字的语境，请返回 1–\(policy.maxReactions) 个 `reactions`（`label` 控制 2–4 字，如“收到”“赞”“已搞定”）。",
                "- 禁止给表情的情况：如果对方在问开放式具体问题需要你给出数据/结论/排期，或者最后一条消息是你自己发出的，请务必返回空数组 `reactions: []`。",
            ])
        }
        for hint in policy.reactionTriggerHints.prefix(3) {
            parts.append("- 额外表态触发线索：\(hint)")
        }
        return parts
    }

    public static func buildReactionUserPrompt(
        chatName: String,
        messages: [ChatMessage],
        axVisibleFallback: [String],
        isThread: Bool = false
    ) -> String {
        var lines: [String] = []
        let cleanTitle = chatName.isEmpty ? (isThread ? "飞书话题 (Thread)" : "未命名会话") : chatName
        lines.append("当前会话：\(cleanTitle)\(isThread ? " [飞书话题 Thread]" : "")")
        lines.append("近期对话记录（按时间正序）：")
        if !messages.isEmpty {
            for msg in messages.suffix(8) {
                let sender = msg.senderName.isEmpty ? "成员" : msg.senderName
                let body = msg.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let clipped = body.count > 220 ? String(body.prefix(220)) + "…" : body
                lines.append("[\(sender)]: \(clipped.isEmpty ? "[\(msg.msgType)]" : clipped)")
            }
        } else {
            let cleanFallback = AXTextCleaner.filterRealMessageLines(axVisibleFallback, chatName: chatName)
            if !cleanFallback.isEmpty {
                lines.append(contentsOf: cleanFallback.suffix(8))
            }
        }
        if let lastRx = messages.last?.reactions, !lastRx.isEmpty {
            let summary = lastRx.map { rx in
                let selfTag = rx.includesSelf ? "(我已点)" : ""
                return "\(rx.emojiType) \(FeishuReactionCatalog.glyph(for: rx.emojiType))×\(rx.count)\(selfTag)"
            }.joined(separator: "、")
            lines.append("")
            lines.append("最后一条消息已有同事表态：\(summary)（你本人已经点过的表情不要重复推荐；若适合跟队可优先考虑同事已点的安全表情）。")
        }
        lines.append("")
        lines.append("请为最后一条消息挑选最贴切的表情表态（仅输出 JSON 的 reactions 数组）。")
        return lines.joined(separator: "\n")
    }

    public static func buildReplyUserPrompt(
        chatName: String,
        messages: [ChatMessage],
        axVisibleFallback: [String],
        hasVisualAttachment: Bool,
        isLastMessageFromSelf: Bool = false,
        isThread: Bool = false
    ) -> String {
        var lines: [String] = []
        let cleanTitle = chatName.isEmpty ? (isThread ? "飞书话题 (Thread)" : "未命名会话") : chatName
        lines.append("当前会话：\(cleanTitle)\(isThread ? " [飞书话题 Thread]" : "")")
        if isThread {
            lines.append("（当前处于飞书话题 Thread 内，以下记录为该话题的原始主消息及回复串，请紧扣本话题上下文给出简短、精准的回复。）")
        }
        if hasVisualAttachment {
            lines.append("（附带了当前飞书聊天区底部截图，请结合图中的图片、表格或卡片内容一起理解最新上下文。）")
        }
        lines.append("")
        lines.append("近期对话记录（按时间正序）：")

        if !messages.isEmpty {
            for msg in messages.suffix(15) {
                let sender = msg.senderName.isEmpty ? "成员" : msg.senderName
                let body = msg.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let clipped: String
                if body.count > 260 {
                    // For AX fallback blobs, keep the tail (newest messages) instead of head-truncating old lines
                    clipped = msg.id.hasPrefix("ax-")
                        ? "…" + String(body.suffix(260))
                        : String(body.prefix(260)) + "…"
                } else {
                    clipped = body
                }
                lines.append("[\(sender)]: \(clipped.isEmpty ? "[\(msg.msgType)]" : clipped)")
            }
        } else {
            let cleanFallback = AXTextCleaner.filterRealMessageLines(axVisibleFallback, chatName: chatName)
            if !cleanFallback.isEmpty {
                lines.append(contentsOf: cleanFallback.suffix(12))
            } else {
                lines.append("（暂无历史文本，请结合截图或会话名给出礼貌简短的切入回复）")
            }
        }

        if isLastMessageFromSelf {
            lines.append("")
            lines.append("（注：上一条消息是你本人之前发出的，你现在主动唤出了补充建议；请结合语境给出 3 条自然的补充说明、跟进追问或承接下一句的简短口语回复，不要重复自己刚说过的话。）")
        }

        lines.append("")
        lines.append("请生成 3 条最贴合当前语境的简短候选回复。")
        return lines.joined(separator: "\n")
    }

    public static func buildContinuationSystemInstruction(owner: OwnerProfile) -> String {
        buildContinuationSystemInstruction(owner: owner, styleSamples: [], chatToneNote: nil)
    }

    public static func buildContinuationSystemInstruction(
        owner: OwnerProfile,
        styleSamples: [String],
        chatToneNote: String? = nil
    ) -> String {
        let name = owner.selfName.isEmpty ? "用户本人" : owner.selfName
        let cleanSamples = PromptPolicy.cleanStringList(styleSamples, limit: 6, maxLen: 50)
        var lines: [String] = [
            "你是一个极简输入续写助手，帮 \(name) 在飞书输入框中顺畅补完半句话。",
        ]
        if !cleanSamples.isEmpty {
            lines.append("本人常用口吻参考：\(cleanSamples.joined(separator: " / "))")
        }
        if let note = chatToneNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append("当前会话语气备注：\(note)")
        }
        lines.append(contentsOf: [
            "规则：",
            "1. 只输出需要追加在已输入草稿**后面**的续写片段，绝不重复用户已经打出来的字。",
            "2. 续写长度控制在 20 个字以内，口语自然，无标点冗余或大模型套话。",
            "3. 如果草稿已经很完整不需要续写，返回空字符串。",
        ])
        return lines.joined(separator: "\n")
    }

    public static func buildContinuationUserPrompt(
        chatName: String,
        messages: [ChatMessage],
        draftText: String
    ) -> String {
        var lines: [String] = ["会话：\(chatName)"]
        if !messages.isEmpty {
            lines.append("最近几句上下文：")
            for msg in messages.suffix(6) {
                let sender = msg.senderName.isEmpty ? "成员" : msg.senderName
                let body = msg.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append("[\(sender)]: \(String(body.prefix(160)))")
            }
        }
        lines.append("")
        lines.append("用户已输入的未发送草稿：「\(draftText)」")
        lines.append("请只返回紧接在草稿末尾的续写文字（continuation 字段）。")
        return lines.joined(separator: "\n")
    }
}
