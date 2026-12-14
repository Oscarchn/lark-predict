using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Forms;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace LarkPredictWin
{
    public static class AppIconHelper
    {
        private static ImageSource _cachedHeaderImg;
        private static ImageSource _cachedWinIcon;

        public static Icon LoadTrayIcon()
        {
            try
            {
                string exePath = Process.GetCurrentProcess().MainModule.FileName;
                if (!string.IsNullOrWhiteSpace(exePath) && File.Exists(exePath))
                {
                    var extracted = Icon.ExtractAssociatedIcon(exePath);
                    if (extracted != null) return extracted;
                }
            }
            catch { }
            return CreateFallbackBearIcon();
        }

        public static ImageSource LoadBearHeaderImage()
        {
            if (_cachedHeaderImg != null) return _cachedHeaderImg;
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("LarkPredict.Bear128.png"))
                {
                    if (stream != null)
                    {
                        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                        frame.Freeze();
                        _cachedHeaderImg = frame;
                        return _cachedHeaderImg;
                    }
                }
            }
            catch { }
            return LoadWpfWindowIcon();
        }

        public static ImageSource LoadWpfWindowIcon()
        {
            if (_cachedWinIcon != null) return _cachedWinIcon;
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("LarkPredict.Bear128.png"))
                {
                    if (stream != null)
                    {
                        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                        frame.Freeze();
                        _cachedWinIcon = frame;
                        return _cachedWinIcon;
                    }
                }
            }
            catch { }

            try
            {
                using (var ico = LoadTrayIcon())
                {
                    var src = Imaging.CreateBitmapSourceFromHIcon(ico.Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                    src.Freeze();
                    _cachedWinIcon = src;
                    return _cachedWinIcon;
                }
            }
            catch
            {
                return null;
            }
        }

        private static Icon CreateFallbackBearIcon()
        {
            using (var bmp = new Bitmap(32, 32))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using (var bg = new SolidBrush(System.Drawing.Color.FromArgb(28, 27, 24)))
                    g.FillEllipse(bg, 1, 1, 30, 30);
                using (var bear = new SolidBrush(System.Drawing.Color.FromArgb(246, 244, 238)))
                {
                    g.FillEllipse(bear, 6, 10, 20, 17);
                    g.FillEllipse(bear, 6, 8, 7, 7);
                    g.FillEllipse(bear, 19, 8, 7, 7);
                }
                using (var ink = new SolidBrush(System.Drawing.Color.FromArgb(17, 17, 17)))
                {
                    g.FillEllipse(ink, 11, 16, 2.5f, 2.5f);
                    g.FillEllipse(ink, 18.5f, 16, 2.5f, 2.5f);
                    g.FillEllipse(ink, 14.5f, 18.5f, 3f, 2.2f);
                }
                return Icon.FromHandle(bmp.GetHicon());
            }
        }
    }

    public static class Program
    {
        private const string SingleInstanceMutexName = @"Local\LarkPredictWin_SingleInstance";
        private const string WakeEventName = @"Local\LarkPredictWin_WakeEvent";

        private static Mutex _singleInstanceMutex;
        private static EventWaitHandle _wakeEvent;

        [STAThread]
        public static int Main(string[] args)
        {
            ParseDataDirArg(args);

            if (args.Any(a => string.Equals(a, "--self-test", StringComparison.OrdinalIgnoreCase)))
            {
                return RunSelfTest();
            }

            bool createdNew;
            _singleInstanceMutex = new Mutex(true, SingleInstanceMutexName, out createdNew);
            if (!createdNew)
            {
                // Wake the already-running instance so double-clicking LarkPredict.exe opens Settings instead of doing nothing.
                try
                {
                    using (var existing = EventWaitHandle.OpenExisting(WakeEventName))
                    {
                        existing.Set();
                    }
                }
                catch { }
                AppLog.Info("Second instance detected; signaled running instance to open settings.");
                return 0;
            }

            _wakeEvent = new EventWaitHandle(false, EventResetMode.AutoReset, WakeEventName);

            bool forceOpenSetup = args.Any(a => string.Equals(a, "--setup", StringComparison.OrdinalIgnoreCase));
            bool forceOpenOnboarding = args.Any(a => string.Equals(a, "--onboarding", StringComparison.OrdinalIgnoreCase));
            bool forceOpenEvo = args.Any(a => string.Equals(a, "--evolution", StringComparison.OrdinalIgnoreCase));

            var app = new System.Windows.Application
            {
                ShutdownMode = ShutdownMode.OnExplicitShutdown
            };

            app.Startup += (s, e) =>
            {
                var coordinator = new WinCoordinator(app.Dispatcher, _wakeEvent);
                coordinator.Start(forceOpenSetup, forceOpenOnboarding, forceOpenEvo);
                app.Exit += (s2, e2) =>
                {
                    coordinator.Dispose();
                    if (_wakeEvent != null) { try { _wakeEvent.Dispose(); } catch { } }
                };
            };

            return app.Run();
        }

        private static void ParseDataDirArg(string[] args)
        {
            if (args == null) return;
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                if (string.Equals(a, "--data-dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    AppPaths.OverrideDataDir = args[i + 1];
                    return;
                }
                if (a.StartsWith("--data-dir=", StringComparison.OrdinalIgnoreCase))
                {
                    AppPaths.OverrideDataDir = a.Substring("--data-dir=".Length).Trim('"');
                    return;
                }
            }
        }

        private static int RunSelfTest()
        {
            try
            {
                // 0. Default fresh config preset verification
                var freshCfg = new AppConfig();
#if INTERNAL_ALPHA
                bool defaultGatewayOk = freshCfg.ProviderId == "company_gateway"
                    && freshCfg.Model == "deepseek-v4.1-flash"
                    && freshCfg.EvolutionModel == "qwen4-max";
#else
                bool defaultGatewayOk = !string.IsNullOrWhiteSpace(freshCfg.ProviderId);
#endif
                if (!defaultGatewayOk) throw new Exception("Default preset mismatch: " + freshCfg.ProviderId + "/" + freshCfg.Model);

                // 1. DPAPI round-trip
                string testId = "_selftest_tmp";
                SecureKeyStore.SaveKey(testId, "sk-test-123456");
                string back = SecureKeyStore.LoadKey(testId);
                SecureKeyStore.SaveKey(testId, "");
                if (back != "sk-test-123456") throw new Exception("DPAPI round-trip mismatch");

                // 2. JSON suggestion parser
                var parsed = LlmClient.ParseSuggestionsJson("```json\n{\"suggestions\":[{\"label\":\"确认\",\"text\":\"好的我马上看\"},{\"label\":\"追问\",\"text\":\"大概几点同步？\"}]}\n```");
                if (parsed.Count != 2 || parsed[0].Text != "好的我马上看") throw new Exception("JSON parse failed");

                // 3. Same-side self detection
                var cfg = new AppConfig { UserDisplayName = "Alex Chen (陈林)" };
                if (!cfg.IsSelfSender("Alex Chen (陈林)") || !cfg.IsSelfSender("陈林") || cfg.IsSelfSender("李四"))
                    throw new Exception("Self sender check failed");

                // 4. ReplyScopeClassifier (long-form isolation & hit/miss classification)
                if (ReplyScopeClassifier.Classify("好的我马上看", "好的，我马上看", false) != "exact_hit")
                    throw new Exception("Classifier exact_hit failed");
                if (ReplyScopeClassifier.Classify("好的我马上看", "收到晚点看", false) != "edited_hit")
                    throw new Exception("Classifier edited_hit failed");
                if (ReplyScopeClassifier.Classify("", "收到明天上午发你", false) != "short_miss")
                    throw new Exception("Classifier short_miss failed");
                string essay = "这是一段超过四十个字的详细业务说明，包含多步背景分析、数据口径确认以及后续排期同步细节，用来测试小作文隔离桶是否生效。";
                if (ReplyScopeClassifier.Classify("", essay, false) != "long_form_isolated")
                    throw new Exception("Classifier long_form_isolated failed");
                if (ReplyScopeClassifier.Classify("好的", essay, false) != "assisted_seed")
                    throw new Exception("Classifier assisted_seed failed");

                // 5. StrategyPolicy hard guardrail clamp (maxReplyChars <= 35) & Evolution JSON parser
                string evoRaw = "{\"overallDiagnosis\":\"测试诊断\",\"keyFindings\":[\"发现1\"],\"policyProposal\":{\"shouldUpdate\":true,\"rationale\":\"缩短回复\",\"expectedLift\":\"+10%\",\"confidence\":\"high\",\"patch\":{\"maxReplyChars\":80,\"toneDirectives\":[\"更简短\"]}}}";
                var evoRec = LlmClient.ParseEvolutionJson(evoRaw, "test-expert", 120, 10, 1);
                if (evoRec.Proposal == null || evoRec.Proposal.Patch == null || evoRec.Proposal.Patch.MaxReplyChars != 35)
                    throw new Exception("Evolution clamp guardrail <=35 failed");

                // 6. Bubble color classifier test (dark mode & light mode)
                using (var testBmp = new Bitmap(200, 120))
                using (var g = Graphics.FromImage(testBmp))
                {
                    g.Clear(System.Drawing.Color.FromArgb(24, 24, 24));
                    using (var bSelf = new SolidBrush(System.Drawing.Color.FromArgb(22, 43, 88))) g.FillRectangle(bSelf, 10, 10, 140, 34);
                    using (var bOther = new SolidBrush(System.Drawing.Color.FromArgb(45, 45, 43))) g.FillRectangle(bOther, 10, 56, 140, 34);
                    var bg = System.Drawing.Color.FromArgb(24, 24, 24);
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 18, 90, 18, 1.0) != BubbleVisualKind.SelfBlue)
                        throw new Exception("Dark self blue bubble check failed");
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 64, 90, 18, 1.0) != BubbleVisualKind.OtherBubble)
                        throw new Exception("Dark other gray bubble check failed");
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 100, 90, 12, 1.0) != BubbleVisualKind.HeaderOnBg)
                        throw new Exception("Dark header on bg check failed");
                }

                // 7. Diagnostics secret redaction check
                string dirty = "err key=sk-1234567890abcdef and AIzaSyFakeSecret987654321 and Bearer mySecretToken999";
                string cleaned = DiagnosticsBuilder.SanitizeLine(dirty);
                if (cleaned.Contains("sk-123456") || cleaned.Contains("AIzaSyFake") || cleaned.Contains("mySecretToken"))
                    throw new Exception("Diagnostics redaction failed: " + cleaned);

                // 8. Embedded Bear 2 icon & header PNG + native OnboardingWindow instantiation check
                bool iconLoaded = false;
                using (var trayIco = AppIconHelper.LoadTrayIcon())
                {
                    var hdrImg = AppIconHelper.LoadBearHeaderImage();
                    iconLoaded = trayIco != null && hdrImg != null;
                }
                if (!iconLoaded) throw new Exception("Embedded Bear icon resource failed to load");

                var probeOnboarding = new OnboardingWindow(freshCfg, new LlmClient(), () => "", null);
                bool onboardingUiOk = probeOnboarding != null && probeOnboarding.Title == "LarkPredict";
                probeOnboarding.Close();
                if (!onboardingUiOk) throw new Exception("OnboardingWindow instantiation failed");

                // 9. Live UIA reader + bubble speaker classification check
                var reader = new FeishuUiaReader();
                reader.EnsureInitialized();
                IntPtr hwnd;
                FeishuUiaReader.RECT rect;
                string liveInfo = "feishu_not_visible";
                if (reader.IsForegroundFeishu(out hwnd, out rect) || reader.FindAnyVisibleFeishu(out hwnd, out rect))
                {
                    var snap = reader.ReadSnapshot(hwnd, rect, cfg);
                    if (snap != null)
                    {
                        int selfCnt = snap.Messages.Count(m => m.IsSelf);
                        int otherCnt = snap.Messages.Count - selfCnt;
                        string seq = string.Join(",", snap.Messages.Select(m => m.IsSelf ? "ME" : "OT"));
                        liveInfo = string.Format("feishu_ok readMs={0} chatLen={1} msgs={2} self={3} other={4} lastIsSelf={5} seq=[{6}] hasInput={7} darkTheme={8}",
                            snap.ReadElapsedMs, (snap.ChatName ?? "").Length, snap.Messages.Count, selfCnt, otherCnt, snap.IsLastMessageFromSelf, seq, snap.HasInputBox, snap.IsDarkFeishuTheme);
                    }
                }

                // 8. Guarded immediate-send pure logic
                if (new AppConfig().AdoptAction != "fill") throw new Exception("AdoptAction default mismatch");
                if (AutoSendGuard.ShouldSend("fill", false) || AutoSendGuard.ShouldSend("fill", true))
                    throw new Exception("AutoSendGuard fill truth table failed");
                if (!AutoSendGuard.ShouldSend("send", false)) throw new Exception("AutoSendGuard send click failed");
                if (AutoSendGuard.ShouldSend("send", true)) throw new Exception("AutoSendGuard shift bypass failed");
                if (AutoSendGuard.Decide("好的我马上看", "好的我马上看") != AutoSendDecision.Send)
                    throw new Exception("AutoSendGuard exact match failed");
                if (AutoSendGuard.Decide(null, "x") != AutoSendDecision.Wait) throw new Exception("AutoSendGuard null wait failed");
                if (AutoSendGuard.Decide("", "x") != AutoSendDecision.Wait) throw new Exception("AutoSendGuard empty wait failed");
                if (AutoSendGuard.Decide("我先说 好的", "好的") != AutoSendDecision.Abort) throw new Exception("AutoSendGuard draft mismatch failed");
                if (AutoSendGuard.Decide("x", "  ") != AutoSendDecision.Abort) throw new Exception("AutoSendGuard blank pasted failed");

                string report = "SELF_TEST_OK version=" + AppMeta.Version
                    + " flavor=" + AppMeta.BuildFlavor.Replace(" ", "_")
                    + " defaultGateway=true dpapi=true json=true selfMatch=true classifier=true clamp35=true bubbleColor=true diagRedacted=true iconLoaded=true onboardingUi=true autoSendGuard=true uia=" + liveInfo;
                File.WriteAllText(Path.Combine(AppPaths.DataDir, "self-test.txt"), report, System.Text.Encoding.UTF8);
                AppLog.Info(report);
                return 0;
            }
            catch (Exception ex)
            {
                string err = "SELF_TEST_FAIL: " + ex.Message;
                try { File.WriteAllText(Path.Combine(AppPaths.DataDir, "self-test.txt"), err, System.Text.Encoding.UTF8); } catch { }
                AppLog.Error(err);
                return 1;
            }
        }
    }

    internal sealed class WinCoordinator : IDisposable
    {
        [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        private readonly Dispatcher _ui;
        private readonly EventWaitHandle _wakeEvent;
        private readonly LlmClient _llm = new LlmClient();
        private readonly PredictionMemoryCache _cache = new PredictionMemoryCache(64, 30);
        private readonly TelemetryStore _telemetry = new TelemetryStore();
        private readonly OverlayWindow _overlay;
        private readonly ChatBadgeWindow _badge;
        private readonly GlobalInputHook _hook;
        private readonly NotifyIcon _tray;

        private AppConfig _cfg;
        private StrategyPolicy _policy;
        private OnboardingWindow _onboardingWin;
        private SetupWindow _setupWin;
        private EvolutionCenterWindow _evoWin;
        private volatile bool _isOnboardingOpen;
        private volatile string _backgroundFeishuChatName = "";
        private IntPtr _backgroundFeishuHwnd = IntPtr.Zero;
        private Thread _uiaThread;
        private Thread _wakeThread;
        private volatile bool _running;
        private readonly AutoResetEvent _clickWake = new AutoResetEvent(false);
        private DispatcherTimer _reconcileTimer;

        private FeishuChatSnapshot _latestSnap;
        private List<ReplySuggestion> _currentSuggestions = new List<ReplySuggestion>();
        private bool _lastUsedVisual;
        private bool _lastIsMock;
        private string _lastChatName = "";
        private string _lastTriggeredFingerprint = "";
        private readonly HashSet<string> _dismissedFingerprints = new HashSet<string>();
        private int _generation;
        private CancellationTokenSource _predCts;
        private bool _lastFrontmost;

        // Instant send reconciliation state
        private string _pendingEventId = "";
        private string _pendingEventChat = "";
        private DateTime _pendingEventAt = DateTime.MinValue;
        private string _pendingBaselineLastSelfText = "";
        private string _lastNonEmptyDraft = "";
        private string _lastNonEmptyDraftChat = "";
        private bool _awaitingPostEnterCheck;

        // Guarded immediate-send state
        private string _autoSendText;
        private string _autoSendChat = "";
        private IntPtr _autoSendHwnd = IntPtr.Zero;
        private DateTime _autoSendDeadlineUtc = DateTime.MinValue;

        // Evolution diagnosis state
        private bool _isEvolutionRunning;
        private string _lastEvolutionError = "";
        private int _cachedPendingProposals;

        public WinCoordinator(Dispatcher ui, EventWaitHandle wakeEvent)
        {
            _ui = ui;
            _wakeEvent = wakeEvent;
            _cfg = ConfigStore.Load();
            _policy = PolicyStore.Load();
            _cachedPendingProposals = CountPendingProposals();
            _overlay = new OverlayWindow();
            _badge = new ChatBadgeWindow();
            _hook = new GlobalInputHook(ui);
            _tray = new NotifyIcon
            {
                Icon = AppIconHelper.LoadTrayIcon(),
                Text = "LarkPredict · 飞书智能回复助手",
                Visible = true
            };

            WireEvents();
            RebuildTrayMenu();
        }

        private void WireEvents()
        {
            _overlay.OnSelectSuggestion += (idx, shift) => AdoptSuggestion(idx, shift);
            _overlay.OnRefreshClicked += () => TriggerPrediction(true);
            _overlay.OnDismissClicked += DismissCurrent;
            _overlay.OnOpenSetupClicked += OpenSetupWindow;

            _badge.OnToggleWhitelistClicked += ToggleCurrentChatWhitelist;
            _badge.OnManualTriggerClicked += () => TriggerPrediction(true);
            _badge.OnOpenEvolutionClicked += OpenEvolutionCenter;
            _badge.OnOpenSettingsClicked += OpenSetupWindow;

            _hook.OnAdoptIndex += (idx, shift) => AdoptSuggestion(idx, shift);
            _hook.OnDismiss += DismissCurrent;
            _hook.OnManualTrigger += () => TriggerPrediction(true);
            _hook.OnFeishuMouseClick += () => _clickWake.Set();
            _hook.OnFeishuEnterPressed += HandleFeishuEnterPressed;

            _tray.DoubleClick += (s, e) => _ui.BeginInvoke(new Action(OpenSetupWindow));
        }

        public void Start(bool forceOpenSetup, bool forceOpenOnboarding, bool forceOpenEvo)
        {
            _running = true;
            _hook.Start();

            if (_wakeEvent != null)
            {
                _wakeThread = new Thread(() =>
                {
                    while (_running)
                    {
                        try
                        {
                            if (_wakeEvent.WaitOne(500) && _running)
                            {
                                _ui.BeginInvoke(new Action(() =>
                                {
                                    if (_isOnboardingOpen || !_cfg.OnboardingCompleted)
                                        OpenOnboardingWindow();
                                    else
                                        OpenSetupWindow();
                                }));
                            }
                        }
                        catch { break; }
                    }
                })
                {
                    Name = "LarkPredict.Wake",
                    IsBackground = true
                };
                _wakeThread.Start();
            }

            _uiaThread = new Thread(UiaPollLoop)
            {
                Name = "LarkPredict.UIA",
                IsBackground = true
            };
            _uiaThread.SetApartmentState(ApartmentState.STA);
            _uiaThread.Start();

            // Background timer every 30s to finalize expired pending events (>120s) & check auto-evolution trigger
            _reconcileTimer = new DispatcherTimer(DispatcherPriority.Background, _ui)
            {
                Interval = TimeSpan.FromSeconds(30)
            };
            _reconcileTimer.Tick += (s, e) =>
            {
                int finalized = _telemetry.FinalizeExpiredPending(120);
                if (finalized > 0)
                {
                    RefreshEvoWindowIfOpen();
                    MaybeTriggerAutoEvolution();
                }
            };
            _reconcileTimer.Start();

            bool hasKey = SecureKeyStore.HasKey(_cfg.ProviderId)
                || string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);

            AppLog.Info(string.Format("LarkPredict started version={0} provider={1} model={2} expertModel={3} policy=v{4} hasKey={5} mock={6}",
                AppMeta.Version, _cfg.ProviderId, _cfg.Model, _cfg.EffectiveEvolutionModel(), _policy.Version, hasKey, _cfg.MockMode));

            if (forceOpenOnboarding)
            {
                OpenOnboardingWindow();
            }
            else if (forceOpenEvo)
            {
                OpenEvolutionCenter();
            }
            else if (forceOpenSetup)
            {
                OpenSetupWindow();
            }
            else if (!_cfg.OnboardingCompleted && !hasKey && !_cfg.MockMode)
            {
                OpenOnboardingWindow();
            }
        }

        private void UiaPollLoop()
        {
            var reader = new FeishuUiaReader();
            reader.EnsureInitialized();
            DateTime lastFullRead = DateTime.MinValue;
            DateTime lastBgProbe = DateTime.MinValue;
            string lastGeomKey = "";

            while (_running)
            {
                try
                {
                    bool woken = _clickWake.WaitOne(140);
                    if (!_running) break;

                    if (woken)
                    {
                        Thread.Sleep(_awaitingPostEnterCheck ? 240 : 75);
                    }

                    IntPtr setupHwnd = IntPtr.Zero;
                    IntPtr evoHwnd = IntPtr.Zero;
                    _ui.Invoke(new Action(() =>
                    {
                        if (_setupWin != null && _setupWin.IsVisible)
                            setupHwnd = new WindowInteropHelper(_setupWin).Handle;
                        if (_evoWin != null && _evoWin.IsVisible)
                            evoHwnd = new WindowInteropHelper(_evoWin).Handle;
                    }));

                    IntPtr hwnd;
                    FeishuUiaReader.RECT rect;
                    bool feishuFg = reader.IsForegroundFeishu(out hwnd, out rect);

                    if (!feishuFg)
                    {
                        if (!reader.IsOurWindowForeground(_overlay.Handle, setupHwnd)
                            && !reader.IsOurWindowForeground(_badge.Handle, evoHwnd))
                        {
                            _hook.IsFeishuFrontmost = false;
                            if (_lastFrontmost)
                            {
                                _lastFrontmost = false;
                                lastGeomKey = "";
                                _ui.BeginInvoke(new Action(HandleFeishuLeftForeground));
                            }
                        }

                        // While the 3-step Landing Onboarding window is open, live-detect any visible Feishu window behind it
                        if (_isOnboardingOpen && (DateTime.UtcNow - lastBgProbe).TotalMilliseconds >= 1000)
                        {
                            lastBgProbe = DateTime.UtcNow;
                            IntPtr bgHwnd;
                            FeishuUiaReader.RECT bgRect;
                            if (reader.FindAnyVisibleFeishu(out bgHwnd, out bgRect))
                            {
                                var bgSnap = reader.ReadSnapshot(bgHwnd, bgRect, _cfg);
                                _backgroundFeishuHwnd = bgHwnd;
                                _backgroundFeishuChatName = (bgSnap != null && !string.IsNullOrWhiteSpace(bgSnap.ChatName))
                                    ? bgSnap.ChatName.Trim()
                                    : "";
                            }
                            else
                            {
                                _backgroundFeishuHwnd = IntPtr.Zero;
                                _backgroundFeishuChatName = "";
                            }
                        }
                        continue;
                    }

                    bool justEntered = !_lastFrontmost;
                    _lastFrontmost = true;
                    _hook.IsFeishuFrontmost = true;

                    string geomKey = string.Format("{0},{1},{2},{3}", rect.Left, rect.Top, rect.Width, rect.Height);
                    bool geomChanged = geomKey != lastGeomKey;
                    bool pollDue = (DateTime.UtcNow - lastFullRead).TotalMilliseconds >= 450;

                    if (justEntered || woken || geomChanged || pollDue)
                    {
                        lastGeomKey = geomKey;
                        lastFullRead = DateTime.UtcNow;
                        var snap = reader.ReadSnapshot(hwnd, rect, _cfg);
                        if (snap != null)
                        {
                            _ui.BeginInvoke(new Action(() => HandleSnapshot(snap)));
                        }
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Error("UiaPollLoop error: " + ex.Message);
                    Thread.Sleep(400);
                }
            }
        }

        private void HandleFeishuLeftForeground()
        {
            ClearPendingAutoSend();
            CancelPendingPrediction();
            _overlay.HideBar();
            _badge.HideBadge();
            _hook.IsOverlayVisible = false;
            _hook.SuggestionCount = 0;
        }

        private void ToggleCurrentChatWhitelist()
        {
            string chatName = !string.IsNullOrEmpty(_lastChatName)
                ? _lastChatName
                : (_latestSnap != null ? _latestSnap.ChatName : "");
            if (string.IsNullOrWhiteSpace(chatName)) return;

            if (!_cfg.WhitelistOnly)
            {
                bool muted = _cfg.MutedChats.Any(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                if (muted)
                {
                    _cfg.MutedChats.RemoveAll(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    AppLog.Info("MiniBadge unmuted chat");
                }
                else
                {
                    _cfg.MutedChats.Add(chatName);
                    DismissCurrent();
                    AppLog.Info("MiniBadge muted chat");
                }
            }
            else
            {
                bool allowed = _cfg.IsChatAllowed(chatName);
                if (allowed)
                {
                    _cfg.AllowedChats.RemoveAll(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    CancelPendingPrediction();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.SuggestionCount = 0;
                    AppLog.Info("MiniBadge removed chat from whitelist");
                }
                else
                {
                    _cfg.AllowedChats.Add(chatName);
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    AppLog.Info("MiniBadge added chat to whitelist");
                }
            }

            ConfigStore.Save(_cfg);
            RebuildTrayMenu();
            RefreshBadge();

            if (_cfg.IsChatAllowed(chatName) && _latestSnap != null && !_latestSnap.IsLastMessageFromSelf)
            {
                TriggerPrediction(false);
            }
        }

        private static int CountPendingProposals()
        {
            return EvolutionRunStore.Load().Count(r => r.Status == "pending" && r.Proposal != null && r.Proposal.ShouldUpdate);
        }

        private bool ShouldUseDarkOverlay(FeishuChatSnapshot snap)
        {
            string mode = (_cfg != null && !string.IsNullOrWhiteSpace(_cfg.OverlayThemeMode))
                ? _cfg.OverlayThemeMode.Trim()
                : "auto";
            if (string.Equals(mode, "washi", StringComparison.OrdinalIgnoreCase)) return false;
            if (string.Equals(mode, "sumi", StringComparison.OrdinalIgnoreCase)) return true;
            return snap != null ? snap.IsDarkFeishuTheme : true;
        }

        private void RefreshBadge()
        {
            if (!_lastFrontmost || _latestSnap == null || string.IsNullOrWhiteSpace(_latestSnap.ChatName))
            {
                _badge.HideBadge();
                return;
            }
            bool allowed = _cfg.IsChatAllowed(_latestSnap.ChatName);
            _badge.UpdateState(_latestSnap, _latestSnap.ChatName, allowed, _cfg.WhitelistOnly, _cachedPendingProposals, ShouldUseDarkOverlay(_latestSnap));
        }

        private void HandleFeishuEnterPressed()
        {
            if (_overlay.IsBarVisible || _predCts != null)
            {
                CancelPendingPrediction();
                if (_latestSnap != null) _dismissedFingerprints.Add(_latestSnap.ContentFingerprint);
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
                _hook.SuggestionCount = 0;
                AppLog.Info("Overlay hidden immediately on Feishu Enter send");
            }

            if (_cfg.EvolutionEnabled && !_cfg.MockMode && !string.IsNullOrEmpty(_pendingEventId)
                && (DateTime.UtcNow - _pendingEventAt).TotalSeconds <= 120)
            {
                _awaitingPostEnterCheck = true;
            }
            _clickWake.Set();
        }

        private void CheckInstantSendReconciliation(FeishuChatSnapshot snap)
        {
            if (!_cfg.EvolutionEnabled || _cfg.MockMode || snap == null) return;

            if (!string.IsNullOrWhiteSpace(snap.DraftText))
            {
                _lastNonEmptyDraft = snap.DraftText.Trim();
                _lastNonEmptyDraftChat = snap.ChatName;
            }

            if (string.IsNullOrEmpty(_pendingEventId))
            {
                _awaitingPostEnterCheck = false;
                return;
            }

            if ((DateTime.UtcNow - _pendingEventAt).TotalSeconds > 120)
            {
                _telemetry.FinalizeExpiredPending(120);
                ClearPendingEvent();
                return;
            }

            if (!string.Equals(snap.ChatName, _pendingEventChat, StringComparison.Ordinal))
            {
                return;
            }

            string currentBottomSelf = GetBottomSelfMessageText(snap);
            bool newSelfBubbleAppeared = !string.IsNullOrEmpty(currentBottomSelf)
                && !string.Equals(currentBottomSelf, _pendingBaselineLastSelfText, StringComparison.Ordinal);

            bool draftClearedAfterSend = string.IsNullOrWhiteSpace(snap.DraftText)
                && !string.IsNullOrEmpty(_lastNonEmptyDraft)
                && string.Equals(_lastNonEmptyDraftChat, snap.ChatName, StringComparison.Ordinal)
                && (_awaitingPostEnterCheck || newSelfBubbleAppeared);

            if (newSelfBubbleAppeared)
            {
                string groundTruth = currentBottomSelf;
                if (draftClearedAfterSend && _lastNonEmptyDraft.Length > groundTruth.Length && _lastNonEmptyDraft.StartsWith(groundTruth.Substring(0, Math.Min(8, groundTruth.Length))))
                {
                    groundTruth = _lastNonEmptyDraft;
                }
                CompleteReconciliation(groundTruth);
            }
            else if (draftClearedAfterSend)
            {
                CompleteReconciliation(_lastNonEmptyDraft);
            }
            else if (_awaitingPostEnterCheck)
            {
                _awaitingPostEnterCheck = false;
            }
        }

        private void CompleteReconciliation(string actualSentText)
        {
            string evId = _pendingEventId;
            ClearPendingEvent();
            if (_telemetry.ReconcileWithActualSend(evId, actualSentText))
            {
                RefreshEvoWindowIfOpen();
                MaybeTriggerAutoEvolution();
            }
        }

        private void ClearPendingEvent()
        {
            _pendingEventId = "";
            _pendingEventChat = "";
            _pendingBaselineLastSelfText = "";
            _lastNonEmptyDraft = "";
            _lastNonEmptyDraftChat = "";
            _awaitingPostEnterCheck = false;
        }

        private static string GetBottomSelfMessageText(FeishuChatSnapshot snap)
        {
            if (snap == null || snap.Messages == null || snap.Messages.Count == 0) return "";
            var last = snap.Messages[snap.Messages.Count - 1];
            return last.IsSelf ? (last.Text ?? "").Trim() : "";
        }

        private void HandleSnapshot(FeishuChatSnapshot snap)
        {
            TryCompletePendingAutoSend(snap);

            bool chatSwitched = !string.IsNullOrEmpty(snap.ChatName)
                && !string.Equals(snap.ChatName, _lastChatName, StringComparison.Ordinal);

            CheckInstantSendReconciliation(snap);

            _latestSnap = snap;
            if (!string.IsNullOrEmpty(snap.ChatName) && chatSwitched)
            {
                _lastChatName = snap.ChatName;
                ClearPendingAutoSend();
                _dismissedFingerprints.Clear();
                _lastTriggeredFingerprint = "";
                _lastNonEmptyDraft = "";
                _lastNonEmptyDraftChat = "";
                CancelPendingPrediction();
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
                _hook.SuggestionCount = 0;
                RebuildTrayMenu();
                int selfCnt = snap.Messages.Count(m => m.IsSelf);
                int otherCnt = snap.Messages.Count - selfCnt;
                AppLog.Info(string.Format("Chat switched readMs={0} msgs={1} self={2} other={3} lastIsSelf={4} hasInput={5}",
                    snap.ReadElapsedMs, snap.Messages.Count, selfCnt, otherCnt, snap.IsLastMessageFromSelf, snap.HasInputBox));
            }

            if (_overlay.IsBarVisible)
            {
                _overlay.UpdateAnchor(snap);
            }

            RefreshBadge();

            if (!_cfg.Enabled || string.IsNullOrEmpty(snap.ChatName)) return;

            if (!_cfg.MockMode && !_cfg.IsChatAllowed(snap.ChatName))
            {
                if (_overlay.IsBarVisible)
                {
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                }
                return;
            }

            if (snap.IsLastMessageFromSelf)
            {
                if (_overlay.IsBarVisible || _predCts != null)
                {
                    CancelPendingPrediction();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.SuggestionCount = 0;
                    AppLog.Info("Overlay hidden: latest bubble in chat is self");
                }
                _lastTriggeredFingerprint = snap.ContentFingerprint;
                return;
            }

            if (_dismissedFingerprints.Contains(snap.ContentFingerprint)) return;
            if (string.Equals(_lastTriggeredFingerprint, snap.ContentFingerprint, StringComparison.Ordinal)) return;

            TriggerPrediction(false);
        }

        private void TriggerPrediction(bool isManual)
        {
            var snap = _latestSnap;
            if (snap == null || string.IsNullOrEmpty(snap.ChatName))
            {
                AppLog.Info("TriggerPrediction skipped: no active Feishu chat snapshot.");
                return;
            }

            _dismissedFingerprints.Remove(snap.ContentFingerprint);
            _lastTriggeredFingerprint = snap.ContentFingerprint;

            if (_cfg.MockMode)
            {
                var mocks = new List<ReplySuggestion>
                {
                    new ReplySuggestion { Label = "收到", Text = "好的，我这就看下回复你" },
                    new ReplySuggestion { Label = "追问", Text = "这个具体口径方便同步下吗？" },
                    new ReplySuggestion { Label = "推进", Text = "明白，我晚点拉大家对齐一下" }
                };
                _currentSuggestions = mocks;
                _lastUsedVisual = false;
                _lastIsMock = true;
                _overlay.ShowSuggestions(mocks, false, true, snap, ShouldUseDarkOverlay(snap), _cfg.AdoptAction == "send");
                _hook.IsOverlayVisible = true;
                _hook.SuggestionCount = mocks.Count;
                return;
            }

            string apiKey = SecureKeyStore.LoadKey(_cfg.ProviderId);
            bool keyOptional = string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);
            if (!keyOptional && string.IsNullOrWhiteSpace(apiKey))
            {
                if (isManual)
                {
                    _overlay.ShowNotice("尚未配置 API Key，点击右侧按钮 30 秒完成设置", true, snap, ShouldUseDarkOverlay(snap));
                    _hook.IsOverlayVisible = true;
                    _hook.SuggestionCount = 0;
                }
                return;
            }

            var effPolicy = _policy.ResolveForChat(snap.ChatName);
            string cacheKey = string.Format("{0}|{1}|v{2}|{3}", _cfg.ProviderId, _cfg.Model, effPolicy.PolicyVersion, snap.ContentFingerprint);
            List<ReplySuggestion> cached;
            bool cachedVis;
            if (!isManual && _cache.TryGet(cacheKey, out cached, out cachedVis))
            {
                PresentSuggestions(cached, cachedVis, 0, snap, effPolicy.PolicyVersion);
                AppLog.Info("Prediction cache hit count=" + cached.Count);
                return;
            }

            CancelPendingPrediction();
            int gen = ++_generation;
            _predCts = new CancellationTokenSource();
            var ct = _predCts.Token;

            _overlay.ShowLoading(_cfg.Model, snap, ShouldUseDarkOverlay(snap));
            _hook.IsOverlayVisible = true;
            _hook.SuggestionCount = 0;

            bool wantVisual = (_cfg.AlwaysAttachScreenshot || (_cfg.VisualFallbackEnabled && snap.HasRecentMedia))
                && ProviderCatalog.ModelLikelySupportsVision(_cfg.ProviderId, _cfg.Model);

            Task.Run(async () =>
            {
                try
                {
                    byte[] jpeg = wantVisual ? WindowCapture.CaptureChatPaneJpeg(snap) : null;
                    var res = await _llm.PredictRepliesAsync(_cfg, effPolicy, apiKey, snap, jpeg, ct);
                    if (ct.IsCancellationRequested) return;

                    var opOk = _ui.BeginInvoke(new Action(() =>
                    {
                        if (gen != _generation || !_lastFrontmost) return;
                        if (res.Suggestions == null || res.Suggestions.Count == 0)
                        {
                            _overlay.HideBar();
                            _hook.IsOverlayVisible = false;
                            return;
                        }
                        _cache.Set(cacheKey, res.Suggestions, res.UsedVisual);
                        PresentSuggestions(res.Suggestions, res.UsedVisual, res.ElapsedMs, _latestSnap ?? snap, effPolicy.PolicyVersion);
                        AppLog.Info(string.Format("Prediction OK model={0} v={1} ms={2} visual={3} count={4}",
                            _cfg.Model, effPolicy.PolicyVersion, res.ElapsedMs, res.UsedVisual, res.Suggestions.Count));
                    }));
                    if (opOk == null) return;
                }
                catch (OperationCanceledException) { }
                catch (Exception ex)
                {
                    AppLog.Error("Prediction failed: " + ex.Message);
                    var opErr = _ui.BeginInvoke(new Action(() =>
                    {
                        if (gen != _generation) return;
                        if (isManual)
                        {
                            var errSnap = _latestSnap ?? snap;
                            _overlay.ShowNotice("预测失败：" + (ex.Message.Length > 42 ? ex.Message.Substring(0, 42) + "…" : ex.Message), true, errSnap, ShouldUseDarkOverlay(errSnap));
                        }
                        else
                        {
                            _overlay.HideBar();
                            _hook.IsOverlayVisible = false;
                        }
                    }));
                    if (opErr == null) return;
                }
            });
        }

        private void PresentSuggestions(List<ReplySuggestion> suggestions, bool usedVisual, long latencyMs, FeishuChatSnapshot snap, int policyVersion)
        {
            _currentSuggestions = suggestions;
            _lastUsedVisual = usedVisual;
            _lastIsMock = false;
            _overlay.ShowSuggestions(suggestions, usedVisual, false, snap, ShouldUseDarkOverlay(snap), _cfg.AdoptAction == "send");
            _hook.IsOverlayVisible = true;
            _hook.SuggestionCount = suggestions.Count;

            if (_cfg.EvolutionEnabled && !_cfg.MockMode && snap != null)
            {
                string incoming = (snap.Messages != null && snap.Messages.Count > 0)
                    ? snap.Messages[snap.Messages.Count - 1].Text
                    : "";
                _pendingEventId = _telemetry.RecordShown(policyVersion, snap.ChatName, incoming, suggestions, latencyMs, usedVisual);
                _pendingEventChat = snap.ChatName;
                _pendingEventAt = DateTime.UtcNow;
                _pendingBaselineLastSelfText = GetBottomSelfMessageText(snap);
                _awaitingPostEnterCheck = false;
            }
        }

        private void AdoptSuggestion(int idx, bool shiftHeld)
        {
            if (idx < 0 || idx >= _currentSuggestions.Count) return;
            string text = _currentSuggestions[idx].Text;
            var snap = _latestSnap;

            if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(_pendingEventId))
            {
                _telemetry.RecordClicked(_pendingEventId, idx, text);
                _lastNonEmptyDraft = text;
                _lastNonEmptyDraftChat = snap != null ? snap.ChatName : _pendingEventChat;
            }

            CancelPendingPrediction();
            if (snap != null) _dismissedFingerprints.Add(snap.ContentFingerprint);
            _overlay.HideBar();
            _hook.IsOverlayVisible = false;
            _hook.SuggestionCount = 0;

            ClipboardPaster.PasteIntoFeishu(text, snap, _ui);
            AppLog.Info("Adopted suggestion idx=" + idx + " len=" + text.Length);

            if (AutoSendGuard.ShouldSend(_cfg.AdoptAction, shiftHeld) && snap != null)
            {
                _autoSendText = text;
                _autoSendChat = snap.ChatName ?? "";
                _autoSendHwnd = snap.WindowHwnd;
                _autoSendDeadlineUtc = DateTime.UtcNow.AddMilliseconds(1500);
                _clickWake.Set();
            }
        }

        private void ClearPendingAutoSend()
        {
            _autoSendText = null;
            _autoSendChat = "";
            _autoSendHwnd = IntPtr.Zero;
            _autoSendDeadlineUtc = DateTime.MinValue;
        }

        private void TryCompletePendingAutoSend(FeishuChatSnapshot snap)
        {
            if (_autoSendText == null) return;
            if (snap == null)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: no_snapshot");
                return;
            }
            if (DateTime.UtcNow > _autoSendDeadlineUtc)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: timeout");
                return;
            }
            if (!string.Equals(snap.ChatName, _autoSendChat, StringComparison.Ordinal))
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: chat_changed");
                return;
            }
            if (snap.WindowHwnd != _autoSendHwnd)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: window_changed");
                return;
            }

            AutoSendDecision decision = AutoSendGuard.Decide(snap.DraftText, _autoSendText);
            if (decision == AutoSendDecision.Send)
            {
                ClearPendingAutoSend();
                if (ClipboardPaster.SendEnterIfForeground(snap.WindowHwnd))
                {
                    AppLog.Info("Auto-send Enter posted");
                }
                else
                {
                    AppLog.Info("Auto-send skipped: not_foreground");
                }
            }
            else if (decision == AutoSendDecision.Abort)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: draft_mismatch");
            }
            else
            {
                _clickWake.Set();
            }
        }

        private void DismissCurrent()
        {
            ClearPendingAutoSend();
            if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(_pendingEventId))
            {
                _telemetry.RecordDismissed(_pendingEventId);
            }
            CancelPendingPrediction();
            if (_latestSnap != null) _dismissedFingerprints.Add(_latestSnap.ContentFingerprint);
            _overlay.HideBar();
            _hook.IsOverlayVisible = false;
            _hook.SuggestionCount = 0;
        }

        private void CancelPendingPrediction()
        {
            _generation++;
            if (_predCts != null)
            {
                try { _predCts.Cancel(); _predCts.Dispose(); } catch { }
                _predCts = null;
            }
        }

        private void MaybeTriggerAutoEvolution()
        {
            if (!_cfg.EvolutionEnabled || _cfg.MockMode || _isEvolutionRunning) return;
            long hoursSince = (DateTimeOffset.UtcNow.ToUnixTimeSeconds() - _telemetry.LastEvolutionUnix) / 3600;
            if (_telemetry.LastEvolutionUnix > 0 && hoursSince < 20) return;
            var sum = _telemetry.BuildSummary(_policy.Version);
            if (sum.NewSamplesSinceLastEvolution >= _cfg.EvolutionAutoTriggerSamples)
            {
                AppLog.Info("Auto-triggering strategy evolution samples=" + sum.NewSamplesSinceLastEvolution);
                TriggerEvolutionDiagnosis(false);
            }
        }

        private void TriggerEvolutionDiagnosis(bool manual)
        {
            if (_isEvolutionRunning) return;
            string expertModel = _cfg.EffectiveEvolutionModel();
            string expertBase = _cfg.EffectiveEvolutionBaseUrl();
            string expertKey = SecureKeyStore.LoadKey(_cfg.EffectiveEvolutionSecretSlot());
            bool keyOptional = string.Equals(_cfg.EffectiveEvolutionProviderId(), "custom", StringComparison.OrdinalIgnoreCase);

            if (string.IsNullOrWhiteSpace(expertModel) || string.IsNullOrWhiteSpace(expertBase))
            {
                _lastEvolutionError = "尚未配置策略体检模型，请先在设置的高级区中配置。";
                RefreshEvoWindowIfOpen();
                if (manual) OpenSetupWindow();
                return;
            }
            if (!keyOptional && string.IsNullOrWhiteSpace(expertKey))
            {
                _lastEvolutionError = "策略体检模型缺少 API Key，请在设置中补齐。";
                RefreshEvoWindowIfOpen();
                if (manual) OpenSetupWindow();
                return;
            }

            _telemetry.FinalizeExpiredPending(120);
            var sum = _telemetry.BuildSummary(_policy.Version);
            var policySnap = _policy.Clone();

            _isEvolutionRunning = true;
            _lastEvolutionError = "";
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();

            Task.Run(async () =>
            {
                try
                {
                    using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(105)))
                    {
                        var record = await _llm.DiagnoseStrategyAsync(_cfg, policySnap, sum, expertKey, cts.Token);
                        EvolutionRunStore.Prepend(record);
                        _telemetry.MarkEvolutionCompleted();
                        AppLog.Info(string.Format("Evolution run #{0} done model={1} ms={2} status={3}",
                            record.RunId, record.ExpertModel, record.ElapsedMs, record.Status));

                        var op = _ui.BeginInvoke(new Action(() =>
                        {
                            _isEvolutionRunning = false;
                            _lastEvolutionError = "";
                            _cachedPendingProposals = CountPendingProposals();
                            RefreshEvoWindowIfOpen();
                            RebuildTrayMenu();
                            RefreshBadge();
                            if (record.Status == "pending")
                            {
                                _tray.ShowBalloonTip(4000, "LarkPredict 策略体检完成",
                                    "生成了新的调优提案，点击托盘「策略进化中心」查看并决定是否批准。", ToolTipIcon.Info);
                            }
                        }));
                        if (op == null) return;
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Error("Evolution diagnosis failed: " + ex.Message);
                    var op = _ui.BeginInvoke(new Action(() =>
                    {
                        _isEvolutionRunning = false;
                        _lastEvolutionError = ex.Message;
                        RefreshEvoWindowIfOpen();
                        RebuildTrayMenu();
                    }));
                    if (op == null) return;
                }
            });
        }

        private void ApproveProposal(EvolutionRunRecord run)
        {
            if (run == null || run.Proposal == null || run.Proposal.Patch == null) return;
            _policy = PolicyStore.ApplyPatch(_policy, run.Proposal.Patch, run.Proposal.Rationale);
            EvolutionRunStore.UpdateStatus(run.RunId, "approved", _policy.Version);
            _cachedPendingProposals = CountPendingProposals();
            _cache.Clear();
            _lastTriggeredFingerprint = "";
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();
            RefreshBadge();
            System.Windows.MessageBox.Show("已热更新至策略 v" + _policy.Version + "，下一次飞书切群立即生效。", "策略已生效",
                MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private void RejectProposal(EvolutionRunRecord run)
        {
            if (run == null) return;
            EvolutionRunStore.UpdateStatus(run.RunId, "rejected", null);
            _cachedPendingProposals = CountPendingProposals();
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();
            RefreshBadge();
        }

        private void RollbackPolicy()
        {
            string msg;
            var prev = PolicyStore.Rollback(_policy, out msg);
            if (prev != null)
            {
                _policy = prev;
                _cache.Clear();
                _lastTriggeredFingerprint = "";
                RefreshEvoWindowIfOpen();
                RebuildTrayMenu();
            }
            System.Windows.MessageBox.Show(msg, "策略回滚", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private string BuildDiagnosticsText()
        {
            return DiagnosticsBuilder.BuildSanitizedReport(_cfg, _policy, _latestSnap, 25);
        }

        private void CopyDiagnosticsFromTray()
        {
            try
            {
                string report = BuildDiagnosticsText();
                System.Windows.Clipboard.SetText(report);
                _tray.ShowBalloonTip(3500, "已复制脱敏诊断信息",
                    "不含任何聊天内容和 API Key，直接粘贴到飞书发送即可帮助定位问题。", ToolTipIcon.Info);
            }
            catch (Exception ex)
            {
                AppLog.Error("CopyDiagnostics failed: " + ex.Message);
            }
        }

        private void OpenOnboardingWindow()
        {
            if (_onboardingWin != null && _onboardingWin.IsVisible)
            {
                if (_onboardingWin.WindowState == WindowState.Minimized)
                    _onboardingWin.WindowState = WindowState.Normal;
                _onboardingWin.Activate();
                return;
            }
            _isOnboardingOpen = true;
            _onboardingWin = new OnboardingWindow(
                _cfg,
                _llm,
                () =>
                {
                    if (!string.IsNullOrWhiteSpace(_backgroundFeishuChatName))
                        return _backgroundFeishuChatName;
                    return !string.IsNullOrWhiteSpace(_lastChatName) ? _lastChatName : "";
                },
                (updated, hadFeishu) =>
                {
                    _cfg = updated;
                    _cache.Clear();
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    RebuildTrayMenu();
                    RefreshEvoWindowIfOpen();
                    AppLog.Info("Onboarding completed provider=" + _cfg.ProviderId + " model=" + _cfg.Model + " whitelistOnly=" + _cfg.WhitelistOnly + " allowed=" + (_cfg.AllowedChats != null ? _cfg.AllowedChats.Count : 0) + " mock=" + _cfg.MockMode);

                    if (_backgroundFeishuHwnd != IntPtr.Zero)
                    {
                        try
                        {
                            ShowWindow(_backgroundFeishuHwnd, 9); // SW_RESTORE if minimized
                            SetForegroundWindow(_backgroundFeishuHwnd);
                        }
                        catch { }
                        _clickWake.Set();
                    }
                    else if (!hadFeishu)
                    {
                        _tray.ShowBalloonTip(4500, "LarkPredict 已就绪",
                            "现在打开飞书即可体验（默认随时可按 Ctrl+Alt+P 手动唤出）。", ToolTipIcon.Info);
                    }
                });
            _onboardingWin.Closed += (s, e) =>
            {
                _isOnboardingOpen = false;
                _onboardingWin = null;
            };
            _onboardingWin.Show();
            _onboardingWin.Activate();
        }

        private void ResetAllDataAndExit()
        {
            try
            {
                if (_onboardingWin != null) { try { _onboardingWin.Close(); } catch { } }
                if (_setupWin != null) { try { _setupWin.Close(); } catch { } }
                if (_evoWin != null) { try { _evoWin.Close(); } catch { } }
                Dispose();
                AppPaths.ResetAllLocalData();
                System.Windows.MessageBox.Show(
                    "已清空本机全部 LarkPredict 配置、密钥与记录，并关闭开机自启。\n\n直接删除 LarkPredict.exe 即可完成彻底卸载。",
                    "清理完成",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
            }
            finally
            {
                System.Windows.Application.Current.Shutdown();
            }
        }

        private void OpenSetupWindow()
        {
            if (_setupWin != null && _setupWin.IsVisible)
            {
                if (_setupWin.WindowState == WindowState.Minimized)
                    _setupWin.WindowState = WindowState.Normal;
                _setupWin.Activate();
                return;
            }
            bool wasFirstRun = !_cfg.OnboardingCompleted;
            _setupWin = new SetupWindow(
                _cfg,
                _llm,
                () => _lastChatName,
                BuildDiagnosticsText,
                updated =>
                {
                    _cfg = updated;
                    _cache.Clear();
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    RebuildTrayMenu();
                    RefreshEvoWindowIfOpen();
                    RefreshBadge();
                    if (_overlay.IsBarVisible && _currentSuggestions.Count > 0 && _latestSnap != null)
                    {
                        _overlay.ShowSuggestions(_currentSuggestions, _lastUsedVisual, _lastIsMock, _latestSnap, ShouldUseDarkOverlay(_latestSnap), _cfg.AdoptAction == "send");
                    }
                    AppLog.Info("Config updated provider=" + _cfg.ProviderId + " model=" + _cfg.Model + " expert=" + _cfg.EffectiveEvolutionModel() + " theme=" + _cfg.OverlayThemeMode);
                    if (wasFirstRun && _cfg.WhitelistOnly && (_cfg.AllowedChats == null || _cfg.AllowedChats.Count == 0))
                    {
                        _tray.ShowBalloonTip(5000, "LarkPredict 已就绪",
                            "切到飞书聊天窗，点右上角「＋ 加白名单」即可开始体验（或随时按 Ctrl+Alt+P 手动触发）。", ToolTipIcon.Info);
                    }
                },
                OpenEvolutionCenter,
                ResetAllDataAndExit);
            _setupWin.Closed += (s, e) => _setupWin = null;
            _setupWin.Show();
            _setupWin.Activate();
        }

        private void OpenEvolutionCenter()
        {
            if (_evoWin != null && _evoWin.IsVisible)
            {
                if (_evoWin.WindowState == WindowState.Minimized)
                    _evoWin.WindowState = WindowState.Normal;
                _evoWin.RefreshView();
                _evoWin.Activate();
                return;
            }
            _evoWin = new EvolutionCenterWindow(
                () => _cfg,
                () => _policy,
                () => _telemetry.BuildSummary(_policy.Version),
                () => EvolutionRunStore.Load(),
                () => _isEvolutionRunning,
                () => _lastEvolutionError,
                () => TriggerEvolutionDiagnosis(true),
                ApproveProposal,
                RejectProposal,
                RollbackPolicy,
                OpenSetupWindow,
                () =>
                {
                    _telemetry.ClearAll();
                    RefreshEvoWindowIfOpen();
                    RebuildTrayMenu();
                });
            _evoWin.Closed += (s, e) => _evoWin = null;
            _evoWin.Show();
            _evoWin.Activate();
        }

        private void RefreshEvoWindowIfOpen()
        {
            if (_evoWin != null && _evoWin.IsVisible)
            {
                _evoWin.RefreshView();
            }
        }

        private void RebuildTrayMenu()
        {
            var menu = new ContextMenuStrip();
            bool hasKey = SecureKeyStore.HasKey(_cfg.ProviderId)
                || string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);

            string statusText = _cfg.MockMode
                ? "LarkPredict v0.1 · 演示模式 (0 Token)"
                : (hasKey ? ("LarkPredict · " + _cfg.Model + " (v" + _policy.Version + ")") : "LarkPredict · 尚未配置 API Key");

            menu.Items.Add(new ToolStripMenuItem(statusText) { Enabled = false });
            menu.Items.Add(new ToolStripSeparator());

            if (!string.IsNullOrEmpty(_lastChatName))
            {
                string shortChat = _lastChatName.Length > 18 ? _lastChatName.Substring(0, 18) + "…" : _lastChatName;
                bool allowed = _cfg.IsChatAllowed(_lastChatName);
                var allowItem = new ToolStripMenuItem(allowed ? ("✓ 已允许「" + shortChat + "」（点击移出）") : ("＋ 允许「" + shortChat + "」自动预测"));
                allowItem.Click += (s, e) =>
                {
                    if (allowed)
                        _cfg.AllowedChats.RemoveAll(x => _lastChatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    else
                        _cfg.AllowedChats.Add(_lastChatName);
                    ConfigStore.Save(_cfg);
                    _lastTriggeredFingerprint = "";
                    RebuildTrayMenu();
                    RefreshBadge();
                    if (!allowed) TriggerPrediction(false);
                };
                menu.Items.Add(allowItem);
            }

            var triggerItem = new ToolStripMenuItem("立即预测当前会话 (Ctrl+Alt+P)");
            triggerItem.Click += (s, e) => TriggerPrediction(true);
            menu.Items.Add(triggerItem);

            menu.Items.Add(new ToolStripSeparator());

            var pendingCount = EvolutionRunStore.Load().Count(r => r.Status == "pending" && r.Proposal != null && r.Proposal.ShouldUpdate);
            string evoLabel = pendingCount > 0
                ? string.Format("策略进化中心 (v{0} · {1}条待审批)", _policy.Version, pendingCount)
                : string.Format("策略进化中心 (v{0})...", _policy.Version);
            var evoItem = new ToolStripMenuItem(evoLabel);
            evoItem.Click += (s, e) => OpenEvolutionCenter();
            menu.Items.Add(evoItem);

            var runEvoItem = new ToolStripMenuItem(_isEvolutionRunning ? "策略专家正在体检…" : ("让 " + _cfg.EffectiveEvolutionModel() + " 立刻体检"))
            {
                Enabled = !_isEvolutionRunning
            };
            runEvoItem.Click += (s, e) => { OpenEvolutionCenter(); TriggerEvolutionDiagnosis(true); };
            menu.Items.Add(runEvoItem);

            menu.Items.Add(new ToolStripSeparator());

            var mockItem = new ToolStripMenuItem("演示模式 (Mock · 0 Token)") { Checked = _cfg.MockMode };
            mockItem.Click += (s, e) =>
            {
                _cfg.MockMode = !_cfg.MockMode;
                ConfigStore.Save(_cfg);
                _lastTriggeredFingerprint = "";
                RebuildTrayMenu();
            };
            menu.Items.Add(mockItem);

            var enableItem = new ToolStripMenuItem(_cfg.Enabled ? "暂停自动预测" : "恢复自动预测");
            enableItem.Click += (s, e) =>
            {
                _cfg.Enabled = !_cfg.Enabled;
                ConfigStore.Save(_cfg);
                if (!_cfg.Enabled) DismissCurrent();
                RebuildTrayMenu();
            };
            menu.Items.Add(enableItem);

            var autoStartItem = new ToolStripMenuItem("开机自动启动") { Checked = StartupManager.IsEnabled() };
            autoStartItem.Click += (s, e) =>
            {
                StartupManager.SetEnabled(!StartupManager.IsEnabled());
                RebuildTrayMenu();
            };
            menu.Items.Add(autoStartItem);

            var setupItem = new ToolStripMenuItem("设置与模型配置...");
            setupItem.Click += (s, e) => OpenSetupWindow();
            menu.Items.Add(setupItem);

            var onboardingItem = new ToolStripMenuItem("重新查看新手引导...");
            onboardingItem.Click += (s, e) => OpenOnboardingWindow();
            menu.Items.Add(onboardingItem);

            var diagItem = new ToolStripMenuItem("复制脱敏诊断信息（反馈排障）");
            diagItem.Click += (s, e) => CopyDiagnosticsFromTray();
            menu.Items.Add(diagItem);

            var logItem = new ToolStripMenuItem("打开运行日志");
            logItem.Click += (s, e) => { try { Process.Start("notepad.exe", AppPaths.LogPath); } catch { } };
            menu.Items.Add(logItem);

            menu.Items.Add(new ToolStripSeparator());

            var exitItem = new ToolStripMenuItem("退出 LarkPredict");
            exitItem.Click += (s, e) =>
            {
                Dispose();
                System.Windows.Application.Current.Shutdown();
            };
            menu.Items.Add(exitItem);

            _tray.ContextMenuStrip = menu;
        }

        public void Dispose()
        {
            _running = false;
            _clickWake.Set();
            if (_wakeEvent != null) { try { _wakeEvent.Set(); } catch { } }
            if (_reconcileTimer != null) _reconcileTimer.Stop();
            CancelPendingPrediction();
            _hook.Dispose();
            _overlay.HideBar();
            _overlay.Close();
            _badge.HideBadge();
            _badge.Close();
            _tray.Visible = false;
            _tray.Dispose();
        }
    }
}
