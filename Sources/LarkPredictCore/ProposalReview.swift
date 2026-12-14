import Foundation

public struct ProposalReview {
    public let candidate: StrategyPolicy
    public let differences: [String]
    public let errors: [String]
    public var valid: Bool { errors.isEmpty && !differences.isEmpty }
    public var rationale: String { differences.joined(separator: "\n") }
}

extension StrategyExpertEngine {
    private struct Difference {
        let field: String
        let subField: String?
        let label: String
        let old: String
        let new: String
    }

    private static func differences(from old: StrategyPolicy, to new: StrategyPolicy) -> [Difference] {
        var result: [Difference] = []
        func compare<T: Equatable>(_ name: String, _ before: T, _ after: T, chatId: String? = nil) {
            guard before != after else { return }
            let field = chatId.map { "perChatOverrides[\($0)]" } ?? name
            let label = chatId.map { id in
                let title = new.perChatOverrides[id]?.chatName ?? old.perChatOverrides[id]?.chatName ?? ""
                return "\(title) [\(id)].\(name)"
            } ?? name
            result.append(.init(field: field, subField: chatId == nil ? nil : name, label: label, old: String(describing: before), new: String(describing: after)))
        }
        let a = old.triggerPolicy, b = new.triggerPolicy
        compare("cooldownSeconds", a.cooldownSeconds, b.cooldownSeconds)
        compare("minContextMessages", a.minContextMessages, b.minContextMessages)
        compare("maxContextMessages", a.maxContextMessages, b.maxContextMessages)
        compare("suppressInGroupUnlessMentioned", a.suppressInGroupUnlessMentioned, b.suppressInGroupUnlessMentioned)
        compare("quietModeEnabled", a.quietModeEnabled, b.quietModeEnabled)
        compare("quietAfterDismisses", a.quietAfterDismisses, b.quietAfterDismisses)
        compare("quietAfterIgnores", a.quietAfterIgnores, b.quietAfterIgnores)
        compare("visualFallbackMode", a.visualFallbackMode.rawValue, b.visualFallbackMode.rawValue)
        let p = old.promptPolicy, q = new.promptPolicy
        compare("maxReplyChars", p.maxReplyChars, q.maxReplyChars)
        compare("toneDirectives", p.toneDirectives, q.toneDirectives)
        compare("avoidPhrases", p.avoidPhrases, q.avoidPhrases)
        compare("intentPresets", p.intentPresets, q.intentPresets)
        compare("extraStyleSamples", p.extraStyleSamples, q.extraStyleSamples)
        let r = old.reactionPolicy, s = new.reactionPolicy
        compare("reactionEnabled", r.enabled, s.enabled)
        compare("alwaysShowReactions", r.alwaysShow, s.alwaysShow)
        compare("reactionSensitivity", r.sensitivity.rawValue, s.sensitivity.rawValue)
        compare("maxReactions", r.maxReactions, s.maxReactions)
        compare("preferredReactionEmojis", r.preferredEmojis, s.preferredEmojis)
        compare("reactionTriggerHints", r.triggerHints, s.triggerHints)
        for id in Set(old.perChatOverrides.keys).union(new.perChatOverrides.keys).sorted() {
            let x = old.perChatOverrides[id] ?? .init(), y = new.perChatOverrides[id] ?? .init()
            guard x != y else { continue }
            if x.maxReplyChars != y.maxReplyChars {
                compare("maxReplyChars", x.maxReplyChars ?? p.maxReplyChars, y.maxReplyChars ?? q.maxReplyChars, chatId: id)
            }
            if x.maxContextMessages != y.maxContextMessages {
                compare("maxContextMessages", max(a.minContextMessages, x.maxContextMessages ?? a.maxContextMessages),
                        max(b.minContextMessages, y.maxContextMessages ?? b.maxContextMessages), chatId: id)
            }
            if x.suppressInGroupUnlessMentioned != y.suppressInGroupUnlessMentioned {
                compare("suppressInGroupUnlessMentioned", x.suppressInGroupUnlessMentioned ?? a.suppressInGroupUnlessMentioned,
                        y.suppressInGroupUnlessMentioned ?? b.suppressInGroupUnlessMentioned, chatId: id)
            }
            if x.quietModeEnabled != y.quietModeEnabled {
                compare("quietModeEnabled", x.quietModeEnabled ?? a.quietModeEnabled, y.quietModeEnabled ?? b.quietModeEnabled, chatId: id)
            }
            if x.reactionSensitivity != y.reactionSensitivity {
                compare("reactionSensitivity", (x.reactionSensitivity ?? r.sensitivity).rawValue,
                        (y.reactionSensitivity ?? s.sensitivity).rawValue, chatId: id)
            }
            compare("toneNote", x.toneNote ?? "无", y.toneNote ?? "无", chatId: id)
            compare("extraAvoidPhrases", x.extraAvoidPhrases, y.extraAvoidPhrases, chatId: id)
            compare("preferredEmojis", x.preferredEmojis, y.preferredEmojis, chatId: id)
        }
        return result
    }

    static func changedFields(from old: StrategyPolicy, to new: StrategyPolicy) -> [String] {
        differences(from: old, to: new).map(\.label)
    }

    public static func validateProposalStructure(_ proposal: PolicyProposal, current: StrategyPolicy,
                                                 allowLegacy: Bool = false, sampleSufficient: Bool = true) -> ProposalReview {
        let candidate = applyProposal(proposal, to: current)
        let diff = differences(from: current.sanitized(), to: candidate)
        var errors: [String] = proposal.editAssemblyErrors ?? []
        if !sampleSufficient { errors.append("样本不足，仅供参考，shouldUpdate 必须为 false") }
        var reasons: [String: String] = [:]
        if !proposal.shouldUpdate || diff.isEmpty { errors.append("没有实际生效的字段变更") }
        if let patch = proposal.patch, let changes = proposal.changes {
            let data = try? JSONEncoder().encode(patch)
            let dictionary = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            var supplied = Set(dictionary.keys)
            supplied.remove("perChatOverrides")
            for item in patch.perChatOverrides ?? [] {
                let id = item.chatId.trimmingCharacters(in: .whitespacesAndNewlines)
                if id.isEmpty || !supplied.insert("perChatOverrides[\(id)]").inserted {
                    errors.append("单会话覆盖必须提供唯一 chatId")
                } else {
                    if item.maxReplyChars != nil { supplied.insert("perChatOverrides[\(id)].maxReplyChars") }
                    if item.suppressInGroupUnlessMentioned != nil { supplied.insert("perChatOverrides[\(id)].suppressInGroupUnlessMentioned") }
                    if item.quietModeEnabled != nil { supplied.insert("perChatOverrides[\(id)].quietModeEnabled") }
                    if item.maxContextMessages != nil { supplied.insert("perChatOverrides[\(id)].maxContextMessages") }
                    if item.toneNote != nil { supplied.insert("perChatOverrides[\(id)].toneNote") }
                    if item.extraAvoidPhrases != nil { supplied.insert("perChatOverrides[\(id)].extraAvoidPhrases") }
                    if item.reactionSensitivity != nil { supplied.insert("perChatOverrides[\(id)].reactionSensitivity") }
                    if item.preferredEmojis != nil { supplied.insert("perChatOverrides[\(id)].preferredEmojis") }
                }
            }
            for change in changes {
                let id = change.chatId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let sub = change.chatField?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let key: String
                if id.isEmpty {
                    key = change.field
                } else if sub.isEmpty {
                    key = "\(change.field)[\(id)]"
                } else {
                    key = "\(change.field)[\(id)].\(sub)"
                }
                guard supplied.contains(key) else {
                    errors.append("changes 声明了 \(key)，但 patch 未提供")
                    continue
                }
                let reason = change.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                if reason.isEmpty || reasons[key] != nil { errors.append("\(key) 必须填写一条变更原因") }
                reasons[key] = reason
            }
            var checkedMissing = Set<String>()
            for d in diff {
                let specificKey = d.subField.map { "\(d.field).\($0)" }
                let hasReason = specificKey.flatMap { reasons[$0] } != nil || reasons[d.field] != nil
                if !hasReason {
                    let missingLabel = d.field
                    if checkedMissing.insert(missingLabel).inserted {
                        errors.append("生效字段 \(missingLabel) 缺少对应的 changes")
                    }
                }
            }
            if let mode = patch.visualFallbackMode, VisualFallbackMode(rawValue: mode) == nil {
                errors.append("visualFallbackMode 取值无效")
            }
            for sensitivity in [patch.reactionSensitivity] + (patch.perChatOverrides ?? []).map(\.reactionSensitivity) {
                if let sensitivity, ReactionSensitivity(rawValue: sensitivity) == nil {
                    errors.append("reactionSensitivity 取值无效")
                }
            }
            if candidate.perChatOverrides.count < current.perChatOverrides.count ||
                !Set(current.perChatOverrides.keys).isSubset(of: candidate.perChatOverrides.keys) {
                errors.append("覆盖会话超限，不能删除已有配置")
            }
        } else if (!allowLegacy || proposal.changes != nil) && (proposal.editAssemblyErrors ?? []).isEmpty {
            errors.append("缺少 patch 或 changes")
        }
        let lines = diff.map { d in
            let specificReason = d.subField.flatMap { reasons["\(d.field).\($0)"] }
            let reason = specificReason ?? reasons[d.field] ?? (proposal.changes == nil && allowLegacy ? "旧提案未分项说明" : "缺少原因")
            return "\(d.label)：\(d.old) → \(d.new)｜\(reason)"
        }
        return .init(candidate: candidate, differences: lines, errors: errors)
    }
}
