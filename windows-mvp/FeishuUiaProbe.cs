using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;

namespace LarkPredictWinProbe
{
    internal static class Program
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct RECT
        {
            public int Left, Top, Right, Bottom;
            public int Width { get { return Right - Left; } }
            public int Height { get { return Bottom - Top; } }
        }

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [STAThread]
        private static void Main(string[] args)
        {
            string outPath = args.Length > 0
                ? args[0]
                : Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "probe-chat-report.txt");

            var sb = new StringBuilder();
            sb.AppendLine("=== LarkPredict Windows Focused messenger-chat Probe ===");
            sb.AppendLine("Timestamp: " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss zzz"));

            try
            {
                IntPtr mainHwnd = IntPtr.Zero;
                RECT winRect = default(RECT);
                int maxArea = 0;

                EnumWindows((hWnd, lParam) =>
                {
                    if (!IsWindowVisible(hWnd)) return true;
                    uint pid;
                    GetWindowThreadProcessId(hWnd, out pid);
                    string proc = "";
                    try { proc = Process.GetProcessById((int)pid).ProcessName; } catch { }
                    if (!Regex.IsMatch(proc, "^(Feishu|Lark)", RegexOptions.IgnoreCase)) return true;
                    RECT r;
                    if (!GetWindowRect(hWnd, out r)) return true;
                    int area = r.Width * r.Height;
                    if (r.Width >= 200 && r.Height >= 200 && area > maxArea)
                    {
                        maxArea = area;
                        mainHwnd = hWnd;
                        winRect = r;
                    }
                    return true;
                }, IntPtr.Zero);

                if (mainHwnd == IntPtr.Zero)
                {
                    sb.AppendLine("NO_FEISHU_WINDOW");
                    File.WriteAllText(outPath, sb.ToString(), new UTF8Encoding(false));
                    return;
                }

                sb.AppendLine(string.Format("MainWin hwnd=0x{0:X} rect=({1},{2},{3}x{4})",
                    mainHwnd.ToInt64(), winRect.Left, winRect.Top, winRect.Width, winRect.Height));

                var root = AutomationElement.FromHandle(mainHwnd);

                // Benchmark 1: Fast direct lookup of Document "messenger-chat"
                var sw = Stopwatch.StartNew();
                var condChatDoc = new AndCondition(
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document),
                    new PropertyCondition(AutomationElement.NameProperty, "messenger-chat"));
                var chatDoc = root.FindFirst(TreeScope.Children, condChatDoc);
                if (chatDoc == null)
                {
                    chatDoc = root.FindFirst(TreeScope.Descendants, condChatDoc);
                }
                sw.Stop();
                sb.AppendLine(string.Format("Find messenger-chat: found={0} elapsedMs={1}", chatDoc != null, sw.ElapsedMilliseconds));

                // Also inspect top-level children of main window (to see where left nav / avatar lives)
                sb.AppendLine("\n--- Top-level Children of Main Window ---");
                var topKids = root.FindAll(TreeScope.Children, Condition.TrueCondition);
                for (int i = 0; i < topKids.Count; i++)
                {
                    var k = topKids[i];
                    try
                    {
                        var r = k.Current.BoundingRectangle;
                        sb.AppendLine(string.Format("  [{0}] {1} cls='{2}' id='{3}' rect=({4:F0},{5:F0},{6:F0}x{7:F0}) name={8}",
                            i, ShortType(k.Current.ControlType), k.Current.ClassName, k.Current.AutomationId,
                            r.Left - winRect.Left, r.Top - winRect.Top, r.Width, r.Height,
                            Sanitize(k.Current.Name, true)));
                    }
                    catch { }
                }

                if (chatDoc == null)
                {
                    File.WriteAllText(outPath, sb.ToString(), new UTF8Encoding(false));
                    return;
                }

                // Benchmark 2: CacheRequest batch fetch inside messenger-chat!
                var cacheReq = new CacheRequest();
                cacheReq.Add(AutomationElement.ControlTypeProperty);
                cacheReq.Add(AutomationElement.NameProperty);
                cacheReq.Add(AutomationElement.ClassNameProperty);
                cacheReq.Add(AutomationElement.AutomationIdProperty);
                cacheReq.Add(AutomationElement.BoundingRectangleProperty);
                cacheReq.Add(AutomationElement.HasKeyboardFocusProperty);
                cacheReq.Add(AutomationElement.IsOffscreenProperty);
                cacheReq.Add(AutomationElement.HelpTextProperty);
                cacheReq.Add(AutomationElement.LocalizedControlTypeProperty);
                cacheReq.Add(ValuePattern.Pattern);
                cacheReq.Add(ValuePattern.ValueProperty);
                cacheReq.TreeScope = TreeScope.Element | TreeScope.Descendants;
                cacheReq.AutomationElementMode = AutomationElementMode.Full;

                sw.Restart();
                AutomationElement cachedChat;
                using (cacheReq.Activate())
                {
                    cachedChat = chatDoc.GetUpdatedCache(cacheReq);
                }
                sw.Stop();
                sb.AppendLine(string.Format("\nCacheRequest full subtree fetch of messenger-chat: elapsedMs={0}", sw.ElapsedMilliseconds));

                // Walk cached children in memory (0 IPC calls!)
                var flat = new List<CachedNode>();
                var walkSw = Stopwatch.StartNew();
                WalkCached(cachedChat, -1, 0, 40, 3000, flat);
                walkSw.Stop();
                sb.AppendLine(string.Format("In-memory walk of cached messenger-chat: nodes={0} maxDepth={1} walkMs={2}",
                    flat.Count, flat.Count > 0 ? flat.Max(x => x.Depth) : 0, walkSw.ElapsedMilliseconds));

                sb.AppendLine("\n--- ControlType Counts inside messenger-chat ---");
                foreach (var g in flat.GroupBy(n => n.ControlType).OrderByDescending(g => g.Count()))
                {
                    sb.AppendLine(string.Format("  {0}: {1}", g.Key, g.Count()));
                }

                sb.AppendLine("\n--- Input Boxes (Edit / Document / multiline / bottom) inside messenger-chat ---");
                var chatRect = cachedChat.Cached.BoundingRectangle;
                var edits = flat.Where(n =>
                    n.ControlType == "Edit"
                    || n.HasFocus
                    || (n.Index > 0 && n.ControlType == "Document")
                    || (!n.Bounds.IsEmpty && n.Bounds.Top > chatRect.Top + chatRect.Height * 0.65 && n.Bounds.Width > 200 &&
                        (n.Name.StartsWith("发送给") || n.Name.StartsWith("发消息给") || n.Name.StartsWith("Message")
                         || n.HelpText.StartsWith("发送给") || n.HelpText.StartsWith("Message")
                         || n.ClassName.ToLowerInvariant().Contains("editor")
                         || n.AutomationId.ToLowerInvariant().Contains("editor")
                         || n.AutomationId.ToLowerInvariant().Contains("input")))
                ).ToList();
                sb.AppendLine("EditCandidates: " + edits.Count);
                foreach (var e in edits.Take(20))
                {
                    sb.AppendLine(FormatNode(e, winRect, true));
                }

                sb.AppendLine("\n--- Header Nodes (top 110px of messenger-chat) ---");
                foreach (var h in flat.Where(n => !n.Bounds.IsEmpty && n.Bounds.Top <= chatRect.Top + 110 && !string.IsNullOrWhiteSpace(n.Name)).Take(20))
                {
                    sb.AppendLine(FormatNode(h, winRect, true));
                }

                sb.AppendLine("\n--- All Nodes with Read/Unread / Status / Avatar / Self Hints ---");
                var markerRe = new Regex(@"(已读|未读|全部已读|人已读|Read|Unread|回复|表情|发送给|Message|avatar|sender|status|message-item|msg)", RegexOptions.IgnoreCase);
                var markerNodes = flat.Where(n =>
                    markerRe.IsMatch(n.Name) || markerRe.IsMatch(n.HelpText) || markerRe.IsMatch(n.AutomationId) || markerRe.IsMatch(n.ClassName)
                ).Take(50).ToList();
                sb.AppendLine("MarkerNodes: " + markerNodes.Count);
                foreach (var m in markerNodes)
                {
                    sb.AppendLine(FormatNode(m, winRect, true));
                }

                sb.AppendLine("\n--- Message Area Visible Nodes (Middle Band: chatTop+110 .. chatBottom-170, last 90 non-empty or structural) ---");
                double msgTop = chatRect.Top + 110;
                double msgBot = chatRect.Bottom - 170;
                var msgNodes = flat.Where(n =>
                    !n.Bounds.IsEmpty && !n.IsOffscreen
                    && n.Bounds.Top >= msgTop && n.Bounds.Bottom <= msgBot + 40
                    && (!string.IsNullOrWhiteSpace(n.Name) || n.ControlType == "Image" || n.ControlType == "Button" || n.ControlType == "ListItem" || n.ControlType == "Group")
                ).ToList();
                sb.AppendLine("MessageAreaInterestingNodes: " + msgNodes.Count);
                foreach (var mn in msgNodes.Skip(Math.Max(0, msgNodes.Count - 90)))
                {
                    sb.AppendLine(FormatNode(mn, winRect, true));
                }

                sb.AppendLine("\n--- Bottom Area Visible Nodes (chatBottom-220 .. chatBottom, all interesting) ---");
                var botNodes = flat.Where(n =>
                    !n.Bounds.IsEmpty && !n.IsOffscreen
                    && n.Bounds.Top >= chatRect.Bottom - 220
                    && (!string.IsNullOrWhiteSpace(n.Name) || n.ControlType == "Edit" || n.ControlType == "Button" || n.ControlType == "Group" || n.HasFocus || !string.IsNullOrEmpty(n.ValuePreview))
                ).Take(60).ToList();
                sb.AppendLine("BottomAreaInterestingNodes: " + botNodes.Count);
                foreach (var bn in botNodes)
                {
                    sb.AppendLine(FormatNode(bn, winRect, true));
                }

                // Also check Left Navigation Pane (dx < 245) via CacheRequest for own avatar name
                sb.AppendLine("\n--- Left Nav Rail Check (for own profile/avatar name) ---");
                var navCandidate = FindLeftNav(topKids, winRect);
                if (navCandidate != null)
                {
                    var navCache = new CacheRequest();
                    navCache.Add(AutomationElement.ControlTypeProperty);
                    navCache.Add(AutomationElement.NameProperty);
                    navCache.Add(AutomationElement.BoundingRectangleProperty);
                    navCache.Add(AutomationElement.AutomationIdProperty);
                    navCache.Add(AutomationElement.ClassNameProperty);
                    navCache.TreeScope = TreeScope.Element | TreeScope.Descendants;
                    using (navCache.Activate())
                    {
                        var cachedNav = navCandidate.GetUpdatedCache(navCache);
                        var navNodes = new List<CachedNode>();
                        WalkCached(cachedNav, -1, 0, 20, 400, navNodes);
                        foreach (var nn in navNodes.Where(x => !x.Bounds.IsEmpty && x.Bounds.Left < winRect.Left + 100 && x.Bounds.Top < winRect.Top + 140 && (!string.IsNullOrWhiteSpace(x.Name) || x.ControlType == "Button" || x.ControlType == "Image")).Take(20))
                        {
                            sb.AppendLine(FormatNode(nn, winRect, true));
                        }
                    }
                }

                sb.AppendLine("\nSTATUS: FOCUSED_PROBE_COMPLETE");
            }
            catch (Exception ex)
            {
                sb.AppendLine("STATUS: ERROR");
                sb.AppendLine(ex.ToString());
            }

            File.WriteAllText(outPath, sb.ToString(), new UTF8Encoding(false));
        }

        private static AutomationElement FindLeftNav(AutomationElementCollection kids, RECT winRect)
        {
            for (int i = 0; i < kids.Count; i++)
            {
                try
                {
                    var k = kids[i];
                    var r = k.Current.BoundingRectangle;
                    if (k.Current.ControlType == ControlType.Document && r.Left < winRect.Left + 120 && r.Width < 300)
                        return k;
                }
                catch { }
            }
            return null;
        }

        private class CachedNode
        {
            public int Index;
            public int ParentIndex;
            public int Depth;
            public string ControlType;
            public string LocalizedType;
            public string ClassName;
            public string AutomationId;
            public string Name;
            public string HelpText;
            public bool HasFocus;
            public bool IsOffscreen;
            public Rect Bounds;
            public string ValuePreview;
        }

        private static void WalkCached(AutomationElement el, int parentIdx, int depth, int maxDepth, int maxNodes, List<CachedNode> outList)
        {
            if (el == null || depth > maxDepth || outList.Count >= maxNodes) return;
            int idx = outList.Count;
            var n = new CachedNode { Index = idx, ParentIndex = parentIdx, Depth = depth, Bounds = Rect.Empty };
            try
            {
                var c = el.Cached;
                n.ControlType = ShortType(c.ControlType);
                n.LocalizedType = c.LocalizedControlType ?? "";
                n.ClassName = c.ClassName ?? "";
                n.AutomationId = c.AutomationId ?? "";
                n.Name = c.Name ?? "";
                n.HelpText = c.HelpText ?? "";
                n.HasFocus = c.HasKeyboardFocus;
                n.IsOffscreen = c.IsOffscreen;
                n.Bounds = c.BoundingRectangle;
                object patObj;
                if (el.TryGetCachedPattern(ValuePattern.Pattern, out patObj))
                {
                    var vp = patObj as ValuePattern;
                    if (vp != null)
                    {
                        string v = vp.Cached.Value ?? "";
                        if (!string.IsNullOrEmpty(v))
                            n.ValuePreview = "val(" + Sanitize(v, true) + ")";
                    }
                }
            }
            catch { }
            outList.Add(n);

            if (depth == maxDepth || outList.Count >= maxNodes) return;
            AutomationElementCollection kids = null;
            try { kids = el.CachedChildren; } catch { return; }
            if (kids == null) return;
            for (int i = 0; i < kids.Count && outList.Count < maxNodes; i++)
            {
                WalkCached(kids[i], idx, depth + 1, maxDepth, maxNodes, outList);
            }
        }

        private static string ShortType(ControlType ct)
        {
            if (ct == null) return "";
            return ct.ProgrammaticName.Replace("ControlType.", "");
        }

        private static string FormatNode(CachedNode n, RECT win, bool allowKeywordEcho)
        {
            string rectStr = "empty";
            if (!n.Bounds.IsEmpty && !double.IsInfinity(n.Bounds.Left))
            {
                rectStr = string.Format("dx={0:F0},dy={1:F0},w={2:F0},h={3:F0}",
                    n.Bounds.Left - win.Left, n.Bounds.Top - win.Top, n.Bounds.Width, n.Bounds.Height);
            }
            return string.Format("  [{0}<-{1} d={2}] {3} cls='{4}' id='{5}' f={6} ({7}) name={8}{9}{10}",
                n.Index, n.ParentIndex, n.Depth, n.ControlType, n.ClassName, n.AutomationId,
                n.HasFocus ? "1" : "0", rectStr, Sanitize(n.Name, allowKeywordEcho),
                string.IsNullOrEmpty(n.HelpText) ? "" : " help=" + Sanitize(n.HelpText, allowKeywordEcho),
                string.IsNullOrEmpty(n.ValuePreview) ? "" : " " + n.ValuePreview);
        }

        private static string Sanitize(string raw, bool allowKeywordEcho)
        {
            if (string.IsNullOrEmpty(raw)) return "''";
            string s = raw.Replace("\r", " ").Replace("\n", " ").Replace("\u200B", "").Trim();
            if (s.Length == 0) return "<zwsp>";
            if (s == "Feishu" || s == "Lark" || s == "飞书" || s == "messenger" || s == "messenger-chat")
                return "'" + s + "'";
            if (Regex.IsMatch(s, @"^\d{1,2}:\d{2}(\s*[AP]M)?$"))
                return "TIME('" + s + "')";
            if (Regex.IsMatch(s, @"^(昨天|今天|星期[一二三四五六日天]|\d{1,2}月\d{1,2}日)"))
                return "DATE(len=" + s.Length + ")";
            if (allowKeywordEcho && Regex.IsMatch(s, @"^(已读|未读|全部已读|\d+人已读|Read|Unread|回复|表情|转发|更多|发送给|发消息给|Message |图片|文件|收藏|云文档|消息|置顶|搜索|会话|设置)", RegexOptions.IgnoreCase))
                return "UI('" + s.Substring(0, Math.Min(12, s.Length)) + "',len=" + s.Length + ")";
            bool hasCjk = Regex.IsMatch(s, @"[\u4e00-\u9fff]");
            bool hasAt = s.Contains("@");
            bool hasRead = s.Contains("已读") || s.Contains("未读");
            bool hasParen = s.Contains("(") || s.Contains("（");
            return string.Format("<masked len={0} cjk={1} at={2} paren={3} read={4}>",
                s.Length, hasCjk ? "1" : "0", hasAt ? "1" : "0", hasParen ? "1" : "0", hasRead ? "1" : "0");
        }
    }
}
