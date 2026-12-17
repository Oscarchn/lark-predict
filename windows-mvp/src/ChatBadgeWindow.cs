using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace LarkPredictWin
{
    /// <summary>
    /// Washi Bauhaus (和纸墨迹) collapsible in-Feishu mini-plugin dock anchored at the top-right edge
    /// of Feishu's chat pane:
    /// - Collapsed by default into a compact ~28px status dot pinned to the right edge so it never blocks
    ///   Feishu's top tabs/actions; transparent pixels to the left remain 100% click-through.
    /// - Smooth 160ms CubicEase slide-out to the left on mouse hover (or click), auto-collapsing after
    ///   350ms when the pointer leaves.
    /// - Scheme B adaptive: Warm Washi Paper over light Feishu, Warm Sumi Dark over dark Feishu.
    /// </summary>
    public sealed class ChatBadgeWindow : Window
    {
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_TOPMOST = 0x00000008;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WM_MOUSEACTIVATE = 0x0021;
        private const int MA_NOACTIVATE = 3;
        private const int SW_SHOWNOACTIVATE = 4;

        private const double CanvasWidthDip = 276.0;
        private const double CanvasHeightDip = 44.0;

        [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        public event Action OnToggleWhitelistClicked;
        public event Action OnManualTriggerClicked;
        public event Action OnOpenEvolutionClicked;
        public event Action OnOpenSettingsClicked;

        private readonly Border _shell;
        private readonly Border _drawerClip;
        private readonly StackPanel _drawerRow;
        private readonly Border _toggleChip;
        private readonly Border _statusDot;
        private readonly TextBlock _toggleLabel;
        private readonly Border _divider;
        private readonly Border _triggerBtn;
        private readonly Border _evoBtn;
        private readonly Border _evoIconSlot;
        private readonly Border _evoDot;
        private readonly Border _cfgBtn;

        // Right-edge compact collapsed handle dot
        private readonly Border _handleBtn;
        private readonly Border _handleStatusDot;
        private readonly Border _handleEvoDot;
        private readonly TextBlock _handleChevron;

        private readonly DispatcherTimer _collapseTimer;

        private IntPtr _hwnd = IntPtr.Zero;
        private bool _isShown;
        private bool _isExpanded;
        private bool _currentAllowed;
        private bool _useDark = true;
        private bool _lastRenderedDark = true;
        private bool _renderedOnce;

        public IntPtr Handle { get { return _hwnd; } }
        public bool IsExpanded { get { return _isExpanded; } }

        public ChatBadgeWindow()
        {
            Title = "LarkPredictMiniDock";
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            Topmost = true;
            ShowInTaskbar = false;
            ShowActivated = false;
            Focusable = false;
            SizeToContent = SizeToContent.Manual;
            Width = CanvasWidthDip;
            Height = CanvasHeightDip;
            ResizeMode = ResizeMode.NoResize;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;

            _collapseTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(350) };
            _collapseTimer.Tick += (s, e) =>
            {
                _collapseTimer.Stop();
                if (!_shell.IsMouseOver)
                {
                    SetExpanded(false, true);
                }
            };

            // --- Expandable Drawer Row (slides out smoothly to the left of the right-edge dot) ---
            _drawerRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 4, 0)
            };

            // 1. Primary 1-click Whitelist Toggle Pill
            _statusDot = new Border
            {
                Width = 7,
                Height = 7,
                CornerRadius = new CornerRadius(4),
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            _toggleLabel = new TextBlock
            {
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            };
            var toggleInner = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            toggleInner.Children.Add(_statusDot);
            toggleInner.Children.Add(_toggleLabel);

            _toggleChip = new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(9, 4, 10, 4),
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand,
                SnapsToDevicePixels = true,
                Child = toggleInner
            };
            _toggleChip.MouseEnter += (s, e) => ApplyToggleChipVisual(true);
            _toggleChip.MouseLeave += (s, e) => ApplyToggleChipVisual(false);
            _toggleChip.MouseLeftButtonDown += (s, e) =>
            {
                e.Handled = true;
                var h = OnToggleWhitelistClicked;
                if (h != null) h();
            };
            _drawerRow.Children.Add(_toggleChip);

            // Crisp 1px hairline vertical divider
            _divider = new Border
            {
                Width = 1,
                Height = 13,
                Margin = new Thickness(5, 0, 4, 0),
                VerticalAlignment = VerticalAlignment.Center,
                SnapsToDevicePixels = true
            };
            _drawerRow.Children.Add(_divider);

            // 2. Monochrome Vector Action Buttons
            _triggerBtn = BuildVectorDot("bolt", "立即预测当前会话 (Ctrl+Alt+P)", () =>
            {
                var h = OnManualTriggerClicked;
                if (h != null) h();
            });
            _drawerRow.Children.Add(_triggerBtn);

            // 3. Evolution Center Vector Button + Pending Proposal Ochre Dot
            var evoGrid = new Grid { Width = 24, Height = 24 };
            _evoIconSlot = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            evoGrid.Children.Add(_evoIconSlot);
            _evoDot = new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 2, 2, 0),
                Visibility = Visibility.Collapsed
            };
            evoGrid.Children.Add(_evoDot);
            _evoBtn = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(12),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                Margin = new Thickness(2, 0, 0, 0),
                ToolTip = "打开策略自进化中心",
                Child = evoGrid
            };
            _evoBtn.MouseEnter += (s, e) =>
            {
                _evoBtn.Background = _useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
                _evoIconSlot.Child = WashiTheme.CreateVectorIcon("pulse", _useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi, 12);
            };
            _evoBtn.MouseLeave += (s, e) =>
            {
                _evoBtn.Background = Brushes.Transparent;
                _evoIconSlot.Child = WashiTheme.CreateVectorIcon("pulse", _useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary, 12);
            };
            _evoBtn.MouseLeftButtonDown += (s, e) =>
            {
                e.Handled = true;
                var h = OnOpenEvolutionClicked;
                if (h != null) h();
            };
            _drawerRow.Children.Add(_evoBtn);

            // 4. Settings Vector Button
            _cfgBtn = BuildVectorDot("sliders", "模型与 API Key 设置", () =>
            {
                var h = OnOpenSettingsClicked;
                if (h != null) h();
            });
            _cfgBtn.Margin = new Thickness(2, 0, 0, 0);
            _drawerRow.Children.Add(_cfgBtn);

            // Clipped animated drawer container (starts collapsed: Width=0, Opacity=0)
            _drawerClip = new Border
            {
                Width = 0,
                Opacity = 0,
                ClipToBounds = true,
                VerticalAlignment = VerticalAlignment.Center,
                Child = _drawerRow
            };

            // --- Compact Right-Edge Handle Dot (always visible ~24px) ---
            var handleGrid = new Grid { Width = 22, Height = 22 };
            var handleCenter = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            _handleChevron = new TextBlock
            {
                Text = "‹",
                FontFamily = WashiTheme.LabelFont,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, -1, 2, 0),
                Opacity = 0.72
            };
            _handleStatusDot = new Border
            {
                Width = 7,
                Height = 7,
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center
            };
            handleCenter.Children.Add(_handleChevron);
            handleCenter.Children.Add(_handleStatusDot);
            handleGrid.Children.Add(handleCenter);

            _handleEvoDot = new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 1, 1, 0),
                Visibility = Visibility.Collapsed
            };
            handleGrid.Children.Add(_handleEvoDot);

            _handleBtn = new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(11),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                ToolTip = "LarkPredict · 悬停或点击展开白名单与快捷操作",
                Child = handleGrid
            };
            _handleBtn.MouseLeftButtonDown += (s, e) =>
            {
                e.Handled = true;
                _collapseTimer.Stop();
                SetExpanded(!_isExpanded, true);
            };

            var shellRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center
            };
            shellRow.Children.Add(_drawerClip);
            shellRow.Children.Add(_handleBtn);

            _shell = new Border
            {
                CornerRadius = new CornerRadius(15),
                Padding = new Thickness(4, 3, 4, 3),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                SnapsToDevicePixels = true,
                Child = shellRow
            };
            _shell.MouseEnter += (s, e) =>
            {
                _collapseTimer.Stop();
                if (!_isExpanded) SetExpanded(true, true);
            };
            _shell.MouseLeave += (s, e) =>
            {
                if (_isExpanded)
                {
                    _collapseTimer.Stop();
                    _collapseTimer.Start();
                }
            };

            // Fixed transparent outer canvas pinned right -> zero Win32 resize jitter & click-through on transparent area
            var host = new Grid
            {
                Background = Brushes.Transparent,
                Margin = new Thickness(4, 4, 6, 4)
            };
            host.Children.Add(_shell);
            Content = host;

            SourceInitialized += (s, e) =>
            {
                var helper = new WindowInteropHelper(this);
                _hwnd = helper.Handle;
                int ex = GetWindowLong(_hwnd, GWL_EXSTYLE);
                SetWindowLong(_hwnd, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST);
                HwndSource.FromHwnd(_hwnd).AddHook(WndProc);
            };
        }

        public void SetExpanded(bool expand, bool animate)
        {
            _isExpanded = expand;
            _handleChevron.Text = expand ? "›" : "‹";

            double targetW = expand ? MeasureDrawerWidth() : 0.0;
            double targetOpacity = expand ? 1.0 : 0.0;

            if (!animate)
            {
                _drawerClip.BeginAnimation(FrameworkElement.WidthProperty, null);
                _drawerClip.BeginAnimation(UIElement.OpacityProperty, null);
                _drawerClip.Width = targetW;
                _drawerClip.Opacity = targetOpacity;
                return;
            }

            var ease = new CubicEase { EasingMode = expand ? EasingMode.EaseOut : EasingMode.EaseInOut };
            var widthAnim = new DoubleAnimation
            {
                To = targetW,
                Duration = new Duration(TimeSpan.FromMilliseconds(expand ? 160 : 180)),
                EasingFunction = ease
            };
            var opacityAnim = new DoubleAnimation
            {
                To = targetOpacity,
                Duration = new Duration(TimeSpan.FromMilliseconds(expand ? 140 : 120)),
                EasingFunction = ease
            };
            _drawerClip.BeginAnimation(FrameworkElement.WidthProperty, widthAnim);
            _drawerClip.BeginAnimation(UIElement.OpacityProperty, opacityAnim);
        }

        private double MeasureDrawerWidth()
        {
            _drawerRow.Measure(new Size(double.PositiveInfinity, CanvasHeightDip));
            double w = Math.Ceiling(_drawerRow.DesiredSize.Width);
            if (w < 120) w = 186;
            if (w > CanvasWidthDip - 46) w = CanvasWidthDip - 46;
            return w;
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_MOUSEACTIVATE)
            {
                handled = true;
                return (IntPtr)MA_NOACTIVATE;
            }
            return IntPtr.Zero;
        }

        private Border BuildVectorDot(string iconKind, string tooltip, Action onClick)
        {
            var slot = new Border { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            var b = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(12),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                ToolTip = tooltip,
                Tag = iconKind,
                Child = slot
            };
            b.MouseEnter += (s, e) =>
            {
                b.Background = _useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
                slot.Child = WashiTheme.CreateVectorIcon(iconKind, _useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi, 12);
            };
            b.MouseLeave += (s, e) =>
            {
                b.Background = Brushes.Transparent;
                slot.Child = WashiTheme.CreateVectorIcon(iconKind, _useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary, 12);
            };
            b.MouseLeftButtonDown += (s, e) => { e.Handled = true; onClick(); };
            return b;
        }

        public void UpdateState(FeishuChatSnapshot snap, string chatName, bool isAllowed, bool whitelistOnly, int pendingProposalCount, bool useDark)
        {
            if (snap == null || string.IsNullOrWhiteSpace(chatName) || snap.ChatWidth < 260)
            {
                HideBadge();
                return;
            }

            _currentAllowed = isAllowed;
            _useDark = useDark;
            Visibility pendingVis = pendingProposalCount > 0 ? Visibility.Visible : Visibility.Collapsed;
            _evoDot.Visibility = pendingVis;
            _handleEvoDot.Visibility = pendingVis;

            string shortName = chatName.Length > 14 ? chatName.Substring(0, 14) + "…" : chatName;
            if (!whitelistOnly)
            {
                _toggleLabel.Text = isAllowed ? "预测已开" : "已静音";
                _toggleChip.ToolTip = isAllowed
                    ? ("当前为全局开启模式 · 点击静音「" + shortName + "」")
                    : ("「" + shortName + "」已静音 · 点击恢复预测");
                _handleBtn.ToolTip = isAllowed
                    ? ("LarkPredict · 「" + shortName + "」预测已开（悬停展开）")
                    : ("LarkPredict · 「" + shortName + "」已静音（悬停展开）");
            }
            else if (isAllowed)
            {
                _toggleLabel.Text = "白名单已开";
                _toggleChip.ToolTip = "「" + shortName + "」已在白名单中 · 点击移出白名单";
                _handleBtn.ToolTip = "LarkPredict · 「" + shortName + "」白名单已开（悬停展开）";
            }
            else
            {
                _toggleLabel.Text = "＋ 加白名单";
                _toggleChip.ToolTip = "一键将「" + shortName + "」加入白名单并开启预测";
                _handleBtn.ToolTip = "LarkPredict · 「" + shortName + "」未加白名单（悬停展开）";
            }

            if (!_renderedOnce || _lastRenderedDark != useDark)
            {
                ApplyShellPalette(useDark);
                _lastRenderedDark = useDark;
                _renderedOnce = true;
            }
            ApplyToggleChipVisual(false);

            // If currently expanded and label width changed (e.g., after clicking whitelist toggle), smoothly adjust width
            if (_isExpanded)
            {
                SetExpanded(true, true);
            }

            ShowAndAnchor(snap);
        }

        private void ApplyShellPalette(bool useDark)
        {
            _shell.Background = useDark ? WashiTheme.DarkSurfaceSumi : WashiTheme.SurfaceWashi;
            _shell.BorderBrush = useDark ? WashiTheme.DarkBorderStrong : WashiTheme.InkPrimary;
            _shell.BorderThickness = new Thickness(useDark ? 1.0 : 1.25);
            _shell.Effect = new DropShadowEffect
            {
                BlurRadius = 9,
                ShadowDepth = 2,
                Opacity = useDark ? 0.32 : 0.14,
                Color = Colors.Black
            };
            _divider.Background = useDark ? WashiTheme.DarkBorderRim : WashiTheme.BorderHairline;
            _evoDot.Background = useDark ? WashiTheme.DarkWarning : WashiTheme.Warning;
            _handleEvoDot.Background = useDark ? WashiTheme.DarkWarning : WashiTheme.Warning;
            _handleChevron.Foreground = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary;

            Brush iconBrush = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary;
            ((Border)_triggerBtn.Child).Child = WashiTheme.CreateVectorIcon("bolt", iconBrush, 12);
            _evoIconSlot.Child = WashiTheme.CreateVectorIcon("pulse", iconBrush, 12);
            ((Border)_cfgBtn.Child).Child = WashiTheme.CreateVectorIcon("sliders", iconBrush, 12);
        }

        private void ApplyToggleChipVisual(bool hover)
        {
            if (_useDark)
            {
                if (_currentAllowed)
                {
                    _statusDot.Background = hover ? WashiTheme.Danger : WashiTheme.DarkSuccess;
                    _statusDot.BorderThickness = new Thickness(0);
                    _handleStatusDot.Background = WashiTheme.DarkSuccess;
                    _handleStatusDot.BorderThickness = new Thickness(0);
                    _toggleLabel.Foreground = hover ? WashiTheme.InkPrimary : WashiTheme.DarkInkPrimary;
                    _toggleChip.Background = hover ? WashiTheme.DarkInkPrimary : WashiTheme.DarkSurfacePill;
                    _toggleChip.BorderBrush = hover ? WashiTheme.DarkInkPrimary : WashiTheme.DarkBorderRim;
                }
                else
                {
                    _statusDot.Background = Brushes.Transparent;
                    _statusDot.BorderBrush = hover ? WashiTheme.InkPrimary : WashiTheme.DarkInkMuted;
                    _statusDot.BorderThickness = new Thickness(1.3);
                    _handleStatusDot.Background = Brushes.Transparent;
                    _handleStatusDot.BorderBrush = WashiTheme.DarkInkMuted;
                    _handleStatusDot.BorderThickness = new Thickness(1.3);
                    _toggleLabel.Foreground = hover ? WashiTheme.InkPrimary : WashiTheme.DarkInkSecondary;
                    _toggleChip.Background = hover ? WashiTheme.DarkInkPrimary : Brushes.Transparent;
                    _toggleChip.BorderBrush = hover ? WashiTheme.DarkInkPrimary : WashiTheme.DarkBorderRim;
                }
            }
            else
            {
                if (_currentAllowed)
                {
                    _statusDot.Background = hover ? WashiTheme.Danger : WashiTheme.Success;
                    _statusDot.BorderThickness = new Thickness(0);
                    _handleStatusDot.Background = WashiTheme.Success;
                    _handleStatusDot.BorderThickness = new Thickness(0);
                    _toggleLabel.Foreground = hover ? WashiTheme.SurfaceWashi : WashiTheme.InkPrimary;
                    _toggleChip.Background = hover ? WashiTheme.InkPrimary : WashiTheme.SurfaceSand;
                    _toggleChip.BorderBrush = WashiTheme.InkPrimary;
                }
                else
                {
                    _statusDot.Background = Brushes.Transparent;
                    _statusDot.BorderBrush = hover ? WashiTheme.SurfaceWashi : WashiTheme.InkMuted;
                    _statusDot.BorderThickness = new Thickness(1.3);
                    _handleStatusDot.Background = Brushes.Transparent;
                    _handleStatusDot.BorderBrush = WashiTheme.InkMuted;
                    _handleStatusDot.BorderThickness = new Thickness(1.3);
                    _toggleLabel.Foreground = hover ? WashiTheme.SurfaceWashi : WashiTheme.InkPrimary;
                    _toggleChip.Background = hover ? WashiTheme.InkPrimary : WashiTheme.SurfacePaperPure;
                    _toggleChip.BorderBrush = hover ? WashiTheme.InkPrimary : WashiTheme.InkSecondary;
                }
            }
        }

        private void ShowAndAnchor(FeishuChatSnapshot snap)
        {
            if (!_isShown)
            {
                Left = -20000;
                Top = -20000;
                Visibility = Visibility.Visible;
                if (_hwnd == IntPtr.Zero) Show();
                else ShowWindow(_hwnd, SW_SHOWNOACTIVATE);
                _isShown = true;
            }
            else if (Visibility != Visibility.Visible)
            {
                Visibility = Visibility.Visible;
                if (_hwnd != IntPtr.Zero) ShowWindow(_hwnd, SW_SHOWNOACTIVATE);
            }

            double scaleX = 1.0, scaleY = 1.0;
            var src = PresentationSource.FromVisual(this);
            if (src != null && src.CompositionTarget != null)
            {
                var m = src.CompositionTarget.TransformFromDevice;
                scaleX = m.M11;
                scaleY = m.M22;
            }

            double chatRightDip = (snap.ChatLeft + snap.ChatWidth) * scaleX;
            double chatTopDip = snap.ChatTop * scaleY;

            // Pin the right edge of our fixed-width transparent canvas cleanly near the chat right border
            double targetLeft = chatRightDip - CanvasWidthDip - 8;
            double targetTop = chatTopDip + 33;

            var screen = System.Windows.Forms.Screen.FromPoint(new System.Drawing.Point(snap.ChatLeft + snap.ChatWidth / 2, snap.ChatTop + 40));
            var wa = screen.WorkingArea;
            double minLeft = wa.Left * scaleX + 6;
            double maxLeft = Math.Max(minLeft, wa.Right * scaleX - CanvasWidthDip - 6);
            double minTop = wa.Top * scaleY + 4;
            double maxTop = Math.Max(minTop, wa.Bottom * scaleY - CanvasHeightDip - 6);

            targetLeft = Math.Max(minLeft, Math.Min(targetLeft, maxLeft));
            targetTop = Math.Max(minTop, Math.Min(targetTop, maxTop));

            if (Math.Abs(Left - targetLeft) > 0.8) Left = targetLeft;
            if (Math.Abs(Top - targetTop) > 0.8) Top = targetTop;
        }

        public void HideBadge()
        {
            _collapseTimer.Stop();
            if (_isExpanded) SetExpanded(false, false);
            _isShown = false;
            if (Visibility == Visibility.Visible)
            {
                Hide();
            }
        }
    }
}
