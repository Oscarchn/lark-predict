using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace LarkPredictWin
{
    public sealed class ChatPolicyOverride
    {
        public string ChatName { get; set; }
        public int? MaxReplyChars { get; set; }
        public bool? SuppressUnlessMentioned { get; set; }
        public int? MaxContextMessages { get; set; }
        public string ToneNote { get; set; }
        public List<string> ExtraAvoidPhrases { get; set; }

        public ChatPolicyOverride()
        {
            ChatName = "";
            ToneNote = "";
            ExtraAvoidPhrases = new List<string>();
        }
    }

    /// <summary>
    /// Hot-updatable strategy policy with strict safety guardrails (maxReplyChars clamped <= 35, never touches send safety).
    /// </summary>
    public sealed class StrategyPolicy
    {
        public int Version { get; set; }
        public string UpdatedAtUtc { get; set; }
        public string LastRationale { get; set; }
        public int CooldownSeconds { get; set; }
        public int MaxContextMessages { get; set; }
        public bool SuppressInGroupUnlessMentioned { get; set; }
        public int MaxReplyChars { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public List<ChatPolicyOverride> PerChatOverrides { get; set; }

        public StrategyPolicy()
        {
            Version = 1;
            UpdatedAtUtc = DateTime.UtcNow.ToString("o");
            LastRationale = "初始默认策略";
            CooldownSeconds = 6;
            MaxContextMessages = 12;
            SuppressInGroupUnlessMentioned = false;
            MaxReplyChars = 25;
            ToneDirectives = new List<string>
            {
                "像真实同事或朋友在飞书里秒回一样口语化、有明确态度或下一步动作",
                "若最后一条在问具体结论/排期，优先给出推进或确认动作，不空泛敷衍"
            };
            AvoidPhrases = new List<string>
            {
                "好的，没问题！我明白了",
                "非常感谢您的反馈",
                "请问有什么我可以帮您的",
                "好的收到，辛苦了"
            };
            IntentPresets = new List<string> { "确认", "追问", "推进" };
            ExtraStyleSamples = new List<string>();
            PerChatOverrides = new List<ChatPolicyOverride>();
        }

        public void Sanitize()
        {
            if (Version < 1) Version = 1;
            CooldownSeconds = Math.Max(3, Math.Min(60, CooldownSeconds));
            MaxContextMessages = Math.Max(4, Math.Min(20, MaxContextMessages));
            // Hard guardrail: short reply pills NEVER exceed 35 chars
            MaxReplyChars = Math.Max(8, Math.Min(35, MaxReplyChars));
            ToneDirectives = CleanList(ToneDirectives, 6, 80);
            AvoidPhrases = CleanList(AvoidPhrases, 12, 40);
            IntentPresets = CleanList(IntentPresets, 4, 12);
            if (IntentPresets.Count == 0) IntentPresets = new List<string> { "确认", "追问", "推进" };
            ExtraStyleSamples = CleanList(ExtraStyleSamples, 8, 60);

            if (PerChatOverrides == null) PerChatOverrides = new List<ChatPolicyOverride>();
            var cleanedOverrides = new List<ChatPolicyOverride>();
            foreach (var ov in PerChatOverrides)
            {
                if (ov == null || string.IsNullOrWhiteSpace(ov.ChatName)) continue;
                ov.ChatName = ov.ChatName.Trim();
                if (ov.MaxReplyChars.HasValue)
                    ov.MaxReplyChars = Math.Max(8, Math.Min(35, ov.MaxReplyChars.Value));
                if (ov.MaxContextMessages.HasValue)
                    ov.MaxContextMessages = Math.Max(4, Math.Min(20, ov.MaxContextMessages.Value));
                ov.ToneNote = (ov.ToneNote ?? "").Trim();
                if (ov.ToneNote.Length > 80) ov.ToneNote = ov.ToneNote.Substring(0, 80);
                ov.ExtraAvoidPhrases = CleanList(ov.ExtraAvoidPhrases, 6, 40);
                cleanedOverrides.Add(ov);
                if (cleanedOverrides.Count >= 20) break;
            }
            PerChatOverrides = cleanedOverrides;
        }

        public EffectiveChatPolicy ResolveForChat(string chatName)
        {
            var eff = new EffectiveChatPolicy
            {
                PolicyVersion = Version,
                CooldownSeconds = CooldownSeconds,
                MaxContextMessages = MaxContextMessages,
                SuppressUnlessMentioned = SuppressInGroupUnlessMentioned,
                MaxReplyChars = MaxReplyChars,
                ToneDirectives = new List<string>(ToneDirectives ?? new List<string>()),
                AvoidPhrases = new List<string>(AvoidPhrases ?? new List<string>()),
                IntentPresets = new List<string>(IntentPresets ?? new List<string>()),
                ExtraStyleSamples = new List<string>(ExtraStyleSamples ?? new List<string>()),
                ChatToneNote = ""
            };

            if (!string.IsNullOrWhiteSpace(chatName) && PerChatOverrides != null)
            {
                var ov = PerChatOverrides.FirstOrDefault(x =>
                    !string.IsNullOrWhiteSpace(x.ChatName) &&
                    (string.Equals(x.ChatName, chatName, StringComparison.OrdinalIgnoreCase)
                     || chatName.IndexOf(x.ChatName, StringComparison.OrdinalIgnoreCase) >= 0));
                if (ov != null)
                {
                    if (ov.MaxReplyChars.HasValue) eff.MaxReplyChars = Math.Max(8, Math.Min(35, ov.MaxReplyChars.Value));
                    if (ov.MaxContextMessages.HasValue) eff.MaxContextMessages = Math.Max(4, Math.Min(20, ov.MaxContextMessages.Value));
                    if (ov.SuppressUnlessMentioned.HasValue) eff.SuppressUnlessMentioned = ov.SuppressUnlessMentioned.Value;
                    if (!string.IsNullOrWhiteSpace(ov.ToneNote)) eff.ChatToneNote = ov.ToneNote;
                    if (ov.ExtraAvoidPhrases != null && ov.ExtraAvoidPhrases.Count > 0)
                    {
                        foreach (var p in ov.ExtraAvoidPhrases)
                        {
                            if (!eff.AvoidPhrases.Contains(p)) eff.AvoidPhrases.Add(p);
                        }
                    }
                }
            }
            return eff;
        }

        public StrategyPolicy Clone()
        {
            string s = JsonUtil.Serializer.Serialize(this);
            var copy = JsonUtil.Serializer.Deserialize<StrategyPolicy>(s) ?? new StrategyPolicy();
            copy.Sanitize();
            return copy;
        }

        private static List<string> CleanList(List<string> src, int maxCount, int maxLen)
        {
            var outList = new List<string>();
            if (src == null) return outList;
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var raw in src)
            {
                string t = (raw ?? "").Trim();
                if (t.Length == 0) continue;
                if (t.Length > maxLen) t = t.Substring(0, maxLen);
                if (seen.Add(t)) outList.Add(t);
                if (outList.Count >= maxCount) break;
            }
            return outList;
        }
    }

    public sealed class EffectiveChatPolicy
    {
        public int PolicyVersion { get; set; }
        public int CooldownSeconds { get; set; }
        public int MaxContextMessages { get; set; }
        public bool SuppressUnlessMentioned { get; set; }
        public int MaxReplyChars { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public string ChatToneNote { get; set; }
    }

    public sealed class PolicyPatch
    {
        public int? MaxReplyChars { get; set; }
        public int? CooldownSeconds { get; set; }
        public int? MaxContextMessages { get; set; }
        public bool? SuppressInGroupUnlessMentioned { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public List<ChatPolicyOverride> PerChatOverrides { get; set; }
    }

    public sealed class PolicyProposal
    {
        public bool ShouldUpdate { get; set; }
        public string Rationale { get; set; }
        public string ExpectedLift { get; set; }
        public string Confidence { get; set; }
        public PolicyPatch Patch { get; set; }
    }

    public sealed class EvolutionRunRecord
    {
        public string RunId { get; set; }
        public string CreatedAt { get; set; }
        public string ExpertModel { get; set; }
        public long ElapsedMs { get; set; }
        public int SampleCount { get; set; }
        public int BasePolicyVersion { get; set; }
        public int? AppliedPolicyVersion { get; set; }
        public string OverallDiagnosis { get; set; }
        public List<string> KeyFindings { get; set; }
        public PolicyProposal Proposal { get; set; }
        public List<string> ProductSuggestions { get; set; }
        public string Status { get; set; } // "pending" | "approved" | "rejected" | "no_change"

        public EvolutionRunRecord()
        {
            RunId = Guid.NewGuid().ToString("N").Substring(0, 8).ToUpperInvariant();
            CreatedAt = DateTime.Now.ToString("yyyy-MM-dd HH:mm");
            KeyFindings = new List<string>();
            ProductSuggestions = new List<string>();
            Status = "no_change";
        }
    }

    public static class PolicyStore
    {
        public static StrategyPolicy Load()
        {
            try
            {
                if (!File.Exists(AppPaths.PolicyPath))
                {
                    var def = new StrategyPolicy();
                    SaveDirect(def);
                    return def;
                }
                string json = File.ReadAllText(AppPaths.PolicyPath, Encoding.UTF8);
                var p = JsonUtil.Serializer.Deserialize<StrategyPolicy>(json) ?? new StrategyPolicy();
                p.Sanitize();
                return p;
            }
            catch (Exception ex)
            {
                AppLog.Error("PolicyStore.Load failed: " + ex.Message);
                return new StrategyPolicy();
            }
        }

        public static void SaveDirect(StrategyPolicy policy)
        {
            policy.Sanitize();
            JsonUtil.AtomicWrite(AppPaths.PolicyPath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(policy)));
        }

        public static StrategyPolicy ApplyPatch(StrategyPolicy current, PolicyPatch patch, string rationale)
        {
            // Archive current version before updating
            ArchiveVersion(current);

            var next = current.Clone();
            next.Version = current.Version + 1;
            next.UpdatedAtUtc = DateTime.UtcNow.ToString("o");
            next.LastRationale = string.IsNullOrWhiteSpace(rationale) ? "策略专家热更新" : rationale.Trim();

            if (patch != null)
            {
                if (patch.MaxReplyChars.HasValue) next.MaxReplyChars = patch.MaxReplyChars.Value;
                if (patch.CooldownSeconds.HasValue) next.CooldownSeconds = patch.CooldownSeconds.Value;
                if (patch.MaxContextMessages.HasValue) next.MaxContextMessages = patch.MaxContextMessages.Value;
                if (patch.SuppressInGroupUnlessMentioned.HasValue) next.SuppressInGroupUnlessMentioned = patch.SuppressInGroupUnlessMentioned.Value;
                if (patch.ToneDirectives != null && patch.ToneDirectives.Count > 0) next.ToneDirectives = patch.ToneDirectives;
                if (patch.AvoidPhrases != null && patch.AvoidPhrases.Count > 0) next.AvoidPhrases = patch.AvoidPhrases;
                if (patch.IntentPresets != null && patch.IntentPresets.Count > 0) next.IntentPresets = patch.IntentPresets;
                if (patch.ExtraStyleSamples != null && patch.ExtraStyleSamples.Count > 0) next.ExtraStyleSamples = patch.ExtraStyleSamples;

                if (patch.PerChatOverrides != null && patch.PerChatOverrides.Count > 0)
                {
                    foreach (var ov in patch.PerChatOverrides)
                    {
                        if (ov == null || string.IsNullOrWhiteSpace(ov.ChatName)) continue;
                        next.PerChatOverrides.RemoveAll(x => string.Equals(x.ChatName, ov.ChatName.Trim(), StringComparison.OrdinalIgnoreCase));
                        next.PerChatOverrides.Add(ov);
                    }
                }
            }

            next.Sanitize();
            SaveDirect(next);
            AppLog.Info("Policy updated to v" + next.Version + " maxReplyChars=" + next.MaxReplyChars);
            return next;
        }

        public static StrategyPolicy Rollback(StrategyPolicy current, out string message)
        {
            message = "";
            try
            {
                var files = Directory.GetFiles(AppPaths.PolicyHistoryDir, "v*.json")
                    .Select(f => new { Path = f, Ver = ParseVersionFromFile(f) })
                    .Where(x => x.Ver > 0 && x.Ver < current.Version)
                    .OrderByDescending(x => x.Ver)
                    .ToList();

                if (files.Count == 0)
                {
                    message = "没有可回滚的历史策略版本。";
                    return null;
                }

                var target = files[0];
                string json = File.ReadAllText(target.Path, Encoding.UTF8);
                var prev = JsonUtil.Serializer.Deserialize<StrategyPolicy>(json);
                if (prev == null)
                {
                    message = "历史策略文件解析失败。";
                    return null;
                }

                ArchiveVersion(current);
                prev.Sanitize();
                SaveDirect(prev);
                message = string.Format("已从 v{0} 回滚至 v{1}。", current.Version, prev.Version);
                AppLog.Info("Policy rolled back: " + message);
                return prev;
            }
            catch (Exception ex)
            {
                message = "回滚失败：" + ex.Message;
                return null;
            }
        }

        public static bool CanRollback(int currentVersion)
        {
            try
            {
                return Directory.GetFiles(AppPaths.PolicyHistoryDir, "v*.json")
                    .Any(f => { int v = ParseVersionFromFile(f); return v > 0 && v < currentVersion; });
            }
            catch { return false; }
        }

        private static void ArchiveVersion(StrategyPolicy policy)
        {
            try
            {
                string file = Path.Combine(AppPaths.PolicyHistoryDir, "v" + policy.Version + ".json");
                JsonUtil.AtomicWrite(file, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(policy)));
            }
            catch { }
        }

        private static int ParseVersionFromFile(string path)
        {
            string name = Path.GetFileNameWithoutExtension(path) ?? "";
            if (!name.StartsWith("v", StringComparison.OrdinalIgnoreCase)) return 0;
            int v;
            return int.TryParse(name.Substring(1), out v) ? v : 0;
        }
    }

    public static class ReplyScopeClassifier
    {
        public static bool IsLongForm(string text)
        {
            string t = (text ?? "").Trim();
            if (t.Length == 0) return false;
            if (t.Length > 40) return true;
            if (t.IndexOf('\n') >= 0 || t.IndexOf('\r') >= 0) return true;
            if (t.IndexOf("http://", StringComparison.OrdinalIgnoreCase) >= 0
                || t.IndexOf("https://", StringComparison.OrdinalIgnoreCase) >= 0)
                return true;
            return false;
        }

        public static double ComputeSimilarity(string a, string b)
        {
            string s1 = Normalize(a);
            string s2 = Normalize(b);
            if (s1.Length == 0 && s2.Length == 0) return 1.0;
            if (s1.Length == 0 || s2.Length == 0) return 0.0;
            if (string.Equals(s1, s2, StringComparison.Ordinal)) return 1.0;

            int dist = Levenshtein(s1, s2);
            int maxLen = Math.Max(s1.Length, s2.Length);
            return Math.Max(0.0, 1.0 - (double)dist / maxLen);
        }

        public static string Classify(string chosenText, string actualSentText, bool dismissedByUser)
        {
            string chosen = (chosenText ?? "").Trim();
            string actual = (actualSentText ?? "").Trim();

            if (actual.Length == 0)
            {
                if (chosen.Length > 0) return "exact_hit"; // clicked pill and cleared without diff capture
                return dismissedByUser ? "dismissed_noise" : "silent_ignore";
            }

            bool isLong = IsLongForm(actual);
            if (chosen.Length > 0)
            {
                if (isLong) return "assisted_seed";
                double sim = ComputeSimilarity(chosen, actual);
                return sim >= 0.85 ? "exact_hit" : "edited_hit";
            }

            return isLong ? "long_form_isolated" : "short_miss";
        }

        private static string Normalize(string s)
        {
            if (string.IsNullOrWhiteSpace(s)) return "";
            var sb = new StringBuilder(s.Length);
            foreach (char c in s.Trim().ToLowerInvariant())
            {
                if (char.IsWhiteSpace(c) || c == '，' || c == ',' || c == '。' || c == '.' || c == '！' || c == '!' || c == '？' || c == '?')
                    continue;
                sb.Append(c);
            }
            return sb.ToString();
        }

        private static int Levenshtein(string a, string b)
        {
            int n = a.Length, m = b.Length;
            int[] prev = new int[m + 1];
            int[] curr = new int[m + 1];
            for (int j = 0; j <= m; j++) prev[j] = j;
            for (int i = 1; i <= n; i++)
            {
                curr[0] = i;
                for (int j = 1; j <= m; j++)
                {
                    int cost = a[i - 1] == b[j - 1] ? 0 : 1;
                    curr[j] = Math.Min(Math.Min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
                }
                var tmp = prev; prev = curr; curr = tmp;
            }
            return prev[m];
        }
    }

    public sealed class TelemetryEvent
    {
        public string EventId { get; set; }
        public long CreatedAtUnix { get; set; }
        public int PolicyVersion { get; set; }
        public string ChatName { get; set; }
        public string IncomingPreview { get; set; }
        public List<string> ShownSuggestions { get; set; }
        public int ChosenIndex { get; set; } // -1 if none
        public string ChosenText { get; set; }
        public bool Dismissed { get; set; }
        public bool Reconciled { get; set; }
        public string ActualSentText { get; set; }
        public string Outcome { get; set; } // pending | exact_hit | edited_hit | assisted_seed | short_miss | long_form_isolated | dismissed_noise | silent_ignore
        public long LatencyMs { get; set; }
        public bool UsedVisual { get; set; }

        public TelemetryEvent()
        {
            EventId = Guid.NewGuid().ToString("N").Substring(0, 12);
            CreatedAtUnix = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            ShownSuggestions = new List<string>();
            ChosenIndex = -1;
            ChosenText = "";
            ActualSentText = "";
            Outcome = "pending";
        }
    }

    public sealed class ChatTelemetryStat
    {
        public string ChatName { get; set; }
        public int Shown { get; set; }
        public int ShortHit { get; set; }
        public int ShortMiss { get; set; }
        public int LongForm { get; set; }
        public int Noise { get; set; }
        public double HitRate { get; set; }
    }

    public sealed class TelemetrySummary
    {
        public int TotalShown { get; set; }
        public int ReconciledTotal { get; set; }
        public int ExactHitCount { get; set; }
        public int EditedHitCount { get; set; }
        public int AssistedSeedCount { get; set; }
        public int ShortMissCount { get; set; }
        public int LongFormIsolatedCount { get; set; }
        public int NoiseCount { get; set; }
        public double ShortReplyHitRate { get; set; }
        public double ZeroEditHitRate { get; set; }
        public double LongFormRatio { get; set; }
        public double NoiseRate { get; set; }
        public int NewSamplesSinceLastEvolution { get; set; }
        public bool RegressionAlert { get; set; }
        public string RegressionMessage { get; set; }
        public List<ChatTelemetryStat> PerChat { get; set; }
        public List<TelemetryEvent> TopShortMisses { get; set; }
        public List<TelemetryEvent> TopEditedHits { get; set; }

        public TelemetrySummary()
        {
            RegressionMessage = "";
            PerChat = new List<ChatTelemetryStat>();
            TopShortMisses = new List<TelemetryEvent>();
            TopEditedHits = new List<TelemetryEvent>();
        }
    }

    public sealed class TelemetryStore
    {
        private readonly object _lock = new object();
        private List<TelemetryEvent> _events = new List<TelemetryEvent>();
        private long _lastEvolutionUnix = 0;

        private sealed class StoredBlob
        {
            public long LastEvolutionUnix { get; set; }
            public List<TelemetryEvent> Events { get; set; }
        }

        public TelemetryStore()
        {
            Load();
        }

        private void Load()
        {
            lock (_lock)
            {
                try
                {
                    if (!File.Exists(AppPaths.TelemetryPath)) return;
                    string json = File.ReadAllText(AppPaths.TelemetryPath, Encoding.UTF8);
                    var blob = JsonUtil.Serializer.Deserialize<StoredBlob>(json);
                    if (blob != null)
                    {
                        _lastEvolutionUnix = blob.LastEvolutionUnix;
                        _events = blob.Events ?? new List<TelemetryEvent>();
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Error("TelemetryStore.Load failed: " + ex.Message);
                    _events = new List<TelemetryEvent>();
                }
            }
        }

        private void SaveLocked()
        {
            try
            {
                long cutoff = DateTimeOffset.UtcNow.AddDays(-30).ToUnixTimeSeconds();
                _events = _events.Where(e => e.CreatedAtUnix >= cutoff).ToList();
                if (_events.Count > 500)
                {
                    _events = _events.Skip(_events.Count - 500).ToList();
                }
                var blob = new StoredBlob { LastEvolutionUnix = _lastEvolutionUnix, Events = _events };
                JsonUtil.AtomicWrite(AppPaths.TelemetryPath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(blob)));
            }
            catch (Exception ex)
            {
                AppLog.Error("TelemetryStore.Save failed: " + ex.Message);
            }
        }

        public string RecordShown(int policyVersion, string chatName, string incomingPreview, List<ReplySuggestion> suggestions, long latencyMs, bool usedVisual)
        {
            lock (_lock)
            {
                string preview = (incomingPreview ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
                if (preview.Length > 100) preview = preview.Substring(0, 100) + "…";
                var ev = new TelemetryEvent
                {
                    PolicyVersion = policyVersion,
                    ChatName = chatName ?? "",
                    IncomingPreview = preview,
                    ShownSuggestions = suggestions != null ? suggestions.Select(s => s.Text).ToList() : new List<string>(),
                    LatencyMs = latencyMs,
                    UsedVisual = usedVisual
                };
                _events.Add(ev);
                SaveLocked();
                return ev.EventId;
            }
        }

        public void RecordClicked(string eventId, int index, string chosenText)
        {
            if (string.IsNullOrEmpty(eventId)) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null) return;
                ev.ChosenIndex = index;
                ev.ChosenText = chosenText ?? "";
                SaveLocked();
            }
        }

        public void RecordDismissed(string eventId)
        {
            if (string.IsNullOrEmpty(eventId)) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null) return;
                ev.Dismissed = true;
                SaveLocked();
            }
        }

        public bool ReconcileWithActualSend(string eventId, string actualSentText)
        {
            if (string.IsNullOrEmpty(eventId)) return false;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || ev.Reconciled) return false;
                string clipped = (actualSentText ?? "").Trim();
                if (clipped.Length > 260) clipped = clipped.Substring(0, 260) + "…";
                ev.ActualSentText = clipped;
                ev.Outcome = ReplyScopeClassifier.Classify(ev.ChosenText, clipped, ev.Dismissed);
                ev.Reconciled = true;
                SaveLocked();
                AppLog.Info("Telemetry reconciled event=" + ev.EventId + " outcome=" + ev.Outcome + " len=" + clipped.Length);
                return true;
            }
        }

        public int FinalizeExpiredPending(int maxAgeSeconds = 120)
        {
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                int count = 0;
                foreach (var ev in _events)
                {
                    if (ev.Reconciled) continue;
                    if (now - ev.CreatedAtUnix < maxAgeSeconds) continue;
                    ev.Outcome = ReplyScopeClassifier.Classify(ev.ChosenText, "", ev.Dismissed);
                    ev.Reconciled = true;
                    count++;
                }
                if (count > 0) SaveLocked();
                return count;
            }
        }

        public void MarkEvolutionCompleted()
        {
            lock (_lock)
            {
                _lastEvolutionUnix = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                SaveLocked();
            }
        }

        public long LastEvolutionUnix
        {
            get { lock (_lock) { return _lastEvolutionUnix; } }
        }

        public void ClearAll()
        {
            lock (_lock)
            {
                _events.Clear();
                _lastEvolutionUnix = 0;
                SaveLocked();
            }
        }

        public TelemetrySummary BuildSummary(int activePolicyVersion)
        {
            lock (_lock)
            {
                var sum = new TelemetrySummary();
                sum.TotalShown = _events.Count;
                var reconciled = _events.Where(e => e.Reconciled).ToList();
                sum.ReconciledTotal = reconciled.Count;
                sum.NewSamplesSinceLastEvolution = reconciled.Count(e => e.CreatedAtUnix > _lastEvolutionUnix);

                sum.ExactHitCount = reconciled.Count(e => e.Outcome == "exact_hit");
                sum.EditedHitCount = reconciled.Count(e => e.Outcome == "edited_hit");
                sum.AssistedSeedCount = reconciled.Count(e => e.Outcome == "assisted_seed");
                sum.ShortMissCount = reconciled.Count(e => e.Outcome == "short_miss");
                sum.LongFormIsolatedCount = reconciled.Count(e => e.Outcome == "long_form_isolated");
                sum.NoiseCount = reconciled.Count(e => e.Outcome == "dismissed_noise" || e.Outcome == "silent_ignore");

                int shortPositive = sum.ExactHitCount + sum.EditedHitCount + sum.AssistedSeedCount;
                int shortDenom = shortPositive + sum.ShortMissCount;
                sum.ShortReplyHitRate = shortDenom > 0 ? (double)shortPositive / shortDenom : 0.0;

                int clickedShort = sum.ExactHitCount + sum.EditedHitCount;
                sum.ZeroEditHitRate = clickedShort > 0 ? (double)sum.ExactHitCount / clickedShort : 0.0;

                int sentDenom = shortDenom + sum.LongFormIsolatedCount;
                sum.LongFormRatio = sentDenom > 0 ? (double)sum.LongFormIsolatedCount / sentDenom : 0.0;
                sum.NoiseRate = sum.TotalShown > 0 ? (double)sum.NoiseCount / sum.TotalShown : 0.0;

                // Per-chat stats
                foreach (var grp in _events.GroupBy(e => e.ChatName ?? "").OrderByDescending(g => g.Count()).Take(12))
                {
                    var rec = grp.Where(e => e.Reconciled).ToList();
                    int sh = rec.Count(e => e.Outcome == "exact_hit" || e.Outcome == "edited_hit" || e.Outcome == "assisted_seed");
                    int sm = rec.Count(e => e.Outcome == "short_miss");
                    int lf = rec.Count(e => e.Outcome == "long_form_isolated");
                    int ns = rec.Count(e => e.Outcome == "dismissed_noise" || e.Outcome == "silent_ignore");
                    sum.PerChat.Add(new ChatTelemetryStat
                    {
                        ChatName = string.IsNullOrEmpty(grp.Key) ? "未命名会话" : grp.Key,
                        Shown = grp.Count(),
                        ShortHit = sh,
                        ShortMiss = sm,
                        LongForm = lf,
                        Noise = ns,
                        HitRate = (sh + sm) > 0 ? (double)sh / (sh + sm) : 0.0
                    });
                }

                // Only short misses (NEVER long-form essays!) go to Expert Model
                sum.TopShortMisses = reconciled
                    .Where(e => e.Outcome == "short_miss" && !string.IsNullOrWhiteSpace(e.ActualSentText))
                    .OrderByDescending(e => e.CreatedAtUnix)
                    .Take(10)
                    .ToList();

                sum.TopEditedHits = reconciled
                    .Where(e => e.Outcome == "edited_hit" && !string.IsNullOrWhiteSpace(e.ActualSentText))
                    .OrderByDescending(e => e.CreatedAtUnix)
                    .Take(10)
                    .ToList();

                // Regression check: if current version has >= 10 short-scope samples and dropped >10% vs previous version
                if (activePolicyVersion > 1)
                {
                    var curVer = reconciled.Where(e => e.PolicyVersion == activePolicyVersion).ToList();
                    var prevVer = reconciled.Where(e => e.PolicyVersion == activePolicyVersion - 1).ToList();
                    int curPos = curVer.Count(e => e.Outcome == "exact_hit" || e.Outcome == "edited_hit" || e.Outcome == "assisted_seed");
                    int curDen = curPos + curVer.Count(e => e.Outcome == "short_miss");
                    int prevPos = prevVer.Count(e => e.Outcome == "exact_hit" || e.Outcome == "edited_hit" || e.Outcome == "assisted_seed");
                    int prevDen = prevPos + prevVer.Count(e => e.Outcome == "short_miss");
                    if (curDen >= 10 && prevDen >= 5)
                    {
                        double curRate = (double)curPos / curDen;
                        double prevRate = (double)prevPos / prevDen;
                        if (prevRate - curRate > 0.10)
                        {
                            sum.RegressionAlert = true;
                            sum.RegressionMessage = string.Format("策略 v{0} 短句采纳率 ({1:P0}) 较 v{2} ({3:P0}) 下降超 10%，建议一键回滚。",
                                activePolicyVersion, curRate, activePolicyVersion - 1, prevRate);
                        }
                    }
                }

                return sum;
            }
        }
    }

    public static class EvolutionRunStore
    {
        public static List<EvolutionRunRecord> Load()
        {
            try
            {
                if (!File.Exists(AppPaths.EvolutionRunsPath)) return new List<EvolutionRunRecord>();
                string json = File.ReadAllText(AppPaths.EvolutionRunsPath, Encoding.UTF8);
                return JsonUtil.Serializer.Deserialize<List<EvolutionRunRecord>>(json) ?? new List<EvolutionRunRecord>();
            }
            catch
            {
                return new List<EvolutionRunRecord>();
            }
        }

        public static void Save(List<EvolutionRunRecord> runs)
        {
            try
            {
                var trimmed = (runs ?? new List<EvolutionRunRecord>()).Take(20).ToList();
                JsonUtil.AtomicWrite(AppPaths.EvolutionRunsPath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(trimmed)));
            }
            catch (Exception ex)
            {
                AppLog.Error("EvolutionRunStore.Save failed: " + ex.Message);
            }
        }

        public static void Prepend(EvolutionRunRecord record)
        {
            var list = Load();
            list.Insert(0, record);
            Save(list);
        }

        public static void UpdateStatus(string runId, string newStatus, int? appliedVersion)
        {
            var list = Load();
            var item = list.FirstOrDefault(r => r.RunId == runId);
            if (item != null)
            {
                item.Status = newStatus;
                if (appliedVersion.HasValue) item.AppliedPolicyVersion = appliedVersion.Value;
                Save(list);
            }
        }
    }
}
