using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace LarkPredictWin
{
    /// <summary>
    /// Reusable Washi Bauhaus card for optional lark-cli auto-detection, installation guidance,
    /// config init / IM OAuth login, and explicit opt-in / opt-out (shared by Onboarding & Setup).
    /// </summary>
    public sealed class LarkCliSetupCard : Border
    {
        private readonly LarkCliClient _cli;
        private readonly AppConfig _cfg;
        private readonly bool _isOnboarding;
        private readonly Action<LarkCliEnvStatus> _onStatusUpdated;

        private TextBlock _statusText;
        private TextBlock _hintText;
        private CheckBox _connectCheck;
        private WrapPanel _actionsPanel;
        private TextBlock _authProgressText;
        private LarkCliEnvStatus _lastStatus;
        private bool _isBusy;
        private bool _userToggledCheck;
        private bool _sawNotReadyBefore;
        private CancellationTokenSource _loginCts;

        public bool IsReady
        {
            get { return _lastStatus != null && _lastStatus.IsReadyForUserIm; }
        }

        public bool ConnectChecked
        {
            get { return _connectCheck != null && _connectCheck.IsEnabled && _connectCheck.IsChecked == true; }
        }

        public string DetectedBinaryPath
        {
            get { return _lastStatus != null ? (_lastStatus.BinaryPath ?? "") : ""; }
        }

        public string DetectedUserName
        {
            get { return _lastStatus != null ? (_lastStatus.UserName ?? "") : ""; }
        }

        public LarkCliSetupCard(LarkCliClient cli, AppConfig cfg, bool isOnboarding, Action<LarkCliEnvStatus> onStatusUpdated = null)
        {
            _cli = cli ?? new LarkCliClient();
            _cfg = cfg ?? new AppConfig();
            _isOnboarding = isOnboarding;
            _onStatusUpdated = onStatusUpdated;

            Background = WashiTheme.SurfacePaperPure;
            BorderBrush = WashiTheme.BorderHairline;
            BorderThickness = new Thickness(1);
            CornerRadius = new CornerRadius(8);
            Padding = new Thickness(13, 10, 13, 10);
            Margin = new Thickness(0, 0, 0, 10);

            BuildContent();
            Unloaded += (s, e) => CancelLogin();
        }

        private void BuildContent()
        {
            var root = new StackPanel();

            var hdr = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
            var title = new TextBlock
            {
                Text = "飞书增强连接（lark-cli · 可选）",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.InkPrimary,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(title, Dock.Left);
            hdr.Children.Add(title);

            var recheckBtn = WashiTheme.CreateGhostButton("重新检测", (s, e) => RefreshStatusAsync(), new Thickness(8, 2, 8, 2));
            recheckBtn.FontSize = 11;
            recheckBtn.HorizontalAlignment = HorizontalAlignment.Right;
            hdr.Children.Add(recheckBtn);
            root.Children.Add(hdr);

            _statusText = new TextBlock
            {
                Text = "○ 正在检测本机 lark-cli 安装与登录状态…",
                FontSize = 11.5,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 5)
            };
            root.Children.Add(_statusText);

            _connectCheck = new CheckBox
            {
                IsChecked = _cfg.LarkCliEnabled,
                IsEnabled = false,
                Content = new TextBlock
                {
                    Text = "连接 lark-cli（补全聊天历史提升准确度，并解锁一键表情水滴）",
                    FontSize = 12,
                    Foreground = WashiTheme.InkPrimary,
                    TextWrapping = TextWrapping.Wrap
                },
                Margin = new Thickness(0, 2, 0, 5),
                VerticalContentAlignment = VerticalAlignment.Center,
                Visibility = Visibility.Collapsed
            };
            _connectCheck.Click += (s, e) => { _userToggledCheck = true; };
            root.Children.Add(_connectCheck);

            _hintText = new TextBlock
            {
                Text = "不安装或不连接也可正常使用文字回复预测（仅不提供表情水滴）。",
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 4)
            };
            root.Children.Add(_hintText);

            _actionsPanel = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 0) };
            root.Children.Add(_actionsPanel);

            _authProgressText = new TextBlock
            {
                FontSize = 11,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 5, 0, 0),
                Visibility = Visibility.Collapsed
            };
            root.Children.Add(_authProgressText);

            Child = root;
        }

        public void CancelLogin()
        {
            if (_loginCts != null)
            {
                try { _loginCts.Cancel(); } catch { }
                _loginCts = null;
            }
        }

        public async void RefreshStatusAsync()
        {
            if (_isBusy) return;
            _isBusy = true;
            _statusText.Text = "○ 正在检测本机 lark-cli…";
            _statusText.Foreground = WashiTheme.InkMuted;
            try
            {
                var st = await _cli.DetectEnvironmentAsync(_cfg.LarkCliPath);
                _lastStatus = st;
                RenderStatus(st);
                if (_onStatusUpdated != null) _onStatusUpdated(st);
            }
            catch (Exception ex)
            {
                _statusText.Text = "○ 检测失败：" + ex.Message;
                _statusText.Foreground = WashiTheme.InkMuted;
            }
            finally
            {
                _isBusy = false;
            }
        }

        private void RenderStatus(LarkCliEnvStatus st)
        {
            _actionsPanel.Children.Clear();
            if (st == null) return;

            if (st.IsReadyForUserIm)
            {
                string who = !string.IsNullOrEmpty(st.UserName) ? ("（" + st.UserName + "）") : "";
                _statusText.Text = "● 已检测到 lark-cli 且已登录飞书" + who;
                _statusText.Foreground = WashiTheme.Success;

                _connectCheck.Visibility = Visibility.Visible;
                _connectCheck.IsEnabled = true;
                if (!_userToggledCheck)
                {
                    // Auto-check during onboarding OR right after user completes login inside this window
                    _connectCheck.IsChecked = (_isOnboarding || _sawNotReadyBefore) ? true : _cfg.LarkCliEnabled;
                }
                _hintText.Text = "开启后可读取完整上下文提升回复准确度并解锁一键表情水滴；取消勾选则仅纯读屏、不显示表情水滴。";
                return;
            }

            _sawNotReadyBefore = true;

            if (st.Installed)
            {
                _statusText.Text = "◐ 已检测到 lark-cli，但尚未完成配置/登录 · " + (st.DetailMessage ?? "");
                _statusText.Foreground = WashiTheme.Warning;
                _connectCheck.Visibility = Visibility.Collapsed;
                _connectCheck.IsEnabled = false;
                _connectCheck.IsChecked = false;
                _hintText.Text = "按下方按钮完成飞书配置与 IM 授权即可解锁准确度增强 + 表情水滴；暂不配置可直接跳过（不显示表情水滴）。";

                if (!st.ConfigInitialized)
                {
                    var initBtn = WashiTheme.CreatePaperButton("① 初始化配置 (config init)", (s, e) =>
                    {
                        try { LarkCliClient.LaunchConfigInitInTerminal(st.BinaryPath); }
                        catch (Exception ex) { MessageBox.Show("启动终端失败：" + ex.Message, "提示"); }
                    }, new Thickness(10, 4, 10, 4));
                    initBtn.FontSize = 11;
                    initBtn.Margin = new Thickness(0, 0, 8, 4);
                    _actionsPanel.Children.Add(initBtn);
                }

                var loginBtn = WashiTheme.CreatePaperButton(
                    st.ConfigInitialized ? "登录飞书授权 (IM)" : "② 登录飞书授权 (IM)",
                    (s, e) => StartGuidedLoginAsync(st.BinaryPath),
                    new Thickness(10, 4, 10, 4));
                loginBtn.FontSize = 11;
                loginBtn.Margin = new Thickness(0, 0, 8, 4);
                _actionsPanel.Children.Add(loginBtn);

                var termLoginBtn = WashiTheme.CreateGhostButton("终端手动登录", (s, e) =>
                {
                    try { LarkCliClient.LaunchInteractiveLoginInTerminal(st.BinaryPath); }
                    catch (Exception ex) { MessageBox.Show("启动终端失败：" + ex.Message, "提示"); }
                }, new Thickness(8, 4, 8, 4));
                termLoginBtn.FontSize = 11;
                termLoginBtn.Margin = new Thickness(0, 0, 0, 4);
                _actionsPanel.Children.Add(termLoginBtn);
                return;
            }

            // Not installed
            _statusText.Text = "○ 未检测到 lark-cli";
            _statusText.Foreground = WashiTheme.InkMuted;
            _connectCheck.Visibility = Visibility.Collapsed;
            _connectCheck.IsEnabled = false;
            _connectCheck.IsChecked = false;
            _hintText.Text = "安装并连接 lark-cli 可提升聊天上下文准确度并解锁一键表情水滴；不安装可直接跳过，照常使用纯读屏文字预测。";

            if (st.NpmAvailable)
            {
                var installBtn = WashiTheme.CreatePaperButton("一键安装 lark-cli", (s, e) =>
                {
                    try
                    {
                        LarkCliClient.LaunchInstallInTerminal(st.NpmPath);
                        _authProgressText.Visibility = Visibility.Visible;
                        _authProgressText.Text = "已在终端启动 npm install -g @larksuite/cli；安装完成后点击右上角「重新检测」，按提示完成 config init 与飞书授权即可。";
                    }
                    catch (Exception ex)
                    {
                        MessageBox.Show("启动安装终端失败：" + ex.Message, "提示");
                    }
                }, new Thickness(10, 4, 10, 4));
                installBtn.FontSize = 11;
                installBtn.Margin = new Thickness(0, 0, 8, 4);
                _actionsPanel.Children.Add(installBtn);
            }
            else
            {
                var nodeBtn = WashiTheme.CreatePaperButton("下载 Node.js (含 npm)", (s, e) =>
                {
                    try { Process.Start(new ProcessStartInfo("https://nodejs.org/") { UseShellExecute = true }); }
                    catch { }
                }, new Thickness(10, 4, 10, 4));
                nodeBtn.FontSize = 11;
                nodeBtn.Margin = new Thickness(0, 0, 8, 4);
                _actionsPanel.Children.Add(nodeBtn);
            }

            var copyCmdBtn = WashiTheme.CreateGhostButton("复制安装与配置命令", (s, e) =>
            {
                try
                {
                    Clipboard.SetText("npm install -g @larksuite/cli && lark-cli config init --new && lark-cli auth login --domain im");
                    _authProgressText.Visibility = Visibility.Visible;
                    _authProgressText.Text = "已复制命令到剪贴板：在终端运行完成后，点击右上角「重新检测」。";
                }
                catch { }
            }, new Thickness(8, 4, 8, 4));
            copyCmdBtn.FontSize = 11;
            copyCmdBtn.Margin = new Thickness(0, 0, 0, 4);
            _actionsPanel.Children.Add(copyCmdBtn);
        }

        private async void StartGuidedLoginAsync(string binaryPath)
        {
            CancelLogin();
            _loginCts = new CancellationTokenSource();
            var ct = _loginCts.Token;

            _authProgressText.Visibility = Visibility.Visible;
            _authProgressText.Foreground = WashiTheme.InkSecondary;
            _authProgressText.Text = "正在向飞书申请 IM 授权链接…";

            var started = await _cli.StartDeviceLoginAsync(binaryPath, ct);
            if (ct.IsCancellationRequested) return;

            if (!started.Ok || string.IsNullOrEmpty(started.VerificationUrl))
            {
                _authProgressText.Text = started.Message + "（已为你改用终端引导登录）";
                try { LarkCliClient.LaunchInteractiveLoginInTerminal(binaryPath); } catch { }
                return;
            }

            try
            {
                Process.Start(new ProcessStartInfo(started.VerificationUrl) { UseShellExecute = true });
            }
            catch { }

            _authProgressText.Text = "已在浏览器打开飞书授权页，请点「同意授权」，完成后此处会自动刷新…";
            bool ok = await _cli.CompleteDeviceLoginAsync(binaryPath, started.DeviceCode, ct);
            if (ct.IsCancellationRequested) return;

            if (ok)
            {
                _authProgressText.Foreground = WashiTheme.Success;
                _authProgressText.Text = "● 飞书授权成功！正在刷新状态…";
                _userToggledCheck = false;
                _cfg.LarkCliEnabled = true;
                RefreshStatusAsync();
            }
            else
            {
                _authProgressText.Foreground = WashiTheme.Warning;
                _authProgressText.Text = "授权尚未完成或已超时，可重试或点击「终端手动登录」。";
            }
        }
    }

    /// <summary>
    /// Washi Bauhaus (和纸墨迹) 3-step in-app Landing Onboarding Window.
    /// Replaces external HTML manuals: Welcome -> Verify Model Key -> Live Feishu Activation -> Immediately Ready.
    /// </summary>
    public sealed class OnboardingWindow : Window
    {
        private readonly AppConfig _cfg;
        private readonly LlmClient _llm;
        private readonly LarkCliClient _larkCli;
        private readonly Func<string> _probeLiveFeishuChatName;
        private readonly Action<AppConfig, bool> _onCompleted;

        private int _step = 1;
        private bool _updatingPreset;
        private bool _isVerifying;
        private string _detectedChatName = "";
        private DispatcherTimer _feishuPollTimer;
        private bool _isPollingFeishu;

        // Top progress bar & counter
        private Border _prog1, _prog2, _prog3;
        private TextBlock _stepCounterText;

        // 3 Step views
        private Grid _view1;
        private Grid _view2;
        private Grid _view3;

        // Step 2 controls
        private ComboBox _providerCombo;
        private PasswordBox _apiKeyBox;
        private TextBlock _verifyMsgText;
        private Button _customToggleBtn;
        private Grid _customBox;
        private ComboBox _modelCombo;
        private TextBox _baseUrlBox;
        private TextBox _proxyBox;
        private Button _verifyNextBtn;
        private Button _skipVerifyBtn;

        // Step 3 controls
        private TextBlock _feishuStatusText;
        private RadioButton _radWhitelist;
        private TextBlock _radWhitelistText;
        private RadioButton _radAllChats;
        private LarkCliSetupCard _larkCliCard;
        private TextBox _selfNameBox;
        private TextBox _roleBox;
        private CheckBox _autoStartCheck;

        public OnboardingWindow(
            AppConfig cfg,
            LlmClient llm,
            LarkCliClient larkCli,
            Func<string> probeLiveFeishuChatName,
            Action<AppConfig, bool> onCompleted)
        {
            _cfg = cfg ?? new AppConfig();
            _llm = llm ?? new LlmClient();
            _larkCli = larkCli ?? new LarkCliClient();
            _probeLiveFeishuChatName = probeLiveFeishuChatName;
            _onCompleted = onCompleted;

            Title = "LarkPredict";
            Width = 600;
            Height = 560;
            ResizeMode = ResizeMode.NoResize;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = WashiTheme.SurfaceWashi;
            Foreground = WashiTheme.InkPrimary;
            FontFamily = WashiTheme.BodyFont;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;

            var winIcon = AppIconHelper.LoadWpfWindowIcon();
            if (winIcon != null) Icon = winIcon;

            BuildUi();
            LoadInitialValues();
            SetStep(1);

            Activated += (s, e) =>
            {
                if (_step == 3 && _larkCliCard != null && !_larkCliCard.IsReady)
                {
                    _larkCliCard.RefreshStatusAsync();
                }
            };
            Closed += (s, e) => StopFeishuPoll();
        }

        private void BuildUi()
        {
            var outer = new DockPanel { LastChildFill = true };

            // --- Minimal Editorial Top Bar + 2px Bauhaus 3-Segment Progress Line ---
            var topChrome = new StackPanel { Background = WashiTheme.SurfaceWashi };
            var barDock = new DockPanel { Margin = new Thickness(24, 12, 24, 10) };

            var brandMicro = WashiTheme.CreateMicroLabel("LARKPREDICT · WINDOWS ALPHA", WashiTheme.InkMuted);
            DockPanel.SetDock(brandMicro, Dock.Left);
            barDock.Children.Add(brandMicro);

            _stepCounterText = new TextBlock
            {
                Text = "01 / 03",
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11.5,
                Foreground = WashiTheme.InkMuted,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            barDock.Children.Add(_stepCounterText);
            topChrome.Children.Add(barDock);

            var progGrid = new Grid { Height = 2, Background = WashiTheme.SurfaceSand };
            progGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            progGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            progGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            _prog1 = new Border { Background = WashiTheme.InkPrimary };
            _prog2 = new Border { Background = Brushes.Transparent };
            _prog3 = new Border { Background = Brushes.Transparent };
            Grid.SetColumn(_prog1, 0);
            Grid.SetColumn(_prog2, 1);
            Grid.SetColumn(_prog3, 2);
            progGrid.Children.Add(_prog1);
            progGrid.Children.Add(_prog2);
            progGrid.Children.Add(_prog3);
            topChrome.Children.Add(progGrid);

            DockPanel.SetDock(topChrome, Dock.Top);
            outer.Children.Add(topChrome);

            var stage = new Grid();
            _view1 = BuildStep1Welcome();
            _view2 = BuildStep2Connect();
            _view3 = BuildStep3Activate();
            stage.Children.Add(_view1);
            stage.Children.Add(_view2);
            stage.Children.Add(_view3);
            outer.Children.Add(stage);

            Content = outer;
        }

        private Grid BuildStep1Welcome()
        {
            var g = new Grid { Margin = new Thickness(28, 24, 28, 22) };
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var main = new StackPanel { VerticalAlignment = VerticalAlignment.Center };

            // Hero: Bear 2 + Title + 1-line ELI5 pitch
            var hero = new DockPanel { Margin = new Thickness(0, 0, 0, 24) };
            var bearSrc = AppIconHelper.LoadBearHeaderImage();
            if (bearSrc != null)
            {
                var bearImg = new Image
                {
                    Source = bearSrc,
                    Width = 68,
                    Height = 68,
                    Margin = new Thickness(0, 0, 18, 0),
                    VerticalAlignment = VerticalAlignment.Center
                };
                RenderOptions.SetBitmapScalingMode(bearImg, BitmapScalingMode.HighQuality);
                DockPanel.SetDock(bearImg, Dock.Left);
                hero.Children.Add(bearImg);
            }

            var heroText = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            heroText.Children.Add(new TextBlock
            {
                Text = "LarkPredict",
                FontSize = 24,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary
            });
            heroText.Children.Add(new TextBlock
            {
                Text = "在飞书输入框正上方悄悄浮出 3 条自然短回复，点击或按快捷键无痕填入，帮你省掉重复打字。",
                FontSize = 13,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 20,
                Margin = new Thickness(0, 6, 0, 0)
            });
            hero.Children.Add(heroText);
            main.Children.Add(hero);

            // 3 quiet hairline privacy promises
            main.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 0, 0, 18)));
            var cols = new Grid();
            cols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cols.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            cols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cols.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            cols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var c1 = BuildTrustColumn("只看当前飞书窗", "绝不监听其他软件或全局按键");
            var c2 = BuildTrustColumn("默认不替你发消息", "只填入输入框，回车由你按；想点了就发可在设置里开");
            var c3 = BuildTrustColumn("密钥纯本机加密", "直连模型接口，无第三方中转");
            c1.Margin = new Thickness(0, 0, 12, 0);
            c2.Margin = new Thickness(14, 0, 12, 0);
            c3.Margin = new Thickness(14, 0, 0, 0);

            var v1 = WashiTheme.CreateHairlineV(new Thickness(0));
            var v2 = WashiTheme.CreateHairlineV(new Thickness(0));
            Grid.SetColumn(c1, 0);
            Grid.SetColumn(v1, 1);
            Grid.SetColumn(c2, 2);
            Grid.SetColumn(v2, 3);
            Grid.SetColumn(c3, 4);
            cols.Children.Add(c1);
            cols.Children.Add(v1);
            cols.Children.Add(c2);
            cols.Children.Add(v2);
            cols.Children.Add(c3);
            main.Children.Add(cols);
            main.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 0)));

            Grid.SetRow(main, 0);
            g.Children.Add(main);

            // Footer
            var footer = new DockPanel { Margin = new Thickness(0, 14, 0, 0) };
            var demoBtn = WashiTheme.CreateGhostButton("先开演示模式试手感 →", StartMockDemoClicked, new Thickness(10, 7, 10, 7));
            DockPanel.SetDock(demoBtn, Dock.Left);
            footer.Children.Add(demoBtn);

            var startBtn = WashiTheme.CreatePrimaryInkButton("开始配置 →", (s, e) => SetStep(2), new Thickness(24, 8, 24, 8));
            startBtn.HorizontalAlignment = HorizontalAlignment.Right;
            footer.Children.Add(startBtn);

            Grid.SetRow(footer, 1);
            g.Children.Add(footer);
            return g;
        }

        private static StackPanel BuildTrustColumn(string title, string desc)
        {
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.InkPrimary
            });
            sp.Children.Add(new TextBlock
            {
                Text = desc,
                FontSize = 11.5,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 17,
                Margin = new Thickness(0, 4, 0, 0)
            });
            return sp;
        }

        private Grid BuildStep2Connect()
        {
            var g = new Grid { Margin = new Thickness(28, 20, 28, 22), Visibility = Visibility.Collapsed };
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            var main = new StackPanel();

            main.Children.Add(new TextBlock
            {
                Text = "连接你的 AI 模型",
                FontSize = 18,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary
            });
            main.Children.Add(new TextBlock
            {
                Text = "已默认配好公司内部 AI 网关与高速模型，粘入你的 API Key 点继续即可自动测通。",
                FontSize = 12,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 4, 0, 16)
            });

            main.Children.Add(MakeLabel("AI 入口"));
            _providerCombo = new ComboBox
            {
                Height = 33,
                Margin = new Thickness(0, 4, 0, 12),
                Background = WashiTheme.SurfacePaperPure,
                Foreground = WashiTheme.InkPrimary,
                BorderBrush = WashiTheme.BorderTaupe,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12.5
            };
            foreach (var p in ProviderCatalog.Presets)
                _providerCombo.Items.Add(new ComboBoxItem { Content = p.DisplayName, Tag = p.Id });
            _providerCombo.SelectionChanged += ProviderSelectionChanged;
            main.Children.Add(_providerCombo);

            main.Children.Add(MakeLabel("API Key（经 Windows DPAPI 本机加密保存）"));
            _apiKeyBox = new PasswordBox
            {
                Height = 33,
                Padding = new Thickness(8, 5, 8, 5),
                Margin = new Thickness(0, 4, 0, 4)
            };
            WashiTheme.StyleTextInput(_apiKeyBox);
            _apiKeyBox.KeyDown += (s, e) =>
            {
                if (e.Key == Key.Enter && !_isVerifying) VerifyAndContinueClicked(s, null);
            };
            main.Children.Add(_apiKeyBox);

            _verifyMsgText = new TextBlock
            {
                FontSize = 11.5,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap,
                MinHeight = 18,
                Margin = new Thickness(0, 2, 0, 8)
            };
            main.Children.Add(_verifyMsgText);

            _customToggleBtn = WashiTheme.CreateGhostButton("▸ 切换模型或自定义接口地址 / 代理", ToggleCustomClicked, new Thickness(4, 3, 8, 3));
            _customToggleBtn.HorizontalAlignment = HorizontalAlignment.Left;
            _customToggleBtn.FontSize = 11.5;
            main.Children.Add(_customToggleBtn);

            _customBox = new Grid { Visibility = Visibility.Collapsed, Margin = new Thickness(0, 8, 0, 4) };
            _customBox.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            _customBox.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
            _customBox.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.4, GridUnitType.Star) });
            _customBox.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            _customBox.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var modStack = new StackPanel();
            modStack.Children.Add(MakeLabel("模型名"));
            _modelCombo = new ComboBox
            {
                Height = 30,
                IsEditable = true,
                Margin = new Thickness(0, 3, 0, 8),
                Background = WashiTheme.SurfacePaperPure,
                Foreground = WashiTheme.InkPrimary,
                BorderBrush = WashiTheme.BorderTaupe,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11.5
            };
            modStack.Children.Add(_modelCombo);
            Grid.SetColumn(modStack, 0);
            Grid.SetRow(modStack, 0);
            _customBox.Children.Add(modStack);

            var urlStack = new StackPanel();
            urlStack.Children.Add(MakeLabel("API Base URL"));
            _baseUrlBox = MakeInput();
            _baseUrlBox.FontFamily = WashiTheme.MonoFont;
            _baseUrlBox.FontSize = 11.5;
            urlStack.Children.Add(_baseUrlBox);
            Grid.SetColumn(urlStack, 2);
            Grid.SetRow(urlStack, 0);
            _customBox.Children.Add(urlStack);

            var proxyStack = new StackPanel();
            proxyStack.Children.Add(MakeLabel("HTTP 代理（选填，留空跟随系统代理）"));
            _proxyBox = MakeInput();
            _proxyBox.FontFamily = WashiTheme.MonoFont;
            _proxyBox.FontSize = 11.5;
            proxyStack.Children.Add(_proxyBox);
            Grid.SetColumn(proxyStack, 0);
            Grid.SetColumnSpan(proxyStack, 3);
            Grid.SetRow(proxyStack, 1);
            _customBox.Children.Add(proxyStack);

            main.Children.Add(_customBox);
            scroll.Content = main;
            Grid.SetRow(scroll, 0);
            g.Children.Add(scroll);

            // Footer
            var footerWrap = new StackPanel();
            footerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 10, 0, 12)));
            var footer = new DockPanel();
            var backBtn = WashiTheme.CreateGhostButton("← 返回", (s, e) => SetStep(1), new Thickness(10, 7, 10, 7));
            DockPanel.SetDock(backBtn, Dock.Left);
            footer.Children.Add(backBtn);

            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            _skipVerifyBtn = WashiTheme.CreateGhostButton("暂不测通，直接下一步", SkipVerifyClicked, new Thickness(10, 7, 10, 7));
            _skipVerifyBtn.Visibility = Visibility.Collapsed;
            _skipVerifyBtn.Margin = new Thickness(0, 0, 8, 0);

            _verifyNextBtn = WashiTheme.CreatePrimaryInkButton("验证并继续 →", VerifyAndContinueClicked, new Thickness(22, 8, 22, 8));
            rightBtns.Children.Add(_skipVerifyBtn);
            rightBtns.Children.Add(_verifyNextBtn);
            footer.Children.Add(rightBtns);
            footerWrap.Children.Add(footer);

            Grid.SetRow(footerWrap, 1);
            g.Children.Add(footerWrap);
            return g;
        }

        private Grid BuildStep3Activate()
        {
            var g = new Grid { Margin = new Thickness(28, 18, 28, 20), Visibility = Visibility.Collapsed };
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var scroll3 = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            var main = new StackPanel();

            var hdrDock = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
            var hdrTitle = new TextBlock
            {
                Text = "连上飞书，即刻可用",
                FontSize = 18,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary
            };
            DockPanel.SetDock(hdrTitle, Dock.Left);
            hdrDock.Children.Add(hdrTitle);

            _feishuStatusText = new TextBlock
            {
                Text = "○ 正在侦测飞书窗口…",
                FontSize = 12,
                Foreground = WashiTheme.InkMuted,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            hdrDock.Children.Add(_feishuStatusText);
            main.Children.Add(hdrDock);

            // Scope selection card
            var scopeBox = new Border
            {
                Background = WashiTheme.SurfacePaperPure,
                BorderBrush = WashiTheme.BorderHairline,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(14, 11, 14, 11),
                Margin = new Thickness(0, 0, 0, 12)
            };
            var scopeStack = new StackPanel();

            _radWhitelistText = new TextBlock
            {
                Text = "仅对我挑选的群生效（省 Token，打开飞书点右上角「＋ 加白名单」启用）",
                FontSize = 12.5,
                Foreground = WashiTheme.InkPrimary,
                TextWrapping = TextWrapping.Wrap
            };
            _radWhitelist = new RadioButton
            {
                GroupName = "ActivateScope",
                IsChecked = true,
                Content = _radWhitelistText,
                Margin = new Thickness(0, 0, 0, 9),
                VerticalContentAlignment = VerticalAlignment.Center
            };

            _radAllChats = new RadioButton
            {
                GroupName = "ActivateScope",
                Content = new TextBlock
                {
                    Text = "对所有飞书会话自动生效（不设白名单，遇到大群随时可一键静音）",
                    FontSize = 12.5,
                    Foreground = WashiTheme.InkSecondary,
                    TextWrapping = TextWrapping.Wrap
                },
                VerticalContentAlignment = VerticalAlignment.Center
            };

            scopeStack.Children.Add(_radWhitelist);
            scopeStack.Children.Add(_radAllChats);
            scopeBox.Child = scopeStack;
            main.Children.Add(scopeBox);

            // Optional lark-cli auto-detect & guided setup card
            _larkCliCard = new LarkCliSetupCard(_larkCli, _cfg, true, st =>
            {
                if (st != null && !string.IsNullOrEmpty(st.UserName) && string.IsNullOrWhiteSpace(_selfNameBox.Text))
                {
                    _selfNameBox.Text = st.UserName;
                }
            });
            main.Children.Add(_larkCliCard);

            // Optional 2-column compact identity fields
            var optGrid = new Grid { Margin = new Thickness(0, 0, 0, 10) };
            optGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            optGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
            optGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var nameCol = new StackPanel();
            nameCol.Children.Add(MakeLabel("你的飞书名（选填，助群聊认出自己）"));
            _selfNameBox = MakeInput();
            nameCol.Children.Add(_selfNameBox);
            Grid.SetColumn(nameCol, 0);
            optGrid.Children.Add(nameCol);

            var roleCol = new StackPanel();
            roleCol.Children.Add(MakeLabel("一句话风格（选填，如：简洁直接）"));
            _roleBox = MakeInput();
            roleCol.Children.Add(_roleBox);
            Grid.SetColumn(roleCol, 2);
            optGrid.Children.Add(roleCol);
            main.Children.Add(optGrid);

            _autoStartCheck = new CheckBox
            {
                IsChecked = true,
                Content = new TextBlock
                {
                    Text = "开机自动启动 LarkPredict（仅当前用户生效，无需管理员权限）",
                    FontSize = 12,
                    Foreground = WashiTheme.InkSecondary
                },
                Margin = new Thickness(0, 0, 0, 12),
                VerticalContentAlignment = VerticalAlignment.Center
            };
            main.Children.Add(_autoStartCheck);

            // Clean 2-shortcut Sandstone strip (in-app cheat sheet replacing external manual)
            var shortcutStrip = new Border
            {
                Background = WashiTheme.SurfaceSand,
                BorderBrush = WashiTheme.BorderTaupe,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(12, 8, 12, 8)
            };
            var scDock = new DockPanel();
            var scLeft = new TextBlock
            {
                Text = "Alt + 1 / 2 / 3  无痕填入输入框（默认不自动发送）",
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11.5,
                Foreground = WashiTheme.InkPrimary,
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(scLeft, Dock.Left);
            scDock.Children.Add(scLeft);

            var scRight = new TextBlock
            {
                Text = "Ctrl + Alt + P  随时手动唤出",
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11.5,
                Foreground = WashiTheme.InkSecondary,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };
            scDock.Children.Add(scRight);
            shortcutStrip.Child = scDock;
            main.Children.Add(shortcutStrip);

            scroll3.Content = main;
            Grid.SetRow(scroll3, 0);
            g.Children.Add(scroll3);

            // Footer
            var footerWrap = new StackPanel();
            footerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 10, 0, 12)));
            var footer = new DockPanel();
            var backBtn = WashiTheme.CreateGhostButton("← 上一步", (s, e) => SetStep(2), new Thickness(10, 7, 10, 7));
            DockPanel.SetDock(backBtn, Dock.Left);
            footer.Children.Add(backBtn);

            var finishBtn = WashiTheme.CreatePrimaryInkButton("完成并开始使用", FinishClicked, new Thickness(24, 8, 24, 8));
            finishBtn.HorizontalAlignment = HorizontalAlignment.Right;
            footer.Children.Add(finishBtn);
            footerWrap.Children.Add(footer);

            Grid.SetRow(footerWrap, 1);
            g.Children.Add(footerWrap);
            return g;
        }

        private static TextBlock MakeLabel(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 11.5,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap
            };
        }

        private static TextBox MakeInput()
        {
            var tb = new TextBox
            {
                Height = 30,
                Padding = new Thickness(8, 4, 8, 4),
                Margin = new Thickness(0, 3, 0, 6)
            };
            WashiTheme.StyleTextInput(tb);
            return tb;
        }

        private void LoadInitialValues()
        {
            _updatingPreset = true;
            try
            {
                SelectComboByTag(_providerCombo, _cfg.ProviderId);
                var preset = SelectedPreset();
                ApplyPresetModels(preset, _cfg.Model);
                _baseUrlBox.Text = string.IsNullOrWhiteSpace(_cfg.BaseUrl) ? preset.DefaultBaseUrl : _cfg.BaseUrl;
                _proxyBox.Text = _cfg.ProxyUrl ?? "";
                RefreshKeyHint(preset);

                _selfNameBox.Text = _cfg.UserDisplayName ?? "";
                _roleBox.Text = _cfg.UserRoleContext ?? "";
                _autoStartCheck.IsChecked = !_cfg.OnboardingCompleted || StartupManager.IsEnabled();
            }
            finally
            {
                _updatingPreset = false;
            }
        }

        private void SetStep(int n)
        {
            _step = n;
            _view1.Visibility = n == 1 ? Visibility.Visible : Visibility.Collapsed;
            _view2.Visibility = n == 2 ? Visibility.Visible : Visibility.Collapsed;
            _view3.Visibility = n == 3 ? Visibility.Visible : Visibility.Collapsed;

            _prog1.Background = n >= 1 ? WashiTheme.InkPrimary : Brushes.Transparent;
            _prog2.Background = n >= 2 ? WashiTheme.InkPrimary : Brushes.Transparent;
            _prog3.Background = n >= 3 ? WashiTheme.InkPrimary : Brushes.Transparent;
            _stepCounterText.Text = string.Format("0{0} / 03", n);

            if (n == 2)
            {
                StopFeishuPoll();
                _apiKeyBox.Focus();
            }
            else if (n == 3)
            {
                StartFeishuPoll();
                if (_larkCliCard != null) _larkCliCard.RefreshStatusAsync();
            }
            else
            {
                StopFeishuPoll();
            }
        }

        private void StartFeishuPoll()
        {
            PollFeishuOnceAsync();
            if (_feishuPollTimer == null)
            {
                _feishuPollTimer = new DispatcherTimer(DispatcherPriority.Background, Dispatcher)
                {
                    Interval = TimeSpan.FromMilliseconds(1100)
                };
                _feishuPollTimer.Tick += (s, e) => PollFeishuOnceAsync();
            }
            _feishuPollTimer.Start();
        }

        private void StopFeishuPoll()
        {
            if (_feishuPollTimer != null) _feishuPollTimer.Stop();
        }

        private void PollFeishuOnceAsync()
        {
            if (_isPollingFeishu || _probeLiveFeishuChatName == null) return;
            _isPollingFeishu = true;
            Task.Run(() =>
            {
                string chat = "";
                try { chat = (_probeLiveFeishuChatName() ?? "").Trim(); } catch { }
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    _isPollingFeishu = false;
                    if (_step != 3) return;
                    _detectedChatName = chat;
                    if (!string.IsNullOrEmpty(chat))
                    {
                        string clipped = chat.Length > 18 ? chat.Substring(0, 18) + "…" : chat;
                        _feishuStatusText.Text = "● 已连上飞书 · " + clipped;
                        _feishuStatusText.Foreground = WashiTheme.Success;
                        _radWhitelistText.Text = "仅对我挑选的群生效（已自动勾选「" + clipped + "」，省 Token）";
                    }
                    else
                    {
                        _feishuStatusText.Text = "○ 暂未检测到已打开的飞书窗口";
                        _feishuStatusText.Foreground = WashiTheme.InkMuted;
                        _radWhitelistText.Text = "仅对我挑选的群生效（打开飞书后，点右上角「＋ 加白名单」即可启用）";
                    }
                }));
            });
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

        private ProviderPreset SelectedPreset()
        {
            var item = _providerCombo.SelectedItem as ComboBoxItem;
            string id = item != null ? (item.Tag as string ?? ProviderCatalog.Presets[0].Id) : ProviderCatalog.Presets[0].Id;
            return ProviderCatalog.FindById(id);
        }

        private void ApplyPresetModels(ProviderPreset preset, string currentModel)
        {
            _modelCombo.Items.Clear();
            foreach (var m in preset.SuggestedModels) _modelCombo.Items.Add(m);
            _modelCombo.Text = string.IsNullOrWhiteSpace(currentModel) ? preset.DefaultModel : currentModel;
        }

        private void RefreshKeyHint(ProviderPreset preset)
        {
            if (SecureKeyStore.HasKey(preset.Id))
            {
                _verifyMsgText.Text = "● 本机已保存加密 Key（可直接点「验证并继续」，或输入新 Key 替换）";
                _verifyMsgText.Foreground = WashiTheme.Success;
            }
            else
            {
                _verifyMsgText.Text = "○ " + preset.KeyHint;
                _verifyMsgText.Foreground = WashiTheme.InkMuted;
            }
        }

        private void ProviderSelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_updatingPreset) return;
            var preset = SelectedPreset();
            ApplyPresetModels(preset, preset.DefaultModel);
            _baseUrlBox.Text = preset.DefaultBaseUrl;
            _apiKeyBox.Password = "";
            _skipVerifyBtn.Visibility = Visibility.Collapsed;
            RefreshKeyHint(preset);
        }

        private void ToggleCustomClicked(object sender, RoutedEventArgs e)
        {
            bool show = _customBox.Visibility != Visibility.Visible;
            _customBox.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            _customToggleBtn.Content = show ? "▾ 收起模型与接口地址" : "▸ 切换模型或自定义接口地址 / 代理";
            if (show && Height < 590) Height = 596;
            else if (!show && Height > 570) Height = 560;
        }

        private void StartMockDemoClicked(object sender, RoutedEventArgs e)
        {
            _cfg.MockMode = true;
            _cfg.WhitelistOnly = false;
            _cfg.OnboardingCompleted = true;
            ConfigStore.Save(_cfg);
            if (_onCompleted != null) _onCompleted(_cfg, true);
            Close();
        }

        private async void VerifyAndContinueClicked(object sender, RoutedEventArgs e)
        {
            if (_isVerifying) return;
            var preset = SelectedPreset();
            string typedKey = (_apiKeyBox.Password ?? "").Trim();
            string effectiveKey = typedKey.Length > 0 ? typedKey : SecureKeyStore.LoadKey(preset.Id);
            string baseUrl = (_baseUrlBox.Text ?? "").Trim();
            string model = (_modelCombo.Text ?? "").Trim();
            string proxy = (_proxyBox.Text ?? "").Trim();

            bool keyOptional = string.Equals(preset.Id, "custom", StringComparison.OrdinalIgnoreCase);
            if (!keyOptional && string.IsNullOrWhiteSpace(effectiveKey))
            {
                _verifyMsgText.Text = "✕ 请先粘贴 API Key，再点「验证并继续」";
                _verifyMsgText.Foreground = WashiTheme.Danger;
                _apiKeyBox.Focus();
                return;
            }

            _isVerifying = true;
            _verifyNextBtn.IsEnabled = false;
            _verifyNextBtn.Content = "验证中…";
            _verifyMsgText.Foreground = WashiTheme.InkMuted;
            _verifyMsgText.Text = "正在测试连接 " + model + "…";

            try
            {
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20)))
                {
                    var res = await _llm.TestConnectionAsync(preset.Kind, baseUrl, model, effectiveKey, proxy, cts.Token);
                    if (res.Ok)
                    {
                        if (typedKey.Length > 0) SecureKeyStore.SaveKey(preset.Id, typedKey);
                        ApplyStep2Fields(preset, baseUrl, model, proxy);
                        _verifyMsgText.Text = "● " + res.Message;
                        _verifyMsgText.Foreground = WashiTheme.Success;
                        await Task.Delay(320);
                        SetStep(3);
                    }
                    else
                    {
                        _verifyMsgText.Text = "✕ " + res.Message;
                        _verifyMsgText.Foreground = WashiTheme.Danger;
                        _skipVerifyBtn.Visibility = Visibility.Visible;
                    }
                }
            }
            finally
            {
                _isVerifying = false;
                _verifyNextBtn.IsEnabled = true;
                _verifyNextBtn.Content = "验证并继续 →";
            }
        }

        private void SkipVerifyClicked(object sender, RoutedEventArgs e)
        {
            var preset = SelectedPreset();
            string typedKey = (_apiKeyBox.Password ?? "").Trim();
            if (typedKey.Length > 0) SecureKeyStore.SaveKey(preset.Id, typedKey);
            ApplyStep2Fields(preset, (_baseUrlBox.Text ?? "").Trim(), (_modelCombo.Text ?? "").Trim(), (_proxyBox.Text ?? "").Trim());
            SetStep(3);
        }

        private void ApplyStep2Fields(ProviderPreset preset, string baseUrl, string model, string proxy)
        {
            _cfg.ProviderId = preset.Id;
            _cfg.ProviderKind = preset.Kind;
            _cfg.BaseUrl = string.IsNullOrWhiteSpace(baseUrl) ? preset.DefaultBaseUrl : baseUrl;
            _cfg.Model = string.IsNullOrWhiteSpace(model) ? preset.DefaultModel : model;
            _cfg.ProxyUrl = proxy ?? "";
            if (string.IsNullOrWhiteSpace(_cfg.EvolutionModel) && !string.IsNullOrWhiteSpace(preset.DefaultExpertModel))
            {
                _cfg.EvolutionModel = preset.DefaultExpertModel;
            }
            _cfg.MockMode = false;
        }

        private void FinishClicked(object sender, RoutedEventArgs e)
        {
            StopFeishuPoll();

            bool useWhitelist = _radWhitelist.IsChecked == true;
            _cfg.WhitelistOnly = useWhitelist;
            if (useWhitelist && !string.IsNullOrWhiteSpace(_detectedChatName))
            {
                if (_cfg.AllowedChats == null) _cfg.AllowedChats = new List<string>();
                if (!_cfg.AllowedChats.Any(x => string.Equals(x, _detectedChatName, StringComparison.OrdinalIgnoreCase)))
                {
                    _cfg.AllowedChats.Add(_detectedChatName);
                }
            }

            _cfg.UserDisplayName = (_selfNameBox.Text ?? "").Trim();
            _cfg.UserRoleContext = (_roleBox.Text ?? "").Trim();
            if (_larkCliCard != null)
            {
                _cfg.LarkCliEnabled = _larkCliCard.ConnectChecked;
                if (!string.IsNullOrEmpty(_larkCliCard.DetectedBinaryPath))
                    _cfg.LarkCliPath = _larkCliCard.DetectedBinaryPath;
            }
            _cfg.Enabled = true;
            _cfg.OnboardingCompleted = true;

            StartupManager.SetEnabled(_autoStartCheck.IsChecked == true);
            ConfigStore.Save(_cfg);

            if (_onCompleted != null) _onCompleted(_cfg, !string.IsNullOrWhiteSpace(_detectedChatName));
            Close();
        }
    }
}
