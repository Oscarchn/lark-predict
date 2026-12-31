using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Threading;

namespace LarkPredictWin
{
    /// <summary>
    /// Performs zero-trace suggestion paste into Feishu's input box:
    /// backs up clipboard -> writes suggestion with Win11 clipboard-history exclusion flags -> Ctrl+V -> restores original clipboard.
    /// The paste function itself never sends Enter; immediate-send Enter is issued by the caller
    /// only after AutoSendGuard validation via SendEnterIfForeground.
    /// </summary>
    public static class ClipboardPaster
    {
        private const uint CF_UNICODETEXT = 13;
        private const uint GMEM_MOVEABLE = 0x0002;
        private const uint INPUT_MOUSE = 0;
        private const uint INPUT_KEYBOARD = 1;
        private const uint KEYEVENTF_KEYUP = 0x0002;
        private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        private const uint MOUSEEVENTF_LEFTUP = 0x0004;
        private const ushort VK_CONTROL = 0x11;
        private const ushort VK_V = 0x56;
        private const ushort VK_RETURN = 0x0D;
        private static readonly int[] PasteBreakingModifiers = { 0x12, 0x10, 0x5B, 0x5C }; // Alt, Shift, LWin, RWin

        [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
        [DllImport("user32.dll", SetLastError = true)] private static extern bool CloseClipboard();
        [DllImport("user32.dll", SetLastError = true)] private static extern bool EmptyClipboard();
        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetClipboardData(uint uFormat);
        [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint format);
        [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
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

        private static DispatcherTimer _restoreTimer;
        private static string _savedUnicodeText;
        private static bool _hadSavedText;
        private static uint _writtenSeq;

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

        /// <param name="canPaste">Checked right before Ctrl+V; returning false cancels the paste.</param>
        /// <param name="onFinished">Called once with whether Ctrl+V was really issued.</param>
        public static void PasteIntoFeishu(string text, FeishuChatSnapshot snap, Dispatcher uiDispatcher, Func<bool> canPaste, Action<bool> onFinished, bool preserveCaret = false)
        {
            if (string.IsNullOrEmpty(text))
            {
                onFinished(false);
                return;
            }

            if (_restoreTimer != null)
            {
                _restoreTimer.Stop();
                _restoreTimer = null;
            }

            // 1. Capture existing unicode text (lightweight, avoids holding huge bitmaps)
            _savedUnicodeText = TryReadClipboardUnicode(out _hadSavedText);

            // 2. Write suggestion with Win11 clipboard-history exclusion flags so Win+V stays clean
            if (!TryWriteClipboardHidden(text))
            {
                AppLog.Error("ClipboardPaster: failed to write clipboard");
                onFinished(false);
                return;
            }
            _writtenSeq = GetClipboardSequenceNumber();

            // 3. Ensure Feishu input box has keyboard focus (skip clicking when preserving caret for Tab continuation)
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

            // 4. Send Ctrl+V. Paste itself NEVER sends Enter; guarded send is caller-controlled.
            var pasteTimer = new DispatcherTimer(DispatcherPriority.Send, uiDispatcher)
            {
                Interval = TimeSpan.FromMilliseconds(needClick ? 35 : 15)
            };
            pasteTimer.Tick += (s, e) =>
            {
                pasteTimer.Stop();
                bool targetReady = snap == null || snap.WindowHwnd == IntPtr.Zero || GetForegroundWindow() == snap.WindowHwnd;
                bool issued = targetReady && !IsPasteModifierDown() && canPaste() && SendCtrlV();
                if (!issued)
                {
                    RestoreClipboard();
                    onFinished(false);
                    return;
                }

                // 5. Restore original clipboard after 180ms and release backup reference immediately
                _restoreTimer = new DispatcherTimer(DispatcherPriority.Normal, uiDispatcher)
                {
                    Interval = TimeSpan.FromMilliseconds(180)
                };
                _restoreTimer.Tick += (s2, e2) =>
                {
                    _restoreTimer.Stop();
                    _restoreTimer = null;
                    RestoreClipboard();
                };
                _restoreTimer.Start();
                onFinished(true);
            };
            pasteTimer.Start();
        }

        private static void RestoreClipboard()
        {
            if (GetClipboardSequenceNumber() == _writtenSeq)
            {
                if (_hadSavedText)
                {
                    TryWriteClipboardHidden(_savedUnicodeText ?? "");
                }
                else
                {
                    TryClearClipboard();
                }
            }
            _savedUnicodeText = null;
            _hadSavedText = false;
        }

        private static string TryReadClipboardUnicode(out bool hasText)
        {
            hasText = false;
            for (int attempt = 0; attempt < 5; attempt++)
            {
                if (!OpenClipboard(IntPtr.Zero))
                {
                    Thread.Sleep(10);
                    continue;
                }
                try
                {
                    if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) return null;
                    IntPtr hData = GetClipboardData(CF_UNICODETEXT);
                    if (hData == IntPtr.Zero) return null;
                    IntPtr ptr = GlobalLock(hData);
                    if (ptr == IntPtr.Zero) return null;
                    try
                    {
                        hasText = true;
                        return Marshal.PtrToStringUni(ptr);
                    }
                    finally { GlobalUnlock(hData); }
                }
                finally { CloseClipboard(); }
            }
            return null;
        }

        private static bool TryWriteClipboardHidden(string text)
        {
            for (int attempt = 0; attempt < 6; attempt++)
            {
                if (!OpenClipboard(IntPtr.Zero))
                {
                    Thread.Sleep(12);
                    continue;
                }
                try
                {
                    EmptyClipboard();
                    byte[] bytes = Encoding.Unicode.GetBytes((text ?? "") + "\0");
                    SetGlobalFormat(CF_UNICODETEXT, bytes);

                    // Prevent polluting Windows 11 Win+V clipboard history & cloud sync
                    byte[] dwordZero = BitConverter.GetBytes(0);
                    if (CfExcludeMonitor != 0) SetGlobalFormat(CfExcludeMonitor, dwordZero);
                    if (CfCanIncludeHistory != 0) SetGlobalFormat(CfCanIncludeHistory, dwordZero);
                    if (CfCanUploadCloud != 0) SetGlobalFormat(CfCanUploadCloud, dwordZero);
                    return true;
                }
                finally { CloseClipboard(); }
            }
            return false;
        }

        private static void TryClearClipboard()
        {
            if (!OpenClipboard(IntPtr.Zero)) return;
            try { EmptyClipboard(); }
            finally { CloseClipboard(); }
        }

        private static void SetGlobalFormat(uint format, byte[] data)
        {
            IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)data.Length);
            if (hMem == IntPtr.Zero) return;
            IntPtr ptr = GlobalLock(hMem);
            if (ptr == IntPtr.Zero)
            {
                GlobalFree(hMem);
                return;
            }
            Marshal.Copy(data, 0, ptr, data.Length);
            GlobalUnlock(hMem);
            if (SetClipboardData(format, hMem) == IntPtr.Zero)
            {
                GlobalFree(hMem);
            }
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
