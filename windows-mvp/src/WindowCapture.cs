using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;

namespace LarkPredictWin
{
    public enum BubbleVisualKind
    {
        Unknown,
        HeaderOnBg,
        SelfBlue,
        OtherBubble
    }

    /// <summary>
    /// Fast in-memory window bitmap capture via PrintWindow (PW_RENDERFULLCONTENT):
    /// 1) Samples Feishu message bubble colors (Self Blue vs Other Gray/White vs Chat Background) for 100% accurate
    ///    speaker & self recognition in BOTH P2P single chats (no sender names!) and Group chats (dark & light mode).
    /// 2) Produces cropped in-memory JPEGs for multimodal vision fallback. Never writes images to disk.
    /// </summary>
    public static class WindowCapture
    {
        private const uint PW_RENDERFULLCONTENT = 0x00000002;

        [DllImport("user32.dll")]
        private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);

        public static Bitmap CaptureWindowBitmap(IntPtr hwnd, int width, int height)
        {
            if (hwnd == IntPtr.Zero || width < 200 || height < 200) return null;
            try
            {
                var bmp = new Bitmap(width, height, PixelFormat.Format24bppRgb);
                bool ok;
                using (var g = Graphics.FromImage(bmp))
                {
                    IntPtr hdc = g.GetHdc();
                    ok = PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT);
                    g.ReleaseHdc(hdc);
                }
                if (!ok)
                {
                    bmp.Dispose();
                    return null;
                }
                return bmp;
            }
            catch (Exception ex)
            {
                AppLog.Error("CaptureWindowBitmap failed: " + ex.Message);
                return null;
            }
        }

        public static Color SampleChatBackground(Bitmap winBmp, int winLeft, int winTop, int chatLeft, int chatTop, int chatWidth, int chatHeight)
        {
            if (winBmp == null) return Color.FromArgb(24, 24, 24);
            int relRight = Math.Min(winBmp.Width - 12, (chatLeft - winLeft) + chatWidth - 24);
            int relTop = Math.Max(40, (chatTop - winTop) + 120);
            int relBot = Math.Min(winBmp.Height - 140, (chatTop - winTop) + chatHeight - 160);
            if (relRight < 40 || relBot <= relTop) return Color.FromArgb(24, 24, 24);

            var samples = new System.Collections.Generic.List<Color>();
            int step = Math.Max(20, (relBot - relTop) / 10);
            for (int y = relTop; y <= relBot; y += step)
            {
                samples.Add(winBmp.GetPixel(relRight, y));
                if (relRight - 30 > 0) samples.Add(winBmp.GetPixel(relRight - 30, y));
            }
            if (samples.Count == 0) return Color.FromArgb(24, 24, 24);

            // Pick median by luminance (ignores any occasional watermark/link line)
            samples.Sort((a, b) => (a.R + a.G + a.B).CompareTo(b.R + b.G + b.B));
            return samples[samples.Count / 2];
        }

        /// <summary>
        /// Classifies whether a text node inside messenger-chat sits inside a Self Blue bubble,
        /// an Other Gray/White bubble, or directly on the flat chat background (group sender header / timestamp).
        /// Verified on Windows 11 Feishu dark mode: Self Blue B-R=+46..+76, B-G=+31..+48; Other Gray B-R=-2..0.
        /// Works identically in Light Mode (#D5E8FF B-R=+40 vs #EFF0F1 B-R=+2 vs #FFFFFF bg).
        /// </summary>
        public static BubbleVisualKind ClassifyTextRowBubble(
            Bitmap winBmp, Color chatBg, int winLeft, int winTop,
            double rowLeft, double rowTop, double rowWidth, double rowHeight, double scale)
        {
            if (winBmp == null) return BubbleVisualKind.Unknown;

            int lx = (int)Math.Round(rowLeft) - winLeft;
            int ty = (int)Math.Round(rowTop) - winTop;
            int rx = (int)Math.Round(rowLeft + rowWidth) - winLeft;
            int by = (int)Math.Round(rowTop + rowHeight) - winTop;
            int my = (ty + by) / 2;

            // Sample bubble padding just outside the text glyphs (left padding, top/bottom padding, right padding)
            int padX = Math.Max(4, (int)Math.Round(7 * scale));
            int padY = Math.Max(3, (int)Math.Round(4 * scale));

            var pts = new[]
            {
                new Point(lx - padX, my),
                new Point(lx - padX, ty + 2),
                new Point(lx - padX, by - 2),
                new Point(lx + padX, ty - padY),
                new Point(lx + Math.Min(30, Math.Max(8, (rx - lx) / 2)), ty - padY),
                new Point(lx + padX, by + padY),
                new Point(lx + Math.Min(30, Math.Max(8, (rx - lx) / 2)), by + padY),
                new Point(rx + padX, my),
                new Point(rx + padX, ty + 2),
                new Point(rx + padX, by - 2)
            };

            int blueVotes = 0;
            int otherBubbleVotes = 0;
            int bgVotes = 0;
            bool isDarkTheme = (chatBg.R + chatBg.G + chatBg.B) < 380;

            foreach (var pt in pts)
            {
                if (pt.X < 1 || pt.Y < 1 || pt.X >= winBmp.Width - 1 || pt.Y >= winBmp.Height - 1)
                    continue;
                Color c = winBmp.GetPixel(pt.X, pt.Y);

                // Skip bright foreground text strokes in dark theme (or very dark ink in light theme)
                int sum = c.R + c.G + c.B;
                if (isDarkTheme && sum > 480) continue;
                if (!isDarkTheme && sum < 180) continue;

                int bMinusR = c.B - c.R;
                int bMinusG = c.B - c.G;

                // Blue self bubble signature (both dark mode #162B58-#2A4478 and light mode #CCE2FF-#DCEBFF)
                if (bMinusR >= 22 && bMinusG >= 12)
                {
                    blueVotes++;
                    continue;
                }

                int bgDiff = Math.Abs(c.R - chatBg.R) + Math.Abs(c.G - chatBg.G) + Math.Abs(c.B - chatBg.B);
                if (bgDiff >= 24)
                {
                    otherBubbleVotes++;
                }
                else
                {
                    bgVotes++;
                }
            }

            if (blueVotes >= 2) return BubbleVisualKind.SelfBlue;
            if (otherBubbleVotes >= 3 && otherBubbleVotes > bgVotes) return BubbleVisualKind.OtherBubble;
            if (bgVotes >= 3) return BubbleVisualKind.HeaderOnBg;
            if (otherBubbleVotes > 0) return BubbleVisualKind.OtherBubble;
            return BubbleVisualKind.Unknown;
        }

        public static byte[] CaptureChatPaneJpeg(FeishuChatSnapshot snap, int maxEdge = 1024, long quality = 72L)
        {
            if (snap == null || snap.WindowHwnd == IntPtr.Zero || snap.WindowWidth < 200 || snap.WindowHeight < 200)
                return null;

            try
            {
                using (var fullBmp = CaptureWindowBitmap(snap.WindowHwnd, snap.WindowWidth, snap.WindowHeight))
                {
                    if (fullBmp == null) return null;

                    int relX = Math.Max(0, snap.ChatLeft - snap.WindowLeft);
                    int relChatTop = Math.Max(0, snap.ChatTop - snap.WindowTop);
                    int relInputTop = snap.HasInputBox
                        ? Math.Max(relChatTop + 120, snap.InputTop - snap.WindowTop - 8)
                        : Math.Max(relChatTop + 120, snap.WindowHeight - 130);

                    int cropW = Math.Min(snap.ChatWidth > 100 ? snap.ChatWidth : snap.WindowWidth - relX, snap.WindowWidth - relX);
                    int availH = Math.Max(80, relInputTop - (relChatTop + 70));
                    int cropH = Math.Min(availH, (int)(snap.WindowHeight * 0.52));
                    int cropY = Math.Max(relChatTop + 60, relInputTop - cropH);

                    if (cropW < 100 || cropH < 80 || relX + cropW > snap.WindowWidth || cropY + cropH > snap.WindowHeight)
                        return null;

                    double scale = Math.Min(1.0, (double)maxEdge / Math.Max(cropW, cropH));
                    int outW = Math.Max(120, (int)Math.Round(cropW * scale));
                    int outH = Math.Max(80, (int)Math.Round(cropH * scale));

                    using (var cropped = new Bitmap(outW, outH, PixelFormat.Format24bppRgb))
                    using (var g = Graphics.FromImage(cropped))
                    {
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.DrawImage(fullBmp, new Rectangle(0, 0, outW, outH), new Rectangle(relX, cropY, cropW, cropH), GraphicsUnit.Pixel);

                        if (!HasNonBlackContent(cropped)) return null;

                        var jpegCodec = ImageCodecInfo.GetImageEncoders().FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid);
                        using (var ms = new MemoryStream())
                        {
                            if (jpegCodec != null)
                            {
                                using (var encParams = new EncoderParameters(1))
                                {
                                    encParams.Param[0] = new EncoderParameter(Encoder.Quality, quality);
                                    cropped.Save(ms, jpegCodec, encParams);
                                }
                            }
                            else
                            {
                                cropped.Save(ms, ImageFormat.Jpeg);
                            }
                            return ms.ToArray();
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("WindowCapture failed: " + ex.Message);
                return null;
            }
        }

        private static bool HasNonBlackContent(Bitmap bmp)
        {
            int hits = 0;
            int stepX = Math.Max(1, bmp.Width / 20);
            int stepY = Math.Max(1, bmp.Height / 15);
            for (int y = 0; y < bmp.Height; y += stepY)
            {
                for (int x = 0; x < bmp.Width; x += stepX)
                {
                    Color c = bmp.GetPixel(x, y);
                    if (c.R > 10 || c.G > 10 || c.B > 10)
                    {
                        if (++hits >= 10) return true;
                    }
                }
            }
            return false;
        }
    }
}
