import Foundation

public enum EvolutionGate {
    public static func canAutoRun(score: VersionScore?, effectiveSince: Date, hasPendingProposal: Bool,
                                  lastAutoRun: Date?, now: Date = Date()) -> Bool {
        guard !hasPendingProposal, let score else { return false }
        if let lastAutoRun, now.timeIntervalSince(lastAutoRun) < 20 * 3600 { return false }
        return score.evaluable || (now.timeIntervalSince(effectiveSince) >= 7 * 86400 && score.impressions >= 10)
    }
}

public struct VersionScore: Codable, Equatable, Sendable, Identifiable {
    public enum Conclusion: String, Codable, Sendable {
        case better, worse, flat, insufficient, modelChanged
    }

    public var id: Int { version }
    public let version: Int
    public let date: Date?
    public let impressions: Int
    public let noReplyRate: Double
    public let verifiedHits: Int
    public let inScope: Int
    public let adoptionRate: Double
    public let selectedUnverified: Int
    public let gateSuppressed: [String: Int]
    public let dominantModel: String
    public let evaluable: Bool
    public let comparedTo: Int?
    public let conclusion: Conclusion

    public var verifiedHitRate: Double { Double(verifiedHits) / Double(max(1, inScope)) }

    struct Counts {
        var date: Date?
        var impressions = 0
        var noReply = 0
        var hits = 0
        var inScope = 0
        var adopted = 0
        var unverified = 0
        var models: [String: Int] = [:]
        var gates: [String: Int] = [:]

        mutating func add(outcome: ReplyOutcome, model: String, shownAt: Date) {
            date = min(date ?? shownAt, shownAt)
            guard outcome != .superseded, outcome != .unverifiable else { return }
            models[model, default: 0] += 1
            guard outcome.isReconciled else { return }
            impressions += 1
            if outcome.isShortReplyInScope { inScope += 1 }
            switch outcome {
            case .exactHit, .editedHit: hits += 1; adopted += 1
            case .assistedSeed, .reactionHit: adopted += 1
            case .silentIgnore, .explicitDismiss: noReply += 1
            case .selectedUnverified: unverified += 1
            default: break
            }
        }
    }

    static func scoreboard(_ versions: [Int: Counts], minInScope: Int, minImpressions: Int) -> [VersionScore] {
        var rows: [VersionScore] = []
        var baseline: VersionScore?
        for version in versions.keys.sorted() {
            guard let counts = versions[version] else { continue }
            let model = counts.models.keys.sorted().max { counts.models[$0, default: 0] < counts.models[$1, default: 0] } ?? ""
            let denominator = Double(max(1, counts.impressions))
            let adoption = Double(counts.adopted) / denominator
            let noReply = Double(counts.noReply) / denominator
            let ready = counts.inScope >= max(1, minInScope) || counts.impressions >= max(1, minImpressions)
            let conclusion: Conclusion
            if ready, let baseline {
                if model != baseline.dominantModel {
                    conclusion = .modelChanged
                } else if adoption >= baseline.adoptionRate && noReply <= baseline.noReplyRate
                            && (adoption > baseline.adoptionRate || noReply < baseline.noReplyRate) {
                    conclusion = .better
                } else if adoption <= baseline.adoptionRate && noReply >= baseline.noReplyRate
                            && (adoption < baseline.adoptionRate || noReply > baseline.noReplyRate) {
                    conclusion = .worse
                } else {
                    conclusion = .flat
                }
            } else {
                conclusion = .insufficient
            }
            let row = VersionScore(version: version, date: counts.date, impressions: counts.impressions,
                                   noReplyRate: noReply, verifiedHits: counts.hits, inScope: counts.inScope,
                                   adoptionRate: adoption, selectedUnverified: counts.unverified,
                                   gateSuppressed: counts.gates, dominantModel: model, evaluable: ready,
                                   comparedTo: baseline?.version, conclusion: conclusion)
            rows.append(row)
            if ready { baseline = row }
        }
        return rows.reversed()
    }

    func regression(against previous: VersionScore) -> PolicyRegressionWarning? {
        guard evaluable, previous.evaluable, dominantModel == previous.dominantModel,
              inScope > 0, previous.inScope > 0,
              10 * (previous.verifiedHits * inScope - verifiedHits * previous.inScope) > inScope * previous.inScope
        else { return nil }
        let currentPct = Int((verifiedHitRate * 100).rounded())
        let previousPct = Int((previous.verifiedHitRate * 100).rounded())
        return PolicyRegressionWarning(
            currentVersion: version, previousVersion: previous.version,
            currentHitRate: verifiedHitRate, previousHitRate: previous.verifiedHitRate,
            currentSamples: inScope, previousSamples: previous.inScope,
            message: "策略 v\(version) 核实命中率（\(currentPct)%，\(inScope) 条）较 v\(previous.version)（\(previousPct)%，\(previous.inScope) 条）下降超过 10 个百分点，建议回滚。"
        )
    }
}
