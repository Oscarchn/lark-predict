using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;

namespace FastUiaBench
{
    internal static class Program
    {
        // Native Windows UIAutomationCore COM interfaces (UIA v3, zero external DLLs!)
        [ComImport, Guid("E22AD333-B25F-460C-83D0-0581107395C9")] // CUIAutomation8
        private class CUIAutomation8 { }

        [ComImport, Guid("FF48DBA4-60EF-4201-AA87-54103EEF594E")] // CUIAutomation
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
            IUIAutomationCondition CreateAndConditionFromArray([MarshalAs(UnmanagedType.LPArray)] IUIAutomationCondition[] conditions);
            IUIAutomationCondition CreateAndConditionFromNativeArray(IntPtr conditions, int conditionCount);
            IUIAutomationCondition CreateOrCondition(IUIAutomationCondition condition1, IUIAutomationCondition condition2);
            IUIAutomationCondition CreateOrConditionFromArray([MarshalAs(UnmanagedType.LPArray)] IUIAutomationCondition[] conditions);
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
        private struct RECT
        {
            public int Left, Top, Right, Bottom;
            public int Width { get { return Right - Left; } }
            public int Height { get { return Bottom - Top; } }
        }

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
        [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        // UIA Constants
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
        private const int UIA_TextControlTypeId = 50020;
        private const int UIA_ImageControlTypeId = 50006;
        private const int UIA_DocumentControlTypeId = 50030;
        private const int UIA_EditControlTypeId = 50004;

        [STAThread]
        private static void Main(string[] args)
        {
            string outPath = args.Length > 0 ? args[0] : Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "bench-report.txt");
            var sb = new StringBuilder();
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
                    if (r.Width >= 200 && r.Height >= 200 && r.Width * r.Height > maxArea)
                    {
                        maxArea = r.Width * r.Height;
                        mainHwnd = hWnd;
                        winRect = r;
                    }
                    return true;
                }, IntPtr.Zero);

                if (mainHwnd == IntPtr.Zero)
                {
                    File.WriteAllText(outPath, "NO_FEISHU", Encoding.UTF8);
                    return;
                }

                // Test A: Native COM CUIAutomation8 FindAllBuildCache!
                var sw = Stopwatch.StartNew();
                IUIAutomation uia;
                try { uia = (IUIAutomation)new CUIAutomation8(); }
                catch { uia = (IUIAutomation)new CUIAutomation(); }

                var root = uia.ElementFromHandle(mainHwnd);
                var condDoc = uia.CreateAndCondition(
                    uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_DocumentControlTypeId),
                    uia.CreatePropertyCondition(UIA_NamePropertyId, "messenger-chat"));
                var chatDoc = root.FindFirst(TreeScope_Children, condDoc);
                long findDocMs = sw.ElapsedMilliseconds;

                if (chatDoc == null)
                {
                    File.WriteAllText(outPath, "NO_CHAT_DOC findMs=" + findDocMs, Encoding.UTF8);
                    return;
                }

                var condVisible = uia.CreatePropertyCondition(UIA_IsOffscreenPropertyId, false);
                var c1 = uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_TextControlTypeId);
                var c2 = uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_ImageControlTypeId);
                var c3 = uia.CreatePropertyCondition(UIA_ControlTypePropertyId, UIA_EditControlTypeId);
                var c4 = uia.CreatePropertyCondition(UIA_IsValuePatternAvailablePropertyId, true);
                var c5 = uia.CreatePropertyCondition(UIA_HasKeyboardFocusPropertyId, true);
                var condInteresting = uia.CreateOrCondition(
                    uia.CreateOrCondition(uia.CreateOrCondition(c1, c2), uia.CreateOrCondition(c3, c4)),
                    c5);
                var finalCond = uia.CreateAndCondition(condVisible, condInteresting);

                var req = uia.CreateCacheRequest();
                req.AddProperty(UIA_ControlTypePropertyId);
                req.AddProperty(UIA_NamePropertyId);
                req.AddProperty(UIA_BoundingRectanglePropertyId);
                req.AddProperty(UIA_HasKeyboardFocusPropertyId);
                req.AddProperty(UIA_ValueValuePropertyId);
                req.TreeScope = TreeScope_Element;
                req.AutomationElementMode = 0; // None (pure cached data, ultra fast!)

                sw.Restart();
                var arr = chatDoc.FindAllBuildCache(TreeScope_Descendants, finalCond, req);
                long query1Ms = sw.ElapsedMilliseconds;
                int count1 = arr != null ? arr.Length : 0;

                // Second call (warm)
                sw.Restart();
                var arr2 = chatDoc.FindAllBuildCache(TreeScope_Descendants, finalCond, req);
                long query2Ms = sw.ElapsedMilliseconds;
                int count2 = arr2 != null ? arr2.Length : 0;

                // Read all cached fields in memory
                sw.Restart();
                int texts = 0, imgs = 0, vals = 0;
                for (int i = 0; i < count2; i++)
                {
                    var el = arr2.GetElement(i);
                    int ct = Convert.ToInt32(el.GetCachedPropertyValue(UIA_ControlTypePropertyId));
                    string name = el.GetCachedPropertyValue(UIA_NamePropertyId) as string ?? "";
                    string val = el.GetCachedPropertyValue(UIA_ValueValuePropertyId) as string ?? "";
                    if (ct == UIA_TextControlTypeId && !string.IsNullOrEmpty(name)) texts++;
                    if (ct == UIA_ImageControlTypeId) imgs++;
                    if (!string.IsNullOrEmpty(val)) vals++;
                }
                long readMs = sw.ElapsedMilliseconds;

                sb.AppendLine("NATIVE_COM_UIA8_BENCHMARK:");
                sb.AppendLine("  findChatDocMs: " + findDocMs);
                sb.AppendLine("  FindAllBuildCache pass1: count=" + count1 + " elapsedMs=" + query1Ms);
                sb.AppendLine("  FindAllBuildCache pass2: count=" + count2 + " elapsedMs=" + query2Ms);
                sb.AppendLine("  InMemoryRead: elapsedMs=" + readMs + " texts=" + texts + " imgs=" + imgs + " vals=" + vals);

                // Also verify we got the input box value & bounding rect cleanly
                for (int i = 0; i < count2; i++)
                {
                    var el = arr2.GetElement(i);
                    string val = el.GetCachedPropertyValue(UIA_ValueValuePropertyId) as string ?? "";
                    bool focus = false;
                    try { focus = Convert.ToBoolean(el.GetCachedPropertyValue(UIA_HasKeyboardFocusPropertyId)); } catch { }
                    if (focus || val.StartsWith("发送给") || val.StartsWith("发消息给") || val.StartsWith("Message "))
                    {
                        double[] b = el.GetCachedPropertyValue(UIA_BoundingRectanglePropertyId) as double[];
                        string rectStr = (b != null && b.Length == 4)
                            ? string.Format("dx={0:F0},dy={1:F0},w={2:F0},h={3:F0}", b[0] - winRect.Left, b[1] - winRect.Top, b[2], b[3])
                            : "empty";
                        int ct = Convert.ToInt32(el.GetCachedPropertyValue(UIA_ControlTypePropertyId));
                        sb.AppendLine(string.Format("  INPUT_CANDIDATE ct={0} focus={1} rect=({2}) valLen={3}", ct, focus, rectStr, val.Length));
                    }
                }
            }
            catch (Exception ex)
            {
                sb.AppendLine("ERR: " + ex);
            }
            File.WriteAllText(outPath, sb.ToString(), new UTF8Encoding(false));
        }
    }
}
