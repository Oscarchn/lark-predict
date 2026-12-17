using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace LarkPredictWin
{
    /// <summary>
    /// Washi Bauhaus (和纸墨迹) 30-second Alpha onboarding & configuration window.
    /// Keeps the primary canvas calm and focused (Provider + Key + Test + optional Identity),
    /// while cleanly tucking advanced model, strategy evolution, whitelist, and maintenance controls
    /// inside an expandable drawer.
    /// </summary>
    public sealed class SetupWindow : Window
    {
        private readonly AppConfig _cfg;
        private readonly LlmClient _llm;
        private readonly LarkCliClient _larkCli;
        private readonly Func<string> _getLatestChatName;
        private readonly Func<string> _onCopyDiagnostics;
        private readonly Action<AppConfig> _onSaved;
        private readonly Action _onOpenEvolutionCenter;
        private readonly Action _onResetAndExit;

        // Primary 30s onboarding controls
        private ComboBox _providerCombo;
        private PasswordBox _apiKeyBox;
        private TextBlock _keyStatusText;
        private Button _testBtn;
        private TextBlock _testStatusText;
        private LarkCliSetupCard _larkCliCard;
        private TextBox _selfNameBox;
        private TextBox _roleBox;

        // Expandable Advanced section
        private Button _advancedToggleBtn;
        private StackPanel _advancedPanel;
        private bool _advancedExpanded;

        // Advanced: Model & Network
        private ComboBox _modelCombo;
        private TextBox _reactionModelBox;
        private TextBox _continuationModelBox;
        private TextBox _baseUrlBox;
        private TextBox _proxyBox;

        // Advanced: Strategy Evolution
        private CheckBox _evolutionEnableCheck;
        private ComboBox _expertModelCombo;
        private CheckBox _expertSeparateCheck;
        private StackPanel _expertSeparatePanel;
        private ComboBox _expertProviderCombo;
        private TextBox _expertBaseUrlBox;
        private PasswordBox _expertApiKeyBox;
        private TextBlock _expertKeyStatusText;
        private TextBox _expertProxyBox;
        private Button _testExpertBtn;
        private TextBlock _testExpertStatusText;

        // Advanced: Appearance, Whitelist & System
        private ComboBox _overlayThemeCombo;
        private ComboBox _adoptActionCombo;
        private CheckBox _emojiReactionsCheck;
        private CheckBox _typingContinuationCheck;
        private CheckBox _whitelistCheck;
        private CheckBox _visionCheck;
        private CheckBox _alwaysVisionCheck;
        private CheckBox _mockCheck;
        private TextBox _allowedChatsBox;
        private CheckBox _autoStartCheck;
        private Button _diagBtn;

        private bool _updatingPreset;

        public SetupWindow(
            AppConfig cfg,
            LlmClient llm,
            LarkCliClient larkCli,
            Func<string> getLatestChatName,
            Func<string> onCopyDiagnostics,
            Action<AppConfig> onSaved,
            Action onOpenEvolutionCenter,
            Action onResetAndExit)
        {
            _cfg = cfg;
            _llm = llm;
            _larkCli = larkCli ?? new LarkCliClient();
            _getLatestChatName = getLatestChatName;
            _onCopyDiagnostics = onCopyDiagnostics;
            _onSaved = onSaved;
            _onOpenEvolutionCenter = onOpenEvolutionCenter;
            _onResetAndExit = onResetAndExit;

            Title = "LarkPredict · 设置";
            Width = 590;
            Height = 610;
            MinWidth = 540;
            MinHeight = 520;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = WashiTheme.SurfaceWashi;
            Foreground = WashiTheme.InkPrimary;
            FontFamily = WashiTheme.BodyFont;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;

            var winIcon = AppIconHelper.LoadWpfWindowIcon();
            if (winIcon != null) Icon = winIcon;

            BuildUi();
            LoadValues();
            if (_larkCliCard != null) _larkCliCard.RefreshStatusAsync();
            Activated += (s, e) =>
            {
                if (_larkCliCard != null && !_larkCliCard.IsReady)
                {
                    _larkCliCard.RefreshStatusAsync();
                }
            };
        }

        private void BuildUi()
        {
            var outer = new DockPanel { LastChildFill = true };

            // --- Editorial Masthead (Bear 2 mark + crisp title, zero decorative tip pills) ---
            var headerWrap = new StackPanel { Margin = new Thickness(26, 20, 26, 0) };
            var hDock = new DockPanel();

            var leftRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var bearImgSource = AppIconHelper.LoadBearHeaderImage();
            if (bearImgSource != null)
            {
                var bearImg = new Image
                {
                    Source = bearImgSource,
                    Width = 42,
                    Height = 42,
                    Margin = new Thickness(0, 0, 12, 0),
                    VerticalAlignment = VerticalAlignment.Center
                };
                RenderOptions.SetBitmapScalingMode(bearImg, BitmapScalingMode.HighQuality);
                leftRow.Children.Add(bearImg);
            }

            var titleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            titleStack.Children.Add(new TextBlock
            {
                Text = "LarkPredict",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 20,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary
            });
            var subMicro = WashiTheme.CreateMicroLabel("WINDOWS ALPHA · V0.1", WashiTheme.InkMuted);
            subMicro.Margin = new Thickness(0, 2, 0, 0);
            titleStack.Children.Add(subMicro);
            leftRow.Children.Add(titleStack);

            DockPanel.SetDock(leftRow, Dock.Left);
            hDock.Children.Add(leftRow);

            var openEvoBtn = WashiTheme.CreatePaperButton("策略进化中心 →", (s, e) =>
            {
                if (_onOpenEvolutionCenter != null) _onOpenEvolutionCenter();
            }, new Thickness(12, 6, 12, 6));
            openEvoBtn.HorizontalAlignment = HorizontalAlignment.Right;
            openEvoBtn.VerticalAlignment = VerticalAlignment.Center;
            hDock.Children.Add(openEvoBtn);

            headerWrap.Children.Add(hDock);
            headerWrap.Children.Add(new TextBlock
            {
                Text = "飞书轻量智能回复助手 · 粘贴 API Key 测通即可 30 秒上手。",
                FontSize = 12,
                Foreground = WashiTheme.InkSecondary,
                Margin = new Thickness(0, 10, 0, 0)
            });
            headerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 14, 0, 0)));
            DockPanel.SetDock(headerWrap, Dock.Top);
            outer.Children.Add(headerWrap);

            // --- Footer Action Bar ---
            var footerWrap = new StackPanel { Background = WashiTheme.SurfaceWashi };
            footerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(26, 0, 26, 0)));
            var fDock = new DockPanel { Margin = new Thickness(26, 12, 26, 16) };

            var hintLbl = new TextBlock
            {
                Text = "Alt+1/2/3 填入  ·  Ctrl+Alt+P 手动触发  ·  Esc 隐藏",
                Foreground = WashiTheme.InkMuted,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(hintLbl, Dock.Left);
            fDock.Children.Add(hintLbl);

            var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            var cancelBtn = WashiTheme.CreateGhostButton("关闭", (s, e) => Close());
            cancelBtn.Margin = new Thickness(0, 0, 8, 0);
            var saveBtn = WashiTheme.CreatePrimaryInkButton("保存并生效", SaveClicked, new Thickness(20, 7, 20, 7));
            btnRow.Children.Add(cancelBtn);
            btnRow.Children.Add(saveBtn);
            fDock.Children.Add(btnRow);
            footerWrap.Children.Add(fDock);
            DockPanel.SetDock(footerWrap, Dock.Bottom);
            outer.Children.Add(footerWrap);

            // --- Scrollable Main Body ---
            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(26, 16, 26, 18)
            };
            var body = new StackPanel();

            // === PRIMARY 01: CONNECT AI (30s Onboarding) ===
            var sec1 = CreateEditorialSection("01 · CONNECT MODEL", "连接 AI 模型");
            _providerCombo = MakeComboBox(false);
            foreach (var p in ProviderCatalog.Presets)
                _providerCombo.Items.Add(new ComboBoxItem { Content = p.DisplayName, Tag = p.Id });
            _providerCombo.SelectionChanged += ProviderSelectionChanged;
            sec1.Children.Add(MakeFieldLabel("AI 入口（默认已配好地址与快模型，也可切换其他供应商）"));
            sec1.Children.Add(_providerCombo);

            _apiKeyBox = new PasswordBox { Height = 32, Padding = new Thickness(8, 5, 8, 5), Margin = new Thickness(0, 4, 0, 4) };
            WashiTheme.StyleTextInput(_apiKeyBox);
            _keyStatusText = new TextBlock { FontSize = 11, Margin = new Thickness(0, 0, 0, 10), TextWrapping = TextWrapping.Wrap };
            sec1.Children.Add(MakeFieldLabel("API Key"));
            sec1.Children.Add(_apiKeyBox);
            sec1.Children.Add(_keyStatusText);

            var testRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 2) };
            _testBtn = WashiTheme.CreatePaperButton("测试连接", TestConnectionClicked, new Thickness(14, 5, 14, 5));
            _testStatusText = new TextBlock { Margin = new Thickness(12, 0, 0, 0), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxWidth = 360 };
            testRow.Children.Add(_testBtn);
            testRow.Children.Add(_testStatusText);
            sec1.Children.Add(testRow);
            body.Children.Add(sec1);
            body.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 16, 0, 14)));

            // === PRIMARY 02: OPTIONAL LARK-CLI ENHANCEMENT ===
            var secCli = CreateEditorialSection("02 · FEISHU ENHANCEMENT", "飞书连接与表情水滴（可选）");
            _larkCliCard = new LarkCliSetupCard(_larkCli, _cfg, false, st =>
            {
                if (st != null && !string.IsNullOrEmpty(st.UserName) && string.IsNullOrWhiteSpace(_selfNameBox.Text))
                {
                    _selfNameBox.Text = st.UserName;
                }
            });
            secCli.Children.Add(_larkCliCard);
            body.Children.Add(secCli);
            body.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 8, 0, 14)));

            // === PRIMARY 03: OPTIONAL PERSONALIZATION ===
            var sec2 = CreateEditorialSection("03 · OPTIONAL STYLE", "个人偏好（选填，留空也能直接使用）");
            _selfNameBox = MakeTextBox();
            sec2.Children.Add(MakeFieldLabel("你的飞书显示名（如：张三 / Zhang San，帮助群聊更精准认出自己）"));
            sec2.Children.Add(_selfNameBox);

            _roleBox = MakeTextBox();
            sec2.Children.Add(MakeFieldLabel("一句话说话风格（如：产品经理，简洁直接，常用「好的/明白」）"));
            sec2.Children.Add(_roleBox);
            body.Children.Add(sec2);

            // Quiet 3-item privacy & safety strip
            var trustBar = new Border
            {
                Background = WashiTheme.SurfaceSand,
                BorderBrush = WashiTheme.BorderHairline,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(12, 8, 12, 8),
                Margin = new Thickness(0, 4, 0, 14)
            };
            trustBar.Child = new TextBlock
            {
                Text = "隐私与安全：仅读取当前打开的飞书聊天窗 · 绝不自动回车发送 · API Key 经 Windows DPAPI 本机加密保存",
                FontSize = 11,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap
            };
            body.Children.Add(trustBar);

            // === COLLAPSIBLE ADVANCED DRAWER ===
            _advancedToggleBtn = WashiTheme.CreatePaperButton("▸ 高级设置与策略自进化（模型明细 / 代理 / 白名单 / 开机自启 / 诊断）", ToggleAdvancedClicked, new Thickness(12, 7, 12, 7));
            _advancedToggleBtn.HorizontalAlignment = HorizontalAlignment.Stretch;
            _advancedToggleBtn.HorizontalContentAlignment = HorizontalAlignment.Left;
            _advancedToggleBtn.FontSize = 11.5;
            _advancedToggleBtn.Foreground = WashiTheme.InkSecondary;
            _advancedToggleBtn.BorderBrush = WashiTheme.BorderTaupe;
            body.Children.Add(_advancedToggleBtn);

            _advancedPanel = new StackPanel { Visibility = Visibility.Collapsed, Margin = new Thickness(0, 14, 0, 0) };

            // --- Advanced A: Model & Network ---
            var advModel = CreateEditorialSection("ADVANCED · MODEL & NETWORK", "模型明细与网络接口");
            _modelCombo = MakeComboBox(true);
            advModel.Children.Add(MakeFieldLabel("实时预测模型（建议选速度快的轻量模型，支持手填）"));
            advModel.Children.Add(_modelCombo);

            _reactionModelBox = MakeTextBox();
            advModel.Children.Add(MakeFieldLabel("表情水滴匹配模型（留空自动复用上方主模型；支持独立填更快的轻量模型）"));
            advModel.Children.Add(_reactionModelBox);

            _continuationModelBox = MakeTextBox();
            advModel.Children.Add(MakeFieldLabel("打字停顿 Tab 续写模型（留空自动复用上方主模型）"));
            advModel.Children.Add(_continuationModelBox);

            _baseUrlBox = MakeTextBox();
            advModel.Children.Add(MakeFieldLabel("API Base URL（自动兼容 /chat/completions 与 /responses）"));
            advModel.Children.Add(_baseUrlBox);

            _proxyBox = MakeTextBox();
            advModel.Children.Add(MakeFieldLabel("HTTP 代理（选填，留空直连或跟随系统代理）"));
            advModel.Children.Add(_proxyBox);
            _advancedPanel.Children.Add(advModel);
            _advancedPanel.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 10, 0, 14)));

            // --- Advanced B: Strategy Evolution ---
            var advEvo = CreateEditorialSection("ADVANCED · STRATEGY EXPERT", "策略自进化与离线体检");
            _evolutionEnableCheck = MakeCheckBox("开启本地自进化学习（发送瞬间本地对答案 + 自动隔离 >40 字长文，纯存本机）");
            advEvo.Children.Add(_evolutionEnableCheck);

            _expertModelCombo = MakeComboBox(true);
            advEvo.Children.Add(MakeFieldLabel("策略体检专家模型（留空复用实时模型，建议填强推理模型如 qwen4-max / deepseek-reasoner）"));
            advEvo.Children.Add(_expertModelCombo);

            _expertSeparateCheck = MakeCheckBox("为体检模型单独指定另一家供应商 / API Key（不勾则复用上方密钥）");
            _expertSeparateCheck.Checked += (s, e) => UpdateExpertSeparateVisibility();
            _expertSeparateCheck.Unchecked += (s, e) => UpdateExpertSeparateVisibility();
            advEvo.Children.Add(_expertSeparateCheck);

            _expertSeparatePanel = new StackPanel { Margin = new Thickness(14, 4, 0, 8) };
            _expertProviderCombo = MakeComboBox(false);
            foreach (var p in ProviderCatalog.Presets)
                _expertProviderCombo.Items.Add(new ComboBoxItem { Content = p.DisplayName, Tag = p.Id });
            _expertProviderCombo.SelectionChanged += ExpertProviderSelectionChanged;
            _expertSeparatePanel.Children.Add(MakeFieldLabel("体检模型供应商"));
            _expertSeparatePanel.Children.Add(_expertProviderCombo);

            _expertBaseUrlBox = MakeTextBox();
            _expertSeparatePanel.Children.Add(MakeFieldLabel("体检模型 API Base URL"));
            _expertSeparatePanel.Children.Add(_expertBaseUrlBox);

            _expertApiKeyBox = new PasswordBox { Height = 30, Padding = new Thickness(8, 4, 8, 4), Margin = new Thickness(0, 4, 0, 4) };
            WashiTheme.StyleTextInput(_expertApiKeyBox);
            _expertKeyStatusText = new TextBlock { FontSize = 11, Margin = new Thickness(0, 0, 0, 10) };
            _expertSeparatePanel.Children.Add(MakeFieldLabel("体检模型 API Key"));
            _expertSeparatePanel.Children.Add(_expertApiKeyBox);
            _expertSeparatePanel.Children.Add(_expertKeyStatusText);

            _expertProxyBox = MakeTextBox();
            _expertSeparatePanel.Children.Add(MakeFieldLabel("体检模型 HTTP 代理（选填）"));
            _expertSeparatePanel.Children.Add(_expertProxyBox);
            advEvo.Children.Add(_expertSeparatePanel);

            var testExpRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 2, 0, 0) };
            _testExpertBtn = WashiTheme.CreatePaperButton("测试体检模型", TestExpertClicked, new Thickness(12, 5, 12, 5));
            _testExpertStatusText = new TextBlock { Margin = new Thickness(12, 0, 0, 0), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxWidth = 350 };
            testExpRow.Children.Add(_testExpertBtn);
            testExpRow.Children.Add(_testExpertStatusText);
            advEvo.Children.Add(testExpRow);
            _advancedPanel.Children.Add(advEvo);
            _advancedPanel.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 16, 0, 14)));

            // --- Advanced C: Appearance & Whitelist ---
            var advBehavior = CreateEditorialSection("ADVANCED · APPEARANCE & WHITELIST", "浮层外观与白名单触发");
            _overlayThemeCombo = MakeComboBox(false);
            _overlayThemeCombo.Items.Add(new ComboBoxItem { Content = "自动跟随飞书深浅（推荐：浅色和纸 / 深色暖炭墨）", Tag = "auto" });
            _overlayThemeCombo.Items.Add(new ComboBoxItem { Content = "始终暖白和纸便签（#F6F4EE + 炭墨框）", Tag = "washi" });
            _overlayThemeCombo.Items.Add(new ComboBoxItem { Content = "始终暖炭墨夜间版（#1C1B18 + 和纸字）", Tag = "sumi" });
            advBehavior.Children.Add(MakeFieldLabel("飞书浮层外观（Washi Bauhaus）"));
            advBehavior.Children.Add(_overlayThemeCombo);

            _adoptActionCombo = MakeComboBox(false);
            _adoptActionCombo.Items.Add(new ComboBoxItem { Content = "填入输入框，我自己按 Enter 发（默认）", Tag = "fill" });
            _adoptActionCombo.Items.Add(new ComboBoxItem { Content = "立即发送（点击或 Alt+1/2/3 直接发出；按住 Shift 只填入）", Tag = "send" });
            advBehavior.Children.Add(MakeFieldLabel("选中建议后"));
            advBehavior.Children.Add(_adoptActionCombo);

            _emojiReactionsCheck = MakeCheckBox("开启飞书一键表情水滴（仅在上方已连接 lark-cli 时生效，表情与文本完全独立并发）");
            _typingContinuationCheck = MakeCheckBox("开启打字停顿 Tab 续写（停顿 ~400ms 后生成半句补全，按 Tab 无痕填入，绝不自动发送）");
            _whitelistCheck = MakeCheckBox("仅对白名单会话自动弹出（默认开启省 Token；可在飞书右上小插件一键加白名单）");
            _visionCheck = MakeCheckBox("遇到图片/卡片时，内存截聊天区小图给支持视觉的模型（绝不写硬盘）");
            _alwaysVisionCheck = MakeCheckBox("总是附带聊天区截图（仅建议配多模态模型使用）");
            _mockCheck = MakeCheckBox("演示模式 Mock（不调模型、0 Token，可先试悬浮条与无痕粘贴手感）");
            advBehavior.Children.Add(_emojiReactionsCheck);
            advBehavior.Children.Add(_typingContinuationCheck);
            advBehavior.Children.Add(_whitelistCheck);
            advBehavior.Children.Add(_visionCheck);
            advBehavior.Children.Add(_alwaysVisionCheck);
            advBehavior.Children.Add(_mockCheck);

            var wlHeader = new DockPanel { Margin = new Thickness(0, 6, 0, 5) };
            var wlLbl = MakeFieldLabel("白名单会话关键词（每行一个，包含即匹配）");
            DockPanel.SetDock(wlLbl, Dock.Left);
            wlHeader.Children.Add(wlLbl);

            var addCurBtn = WashiTheme.CreatePaperButton("＋ 填入最近飞书会话", (s, e) =>
            {
                string latest = _getLatestChatName != null ? _getLatestChatName() : "";
                if (string.IsNullOrWhiteSpace(latest))
                {
                    MessageBox.Show("暂时还没读到飞书当前会话，请先切到飞书点开一个群再试。", "提示");
                    return;
                }
                var lines = GetWhitelistLines();
                if (!lines.Any(l => string.Equals(l, latest, StringComparison.OrdinalIgnoreCase)))
                {
                    lines.Add(latest);
                    _allowedChatsBox.Text = string.Join(Environment.NewLine, lines);
                }
            }, new Thickness(10, 3, 10, 3));
            addCurBtn.FontSize = 11;
            addCurBtn.HorizontalAlignment = HorizontalAlignment.Right;
            wlHeader.Children.Add(addCurBtn);
            advBehavior.Children.Add(wlHeader);

            _allowedChatsBox = new TextBox
            {
                Height = 76,
                AcceptsReturn = true,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(8, 6, 8, 6)
            };
            WashiTheme.StyleTextInput(_allowedChatsBox);
            advBehavior.Children.Add(_allowedChatsBox);
            _advancedPanel.Children.Add(advBehavior);
            _advancedPanel.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 16, 0, 14)));

            // --- Advanced D: System, Diagnostics & Clean Uninstall ---
            var advSys = CreateEditorialSection("ADVANCED · SYSTEM & FEEDBACK", "开机自启、问题反馈与本机数据清理");
            _autoStartCheck = MakeCheckBox("开机自动启动 LarkPredict（仅当前用户生效，无需管理员权限）");
            advSys.Children.Add(_autoStartCheck);

            var sysRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
            _diagBtn = WashiTheme.CreatePaperButton("复制脱敏诊断信息", CopyDiagClicked, new Thickness(12, 6, 12, 6));
            _diagBtn.Margin = new Thickness(0, 0, 10, 0);

            var resetBtn = WashiTheme.CreatePaperButton("清空本机数据并退出", ResetAndExitClicked, new Thickness(12, 6, 12, 6), WashiTheme.Danger, WashiTheme.Danger);
            sysRow.Children.Add(_diagBtn);
            sysRow.Children.Add(resetBtn);
            advSys.Children.Add(sysRow);

            advSys.Children.Add(new TextBlock
            {
                Text = "提示：遇到异常时点「复制脱敏诊断信息」粘到飞书反馈（不含聊天记录和 Key）；若不再使用，点「清空本机数据并退出」后再删除 .exe 即 0 残留。",
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 0)
            });
            _advancedPanel.Children.Add(advSys);

            body.Children.Add(_advancedPanel);
            scroll.Content = body;
            outer.Children.Add(scroll);
            Content = outer;
        }

        private void ToggleAdvancedClicked(object sender, RoutedEventArgs e)
        {
            _advancedExpanded = !_advancedExpanded;
            _advancedPanel.Visibility = _advancedExpanded ? Visibility.Visible : Visibility.Collapsed;
            _advancedToggleBtn.Content = _advancedExpanded
                ? "▾ 收起高级设置与策略自进化"
                : "▸ 高级设置与策略自进化（模型明细 / 代理 / 白名单 / 开机自启 / 诊断）";
            if (_advancedExpanded && Height < 730) Height = 740;
        }

        private void CopyDiagClicked(object sender, RoutedEventArgs e)
        {
            try
            {
                string report = _onCopyDiagnostics != null ? _onCopyDiagnostics() : "";
                if (!string.IsNullOrEmpty(report))
                {
                    Clipboard.SetText(report);
                    _diagBtn.Content = "✓ 已复制脱敏诊断，可直接粘飞书";
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("复制失败：" + ex.Message, "提示");
            }
        }

        private void ResetAndExitClicked(object sender, RoutedEventArgs e)
        {
            var res = MessageBox.Show(
                "确定要清空本机所有 LarkPredict 数据（含配置、加密保存的 API Key、白名单、自进化记录）并关闭开机自启后退出吗？\n\n清理后直接删除 LarkPredict.exe 即可完全卸载、不留任何残留。",
                "清空本机数据并退出",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);
            if (res != MessageBoxResult.Yes) return;
            if (_onResetAndExit != null) _onResetAndExit();
        }

        private static StackPanel CreateEditorialSection(string microLabel, string chineseTitle)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel(microLabel, WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = chineseTitle,
                FontSize = 14,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 3, 0, 10)
            });
            return stack;
        }

        private static TextBlock MakeFieldLabel(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 11.5,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap,
                VerticalAlignment = VerticalAlignment.Center
            };
        }

        private static TextBox MakeTextBox()
        {
            var tb = new TextBox { Height = 30, Padding = new Thickness(8, 4, 8, 4), Margin = new Thickness(0, 4, 0, 10) };
            WashiTheme.StyleTextInput(tb);
            return tb;
        }

        private static ComboBox MakeComboBox(bool isEditable)
        {
            return new ComboBox
            {
                Height = 31,
                IsEditable = isEditable,
                Margin = new Thickness(0, 4, 0, 10),
                Background = WashiTheme.SurfacePaperPure,
                Foreground = WashiTheme.InkPrimary,
                BorderBrush = WashiTheme.BorderTaupe,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12
            };
        }

        private static CheckBox MakeCheckBox(string text)
        {
            return new CheckBox
            {
                Content = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Foreground = WashiTheme.InkPrimary, FontSize = 12 },
                Margin = new Thickness(0, 2, 0, 8),
                VerticalContentAlignment = VerticalAlignment.Center
            };
        }

        private void LoadValues()
        {
            _updatingPreset = true;
            try
            {
                SelectComboByTag(_providerCombo, _cfg.ProviderId);
                var mainPreset = SelectedPreset(_providerCombo);
                ApplyPresetModels(_modelCombo, mainPreset, _cfg.Model);
                _reactionModelBox.Text = _cfg.ReactionModel ?? "";
                _continuationModelBox.Text = _cfg.ContinuationModel ?? "";
                _baseUrlBox.Text = string.IsNullOrWhiteSpace(_cfg.BaseUrl) ? mainPreset.DefaultBaseUrl : _cfg.BaseUrl;
                _proxyBox.Text = _cfg.ProxyUrl ?? "";
                RefreshKeyStatus(_keyStatusText, mainPreset.Id, mainPreset.KeyHint);

                _evolutionEnableCheck.IsChecked = _cfg.EvolutionEnabled;
                _expertSeparateCheck.IsChecked = _cfg.EvolutionUseSeparateProvider;
                string expProvId = string.IsNullOrWhiteSpace(_cfg.EvolutionProviderId) ? _cfg.ProviderId : _cfg.EvolutionProviderId;
                SelectComboByTag(_expertProviderCombo, expProvId);
                var expPreset = SelectedPreset(_expertProviderCombo);
                PopulateExpertModelSuggestions(expPreset, _cfg.EvolutionModel);
                _expertBaseUrlBox.Text = string.IsNullOrWhiteSpace(_cfg.EvolutionBaseUrl) ? expPreset.DefaultBaseUrl : _cfg.EvolutionBaseUrl;
                _expertProxyBox.Text = _cfg.EvolutionProxyUrl ?? "";
                RefreshKeyStatus(_expertKeyStatusText, "expert_" + expPreset.Id, expPreset.KeyHint);
                UpdateExpertSeparateVisibility();

                _selfNameBox.Text = _cfg.UserDisplayName ?? "";
                _roleBox.Text = _cfg.UserRoleContext ?? "";
                SelectComboByTag(_overlayThemeCombo, string.IsNullOrWhiteSpace(_cfg.OverlayThemeMode) ? "auto" : _cfg.OverlayThemeMode);
                SelectComboByTag(_adoptActionCombo, string.IsNullOrWhiteSpace(_cfg.AdoptAction) ? "fill" : _cfg.AdoptAction);
                _emojiReactionsCheck.IsChecked = _cfg.EmojiReactionsEnabled;
                _typingContinuationCheck.IsChecked = _cfg.TypingContinuationEnabled;
                _whitelistCheck.IsChecked = _cfg.WhitelistOnly;
                _visionCheck.IsChecked = _cfg.VisualFallbackEnabled;
                _alwaysVisionCheck.IsChecked = _cfg.AlwaysAttachScreenshot;
                _mockCheck.IsChecked = _cfg.MockMode;
                _allowedChatsBox.Text = string.Join(Environment.NewLine, _cfg.AllowedChats ?? new List<string>());
                _autoStartCheck.IsChecked = StartupManager.IsEnabled();
            }
            finally
            {
                _updatingPreset = false;
            }
        }

        private static void SelectComboByTag(ComboBox cb, string tag)
        {
            int idx = 0;
            for (int i = 0; i < cb.Items.Count; i++)
            {
                var item = cb.Items[i] as ComboBoxItem;
                if (item != null && string.Equals(item.Tag as string, tag, StringComparison.OrdinalIgnoreCase))
                {
                    idx = i;
                    break;
                }
            }
            cb.SelectedIndex = idx;
        }

        private void ProviderSelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_updatingPreset) return;
            var preset = SelectedPreset(_providerCombo);
            ApplyPresetModels(_modelCombo, preset, preset.DefaultModel);
            _baseUrlBox.Text = preset.DefaultBaseUrl;
            _apiKeyBox.Password = "";
            _testStatusText.Text = "";
            RefreshKeyStatus(_keyStatusText, preset.Id, preset.KeyHint);
            if (_expertSeparateCheck.IsChecked != true)
            {
                string expModel = !string.IsNullOrWhiteSpace(preset.DefaultExpertModel) ? preset.DefaultExpertModel : _expertModelCombo.Text;
                PopulateExpertModelSuggestions(preset, expModel);
            }
        }

        private void ExpertProviderSelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_updatingPreset) return;
            var preset = SelectedPreset(_expertProviderCombo);
            PopulateExpertModelSuggestions(preset, string.IsNullOrWhiteSpace(preset.DefaultExpertModel) ? preset.DefaultModel : preset.DefaultExpertModel);
            _expertBaseUrlBox.Text = preset.DefaultBaseUrl;
            _expertApiKeyBox.Password = "";
            _testExpertStatusText.Text = "";
            RefreshKeyStatus(_expertKeyStatusText, "expert_" + preset.Id, preset.KeyHint);
        }

        private void UpdateExpertSeparateVisibility()
        {
            _expertSeparatePanel.Visibility = _expertSeparateCheck.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        }

        private static void ApplyPresetModels(ComboBox cb, ProviderPreset preset, string currentModel)
        {
            cb.Items.Clear();
            foreach (var m in preset.SuggestedModels) cb.Items.Add(m);
            cb.Text = string.IsNullOrWhiteSpace(currentModel) ? preset.DefaultModel : currentModel;
        }

        private void PopulateExpertModelSuggestions(ProviderPreset preset, string currentExpertModel)
        {
            _expertModelCombo.Items.Clear();
            var list = new List<string>(preset.SuggestedModels);
            foreach (var extra in new[] { "qwen4-max", "gpt-6.1-sol", "gemini-4-neon", "deepseek-reasoner" })
            {
                if (!list.Contains(extra)) list.Add(extra);
            }
            foreach (var m in list) _expertModelCombo.Items.Add(m);
            _expertModelCombo.Text = (currentExpertModel ?? "").Trim();
        }

        private static void RefreshKeyStatus(TextBlock tb, string slotId, string hint)
        {
            if (SecureKeyStore.HasKey(slotId))
            {
                tb.Text = "● 已通过 Windows DPAPI 本机加密保存（留空不变，输入新值即可替换）";
                tb.Foreground = WashiTheme.Success;
            }
            else
            {
                tb.Text = "○ " + hint;
                tb.Foreground = WashiTheme.InkMuted;
            }
        }

        private static ProviderPreset SelectedPreset(ComboBox cb)
        {
            var item = cb.SelectedItem as ComboBoxItem;
            string id = item != null ? (item.Tag as string ?? ProviderCatalog.Presets[0].Id) : ProviderCatalog.Presets[0].Id;
            return ProviderCatalog.FindById(id);
        }

        private List<string> GetWhitelistLines()
        {
            return (_allowedChatsBox.Text ?? "")
                .Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(s => s.Trim())
                .Where(s => s.Length > 0)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        private async void TestConnectionClicked(object sender, RoutedEventArgs e)
        {
            var preset = SelectedPreset(_providerCombo);
            string typedKey = (_apiKeyBox.Password ?? "").Trim();
            string effectiveKey = typedKey.Length > 0 ? typedKey : SecureKeyStore.LoadKey(preset.Id);
            string baseUrl = (_baseUrlBox.Text ?? "").Trim();
            string model = (_modelCombo.Text ?? "").Trim();
            string proxy = (_proxyBox.Text ?? "").Trim();

            _testBtn.IsEnabled = false;
            _testStatusText.Foreground = WashiTheme.InkMuted;
            _testStatusText.Text = "正在测试 " + model + "…";

            try
            {
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20)))
                {
                    var res = await _llm.TestConnectionAsync(preset.Kind, baseUrl, model, effectiveKey, proxy, cts.Token);
                    _testStatusText.Text = (res.Ok ? "● " : "✕ ") + res.Message;
                    _testStatusText.Foreground = res.Ok ? WashiTheme.Success : WashiTheme.Danger;
                }
            }
            finally
            {
                _testBtn.IsEnabled = true;
            }
        }

        private async void TestExpertClicked(object sender, RoutedEventArgs e)
        {
            bool separate = _expertSeparateCheck.IsChecked == true;
            var preset = separate ? SelectedPreset(_expertProviderCombo) : SelectedPreset(_providerCombo);
            string baseUrl = separate ? (_expertBaseUrlBox.Text ?? "").Trim() : (_baseUrlBox.Text ?? "").Trim();
            string proxy = separate ? (_expertProxyBox.Text ?? "").Trim() : (_proxyBox.Text ?? "").Trim();
            string typedExpertModel = (_expertModelCombo.Text ?? "").Trim();
            string model = typedExpertModel.Length > 0 ? typedExpertModel : (_modelCombo.Text ?? "").Trim();

            string effectiveKey;
            if (separate)
            {
                string tk = (_expertApiKeyBox.Password ?? "").Trim();
                effectiveKey = tk.Length > 0 ? tk : SecureKeyStore.LoadKey("expert_" + preset.Id);
            }
            else
            {
                string tk = (_apiKeyBox.Password ?? "").Trim();
                effectiveKey = tk.Length > 0 ? tk : SecureKeyStore.LoadKey(preset.Id);
            }

            _testExpertBtn.IsEnabled = false;
            _testExpertStatusText.Foreground = WashiTheme.InkMuted;
            _testExpertStatusText.Text = "测试中 (" + model + ")…";

            try
            {
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(25)))
                {
                    var res = await _llm.TestConnectionAsync(preset.Kind, baseUrl, model, effectiveKey, proxy, cts.Token);
                    _testExpertStatusText.Text = (res.Ok ? "● " : "✕ ") + res.Message;
                    _testExpertStatusText.Foreground = res.Ok ? WashiTheme.Success : WashiTheme.Danger;
                }
            }
            finally
            {
                _testExpertBtn.IsEnabled = true;
            }
        }

        private void SaveClicked(object sender, RoutedEventArgs e)
        {
            var preset = SelectedPreset(_providerCombo);
            string typedKey = (_apiKeyBox.Password ?? "").Trim();
            if (typedKey.Length > 0) SecureKeyStore.SaveKey(preset.Id, typedKey);

            _cfg.ProviderId = preset.Id;
            _cfg.ProviderKind = preset.Kind;
            _cfg.BaseUrl = (_baseUrlBox.Text ?? "").Trim();
            _cfg.Model = (_modelCombo.Text ?? "").Trim();
            _cfg.ReactionModel = (_reactionModelBox.Text ?? "").Trim();
            _cfg.ContinuationModel = (_continuationModelBox.Text ?? "").Trim();
            _cfg.ProxyUrl = (_proxyBox.Text ?? "").Trim();
            if (_larkCliCard != null)
            {
                _cfg.LarkCliEnabled = _larkCliCard.ConnectChecked;
                if (!string.IsNullOrEmpty(_larkCliCard.DetectedBinaryPath))
                    _cfg.LarkCliPath = _larkCliCard.DetectedBinaryPath;
            }
            _cfg.EmojiReactionsEnabled = _emojiReactionsCheck.IsChecked == true;
            _cfg.TypingContinuationEnabled = _typingContinuationCheck.IsChecked == true;

            _cfg.EvolutionEnabled = _evolutionEnableCheck.IsChecked == true;
            _cfg.EvolutionModel = (_expertModelCombo.Text ?? "").Trim();
            _cfg.EvolutionUseSeparateProvider = _expertSeparateCheck.IsChecked == true;
            if (_cfg.EvolutionUseSeparateProvider)
            {
                var expPreset = SelectedPreset(_expertProviderCombo);
                _cfg.EvolutionProviderId = expPreset.Id;
                _cfg.EvolutionProviderKind = expPreset.Kind;
                _cfg.EvolutionBaseUrl = (_expertBaseUrlBox.Text ?? "").Trim();
                _cfg.EvolutionProxyUrl = (_expertProxyBox.Text ?? "").Trim();
                string typedExpKey = (_expertApiKeyBox.Password ?? "").Trim();
                if (typedExpKey.Length > 0) SecureKeyStore.SaveKey("expert_" + expPreset.Id, typedExpKey);
            }

            var themeItem = _overlayThemeCombo.SelectedItem as ComboBoxItem;
            _cfg.OverlayThemeMode = themeItem != null ? (themeItem.Tag as string ?? "auto") : "auto";
            var adoptActionItem = _adoptActionCombo.SelectedItem as ComboBoxItem;
            _cfg.AdoptAction = adoptActionItem != null ? (adoptActionItem.Tag as string ?? "fill") : "fill";

            _cfg.UserDisplayName = (_selfNameBox.Text ?? "").Trim();
            _cfg.UserRoleContext = (_roleBox.Text ?? "").Trim();
            _cfg.WhitelistOnly = _whitelistCheck.IsChecked == true;
            _cfg.VisualFallbackEnabled = _visionCheck.IsChecked == true;
            _cfg.AlwaysAttachScreenshot = _alwaysVisionCheck.IsChecked == true;
            _cfg.MockMode = _mockCheck.IsChecked == true;
            _cfg.AllowedChats = GetWhitelistLines();
            _cfg.OnboardingCompleted = true;

            StartupManager.SetEnabled(_autoStartCheck.IsChecked == true);
            ConfigStore.Save(_cfg);
            if (_onSaved != null) _onSaved(_cfg);
            Close();
        }
    }
}
