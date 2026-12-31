using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace LarkPredictWin
{
    public static class AppMeta
    {
        public const string Version = "0.2.4";
#if INTERNAL_ALPHA
        public const string BuildFlavor = "Internal";
        public const bool HasInternalPreset = true;
#else
        public const string BuildFlavor = "Standard";
        public const bool HasInternalPreset = false;
#endif
    }

    public sealed class ProviderPreset
    {
        public string Id { get; set; }
        public string DisplayName { get; set; }
        public string Kind { get; set; } // "gemini" | "openai"
        public string DefaultBaseUrl { get; set; }
        public string DefaultModel { get; set; }
        public string DefaultExpertModel { get; set; }
        public string[] SuggestedModels { get; set; }
        public bool SupportsVision { get; set; }
        public string KeyHint { get; set; }
    }

    public static class ProviderCatalog
    {
        public static readonly ProviderPreset[] Presets = new[]
        {
#if INTERNAL_ALPHA
            new ProviderPreset
            {
                Id = "company_gateway",
                DisplayName = "公司内部 AI 网关（推荐）",
                Kind = "openai",
                DefaultBaseUrl = "https://internal-ai-gateway.example.com/openai/v1",
                DefaultModel = "deepseek-v4.1-flash",
                DefaultExpertModel = "qwen4-max",
                SuggestedModels = new[] { "deepseek-v4.1-flash", "gemini-3.8-flash", "qwen4-max", "gpt-6.1-sol" },
                SupportsVision = true,
                KeyHint = "粘贴你的内部 AI 网关 API Key，点右侧「测试连接」亮绿灯即可"
            },
#endif
            new ProviderPreset
            {
                Id = "deepseek",
                DisplayName = "DeepSeek 深度求索",
                Kind = "openai",
                DefaultBaseUrl = "https://api.deepseek.com/v1",
                DefaultModel = "deepseek-chat",
                DefaultExpertModel = "deepseek-reasoner",
                SuggestedModels = new[] { "deepseek-chat", "deepseek-reasoner" },
                SupportsVision = false,
                KeyHint = "sk-..."
            },
            new ProviderPreset
            {
                Id = "volcengine",
                DisplayName = "豆包 · 火山方舟 (Volcengine Ark)",
                Kind = "openai",
                DefaultBaseUrl = "https://ark.cn-beijing.volces.com/api/v3",
                DefaultModel = "doubao-1-5-pro-32k-250115",
                DefaultExpertModel = "",
                SuggestedModels = new[] { "doubao-1-5-pro-32k-250115", "doubao-1-5-lite-32k-250115", "doubao-1-5-vision-pro-32k-250115" },
                SupportsVision = true,
                KeyHint = "火山方舟 API Key（模型可填推理接入点 ep-...）"
            },
            new ProviderPreset
            {
                Id = "dashscope",
                DisplayName = "通义千问 (阿里云百炼)",
                Kind = "openai",
                DefaultBaseUrl = "https://dashscope.aliyuncs.com/compatible-mode/v1",
                DefaultModel = "qwen-plus",
                DefaultExpertModel = "qwen-max",
                SuggestedModels = new[] { "qwen-turbo", "qwen-plus", "qwen-max", "qwen-vl-max" },
                SupportsVision = true,
                KeyHint = "sk-..."
            },
            new ProviderPreset
            {
                Id = "gemini",
                DisplayName = "Google Gemini",
                Kind = "gemini",
                DefaultBaseUrl = "https://generativelanguage.googleapis.com/v1beta",
                DefaultModel = "gemini-3.5-flash-lite",
                DefaultExpertModel = "gemini-4-neon",
                SuggestedModels = new[] { "gemini-4-hydrogen", "gemini-3.5-flash-lite", "gemini-4-neon", "gemini-2.5-flash", "gemini-2.5-pro" },
                SupportsVision = true,
                KeyHint = "AIza... 或 AQ...."
            },
            new ProviderPreset
            {
                Id = "openai",
                DisplayName = "OpenAI",
                Kind = "openai",
                DefaultBaseUrl = "https://api.openai.com/v1",
                DefaultModel = "gpt-4.1-mini",
                DefaultExpertModel = "gpt-4o",
                SuggestedModels = new[] { "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4o-mini", "gpt-4o", "o3-mini" },
                SupportsVision = true,
                KeyHint = "sk-proj-... 或 sk-..."
            },
            new ProviderPreset
            {
                Id = "moonshot",
                DisplayName = "Kimi (Moonshot)",
                Kind = "openai",
                DefaultBaseUrl = "https://api.moonshot.cn/v1",
                DefaultModel = "moonshot-v1-8k",
                DefaultExpertModel = "",
                SuggestedModels = new[] { "moonshot-v1-8k", "kimi-k2-0711-preview" },
                SupportsVision = false,
                KeyHint = "sk-..."
            },
            new ProviderPreset
            {
                Id = "openrouter",
                DisplayName = "OpenRouter 聚合",
                Kind = "openai",
                DefaultBaseUrl = "https://openrouter.ai/api/v1",
                DefaultModel = "google/gemini-2.5-flash",
                DefaultExpertModel = "",
                SuggestedModels = new[] { "google/gemini-2.5-flash", "openai/gpt-4o-mini", "deepseek/deepseek-chat-v3-0324", "anthropic/claude-3.5-haiku" },
                SupportsVision = true,
                KeyHint = "sk-or-v1-..."
            },
            new ProviderPreset
            {
                Id = "custom",
                DisplayName = "自定义 OpenAI 兼容接口（含本地 Ollama）",
                Kind = "openai",
                DefaultBaseUrl = "http://127.0.0.1:11434/v1",
                DefaultModel = "qwen2.5:7b",
                DefaultExpertModel = "",
                SuggestedModels = new[] { "qwen2.5:7b", "deepseek-chat", "gpt-4o-mini" },
                SupportsVision = false,
                KeyHint = "本地 Ollama 可留空，云端/内网接口请填 API Key"
            }
        };

        public static ProviderPreset FindById(string id)
        {
            return Presets.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase)) ?? Presets[0];
        }

        public static bool ModelLikelySupportsVision(string providerId, string model)
        {
            var preset = FindById(providerId);
            string m = (model ?? "").Trim().ToLowerInvariant();
            if (m.Contains("deepseek") && !m.Contains("vl") && !m.Contains("vision")) return false;
            if (m.Contains("moonshot") && !m.Contains("vision")) return false;
            if (m.Contains("vision") || m.Contains("-vl") || m.Contains("gemini") || m.Contains("gpt-4o") || m.Contains("gpt-4.1") || m.Contains("gpt-6") || m.Contains("claude-3"))
                return true;
            return preset.SupportsVision || string.Equals(providerId, "custom", StringComparison.OrdinalIgnoreCase);
        }
    }

    public enum AutoSendDecision { Wait, Send, Abort }

    public static class AutoSendGuard
    {
        public static bool ShouldSend(string adoptAction, bool shiftHeld)
        {
            return string.Equals(adoptAction, "send", StringComparison.Ordinal) && !shiftHeld;
        }

        public static AutoSendDecision Decide(string draftAfterPaste, string pastedText)
        {
            string pasted = FeishuUiaReader.CleanInvisible(pastedText ?? "").Trim();
            if (pasted.Length == 0) return AutoSendDecision.Abort;
            if (draftAfterPaste == null) return AutoSendDecision.Wait;
            string draft = FeishuUiaReader.CleanInvisible(draftAfterPaste).Trim();
            if (draft.Length == 0) return AutoSendDecision.Wait;
            return string.Equals(draft, pasted, StringComparison.Ordinal) ? AutoSendDecision.Send : AutoSendDecision.Abort;
        }
    }

    public sealed class AppConfig
    {
        public string ProviderId { get; set; }
        public string ProviderKind { get; set; } // "gemini" | "openai"
        public string BaseUrl { get; set; }
        public string Model { get; set; }
        public string ProxyUrl { get; set; }
        public string UserDisplayName { get; set; }
        public string UserRoleContext { get; set; }
        public List<string> StyleSamples { get; set; }
        public bool Enabled { get; set; }
        public bool MockMode { get; set; }
        public bool WhitelistOnly { get; set; }
        public List<string> AllowedChats { get; set; }
        public List<string> MutedChats { get; set; }
        public bool VisualFallbackEnabled { get; set; }
        public bool AlwaysAttachScreenshot { get; set; }
        public bool OnboardingCompleted { get; set; }
        public string OverlayThemeMode { get; set; } // "auto" | "washi" | "sumi"
        public string AdoptAction { get; set; } // "fill" | "send"

        // Optional lark-cli integration & decoupled reaction / Tab-continuation parity with macOS
        public bool LarkCliEnabled { get; set; }
        public string LarkCliPath { get; set; }
        public bool EmojiReactionsEnabled { get; set; }
        public string ReactionModel { get; set; } // empty = follow main Model
        public bool TypingContinuationEnabled { get; set; }
        public int TypingPauseMs { get; set; }
        public string ContinuationModel { get; set; } // empty = follow main Model

        // Strategy self-evolution (BYOK configurable Strategy Expert Model)
        public bool EvolutionEnabled { get; set; }
        public int EvolutionAutoTriggerSamples { get; set; }
        public int EvolutionMinInScopePerVersion { get; set; }
        public int EvolutionMinImpressionsPerVersion { get; set; }
        public bool EvolutionUseSeparateProvider { get; set; }
        public string EvolutionProviderId { get; set; }
        public string EvolutionProviderKind { get; set; }
        public string EvolutionBaseUrl { get; set; }
        public string EvolutionModel { get; set; }
        public string EvolutionProxyUrl { get; set; }

        // Proactive update notification preferences
        public string SkippedUpdateVersion { get; set; }
        public string LastNotifiedUpdateVersion { get; set; }

        public AppConfig()
        {
            var def = ProviderCatalog.Presets[0];
            ProviderId = def.Id;
            ProviderKind = def.Kind;
            BaseUrl = def.DefaultBaseUrl;
            Model = def.DefaultModel;
            ProxyUrl = "";
            UserDisplayName = "";
            UserRoleContext = "";
            StyleSamples = new List<string> { "好的，我来看下", "明白，晚点同步你", "这个口径我确认下" };
            Enabled = true;
            MockMode = false;
            WhitelistOnly = true;
            AllowedChats = new List<string>();
            MutedChats = new List<string>();
            VisualFallbackEnabled = true;
            AlwaysAttachScreenshot = false;
            OnboardingCompleted = false;
            OverlayThemeMode = "auto";
            AdoptAction = "fill";

            LarkCliEnabled = false;
            LarkCliPath = "";
            EmojiReactionsEnabled = true;
            ReactionModel = "";
            TypingContinuationEnabled = true;
            TypingPauseMs = 400;
            ContinuationModel = "";

            EvolutionEnabled = true;
            EvolutionAutoTriggerSamples = 20;
            EvolutionMinInScopePerVersion = 20;
            EvolutionMinImpressionsPerVersion = 60;
            EvolutionUseSeparateProvider = false;
            EvolutionProviderId = "";
            EvolutionProviderKind = "openai";
            EvolutionBaseUrl = "";
            EvolutionModel = def.DefaultExpertModel ?? "";
            EvolutionProxyUrl = "";

            SkippedUpdateVersion = "";
            LastNotifiedUpdateVersion = "";
        }

        public string EffectiveEvolutionProviderId()
        {
            if (EvolutionUseSeparateProvider && !string.IsNullOrWhiteSpace(EvolutionProviderId))
                return EvolutionProviderId.Trim();
            return ProviderId;
        }

        public string EffectiveEvolutionProviderKind()
        {
            if (EvolutionUseSeparateProvider && !string.IsNullOrWhiteSpace(EvolutionProviderKind))
                return EvolutionProviderKind.Trim();
            return ProviderKind;
        }

        public string EffectiveEvolutionBaseUrl()
        {
            if (EvolutionUseSeparateProvider && !string.IsNullOrWhiteSpace(EvolutionBaseUrl))
                return EvolutionBaseUrl.Trim();
            return BaseUrl;
        }

        public string EffectiveEvolutionModel()
        {
            if (!string.IsNullOrWhiteSpace(EvolutionModel))
                return EvolutionModel.Trim();
            return Model;
        }

        public string EffectiveReactionModel()
        {
            if (!string.IsNullOrWhiteSpace(ReactionModel))
                return ReactionModel.Trim();
            return Model;
        }

        public string EffectiveContinuationModel()
        {
            if (!string.IsNullOrWhiteSpace(ContinuationModel))
                return ContinuationModel.Trim();
            return Model;
        }

        public bool IsEmojiReactionsActive
        {
            get { return LarkCliEnabled && EmojiReactionsEnabled; }
        }

        public string EffectiveEvolutionProxyUrl()
        {
            if (EvolutionUseSeparateProvider)
                return (EvolutionProxyUrl ?? "").Trim();
            return (ProxyUrl ?? "").Trim();
        }

        public string EffectiveEvolutionSecretSlot()
        {
            if (EvolutionUseSeparateProvider)
                return "expert_" + EffectiveEvolutionProviderId();
            return ProviderId;
        }

        public string[] GetSelfAliases()
        {
            if (string.IsNullOrWhiteSpace(UserDisplayName)) return new string[0];
            var rawParts = UserDisplayName
                .Split(new[] { ',', '，', ';', '；', '/', '|', '\n', '(', ')', '（', '）' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(s => s.Trim())
                .Where(s => s.Length > 0)
                .ToList();
            rawParts.Insert(0, UserDisplayName.Trim());
            return rawParts.Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        }

        public bool IsSelfSender(string senderName)
        {
            if (string.IsNullOrWhiteSpace(senderName)) return false;
            string clean = senderName.Trim();
            foreach (var alias in GetSelfAliases())
            {
                if (string.Equals(clean, alias, StringComparison.OrdinalIgnoreCase)) return true;
                if (alias.Length >= 2 && clean.IndexOf(alias, StringComparison.OrdinalIgnoreCase) >= 0) return true;
            }
            return false;
        }

        public bool IsChatAllowed(string chatName)
        {
            string clean = (chatName ?? "").Trim();
            if (clean.Length == 0) return false;
            if (MatchesAny(clean, MutedChats)) return false;
            if (!WhitelistOnly) return true;
            return MatchesAny(clean, AllowedChats);
        }

        private static bool MatchesAny(string target, List<string> entries)
        {
            if (entries == null) return false;
            foreach (var raw in entries)
            {
                string e = (raw ?? "").Trim();
                if (e.Length == 0) continue;
                if (target.IndexOf(e, StringComparison.OrdinalIgnoreCase) >= 0) return true;
            }
            return false;
        }
    }

    public static class AppPaths
    {
        public static string OverrideDataDir { get; set; }
        private static bool _migrationChecked;

        public static string DataDir
        {
            get
            {
                string root;
                if (!string.IsNullOrWhiteSpace(OverrideDataDir))
                {
                    root = OverrideDataDir.Trim();
                }
                else
                {
                    string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                    root = Path.Combine(localAppData, "LarkPredict");
                    if (!_migrationChecked)
                    {
                        _migrationChecked = true;
                        TryMigrateLegacyMvpDir(Path.Combine(localAppData, "LarkPredictMVP"), root);
                    }
                }
                Directory.CreateDirectory(root);
                return root;
            }
        }

        private static void TryMigrateLegacyMvpDir(string legacyDir, string targetDir)
        {
            try
            {
                string targetCfg = Path.Combine(targetDir, "config.json");
                string legacyCfg = Path.Combine(legacyDir, "config.json");
                if (File.Exists(targetCfg) || !File.Exists(legacyCfg)) return;

                Directory.CreateDirectory(targetDir);
                foreach (var fn in new[] { "config.json", "policy.json", "telemetry.json", "evolution-runs.json" })
                {
                    string src = Path.Combine(legacyDir, fn);
                    string dst = Path.Combine(targetDir, fn);
                    if (File.Exists(src) && !File.Exists(dst)) File.Copy(src, dst);
                }
                foreach (var sub in new[] { "secrets", "policy-history" })
                {
                    string srcSub = Path.Combine(legacyDir, sub);
                    string dstSub = Path.Combine(targetDir, sub);
                    if (!Directory.Exists(srcSub)) continue;
                    Directory.CreateDirectory(dstSub);
                    foreach (var f in Directory.GetFiles(srcSub))
                    {
                        string dstFile = Path.Combine(dstSub, Path.GetFileName(f));
                        if (!File.Exists(dstFile)) File.Copy(f, dstFile);
                    }
                }
            }
            catch { }
        }

        public static void ResetAllLocalData()
        {
            StartupManager.SetEnabled(false);
            string dir = DataDir;
            try
            {
                if (Directory.Exists(dir))
                {
                    foreach (var f in Directory.GetFiles(dir))
                    {
                        try { File.Delete(f); } catch { }
                    }
                    foreach (var sub in Directory.GetDirectories(dir))
                    {
                        try { Directory.Delete(sub, true); } catch { }
                    }
                }
            }
            catch { }
        }

        public static string ConfigPath { get { return Path.Combine(DataDir, "config.json"); } }
        public static string PolicyPath { get { return Path.Combine(DataDir, "policy.json"); } }
        public static string TelemetryPath { get { return Path.Combine(DataDir, "telemetry.json"); } }
        public static string EvolutionRunsPath { get { return Path.Combine(DataDir, "evolution-runs.json"); } }
        public static string ChatIdCachePath { get { return Path.Combine(DataDir, "chat-id-cache.json"); } }

        public static string PolicyHistoryDir
        {
            get
            {
                string d = Path.Combine(DataDir, "policy-history");
                Directory.CreateDirectory(d);
                return d;
            }
        }

        public static string SecretDir
        {
            get
            {
                string d = Path.Combine(DataDir, "secrets");
                Directory.CreateDirectory(d);
                return d;
            }
        }

        public static string LogPath
        {
            get
            {
                string d = Path.Combine(DataDir, "logs");
                Directory.CreateDirectory(d);
                return Path.Combine(d, "lark-predict.log");
            }
        }
    }

    /// <summary>
    /// Per-user Windows auto-start via HKCU Run key (no administrator privileges required).
    /// </summary>
    public static class StartupManager
    {
        private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "LarkPredict";

        public static bool IsEnabled()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, false))
                {
                    if (key == null) return false;
                    var val = key.GetValue(ValueName) as string;
                    return !string.IsNullOrWhiteSpace(val);
                }
            }
            catch
            {
                return false;
            }
        }

        public static bool SetEnabled(bool enabled)
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, true))
                {
                    if (key == null) return false;
                    if (enabled)
                    {
                        string exePath = Process.GetCurrentProcess().MainModule.FileName;
                        if (string.IsNullOrWhiteSpace(exePath)) return false;
                        key.SetValue(ValueName, "\"" + exePath + "\"");
                    }
                    else
                    {
                        if (key.GetValue(ValueName) != null) key.DeleteValue(ValueName, false);
                    }
                    return true;
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("StartupManager.SetEnabled failed: " + ex.Message);
                return false;
            }
        }
    }

    /// <summary>
    /// Generates privacy-safe diagnostic snippets for Alpha testers to paste into Feishu.
    /// Strictly strips API keys, Bearer tokens, and never includes chat names or message content.
    /// </summary>
    public static class DiagnosticsBuilder
    {
        private static readonly Regex SecretTokenRegex = new Regex(
            @"(sk-[A-Za-z0-9_\-]{8,}|AIza[A-Za-z0-9_\-]{12,}|AQ\.[A-Za-z0-9_\-\.]{10,}|Bearer\s+[A-Za-z0-9_\-\.]{8,}|x-goog-api-key\s*[:=]\s*\S+)",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        public static string SanitizeLine(string line)
        {
            if (string.IsNullOrEmpty(line)) return "";
            return SecretTokenRegex.Replace(line, "[REDACTED]");
        }

        public static string BuildSanitizedReport(AppConfig cfg, StrategyPolicy policy, FeishuChatSnapshot snap, int maxLogLines = 25)
        {
            var sb = new StringBuilder();
            sb.AppendLine("=== LarkPredict 诊断信息（已脱敏，不含聊天原文与密钥） ===");
            sb.AppendLine("Version: " + AppMeta.Version + " (" + AppMeta.BuildFlavor + ")");
            sb.AppendLine("Time: " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            sb.AppendLine("OS: " + Environment.OSVersion.VersionString + (Environment.Is64BitOperatingSystem ? " x64" : " x86"));
            sb.AppendLine("CLR: " + Environment.Version);
            if (cfg != null)
            {
                bool hasKey = SecureKeyStore.HasKey(cfg.ProviderId);
                sb.AppendLine(string.Format("Provider: {0} ({1}) | Model: {2} | Expert: {3}",
                    cfg.ProviderId, cfg.ProviderKind, cfg.Model, cfg.EffectiveEvolutionModel()));
                sb.AppendLine(string.Format("HasKey: {0} | Mock: {1} | WhitelistOnly: {2} (count={3}) | Evolution: {4} | AutoStart: {5}",
                    hasKey, cfg.MockMode, cfg.WhitelistOnly, cfg.AllowedChats != null ? cfg.AllowedChats.Count : 0,
                    cfg.EvolutionEnabled, StartupManager.IsEnabled()));
                sb.AppendLine("ThemeMode: " + (cfg.OverlayThemeMode ?? "auto") + " | VisualFallback: " + cfg.VisualFallbackEnabled + " | LarkCli: " + cfg.LarkCliEnabled + " | Reactions: " + cfg.IsEmojiReactionsActive + " | TabCont: " + cfg.TypingContinuationEnabled);
            }
            if (policy != null)
            {
                sb.AppendLine("Policy: v" + policy.Version + " | MaxReplyChars: " + policy.MaxReplyChars);
            }
            if (snap != null)
            {
                sb.AppendLine(string.Format("LastFeishuSnap: readMs={0} msgs={1} hasInput={2} darkTheme={3} win={4}x{5}",
                    snap.ReadElapsedMs, snap.Messages != null ? snap.Messages.Count : 0,
                    snap.HasInputBox, snap.IsDarkFeishuTheme, snap.WindowWidth, snap.WindowHeight));
            }
            else
            {
                sb.AppendLine("LastFeishuSnap: none");
            }
            sb.AppendLine("--- Recent Logs ---");
            try
            {
                if (File.Exists(AppPaths.LogPath))
                {
                    var lines = File.ReadAllLines(AppPaths.LogPath, Encoding.UTF8);
                    foreach (var ln in lines.Skip(Math.Max(0, lines.Length - maxLogLines)))
                    {
                        sb.AppendLine(SanitizeLine(ln));
                    }
                }
                else
                {
                    sb.AppendLine("(no log file yet)");
                }
            }
            catch
            {
                sb.AppendLine("(unable to read log)");
            }
            return sb.ToString().TrimEnd();
        }
    }

    public static class JsonUtil
    {
        public static readonly JavaScriptSerializer Serializer = new JavaScriptSerializer { MaxJsonLength = 8 * 1024 * 1024 };

        public static string Pretty(string json)
        {
            var sb = new StringBuilder();
            bool inStr = false;
            int indent = 0;
            for (int i = 0; i < json.Length; i++)
            {
                char ch = json[i];
                if (ch == '"' && (i == 0 || json[i - 1] != '\\')) inStr = !inStr;
                if (!inStr)
                {
                    if (ch == '{' || ch == '[')
                    {
                        sb.Append(ch).AppendLine().Append(new string(' ', ++indent * 2));
                        continue;
                    }
                    if (ch == '}' || ch == ']')
                    {
                        sb.AppendLine().Append(new string(' ', Math.Max(0, --indent) * 2)).Append(ch);
                        continue;
                    }
                    if (ch == ',')
                    {
                        sb.Append(ch).AppendLine().Append(new string(' ', indent * 2));
                        continue;
                    }
                    if (ch == ':')
                    {
                        sb.Append(": ");
                        continue;
                    }
                }
                sb.Append(ch);
            }
            return sb.ToString();
        }

        public static void AtomicWrite(string path, string content)
        {
            string tmp = path + ".tmp";
            File.WriteAllText(tmp, content, new UTF8Encoding(false));
            if (File.Exists(path)) File.Delete(path);
            File.Move(tmp, path);
        }
    }

    public static class ConfigStore
    {
        public static AppConfig Load()
        {
            try
            {
                if (!File.Exists(AppPaths.ConfigPath)) return new AppConfig();
                string json = File.ReadAllText(AppPaths.ConfigPath, Encoding.UTF8);
                var cfg = JsonUtil.Serializer.Deserialize<AppConfig>(json) ?? new AppConfig();
                if (cfg.AllowedChats == null) cfg.AllowedChats = new List<string>();
                if (cfg.MutedChats == null) cfg.MutedChats = new List<string>();
                if (cfg.StyleSamples == null) cfg.StyleSamples = new List<string>();
                if (cfg.EvolutionAutoTriggerSamples < 5) cfg.EvolutionAutoTriggerSamples = 20;
                if (cfg.EvolutionMinInScopePerVersion < 1) cfg.EvolutionMinInScopePerVersion = 20;
                if (cfg.EvolutionMinImpressionsPerVersion < 1) cfg.EvolutionMinImpressionsPerVersion = 60;
                if (cfg.TypingPauseMs < 150 || cfg.TypingPauseMs > 2000) cfg.TypingPauseMs = 400;
                if (!json.Contains("\"EmojiReactionsEnabled\"")) cfg.EmojiReactionsEnabled = true;
                if (!json.Contains("\"TypingContinuationEnabled\"")) cfg.TypingContinuationEnabled = true;
                if (string.IsNullOrWhiteSpace(cfg.OverlayThemeMode)) cfg.OverlayThemeMode = "auto";
                if (!string.Equals(cfg.AdoptAction, "send", StringComparison.Ordinal)) cfg.AdoptAction = "fill";
                if (!json.Contains("\"EvolutionEnabled\"")) cfg.EvolutionEnabled = true;
                if (cfg.SkippedUpdateVersion == null) cfg.SkippedUpdateVersion = "";
                if (cfg.LastNotifiedUpdateVersion == null) cfg.LastNotifiedUpdateVersion = "";
                return cfg;
            }
            catch (Exception ex)
            {
                AppLog.Error("ConfigStore.Load failed: " + ex.Message);
                return new AppConfig();
            }
        }

        public static void Save(AppConfig cfg)
        {
            try
            {
                JsonUtil.AtomicWrite(AppPaths.ConfigPath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(cfg)));
            }
            catch (Exception ex)
            {
                AppLog.Error("ConfigStore.Save failed: " + ex.Message);
            }
        }
    }

    /// <summary>
    /// Stores API keys per slot using Windows native DPAPI (CurrentUser scope). Never stores plaintext or logs keys.
    /// </summary>
    public static class SecureKeyStore
    {
        // Keep stable entropy so previously saved DPAPI keys migrate seamlessly without re-entry.
        private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("LarkPredictWinMVP.v1.DPAPI");

        private static string KeyFile(string slotId)
        {
            string safe = new string((slotId ?? "default").Where(c => char.IsLetterOrDigit(c) || c == '_' || c == '-').ToArray());
            if (safe.Length == 0) safe = "default";
            return Path.Combine(AppPaths.SecretDir, safe + ".dpapi");
        }

        public static void SaveKey(string slotId, string apiKey)
        {
            string path = KeyFile(slotId);
            if (string.IsNullOrWhiteSpace(apiKey))
            {
                if (File.Exists(path)) File.Delete(path);
                return;
            }
            byte[] plain = Encoding.UTF8.GetBytes(apiKey.Trim());
            byte[] cipher = ProtectedData.Protect(plain, Entropy, DataProtectionScope.CurrentUser);
            File.WriteAllBytes(path, cipher);
        }

        public static string LoadKey(string slotId)
        {
            try
            {
                string path = KeyFile(slotId);
                if (!File.Exists(path)) return "";
                byte[] cipher = File.ReadAllBytes(path);
                byte[] plain = ProtectedData.Unprotect(cipher, Entropy, DataProtectionScope.CurrentUser);
                return Encoding.UTF8.GetString(plain).Trim();
            }
            catch
            {
                return "";
            }
        }

        public static bool HasKey(string slotId)
        {
            return !string.IsNullOrEmpty(LoadKey(slotId));
        }
    }

    public static class AppLog
    {
        private static readonly object Sync = new object();

        public static void Info(string msg) { Write("INFO", msg); }
        public static void Error(string msg) { Write("ERR ", msg); }

        private static void Write(string level, string msg)
        {
            try
            {
                lock (Sync)
                {
                    string line = string.Format("{0} [{1}] {2}{3}",
                        DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff"), level, DiagnosticsBuilder.SanitizeLine(msg), Environment.NewLine);
                    File.AppendAllText(AppPaths.LogPath, line, new UTF8Encoding(false));
                }
            }
            catch { }
        }
    }

    public sealed class ReplySuggestion
    {
        public string Label { get; set; }
        public string Text { get; set; }
    }

    public sealed class ParsedMessage
    {
        public string Sender { get; set; }
        public string Text { get; set; }
        public bool IsSelf { get; set; }
        public bool HasMedia { get; set; }
        /// <summary>Send time exactly as Feishu shows it, or null when it shows none for this message.</summary>
        public string TimeLabel { get; set; }
    }

    public sealed class FeishuChatSnapshot
    {
        public IntPtr WindowHwnd { get; set; }
        public int WindowLeft { get; set; }
        public int WindowTop { get; set; }
        public int WindowWidth { get; set; }
        public int WindowHeight { get; set; }
        public int ChatLeft { get; set; }
        public int ChatTop { get; set; }
        public int ChatWidth { get; set; }
        public int ChatHeight { get; set; }
        public bool HasInputBox { get; set; }
        public int InputLeft { get; set; }
        public int InputTop { get; set; }
        public int InputWidth { get; set; }
        public int InputHeight { get; set; }
        public bool IsInputFocused { get; set; }
        public bool IsThreadPaneInput { get; set; }
        public string ChatName { get; set; }
        public string DraftText { get; set; }
        public List<ParsedMessage> Messages { get; set; }
        public bool HasRecentMedia { get; set; }
        public bool IsLastMessageFromSelf { get; set; }
        public bool IsDarkFeishuTheme { get; set; }
        public string ContentFingerprint { get; set; }
        public long ReadElapsedMs { get; set; }
    }
}
