using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace LarkPredictWin
{
    /// <summary>
    /// Non-activating transparent bottom-right floating corner window for proactive update delivery:
    /// - Full-body illustrated Postman Bear (6 embedded transparent PNG poses, pure silent mime, zero speech bubbles):
    ///   peek -> walk -> pull -> offer -> happy -> leave.
    /// - 3-panel Washi Bauhaus Letter Z-Fold emerging beside the bear's outstretched paws; clicking unfolds
    ///   smoothly while keeping bottom anchored above the taskbar, with in-letter download/verify progress
    ///   and 100% plain-Chinese jargon-free copy.
    /// </summary>
    public sealed class UpdateWindow : Window
    {
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_TOPMOST = 0x00000008;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WM_MOUSEACTIVATE = 0x0021;
        private const int MA_NOACTIVATE = 3;
        private const int SW_SHOWNOACTIVATE = 4;

        private const double StageWidthDip = 532.0;
        private const double StageHeightDip = 430.0;

        [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        public event Action<string> OnSkipVersion;
        public event Action OnDismissLater;
        public event Action OnRequestShutdownForSwap;

        private IntPtr _hwnd = IntPtr.Zero;
        public IntPtr Handle { get { return _hwnd; } }

        private readonly Func<AppConfig> _getConfig;
        private readonly Dictionary<string, Image> _poseImages = new Dictionary<string, Image>(StringComparer.OrdinalIgnoreCase);

        // Actor 1: Postman Bear
        private readonly Grid _bearHost;
        private readonly Ellipse _bearShadow;
        private readonly Grid _bearKinetic;
        private readonly TranslateTransform _bearMoveTx;
        private readonly TranslateTransform _bearBounceTy;
        private readonly RotateTransform _bearTilt;

        // Actor 2: 3-Panel Washi Letter Z-Fold
        private readonly StackPanel _letterStack;
        private readonly TranslateTransform _letterMoveTx;
        private readonly ScaleTransform _letterBagScale;
        private readonly Border _segTop;
        private readonly TextBlock _topTitle;
        private readonly TextBlock _topVersionBadge;
        private readonly TextBlock _topSubtitle;
        private readonly Border _unfoldPill;
        private readonly TextBlock _unfoldPillText;

        private readonly Grid _segMidWrap;
        private readonly ScaleTransform _midScale;
        private readonly Border _midCreaseShade;
        private readonly StackPanel _midNotesPanel;
        private readonly TextBlock _midVersionDiff;
        private readonly StackPanel _notesListPanel;
        private readonly StackPanel _midProgressPanel;
        private readonly TextBlock _progLabel;
        private readonly TextBlock _progPct;
        private readonly Border _progFill;
        private readonly TextBlock _progSub;
        private readonly StackPanel _midErrorPanel;
        private readonly TextBlock _errMessage;

        private readonly Grid _segBotWrap;
        private readonly ScaleTransform _botScale;
        private readonly Border _botCreaseShade;
        private readonly TextBlock _reassuranceText;
        private readonly Grid _botActionsNormal;
        private readonly Button _btnSkip;
        private readonly Button _btnLater;
        private readonly Button _btnUpdate;
        private readonly StackPanel _botActionsError;
        private readonly Button _btnRetry;
        private readonly Button _btnOpenFolder;

        private readonly List<DispatcherTimer> _activeTimers = new List<DispatcherTimer>();
        private DispatcherTimer _autoRetreatTimer;
        private CancellationTokenSource _downloadCts;

        private PlatformReleaseInfo _release;
        private string _currentVersion = AppMeta.Version;
        private bool _isImportant;
        private bool _allowLocalDev;
        private bool _allowAutoRetreat;
        private string _fallbackFolder = "";
        private string _phase = "offstage"; // offstage | entering | offered | open | updating | error | leaving
        private bool _isShown;

        public bool IsPresenting { get { return _phase != "offstage"; } }

        public UpdateWindow(Func<AppConfig> getConfig)
        {
            _getConfig = getConfig;

            Title = "LarkPredictUpdateTheater";
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            Topmost = true;
            ShowInTaskbar = false;
            ShowActivated = false;
            Focusable = false;
            SizeToContent = SizeToContent.Manual;
            Width = StageWidthDip;
            Height = StageHeightDip;
            ResizeMode = ResizeMode.NoResize;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;

            var root = new Grid
            {
                Width = StageWidthDip,
                Height = StageHeightDip,
                Background = Brushes.Transparent,
                ClipToBounds = true
            };

            // =================================================================
            // ACTOR 2: 3-PANEL WASHI BAUHAUS LETTER Z-FOLD (anchored bottom-right beside bear's paws)
            // =================================================================
            _letterMoveTx = new TranslateTransform(64, 0);
            _letterBagScale = new ScaleTransform(0.26, 0.26);
            var letterTxGroup = new TransformGroup();
            letterTxGroup.Children.Add(_letterBagScale);
            letterTxGroup.Children.Add(_letterMoveTx);

            _letterStack = new StackPanel
            {
                Width = 352,
                VerticalAlignment = VerticalAlignment.Bottom,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 0, 156, 12),
                RenderTransformOrigin = new Point(1.0, 0.7),
                RenderTransform = letterTxGroup,
                Opacity = 0,
                IsHitTestVisible = false
            };

            // --- Segment 1: Top Header Strip ---
            var topGrid = new Grid();
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var sealCircle = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(12),
                Background = WashiTheme.SuccessBg,
                BorderBrush = WashiTheme.Success,
                BorderThickness = new Thickness(1),
                Margin = new Thickness(0, 0, 9, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = "✉",
                    FontFamily = WashiTheme.LabelFont,
                    FontSize = 11.5,
                    Foreground = WashiTheme.Success,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, -1, 0, 0)
                }
            };
            Grid.SetColumn(sealCircle, 0);
            topGrid.Children.Add(sealCircle);

            var titleBlock = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var titleRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            _topTitle = new TextBlock
            {
                Text = "LarkPredict 有新版本了",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                VerticalAlignment = VerticalAlignment.Center
            };
            _topVersionBadge = new TextBlock
            {
                Text = "v0.2.1",
                FontFamily = WashiTheme.LabelFont,
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.Success
            };
            var verPill = new Border
            {
                Background = WashiTheme.SuccessBg,
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(5, 1, 5, 1),
                Margin = new Thickness(6, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = _topVersionBadge
            };
            titleRow.Children.Add(_topTitle);
            titleRow.Children.Add(verPill);

            _topSubtitle = new TextBlock
            {
                Text = "邮差小熊刚递来的更新短笺 · 点我拆开",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                Margin = new Thickness(0, 2, 0, 0),
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            titleBlock.Children.Add(titleRow);
            titleBlock.Children.Add(_topSubtitle);
            Grid.SetColumn(titleBlock, 1);
            topGrid.Children.Add(titleBlock);

            var rightCtrl = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) };
            _unfoldPillText = new TextBlock
            {
                Text = "拆信看看 ▾",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.SurfaceWashi
            };
            _unfoldPill = new Border
            {
                Background = WashiTheme.InkPrimary,
                CornerRadius = new CornerRadius(11),
                Padding = new Thickness(9, 4, 9, 4),
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                Child = _unfoldPillText
            };
            _unfoldPill.MouseLeftButtonDown += (s, e) => { e.Handled = true; ToggleUnfold(); };
            rightCtrl.Children.Add(_unfoldPill);

            var closeX = new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(11),
                Background = Brushes.Transparent,
                Margin = new Thickness(4, 0, 0, 0),
                Cursor = Cursors.Hand,
                ToolTip = "稍后再说",
                Child = new TextBlock
                {
                    Text = "×",
                    FontFamily = WashiTheme.LabelFont,
                    FontSize = 14,
                    Foreground = WashiTheme.InkMuted,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, -1, 0, 0)
                }
            };
            closeX.MouseEnter += (s, e) => closeX.Background = WashiTheme.SurfaceSand;
            closeX.MouseLeave += (s, e) => closeX.Background = Brushes.Transparent;
            closeX.MouseLeftButtonDown += (s, e) => { e.Handled = true; PackAndLeave(true, null); };
            rightCtrl.Children.Add(closeX);

            Grid.SetColumn(rightCtrl, 2);
            topGrid.Children.Add(rightCtrl);

            _segTop = new Border
            {
                Background = WashiTheme.SurfaceWashi,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x24, 0x23, 0x20)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(13),
                Padding = new Thickness(13, 11, 10, 11),
                Cursor = Cursors.Hand,
                Effect = new DropShadowEffect
                {
                    Color = Color.FromRgb(0x1A, 0x16, 0x0E),
                    BlurRadius = 18,
                    ShadowDepth = 4,
                    Opacity = 0.18
                },
                Child = topGrid
            };
            _segTop.MouseLeftButtonDown += (s, e) => { e.Handled = true; ToggleUnfold(); };
            _letterStack.Children.Add(_segTop);

            // --- Segment 2: Middle Z-Fold Flap (Notes / Progress / Error) ---
            _midScale = new ScaleTransform(1.0, 0.0);
            _segMidWrap = new Grid
            {
                LayoutTransform = _midScale,
                Opacity = 0,
                ClipToBounds = true,
                Visibility = Visibility.Collapsed
            };

            var midInner = new Grid();
            _midNotesPanel = new StackPanel();
            var notesHeader = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            notesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            notesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var notesTitle = new TextBlock
            {
                Text = "这次更新了什么",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.InkSecondary
            };
            _midVersionDiff = new TextBlock
            {
                Text = "当前 v0.2.0 → 新版 v0.2.1",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 10.5,
                Foreground = WashiTheme.InkMuted,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(notesTitle, 0);
            Grid.SetColumn(_midVersionDiff, 1);
            notesHeader.Children.Add(notesTitle);
            notesHeader.Children.Add(_midVersionDiff);
            _midNotesPanel.Children.Add(notesHeader);

            _notesListPanel = new StackPanel();
            _midNotesPanel.Children.Add(_notesListPanel);

            // Progress panel
            _midProgressPanel = new StackPanel { Visibility = Visibility.Collapsed };
            var progHead = new Grid { Margin = new Thickness(0, 0, 0, 6) };
            progHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            progHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            _progLabel = new TextBlock
            {
                Text = "正在下载新版本…",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.InkPrimary
            };
            _progPct = new TextBlock
            {
                Text = "0%",
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11,
                Foreground = WashiTheme.Success,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(_progLabel, 0);
            Grid.SetColumn(_progPct, 1);
            progHead.Children.Add(_progLabel);
            progHead.Children.Add(_progPct);
            _midProgressPanel.Children.Add(progHead);

            _progFill = new Border
            {
                Width = 0,
                Height = 8,
                HorizontalAlignment = HorizontalAlignment.Left,
                Background = WashiTheme.Success,
                CornerRadius = new CornerRadius(4)
            };
            var progTrack = new Border
            {
                Height = 8,
                CornerRadius = new CornerRadius(4),
                Background = WashiTheme.SurfaceSand,
                Margin = new Thickness(0, 0, 0, 7),
                Child = _progFill
            };
            _midProgressPanel.Children.Add(progTrack);

            _progSub = new TextBlock
            {
                Text = "完成后会自动帮你重新打开，原有设置和白名单都会完整保留。",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap
            };
            _midProgressPanel.Children.Add(_progSub);

            // Error / manual fallback panel
            _midErrorPanel = new StackPanel { Visibility = Visibility.Collapsed };
            _errMessage = new TextBlock
            {
                Text = "",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11.5,
                Foreground = WashiTheme.Danger,
                TextWrapping = TextWrapping.Wrap
            };
            _midErrorPanel.Children.Add(_errMessage);

            var midStack = new StackPanel();
            midStack.Children.Add(_midNotesPanel);
            midStack.Children.Add(_midProgressPanel);
            midStack.Children.Add(_midErrorPanel);

            var midBorder = new Border
            {
                Background = WashiTheme.SurfaceWashi,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x24, 0x23, 0x20)),
                BorderThickness = new Thickness(1, 0, 1, 0),
                Padding = new Thickness(14, 10, 14, 10),
                Child = midStack
            };

            var midDashed = new Rectangle
            {
                Height = 1,
                VerticalAlignment = VerticalAlignment.Bottom,
                Stroke = WashiTheme.BorderHairline,
                StrokeDashArray = new DoubleCollection(new double[] { 4, 3 }),
                StrokeThickness = 1,
                IsHitTestVisible = false
            };

            _midCreaseShade = new Border
            {
                Height = 28,
                VerticalAlignment = VerticalAlignment.Top,
                IsHitTestVisible = false,
                Opacity = 0.75,
                Background = new LinearGradientBrush(
                    Color.FromArgb(0x44, 0x18, 0x15, 0x10),
                    Color.FromArgb(0x00, 0x18, 0x15, 0x10),
                    new Point(0, 0),
                    new Point(0, 1))
            };

            midInner.Children.Add(midBorder);
            midInner.Children.Add(midDashed);
            midInner.Children.Add(_midCreaseShade);
            _segMidWrap.Children.Add(midInner);
            _letterStack.Children.Add(_segMidWrap);

            // --- Segment 3: Bottom Z-Fold Flap (Reassurance + Action Buttons) ---
            _botScale = new ScaleTransform(1.0, 0.0);
            _segBotWrap = new Grid
            {
                LayoutTransform = _botScale,
                Opacity = 0,
                ClipToBounds = true,
                Visibility = Visibility.Collapsed
            };

            var botStack = new StackPanel();
            _reassuranceText = new TextBlock
            {
                Text = "更新后，你的账号设置、白名单和历史习惯都会完整保留。",
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                Foreground = WashiTheme.InkSecondary,
                TextWrapping = TextWrapping.Wrap
            };
            var reassuranceBox = new Border
            {
                Background = WashiTheme.SurfaceSand,
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 0, 0, 9),
                Child = _reassuranceText
            };
            botStack.Children.Add(reassuranceBox);
            botStack.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 0, 0, 9)));

            _botActionsNormal = new Grid();
            _botActionsNormal.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            _botActionsNormal.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            _botActionsNormal.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            _btnSkip = CreateGhostTextButton("跳过这个版本", (s, e) =>
            {
                string ver = _release != null ? _release.Version : "";
                PackAndLeave(false, ver);
            });
            Grid.SetColumn(_btnSkip, 0);
            _botActionsNormal.Children.Add(_btnSkip);

            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            _btnLater = WashiTheme.CreatePaperButton("稍后再说", (s, e) => PackAndLeave(true, null), new Thickness(11, 5, 11, 5));
            _btnLater.FontSize = 11.5;
            _btnLater.Margin = new Thickness(0, 0, 7, 0);
            _btnUpdate = WashiTheme.CreatePrimaryInkButton("立即更新", (s, e) => StartUpdateDownload(), new Thickness(14, 5, 14, 5));
            _btnUpdate.FontSize = 11.5;
            rightBtns.Children.Add(_btnLater);
            rightBtns.Children.Add(_btnUpdate);
            Grid.SetColumn(rightBtns, 2);
            _botActionsNormal.Children.Add(rightBtns);
            botStack.Children.Add(_botActionsNormal);

            _botActionsError = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                Visibility = Visibility.Collapsed
            };
            _btnOpenFolder = WashiTheme.CreatePrimaryInkButton("打开新版所在文件夹", (s, e) => OpenFallbackFolder(), new Thickness(12, 5, 12, 5));
            _btnOpenFolder.FontSize = 11.5;
            _btnOpenFolder.Margin = new Thickness(0, 0, 7, 0);
            _btnOpenFolder.Visibility = Visibility.Collapsed;
            _btnRetry = WashiTheme.CreatePrimaryInkButton("再试一次", (s, e) => StartUpdateDownload(), new Thickness(12, 5, 12, 5));
            _btnRetry.FontSize = 11.5;
            _btnRetry.Margin = new Thickness(0, 0, 7, 0);
            var btnErrClose = WashiTheme.CreatePaperButton("稍后再说", (s, e) => PackAndLeave(true, null), new Thickness(11, 5, 11, 5));
            btnErrClose.FontSize = 11.5;
            _botActionsError.Children.Add(_btnOpenFolder);
            _botActionsError.Children.Add(_btnRetry);
            _botActionsError.Children.Add(btnErrClose);
            botStack.Children.Add(_botActionsError);

            var botBorder = new Border
            {
                Background = WashiTheme.SurfaceWashi,
                BorderBrush = new SolidColorBrush(Color.FromRgb(0x24, 0x23, 0x20)),
                BorderThickness = new Thickness(1, 0, 1, 1),
                CornerRadius = new CornerRadius(0, 0, 13, 13),
                Padding = new Thickness(14, 9, 14, 13),
                Effect = new DropShadowEffect
                {
                    Color = Color.FromRgb(0x1A, 0x16, 0x0E),
                    BlurRadius = 24,
                    ShadowDepth = 8,
                    Opacity = 0.22
                },
                Child = botStack
            };

            _botCreaseShade = new Border
            {
                Height = 24,
                VerticalAlignment = VerticalAlignment.Top,
                IsHitTestVisible = false,
                Opacity = 0.75,
                Background = new LinearGradientBrush(
                    Color.FromArgb(0x44, 0x18, 0x15, 0x10),
                    Color.FromArgb(0x00, 0x18, 0x15, 0x10),
                    new Point(0, 0),
                    new Point(0, 1))
            };

            var botInner = new Grid();
            botInner.Children.Add(botBorder);
            botInner.Children.Add(_botCreaseShade);
            _segBotWrap.Children.Add(botInner);
            _letterStack.Children.Add(_segBotWrap);

            root.Children.Add(_letterStack);

            // =================================================================
            // ACTOR 1: FULL-BODY POSTMAN BEAR (6 embedded PNG poses, pure silent mime!)
            // =================================================================
            _bearMoveTx = new TranslateTransform(176, 0);
            _bearBounceTy = new TranslateTransform(0, 0);
            _bearTilt = new RotateTransform(0);
            var kineticGroup = new TransformGroup();
            kineticGroup.Children.Add(_bearTilt);
            kineticGroup.Children.Add(_bearBounceTy);

            _bearHost = new Grid
            {
                Width = 166,
                Height = 166,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 4),
                RenderTransform = _bearMoveTx,
                Opacity = 0,
                Cursor = Cursors.Hand
            };

            _bearShadow = new Ellipse
            {
                Width = 80,
                Height = 11,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 3),
                Opacity = 0,
                IsHitTestVisible = false,
                Fill = new RadialGradientBrush(
                    Color.FromArgb(0x36, 0x2A, 0x22, 0x16),
                    Color.FromArgb(0x00, 0x2A, 0x22, 0x16))
            };
            _bearHost.Children.Add(_bearShadow);

            _bearKinetic = new Grid
            {
                Width = 166,
                Height = 166,
                RenderTransformOrigin = new Point(0.5, 0.92),
                RenderTransform = kineticGroup
            };

            string[] poseKeys = new[] { "peek", "walk", "pull", "offer", "happy", "leave" };
            foreach (string key in poseKeys)
            {
                var img = new Image
                {
                    Source = AppIconHelper.LoadPostmanPoseImage(key),
                    Stretch = Stretch.Uniform,
                    Opacity = 0,
                    IsHitTestVisible = false
                };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                _poseImages[key] = img;
                _bearKinetic.Children.Add(img);
            }
            _bearHost.Children.Add(_bearKinetic);
            _bearHost.MouseLeftButtonDown += (s, e) => { e.Handled = true; ToggleUnfold(); };

            root.Children.Add(_bearHost);

            Content = root;
        }

        private static Button CreateGhostTextButton(string text, RoutedEventHandler onClick)
        {
            var btn = new Button
            {
                Content = text,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Padding = new Thickness(4, 4, 4, 4),
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center
            };
            btn.Click += onClick;
            return btn;
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            _hwnd = new WindowInteropHelper(this).Handle;
            int ex = GetWindowLong(_hwnd, GWL_EXSTYLE);
            SetWindowLong(_hwnd, GWL_EXSTYLE, ex | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE);
            var src = HwndSource.FromHwnd(_hwnd);
            if (src != null)
            {
                src.AddHook(WndProc);
            }
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_MOUSEACTIVATE)
            {
                handled = true;
                return new IntPtr(MA_NOACTIVATE);
            }
            return IntPtr.Zero;
        }

        public void PresentUpdate(PlatformReleaseInfo release, string currentVersion, bool isImportant, bool allowLocalDev, bool autoRetreatWhenIgnored)
        {
            if (release == null) return;
            CancelTimersAndDownload();

            _release = release;
            _currentVersion = string.IsNullOrWhiteSpace(currentVersion) ? AppMeta.Version : currentVersion;
            _isImportant = isImportant;
            _allowLocalDev = allowLocalDev;
            _allowAutoRetreat = autoRetreatWhenIgnored;
            _fallbackFolder = "";

            PopulateReleaseContent();
            PositionBottomRight();
            ShowWithoutActivating();
            PlayDeliveryChoreography();
        }

        public void HideImmediately()
        {
            CancelTimersAndDownload();
            _phase = "offstage";
            if (_isShown)
            {
                Hide();
                _isShown = false;
            }
        }

        private void PositionBottomRight()
        {
            var wa = SystemParameters.WorkArea;
            Left = wa.Right - Width;
            Top = wa.Bottom - Height - 2;
        }

        private void ShowWithoutActivating()
        {
            if (!_isShown)
            {
                Show();
                _isShown = true;
            }
            if (_hwnd != IntPtr.Zero)
            {
                ShowWindow(_hwnd, SW_SHOWNOACTIVATE);
            }
        }

        private void PopulateReleaseContent()
        {
            _topTitle.Text = _isImportant ? "有重要新版本" : "LarkPredict 有新版本了";
            _topVersionBadge.Text = "v" + _release.Version;
            _topSubtitle.Text = "邮差小熊刚递来的更新短笺 · 点我拆开";
            _unfoldPill.Background = WashiTheme.InkPrimary;
            _unfoldPillText.Foreground = WashiTheme.SurfaceWashi;
            _unfoldPillText.Text = "拆信看看 ▾";

            string sizeSuffix = _release.SizeBytes > 0
                ? string.Format(" · 约 {0:0.0} MB", Math.Max(0.1, _release.SizeBytes / (1024.0 * 1024.0)))
                : "";
            _midVersionDiff.Text = string.Format("当前 v{0} → 新版 v{1}{2}", _currentVersion, _release.Version, sizeSuffix);

            _notesListPanel.Children.Clear();
            var notes = (_release.Notes != null && _release.Notes.Count > 0)
                ? _release.Notes
                : new List<string> { "优化了整体使用体验和稳定性" };

            int shown = 0;
            foreach (string line in notes)
            {
                if (shown >= 4) break;
                var row = new Grid { Margin = new Thickness(0, 0, 0, 4) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var dot = new TextBlock
                {
                    Text = "•",
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 11.5,
                    Foreground = WashiTheme.InkMuted,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                var txt = new TextBlock
                {
                    Text = line,
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 11.5,
                    Foreground = WashiTheme.InkPrimary,
                    TextWrapping = TextWrapping.Wrap
                };
                Grid.SetColumn(dot, 0);
                Grid.SetColumn(txt, 1);
                row.Children.Add(dot);
                row.Children.Add(txt);
                _notesListPanel.Children.Add(row);
                shown++;
            }

            _midNotesPanel.Visibility = Visibility.Visible;
            _midProgressPanel.Visibility = Visibility.Collapsed;
            _midErrorPanel.Visibility = Visibility.Collapsed;
            _botActionsNormal.Visibility = Visibility.Visible;
            _botActionsError.Visibility = Visibility.Collapsed;
            _btnSkip.Visibility = _isImportant ? Visibility.Collapsed : Visibility.Visible;
            _reassuranceText.Text = "更新后，你的账号设置、白名单和历史习惯都会完整保留。";
        }

        private void PlayDeliveryChoreography()
        {
            _phase = "entering";
            StopKineticAnimations();

            // Reset initial state cleanly
            SetActivePose("peek");
            _bearMoveTx.BeginAnimation(TranslateTransform.XProperty, null);
            _bearMoveTx.X = 176;
            _bearHost.BeginAnimation(UIElement.OpacityProperty, null);
            _bearHost.Opacity = 0;
            _bearShadow.Opacity = 0;

            _letterStack.BeginAnimation(UIElement.OpacityProperty, null);
            _letterStack.Opacity = 0;
            _letterStack.IsHitTestVisible = false;
            _letterMoveTx.BeginAnimation(TranslateTransform.XProperty, null);
            _letterMoveTx.X = 64;
            _letterBagScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            _letterBagScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            _letterBagScale.ScaleX = 0.26;
            _letterBagScale.ScaleY = 0.26;

            _segTop.CornerRadius = new CornerRadius(13);
            _segMidWrap.Visibility = Visibility.Collapsed;
            _segBotWrap.Visibility = Visibility.Collapsed;
            _midScale.ScaleY = 0;
            _botScale.ScaleY = 0;

            // Scene 1: Peek curiously from right screen edge
            Schedule(70, () =>
            {
                AnimateDouble(_bearHost, UIElement.OpacityProperty, 1.0, 260);
                AnimateDouble(_bearMoveTx, TranslateTransform.XProperty, 6.0, 500, new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = 0.28 });
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, -2.5, 360);
            });
            Schedule(520, () =>
            {
                if (_phase == "entering") AnimateDouble(_bearTilt, RotateTransform.AngleProperty, 0.0, 320);
            });

            // Scene 2: Step cleanly out from right edge with bouncy footsteps
            Schedule(980, () =>
            {
                SetActivePose("walk");
                _bearMoveTx.BeginAnimation(TranslateTransform.XProperty, null);
                _bearMoveTx.X = 66;
                AnimateDouble(_bearShadow, UIElement.OpacityProperty, 1.0, 260);
                StartWalkBounce();
                AnimateDouble(_bearMoveTx, TranslateTransform.XProperty, -12.0, 820, new CubicEase { EasingMode = EasingMode.EaseOut });
            });

            // Scene 3: Pause & rummage inside caramel crossbody satchel
            Schedule(1860, () =>
            {
                StopKineticAnimations();
                SetActivePose("pull");
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, -2.8, 220);
                AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, 2.0, 220);
            });
            Schedule(2180, () =>
            {
                if (_phase != "entering") return;
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, 1.4, 240);
                AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, -3.5, 240);
            });
            Schedule(2480, () =>
            {
                if (_phase != "entering") return;
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, 0.0, 180);
                AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, 0.0, 180);
            });

            // Scene 4: Offer folded letter -> Compact Washi strip emerges beside Bear's paws!
            Schedule(2720, () =>
            {
                _phase = "offered";
                SetActivePose("offer");
                StartIdleBreathe(-2.5, 0.8);

                _letterStack.IsHitTestVisible = true;
                var spring = new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = 0.25 };
                AnimateDouble(_letterStack, UIElement.OpacityProperty, 1.0, 260);
                AnimateDouble(_letterMoveTx, TranslateTransform.XProperty, 0.0, 440, spring);
                AnimateDouble(_letterBagScale, ScaleTransform.ScaleXProperty, 1.0, 440, spring);
                AnimateDouble(_letterBagScale, ScaleTransform.ScaleYProperty, 1.0, 440, spring);

                StartAutoRetreatTimerIfAllowed();
            });
        }

        private void ToggleUnfold()
        {
            if (_phase == "offered")
            {
                UnfoldZFoldLetter();
            }
            else if (_phase == "open")
            {
                CollapseToOffer();
            }
        }

        private void UnfoldZFoldLetter()
        {
            if (_phase != "offered") return;
            StopAutoRetreatTimer();
            StopKineticAnimations();
            _phase = "open";

            _topSubtitle.Text = "来自 LarkPredict 的更新短笺";
            _unfoldPill.Background = WashiTheme.SurfaceSand;
            _unfoldPillText.Foreground = WashiTheme.InkPrimary;
            _unfoldPillText.Text = "收起 ▴";
            _segTop.CornerRadius = new CornerRadius(13, 13, 0, 0);

            // Bear hops joyfully into happy pose!
            SetActivePose("happy");
            AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, -11.0, 200, new CubicEase { EasingMode = EasingMode.EaseOut });
            AnimateDouble(_bearTilt, RotateTransform.AngleProperty, -2.8, 200);
            Schedule(210, () =>
            {
                if (_phase == "open")
                {
                    AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, 0.0, 240, new CubicEase { EasingMode = EasingMode.EaseInOut });
                    AnimateDouble(_bearTilt, RotateTransform.AngleProperty, 0.0, 240);
                    Schedule(250, () => { if (_phase == "open") StartIdleBreathe(-3.0, 1.5); });
                }
            });

            // Flap 1 (Middle) unfolds smoothly
            _segMidWrap.Visibility = Visibility.Visible;
            _midCreaseShade.Opacity = 0.78;
            AnimateDouble(_midScale, ScaleTransform.ScaleYProperty, 1.0, 360, new CubicEase { EasingMode = EasingMode.EaseOut });
            AnimateDouble(_segMidWrap, UIElement.OpacityProperty, 1.0, 220);
            AnimateDouble(_midCreaseShade, UIElement.OpacityProperty, 0.0, 440);

            // Flap 2 (Bottom) cascades open 130ms later
            Schedule(130, () =>
            {
                if (_phase != "open") return;
                _segBotWrap.Visibility = Visibility.Visible;
                _botCreaseShade.Opacity = 0.78;
                AnimateDouble(_botScale, ScaleTransform.ScaleYProperty, 1.0, 380, new CubicEase { EasingMode = EasingMode.EaseOut });
                AnimateDouble(_segBotWrap, UIElement.OpacityProperty, 1.0, 220);
                AnimateDouble(_botCreaseShade, UIElement.OpacityProperty, 0.0, 440);
            });
        }

        private void CollapseToOffer()
        {
            if (_phase != "open" && _phase != "error") return;
            StopKineticAnimations();
            _phase = "offered";

            _topSubtitle.Text = "邮差小熊刚递来的更新短笺 · 点我拆开";
            _unfoldPill.Background = WashiTheme.InkPrimary;
            _unfoldPillText.Foreground = WashiTheme.SurfaceWashi;
            _unfoldPillText.Text = "拆信看看 ▾";

            SetActivePose("offer");
            StartIdleBreathe(-2.5, 0.8);

            // Reverse Z-Fold close: Bottom folds first, then Middle
            AnimateDouble(_botScale, ScaleTransform.ScaleYProperty, 0.0, 240, new CubicEase { EasingMode = EasingMode.EaseIn });
            AnimateDouble(_segBotWrap, UIElement.OpacityProperty, 0.0, 200);
            Schedule(100, () =>
            {
                AnimateDouble(_midScale, ScaleTransform.ScaleYProperty, 0.0, 260, new CubicEase { EasingMode = EasingMode.EaseIn });
                AnimateDouble(_segMidWrap, UIElement.OpacityProperty, 0.0, 210);
            });
            Schedule(370, () =>
            {
                if (_phase == "offered")
                {
                    _segMidWrap.Visibility = Visibility.Collapsed;
                    _segBotWrap.Visibility = Visibility.Collapsed;
                    _segTop.CornerRadius = new CornerRadius(13);
                }
            });
        }

        private void PackAndLeave(bool notifyLater, string skipVersion)
        {
            if (_phase == "offstage" || _phase == "leaving") return;
            bool wasOpen = (_phase == "open" || _phase == "error" || _phase == "updating");
            CancelTimersAndDownload();
            _phase = "leaving";
            StopKineticAnimations();

            if (!string.IsNullOrWhiteSpace(skipVersion))
            {
                var h = OnSkipVersion;
                if (h != null) h(skipVersion);
            }
            else if (notifyLater)
            {
                var h = OnDismissLater;
                if (h != null) h();
            }

            if (wasOpen)
            {
                AnimateDouble(_botScale, ScaleTransform.ScaleYProperty, 0.0, 220, new CubicEase { EasingMode = EasingMode.EaseIn });
                AnimateDouble(_segBotWrap, UIElement.OpacityProperty, 0.0, 180);
                Schedule(90, () =>
                {
                    AnimateDouble(_midScale, ScaleTransform.ScaleYProperty, 0.0, 240, new CubicEase { EasingMode = EasingMode.EaseIn });
                    AnimateDouble(_segMidWrap, UIElement.OpacityProperty, 0.0, 190);
                });
                Schedule(340, () =>
                {
                    _segMidWrap.Visibility = Visibility.Collapsed;
                    _segBotWrap.Visibility = Visibility.Collapsed;
                    _segTop.CornerRadius = new CornerRadius(13);
                });
            }

            int packDelay = wasOpen ? 390 : 50;
            // Tuck folded letter back into satchel ('pull' pose)
            Schedule(packDelay, () =>
            {
                _letterStack.IsHitTestVisible = false;
                AnimateDouble(_letterMoveTx, TranslateTransform.XProperty, 64.0, 280, new CubicEase { EasingMode = EasingMode.EaseIn });
                AnimateDouble(_letterBagScale, ScaleTransform.ScaleXProperty, 0.26, 280);
                AnimateDouble(_letterBagScale, ScaleTransform.ScaleYProperty, 0.26, 280);
                AnimateDouble(_letterStack, UIElement.OpacityProperty, 0.0, 240);

                SetActivePose("pull");
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, -2.5, 220);
                AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, 2.0, 220);
            });
            Schedule(packDelay + 300, () =>
            {
                AnimateDouble(_bearTilt, RotateTransform.AngleProperty, 0.0, 180);
                AnimateDouble(_bearBounceTy, TranslateTransform.YProperty, 0.0, 180);
            });

            // Turn around waving goodbye & walk off right edge ('leave' pose)
            Schedule(packDelay + 600, () =>
            {
                SetActivePose("leave");
                StartWalkBounce();
                AnimateDouble(_bearMoveTx, TranslateTransform.XProperty, 196.0, 820, new CubicEase { EasingMode = EasingMode.EaseIn });
                AnimateDouble(_bearHost, UIElement.OpacityProperty, 0.0, 740);
                AnimateDouble(_bearShadow, UIElement.OpacityProperty, 0.0, 320);
            });
            Schedule(packDelay + 1460, () =>
            {
                HideImmediately();
            });
        }

        private void StartUpdateDownload()
        {
            if (_release == null || _phase == "updating") return;
            StopAutoRetreatTimer();
            _phase = "updating";
            _topSubtitle.Text = "正在为你换上新版本…";

            _midNotesPanel.Visibility = Visibility.Collapsed;
            _midErrorPanel.Visibility = Visibility.Collapsed;
            _midProgressPanel.Visibility = Visibility.Visible;
            _botActionsNormal.Visibility = Visibility.Collapsed;
            _botActionsError.Visibility = Visibility.Collapsed;
            UpdateProgressUi(5, "正在下载新版本…");

            _downloadCts = new CancellationTokenSource();
            var ct = _downloadCts.Token;
            var cfg = _getConfig != null ? _getConfig() : null;
            var release = _release;
            bool allowLocal = _allowLocalDev;

            Task.Run(async () =>
            {
                try
                {
                    string zipPath = await UpdateChecker.DownloadAndVerifyZipAsync(
                        release,
                        cfg,
                        allowLocal,
                        (pct, label) => PostUi(() => UpdateProgressUi(pct, label)),
                        ct).ConfigureAwait(false);

                    PostUi(() => UpdateProgressUi(94, "准备好了，正在更新并重新打开…"));
                    var outcome = UpdateChecker.StageAndLaunchUpdater(zipPath, release.Version);

                    PostUi(() =>
                    {
                        if (outcome.LaunchedHotSwap)
                        {
                            UpdateProgressUi(100, outcome.FriendlyMessage);
                            Schedule(650, () =>
                            {
                                var h = OnRequestShutdownForSwap;
                                if (h != null) h();
                            });
                        }
                        else
                        {
                            ShowUpdateError(outcome.FriendlyMessage, outcome.FallbackFolderPath);
                        }
                    });
                }
                catch (OperationCanceledException)
                {
                }
                catch (Exception ex)
                {
                    string friendly = string.IsNullOrWhiteSpace(ex.Message)
                        ? "下载更新失败，请稍后再试。"
                        : ex.Message;
                    PostUi(() => ShowUpdateError(friendly, ""));
                }
            });
        }

        private void PostUi(Action action)
        {
            if (action == null) return;
            Dispatcher.BeginInvoke(action);
        }

        private void UpdateProgressUi(int pct, string label)
        {
            int clamped = Math.Max(0, Math.Min(100, pct));
            _progLabel.Text = label ?? "正在更新…";
            _progPct.Text = clamped + "%";
            _progFill.Width = 322.0 * (clamped / 100.0);
        }

        private void ShowUpdateError(string friendlyMessage, string fallbackFolder)
        {
            _phase = "error";
            _fallbackFolder = fallbackFolder ?? "";
            _midProgressPanel.Visibility = Visibility.Collapsed;
            _midNotesPanel.Visibility = Visibility.Collapsed;
            _midErrorPanel.Visibility = Visibility.Visible;
            _errMessage.Text = friendlyMessage;

            _botActionsNormal.Visibility = Visibility.Collapsed;
            _botActionsError.Visibility = Visibility.Visible;
            bool hasFolder = !string.IsNullOrWhiteSpace(_fallbackFolder);
            _btnOpenFolder.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;
            _btnRetry.Visibility = hasFolder ? Visibility.Collapsed : Visibility.Visible;
        }

        private void OpenFallbackFolder()
        {
            if (string.IsNullOrWhiteSpace(_fallbackFolder)) return;
            try
            {
                Process.Start("explorer.exe", "\"" + _fallbackFolder + "\"");
            }
            catch { }
        }

        private void SetActivePose(string poseKey)
        {
            foreach (var kv in _poseImages)
            {
                double target = string.Equals(kv.Key, poseKey, StringComparison.OrdinalIgnoreCase) ? 1.0 : 0.0;
                AnimateDouble(kv.Value, UIElement.OpacityProperty, target, 100);
            }
        }

        private void StartWalkBounce()
        {
            StopKineticAnimations();
            var bob = new DoubleAnimation(0.0, -7.5, TimeSpan.FromMilliseconds(155))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            var tilt = new DoubleAnimation(-2.3, 2.3, TimeSpan.FromMilliseconds(310))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            _bearBounceTy.BeginAnimation(TranslateTransform.YProperty, bob);
            _bearTilt.BeginAnimation(RotateTransform.AngleProperty, tilt);
        }

        private void StartIdleBreathe(double ampY, double tiltDeg)
        {
            StopKineticAnimations();
            var bob = new DoubleAnimation(0.0, ampY, TimeSpan.FromMilliseconds(1500))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            var tilt = new DoubleAnimation(-tiltDeg * 0.6, tiltDeg, TimeSpan.FromMilliseconds(1600))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            };
            _bearBounceTy.BeginAnimation(TranslateTransform.YProperty, bob);
            _bearTilt.BeginAnimation(RotateTransform.AngleProperty, tilt);
        }

        private void StopKineticAnimations()
        {
            _bearBounceTy.BeginAnimation(TranslateTransform.YProperty, null);
            _bearBounceTy.Y = 0;
            _bearTilt.BeginAnimation(RotateTransform.AngleProperty, null);
            _bearTilt.Angle = 0;
        }

        private static void AnimateDouble(IAnimatable target, DependencyProperty prop, double toValue, int durationMs, IEasingFunction easing = null)
        {
            var anim = new DoubleAnimation
            {
                To = toValue,
                Duration = TimeSpan.FromMilliseconds(durationMs),
                EasingFunction = easing ?? new CubicEase { EasingMode = EasingMode.EaseOut }
            };
            target.BeginAnimation(prop, anim);
        }

        private void Schedule(int delayMs, Action action)
        {
            var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(delayMs) };
            t.Tick += (s, e) =>
            {
                t.Stop();
                _activeTimers.Remove(t);
                action();
            };
            _activeTimers.Add(t);
            t.Start();
        }

        private void StartAutoRetreatTimerIfAllowed()
        {
            StopAutoRetreatTimer();
            if (!_allowAutoRetreat || _isImportant) return;
            _autoRetreatTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(14) };
            _autoRetreatTimer.Tick += (s, e) =>
            {
                StopAutoRetreatTimer();
                if (_phase == "offered")
                {
                    PackAndLeave(true, null);
                }
            };
            _autoRetreatTimer.Start();
        }

        private void StopAutoRetreatTimer()
        {
            if (_autoRetreatTimer != null)
            {
                _autoRetreatTimer.Stop();
                _autoRetreatTimer = null;
            }
        }

        private void CancelTimersAndDownload()
        {
            StopAutoRetreatTimer();
            foreach (var t in _activeTimers)
            {
                try { t.Stop(); } catch { }
            }
            _activeTimers.Clear();
            if (_downloadCts != null)
            {
                try { _downloadCts.Cancel(); _downloadCts.Dispose(); } catch { }
                _downloadCts = null;
            }
        }
    }
}
