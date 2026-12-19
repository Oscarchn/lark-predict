import AppKit
import Foundation
import LarkPredictCore
import SwiftUI

private enum EvolutionTab: Hashable {
    case overview
    case backlog
    case policy
}

struct StrategyEvolutionView: View {
    @Environment(\.colorScheme) private var colorScheme
    let coordinator: PredictionCoordinator

    @State private var selectedTab: EvolutionTab = .overview
    @State private var isViewVisible = false
    @State private var status = AppStatusSnapshot(
        running: true,
        enabled: true,
        mockMode: false,
        mainProvider: "gemini",
        model: "gemini-4-hydrogen",
        continuationModel: "gemini-3.5-flash-lite",
        decisionModel: "gemini-decision-1",
        decisionFastReactionsEnabled: true,
        decisionSemanticGradingEnabled: true,
        accessibilityTrusted: false,
        screenRecordingTrusted: false,
        eventTapActive: false,
        keychainReady: false,
        openRouterKeychainReady: false,
        openRouterBaseURL: LarkPredictConfig.defaultOpenRouterBaseURL,
        openRouterReasoningEffort: "low",
        larkFrontmost: false,
        currentChatName: "",
        lastLatencyMs: nil,
        lastStageTimings: nil,
        cacheCount: 0,
        visualFallbackEnabled: true,
        typingContinuationEnabled: true,
        shiftClickSendEnabled: false,
        adoptAction: "fill",
        whitelistOnly: true,
        allowedChats: [],
        currentChatAllowed: false,
        lastObservedChatName: "",
        lastContextSource: "",
        overlayVisible: false,
        overlayState: "hidden",
        activePolicyVersion: 1,
        shortReplyHitRate: 0,
        longFormRatio: 0,
        reconciledSamples: 0,
        newSamplesSinceEvolution: 0,
        pendingProposalCount: 0,
        isEvolutionRunning: false
    )
    @State private var policy = StrategyPolicy()
    @State private var summary: TelemetrySummary = .empty
    @State private var runs: [StoredEvolutionRun] = []
    @State private var history: [PolicyHistoryEntry] = []
    @State private var noticeMessage: String = ""
    @State private var noticeIsError: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            WashiHairline()

            LiquidGlassTabs(
                options: [
                    .init(id: .overview, title: "总览与提案", icon: "waveform.path.ecg"),
                    .init(id: .backlog, title: "工程需求 Backlog", icon: "wrench.and.screwdriver"),
                    .init(id: .policy, title: "策略与回滚", icon: "clock.arrow.circlepath"),
                ],
                selection: $selectedTab
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let warning = summary.regressionWarning {
                        regressionBanner(warning)
                    }

                    if !noticeMessage.isEmpty {
                        Text(noticeMessage)
                            .font(.caption)
                            .foregroundStyle(
                                noticeIsError
                                    ? LiquidGlassTokens.terracotta(for: colorScheme)
                                    : LiquidGlassTokens.moss(for: colorScheme)
                            )
                            .padding(.horizontal, 4)
                    }

                    switch selectedTab {
                    case .overview:
                        metricsSection
                        scoreboardSection
                        pendingProposalsSection
                    case .backlog:
                        backlogSection
                    case .policy:
                        activePolicySection
                        historySection
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 640)
        .background(WashiGlassCanvas())
        .tint(LiquidGlassTokens.moss(for: colorScheme))
        .onAppear {
            isViewVisible = true
            reloadAll()
        }
        .onDisappear {
            isViewVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .larkPredictStateDidChange)) { _ in
            if isViewVisible {
                reloadAll()
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            WashiBearAvatar(size: 42)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("策略进化中心")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    Text("v\(policy.version)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                }
                WashiMicroLabel(text: "GEMINI 4 NEON · STRATEGY EVOLUTION")
                Text("Neon 仅做离线诊断、提出 A 类策略调参（需你确认）与 B 类工程需求（写入 Backlog）。")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                    .padding(.top, 1)
            }
            Spacer()
            LiquidGlassActionDroplet(
                title: "让 Neon 立刻体检",
                runningTitle: "Neon 诊断中…",
                systemImage: "sparkles",
                isRunning: status.isEvolutionRunning
            ) {
                runDiagnosis()
            }
        }
    }

    private func regressionBanner(_ warning: PolicyRegressionWarning) -> some View {
        let terracotta = LiquidGlassTokens.terracotta(for: colorScheme)
        return LiquidGlassCard {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(terracotta)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检测到策略表现回退")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(terracotta)
                    Text(warning.message)
                        .font(.caption)
                        .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                }
                Spacer()
                Button("一键回滚至 v\(warning.previousVersion)") {
                    performRollback(toVersion: warning.previousVersion)
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true, tint: terracotta))
            }
        }
    }

    private var metricsSection: some View {
        let terracotta = LiquidGlassTokens.terracotta(for: colorScheme)
        let hasRegression = (summary.regressionWarning != nil)

        return LiquidGlassCard(
            "近 14 天真实反馈闭环",
            subtitle: "只点选、未核实发送不算命中。长文和表情单独统计。",
            microLabel: "TELEMETRY · WEIGHT GAUGE"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Signature 4-column Washi Bauhaus WEIGHT GAUGE strip
                HStack(alignment: .top, spacing: 14) {
                    gaugeColumn(
                        micro: "HIT RATE",
                        title: "核实命中率",
                        value: "\(Int((summary.shortReplyHitRate * 100).rounded()))%",
                        ratio: summary.shortReplyHitRate,
                        detail: "域内 \(summary.inScopeReplyCount) · 精命 \(summary.exactHits) · 微调 \(summary.editedHits)",
                        gaugeTint: hasRegression ? terracotta : nil
                    )
                    verticalHairline
                    gaugeColumn(
                        micro: "ADOPTION",
                        title: "采纳率",
                        value: "\(Int((summary.pillAdoptionRate * 100).rounded()))%",
                        ratio: summary.pillAdoptionRate,
                        detail: "含长文种子 \(summary.assistedSeeds) · 核对 \(summary.reconciledTotal)"
                    )
                    verticalHairline
                    gaugeColumn(
                        micro: "ESSAY SHIELD",
                        title: "小作文隔离",
                        value: "\(Int((summary.longFormRatio * 100).rounded()))%",
                        ratio: summary.longFormRatio,
                        detail: "独立长文 \(summary.longFormOutOfScope) · 起手 \(summary.assistedSeeds)"
                    )
                    verticalHairline
                    gaugeColumn(
                        micro: "NO REPLY",
                        title: "没回复率",
                        value: "\(Int((summary.noReplyRate * 100).rounded()))%",
                        ratio: summary.noReplyRate,
                        detail: "关闭 \(summary.explicitDismisses) · 无视 \(summary.silentIgnores)"
                    )
                }

                WashiHairline()

                // Secondary Reaction metrics row
                HStack(spacing: 12) {
                    compactKpiBox(
                        micro: "REACTIONS",
                        title: "表态水滴采纳率",
                        value: "\(Int((summary.reactionAdoptionRate * 100).rounded()))%",
                        subtitle: "展示 \(summary.reactionShownCount) · 命中 \(summary.reactionHits) · 撤销 \(summary.reactionUndoneCount)"
                    )
                    compactKpiBox(
                        micro: "MISSED / WRONG",
                        title: "表情漏召回 / 选错",
                        value: "\(summary.reactionMissedOpportunities) / \(summary.reactionWrongEmojis)",
                        subtitle: "未出水滴手点表态 / 表情偏差"
                    )
                    let topEmojis = summary.userEmojiHistogram
                        .sorted { $0.value > $1.value }
                        .prefix(4)
                        .map { "\(FeishuReactionCatalog.glyph(for: $0.key))×\($0.value)" }
                        .joined(separator: " ")
                    compactKpiBox(
                        micro: "TOP EMOJIS",
                        title: "高频手点表情",
                        value: topEmojis.isEmpty ? "暂无" : topEmojis,
                        subtitle: "统计自未出水滴或命中表态"
                    )
                }

                if summary.avgLatencyMs > 0 {
                    WashiHairline()
                    HStack(spacing: 8) {
                        Text("平均耗时")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                        Text(formatStageLatencyLine(summary))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                        Spacer()
                    }
                }

                if !summary.perChatStats.isEmpty {
                    WashiHairline()
                    Text("各会话短句表现（Top \(min(6, summary.perChatStats.count))）：")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    ForEach(summary.perChatStats.prefix(6)) { stat in
                        HStack {
                            Text(stat.chatName)
                                .font(.caption)
                                .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                .lineLimit(1)
                            Spacer()
                            Text("展示 \(stat.totalShown) · 短句命中 \(Int((stat.shortHitRate * 100).rounded()))% · 长文隔离 \(stat.longFormOutOfScope)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                        }
                    }
                }
            }
        }
    }

    private var scoreboardSection: some View {
        LiquidGlassCard("版本成绩单", subtitle: "近 14 天已核对展示，按最近可评估的旧版对比。核实命中 = 命中数 / 短句数。",
                        microLabel: "POLICY SCOREBOARD") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    ForEach(["版本", "生效", "展示", "没回复率", "核实命中", "采纳率", "主模型", "结论"], id: \.self) {
                        Text($0).fontWeight(.semibold)
                    }
                }
                .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                ForEach(summary.versionScoreboard) { row in
                    GridRow {
                        Text("v\(row.version)").fontWeight(.semibold)
                        Text(row.date.map { Self.scoreDate.string(from: $0) } ?? "—")
                        Text("\(row.impressions)")
                        Text(row.impressions == 0 ? "—" : row.noReplyRate.formatted(.percent.precision(.fractionLength(0))))
                        Text("\(row.verifiedHits)/\(row.inScope)")
                        Text(row.impressions == 0 ? "—" : row.adoptionRate.formatted(.percent.precision(.fractionLength(0))))
                        Text(row.dominantModel.isEmpty ? "—" : row.dominantModel)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(row.dominantModel)
                        Text(conclusion(row))
                            .foregroundStyle(row.conclusion == .worse ? LiquidGlassTokens.terracotta(for: colorScheme)
                                             : LiquidGlassTokens.ink(for: colorScheme))
                    }
                    .help(scoreDetail(row))
                }
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
        }
    }

    private static let scoreDate: DateFormatter = {
        let format = DateFormatter()
        format.timeZone = TimeZone(identifier: "America/Los_Angeles")
        format.dateFormat = "MM/dd"
        return format
    }()

    private func conclusion(_ row: VersionScore) -> String {
        switch row.conclusion {
        case .insufficient: return row.evaluable ? "基准版" : "样本不足"
        case .modelChanged: return "模型不同"
        case .better: return "改善"
        case .worse: return "下降"
        case .flat: return "持平"
        }
    }

    private func scoreDetail(_ row: VersionScore) -> String {
        let gates = row.gateSuppressed.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ")
        let comparison = row.comparedTo.map { "对比 v\($0) · " } ?? ""
        return "\(comparison)点选未核实 \(row.selectedUnverified) · 拦截 \(gates.isEmpty ? "0" : gates)"
    }

    private var verticalHairline: some View {
        Rectangle()
            .fill(LiquidGlassTokens.hairline(for: colorScheme))
            .frame(width: 1)
            .padding(.vertical, 2)
    }

    private func gaugeColumn(
        micro: String,
        title: String,
        value: String,
        ratio: Double,
        detail: String,
        gaugeTint: Color? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            WashiMicroLabel(text: micro)
            Text(value)
                .font(.system(size: 21, weight: .bold, design: .monospaced))
                .foregroundStyle(gaugeTint ?? LiquidGlassTokens.ink(for: colorScheme))
            WashiCapsuleGauge(ratio: ratio, height: 9, tint: gaugeTint)
                .padding(.vertical, 2)
            Text("\(title) · \(detail)")
                .font(.system(size: 10.5))
                .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactKpiBox(micro: String, title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            WashiMicroLabel(text: micro)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                .lineLimit(1)
            Text("\(title) · \(subtitle)")
                .font(.caption2)
                .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(LiquidGlassTokens.track(for: colorScheme).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LiquidGlassTokens.hairline(for: colorScheme), lineWidth: 0.75)
        )
    }

    private func runDiagnosis() {
        noticeMessage = ""
        Task {
            await coordinator.reconcilePendingNow()
            if let run = await coordinator.runStrategyEvolutionNow(triggerReason: "manual-ui") {
                noticeIsError = run.proposalStatus == "invalid"
                noticeMessage = "体检完成：\(run.summary)"
            } else if let err = coordinator.lastEvolutionError {
                noticeIsError = true
                noticeMessage = err
            }
            reloadAll()
        }
    }

    private var sampleProgress: String {
        let score = summary.versionScoreboard.first { $0.version == policy.version }
        if score?.evaluable == true { return "v\(policy.version) 已可评估。两次自动体检至少间隔 20 小时。" }
        let missingReplies = max(0, coordinator.config.evolutionMinInScopePerVersion - (score?.inScope ?? 0))
        let missingShows = max(0, coordinator.config.evolutionMinImpressionsPerVersion - (score?.impressions ?? 0))
        return "v\(policy.version) 还差 \(missingReplies) 条短句或 \(missingShows) 次已核对展示。满 7 天且已有 10 次展示也可体检，样本不足仅供参考。"
    }

    private var pendingProposalsSection: some View {
        let pendingRuns = runs.filter { ["pending", "invalid"].contains($0.proposalStatus) && ($0.report?.policyProposal?.shouldUpdate ?? false) }
        let moss = LiquidGlassTokens.moss(for: colorScheme)
        let ochre = LiquidGlassTokens.ochre(for: colorScheme)

        return LiquidGlassCard(
            "A 类策略提案（\(pendingRuns.count)）",
            microLabel: "PROPOSAL REVIEW"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if pendingRuns.isEmpty {
                    Text("当前没有待审批的调参提案。\(sampleProgress)")
                        .font(.caption)
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                } else {
                    ForEach(pendingRuns) { run in
                        if let proposal = run.report?.policyProposal {
                            let review = StrategyExpertEngine.validateProposalStructure(proposal, current: policy, allowLegacy: true,
                                                                                        sampleSufficient: run.report?.insufficientSample != true)
                            let invalid = run.proposalStatus == "invalid" || !review.valid || (proposal.changes != nil && run.policyVersion != policy.version)
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Text("来源诊断：\(Self.shortDate(run.createdAt))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                    LiquidGlassBadge(text: "信心 \(proposal.confidence)", color: ochre)
                                    Spacer()
                                    Text("预期：\(proposal.expectedLift)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(moss)
                                }
                                if invalid {
                                    Text("不能批准：\(review.errors.isEmpty ? "提案已失效，请重新体检" : review.errors.joined(separator: "；"))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(LiquidGlassTokens.terracotta(for: colorScheme))
                                }
                                let consistencyWarnings = proposal.changes == nil ? StrategyExpertEngine.validateProposalConsistency(proposal) : []
                                if !consistencyWarnings.isEmpty {
                                    Text("补丁核对提醒：\(consistencyWarnings.joined(separator: "；"))")
                                        .font(.caption2)
                                        .foregroundStyle(ochre)
                                }
                                if !review.differences.isEmpty {
                                    Text(review.rationale)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(LiquidGlassTokens.track(for: colorScheme).opacity(0.65))
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                DisclosureGroup("Neon 补充说明") {
                                    Text(proposal.rationale)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .font(.caption)
                                HStack {
                                    Button("批准并热更新策略") {
                                        switch coordinator.approveProposal(runId: run.runId) {
                                        case .success(let updated):
                                            noticeIsError = false
                                            noticeMessage = "已热更新至策略 v\(updated.version)"
                                        case .failure(let err):
                                            noticeIsError = true
                                            noticeMessage = err.localizedDescription
                                        }
                                        reloadAll()
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                                    .disabled(invalid)
                                    if invalid {
                                        Button("让 Neon 重新体检") { runDiagnosis() }
                                            .disabled(status.isEvolutionRunning)
                                    }

                                    Button("忽略此提案") {
                                        coordinator.dismissProposal(runId: run.runId)
                                        reloadAll()
                                    }
                                    .buttonStyle(LiquidGlassButtonStyle())

                                    Spacer()
                                    Button("查看完整报告") {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: run.reportPath))
                                    }
                                    .buttonStyle(.link)
                                }
                            }
                            .padding(12)
                            .background(LiquidGlassTokens.paper(for: colorScheme).opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(LiquidGlassTokens.ink(for: colorScheme).opacity(0.72), lineWidth: 1.15)
                            )
                        }
                    }
                }
            }
        }
    }

    private var backlogSection: some View {
        let recentReqs = runs.prefix(5).flatMap { $0.report?.engineeringRequirements ?? [] }
        let terracotta = LiquidGlassTokens.terracotta(for: colorScheme)
        let ink2 = LiquidGlassTokens.inkSecondary(for: colorScheme)

        return LiquidGlassCard("B 类工程需求（Neon 提需 → 研发排期）", microLabel: "ENGINEERING BACKLOG") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("共 \(recentReqs.count) 条近期需求记录（已写入本地 Backlog）")
                        .font(.caption)
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    Spacer()
                    Button("打开 backlog.md") {
                        NSWorkspace.shared.open(coordinator.backlogFileURL)
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
                if recentReqs.isEmpty {
                    Text("暂无 B 类工程需求。当发现 Prompt 无法解决的上下文/UI/抓屏盲区时，Neon 会在这里列单。")
                        .font(.caption)
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                } else {
                    ForEach(Array(recentReqs.prefix(8).enumerated()), id: \.element.id) { idx, req in
                        if idx > 0 { WashiHairline() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                LiquidGlassBadge(text: req.priority, color: req.priority == "P0" ? terracotta : ink2)
                                Text(req.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                Text("· \(req.targetArea)")
                                    .font(.caption2)
                                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                            }
                            Text(req.problemEvidence)
                                .font(.caption2)
                                .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                                .lineLimit(2)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    private var activePolicySection: some View {
        LiquidGlassCard(
            "当前生效策略快照",
            subtitle: "版本 v\(policy.version) · \(policy.updatedBy)",
            microLabel: "ACTIVE POLICY"
        ) {
            VStack(alignment: .leading, spacing: 7) {
                Text("说明：\(policy.rationale)")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                Text("自动安静：\(policy.triggerPolicy.quietModeEnabled ? "开" : "关") · 连续关闭 \(policy.triggerPolicy.quietAfterDismisses) 次或无视 \(policy.triggerPolicy.quietAfterIgnores) 次")
                    .font(.caption)
                Text("冷却 \(Int(policy.triggerPolicy.cooldownSeconds))s · 上下文 \(policy.triggerPolicy.minContextMessages)-\(policy.triggerPolicy.maxContextMessages) 条 · 仅 @ 我时群弹=\(policy.triggerPolicy.suppressInGroupUnlessMentioned ? "开" : "关") · 短句上限 \(policy.promptPolicy.maxReplyChars) 字（硬上限 35） · 截屏兜底=\(policy.triggerPolicy.visualFallbackMode.rawValue)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                let prefGlyphs = policy.reactionPolicy.preferredEmojis
                    .prefix(5)
                    .map { FeishuReactionCatalog.glyph(for: $0) }
                    .joined(separator: " ")
                Text("表情水滴=\(policy.reactionPolicy.enabled ? "开" : "关") · 灵敏度=\(policy.reactionPolicy.sensitivity.rawValue) · 上限 \(policy.reactionPolicy.maxReactions) 个 · 偏好 \(prefGlyphs.isEmpty ? "默认" : prefGlyphs)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                HStack {
                    Spacer()
                    Button("打开 policy.json") {
                        NSWorkspace.shared.open(coordinator.policyStore.policyURL)
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
            }
        }
    }

    private var historySection: some View {
        let moss = LiquidGlassTokens.moss(for: colorScheme)
        let muted = LiquidGlassTokens.inkMuted(for: colorScheme)

        return LiquidGlassCard("策略版本历史与一键回滚", microLabel: "VERSION HISTORY") {
            VStack(alignment: .leading, spacing: 8) {
                if history.isEmpty {
                    Text("暂无历史版本。")
                        .font(.caption)
                        .foregroundStyle(muted)
                } else {
                    ForEach(Array(history.prefix(6).enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { WashiHairline() }
                        HStack {
                            LiquidGlassBadge(text: "v\(item.version)", color: item.version == policy.version ? moss : muted)
                            Text(item.updatedBy)
                                .font(.caption2)
                                .foregroundStyle(muted)
                            Text("· \(item.rationale)")
                                .font(.caption)
                                .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                .lineLimit(1)
                            Spacer()
                            if item.version != policy.version {
                                Button("回滚到 v\(item.version)") {
                                    performRollback(toVersion: item.version)
                                }
                                .buttonStyle(LiquidGlassButtonStyle())
                            } else {
                                Text("当前生效")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(moss)
                            }
                        }
                    }
                }
            }
        }
    }

    private func performRollback(toVersion version: Int?) {
        switch coordinator.rollbackPolicy(toVersion: version) {
        case .success(let restored):
            noticeIsError = false
            noticeMessage = "已回滚并生成策略 v\(restored.version)"
        case .failure(let err):
            noticeIsError = true
            noticeMessage = err.localizedDescription
        }
        reloadAll()
    }

    private func formatStageLatencyLine(_ s: TelemetrySummary) -> String {
        func sec(_ ms: Int) -> String {
            ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000.0) : "\(ms)ms"
        }
        var parts: [String] = ["总 \(sec(s.avgLatencyMs))"]
        if s.avgContextMs > 0 { parts.append("读上下文 \(sec(s.avgContextMs))") }
        if s.avgVisualMs > 0 { parts.append("截图 \(sec(s.avgVisualMs))") }
        if s.avgLlmMs > 0 { parts.append("生成 \(sec(s.avgLlmMs))") }
        if s.avgReactionMs > 0 { parts.append("表情 \(sec(s.avgReactionMs))") }
        return parts.joined(separator: " · ")
    }

    private static func shortDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "America/Los_Angeles")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    private func reloadAll() {
        status = coordinator.statusSnapshot()
        policy = coordinator.activePolicy
        summary = coordinator.telemetrySummary
        runs = coordinator.evolutionRuns
        history = coordinator.policyHistory
    }
}
