using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace LarkPredictWin
{
    /// <summary>
    /// Washi Bauhaus (和纸墨迹) Design System token library & reusable WPF primitives.
    /// Extracted 1:1 from the Japanese Editorial x Warm Bauhaus reference palette:
    /// #111111, #333333, #777777, #BEB8AD, #E6E1D7, #F6F4EE + Warm Sumi Dark companion (#1C1B18 / #F4F0E6).
    /// </summary>
    public static class WashiTheme
    {
        // --- Core 6-Color Washi Palette ---
        public static readonly Color InkPrimaryColor = Color.FromRgb(0x11, 0x11, 0x11);     // #111111
        public static readonly Color InkSecondaryColor = Color.FromRgb(0x33, 0x33, 0x33);   // #333333
        public static readonly Color InkMutedColor = Color.FromRgb(0x77, 0x77, 0x77);       // #777777
        public static readonly Color BorderTaupeColor = Color.FromRgb(0xBE, 0xB8, 0xAD);    // #BEB8AD
        public static readonly Color SurfaceSandColor = Color.FromRgb(0xE6, 0xE1, 0xD7);    // #E6E1D7
        public static readonly Color SurfaceWashiColor = Color.FromRgb(0xF6, 0xF4, 0xEE);   // #F6F4EE

        // --- Extended Subtle Surfaces & Muted Ink Semantics ---
        public static readonly Color SurfacePaperPureColor = Color.FromRgb(0xFB, 0xF9, 0xF5); // #FBF9F5
        public static readonly Color BorderHairlineColor = Color.FromRgb(0xDD, 0xD7, 0xCB);   // #DDD7CB
        public static readonly Color SuccessColor = Color.FromRgb(0x3F, 0x6A, 0x4F);          // #3F6A4F Moss Ink
        public static readonly Color SuccessBgColor = Color.FromRgb(0xE6, 0xEF, 0xE8);        // #E6EFE8
        public static readonly Color WarningColor = Color.FromRgb(0x9C, 0x6B, 0x21);          // #9C6B21 Ochre Ink
        public static readonly Color WarningBgColor = Color.FromRgb(0xF4, 0xEC, 0xDC);        // #F4ECDC
        public static readonly Color DangerColor = Color.FromRgb(0xA6, 0x3D, 0x32);           // #A63D32 Terracotta Ink
        public static readonly Color DangerBgColor = Color.FromRgb(0xF5, 0xE6, 0xE4);         // #F5E6E4

        // --- Warm Sumi Dark Companion (for Dark-Mode Feishu Floating Overlays) ---
        public static readonly Color DarkSurfaceSumiColor = Color.FromArgb(0xF2, 0x1C, 0x1B, 0x18); // #1C1B18
        public static readonly Color DarkSurfacePillColor = Color.FromRgb(0x27, 0x25, 0x20);        // #272520
        public static readonly Color DarkBorderRimColor = Color.FromRgb(0x4A, 0x46, 0x3E);          // #4A463E
        public static readonly Color DarkBorderStrongColor = Color.FromRgb(0x6C, 0x66, 0x5B);       // #6C665B
        public static readonly Color DarkInkPrimaryColor = Color.FromRgb(0xF4, 0xF0, 0xE6);         // #F4F0E6
        public static readonly Color DarkInkSecondaryColor = Color.FromRgb(0xC4, 0xBE, 0xB3);       // #C4BEB3
        public static readonly Color DarkInkMutedColor = Color.FromRgb(0x8E, 0x88, 0x7D);           // #8E887D
        public static readonly Color DarkSuccessColor = Color.FromRgb(0x78, 0xB8, 0x8E);            // Muted Sage
        public static readonly Color DarkWarningColor = Color.FromRgb(0xDF, 0xAE, 0x5B);            // Warm Ochre
        public static readonly Color DarkDangerColor = Color.FromRgb(0xE0, 0x7A, 0x6F);             // Warm Terracotta Light

        // --- Frozen Brushes ---
        public static readonly SolidColorBrush InkPrimary = Freeze(InkPrimaryColor);
        public static readonly SolidColorBrush InkSecondary = Freeze(InkSecondaryColor);
        public static readonly SolidColorBrush InkMuted = Freeze(InkMutedColor);
        public static readonly SolidColorBrush BorderTaupe = Freeze(BorderTaupeColor);
        public static readonly SolidColorBrush BorderHairline = Freeze(BorderHairlineColor);
        public static readonly SolidColorBrush SurfaceSand = Freeze(SurfaceSandColor);
        public static readonly SolidColorBrush SurfaceWashi = Freeze(SurfaceWashiColor);
        public static readonly SolidColorBrush SurfacePaperPure = Freeze(SurfacePaperPureColor);
        public static readonly SolidColorBrush Success = Freeze(SuccessColor);
        public static readonly SolidColorBrush SuccessBg = Freeze(SuccessBgColor);
        public static readonly SolidColorBrush Warning = Freeze(WarningColor);
        public static readonly SolidColorBrush WarningBg = Freeze(WarningBgColor);
        public static readonly SolidColorBrush Danger = Freeze(DangerColor);
        public static readonly SolidColorBrush DangerBg = Freeze(DangerBgColor);

        public static readonly SolidColorBrush DarkSurfaceSumi = Freeze(DarkSurfaceSumiColor);
        public static readonly SolidColorBrush DarkSurfacePill = Freeze(DarkSurfacePillColor);
        public static readonly SolidColorBrush DarkBorderRim = Freeze(DarkBorderRimColor);
        public static readonly SolidColorBrush DarkBorderStrong = Freeze(DarkBorderStrongColor);
        public static readonly SolidColorBrush DarkInkPrimary = Freeze(DarkInkPrimaryColor);
        public static readonly SolidColorBrush DarkInkSecondary = Freeze(DarkInkSecondaryColor);
        public static readonly SolidColorBrush DarkInkMuted = Freeze(DarkInkMutedColor);
        public static readonly SolidColorBrush DarkSuccess = Freeze(DarkSuccessColor);
        public static readonly SolidColorBrush DarkWarning = Freeze(DarkWarningColor);
        public static readonly SolidColorBrush DarkDanger = Freeze(DarkDangerColor);

        public static readonly FontFamily BodyFont = new FontFamily("Microsoft YaHei UI");
        public static readonly FontFamily LabelFont = new FontFamily("Segoe UI");
        public static readonly FontFamily MonoFont = new FontFamily("Consolas");

        private static SolidColorBrush Freeze(Color c)
        {
            var b = new SolidColorBrush(c);
            b.Freeze();
            return b;
        }

        /// <summary>
        /// Renders a wide-tracked uppercase editorial micro-label (e.g. "W E I G H T", "C O N C E P T").
        /// </summary>
        public static TextBlock CreateMicroLabel(string uppercaseText, Brush foreground = null)
        {
            return new TextBlock
            {
                Text = SpaceOutUppercase(uppercaseText),
                FontFamily = LabelFont,
                FontSize = 10,
                FontWeight = FontWeights.SemiBold,
                Foreground = foreground ?? InkMuted,
                VerticalAlignment = VerticalAlignment.Center
            };
        }

        public static string SpaceOutUppercase(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return "";
            string up = text.Trim().ToUpperInvariant();
            if (up.Length == 0) return "";
            var chars = new char[up.Length * 2 - 1];
            for (int i = 0; i < up.Length; i++)
            {
                chars[i * 2] = up[i];
                if (i * 2 + 1 < chars.Length) chars[i * 2 + 1] = '\u200A'; // hair space for crisp editorial tracking
            }
            return new string(chars);
        }

        /// <summary>
        /// Signature Bauhaus WEIGHT GAUGE capsule progress bar:
        /// 1.25px #111111 crisp rim, #E6E1D7 sandstone track, #111111 (or semantic) solid ink fill.
        /// </summary>
        public static Border CreateCapsuleGauge(double ratio, double width, double height = 10, Brush fillBrush = null)
        {
            double clamped = Math.Max(0.0, Math.Min(1.0, ratio));
            double innerW = Math.Max(0, (width - 2.5) * clamped);

            var grid = new Grid { Width = width - 2.5, Height = height - 2.5, ClipToBounds = true };
            if (innerW > 0.5)
            {
                var fill = new Border
                {
                    Width = innerW,
                    Height = height - 2.5,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Background = fillBrush ?? InkPrimary,
                    CornerRadius = new CornerRadius((height - 2.5) / 2.0, clamped > 0.96 ? (height - 2.5) / 2.0 : 0, clamped > 0.96 ? (height - 2.5) / 2.0 : 0, (height - 2.5) / 2.0)
                };
                grid.Children.Add(fill);
            }

            return new Border
            {
                Width = width,
                Height = height,
                CornerRadius = new CornerRadius(height / 2.0),
                Background = SurfaceSand,
                BorderBrush = InkPrimary,
                BorderThickness = new Thickness(1.25),
                SnapsToDevicePixels = true,
                Child = grid
            };
        }

        public static Border CreateHairlineH(Thickness margin)
        {
            return new Border
            {
                Height = 1,
                Background = BorderHairline,
                Margin = margin,
                SnapsToDevicePixels = true
            };
        }

        public static Border CreateHairlineV(Thickness margin)
        {
            return new Border
            {
                Width = 1,
                Background = BorderHairline,
                Margin = margin,
                SnapsToDevicePixels = true
            };
        }

        /// <summary>
        /// Tactile Primary Ink Button (#111111 solid fill, #F6F4EE paper text, rounded 8px, crisp hover).
        /// </summary>
        public static Button CreatePrimaryInkButton(string text, RoutedEventHandler onClick, Thickness? padding = null)
        {
            var pad = padding ?? new Thickness(16, 7, 16, 7);
            var btn = new Button
            {
                Content = text,
                Padding = pad,
                FontFamily = BodyFont,
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = SurfaceWashi,
                Background = InkPrimary,
                BorderBrush = InkPrimary,
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand,
                Template = BuildRoundedButtonTemplate(8, InkPrimary, InkSecondary, InkPrimary)
            };
            if (onClick != null) btn.Click += onClick;
            return btn;
        }

        /// <summary>
        /// Secondary Paper Outlined Button (#FBF9F5 fill, 1px #333333 rim, #111111 text, hovers to #E6E1D7).
        /// </summary>
        public static Button CreatePaperButton(string text, RoutedEventHandler onClick, Thickness? padding = null, Brush textBrush = null, Brush borderBrush = null)
        {
            var pad = padding ?? new Thickness(13, 6, 13, 6);
            var bBrush = borderBrush ?? InkSecondary;
            var btn = new Button
            {
                Content = text,
                Padding = pad,
                FontFamily = BodyFont,
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = textBrush ?? InkPrimary,
                Background = SurfacePaperPure,
                BorderBrush = bBrush,
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand,
                Template = BuildRoundedButtonTemplate(8, SurfacePaperPure, SurfaceSand, bBrush)
            };
            if (onClick != null) btn.Click += onClick;
            return btn;
        }

        public static Button CreateGhostButton(string text, RoutedEventHandler onClick, Thickness? padding = null)
        {
            var pad = padding ?? new Thickness(12, 6, 12, 6);
            var btn = new Button
            {
                Content = text,
                Padding = pad,
                FontFamily = BodyFont,
                FontSize = 12,
                Foreground = InkMuted,
                Background = Brushes.Transparent,
                BorderBrush = Brushes.Transparent,
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand,
                Template = BuildRoundedButtonTemplate(8, Brushes.Transparent, SurfaceSand, Brushes.Transparent)
            };
            if (onClick != null) btn.Click += onClick;
            return btn;
        }

        private static ControlTemplate BuildRoundedButtonTemplate(double radius, Brush normalBg, Brush hoverBg, Brush borderBrush)
        {
            var tpl = new ControlTemplate(typeof(Button));
            var borderFactory = new FrameworkElementFactory(typeof(Border), "bd");
            borderFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(radius));
            borderFactory.SetValue(Border.BackgroundProperty, normalBg);
            borderFactory.SetValue(Border.BorderBrushProperty, borderBrush);
            borderFactory.SetValue(Border.BorderThicknessProperty, new Thickness(1));
            borderFactory.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
            borderFactory.SetValue(Border.SnapsToDevicePixelsProperty, true);

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            borderFactory.AppendChild(cp);
            tpl.VisualTree = borderFactory;

            var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, hoverBg, "bd"));
            tpl.Triggers.Add(hoverTrigger);

            var disabledTrigger = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
            disabledTrigger.Setters.Add(new Setter(UIElement.OpacityProperty, 0.42, "bd"));
            tpl.Triggers.Add(disabledTrigger);

            return tpl;
        }

        public static void StyleTextInput(Control ctrl)
        {
            ctrl.Background = SurfacePaperPure;
            ctrl.Foreground = InkPrimary;
            ctrl.BorderBrush = BorderTaupe;
            ctrl.BorderThickness = new Thickness(1);
            ctrl.FontFamily = BodyFont;
            ctrl.FontSize = 12;
            ctrl.GotFocus += (s, e) => { ctrl.BorderBrush = InkPrimary; ctrl.BorderThickness = new Thickness(1.25); };
            ctrl.LostFocus += (s, e) => { ctrl.BorderBrush = BorderTaupe; ctrl.BorderThickness = new Thickness(1); };
        }

        /// <summary>
        /// Sharp 1.4px monochrome vector icons (replaces clashing multicolor emojis on overlays & headers).
        /// </summary>
        public static UIElement CreateVectorIcon(string kind, Brush stroke, double size = 12)
        {
            var canvas = new Canvas { Width = 12, Height = 12, SnapsToDevicePixels = true };
            string geom = "";
            switch (kind)
            {
                case "bolt": // manual trigger lightning
                    geom = "M 6.8,1.0 L 2.2,6.6 L 5.6,6.6 L 4.8,11.0 L 9.8,5.2 L 6.3,5.2 Z";
                    break;
                case "pulse": // strategy evolution waveform
                    geom = "M 1.0,6.5 L 3.4,6.5 L 4.8,2.2 L 7.1,10.0 L 8.7,5.2 L 11.0,5.2";
                    break;
                case "sliders": // settings sliders
                    geom = "M 1.5,3.2 L 10.5,3.2 M 1.5,6.0 L 10.5,6.0 M 1.5,8.8 L 10.5,8.8 M 4.2,2.0 L 4.2,4.4 M 7.8,4.8 L 7.8,7.2 M 5.2,7.6 L 5.2,10.0";
                    break;
                case "refresh": // refresh arrow
                    geom = "M 9.8,5.6 A 3.9,3.9 0 1 1 8.6,3.1 M 9.5,1.5 L 9.5,3.8 L 7.2,3.8";
                    break;
                case "close": // clean X
                    geom = "M 2.5,2.5 L 9.5,9.5 M 9.5,2.5 L 2.5,9.5";
                    break;
                case "send": // paper plane immediate-send indicator
                    geom = "M 1.5,6.0 L 10.7,1.5 L 7.4,10.6 L 5.7,7.1 Z M 5.7,7.1 L 10.7,1.5";
                    break;
                case "eye": // visual screenshot indicator
                    geom = "M 1.2,6.0 Q 6.0,1.8 10.8,6.0 Q 6.0,10.2 1.2,6.0 Z M 6.0,4.8 A 1.2,1.2 0 1 0 6.01,4.8";
                    break;
                case "spark": // 4-point bauhaus star
                    geom = "M 6.0,1.2 L 7.2,4.8 L 10.8,6.0 L 7.2,7.2 L 6.0,10.8 L 4.8,7.2 L 1.2,6.0 L 4.8,4.8 Z";
                    break;
            }
            if (geom.Length > 0)
            {
                var path = new Path
                {
                    Data = Geometry.Parse(geom),
                    Stroke = stroke,
                    StrokeThickness = 1.35,
                    StrokeStartLineCap = PenLineCap.Round,
                    StrokeEndLineCap = PenLineCap.Round,
                    StrokeLineJoin = PenLineJoin.Round,
                    Fill = (kind == "spark") ? stroke : Brushes.Transparent
                };
                canvas.Children.Add(path);
            }
            return new Viewbox
            {
                Width = size,
                Height = size,
                Stretch = Stretch.Uniform,
                Child = canvas
            };
        }
    }
}
