using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Automation;

namespace InspectOwnSetup
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            string outPath = args.Length > 0 ? args[0] : Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "setup-inspect.txt");
            var sb = new StringBuilder();
            try
            {
                var procs = Process.GetProcessesByName("LarkPredictWin");
                sb.AppendLine("LarkPredictWin procs: " + procs.Length);
                foreach (var p in procs)
                {
                    if (p.MainWindowHandle == IntPtr.Zero) continue;
                    var root = AutomationElement.FromHandle(p.MainWindowHandle);
                    sb.AppendLine("WinTitle: " + root.Current.Name);
                    var all = root.FindAll(TreeScope.Descendants, Condition.TrueCondition);
                    for (int i = 0; i < all.Count; i++)
                    {
                        var el = all[i];
                        try
                        {
                            var cur = el.Current;
                            if (cur.IsPassword)
                            {
                                sb.AppendLine("  [PASSWORD_BOX] (redacted)");
                                continue;
                            }
                            string ct = cur.ControlType.ProgrammaticName.Replace("ControlType.", "");
                            string name = (cur.Name ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
                            string val = "";
                            object patObj;
                            if (el.TryGetCurrentPattern(ValuePattern.Pattern, out patObj))
                            {
                                var vp = patObj as ValuePattern;
                                if (vp != null) val = (vp.Current.Value ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
                            }
                            if (ct == "Edit" || ct == "ComboBox" || ct == "Text")
                            {
                                if (!string.IsNullOrEmpty(val) || !string.IsNullOrEmpty(name))
                                {
                                    // Safety guard: never print anything resembling an API key
                                    if (val.StartsWith("sk-") || val.StartsWith("AIza") || val.StartsWith("AQ."))
                                        val = "<REDACTED_KEY len=" + val.Length + ">";
                                    sb.AppendLine(string.Format("  [{0}] name='{1}' val='{2}'", ct, name, val));
                                }
                            }
                        }
                        catch { }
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
