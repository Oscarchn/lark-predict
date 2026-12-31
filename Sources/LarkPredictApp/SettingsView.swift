import AppKit
import LarkPredictCore
import SwiftUI

enum SettingsTab: String, Hashable {
    case whitelist
    case modelBehavior
    case personalizationEvolution
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: SettingsTab
    @State private var isViewVisible = false
    @State private var config: LarkPredictConfig
    @State private var status: AppStatusSnapshot
    @State private var allowedText: String
    @State private var mutedText: String
    @State private var samplesText: String
    @State private var recentChats: [String]
    @State private var savedNotice: String = ""
    @State private var openRouterKeyInput: String = ""
    @State private var isTestingOpenRouter: Bool = false
    @State private var openRouterNotice: String = ""
    @State private var openRouterNoticeIsError: Bool = false

    private let coordinator: PredictionCoordinator

    init(coordinator: PredictionCoordinator, initialTab: SettingsTab = .whitelist) {
        self.coordinator = coordinator
        let cfg = coordinator.config
        _selectedTab = State(initialValue: initialTab)
        _config = State(initialValue: cfg)
        _status = State(initialValue: coordinator.statusSnapshot())
        _allowedText = State(initialValue: cfg.allowedChats.joined(separator: "\n"))
        _mutedText = State(initialValue: cfg.mutedChats.joined(separator: "\n"))
        _samplesText = State(initialValue: cfg.styleSamples.joined(separator: "\n"))
        _recentChats = State(initialValue: coordinator.recentChatNames)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            WashiHairline()

            LiquidGlassTabs(
                options: [
                    .init(id: .whitelist, title: "白名单与权限", icon: "checkmark.shield"),
                    .init(id: .modelBehavior, title: "模型与交互", icon: "cpu"),
                    .init(id: .personalizationEvolution, title: "个性与进化", icon: "sparkles"),
                ],
                selection: $selectedTab
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedTab {
                    case .whitelist:
                        permissionsSection
                        whitelistSection
                    case .modelBehavior:
                        modelSection
                        openRouterKeySection
                        behaviorSection
                    case .personalizationEvolution:
                        evolutionToggleSection
                        personalizationSection
                    }
                }
                .padding(.bottom, 8)
            }

            WashiHairline()

            footerSection
        }
        .padding(20)
        .frame(width: 590, height: 720)
        .background(WashiGlassCanvas())
        .tint(LiquidGlassTokens.moss(for: colorScheme))
        .onAppear {
            isViewVisible = true
            refreshState()
        }
        .onDisappear {
            isViewVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .larkPredictStateDidChange)) { _ in
            if isViewVisible {
                refreshState(preserveEditors: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .larkPredictSelectSettingsTab)) { note in
            if let raw = note.object as? String, let target = SettingsTab(rawValue: raw) {
                selectedTab = target
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            WashiBearAvatar(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("LarkPredict")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    Text("v\(status.activePolicyVersion)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                }
                WashiMicroLabel(text: "WASHI LIQUID GLASS · PREFERENCES")
                Text("在飞书输入框上方浮出 2–3 条自然短回复，点击或 ⌘1/⌘2/⌘3 无痕填入。")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                    .padding(.top, 1)
            }
            Spacer()
            Toggle("启用预测", isOn: Binding(
                get: { config.enabled },
                set: { val in
                    config.enabled = val
                    coordinator.updateConfig { $0.enabled = val }
                    refreshState(preserveEditors: true)
                }
            ))
            .toggleStyle(.switch)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
        }
    }

    private var permissionsSection: some View {
        let moss = LiquidGlassTokens.moss(for: colorScheme)
        let ochre = LiquidGlassTokens.ochre(for: colorScheme)
        return LiquidGlassCard("权限与就绪状态", microLabel: "01 · PERMISSIONS & KEYS") {
            VStack(alignment: .leading, spacing: 10) {
                permissionRow(
                    title: "辅助功能 (Accessibility)",
                    detail: "用于读取飞书当前会话、定位输入框与无痕粘贴",
                    granted: status.accessibilityTrusted,
                    actionLabel: "打开系统设置"
                ) {
                    coordinator.requestAccessibility()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }

                WashiHairline()

                permissionRow(
                    title: "屏幕录制 (Screen Recording · 可选)",
                    detail: "仅在遇到图片/表格卡片时截取聊天区底部局部图",
                    granted: status.screenRecordingTrusted,
                    actionLabel: "打开系统设置"
                ) {
                    coordinator.screenCapture.requestPermissionIfNeeded()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }

                WashiHairline()

                HStack {
                    Circle()
                        .fill(status.keychainReady ? moss : ochre)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gemini Keychain 密钥 (\(config.keychainService))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                        Text(status.keychainReady ? "已就绪（仅运行时读取，不落地不打印）" : "未在 Keychain 中找到密钥条目")
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    }
                    Spacer()
                    Button("重新检测") {
                        coordinator.refreshPermissions()
                        refreshState(preserveEditors: true)
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }

                WashiHairline()

                HStack {
                    Circle()
                        .fill(status.openRouterKeychainReady ? moss : ochre)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenRouter Keychain 密钥 (\(config.openRouterKeychainService))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                        Text(status.openRouterKeychainReady ? "已存入 Keychain（供 meta/muse-ember-1.1:free 调用）" : "未配置（切到「模型与交互」粘贴即可存入 Keychain）")
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    }
                    Spacer()
                    Button(status.openRouterKeychainReady ? "管理 Key" : "去填入 Key") {
                        selectedTab = .modelBehavior
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: !status.openRouterKeychainReady))
                }
            }
        }
    }

    private var whitelistSection: some View {
        LiquidGlassCard("会话白名单（省 Token）", microLabel: "02 · WHITELIST") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("仅允许白名单内的会话（推荐开启，避免浪费 Token）", isOn: Binding(
                    get: { config.whitelistOnly },
                    set: { val in
                        config.whitelistOnly = val
                        coordinator.updateConfig { $0.whitelistOnly = val }
                        refreshState(preserveEditors: true)
                    }
                ))
                .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))

                if config.whitelistOnly && config.allowedChats.isEmpty {
                    Text("当前白名单为空，不会对任何会话调用模型（0 Token 消耗）。请先切到飞书目标群后在下方一键加入，或手动填写群名/关键词/chat_id。")
                        .font(.caption)
                        .foregroundStyle(LiquidGlassTokens.ochre(for: colorScheme))
                }

                if !recentChats.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("最近打开的飞书会话（点击快速加入 / 移出）：")
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                        ForEach(recentChats.prefix(5), id: \.self) { name in
                            let allowed = coordinator.isChatNameWhitelisted(name)
                            HStack {
                                Text(name)
                                    .font(.caption)
                                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer()
                                Button(allowed ? "✓ 已允许（移出）" : "＋ 加入白名单") {
                                    if allowed {
                                        coordinator.removeFromWhitelist(name)
                                    } else {
                                        coordinator.addToWhitelist(name)
                                    }
                                    refreshState()
                                }
                                .buttonStyle(LiquidGlassButtonStyle(prominent: !allowed))
                            }
                        }
                    }
                }

                Text("允许列表（每行一个会话名、关键词或 chat_id）：")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                washiTextEditor(text: $allowedText, height: 82, monospaced: true)

                HStack {
                    Button("保存白名单") {
                        let allowed = allowedText
                            .split(whereSeparator: \.isNewline)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        coordinator.updateConfig { $0.allowedChats = allowed }
                        refreshState()
                        showSavedNotice("白名单已保存")
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))

                    if !savedNotice.isEmpty {
                        Text(savedNotice)
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.moss(for: colorScheme))
                    }
                    Spacer()
                }
            }
        }
    }

    private var modelSection: some View {
        let presetModels = [
            LarkPredictConfig.openRouterMuseEmberFreeModel,
            "gemini-4-hydrogen",
            "gemini-3.5-flash-lite",
        ]
        return LiquidGlassCard("推理模型", microLabel: "01 · INFERENCE MODEL") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("主预测模型", selection: Binding(
                    get: { config.model },
                    set: { val in
                        config.model = val
                        coordinator.updateConfig { $0.model = val }
                        refreshState(preserveEditors: true)
                    }
                )) {
                    Text("meta/muse-ember-1.1:free (OpenRouter · 限时免费 · 1M 上下文)").tag(LarkPredictConfig.openRouterMuseEmberFreeModel)
                    Text("gemini-4-hydrogen (Gemini · thinkingLevel=LOW)").tag("gemini-4-hydrogen")
                    Text("gemini-3.5-flash-lite (Gemini · thinkingLevel=MINIMAL · 极速)").tag("gemini-3.5-flash-lite")
                    if !presetModels.contains(config.model) {
                        Text("\(config.model) (自定义)").tag(config.model)
                    }
                }

                if config.mainModelProvider == .openRouter {
                    Picker("OpenRouter 思考强度", selection: Binding(
                        get: { config.openRouterReasoningEffort },
                        set: { val in
                            config.openRouterReasoningEffort = val
                            coordinator.updateConfig { $0.openRouterReasoningEffort = val }
                            refreshState(preserveEditors: true)
                        }
                    )) {
                        Text("minimal（极速 · 接近 0 思考）").tag("minimal")
                        Text("low（均衡 · 推荐）").tag("low")
                        Text("medium（深度思考 · 稍慢）").tag("medium")
                    }

                    if !status.openRouterKeychainReady {
                        Text("当前主模型为 OpenRouter，但 Keychain 还没有 OpenRouter API Key，请在下方粘贴并存入。")
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.ochre(for: colorScheme))
                    }
                }

                HStack {
                    Text("快捷键：⌘1 / ⌘2 / ⌘3 填入 · Esc 隐藏 · ⌃⌥P 手动触发 · Tab 采纳续写")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    Spacer()
                    if let ms = status.lastLatencyMs {
                        LiquidGlassBadge(text: "\(ms) ms", color: LiquidGlassTokens.inkSecondary(for: colorScheme))
                    }
                }
            }
        }
    }

    private var openRouterKeySection: some View {
        let moss = LiquidGlassTokens.moss(for: colorScheme)
        let ochre = LiquidGlassTokens.ochre(for: colorScheme)
        let terracotta = LiquidGlassTokens.terracotta(for: colorScheme)

        return LiquidGlassCard(
            "OpenRouter API Key（存入 macOS Keychain）",
            subtitle: "仅主预测模型切换为 OpenRouter，表情水滴（Decision 1）与 Neon 复盘继续由 Gemini 负责",
            microLabel: "02 · OPENROUTER KEYCHAIN"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(status.openRouterKeychainReady ? moss : ochre)
                        .frame(width: 7, height: 7)
                    Text(status.openRouterKeychainReady ? "已安全存入系统 Keychain" : "尚未存入 OpenRouter API Key")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    LiquidGlassBadge(
                        text: config.openRouterKeychainService,
                        color: status.openRouterKeychainReady ? moss : ochre
                    )
                    Spacer()
                }

                Text("接口：\(config.openRouterBaseURL)/chat/completions · 密钥只写进系统钥匙串，绝不写入 config.json 或日志。")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))

                SecureField("粘贴你的 OpenRouter API Key（sk-or-v1-…，全程掩码隐藏）", text: $openRouterKeyInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(LiquidGlassTokens.paper(for: colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LiquidGlassTokens.rim(for: colorScheme), lineWidth: 0.9)
                    )

                HStack(spacing: 8) {
                    let hasTypedKey = !openRouterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let primaryTitle = (config.model == LarkPredictConfig.openRouterMuseEmberFreeModel)
                        ? "存入 Keychain 并测试"
                        : "存入 Keychain 并切到 meta/muse-ember-1.1:free"

                    Button(primaryTitle) {
                        saveOpenRouterKeyAndTest(switchModel: true)
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                    .disabled(!hasTypedKey || isTestingOpenRouter)

                    Button(isTestingOpenRouter ? "测试中…" : "测试连接") {
                        runOpenRouterConnectionTest()
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                    .disabled((!hasTypedKey && !status.openRouterKeychainReady) || isTestingOpenRouter)

                    if isTestingOpenRouter {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer()

                    if status.openRouterKeychainReady {
                        Button("清除密钥") {
                            deleteOpenRouterKey()
                        }
                        .buttonStyle(LiquidGlassButtonStyle(tint: terracotta))
                        .disabled(isTestingOpenRouter)
                    }
                }

                if !openRouterNotice.isEmpty {
                    let noticeColor = openRouterNoticeIsError ? terracotta : moss
                    HStack(alignment: .top, spacing: 6) {
                        Circle()
                            .fill(noticeColor)
                            .frame(width: 6, height: 6)
                            .padding(.top, 4)
                        Text(openRouterNotice)
                            .font(.caption)
                            .foregroundStyle(noticeColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(noticeColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(noticeColor.opacity(0.26), lineWidth: 0.7)
                    )
                }
            }
        }
    }

    private var behaviorSection: some View {
        LiquidGlassCard("交互与安全开关", microLabel: "03 · BEHAVIOR & SAFETY") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("视觉兜底（图片 / 表格卡片自动截图传多模态）", isOn: Binding(
                    get: { config.visualFallbackEnabled },
                    set: { val in
                        config.visualFallbackEnabled = val
                        coordinator.updateConfig { $0.visualFallbackEnabled = val }
                    }
                ))

                Toggle("智能表情表态水滴（所有会话固定出匹配度最高 2 个，点击即表态 · 3 秒撤销）", isOn: Binding(
                    get: { config.emojiReactionsEnabled },
                    set: { val in
                        config.emojiReactionsEnabled = val
                        coordinator.updateConfig { $0.emojiReactionsEnabled = val }
                    }
                ))

                Toggle("表情水滴极速抢跑（Gemini Decision 1 · 42 精选池 + 182 全量跟队）", isOn: Binding(
                    get: { config.decisionFastReactionsEnabled },
                    set: { val in
                        config.decisionFastReactionsEnabled = val
                        coordinator.updateConfig { $0.decisionFastReactionsEnabled = val }
                    }
                ))
                .disabled(!config.emojiReactionsEnabled)

                Toggle("输入停顿续写（停顿 400ms 后按 Tab 补全半句话）", isOn: Binding(
                    get: { config.typingContinuationEnabled },
                    set: { val in
                        config.typingContinuationEnabled = val
                        coordinator.updateConfig { $0.typingContinuationEnabled = val }
                    }
                ))

                Toggle("长消息点题（对方发长消息时，多一行「要你：……」）", isOn: Binding(
                    get: { config.askLineEnabled },
                    set: { val in
                        config.askLineEnabled = val
                        coordinator.updateConfig { $0.askLineEnabled = val }
                    }
                ))

                Toggle("演示模式（使用 Mock 建议测试浮条与粘贴，不请求模型）", isOn: Binding(
                    get: { config.mockMode },
                    set: { val in
                        config.mockMode = val
                        coordinator.updateConfig { $0.mockMode = val }
                        refreshState(preserveEditors: true)
                    }
                ))

                WashiHairline()

                VStack(alignment: .leading, spacing: 6) {
                    Picker("选中建议后", selection: Binding(
                        get: { config.adoptAction },
                        set: { val in
                            config.adoptAction = val
                            coordinator.updateConfig { $0.adoptAction = val }
                            refreshState(preserveEditors: true)
                        }
                    )) {
                        Text("填入输入框，我自己按 Enter").tag(AdoptAction.fill)
                        Text("立即发送").tag(AdoptAction.send)
                    }
                    .pickerStyle(.segmented)

                    if config.adoptAction == .fill {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("允许 ⇧+点击胶囊直接发送（默认关闭，仅填入输入框）", isOn: Binding(
                                get: { config.shiftClickSendEnabled },
                                set: { val in
                                    config.shiftClickSendEnabled = val
                                    coordinator.updateConfig { $0.shiftClickSendEnabled = val }
                                }
                            ))
                            if config.shiftClickSendEnabled {
                                Text("已开启：按住 Shift 点击建议胶囊会在粘贴后自动发送回车。")
                                    .font(.caption)
                                    .foregroundStyle(LiquidGlassTokens.terracotta(for: colorScheme))
                            }
                        }
                    } else {
                        Text("已开启：点击胶囊或按 ⌘1 / ⌘2 / ⌘3 会直接发出消息。按住 ⇧ 点击 = 这次只填入。输入框里已有草稿时不会自动发送。")
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.terracotta(for: colorScheme))
                    }
                }
            }
            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
        }
    }

    private var evolutionToggleSection: some View {
        LiquidGlassCard("策略自进化开关（Gemini 4 Neon）", microLabel: "01 · SELF-EVOLUTION") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("策略自动进化（Gemini 4 Neon 夜间或每 25 条诊断一次）", isOn: Binding(
                    get: { config.strategyEvolutionEnabled },
                    set: { val in
                        config.strategyEvolutionEnabled = val
                        coordinator.updateConfig { $0.strategyEvolutionEnabled = val }
                    }
                ))

                Toggle("进化后发飞书自检简报（仅统计数字与状态，不含聊天正文）", isOn: Binding(
                    get: { config.evolutionFeishuDigestEnabled },
                    set: { val in
                        config.evolutionFeishuDigestEnabled = val
                        coordinator.updateConfig { $0.evolutionFeishuDigestEnabled = val }
                    }
                ))

                Toggle("90 秒后台语义判卷（Gemini Decision 1 · 替代字面相似度，隔离表情包与错位）", isOn: Binding(
                    get: { config.decisionSemanticGradingEnabled },
                    set: { val in
                        config.decisionSemanticGradingEnabled = val
                        coordinator.updateConfig { $0.decisionSemanticGradingEnabled = val }
                    }
                ))
            }
            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
        }
    }

    private var personalizationSection: some View {
        LiquidGlassCard("黑名单群与本人常用口吻（每行一条）", microLabel: "02 · TONE & MUTE LIST") {
            VStack(alignment: .leading, spacing: 8) {
                Text("静音黑名单（填群名称关键词或 chat_id，切入时不自动弹出）：")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                washiTextEditor(text: $mutedText, height: 68, monospaced: true)

                Text("个人口吻样本（例如：好的，我看下 / 明白，这块今天能定吗）：")
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                washiTextEditor(text: $samplesText, height: 68, monospaced: false)

                HStack {
                    Button("保存黑名单与口吻") {
                        let muted = mutedText
                            .split(whereSeparator: \.isNewline)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        let samples = samplesText
                            .split(whereSeparator: \.isNewline)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        coordinator.updateConfig {
                            $0.mutedChats = muted
                            $0.styleSamples = samples
                        }
                        showSavedNotice("已保存")
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))

                    if !savedNotice.isEmpty {
                        Text(savedNotice)
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.moss(for: colorScheme))
                    }
                    Spacer()
                    Button("打开配置文件") {
                        if !FileManager.default.fileExists(atPath: ConfigStore.defaultURL.path) {
                            ConfigStore.save(coordinator.config)
                        }
                        NSWorkspace.shared.open(ConfigStore.defaultURL)
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                    Button("查看日志") {
                        NSWorkspace.shared.open(AppLog.logURL)
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                }
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Text("~/.config/lark-predict/config.json")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
            Spacer()
            Button("策略进化中心 →") {
                coordinator.onOpenEvolutionCenter?()
            }
            .buttonStyle(LiquidGlassButtonStyle())

            Button("立即在飞书触发一次") {
                coordinator.manualTrigger(forceRefresh: true)
            }
            .buttonStyle(LiquidGlassButtonStyle(prominent: true))
        }
    }

    private func washiTextEditor(text: Binding<String>, height: CGFloat, monospaced: Bool) -> some View {
        TextEditor(text: text)
            .scrollContentBackground(.hidden)
            .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12))
            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
            .frame(height: height)
            .padding(6)
            .background(LiquidGlassTokens.paper(for: colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LiquidGlassTokens.rim(for: colorScheme), lineWidth: 0.9)
            )
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        actionLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        let moss = LiquidGlassTokens.moss(for: colorScheme)
        let terracotta = LiquidGlassTokens.terracotta(for: colorScheme)
        return HStack {
            Circle()
                .fill(granted ? moss : terracotta)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
            }
            Spacer()
            if !granted {
                Button(actionLabel, action: action)
                    .buttonStyle(LiquidGlassButtonStyle())
            } else {
                LiquidGlassBadge(text: "已授权", color: moss)
            }
        }
    }

    private func saveOpenRouterKeyAndTest(switchModel: Bool) {
        let keyToSave = openRouterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyToSave.isEmpty else { return }

        switch coordinator.saveOpenRouterAPIKey(keyToSave, switchToMuseEmber: switchModel) {
        case .success:
            openRouterKeyInput = ""
            refreshState(preserveEditors: true)
            openRouterNoticeIsError = false
            openRouterNotice = switchModel
                ? "已存入 macOS Keychain 并切换主模型为 meta/muse-ember-1.1:free，正在测试连通性…"
                : "已存入 macOS Keychain，正在测试连通性…"
            runOpenRouterConnectionTest(overrideKey: nil)
        case .failure(let err):
            openRouterNoticeIsError = true
            openRouterNotice = "存入 Keychain 失败：\(err.localizedDescription)"
        }
    }

    private func runOpenRouterConnectionTest(overrideKey: String? = nil) {
        let typed = overrideKey ?? openRouterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyForTest: String? = typed.isEmpty ? nil : typed
        isTestingOpenRouter = true
        Task { @MainActor in
            let result = await coordinator.testOpenRouterConnection(overrideKey: keyForTest)
            isTestingOpenRouter = false
            openRouterNoticeIsError = !result.ok
            openRouterNotice = result.message
            refreshState(preserveEditors: true)
        }
    }

    private func deleteOpenRouterKey() {
        switch coordinator.deleteOpenRouterAPIKey() {
        case .success:
            openRouterKeyInput = ""
            openRouterNoticeIsError = false
            openRouterNotice = "已从 macOS Keychain 移除 OpenRouter API Key。"
            refreshState(preserveEditors: true)
        case .failure(let err):
            openRouterNoticeIsError = true
            openRouterNotice = "移除 Keychain 密钥失败：\(err.localizedDescription)"
        }
    }

    private func showSavedNotice(_ text: String) {
        savedNotice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if savedNotice == text {
                savedNotice = ""
            }
        }
    }

    private func refreshState(preserveEditors: Bool = false) {
        config = coordinator.config
        status = coordinator.statusSnapshot()
        recentChats = coordinator.recentChatNames
        if !preserveEditors {
            allowedText = config.allowedChats.joined(separator: "\n")
            mutedText = config.mutedChats.joined(separator: "\n")
            samplesText = config.styleSamples.joined(separator: "\n")
        }
    }
}
