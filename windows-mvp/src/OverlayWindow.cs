using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;

namespace LarkPredictWin
{
    /// <summary>
    /// Washi Bauhaus (和纸墨迹) floating prediction pill bar:
    /// - Strictly non-activating (WS_EX_NOACTIVATE + WM_MOUSEACTIVATE=MA_NOACTIVATE).
    /// - Scheme B adaptive: Warm Washi Paper (#F6F4EE / #111111) over light Feishu,
    ///   Warm Sumi Dark (#1C1B18 / #F4F0E6) over dark Feishu, with crisp tactile ink-inversion on hover.
    /// - Monochrome vector glyphs & tabular Consolas shortcut keycaps; zero neon blue glare.
    /// </summary>
    public sealed class OverlayWindow : Window
    {
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_TOPMOST = 0x00000008;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WM_MOUSEACTIVATE = 0x0021;
        private const int MA_NOACTIVATE = 3;
        private const int SW_SHOWNOACTIVATE = 4;

        [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);

        public event Action<int, bool> OnSelectSuggestion;
        public event Action<ReactionSuggestion> OnSelectReaction;
        public event Action OnUndoReaction;
        public event Action<string> OnAcceptContinuation;
        public event Action OnRefreshClicked;
        public event Action OnDismissClicked;
        public event Action OnOpenSetupClicked;

        private readonly StackPanel _rootRow;
        private IntPtr _hwnd = IntPtr.Zero;
        private bool _isShown;

        public IntPtr Handle { get { return _hwnd; } }
        public bool IsBarVisible { get { return _isShown && Visibility == Visibility.Visible; } }

        public OverlayWindow()
        {
            Title = "LarkPredictOverlay";
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            Topmost = true;
            ShowInTaskbar = false;
            ShowActivated = false;
            Focusable = false;
            SizeToContent = SizeToContent.WidthAndHeight;
            ResizeMode = ResizeMode.NoResize;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;

            _rootRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(6)
            };
            Content = _rootRow;

            SourceInitialized += (s, e) =>
            {
                var helper = new WindowInteropHelper(this);
                _hwnd = helper.Handle;
                int ex = GetWindowLong(_hwnd, GWL_EXSTYLE);
                SetWindowLong(_hwnd, GWL_EXSTYLE, ex | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST);
                HwndSource.FromHwnd(_hwnd).AddHook(WndProc);
            };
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

        public void ShowLoading(string modelLabel, FeishuChatSnapshot snap, bool useDark)
        {
            _rootRow.Children.Clear();
            _rootRow.Children.Add(BuildThinkingShell(modelLabel, useDark));
            _rootRow.Children.Add(CreateUtilityCluster(false, useDark));
            ShowAtSnapshot(snap);
        }

        private static Border BuildThinkingShell(string modelLabel, bool useDark)
        {
            var shell = CreateShell(useDark);
            var inner = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };

            // Bauhaus 3-dot ink progress indicator (filled, half, hollow)
            var dots = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
            Brush primaryInk = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush rimInk = useDark ? WashiTheme.DarkBorderStrong : WashiTheme.InkSecondary;
            dots.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = primaryInk, Margin = new Thickness(0, 0, 3, 0) });
            dots.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = primaryInk, Opacity = 0.55, Margin = new Thickness(0, 0, 3, 0) });
            dots.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), BorderBrush = rimInk, BorderThickness = new Thickness(1.2), Background = Brushes.Transparent });
            inner.Children.Add(dots);

            inner.Children.Add(WashiTheme.CreateMicroLabel("THINKING", useDark ? WashiTheme.DarkInkMuted : WashiTheme.InkMuted));
            inner.Children.Add(new TextBlock
            {
                Text = " · " + (string.IsNullOrEmpty(modelLabel) ? "AI" : modelLabel),
                Foreground = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(4, 0, 2, 0)
            });

            shell.Child = inner;
            return shell;
        }

        /// <summary>
        /// Decoupled dual-track renderer: renders whichever track (emoji droplets / text pills)
        /// arrives first without blocking. Reserves a fixed 96 DIP left slot while reactions are
        /// still loading alongside ready text so text pills never shift horizontally.
        /// </summary>
        public void ShowDualTrack(DualTrackOverlayState state, string modelLabel, FeishuChatSnapshot snap, bool useDark, bool sendsOnClick)
        {
            _rootRow.Children.Clear();
            if (state == null || !state.ShouldBeVisible)
            {
                HideBar();
                return;
            }

            bool hasTextOrLoading = state.HasText || state.IsTextLoading;

            // Left track: Emoji reaction droplets OR fixed-width loading reservation slot
            if (state.HasReactions)
            {
                var rxShell = BuildReactionShell(state.Reactions, useDark);
                if (hasTextOrLoading) rxShell.Margin = new Thickness(0, 0, 6, 0);
                _rootRow.Children.Add(rxShell);
            }
            else if (state.IsReactionLoading && (state.HasText || !state.IsTextLoading))
            {
                var rxPlaceholder = BuildReactionLoadingPlaceholder(useDark);
                if (hasTextOrLoading) rxPlaceholder.Margin = new Thickness(0, 0, 6, 0);
                _rootRow.Children.Add(rxPlaceholder);
            }

            // Middle track: Text reply pills OR compact Thinking shell
            if (state.HasText)
            {
                _rootRow.Children.Add(BuildSuggestionsShell(state.Suggestions, state.UsedVisual, state.IsMock, useDark, sendsOnClick));
            }
            else if (state.IsTextLoading)
            {
                _rootRow.Children.Add(BuildThinkingShell(modelLabel, useDark));
            }

            _rootRow.Children.Add(CreateUtilityCluster(state.HasText || state.HasReactions, useDark));
            ShowAtSnapshot(snap);
        }

        /// <summary>
        /// Renders Tab inline typing continuation pill (paste-only, never auto-sends).
        /// </summary>
        public void ShowContinuation(string suffix, FeishuChatSnapshot snap, bool useDark)
        {
            _rootRow.Children.Clear();
            if (string.IsNullOrWhiteSpace(suffix))
            {
                HideBar();
                return;
            }

            var shell = CreateShell(useDark);
            shell.Padding = new Thickness(5, 3, 6, 3);

            Brush pillBg = useDark ? WashiTheme.DarkSurfacePill : WashiTheme.SurfacePaperPure;
            Brush pillBorder = useDark ? WashiTheme.DarkBorderRim : WashiTheme.InkSecondary;
            Brush textFg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush labelFg = useDark ? WashiTheme.DarkInkMuted : WashiTheme.InkMuted;
            Brush keyBg = useDark ? WashiTheme.DarkSurfaceSumi : WashiTheme.SurfaceSand;
            Brush keyFg = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary;
            Brush hoverBg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush hoverText = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi;

            var keyText = new TextBlock
            {
                Text = "Tab",
                Foreground = keyFg,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 10,
                FontWeight = FontWeights.SemiBold
            };
            var keyBadge = new Border
            {
                CornerRadius = new CornerRadius(4),
                Background = keyBg,
                Padding = new Thickness(5, 1, 5, 1),
                Margin = new Thickness(0, 0, 7, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = keyText
            };
            var tagText = new TextBlock
            {
                Text = "续写",
                Foreground = labelFg,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            var suffixText = new TextBlock
            {
                Text = suffix,
                Foreground = textFg,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12.5,
                MaxWidth = 300,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center
            };

            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(keyBadge);
            row.Children.Add(tagText);
            row.Children.Add(suffixText);

            var pill = new Border
            {
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(6, 1, 10, 1),
                Background = pillBg,
                BorderBrush = pillBorder,
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand,
                ToolTip = "按 Tab 或点击补全到输入框（不会自动发送）",
                Child = row
            };
            pill.MouseEnter += (s, e) =>
            {
                pill.Background = hoverBg;
                pill.BorderBrush = hoverBg;
                suffixText.Foreground = hoverText;
                tagText.Foreground = useDark ? WashiTheme.InkMuted : WashiTheme.BorderTaupe;
            };
            pill.MouseLeave += (s, e) =>
            {
                pill.Background = pillBg;
                pill.BorderBrush = pillBorder;
                suffixText.Foreground = textFg;
                tagText.Foreground = labelFg;
            };
            pill.MouseLeftButtonDown += (s, e) =>
            {
                e.Handled = true;
                var h = OnAcceptContinuation;
                if (h != null) h(suffix);
            };

            shell.Child = pill;
            _rootRow.Children.Add(shell);
            _rootRow.Children.Add(CreateUtilityCluster(false, useDark));
            ShowAtSnapshot(snap);
        }

        /// <summary>
        /// Shows reaction sending / applied (+ 3s undo) / failed transient feedback bar.
        /// </summary>
        public void ShowReactionFeedback(string stateKind, string glyph, string message, FeishuChatSnapshot snap, bool useDark)
        {
            _rootRow.Children.Clear();
            var shell = CreateShell(useDark);
            var inner = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };

            Brush dotColor = string.Equals(stateKind, "applied", StringComparison.OrdinalIgnoreCase)
                ? (useDark ? WashiTheme.DarkSuccess : WashiTheme.Success)
                : (string.Equals(stateKind, "failed", StringComparison.OrdinalIgnoreCase)
                    ? (useDark ? WashiTheme.DarkDanger : WashiTheme.Danger)
                    : (useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary));

            inner.Children.Add(new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                Background = dotColor,
                Margin = new Thickness(2, 0, 7, 0),
                VerticalAlignment = VerticalAlignment.Center
            });

            if (!string.IsNullOrEmpty(glyph))
            {
                inner.Children.Add(new TextBlock
                {
                    Text = glyph,
                    FontFamily = new FontFamily("Segoe UI Emoji, Microsoft YaHei UI"),
                    FontSize = 13,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 6, 0)
                });
            }

            inner.Children.Add(new TextBlock
            {
                Text = message ?? "",
                Foreground = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 4, 0)
            });

            if (string.Equals(stateKind, "applied", StringComparison.OrdinalIgnoreCase))
            {
                var undoChip = CreateInvertedChip("撤销", useDark, () =>
                {
                    var h = OnUndoReaction;
                    if (h != null) h();
                });
                undoChip.Margin = new Thickness(6, 0, 2, 0);
                inner.Children.Add(undoChip);
            }

            shell.Child = inner;
            _rootRow.Children.Add(shell);
            _rootRow.Children.Add(CreateUtilityCluster(false, useDark));
            ShowAtSnapshot(snap);
        }

        private Border BuildReactionShell(List<ReactionSuggestion> reactions, bool useDark)
        {
            var shell = CreateShell(useDark);
            shell.Padding = new Thickness(4, 3, 5, 3);

            Brush pillBg = useDark ? WashiTheme.DarkSurfacePill : WashiTheme.SurfacePaperPure;
            Brush pillBorder = useDark ? WashiTheme.DarkBorderRim : WashiTheme.InkSecondary;
            Brush textFg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush hoverBg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush hoverText = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi;

            var panel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            for (int i = 0; i < reactions.Count && i < 3; i++)
            {
                var rx = reactions[i];
                var glyphText = new TextBlock
                {
                    Text = rx.DisplayGlyph ?? "👍",
                    FontFamily = new FontFamily("Segoe UI Emoji, Microsoft YaHei UI"),
                    FontSize = 12.5,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 4, 0)
                };
                var lblText = new TextBlock
                {
                    Text = rx.Label ?? "",
                    Foreground = textFg,
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    VerticalAlignment = VerticalAlignment.Center
                };
                var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                row.Children.Add(glyphText);
                if (!string.IsNullOrEmpty(rx.Label)) row.Children.Add(lblText);

                var droplet = new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(7, 1, 8, 1),
                    Margin = new Thickness(i == 0 ? 0 : 4, 0, 0, 0),
                    Background = pillBg,
                    BorderBrush = pillBorder,
                    BorderThickness = new Thickness(1),
                    Cursor = Cursors.Hand,
                    Focusable = false,
                    SnapsToDevicePixels = true,
                    ToolTip = "点击一键表态：" + rx.DisplayGlyph + " " + rx.Label + "（3秒内可撤销）",
                    Child = row
                };
                droplet.MouseEnter += (s, e) =>
                {
                    droplet.Background = hoverBg;
                    droplet.BorderBrush = hoverBg;
                    lblText.Foreground = hoverText;
                };
                droplet.MouseLeave += (s, e) =>
                {
                    droplet.Background = pillBg;
                    droplet.BorderBrush = pillBorder;
                    lblText.Foreground = textFg;
                };
                droplet.MouseLeftButtonDown += (s, e) =>
                {
                    e.Handled = true;
                    var h = OnSelectReaction;
                    if (h != null) h(rx);
                };
                panel.Children.Add(droplet);
            }

            shell.Child = panel;
            return shell;
        }

        private static Border BuildReactionLoadingPlaceholder(bool useDark)
        {
            var shell = CreateShell(useDark);
            shell.Width = 96;
            shell.Padding = new Thickness(8, 3, 8, 3);
            var row = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            Brush muted = useDark ? WashiTheme.DarkInkMuted : WashiTheme.InkMuted;
            row.Children.Add(new Border
            {
                Width = 5,
                Height = 5,
                CornerRadius = new CornerRadius(2.5),
                Background = muted,
                Opacity = 0.7,
                Margin = new Thickness(0, 0, 5, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            row.Children.Add(new TextBlock
            {
                Text = "匹配表情…",
                Foreground = muted,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center
            });
            shell.Child = row;
            return shell;
        }

        public void ShowNotice(string text, bool offerSetup, FeishuChatSnapshot snap, bool useDark)
        {
            _rootRow.Children.Clear();
            var shell = CreateShell(useDark);
            var inner = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            inner.Children.Add(new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                Background = useDark ? WashiTheme.DarkWarning : WashiTheme.Warning,
                Margin = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            inner.Children.Add(new TextBlock
            {
                Text = text,
                Foreground = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary,
                FontFamily = WashiTheme.BodyFont,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center
            });
            if (offerSetup)
            {
                var btn = CreateInvertedChip("配置 API Key", useDark, () =>
                {
                    var h = OnOpenSetupClicked;
                    if (h != null) h();
                });
                btn.Margin = new Thickness(10, 0, 0, 0);
                inner.Children.Add(btn);
            }
            shell.Child = inner;
            _rootRow.Children.Add(shell);
            _rootRow.Children.Add(CreateUtilityCluster(false, useDark));

            ShowAtSnapshot(snap);
        }

        public void ShowSuggestions(List<ReplySuggestion> suggestions, bool usedVisual, bool isMock, FeishuChatSnapshot snap, bool useDark, bool sendsOnClick)
        {
            var st = new DualTrackOverlayState
            {
                TextStatus = (suggestions != null && suggestions.Count > 0) ? TextTrackStatus.Ready : TextTrackStatus.Idle,
                Suggestions = suggestions ?? new List<ReplySuggestion>(),
                UsedVisual = usedVisual,
                IsMock = isMock,
                ReactionStatus = ReactionTrackStatus.Disabled
            };
            ShowDualTrack(st, "", snap, useDark, sendsOnClick);
        }

        private Border BuildSuggestionsShell(List<ReplySuggestion> suggestions, bool usedVisual, bool isMock, bool useDark, bool sendsOnClick)
        {
            var mainShell = CreateShell(useDark);
            mainShell.Padding = new Thickness(5, 4, 6, 4);

            Brush pillBg = useDark ? WashiTheme.DarkSurfacePill : WashiTheme.SurfacePaperPure;
            Brush pillBorder = useDark ? WashiTheme.DarkBorderRim : WashiTheme.InkSecondary;
            Brush textFg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush labelFg = useDark ? WashiTheme.DarkInkMuted : WashiTheme.InkMuted;
            Brush keyBg = useDark ? WashiTheme.DarkSurfaceSumi : WashiTheme.SurfaceSand;
            Brush keyFg = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary;
            Brush dividerBrush = useDark ? WashiTheme.DarkBorderRim : WashiTheme.BorderTaupe;

            // Tactile Ink Inversion hover colors
            Brush hoverBg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush hoverText = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi;
            Brush hoverLabel = useDark ? WashiTheme.InkMuted : WashiTheme.BorderTaupe;
            Brush hoverKeyBg = useDark ? WashiTheme.SurfaceSand : WashiTheme.InkSecondary;
            Brush hoverKeyFg = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi;

            var listPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (sendsOnClick)
            {
                var sendWrap = new Border
                {
                    Margin = new Thickness(2, 0, 6, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = "点击即直接发送（按住 Shift 只填入）",
                    Child = WashiTheme.CreateVectorIcon("send", labelFg, 12)
                };
                listPanel.Children.Add(sendWrap);
            }
            for (int i = 0; i < suggestions.Count && i < 3; i++)
            {
                int idx = i;
                var sug = suggestions[i];

                var keyText = new TextBlock
                {
                    Text = "A" + (idx + 1),
                    Foreground = keyFg,
                    FontFamily = WashiTheme.MonoFont,
                    FontSize = 10,
                    FontWeight = FontWeights.SemiBold,
                    ToolTip = "快捷键 Alt+" + (idx + 1)
                };
                var keyBadge = new Border
                {
                    CornerRadius = new CornerRadius(4),
                    Background = keyBg,
                    Padding = new Thickness(4, 1, 4, 1),
                    Margin = new Thickness(0, 0, 7, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = keyText
                };

                var labelText = new TextBlock
                {
                    Text = sug.Label ?? "",
                    Foreground = labelFg,
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 11,
                    FontWeight = FontWeights.Medium,
                    VerticalAlignment = VerticalAlignment.Center
                };
                var vSep = new Border
                {
                    Width = 1,
                    Height = 10,
                    Background = dividerBrush,
                    Margin = new Thickness(5, 0, 6, 0),
                    VerticalAlignment = VerticalAlignment.Center
                };
                var replyText = new TextBlock
                {
                    Text = sug.Text,
                    Foreground = textFg,
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 12.5,
                    MaxWidth = 232,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = "Alt+" + (idx + 1) + (sendsOnClick ? " 发送：" : " 填入：") + sug.Text
                };

                var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                row.Children.Add(keyBadge);
                if (!string.IsNullOrEmpty(sug.Label))
                {
                    row.Children.Add(labelText);
                    row.Children.Add(vSep);
                }
                row.Children.Add(replyText);

                var itemBorder = new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(6, 0.5, 9, 0.5),
                    Margin = new Thickness(i == 0 ? 0 : 5, 0, 0, 0),
                    Background = pillBg,
                    BorderBrush = pillBorder,
                    BorderThickness = new Thickness(1),
                    Cursor = Cursors.Hand,
                    Focusable = false,
                    SnapsToDevicePixels = true,
                    Child = row
                };

                itemBorder.MouseEnter += (s, e) =>
                {
                    itemBorder.Background = hoverBg;
                    itemBorder.BorderBrush = hoverBg;
                    replyText.Foreground = hoverText;
                    labelText.Foreground = hoverLabel;
                    keyBadge.Background = hoverKeyBg;
                    keyText.Foreground = hoverKeyFg;
                    vSep.Background = hoverLabel;
                };
                itemBorder.MouseLeave += (s, e) =>
                {
                    itemBorder.Background = pillBg;
                    itemBorder.BorderBrush = pillBorder;
                    replyText.Foreground = textFg;
                    labelText.Foreground = labelFg;
                    keyBadge.Background = keyBg;
                    keyText.Foreground = keyFg;
                    vSep.Background = dividerBrush;
                };
                itemBorder.MouseLeftButtonDown += (s, e) =>
                {
                    e.Handled = true;
                    var h = OnSelectSuggestion;
                    if (h != null) h(idx, (GetAsyncKeyState(0x10) & 0x8000) != 0);
                };

                listPanel.Children.Add(itemBorder);
            }

            if (isMock)
            {
                var mockTag = new Border
                {
                    CornerRadius = new CornerRadius(4),
                    BorderBrush = dividerBrush,
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(4, 1, 4, 1),
                    Margin = new Thickness(6, 0, 2, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = "演示模式（未消耗 Token）",
                    Child = new TextBlock
                    {
                        Text = "MOCK",
                        FontFamily = WashiTheme.MonoFont,
                        FontSize = 9.5,
                        Foreground = labelFg
                    }
                };
                listPanel.Children.Add(mockTag);
            }
            else if (usedVisual)
            {
                var eyeWrap = new Border
                {
                    Margin = new Thickness(6, 0, 2, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = "已附带聊天区截图辅助理解",
                    Child = WashiTheme.CreateVectorIcon("eye", labelFg, 12)
                };
                listPanel.Children.Add(eyeWrap);
            }

            mainShell.Child = listPanel;
            return mainShell;
        }

        private static Border CreateShell(bool useDark)
        {
            return new Border
            {
                CornerRadius = new CornerRadius(19),
                Padding = new Thickness(6, 1.5, 6, 1.5),
                Background = useDark ? WashiTheme.DarkSurfaceSumi : WashiTheme.SurfaceWashi,
                BorderBrush = useDark ? WashiTheme.DarkBorderStrong : WashiTheme.InkPrimary,
                BorderThickness = new Thickness(useDark ? 1.0 : 1.25),
                SnapsToDevicePixels = true,
                Effect = new DropShadowEffect
                {
                    BlurRadius = 5,
                    ShadowDepth = 1,
                    Opacity = useDark ? 0.36 : 0.16,
                    Color = Colors.Black
                }
            };
        }

        private Border CreateUtilityCluster(bool showRefresh, bool useDark)
        {
            var container = CreateShell(useDark);
            container.Margin = new Thickness(6, 0, 0, 0);
            container.Padding = new Thickness(1, 1, 1, 1);

            var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (showRefresh)
            {
                row.Children.Add(CreateIconDot("refresh", "重新生成", useDark, () =>
                {
                    var h = OnRefreshClicked;
                    if (h != null) h();
                }));
            }
            var closeDot = CreateIconDot("close", "隐藏 (Esc)", useDark, () =>
            {
                var h = OnDismissClicked;
                if (h != null) h();
            });
            if (showRefresh) closeDot.Margin = new Thickness(3, 0, 0, 0);
            row.Children.Add(closeDot);

            container.Child = row;
            return container;
        }

        private static Border CreateIconDot(string iconKind, string tooltip, bool useDark, Action onClick)
        {
            Brush normalFg = useDark ? WashiTheme.DarkInkSecondary : WashiTheme.InkSecondary;
            Brush hoverBg = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary;
            Brush hoverFg = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi;

            var b = new Border
            {
                Width = 20,
                Height = 20,
                CornerRadius = new CornerRadius(10),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand,
                ToolTip = tooltip,
                Child = new Border
                {
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = WashiTheme.CreateVectorIcon(iconKind, normalFg, 12)
                }
            };
            b.MouseEnter += (s, e) =>
            {
                b.Background = hoverBg;
                b.Child = new Border { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Child = WashiTheme.CreateVectorIcon(iconKind, hoverFg, 12) };
            };
            b.MouseLeave += (s, e) =>
            {
                b.Background = Brushes.Transparent;
                b.Child = new Border { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Child = WashiTheme.CreateVectorIcon(iconKind, normalFg, 12) };
            };
            b.MouseLeftButtonDown += (s, e) => { e.Handled = true; onClick(); };
            return b;
        }

        private static Border CreateInvertedChip(string text, bool useDark, Action onClick)
        {
            var b = new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(9, 1.5, 9, 1.5),
                Background = useDark ? WashiTheme.DarkInkPrimary : WashiTheme.InkPrimary,
                Cursor = Cursors.Hand,
                Child = new TextBlock
                {
                    Text = text,
                    Foreground = useDark ? WashiTheme.InkPrimary : WashiTheme.SurfaceWashi,
                    FontFamily = WashiTheme.BodyFont,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold
                }
            };
            b.MouseLeftButtonDown += (s, e) => { e.Handled = true; onClick(); };
            return b;
        }

        public void UpdateAnchor(FeishuChatSnapshot snap)
        {
            if (!_isShown || snap == null) return;
            PositionAboveInput(snap);
        }

        private void ShowAtSnapshot(FeishuChatSnapshot snap)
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

            UpdateLayout();
            PositionAboveInput(snap);
        }

        private void PositionAboveInput(FeishuChatSnapshot snap)
        {
            if (snap == null) return;

            double scaleX = 1.0, scaleY = 1.0;
            var src = PresentationSource.FromVisual(this);
            if (src != null && src.CompositionTarget != null)
            {
                var m = src.CompositionTarget.TransformFromDevice;
                scaleX = m.M11;
                scaleY = m.M22;
            }

            double anchorLeftDip = snap.InputLeft * scaleX;
            double anchorTopDip = snap.InputTop * scaleY;
            double barW = ActualWidth > 10 ? ActualWidth : DesiredSize.Width;
            double barH = ActualHeight > 10 ? ActualHeight : DesiredSize.Height;
            if (barW < 60) barW = 360;
            if (barH < 24) barH = 38;

            double targetLeft = anchorLeftDip - 4;
            double targetTop = anchorTopDip - barH + 4;

            var screen = System.Windows.Forms.Screen.FromPoint(new System.Drawing.Point(snap.InputLeft + 20, snap.InputTop));
            var wa = screen.WorkingArea;
            double minLeft = wa.Left * scaleX + 6;
            double maxLeft = Math.Max(minLeft, wa.Right * scaleX - barW - 6);
            double minTop = wa.Top * scaleY + 6;
            double maxTop = Math.Max(minTop, wa.Bottom * scaleY - barH - 6);

            targetLeft = Math.Max(minLeft, Math.Min(targetLeft, maxLeft));
            targetTop = Math.Max(minTop, Math.Min(targetTop, maxTop));

            if (Math.Abs(Left - targetLeft) > 0.8) Left = targetLeft;
            if (Math.Abs(Top - targetTop) > 0.8) Top = targetTop;

            string posKey = string.Format("{0}|{1}|{2:0}|{3:0}", snap.InputTop, snap.InputHeight, barW, barH);
            if (posKey != _lastPosLogKey)
            {
                _lastPosLogKey = posKey;
                AppLog.Info(string.Format("Overlay pos inputTop={0} inputH={1} inputL={2} barW={3:0} barH={4:0} targetTop={5:0} targetLeft={6:0} scaleY={7:0.##}",
                    snap.InputTop, snap.InputHeight, snap.InputLeft, barW, barH, targetTop, targetLeft, scaleY));
            }
        }
        private string _lastPosLogKey;

        public void HideBar()
        {
            _isShown = false;
            if (Visibility == Visibility.Visible)
            {
                Hide();
            }
        }
    }
}
