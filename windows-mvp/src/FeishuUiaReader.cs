using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace LarkPredictWin
{
    /// <summary>
    /// Ultra-fast (~80ms) zero-lark-cli Feishu chat reader using native Windows COM CUIAutomation8 FindAllBuildCache.
    /// Understands Feishu's default left-aligned (same-side) message layout via avatar/sender grouping.
    /// </summary>
    public sealed class FeishuUiaReader
    {
        [ComImport, Guid("E22AD333-B25F-460C-83D0-0581107395C9")]
        private class CUIAutomation8 { }

        [ComImport, Guid("FF48DBA4-60EF-4201-AA87-54103EEF594E")]
        private class CUIAutomation { }

        [ComImport, Guid("30CBE57D-D9D0-452A-AB13-7AC5AC4825EE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomation
        {
            int CompareElements(IUIAutomationElement el1, IUIAutomationElement el2);
            int CompareRuntimeIds(IntPtr runtimeId1, IntPtr runtimeId2);
            IUIAutomationElement GetRootElement();
            IUIAutomationElement ElementFromHandle(IntPtr hwnd);
            IUIAutomationElement ElementFromPoint(POINT pt);
            IUIAutomationElement GetFocusedElement();
            IUIAutomationElement GetRootElementBuildCache(IUIAutomationCacheRequest cacheRequest);
            IUIAutomationElement ElementFromHandleBuildCache(IntPtr hwnd, IUIAutomationCacheRequest cacheRequest);
            IUIAutomationElement ElementFromPointBuildCache(POINT pt, IUIAutomationCacheRequest cacheRequest);
            IUIAutomationElement GetFocusedElementBuildCache(IUIAutomationCacheRequest cacheRequest);
            IUIAutomationTreeWalker CreateTreeWalker(IUIAutomationCondition pCondition);
            IUIAutomationTreeWalker ControlViewWalker { get; }
            IUIAutomationTreeWalker ContentViewWalker { get; }
            IUIAutomationTreeWalker RawViewWalker { get; }
            IUIAutomationCondition RawViewCondition { get; }
            IUIAutomationCondition ControlViewCondition { get; }
            IUIAutomationCondition ContentViewCondition { get; }
            IUIAutomationCacheRequest CreateCacheRequest();
            IUIAutomationCondition CreateTrueCondition();
            IUIAutomationCondition CreateFalseCondition();
            IUIAutomationCondition CreatePropertyCondition(int propertyId, [MarshalAs(UnmanagedType.Struct)] object value);
            IUIAutomationCondition CreatePropertyConditionEx(int propertyId, [MarshalAs(UnmanagedType.Struct)] object value, int flags);
            IUIAutomationCondition CreateAndCondition(IUIAutomationCondition condition1, IUIAutomationCondition condition2);
            IUIAutomationCondition CreateAndConditionFromArray(IntPtr conditions);
            IUIAutomationCondition CreateAndConditionFromNativeArray(IntPtr conditions, int conditionCount);
            IUIAutomationCondition CreateOrCondition(IUIAutomationCondition condition1, IUIAutomationCondition condition2);
            IUIAutomationCondition CreateOrConditionFromArray(IntPtr conditions);
            IUIAutomationCondition CreateOrConditionFromNativeArray(IntPtr conditions, int conditionCount);
            IUIAutomationCondition CreateNotCondition(IUIAutomationCondition condition);
        }

        [ComImport, Guid("D22108AA-8AC5-49A5-837B-37BBB3D7591E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomationElement
        {
            void SetFocus();
            IntPtr GetRuntimeId();
            IUIAutomationElement FindFirst(int scope, IUIAutomationCondition condition);
            IUIAutomationElementArray FindAll(int scope, IUIAutomationCondition condition);
            IUIAutomationElement FindFirstBuildCache(int scope, IUIAutomationCondition condition, IUIAutomationCacheRequest cacheRequest);
            IUIAutomationElementArray FindAllBuildCache(int scope, IUIAutomationCondition condition, IUIAutomationCacheRequest cacheRequest);
            IUIAutomationElement BuildUpdatedCache(IUIAutomationCacheRequest cacheRequest);
            [return: MarshalAs(UnmanagedType.Struct)] object GetCurrentPropertyValue(int propertyId);
            [return: MarshalAs(UnmanagedType.Struct)] object GetCurrentPropertyValueEx(int propertyId, int ignoreDefaultValue);
            [return: MarshalAs(UnmanagedType.Struct)] object GetCachedPropertyValue(int propertyId);
            [return: MarshalAs(UnmanagedType.Struct)] object GetCachedPropertyValueEx(int propertyId, int ignoreDefaultValue);
        }

        [ComImport, Guid("14314595-B4BC-4055-95F2-58F2E42C9855"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomationElementArray
        {
            int Length { get; }
            IUIAutomationElement GetElement(int index);
        }

        [ComImport, Guid("B32A92B5-BC25-4078-9C08-D7EE95C48E03"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomationCacheRequest
        {
            void AddProperty(int propertyId);
            void AddPattern(int patternId);
            IUIAutomationCacheRequest Clone();
            int TreeScope { get; set; }
            IUIAutomationCondition TreeFilter { get; set; }
            int AutomationElementMode { get; set; }
        }

        [ComImport, Guid("352FFBA8-0973-437C-A61F-F64CAFD81DF9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomationCondition { }

        [ComImport, Guid("4042C624-389C-4AFC-A630-9DF854A541FC"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IUIAutomationTreeWalker { }

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT { public int x, y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left, Top, Right, Bottom;
            public int Width { get { return Right - Left; } }
            public int Height { get { return Bottom - Top; } }
        }

        [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
        [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
        [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hwnd);
        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        private const int TreeScope_Element = 1;
        private const int TreeScope_Children = 2;
        private const int TreeScope_Descendants = 4;

        private const int UIA_BoundingRectanglePropertyId = 30001;
        private const int UIA_ControlTypePropertyId = 30003;
        private const int UIA_NamePropertyId = 30005;
        private const int UIA_HasKeyboardFocusPropertyId = 30008;
        private const int UIA_IsOffscreenPropertyId = 30022;
        private const int UIA_IsValuePatternAvailablePropertyId = 30043;
        private const int UIA_ValueValuePropertyId = 30045;

        private const int UIA_EditControlTypeId = 50004;
        private const int UIA_ImageControlTypeId = 50006;
        private const int UIA_TextControlTypeId = 50020;
        private const int UIA_DocumentControlTypeId = 50030;

        private IUIAutomation _uia;
        private IUIAutomationCondition _condChatDoc;
        private IUIAutomationCondition _condNodes;
        private IUIAutomationCacheRequest _cacheReq;

        private IntPtr _cachedHwnd = IntPtr.Zero;
        private IUIAutomationElement _cachedChatDoc;
        private DateTime _cachedChatDocAt = DateTime.MinValue;

        private static readonly Regex TimeRegex = new Regex(
            @"^(\d{1,2}:\d{2}(\s*[AP]M)?|昨天\s*\d{1,2}:\d{2}|今天\s*\d{1,2}:\d{2}|\d{1,2}月\d{1,2}日.*)$",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly Regex ClockTimeRegex = new Regex(
            @"^((今天|昨天)\s*|(\d{4}年)?\d{1,2}月\d{1,2}日\s*)?\d{1,2}:\d{2}(\s*[AP]M)?$",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly string[] UiChromeIgnore = new[]
        {
            "消息", "云文档", "任务", "日历", "Pin", "置顶", "回复话题", "查看全文", "展开", "收起",
            "添加标签", "已折叠", "加载更多", "以下为新消息", "历史消息"
        };

        private static readonly string[] PlaceholderPrefixes = new[]
        {
            "发送给 ", "发消息给 ", "Message ", "Reply to "
        };

        private static readonly HashSet<string> ThreadReplyPlaceholders = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "reply", "reply...", "reply…", "reply in thread", "reply to thread",
            "reply to this thread", "add a reply", "write a reply",
            "回复", "回复...", "回复…", "回复话题", "回复话题...", "回复话题…",
            "回复该话题", "在话题中回复", "回复主题", "回复消息", "发表回复",
            "type a message", "输入消息"
        };

        public void EnsureInitialized()
        {
            if (_uia != null) return;
            try { _uia = (IUIAutomation)new CUIAutomation8(); }
            catch { _uia = (IUIAutomation)new CUIAutomation(); }

            _condChatDoc = _uia.CreateAndCondition(
                _uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_DocumentControlTypeId),
                _uia.CreatePropertyCondition(UIA_NamePropertyId, "messenger-chat"));

            var cVis = _uia.CreatePropertyCondition(UIA_IsOffscreenPropertyId, false);
            var cText = _uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_TextControlTypeId);
            var cImg = _uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_ImageControlTypeId);
            var cEdit = _uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_EditControlTypeId);
            var cVal = _uia.CreatePropertyCondition(UIA_IsValuePatternAvailablePropertyId, true);
            var cFoc = _uia.CreatePropertyCondition(UIA_HasKeyboardFocusPropertyId, true);

            var cAny = _uia.CreateOrCondition(
                _uia.CreateOrCondition(_uia.CreateOrCondition(cText, cImg), _uia.CreateOrCondition(cEdit, cVal)),
                cFoc);
            _condNodes = _uia.CreateAndCondition(cVis, cAny);

            _cacheReq = _uia.CreateCacheRequest();
            _cacheReq.AddProperty(UIA_ControlTypePropertyId);
            _cacheReq.AddProperty(UIA_NamePropertyId);
            _cacheReq.AddProperty(UIA_BoundingRectanglePropertyId);
            _cacheReq.AddProperty(UIA_HasKeyboardFocusPropertyId);
            _cacheReq.AddProperty(UIA_ValueValuePropertyId);
            _cacheReq.TreeScope = TreeScope_Element;
            _cacheReq.AutomationElementMode = 0; // None -> pure cached values, 200x faster
        }

        public bool IsForegroundFeishu(out IntPtr hwnd, out RECT rect)
        {
            hwnd = GetForegroundWindow();
            if (TryGetFeishuRect(hwnd, out rect)) return true;
            hwnd = IntPtr.Zero;
            return false;
        }

        /// <summary>
        /// Window a paste would land in: the foreground Feishu window, or <paramref name="lastFeishuHwnd"/>
        /// when one of our own windows is in front of it.
        /// </summary>
        public bool TryGetPasteTarget(IntPtr lastFeishuHwnd, out IntPtr hwnd, out RECT rect)
        {
            if (IsForegroundFeishu(out hwnd, out rect)) return true;
            uint pid;
            GetWindowThreadProcessId(GetForegroundWindow(), out pid);
            if (pid != (uint)Process.GetCurrentProcess().Id || !TryGetFeishuRect(lastFeishuHwnd, out rect)) return false;
            hwnd = lastFeishuHwnd;
            return true;
        }

        private static bool TryGetFeishuRect(IntPtr hwnd, out RECT rect)
        {
            rect = default(RECT);
            if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd) || IsIconic(hwnd)) return false;

            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid == 0) return false;
            string proc = "";
            try { proc = Process.GetProcessById((int)pid).ProcessName; } catch { return false; }
            if (!Regex.IsMatch(proc, "^(Feishu|Lark)", RegexOptions.IgnoreCase)) return false;

            if (!GetWindowRect(hwnd, out rect)) return false;
            return rect.Width >= 300 && rect.Height >= 250;
        }

        public bool FindAnyVisibleFeishu(out IntPtr hwnd, out RECT rect)
        {
            IntPtr bestHwnd = IntPtr.Zero;
            RECT bestRect = default(RECT);
            int bestArea = 0;
            EnumWindows((h, l) =>
            {
                if (!IsWindowVisible(h) || IsIconic(h)) return true;
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                if (pid == 0) return true;
                string proc = "";
                try { proc = Process.GetProcessById((int)pid).ProcessName; } catch { return true; }
                if (!Regex.IsMatch(proc, "^(Feishu|Lark)", RegexOptions.IgnoreCase)) return true;
                RECT r;
                if (!GetWindowRect(h, out r)) return true;
                int area = r.Width * r.Height;
                if (r.Width >= 300 && r.Height >= 250 && area > bestArea)
                {
                    bestArea = area;
                    bestHwnd = h;
                    bestRect = r;
                }
                return true;
            }, IntPtr.Zero);
            hwnd = bestHwnd;
            rect = bestRect;
            return hwnd != IntPtr.Zero;
        }

        public bool IsOurWindowForeground(IntPtr ourOverlayHwnd, IntPtr ourSetupHwnd)
        {
            IntPtr fg = GetForegroundWindow();
            return (ourOverlayHwnd != IntPtr.Zero && fg == ourOverlayHwnd)
                || (ourSetupHwnd != IntPtr.Zero && fg == ourSetupHwnd);
        }

        public void InvalidateCache()
        {
            _cachedHwnd = IntPtr.Zero;
            _cachedChatDoc = null;
        }

        private sealed class RawItem
        {
            public int ControlType;
            public string Name;
            public string Value;
            public bool Focused;
            public double Left, Top, Width, Height;
            public double Bottom { get { return Top + Height; } }
            public double Right { get { return Left + Width; } }
        }

        public FeishuChatSnapshot ReadSnapshot(IntPtr hwnd, RECT winRect, AppConfig config)
        {
            EnsureInitialized();
            var sw = Stopwatch.StartNew();

            try
            {
                IUIAutomationElement chatDoc = null;
                if (_cachedHwnd == hwnd && _cachedChatDoc != null && (DateTime.UtcNow - _cachedChatDocAt).TotalSeconds < 20)
                {
                    chatDoc = _cachedChatDoc;
                }
                else
                {
                    var root = _uia.ElementFromHandle(hwnd);
                    if (root == null) return null;
                    chatDoc = root.FindFirst(TreeScope_Children, _condChatDoc);
                    if (chatDoc == null)
                    {
                        chatDoc = root.FindFirst(TreeScope_Descendants, _condChatDoc);
                    }
                    if (chatDoc != null)
                    {
                        _cachedHwnd = hwnd;
                        _cachedChatDoc = chatDoc;
                        _cachedChatDocAt = DateTime.UtcNow;
                    }
                }

                if (chatDoc == null) return null;

                double[] chatRectArr = chatDoc.GetCurrentPropertyValue(UIA_BoundingRectanglePropertyId) as double[];
                if (chatRectArr == null || chatRectArr.Length != 4 || chatRectArr[2] < 200 || chatRectArr[3] < 200)
                {
                    InvalidateCache();
                    return null;
                }

                int chatLeft = (int)Math.Round(chatRectArr[0]);
                int chatTop = (int)Math.Round(chatRectArr[1]);
                int chatWidth = (int)Math.Round(chatRectArr[2]);
                int chatHeight = (int)Math.Round(chatRectArr[3]);
                int chatBottom = chatTop + chatHeight;

                IUIAutomationElementArray arr;
                try
                {
                    arr = chatDoc.FindAllBuildCache(TreeScope_Descendants, _condNodes, _cacheReq);
                }
                catch
                {
                    InvalidateCache();
                    return null;
                }

                var items = new List<RawItem>();
                int len = arr != null ? arr.Length : 0;
                for (int i = 0; i < len; i++)
                {
                    var el = arr.GetElement(i);
                    double[] b = el.GetCachedPropertyValue(UIA_BoundingRectanglePropertyId) as double[];
                    if (b == null || b.Length != 4 || b[2] <= 0 || b[3] <= 0) continue;

                    int ct = 0;
                    try { ct = Convert.ToInt32(el.GetCachedPropertyValue(UIA_ControlTypePropertyId)); } catch { }
                    string name = CleanInvisible(el.GetCachedPropertyValue(UIA_NamePropertyId) as string ?? "");
                    string val = CleanInvisible(el.GetCachedPropertyValue(UIA_ValueValuePropertyId) as string ?? "");
                    bool foc = false;
                    try { foc = Convert.ToBoolean(el.GetCachedPropertyValue(UIA_HasKeyboardFocusPropertyId)); } catch { }

                    items.Add(new RawItem
                    {
                        ControlType = ct,
                        Name = name,
                        Value = val,
                        Focused = foc,
                        Left = b[0],
                        Top = b[1],
                        Width = b[2],
                        Height = b[3]
                    });
                }

                uint dpi = 96;
                try { dpi = GetDpiForWindow(hwnd); } catch { }
                double scale = Math.Max(1.0, dpi / 96.0);

                // 1. Locate Input Box (bottom region of messenger-chat, verified as Custom with ValuePattern on Feishu Win)
                double bottomBandTop = chatBottom - (230 * scale);
                RawItem inputNode = items
                    .Where(x => x.Top >= bottomBandTop && x.Width >= 140 * scale && x.Height >= 16 * scale && x.Height <= 240 * scale)
                    .Where(x => !string.IsNullOrEmpty(x.Value) || x.ControlType == UIA_EditControlTypeId || x.Focused)
                    .OrderByDescending(x => x.Focused ? 1 : 0)
                    .ThenByDescending(x => !string.IsNullOrEmpty(x.Value) ? 1 : 0)
                    .ThenByDescending(x => x.Width)
                    .FirstOrDefault();

                // Fallback: look for placeholder text node ("发送给 ..." / "Message ...")
                RawItem placeholderNode = items
                    .Where(x => x.ControlType == UIA_TextControlTypeId && x.Top >= bottomBandTop && IsPlaceholderText(x.Name))
                    .FirstOrDefault();

                if (inputNode == null && placeholderNode != null)
                {
                    inputNode = placeholderNode;
                }

                bool hasInput = inputNode != null;
                int inputLeft = hasInput ? (int)Math.Round(inputNode.Left) : chatLeft + (int)(24 * scale);
                int inputTop = hasInput ? (int)Math.Round(inputNode.Top) : chatBottom - (int)(105 * scale);
                int inputWidth = hasInput ? (int)Math.Round(inputNode.Width) : Math.Max(220, chatWidth - (int)(48 * scale));
                int inputHeight = hasInput ? (int)Math.Round(inputNode.Height) : (int)(36 * scale);

                // 2. Extract Chat Name (header first Text, cross-checked with input placeholder)
                double headerMaxY = chatTop + (65 * scale);
                string headerTitle = items
                    .Where(x => x.ControlType == UIA_TextControlTypeId
                        && !string.IsNullOrEmpty(x.Name)
                        && x.Top >= chatTop && x.Top <= headerMaxY
                        && x.Left >= chatLeft + (30 * scale) && x.Left <= chatLeft + (360 * scale)
                        && x.Height >= (14 * scale))
                    .OrderBy(x => x.Top)
                    .ThenBy(x => x.Left)
                    .Select(x => x.Name)
                    .FirstOrDefault() ?? "";

                string rawInputVal = (inputNode != null ? inputNode.Value : "") ?? "";
                string placeholderStr = placeholderNode != null ? placeholderNode.Name : "";
                bool isThreadPaneInput = IsThreadReplyPlaceholder(rawInputVal) || IsThreadReplyPlaceholder(placeholderStr);
                string placeholderChatName = ExtractChatNameFromPlaceholder(rawInputVal);
                if (string.IsNullOrEmpty(placeholderChatName))
                {
                    placeholderChatName = ExtractChatNameFromPlaceholder(placeholderStr);
                }

                string chatName = !string.IsNullOrEmpty(headerTitle) ? headerTitle : placeholderChatName;
                string draftText = ExtractUnsentDraft(rawInputVal, placeholderStr, chatName);

                // Fallback: Feishu Electron may expose typed text via child Text nodes inside the input rect
                if (string.IsNullOrEmpty(draftText) && hasInput)
                {
                    double padX = 6 * scale;
                    double padY = 6 * scale;
                    var inputChildTexts = items
                        .Where(x => x.ControlType == UIA_TextControlTypeId
                            && !string.IsNullOrEmpty(x.Name)
                            && x.Left >= inputLeft - padX && x.Right <= inputLeft + inputWidth + padX
                            && x.Top >= inputTop - padY && x.Bottom <= inputTop + inputHeight + padY)
                        .OrderBy(x => Math.Round(x.Top / (6 * scale)))
                        .ThenBy(x => x.Left)
                        .Select(x => x.Name)
                        .ToList();
                    if (!isThreadPaneInput && inputChildTexts.Any(t => IsThreadReplyPlaceholder(t)))
                    {
                        isThreadPaneInput = true;
                    }
                    var nonChromeTexts = inputChildTexts
                        .Where(t => !IsPlaceholderText(t) && !IsIgnoredChromeText(t))
                        .ToList();
                    if (nonChromeTexts.Count > 0)
                    {
                        string joined = string.Join("", nonChromeTexts).Trim();
                        draftText = ExtractUnsentDraft(joined, placeholderStr, chatName);
                    }
                }

                // Chromium/Electron often puts HasKeyboardFocus on a child text/paragraph element inside inputNode
                bool isInputFocused = false;
                if (inputNode != null)
                {
                    if (inputNode.Focused)
                    {
                        isInputFocused = true;
                    }
                    else
                    {
                        double fPad = 8 * scale;
                        isInputFocused = items.Any(x => x.Focused
                            && x.Left >= inputLeft - fPad && x.Right <= inputLeft + inputWidth + fPad
                            && x.Top >= inputTop - fPad && x.Bottom <= inputTop + inputHeight + fPad);
                    }
                }

                // 3. Parse Left-Aligned (Same-Side) Message Feed!
                double msgBandTop = chatTop + (95 * scale);
                double msgBandBottom = Math.Min(chatBottom - (110 * scale), inputTop - (12 * scale));

                // Avatar anchors: ~24-64px square images hugging left edge of messenger-chat
                var avatars = items
                    .Where(x => x.ControlType == UIA_ImageControlTypeId
                        && x.Top >= msgBandTop - (10 * scale) && x.Bottom <= msgBandBottom + (10 * scale)
                        && x.Left >= chatLeft && x.Left <= chatLeft + (70 * scale)
                        && x.Width >= (22 * scale) && x.Width <= (60 * scale)
                        && x.Height >= (22 * scale) && x.Height <= (60 * scale))
                    .OrderBy(x => x.Top)
                    .ToList();

                // Large inline media/card images in message band
                var mediaImages = items
                    .Where(x => x.ControlType == UIA_ImageControlTypeId
                        && x.Top >= msgBandTop && x.Bottom <= msgBandBottom + (10 * scale)
                        && x.Left >= chatLeft + (55 * scale)
                        && (x.Width >= (75 * scale) || x.Height >= (55 * scale)))
                    .OrderBy(x => x.Top)
                    .ToList();

                // Visible texts inside message band
                var msgTexts = items
                    .Where(x => x.ControlType == UIA_TextControlTypeId
                        && !string.IsNullOrEmpty(x.Name)
                        && x.Top >= msgBandTop && x.Bottom <= msgBandBottom + (10 * scale)
                        && !IsIgnoredChromeText(x.Name))
                    .OrderBy(x => Math.Round(x.Top / (6 * scale)))
                    .ThenBy(x => x.Left)
                    .ToList();

                // Capture window bitmap once (~15ms) to read exact bubble colors (Self Blue vs Other Gray vs Header Bg)
                // Also detects Feishu dark vs light theme for Scheme B adaptive Washi/Sumi overlays.
                List<ParsedMessage> messages;
                bool isDarkTheme = true;
                using (var winBmp = WindowCapture.CaptureWindowBitmap(hwnd, winRect.Width, winRect.Height))
                {
                    var chatBg = WindowCapture.SampleChatBackground(winBmp, winRect.Left, winRect.Top, chatLeft, chatTop, chatWidth, chatHeight);
                    isDarkTheme = (chatBg.R + chatBg.G + chatBg.B) < 380;
                    messages = BuildSameSideMessages(msgTexts, avatars, mediaImages, chatName, chatLeft, scale, config, winBmp, chatBg, winRect);
                }

                bool hasRecentMedia = mediaImages.Any(img => img.Bottom >= msgBandBottom - (360 * scale))
                    || messages.Skip(Math.Max(0, messages.Count - 2)).Any(m => m.HasMedia);

                bool isLastSelf = messages.Count > 0 && messages[messages.Count - 1].IsSelf;

                // Fingerprint based on chatName + last 6 messages (including self/other tag so flips always invalidate)
                string tailSig = string.Join("|", messages.Skip(Math.Max(0, messages.Count - 6))
                    .Select(m => (m.IsSelf ? "ME" : (m.Sender ?? "")) + ":" + (m.Text.Length > 40 ? m.Text.Substring(0, 40) : m.Text)));
                string fingerprint = chatName + "#" + tailSig;

                sw.Stop();
                return new FeishuChatSnapshot
                {
                    WindowHwnd = hwnd,
                    WindowLeft = winRect.Left,
                    WindowTop = winRect.Top,
                    WindowWidth = winRect.Width,
                    WindowHeight = winRect.Height,
                    ChatLeft = chatLeft,
                    ChatTop = chatTop,
                    ChatWidth = chatWidth,
                    ChatHeight = chatHeight,
                    HasInputBox = hasInput,
                    InputLeft = inputLeft,
                    InputTop = inputTop,
                    InputWidth = inputWidth,
                    InputHeight = inputHeight,
                    IsInputFocused = isInputFocused,
                    IsThreadPaneInput = isThreadPaneInput,
                    ChatName = chatName,
                    DraftText = draftText,
                    Messages = messages,
                    HasRecentMedia = hasRecentMedia,
                    IsLastMessageFromSelf = isLastSelf,
                    IsDarkFeishuTheme = isDarkTheme,
                    ContentFingerprint = fingerprint,
                    ReadElapsedMs = sw.ElapsedMilliseconds
                };
            }
            catch (Exception ex)
            {
                AppLog.Error("FeishuUiaReader.ReadSnapshot error: " + ex.Message);
                InvalidateCache();
                return null;
            }
        }

        private static List<ParsedMessage> BuildSameSideMessages(
            List<RawItem> texts,
            List<RawItem> avatars,
            List<RawItem> mediaImages,
            string chatName,
            int chatLeft,
            double scale,
            AppConfig config,
            System.Drawing.Bitmap winBmp,
            System.Drawing.Color chatBg,
            RECT winRect)
        {
            var result = new List<ParsedMessage>();
            if (texts.Count == 0 && mediaImages.Count == 0) return result;

            // Group texts into horizontal visual rows (same Y within ~12px*scale)
            var rows = new List<List<RawItem>>();
            foreach (var t in texts)
            {
                if (rows.Count == 0)
                {
                    rows.Add(new List<RawItem> { t });
                    continue;
                }
                var lastRow = rows[rows.Count - 1];
                if (Math.Abs(t.Top - lastRow[0].Top) <= (12 * scale))
                {
                    lastRow.Add(t);
                }
                else
                {
                    rows.Add(new List<RawItem> { t });
                }
            }

            // Determine whether this chat has group-style sender headers on chatBg
            bool sawAnyHeaderSender = false;
            string activeHeaderSender = "";
            bool activeHeaderIsSelf = false;

            string currentSender = "";
            bool currentIsSelf = false;
            bool hasCurrentMessage = false;
            var currentBody = new StringBuilder();
            bool currentHasMedia = false;
            double currentBlockTop = 0;
            double prevRowBottom = 0;

            // Feishu shows a time on separators and sender headers only; it belongs to the next message alone.
            string currentTime = null;
            string pendingTime = null;
            bool pendingTimeFromHeader = false;
            double pendingTimeTop = 0;
            Func<double, string> takePendingTime = rowTop =>
            {
                string label = pendingTime;
                pendingTime = null;
                return mediaImages.Any(img => img.Top > pendingTimeTop && img.Top < rowTop) ? null : label;
            };

            Action flush = () =>
            {
                if (!hasCurrentMessage && currentBody.Length == 0 && !currentHasMedia) return;
                string body = currentBody.ToString().Trim();
                if (body.Length == 0 && !currentHasMedia)
                {
                    hasCurrentMessage = false;
                    return;
                }
                if (body.Length == 0 && currentHasMedia) body = "[图片/卡片]";

                string finalSender;
                if (currentIsSelf)
                {
                    finalSender = "我";
                }
                else if (!string.IsNullOrEmpty(currentSender))
                {
                    finalSender = currentSender;
                }
                else if (!sawAnyHeaderSender && !string.IsNullOrEmpty(chatName))
                {
                    // P2P single chat: non-self bubbles belong to the chat partner!
                    finalSender = chatName;
                }
                else
                {
                    finalSender = "对方";
                }

                result.Add(new ParsedMessage
                {
                    Sender = finalSender,
                    Text = body,
                    IsSelf = currentIsSelf,
                    HasMedia = currentHasMedia,
                    TimeLabel = currentTime
                });
                currentTime = null;
                currentBody.Clear();
                currentHasMedia = false;
                hasCurrentMessage = false;
            };

            foreach (var row in rows)
            {
                row.Sort((a, b) => a.Left.CompareTo(b.Left));
                var first = row[0];
                double rowY = first.Top;
                double rowLeft = first.Left;
                double rowRight = row.Max(x => x.Right);
                double rowBottom = row.Max(x => x.Bottom);
                double rowHeight = Math.Max(first.Height, rowBottom - rowY);

                // Pure date/time separator line (e.g., "昨天 18:20" / "下午5:18")
                bool isTimeRow = row.Count == 1 && TimeRegex.IsMatch(first.Name);

                // Visual classification via exact bubble color (works even when Feishu hides all sender names in P2P!)
                var visualKind = WindowCapture.ClassifyTextRowBubble(
                    winBmp, chatBg, winRect.Left, winRect.Top,
                    rowLeft, rowY, rowRight - rowLeft, rowHeight, scale);

                if (isTimeRow)
                {
                    if (visualKind == BubbleVisualKind.HeaderOnBg && ClockTimeRegex.IsMatch(first.Name))
                    {
                        pendingTime = first.Name;
                        pendingTimeFromHeader = false;
                        pendingTimeTop = rowY;
                    }
                    continue;
                }

                bool alignedWithAvatar = avatars.Any(av => Math.Abs(av.Top - rowY) <= (22 * scale));
                double relX = rowLeft - chatLeft;

                // Group chat sender header sits OUTSIDE any bubble (directly on chatBg!)
                bool looksLikeSenderName = !first.Name.StartsWith("@")
                    && first.Name.Length >= 2 && first.Name.Length <= 32
                    && !TimeRegex.IsMatch(first.Name)
                    && !first.Name.StartsWith("回复 ");

                bool isExplicitGroupHeader =
                    (visualKind == BubbleVisualKind.HeaderOnBg && looksLikeSenderName && relX <= (145 * scale)
                        && (alignedWithAvatar || (row.Count >= 2 && TimeRegex.IsMatch(row[1].Name))))
                    || (visualKind == BubbleVisualKind.Unknown && looksLikeSenderName && relX <= (145 * scale)
                        && row.Count >= 2 && TimeRegex.IsMatch(row[1].Name));

                if (isExplicitGroupHeader)
                {
                    flush();
                    sawAnyHeaderSender = true;
                    activeHeaderSender = first.Name;
                    activeHeaderIsSelf = config != null && config.IsSelfSender(activeHeaderSender);
                    currentBlockTop = rowY;
                    prevRowBottom = rowBottom;

                    var headerTime = row.Skip(1).FirstOrDefault(x => ClockTimeRegex.IsMatch(x.Name));
                    if (headerTime != null || pendingTimeFromHeader)
                    {
                        pendingTime = headerTime != null ? headerTime.Name : null;
                        pendingTimeFromHeader = headerTime != null;
                        pendingTimeTop = rowY;
                    }

                    // Any extra non-time tokens on the same header row (e.g., system/card action)
                    var extras = row.Skip(1)
                        .Where(x => !TimeRegex.IsMatch(x.Name) && !IsIgnoredChromeText(x.Name))
                        .Select(x => x.Name)
                        .ToList();
                    if (extras.Count > 0)
                    {
                        currentSender = activeHeaderSender;
                        currentIsSelf = activeHeaderIsSelf;
                        hasCurrentMessage = true;
                        currentTime = takePendingTime(rowY);
                        currentBody.Append(string.Join(" ", extras));
                    }
                    continue;
                }

                // Determine speaker for this message bubble row:
                // Visual blue bubble is 100% authoritative for Self (works in P2P & Group, dark & light mode)!
                bool rowIsSelf;
                if (visualKind == BubbleVisualKind.SelfBlue)
                {
                    rowIsSelf = true;
                }
                else if (visualKind == BubbleVisualKind.OtherBubble)
                {
                    rowIsSelf = false;
                }
                else
                {
                    rowIsSelf = sawAnyHeaderSender ? activeHeaderIsSelf : currentIsSelf;
                }

                // Detect when to start a new message bubble:
                // 1) Speaker flipped (Self Blue <-> Other Gray)
                // 2) New avatar row (new message group)
                // 3) Distinct vertical gap between separate consecutive bubbles (> ~18px*scale)
                double verticalGap = prevRowBottom > 0 ? (rowY - prevRowBottom) : 0;
                bool mediaBetween = currentBlockTop > 0 && mediaImages.Any(img => img.Top > currentBlockTop && img.Top < rowY);
                if (mediaBetween && hasCurrentMessage)
                {
                    currentHasMedia = true;
                }

                bool startNewBubble = !hasCurrentMessage
                    || (rowIsSelf != currentIsSelf)
                    || (alignedWithAvatar && verticalGap > (10 * scale))
                    || (verticalGap > (18 * scale));

                if (startNewBubble)
                {
                    flush();
                    currentIsSelf = rowIsSelf;
                    currentSender = rowIsSelf
                        ? "我"
                        : (sawAnyHeaderSender ? activeHeaderSender : chatName);
                    hasCurrentMessage = true;
                    currentTime = takePendingTime(rowY);
                }

                string line = string.Join(" ", row.Where(x => !TimeRegex.IsMatch(x.Name)).Select(x => x.Name)).Trim();
                // Strip trailing Feishu "(已编辑)" / "（已编辑）" UI noise if isolated
                if (line.Length > 0)
                {
                    if (currentBody.Length > 0) currentBody.Append(" ");
                    currentBody.Append(line);
                    currentBlockTop = rowY;
                    if (line.Contains("[图片]") || line.Contains("[Image]") || line.Contains("[文件]") || line.Contains("[File]"))
                    {
                        currentHasMedia = true;
                    }
                }
                prevRowBottom = rowBottom;
            }

            if (mediaImages.Any(img => img.Top >= currentBlockTop))
            {
                currentHasMedia = true;
            }
            flush();

            if (result.Count > 15)
            {
                result = result.Skip(result.Count - 15).ToList();
            }
            return result;
        }

        private static bool IsIgnoredChromeText(string s)
        {
            if (string.IsNullOrWhiteSpace(s)) return true;
            if (s.Length == 1 && char.IsDigit(s[0])) return true;
            foreach (var w in UiChromeIgnore)
            {
                if (string.Equals(s, w, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        public static string CleanInvisible(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            var sb = new StringBuilder(raw.Length);
            foreach (char c in raw)
            {
                if (c == '\u200B' || c == '\uFEFF' || c == '\u200C' || c == '\u200D') continue;
                sb.Append(c);
            }
            return sb.ToString().Trim();
        }

        public static bool IsThreadReplyPlaceholder(string raw)
        {
            string s = CleanInvisible(raw);
            if (s.Length == 0) return false;
            if (ThreadReplyPlaceholders.Contains(s)) return true;
            string lower = s.ToLowerInvariant();
            if (lower.StartsWith("reply in ", StringComparison.Ordinal)
                || lower.StartsWith("reply to thread", StringComparison.Ordinal)
                || lower.StartsWith("回复话题", StringComparison.Ordinal))
            {
                return true;
            }
            return false;
        }

        private static bool IsPlaceholderText(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            if (IsThreadReplyPlaceholder(s)) return true;
            foreach (var p in PlaceholderPrefixes)
            {
                if (s.StartsWith(p, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        public static string ExtractChatNameFromPlaceholder(string raw)
        {
            string s = CleanInvisible(raw);
            if (IsThreadReplyPlaceholder(s)) return "";
            foreach (var p in PlaceholderPrefixes)
            {
                if (s.StartsWith(p, StringComparison.OrdinalIgnoreCase))
                {
                    string rest = s.Substring(p.Length).Trim();
                    if (rest.Length > 0 && !IsThreadReplyPlaceholder(rest)) return rest;
                }
            }
            return "";
        }

        public static string ExtractUnsentDraft(string rawValue, string placeholder, string chatName)
        {
            string v = CleanInvisible(rawValue);
            if (v.Length == 0) return "";
            if (IsThreadReplyPlaceholder(v)) return "";
            string ph = CleanInvisible(placeholder);
            if (ph.Length > 0 && string.Equals(v, ph, StringComparison.Ordinal)) return "";
            if (IsPlaceholderText(v))
            {
                string extracted = ExtractChatNameFromPlaceholder(v);
                if (string.IsNullOrEmpty(extracted) || string.IsNullOrEmpty(chatName))
                    return "";
                string cleanChat = CleanInvisible(chatName);
                string cleanExt = extracted.TrimEnd('.', '…').Trim();
                string cleanChatTrim = cleanChat.TrimEnd('.', '…').Trim();
                if (string.Equals(extracted, cleanChat, StringComparison.OrdinalIgnoreCase)
                    || (cleanExt.Length >= 2 && cleanChatTrim.StartsWith(cleanExt, StringComparison.OrdinalIgnoreCase))
                    || (cleanChatTrim.Length >= 2 && cleanExt.StartsWith(cleanChatTrim, StringComparison.OrdinalIgnoreCase)))
                {
                    return "";
                }
            }
            return v;
        }
    }
}
