using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;

namespace LarkPredictWin
{
    internal enum ClipboardFormatAction
    {
        Copy,
        CopyMetafile,
        Skip,
        Unsafe
    }

    internal static class ClipboardFormatPolicy
    {
        private const uint CF_BITMAP = 2;
        private const uint CF_METAFILEPICT = 3;
        private const uint CF_DIB = 8;
        private const uint CF_PALETTE = 9;
        private const uint CF_ENHMETAFILE = 14;
        private const uint CF_HDROP = 15;
        private const uint CF_DIBV5 = 17;

        /// <summary>
        /// Skip = Windows or the pasting app rebuilds it from a format that is copied. Unsafe = it would be lost.
        /// </summary>
        public static ClipboardFormatAction Decide(uint format, string name, ICollection<uint> available)
        {
            switch (format)
            {
                case CF_BITMAP:
                case CF_PALETTE:
                    return available.Contains(CF_DIB) || available.Contains(CF_DIBV5) ? ClipboardFormatAction.Skip : ClipboardFormatAction.Unsafe;
                case CF_METAFILEPICT:
                    return available.Contains(CF_ENHMETAFILE) ? ClipboardFormatAction.Skip : ClipboardFormatAction.Unsafe;
                case CF_ENHMETAFILE:
                    return ClipboardFormatAction.CopyMetafile;
            }
            // Owner-drawn, app-private and GDI object ranges only mean something to the app that put them there
            if (format >= 0x80 && format < 0xC000) return ClipboardFormatAction.Unsafe;

            switch (name ?? "")
            {
                case "DataObject":
                case "Ole Private Data":
                    return ClipboardFormatAction.Skip; // Pointer to the live OLE source; the data itself is in the other formats
                case "FileContents":
                    return available.Contains(CF_HDROP) ? ClipboardFormatAction.Skip : ClipboardFormatAction.Unsafe;
            }
            return ClipboardFormatAction.Copy;
        }
    }

    /// <summary>
    /// Our own copy of everything that was on the clipboard. Its handles are only touched on the clipboard thread.
    /// </summary>
    public sealed class ClipboardBackup
    {
        internal readonly List<KeyValuePair<uint, IntPtr>> Items = new List<KeyValuePair<uint, IntPtr>>();
        internal uint Sequence;
        internal string Problem = "failed";
        private volatile bool _isReady;

        public bool IsReady { get { return _isReady; } }
        internal bool IsSafe { get { return _isReady && Problem.Length == 0; } }
        internal void MarkReady() { _isReady = true; }
    }

    /// <summary>
    /// Performs zero-trace suggestion paste into Feishu's input box:
    /// backs up clipboard -> writes suggestion with Win11 clipboard-history exclusion flags -> Ctrl+V -> restores original clipboard.
    /// When the clipboard holds something that cannot be backed up, the text is typed and the clipboard is left alone.
    /// All clipboard calls run on one background thread: a slow or hung clipboard owner must not freeze the UI thread and its input hooks.
    /// The paste function itself never sends Enter; immediate-send Enter is issued by the caller
    /// only after AutoSendGuard validation via SendEnterIfForeground.
    /// </summary>
    public static class ClipboardPaster
    {
        private const uint CF_UNICODETEXT = 13;
        private const uint CF_ENHMETAFILE = 14;
        private const uint GMEM_MOVEABLE = 0x0002;
        private const uint INPUT_MOUSE = 0;
        private const uint INPUT_KEYBOARD = 1;
        private const uint KEYEVENTF_KEYUP = 0x0002;
        private const uint KEYEVENTF_UNICODE = 0x0004;
        private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        private const uint MOUSEEVENTF_LEFTUP = 0x0004;
        private const ushort VK_CONTROL = 0x11;
        private const ushort VK_V = 0x56;
        private const ushort VK_RETURN = 0x0D;
        private static readonly int[] PasteBreakingModifiers = { 0x12, 0x10, 0x5B, 0x5C }; // Alt, Shift, LWin, RWin
        public const int BackupTimeoutMs = 600;
        private const long MaxBackupBytes = 400L * 1024 * 1024; // An 8K screenshot in both DIB formats is about 265 MB
        private const int WriteTimeoutMs = 400; // Emptying the clipboard waits for its previous owner, which may be hung
        private const int RestoreDelayMs = 180;

        [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
        [DllImport("user32.dll", SetLastError = true)] private static extern bool CloseClipboard();
        [DllImport("user32.dll", SetLastError = true)] private static extern bool EmptyClipboard();
        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetClipboardData(uint uFormat);
        [DllImport("user32.dll", SetLastError = true)] private static extern uint EnumClipboardFormats(uint format);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClipboardFormatName(uint format, StringBuilder lpszFormatName, int cchMaxCount);
        [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint format);
        [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
        [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CopyEnhMetaFile(IntPtr hEnh, string lpFileName);
        [DllImport("gdi32.dll")] private static extern bool DeleteEnhMetaFile(IntPtr hEnh);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern UIntPtr GlobalSize(IntPtr hMem);
        [DllImport("kernel32.dll", EntryPoint = "RtlMoveMemory")] private static extern void CopyMemory(IntPtr dest, IntPtr src, UIntPtr count);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint RegisterClipboardFormat(string lpszFormat);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalLock(IntPtr hMem);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GlobalUnlock(IntPtr hMem);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalFree(IntPtr hMem);
        [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT lpPoint);
        [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
        [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT { public int X, Y; }

        [StructLayout(LayoutKind.Sequential)]
        private struct INPUT
        {
            public uint type;
            public InputUnion U;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct InputUnion
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MOUSEINPUT
        {
            public int dx, dy;
            public uint mouseData, dwFlags, time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KEYBDINPUT
        {
            public ushort wVk, wScan;
            public uint dwFlags, time;
            public IntPtr dwExtraInfo;
        }

        private static readonly uint CfExcludeMonitor = RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
        private static readonly uint CfCanIncludeHistory = RegisterClipboardFormat("CanIncludeInClipboardHistory");
        private static readonly uint CfCanUploadCloud = RegisterClipboardFormat("CanUploadToCloudClipboard");

        private static readonly BlockingCollection<Action> ClipboardJobs = StartClipboardThread();

        // Written along with our text. It is gone as soon as another app puts something on the clipboard
        private static readonly uint CfOwnTextMarker = RegisterClipboardFormat("LarkPredictTemporaryText");

        // Clipboard thread only: what our text replaced
        private static ClipboardBackup _replaced;

        /// <summary>
        /// True while a held modifier would turn the injected Ctrl+V into another chord (e.g. Ctrl+Alt+V, which Chromium ignores).
        /// </summary>
        public static bool IsPasteModifierDown()
        {
            return PasteBreakingModifiers.Any(vk => (GetAsyncKeyState(vk) & 0x8000) != 0);
        }

        /// <summary>
        /// Once Alt+digit is swallowed, the target app sees Alt pressed and released alone, which opens its menu.
        /// A Ctrl tap in between prevents that (unassigned keys such as 0xE8 are ignored by some UI frameworks).
        /// </summary>
        public static void SendMenuMaskKey()
        {
            SendKeys(KeyInput(VK_CONTROL, false), KeyInput(VK_CONTROL, true));
        }

        /// <summary>
        /// Starts copying the current clipboard. Pass the result to PasteIntoFeishu or Release.
        /// </summary>
        public static ClipboardBackup BeginBackup()
        {
            var backup = new ClipboardBackup();
            ClipboardJobs.Add(() => Capture(backup));
            return backup;
        }

        public static void Release(ClipboardBackup backup)
        {
            ClipboardJobs.Add(() =>
            {
                if (ReferenceEquals(backup, _replaced)) RestoreReplaced();
                else FreeItems(backup);
            });
        }

        /// <param name="canPaste">Checked right before the text goes in; returning false cancels the paste.</param>
        /// <param name="onFinished">Called once with whether the text was really sent to Feishu.</param>
        public static void PasteIntoFeishu(string text, ClipboardBackup backup, FeishuChatSnapshot snap, Dispatcher uiDispatcher, Func<bool> canPaste, Action<bool> onFinished, bool preserveCaret = false)
        {
            if (string.IsNullOrEmpty(text))
            {
                Release(backup);
                onFinished(false);
                return;
            }

            Action<string> typeInstead = reason =>
            {
                Release(backup);
                AppLog.Info("Typing instead of pasting, clipboard left alone: " + reason);
                SendWhenFocused(snap, uiDispatcher, canPaste, () => SendText(text), onFinished, preserveCaret);
            };
            if (!backup.IsSafe)
            {
                typeInstead(backup.IsReady ? backup.Problem : "backup_timeout");
                return;
            }

            bool decided = false;
            var writeTimeout = new DispatcherTimer(DispatcherPriority.Send, uiDispatcher)
            {
                Interval = TimeSpan.FromMilliseconds(WriteTimeoutMs)
            };
            writeTimeout.Tick += (s, e) =>
            {
                writeTimeout.Stop();
                decided = true;
                typeInstead("write_timeout"); // A late write is undone by the queued Release
            };
            writeTimeout.Start();

            ClipboardJobs.Add(() =>
            {
                bool written = ReplaceWithText(backup, text);
                uiDispatcher.BeginInvoke(DispatcherPriority.Send, new Action(() =>
                {
                    writeTimeout.Stop();
                    if (decided) return;
                    if (!written)
                    {
                        typeInstead("clipboard_changed_or_busy");
                        return;
                    }
                    SendWhenFocused(snap, uiDispatcher, canPaste, SendCtrlV, issued =>
                    {
                        if (issued) RestoreAfterPaste(backup);
                        else Release(backup);
                        onFinished(issued);
                    }, preserveCaret);
                }));
            });
        }

        // Neither pasting nor typing ever sends Enter; guarded send is caller-controlled.
        private static void SendWhenFocused(FeishuChatSnapshot snap, Dispatcher uiDispatcher, Func<bool> canSend, Func<bool> send, Action<bool> onFinished, bool preserveCaret)
        {
            // Cancelled while the clipboard was busy: activating Feishu now would pull the user out of another app
            if (!canSend())
            {
                onFinished(false);
                return;
            }

            // Skip clicking when preserving caret for Tab continuation
            bool needClick = !preserveCaret && snap != null && snap.HasInputBox && !snap.IsInputFocused;
            if (snap != null && snap.WindowHwnd != IntPtr.Zero)
            {
                SetForegroundWindow(snap.WindowHwnd);
            }

            if (needClick)
            {
                POINT oldPos;
                GetCursorPos(out oldPos);
                int clickX = snap.InputLeft + Math.Min(120, Math.Max(20, snap.InputWidth / 3));
                int clickY = snap.InputTop + Math.Max(8, snap.InputHeight / 2);
                SetCursorPos(clickX, clickY);
                SendLeftClick();
                Thread.Sleep(25);
                SetCursorPos(oldPos.X, oldPos.Y);
            }

            var sendTimer = new DispatcherTimer(DispatcherPriority.Send, uiDispatcher)
            {
                Interval = TimeSpan.FromMilliseconds(needClick ? 35 : 15)
            };
            sendTimer.Tick += (s, e) =>
            {
                sendTimer.Stop();
                bool targetReady = snap == null || snap.WindowHwnd == IntPtr.Zero || GetForegroundWindow() == snap.WindowHwnd;
                onFinished(targetReady && !IsPasteModifierDown() && canSend() && send());
            };
            sendTimer.Start();
        }

        private static BlockingCollection<Action> StartClipboardThread()
        {
            var jobs = new BlockingCollection<Action>();
            var thread = new Thread(() =>
            {
                foreach (var job in jobs.GetConsumingEnumerable())
                {
                    try { job(); }
                    catch (Exception ex) { AppLog.Error("Clipboard job failed: " + ex.Message); }
                }
            });
            thread.IsBackground = true;
            thread.Name = "Clipboard";
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
            return jobs;
        }

        private static bool TryOpenClipboard(int attempts, int delayMs)
        {
            for (int attempt = 0; attempt < attempts; attempt++)
            {
                if (attempt > 0) Thread.Sleep(delayMs);
                if (OpenClipboard(IntPtr.Zero)) return true;
            }
            return false;
        }

        private static void Capture(ClipboardBackup backup)
        {
            try
            {
                if (_replaced != null)
                {
                    // Our own text from the previous paste is still there: take over the content it replaced
                    uint sequence = GetClipboardSequenceNumber();
                    if (IsClipboardFormatAvailable(CfOwnTextMarker))
                    {
                        backup.Items.AddRange(_replaced.Items);
                        _replaced.Items.Clear();
                        _replaced = backup;
                        backup.Sequence = sequence;
                        backup.Problem = "";
                        return;
                    }
                    FreeItems(_replaced);
                    _replaced = null;
                }

                var sw = Stopwatch.StartNew();
                long bytes = 0;
                if (!TryOpenClipboard(10, 15)) backup.Problem = "clipboard_busy";
                else
                {
                    try
                    {
                        backup.Problem = CopyAllFormats(backup.Items, out bytes);
                        // Read last: rendering a delayed format raises the number
                        backup.Sequence = GetClipboardSequenceNumber();
                    }
                    finally { CloseClipboard(); }
                }
                if (backup.Problem.Length > 0) FreeItems(backup);
                AppLog.Info("Clipboard backup formats=" + backup.Items.Count + " bytes=" + bytes + " ms=" + sw.ElapsedMilliseconds
                    + (backup.Problem.Length > 0 ? " problem=" + backup.Problem : ""));
            }
            finally { backup.MarkReady(); }
        }

        private static string CopyAllFormats(List<KeyValuePair<uint, IntPtr>> items, out long bytes)
        {
            bytes = 0;
            var formats = new List<uint>();
            for (uint f = EnumClipboardFormats(0); f != 0; f = EnumClipboardFormats(f)) formats.Add(f);

            var actions = new List<ClipboardFormatAction>();
            foreach (uint format in formats)
            {
                var action = ClipboardFormatPolicy.Decide(format, FormatName(format), formats);
                if (action == ClipboardFormatAction.Unsafe) return "format_" + format;
                actions.Add(action);
            }

            for (int i = 0; i < formats.Count; i++)
            {
                if (actions[i] == ClipboardFormatAction.Skip) continue;
                IntPtr source = GetClipboardData(formats[i]);
                IntPtr copy = IntPtr.Zero;
                if (source != IntPtr.Zero)
                {
                    copy = actions[i] == ClipboardFormatAction.CopyMetafile
                        ? CopyEnhMetaFile(source, null)
                        : CopyGlobal(source, MaxBackupBytes - bytes, ref bytes);
                }
                if (copy == IntPtr.Zero) return "unreadable_format_" + formats[i];
                items.Add(new KeyValuePair<uint, IntPtr>(formats[i], copy));
            }
            return "";
        }

        private static string FormatName(uint format)
        {
            if (format < 0xC000) return "";
            var sb = new StringBuilder(256);
            return GetClipboardFormatName(format, sb, sb.Capacity) > 0 ? sb.ToString() : "";
        }

        private static IntPtr CopyGlobal(IntPtr source, long maxBytes, ref long totalBytes)
        {
            UIntPtr size = GlobalSize(source);
            if (size == UIntPtr.Zero || size.ToUInt64() > (ulong)maxBytes) return IntPtr.Zero;
            IntPtr from = GlobalLock(source);
            if (from == IntPtr.Zero) return IntPtr.Zero;
            try
            {
                IntPtr copy = GlobalAlloc(GMEM_MOVEABLE, size);
                if (copy == IntPtr.Zero) return IntPtr.Zero;
                IntPtr to = GlobalLock(copy);
                if (to == IntPtr.Zero)
                {
                    GlobalFree(copy);
                    return IntPtr.Zero;
                }
                CopyMemory(to, from, size);
                GlobalUnlock(copy);
                totalBytes += (long)size.ToUInt64();
                return copy;
            }
            finally { GlobalUnlock(source); }
        }

        private static void FreeItems(ClipboardBackup backup)
        {
            foreach (var item in backup.Items) FreeItem(item);
            backup.Items.Clear();
        }

        private static void FreeItem(KeyValuePair<uint, IntPtr> item)
        {
            if (item.Key == CF_ENHMETAFILE) DeleteEnhMetaFile(item.Value);
            else GlobalFree(item.Value);
        }

        private static bool ReplaceWithText(ClipboardBackup backup, string text)
        {
            if (!TryOpenClipboard(6, 12)) return false;
            bool written;
            try
            {
                if (GetClipboardSequenceNumber() != backup.Sequence) return false;
                EmptyClipboard();
                _replaced = backup;
                written = SetGlobalFormat(CF_UNICODETEXT, Encoding.Unicode.GetBytes(text + "\0"));
                SetGlobalFormat(CfOwnTextMarker, BitConverter.GetBytes(0));
                AddHistoryExclusion(null);
            }
            finally { CloseClipboard(); }
            return written;
        }

        private static void RestoreAfterPaste(ClipboardBackup backup)
        {
            Task.Delay(RestoreDelayMs).ContinueWith(t => ClipboardJobs.Add(() =>
            {
                if (ReferenceEquals(backup, _replaced)) RestoreReplaced();
            }));
        }

        private static void RestoreReplaced()
        {
            var backup = _replaced;
            _replaced = null;
            if (!TryOpenClipboard(80, 25))
            {
                AppLog.Error("Clipboard restore failed: clipboard_busy");
                FreeItems(backup);
                return;
            }
            try
            {
                if (!IsClipboardFormatAvailable(CfOwnTextMarker))
                {
                    FreeItems(backup);
                    return;
                }
                EmptyClipboard();
                foreach (var item in backup.Items)
                {
                    // On success Windows owns the handle
                    if (SetClipboardData(item.Key, item.Value) != IntPtr.Zero) continue;
                    AppLog.Error("Clipboard restore failed for format " + item.Key + " err=" + Marshal.GetLastWin32Error());
                    FreeItem(item);
                }
                if (backup.Items.Count > 0) AddHistoryExclusion(backup);
                backup.Items.Clear();
            }
            finally { CloseClipboard(); }
        }

        // Keeps our writes out of Windows 11 Win+V clipboard history & cloud sync
        private static void AddHistoryExclusion(ClipboardBackup restored)
        {
            foreach (uint format in new[] { CfExcludeMonitor, CfCanIncludeHistory, CfCanUploadCloud })
            {
                if (format == 0 || (restored != null && restored.Items.Any(i => i.Key == format))) continue;
                SetGlobalFormat(format, BitConverter.GetBytes(0));
            }
        }

        private static bool SetGlobalFormat(uint format, byte[] data)
        {
            IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)data.Length);
            if (hMem == IntPtr.Zero) return false;
            IntPtr ptr = GlobalLock(hMem);
            if (ptr == IntPtr.Zero)
            {
                GlobalFree(hMem);
                return false;
            }
            Marshal.Copy(data, 0, ptr, data.Length);
            GlobalUnlock(hMem);
            if (SetClipboardData(format, hMem) != IntPtr.Zero) return true;
            GlobalFree(hMem);
            return false;
        }

        private static void SendLeftClick()
        {
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_MOUSE;
            inputs[0].U.mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
            inputs[1].type = INPUT_MOUSE;
            inputs[1].U.mi.dwFlags = MOUSEEVENTF_LEFTUP;
            SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT)));
        }

        public static bool SendEnterIfForeground(IntPtr feishuHwnd)
        {
            if (feishuHwnd == IntPtr.Zero) return false;
            if (GetForegroundWindow() != feishuHwnd) return false;
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_KEYBOARD;
            inputs[0].U.ki.wVk = VK_RETURN;
            inputs[1].type = INPUT_KEYBOARD;
            inputs[1].U.ki.wVk = VK_RETURN;
            inputs[1].U.ki.dwFlags = KEYEVENTF_KEYUP;
            return SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT))) == 2;
        }

        private static bool SendCtrlV()
        {
            return SendKeys(KeyInput(VK_CONTROL, false), KeyInput(VK_V, false), KeyInput(VK_V, true), KeyInput(VK_CONTROL, true));
        }

        private static bool SendText(string text)
        {
            var inputs = new List<INPUT>();
            foreach (char c in ToTypableText(text))
            {
                var input = new INPUT { type = INPUT_KEYBOARD };
                input.U.ki.wScan = c;
                input.U.ki.dwFlags = KEYEVENTF_UNICODE;
                inputs.Add(input);
                input.U.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
                inputs.Add(input);
            }
            return SendKeys(inputs.ToArray());
        }

        /// <summary>
        /// A typed line break acts like Enter and would send the message, and a typed tab would move the focus.
        /// </summary>
        internal static string ToTypableText(string text)
        {
            return new string((text ?? "").Replace("\r\n", "\n")
                .Select(c => char.IsControl(c) || c == '\u2028' || c == '\u2029' ? ' ' : c).ToArray());
        }

        private static INPUT KeyInput(ushort vk, bool keyUp)
        {
            var input = new INPUT { type = INPUT_KEYBOARD };
            input.U.ki.wVk = vk;
            if (keyUp) input.U.ki.dwFlags = KEYEVENTF_KEYUP;
            return input;
        }

        private static bool SendKeys(params INPUT[] inputs)
        {
            return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT))) == inputs.Length;
        }
    }

    /// <summary>
    /// Low-level keyboard & mouse hook:
    /// - Intercepts Alt+1/2/3 (adopt), Esc (dismiss), Ctrl+Alt+P (manual trigger) ONLY when Feishu is foreground.
    /// - Notifies on left mouse up inside Feishu for instant chat-switch detection.
    /// </summary>
    public sealed class GlobalInputHook : IDisposable
    {
        private const int WH_KEYBOARD_LL = 13;
        private const int WH_MOUSE_LL = 14;
        private const int WM_KEYDOWN = 0x0100;
        private const int WM_KEYUP = 0x0101;
        private const int WM_SYSKEYDOWN = 0x0104;
        private const int WM_SYSKEYUP = 0x0105;
        private const int WM_LBUTTONUP = 0x0202;

        private const int VK_BACK = 0x08;
        private const int VK_TAB = 0x09;
        private const int VK_RETURN = 0x0D;
        private const int VK_SHIFT = 0x10;
        private const int VK_CONTROL = 0x11;
        private const int VK_MENU = 0x12; // Alt
        private const int VK_ESCAPE = 0x1B;
        private const int VK_SPACE = 0x20;
        private const int VK_DELETE = 0x2E;
        private const int VK_1 = 0x31;
        private const int VK_2 = 0x32;
        private const int VK_3 = 0x33;
        private const int VK_P = 0x50;
        private const int VK_PROCESSKEY = 0xE5; // Chinese/CJK IME input key
        private const uint LLKHF_INJECTED = 0x10;
        private const int MaxKeyRepeatGapMs = 1100; // Longest Windows repeat delay is 1s; a missed key-up then expires by itself

        private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        private struct KBDLLHOOKSTRUCT
        {
            public uint vkCode, scanCode, flags, time;
            public IntPtr dwExtraInfo;
        }

        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);
        [DllImport("user32.dll", SetLastError = true)] private static extern bool UnhookWindowsHookEx(IntPtr hhk);
        [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string lpModuleName);
        [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);

        private IntPtr _kbHook = IntPtr.Zero;
        private IntPtr _mouseHook = IntPtr.Zero;
        private readonly HookProc _kbProc;
        private readonly HookProc _mouseProc;
        private readonly Dispatcher _dispatcher;
        private int _heldAdoptVk;
        private int _heldAdoptTick;

        public volatile bool IsFeishuFrontmost;
        public volatile bool IsOverlayVisible;
        public volatile bool IsContinuationVisible;
        public volatile int SuggestionCount;

        public event Action<int, bool> OnAdoptIndex;
        public event Action OnAcceptContinuation;
        public event Action OnDismiss;
        public event Action OnManualTrigger;
        public event Action OnFeishuMouseClick;
        public event Action OnFeishuEnterPressed;
        public event Action OnFeishuTypingKey;

        public GlobalInputHook(Dispatcher dispatcher)
        {
            _dispatcher = dispatcher;
            _kbProc = KeyboardCallback;
            _mouseProc = MouseCallback;
        }

        public void Start()
        {
            using (var proc = Process.GetCurrentProcess())
            using (var mod = proc.MainModule)
            {
                IntPtr hMod = GetModuleHandle(mod.ModuleName);
                _kbHook = SetWindowsHookEx(WH_KEYBOARD_LL, _kbProc, hMod, 0);
                _mouseHook = SetWindowsHookEx(WH_MOUSE_LL, _mouseProc, hMod, 0);
            }
            AppLog.Info("GlobalInputHook started kb=" + (_kbHook != IntPtr.Zero) + " mouse=" + (_mouseHook != IntPtr.Zero));
        }

        internal static bool IsHeldKeyRepeat(int vk, int heldVk, int nowTick, int heldTick)
        {
            return heldVk != 0 && vk == heldVk && unchecked(nowTick - heldTick) < MaxKeyRepeatGapMs;
        }

        private IntPtr KeyboardCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0 && IsFeishuFrontmost)
            {
                int msg = wParam.ToInt32();
                if ((msg == WM_KEYUP || msg == WM_SYSKEYUP) && _heldAdoptVk != 0 && Marshal.ReadInt32(lParam) == _heldAdoptVk)
                {
                    _heldAdoptVk = 0;
                }
                if (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN)
                {
                    var info = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
                    int vk = (int)info.vkCode;

                    // Auto-repeat of an adopted digit: would adopt again, or type "111" if Alt is released first
                    if (IsHeldKeyRepeat(vk, _heldAdoptVk, Environment.TickCount, _heldAdoptTick))
                    {
                        _heldAdoptTick = Environment.TickCount;
                        return (IntPtr)1;
                    }

                    bool isInjected = (info.flags & LLKHF_INJECTED) != 0;
                    bool ctrl = (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0;
                    bool alt = (GetAsyncKeyState(VK_MENU) & 0x8000) != 0;
                    bool shift = (GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0;

                    // Plain Enter inside Feishu -> notify coordinator for zero-lark-cli ground-truth send reconciliation (never intercepts!)
                    if (!ctrl && !alt && !shift && vk == VK_RETURN)
                    {
                        _dispatcher.BeginInvoke(new Action(() => { var h = OnFeishuEnterPressed; if (h != null) h(); }));
                    }

                    // Ctrl+Alt+P -> Manual Trigger
                    if (ctrl && alt && vk == VK_P)
                    {
                        _dispatcher.BeginInvoke(new Action(() => { var h = OnManualTrigger; if (h != null) h(); }));
                        return (IntPtr)1;
                    }

                    if (IsOverlayVisible)
                    {
                        if (!ctrl && !alt && vk == VK_ESCAPE)
                        {
                            _dispatcher.BeginInvoke(new Action(() => { var h = OnDismiss; if (h != null) h(); }));
                            return (IntPtr)1;
                        }
                        if (IsContinuationVisible && !ctrl && !alt && !shift && vk == VK_TAB)
                        {
                            _dispatcher.BeginInvoke(new Action(() => { var h = OnAcceptContinuation; if (h != null) h(); }));
                            return (IntPtr)1;
                        }
                        if (alt && !ctrl && (vk == VK_1 || vk == VK_2 || vk == VK_3))
                        {
                            int idx = vk - VK_1;
                            if (idx < SuggestionCount)
                            {
                                _heldAdoptVk = vk;
                                _heldAdoptTick = Environment.TickCount;
                                ClipboardPaster.SendMenuMaskKey();
                                _dispatcher.BeginInvoke(new Action(() => { var h = OnAdoptIndex; if (h != null) h(idx, shift); }));
                                return (IntPtr)1;
                            }
                        }
                    }

                    // Regular user typing keys (including CJK IME VK_PROCESSKEY) -> notify for Tab continuation timer (never intercepts!)
                    if (!isInjected && !ctrl && !alt && IsRegularTypingVk(vk))
                    {
                        _dispatcher.BeginInvoke(new Action(() => { var h = OnFeishuTypingKey; if (h != null) h(); }));
                    }
                }
            }
            return CallNextHookEx(_kbHook, nCode, wParam, lParam);
        }

        private static bool IsRegularTypingVk(int vk)
        {
            if (vk == VK_PROCESSKEY || vk == VK_SPACE || vk == VK_BACK || vk == VK_DELETE) return true;
            if (vk >= 0x30 && vk <= 0x5A) return true; // 0-9, A-Z
            if (vk >= 0x60 && vk <= 0x6F) return true; // Numpad
            if (vk >= 0xBA && vk <= 0xDF) return true; // OEM punctuation
            return false;
        }

        private IntPtr MouseCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0 && IsFeishuFrontmost && wParam.ToInt32() == WM_LBUTTONUP)
            {
                var h = OnFeishuMouseClick;
                if (h != null) h();
            }
            return CallNextHookEx(_mouseHook, nCode, wParam, lParam);
        }

        public void Dispose()
        {
            if (_kbHook != IntPtr.Zero) { UnhookWindowsHookEx(_kbHook); _kbHook = IntPtr.Zero; }
            if (_mouseHook != IntPtr.Zero) { UnhookWindowsHookEx(_mouseHook); _mouseHook = IntPtr.Zero; }
        }
    }
}
