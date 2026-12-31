using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace LarkPredictWin
{
    public enum GateReason
    {
        MessageCap,
        DismissedMessage,
        QuietMode,
        GroupMentionGate,
        Cooldown
    }

    public static class GateReasonUtil
    {
        public static string Key(GateReason r)
        {
            switch (r)
            {
                case GateReason.MessageCap: return "messageCap";
                case GateReason.DismissedMessage: return "dismissedMessage";
                case GateReason.QuietMode: return "quietMode";
                case GateReason.GroupMentionGate: return "groupMentionGate";
                case GateReason.Cooldown: return "cooldown";
                default: return "unknown";
            }
        }
    }

    /// <summary>
    /// Enforces max 2 automatic impressions per incoming message and remembers explicit dismissals
    /// across chat switches (500-entry LRU). Manual triggers bypass this gate.
    /// </summary>
    public sealed class ImpressionGate
    {
        private sealed class Entry
        {
            public int Count;
            public bool Dismissed;
        }

        private readonly Dictionary<string, Entry> _entries = new Dictionary<string, Entry>(StringComparer.Ordinal);
        private readonly List<string> _order = new List<string>();

        public static string MakeKey(string conversationKey, string lastIncomingMsgId)
        {
            return (conversationKey ?? "").Trim() + "||" + (lastIncomingMsgId ?? "").Trim();
        }

        private void Touch(string key)
        {
            _order.Remove(key);
            _order.Add(key);
            while (_order.Count > 500)
            {
                string evicted = _order[0];
                _order.RemoveAt(0);
                _entries.Remove(evicted);
            }
        }

        public GateReason? Rejection(string key, bool manual)
        {
            if (manual || string.IsNullOrEmpty(key)) return null;
            Entry e;
            if (!_entries.TryGetValue(key, out e)) return null;
            Touch(key);
            if (e.Dismissed) return GateReason.DismissedMessage;
            return e.Count >= 2 ? (GateReason?)GateReason.MessageCap : null;
        }

        public void Shown(string key, bool manual)
        {
            if (manual || string.IsNullOrEmpty(key)) return;
            Entry e;
            if (!_entries.TryGetValue(key, out e))
            {
                e = new Entry();
                _entries[key] = e;
            }
            e.Count++;
            Touch(key);
        }

        public void Dismiss(string key)
        {
            if (string.IsNullOrEmpty(key)) return;
            Entry e;
            if (!_entries.TryGetValue(key, out e))
            {
                e = new Entry();
                _entries[key] = e;
            }
            e.Dismissed = true;
            Touch(key);
        }
    }

    /// <summary>
    /// Automatically silences noisy group/thread chats for 12 hours after consecutive dismissals or ignores.
    /// Resets immediately on adoption, self-reply, mention, or manual trigger. P2P chats are exempt.
    /// </summary>
    public sealed class ChatQuietTracker
    {
        public enum Interaction { Adopted, Replied, Dismissed, Ignored }

        private sealed class State
        {
            public int Dismisses;
            public int Ignores;
            public DateTime? QuietUntilUtc;
            public Dictionary<string, string> PendingByConv = new Dictionary<string, string>(StringComparer.Ordinal);
        }

        private readonly Dictionary<string, State> _chats = new Dictionary<string, State>(StringComparer.OrdinalIgnoreCase);

        public static bool IsGroupChatType(string chatType)
        {
            return !FeishuReactionCatalog.IsCasualChatType(chatType);
        }

        public void Reset(string chatKey)
        {
            if (string.IsNullOrEmpty(chatKey)) return;
            _chats.Remove(chatKey);
        }

        public void Shown(string impressionKey, string conversationKey, string chatKey, string chatType, EffectiveChatPolicy policy)
        {
            if (policy == null || !policy.QuietModeEnabled || !IsGroupChatType(chatType) || string.IsNullOrEmpty(chatKey)) return;
            State st;
            if (!_chats.TryGetValue(chatKey, out st))
            {
                st = new State();
                _chats[chatKey] = st;
            }
            st.PendingByConv[conversationKey ?? chatKey] = impressionKey;
        }

        public void Record(Interaction interaction, string impressionKey, string conversationKey, string chatKey, EffectiveChatPolicy policy, DateTime? nowUtc = null)
        {
            if (string.IsNullOrEmpty(chatKey)) return;
            if (policy == null || !policy.QuietModeEnabled || interaction == Interaction.Adopted || interaction == Interaction.Replied)
            {
                Reset(chatKey);
                return;
            }
            State st;
            if (!_chats.TryGetValue(chatKey, out st)) return;
            string conv = conversationKey ?? chatKey;
            string pendingKey;
            if (!st.PendingByConv.TryGetValue(conv, out pendingKey) || !string.Equals(pendingKey, impressionKey, StringComparison.Ordinal))
                return;

            st.PendingByConv.Remove(conv);
            st.Dismisses = interaction == Interaction.Dismissed ? st.Dismisses + 1 : 0;
            st.Ignores = interaction == Interaction.Ignored ? st.Ignores + 1 : 0;
            DateTime now = nowUtc ?? DateTime.UtcNow;
            if (st.Dismisses >= policy.QuietAfterDismisses || st.Ignores >= policy.QuietAfterIgnores)
            {
                st.QuietUntilUtc = now.AddHours(12);
            }
        }

        public bool IsQuiet(string impressionKey, string conversationKey, string chatKey, string chatType, EffectiveChatPolicy policy, bool mentioned, bool manual, bool capped = false, DateTime? nowUtc = null)
        {
            if (string.IsNullOrEmpty(chatKey)) return false;
            if (policy == null || !policy.QuietModeEnabled || !IsGroupChatType(chatType) || manual || mentioned)
            {
                Reset(chatKey);
                return false;
            }
            DateTime now = nowUtc ?? DateTime.UtcNow;
            State st;
            if (!_chats.TryGetValue(chatKey, out st)) return false;
            if (st.QuietUntilUtc.HasValue)
            {
                if (now < st.QuietUntilUtc.Value) return true;
                Reset(chatKey);
                return false;
            }
            string conv = conversationKey ?? chatKey;
            string prev;
            if (st.PendingByConv.TryGetValue(conv, out prev) && (!string.Equals(prev, impressionKey, StringComparison.Ordinal) || capped))
            {
                Record(Interaction.Ignored, prev, conv, chatKey, policy, now);
            }
            return _chats.TryGetValue(chatKey, out st) && st.QuietUntilUtc.HasValue;
        }
    }

    /// <summary>
    /// Adaptive burst-debounce policy (ENG-002), aligned 1:1 with macOS BurstDebouncePolicy:
    /// chat switch = 0ms, P2P or @mention = 200ms (550ms in flight), group burst = 1200ms (1500ms in flight).
    /// </summary>
    public static class BurstDebouncePolicy
    {
        public const int P2pIdleDelayMs = 200;
        public const int P2pInFlightDelayMs = 550;
        public const int GroupBurstIdleDelayMs = 1200;
        public const int GroupBurstInFlightDelayMs = 1500;

        public static int DelayMilliseconds(bool isChatSwitch, string chatType, bool isOwnerMentioned, bool isPredictionInFlight)
        {
            if (isChatSwitch) return 0;
            if (FeishuReactionCatalog.IsCasualChatType(chatType) || isOwnerMentioned)
            {
                return isPredictionInFlight ? P2pInFlightDelayMs : P2pIdleDelayMs;
            }
            return isPredictionInFlight ? GroupBurstInFlightDelayMs : GroupBurstIdleDelayMs;
        }
    }

    public enum DraftAdoptionTransition
    {
        StayTracking,
        LikelySent,
        Abandoned,
        Cleared,
        Expired
    }

    /// <summary>
    /// Tracks fill-mode pill adoptions (ER-2026-03) to distinguish user Enter-send from draft-clear abandonment.
    /// Switching chats stops active tracking without marking abandoned because Feishu preserves drafts per chat.
    /// </summary>
    public sealed class DraftAdoptionTracker
    {
        public const double MinPasteGraceSeconds = 0.35;
        public const double EnterSendWindowSeconds = 2.5;
        public const double PasteAppearTimeoutSeconds = 3.0;
        public const double MaxTrackingWindowSeconds = 180.0;

        private string _eventId = "";
        private string _chatKey = "";
        private DateTime _pastedAtUtc = DateTime.MinValue;
        private bool _sawDraftNonEmpty;
        private DateTime? _enterPressedAtUtc;

        public string ActiveEventId { get { return _eventId; } }

        public void BeginTracking(string eventId, string chatKey, string pastedText, DateTime? nowUtc = null)
        {
            string cleanId = (eventId ?? "").Trim();
            string cleanChat = (chatKey ?? "").Trim();
            string cleanText = (pastedText ?? "").Trim();
            if (cleanId.Length == 0 || cleanChat.Length == 0 || cleanText.Length == 0)
            {
                Reset();
                return;
            }
            _eventId = cleanId;
            _chatKey = cleanChat;
            _pastedAtUtc = nowUtc ?? DateTime.UtcNow;
            _sawDraftNonEmpty = false;
            _enterPressedAtUtc = null;
        }

        public void NoteEnterPressed(string chatKey = "", DateTime? nowUtc = null)
        {
            if (string.IsNullOrEmpty(_eventId)) return;
            string cleanChat = (chatKey ?? "").Trim();
            if (cleanChat.Length > 0 && !string.Equals(cleanChat, _chatKey, StringComparison.Ordinal)) return;
            _enterPressedAtUtc = nowUtc ?? DateTime.UtcNow;
        }

        public DraftAdoptionTransition ObserveDraft(string draftText, string chatKey, out string affectedEventId, DateTime? nowUtc = null)
        {
            affectedEventId = "";
            if (string.IsNullOrEmpty(_eventId)) return DraftAdoptionTransition.StayTracking;

            DateTime now = nowUtc ?? DateTime.UtcNow;
            string cleanChat = (chatKey ?? "").Trim();
            if (cleanChat.Length > 0 && !string.Equals(cleanChat, _chatKey, StringComparison.Ordinal))
            {
                Reset();
                return DraftAdoptionTransition.Cleared;
            }

            double elapsedSincePaste = (now - _pastedAtUtc).TotalSeconds;
            if (elapsedSincePaste > MaxTrackingWindowSeconds)
            {
                Reset();
                return DraftAdoptionTransition.Expired;
            }

            string cleanDraft = (draftText ?? "").Trim();
            if (cleanDraft.Length > 0)
            {
                _sawDraftNonEmpty = true;
                if (_enterPressedAtUtc.HasValue && (now - _enterPressedAtUtc.Value).TotalSeconds > EnterSendWindowSeconds)
                {
                    _enterPressedAtUtc = null;
                }
                return DraftAdoptionTransition.StayTracking;
            }

            if (_enterPressedAtUtc.HasValue && (now - _enterPressedAtUtc.Value).TotalSeconds <= EnterSendWindowSeconds)
            {
                affectedEventId = _eventId;
                Reset();
                return DraftAdoptionTransition.LikelySent;
            }

            if (_sawDraftNonEmpty && elapsedSincePaste >= MinPasteGraceSeconds)
            {
                affectedEventId = _eventId;
                Reset();
                return DraftAdoptionTransition.Abandoned;
            }

            if (!_sawDraftNonEmpty && elapsedSincePaste > PasteAppearTimeoutSeconds)
            {
                Reset();
                return DraftAdoptionTransition.Expired;
            }

            return DraftAdoptionTransition.StayTracking;
        }

        public void Reset()
        {
            _eventId = "";
            _chatKey = "";
            _pastedAtUtc = DateTime.MinValue;
            _sawDraftNonEmpty = false;
            _enterPressedAtUtc = null;
        }
    }

    public sealed class ChatPolicyOverride
    {
        public string ChatName { get; set; }
        public int? MaxReplyChars { get; set; }
        public bool? SuppressUnlessMentioned { get; set; }
        public bool? QuietModeEnabled { get; set; }
        public int? MaxContextMessages { get; set; }
        public string ToneNote { get; set; }
        public List<string> ExtraAvoidPhrases { get; set; }
        public string ReactionSensitivity { get; set; }
        public List<string> PreferredEmojis { get; set; }

        public ChatPolicyOverride()
        {
            ChatName = "";
            ToneNote = "";
            ExtraAvoidPhrases = new List<string>();
            ReactionSensitivity = "";
            PreferredEmojis = new List<string>();
        }
    }

    /// <summary>
    /// Hot-updatable strategy policy aligned 1:1 with macOS LarkPredict:
    /// - Hard guardrails: maxReplyChars clamped <= 35, quietAfterDismisses 1..5, quietAfterIgnores 2..10, maxReactions 1..3.
    /// - Never touches auto-send safety or credentials.
    /// </summary>
    public sealed class StrategyPolicy
    {
        public int Version { get; set; }
        public string UpdatedAtUtc { get; set; }
        public string LastRationale { get; set; }
        public int CooldownSeconds { get; set; }
        public int MaxContextMessages { get; set; }
        public bool SuppressInGroupUnlessMentioned { get; set; }
        public bool QuietModeEnabled { get; set; }
        public int QuietAfterDismisses { get; set; }
        public int QuietAfterIgnores { get; set; }
        public int MaxReplyChars { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public List<ChatPolicyOverride> PerChatOverrides { get; set; }

        // Reaction droplet policy (aligned with macOS ReactionPolicy)
        public bool ReactionEnabled { get; set; }
        public bool AlwaysShowReactions { get; set; }
        public string ReactionSensitivity { get; set; } // "conservative" | "balanced" | "proactive"
        public int MaxReactions { get; set; }
        public List<string> PreferredReactionEmojis { get; set; }
        public List<string> ReactionTriggerHints { get; set; }

        public StrategyPolicy()
        {
            Version = 1;
            UpdatedAtUtc = DateTime.UtcNow.ToString("o");
            LastRationale = "初始默认策略";
            CooldownSeconds = 8;
            MaxContextMessages = 12;
            SuppressInGroupUnlessMentioned = false;
            QuietModeEnabled = true;
            QuietAfterDismisses = 2;
            QuietAfterIgnores = 4;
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

            ReactionEnabled = true;
            AlwaysShowReactions = true;
            ReactionSensitivity = "balanced";
            MaxReactions = 2;
            PreferredReactionEmojis = new List<string> { "OK", "THUMBSUP", "DONE", "Get", "JIAYI", "THANKS", "OnIt", "APPLAUSE", "LAUGH", "SALUTE" };
            ReactionTriggerHints = new List<string>
            {
                "对方同步进度、通知完成或表达感谢时，优先推荐 OK、THUMBSUP、DONE 或 THANKS",
                "私聊闲聊抛梗或轻松吐槽时，可推荐 LAUGH、LOL 或 HUSKY"
            };
        }

        public void Sanitize()
        {
            if (Version < 1) Version = 1;
            CooldownSeconds = Math.Max(3, Math.Min(60, CooldownSeconds));
            MaxContextMessages = Math.Max(4, Math.Min(20, MaxContextMessages));
            QuietAfterDismisses = Math.Max(1, Math.Min(5, QuietAfterDismisses <= 0 ? 2 : QuietAfterDismisses));
            QuietAfterIgnores = Math.Max(2, Math.Min(10, QuietAfterIgnores <= 0 ? 4 : QuietAfterIgnores));
            MaxReplyChars = Math.Max(8, Math.Min(35, MaxReplyChars));
            ToneDirectives = CleanList(ToneDirectives, 6, 80);
            AvoidPhrases = CleanList(AvoidPhrases, 12, 40);
            IntentPresets = CleanList(IntentPresets, 4, 12);
            if (IntentPresets.Count == 0) IntentPresets = new List<string> { "确认", "追问", "推进" };
            ExtraStyleSamples = CleanList(ExtraStyleSamples, 8, 60);

            MaxReactions = Math.Max(1, Math.Min(3, MaxReactions <= 0 ? 2 : MaxReactions));
            ReactionSensitivity = NormalizeSensitivity(ReactionSensitivity, "balanced");
            PreferredReactionEmojis = CleanEmojiList(PreferredReactionEmojis, 12);
            if (PreferredReactionEmojis.Count == 0)
                PreferredReactionEmojis = new List<string> { "OK", "THUMBSUP", "DONE", "Get", "THANKS", "OnIt" };
            ReactionTriggerHints = CleanList(ReactionTriggerHints, 4, 80);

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
                ov.ReactionSensitivity = string.IsNullOrWhiteSpace(ov.ReactionSensitivity)
                    ? ""
                    : NormalizeSensitivity(ov.ReactionSensitivity, "");
                ov.PreferredEmojis = CleanEmojiList(ov.PreferredEmojis, 8);
                cleanedOverrides.Add(ov);
                if (cleanedOverrides.Count >= 20) break;
            }
            PerChatOverrides = cleanedOverrides;
        }

        public static string NormalizeSensitivity(string raw, string fallback)
        {
            string s = (raw ?? "").Trim().ToLowerInvariant();
            if (s == "conservative" || s == "balanced" || s == "proactive") return s;
            return fallback;
        }

        public static List<string> CleanEmojiList(List<string> src, int maxCount)
        {
            var res = new List<string>();
            if (src == null) return res;
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var raw in src)
            {
                string canonical = FeishuReactionCatalog.Normalize(raw);
                if (canonical != null && seen.Add(canonical)) res.Add(canonical);
                if (res.Count >= maxCount) break;
            }
            return res;
        }

        public EffectiveChatPolicy ResolveForChat(string chatName)
        {
            var eff = new EffectiveChatPolicy
            {
                PolicyVersion = Version,
                CooldownSeconds = CooldownSeconds,
                MaxContextMessages = MaxContextMessages,
                SuppressUnlessMentioned = SuppressInGroupUnlessMentioned,
                QuietModeEnabled = QuietModeEnabled,
                QuietAfterDismisses = QuietAfterDismisses,
                QuietAfterIgnores = QuietAfterIgnores,
                MaxReplyChars = MaxReplyChars,
                ToneDirectives = new List<string>(ToneDirectives ?? new List<string>()),
                AvoidPhrases = new List<string>(AvoidPhrases ?? new List<string>()),
                IntentPresets = new List<string>(IntentPresets ?? new List<string>()),
                ExtraStyleSamples = new List<string>(ExtraStyleSamples ?? new List<string>()),
                ChatToneNote = "",
                ReactionEnabled = ReactionEnabled,
                AlwaysShowReactions = AlwaysShowReactions,
                ReactionSensitivity = NormalizeSensitivity(ReactionSensitivity, "balanced"),
                MaxReactions = MaxReactions,
                PreferredReactionEmojis = new List<string>(PreferredReactionEmojis ?? new List<string>()),
                PerChatPreferredReactionEmojis = new List<string>(),
                ReactionTriggerHints = new List<string>(ReactionTriggerHints ?? new List<string>())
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
                    if (ov.QuietModeEnabled.HasValue) eff.QuietModeEnabled = ov.QuietModeEnabled.Value;
                    if (!string.IsNullOrWhiteSpace(ov.ToneNote)) eff.ChatToneNote = ov.ToneNote;
                    if (!string.IsNullOrWhiteSpace(ov.ReactionSensitivity))
                        eff.ReactionSensitivity = NormalizeSensitivity(ov.ReactionSensitivity, eff.ReactionSensitivity);
                    if (ov.ExtraAvoidPhrases != null && ov.ExtraAvoidPhrases.Count > 0)
                    {
                        foreach (var p in ov.ExtraAvoidPhrases)
                            if (!eff.AvoidPhrases.Contains(p)) eff.AvoidPhrases.Add(p);
                    }
                    if (ov.PreferredEmojis != null && ov.PreferredEmojis.Count > 0)
                    {
                        eff.PerChatPreferredReactionEmojis = CleanEmojiList(ov.PreferredEmojis, 8);
                        var merged = new List<string>(eff.PerChatPreferredReactionEmojis);
                        foreach (var g in eff.PreferredReactionEmojis)
                            if (!merged.Contains(g, StringComparer.OrdinalIgnoreCase)) merged.Add(g);
                        eff.PreferredReactionEmojis = merged;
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
        public bool QuietModeEnabled { get; set; }
        public int QuietAfterDismisses { get; set; }
        public int QuietAfterIgnores { get; set; }
        public int MaxReplyChars { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public string ChatToneNote { get; set; }

        public bool ReactionEnabled { get; set; }
        public bool AlwaysShowReactions { get; set; }
        public string ReactionSensitivity { get; set; }
        public int MaxReactions { get; set; }
        public List<string> PreferredReactionEmojis { get; set; }
        public List<string> PerChatPreferredReactionEmojis { get; set; }
        public List<string> ReactionTriggerHints { get; set; }

        public EffectiveChatPolicy()
        {
            PolicyVersion = 1;
            CooldownSeconds = 8;
            MaxContextMessages = 12;
            QuietModeEnabled = true;
            QuietAfterDismisses = 2;
            QuietAfterIgnores = 4;
            MaxReplyChars = 25;
            ToneDirectives = new List<string>();
            AvoidPhrases = new List<string>();
            IntentPresets = new List<string> { "确认", "追问", "推进" };
            ExtraStyleSamples = new List<string>();
            ChatToneNote = "";
            ReactionEnabled = true;
            AlwaysShowReactions = true;
            ReactionSensitivity = "balanced";
            MaxReactions = 2;
            PreferredReactionEmojis = new List<string> { "OK", "THUMBSUP", "DONE", "Get", "THANKS", "OnIt" };
            PerChatPreferredReactionEmojis = new List<string>();
            ReactionTriggerHints = new List<string>();
        }
    }

    public sealed class PolicyChange
    {
        public string Field { get; set; }
        public string ChatName { get; set; }
        public string ChatField { get; set; }
        public string Reason { get; set; }
    }

    public sealed class PolicyPatch
    {
        public int? MaxReplyChars { get; set; }
        public int? CooldownSeconds { get; set; }
        public int? MaxContextMessages { get; set; }
        public bool? SuppressInGroupUnlessMentioned { get; set; }
        public bool? QuietModeEnabled { get; set; }
        public int? QuietAfterDismisses { get; set; }
        public int? QuietAfterIgnores { get; set; }
        public List<string> ToneDirectives { get; set; }
        public List<string> AvoidPhrases { get; set; }
        public List<string> IntentPresets { get; set; }
        public List<string> ExtraStyleSamples { get; set; }
        public bool? ReactionEnabled { get; set; }
        public bool? AlwaysShowReactions { get; set; }
        public string ReactionSensitivity { get; set; }
        public int? MaxReactions { get; set; }
        public List<string> PreferredReactionEmojis { get; set; }
        public List<string> ReactionTriggerHints { get; set; }
        public List<ChatPolicyOverride> PerChatOverrides { get; set; }
    }

    public sealed class PolicyProposal
    {
        public bool ShouldUpdate { get; set; }
        public string Rationale { get; set; }
        public string ExpectedLift { get; set; }
        public string Confidence { get; set; }
        public PolicyPatch Patch { get; set; }
        public List<PolicyChange> Changes { get; set; }
        public List<string> EditAssemblyErrors { get; set; }
    }

    public sealed class ProposalReview
    {
        public StrategyPolicy Candidate { get; set; }
        public List<string> Differences { get; set; }
        public List<string> Errors { get; set; }
        public bool Valid { get { return (Errors == null || Errors.Count == 0) && Differences != null && Differences.Count > 0; } }
        public string Rationale { get { return Differences != null ? string.Join(Environment.NewLine, Differences) : ""; } }

        public ProposalReview()
        {
            Differences = new List<string>();
            Errors = new List<string>();
        }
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
                // Migrate legacy policy files missing newly added Mac-parity defaults
                if (!json.Contains("\"QuietModeEnabled\"")) p.QuietModeEnabled = true;
                if (!json.Contains("\"QuietAfterDismisses\"")) p.QuietAfterDismisses = 2;
                if (!json.Contains("\"QuietAfterIgnores\"")) p.QuietAfterIgnores = 4;
                if (!json.Contains("\"ReactionEnabled\"")) p.ReactionEnabled = true;
                if (!json.Contains("\"AlwaysShowReactions\"")) p.AlwaysShowReactions = true;
                if (!json.Contains("\"MaxReactions\"")) p.MaxReactions = 2;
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

        /// <summary>
        /// Pure in-memory preview of applying a patch with empty-list protection (never clears existing rule lists).
        /// </summary>
        public static StrategyPolicy PreviewPatch(StrategyPolicy current, PolicyPatch patch, string rationale)
        {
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
                if (patch.QuietModeEnabled.HasValue) next.QuietModeEnabled = patch.QuietModeEnabled.Value;
                if (patch.QuietAfterDismisses.HasValue) next.QuietAfterDismisses = patch.QuietAfterDismisses.Value;
                if (patch.QuietAfterIgnores.HasValue) next.QuietAfterIgnores = patch.QuietAfterIgnores.Value;
                // Empty-list protection: skip empty [] so existing rules are never wiped accidentally.
                if (patch.ToneDirectives != null && patch.ToneDirectives.Count > 0) next.ToneDirectives = patch.ToneDirectives;
                if (patch.AvoidPhrases != null && patch.AvoidPhrases.Count > 0) next.AvoidPhrases = patch.AvoidPhrases;
                if (patch.IntentPresets != null && patch.IntentPresets.Count > 0) next.IntentPresets = patch.IntentPresets;
                if (patch.ExtraStyleSamples != null && patch.ExtraStyleSamples.Count > 0) next.ExtraStyleSamples = patch.ExtraStyleSamples;

                if (patch.ReactionEnabled.HasValue) next.ReactionEnabled = patch.ReactionEnabled.Value;
                if (patch.AlwaysShowReactions.HasValue) next.AlwaysShowReactions = patch.AlwaysShowReactions.Value;
                if (!string.IsNullOrWhiteSpace(patch.ReactionSensitivity))
                    next.ReactionSensitivity = StrategyPolicy.NormalizeSensitivity(patch.ReactionSensitivity, next.ReactionSensitivity);
                if (patch.MaxReactions.HasValue) next.MaxReactions = patch.MaxReactions.Value;
                if (patch.PreferredReactionEmojis != null && patch.PreferredReactionEmojis.Count > 0)
                {
                    var cleaned = StrategyPolicy.CleanEmojiList(patch.PreferredReactionEmojis, 12);
                    if (cleaned.Count > 0) next.PreferredReactionEmojis = cleaned;
                }
                if (patch.ReactionTriggerHints != null && patch.ReactionTriggerHints.Count > 0) next.ReactionTriggerHints = patch.ReactionTriggerHints;

                if (patch.PerChatOverrides != null && patch.PerChatOverrides.Count > 0)
                {
                    foreach (var ov in patch.PerChatOverrides)
                    {
                        if (ov == null || string.IsNullOrWhiteSpace(ov.ChatName)) continue;
                        string keyName = ov.ChatName.Trim();
                        var existing = next.PerChatOverrides.FirstOrDefault(x => string.Equals(x.ChatName, keyName, StringComparison.OrdinalIgnoreCase));
                        if (existing == null)
                        {
                            existing = new ChatPolicyOverride { ChatName = keyName };
                            next.PerChatOverrides.Add(existing);
                        }
                        if (ov.MaxReplyChars.HasValue) existing.MaxReplyChars = ov.MaxReplyChars.Value;
                        if (ov.MaxContextMessages.HasValue) existing.MaxContextMessages = ov.MaxContextMessages.Value;
                        if (ov.SuppressUnlessMentioned.HasValue) existing.SuppressUnlessMentioned = ov.SuppressUnlessMentioned.Value;
                        if (ov.QuietModeEnabled.HasValue) existing.QuietModeEnabled = ov.QuietModeEnabled.Value;
                        if (!string.IsNullOrWhiteSpace(ov.ToneNote)) existing.ToneNote = ov.ToneNote.Trim();
                        if (!string.IsNullOrWhiteSpace(ov.ReactionSensitivity))
                            existing.ReactionSensitivity = StrategyPolicy.NormalizeSensitivity(ov.ReactionSensitivity, existing.ReactionSensitivity);
                        if (ov.ExtraAvoidPhrases != null && ov.ExtraAvoidPhrases.Count > 0) existing.ExtraAvoidPhrases = ov.ExtraAvoidPhrases;
                        if (ov.PreferredEmojis != null && ov.PreferredEmojis.Count > 0)
                        {
                            var cleaned = StrategyPolicy.CleanEmojiList(ov.PreferredEmojis, 8);
                            if (cleaned.Count > 0) existing.PreferredEmojis = cleaned;
                        }
                    }
                }
            }

            next.Sanitize();
            return next;
        }

        public static StrategyPolicy ApplyPatch(StrategyPolicy current, PolicyPatch patch, string rationale)
        {
            ArchiveVersion(current);
            var next = PreviewPatch(current, patch, rationale);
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

    /// <summary>
    /// Deterministic proposal validator ported from macOS `ProposalReview.swift`:
    /// computes real field-by-field diffs ("字段：旧值 → 新值｜原因"), checks consistency between
    /// declared `changes` and effective `patch`, and blocks approval of invalid/empty proposals.
    /// </summary>
    public static class StrategyProposalValidator
    {
        private sealed class DiffItem
        {
            public string FieldKey;
            public string SubField;
            public string Label;
            public string OldVal;
            public string NewVal;
        }

        public static ProposalReview Validate(PolicyProposal proposal, StrategyPolicy current, bool allowLegacy = true)
        {
            var review = new ProposalReview();
            if (current == null) current = new StrategyPolicy();
            var basePolicy = current.Clone();
            if (proposal == null)
            {
                review.Candidate = basePolicy;
                review.Errors.Add("缺少提案内容");
                return review;
            }

            var candidate = PolicyStore.PreviewPatch(basePolicy, proposal.Patch, proposal.Rationale);
            review.Candidate = candidate;

            if (proposal.EditAssemblyErrors != null)
            {
                foreach (var err in proposal.EditAssemblyErrors)
                {
                    if (!string.IsNullOrWhiteSpace(err)) review.Errors.Add(err);
                }
            }

            var diffs = ComputeDiffs(basePolicy, candidate);
            if (!proposal.ShouldUpdate || diffs.Count == 0)
            {
                review.Errors.Add("没有实际生效的字段变更");
            }

            var reasons = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (proposal.Changes != null && proposal.Changes.Count > 0)
            {
                foreach (var ch in proposal.Changes)
                {
                    if (ch == null) continue;
                    string key = BuildChangeKey(ch.Field, ch.ChatName, ch.ChatField);
                    string r = (ch.Reason ?? "").Trim();
                    if (r.Length == 0)
                    {
                        review.Errors.Add(key + " 必须填写变更原因");
                        continue;
                    }
                    if (!reasons.ContainsKey(key)) reasons[key] = r;
                }

                var missingSeen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var d in diffs)
                {
                    string specific = !string.IsNullOrEmpty(d.SubField) ? (d.FieldKey + "." + d.SubField) : d.FieldKey;
                    if (!reasons.ContainsKey(specific) && !reasons.ContainsKey(d.FieldKey))
                    {
                        if (missingSeen.Add(d.FieldKey))
                            review.Errors.Add("生效字段 " + d.FieldKey + " 缺少对应的 changes 原因说明");
                    }
                }
            }
            else if (!allowLegacy && review.Errors.Count == 0)
            {
                review.Errors.Add("缺少结构化改动清单 (changes)");
            }

            foreach (var d in diffs)
            {
                string specific = !string.IsNullOrEmpty(d.SubField) ? (d.FieldKey + "." + d.SubField) : d.FieldKey;
                string reason;
                if (!reasons.TryGetValue(specific, out reason) && !reasons.TryGetValue(d.FieldKey, out reason))
                {
                    reason = (proposal.Changes == null || proposal.Changes.Count == 0) && allowLegacy
                        ? "旧格式提案未分项说明"
                        : "缺少原因";
                }
                review.Differences.Add(string.Format("{0}：{1} → {2}｜{3}", d.Label, d.OldVal, d.NewVal, reason));
            }
            return review;
        }

        public static string BuildChangeKey(string field, string chatName, string chatField)
        {
            string f = (field ?? "").Trim();
            string cn = (chatName ?? "").Trim();
            string cf = (chatField ?? "").Trim();
            if (cn.Length == 0) return f;
            string prefix = "perChatOverrides[" + cn + "]";
            return cf.Length > 0 ? (prefix + "." + cf) : prefix;
        }

        private static List<DiffItem> ComputeDiffs(StrategyPolicy oldP, StrategyPolicy newP)
        {
            var list = new List<DiffItem>();
            Action<string, string, string, string, string> cmp = (fieldKey, sub, label, a, b) =>
            {
                if (string.Equals(a, b, StringComparison.Ordinal)) return;
                list.Add(new DiffItem { FieldKey = fieldKey, SubField = sub, Label = label, OldVal = a, NewVal = b });
            };

            cmp("cooldownSeconds", null, "cooldownSeconds", oldP.CooldownSeconds.ToString(), newP.CooldownSeconds.ToString());
            cmp("maxContextMessages", null, "maxContextMessages", oldP.MaxContextMessages.ToString(), newP.MaxContextMessages.ToString());
            cmp("suppressInGroupUnlessMentioned", null, "suppressInGroupUnlessMentioned", oldP.SuppressInGroupUnlessMentioned.ToString().ToLowerInvariant(), newP.SuppressInGroupUnlessMentioned.ToString().ToLowerInvariant());
            cmp("quietModeEnabled", null, "quietModeEnabled", oldP.QuietModeEnabled.ToString().ToLowerInvariant(), newP.QuietModeEnabled.ToString().ToLowerInvariant());
            cmp("quietAfterDismisses", null, "quietAfterDismisses", oldP.QuietAfterDismisses.ToString(), newP.QuietAfterDismisses.ToString());
            cmp("quietAfterIgnores", null, "quietAfterIgnores", oldP.QuietAfterIgnores.ToString(), newP.QuietAfterIgnores.ToString());
            cmp("maxReplyChars", null, "maxReplyChars", oldP.MaxReplyChars.ToString(), newP.MaxReplyChars.ToString());
            cmp("toneDirectives", null, "toneDirectives", FormatList(oldP.ToneDirectives), FormatList(newP.ToneDirectives));
            cmp("avoidPhrases", null, "avoidPhrases", FormatList(oldP.AvoidPhrases), FormatList(newP.AvoidPhrases));
            cmp("intentPresets", null, "intentPresets", FormatList(oldP.IntentPresets), FormatList(newP.IntentPresets));
            cmp("extraStyleSamples", null, "extraStyleSamples", FormatList(oldP.ExtraStyleSamples), FormatList(newP.ExtraStyleSamples));
            cmp("reactionEnabled", null, "reactionEnabled", oldP.ReactionEnabled.ToString().ToLowerInvariant(), newP.ReactionEnabled.ToString().ToLowerInvariant());
            cmp("alwaysShowReactions", null, "alwaysShowReactions", oldP.AlwaysShowReactions.ToString().ToLowerInvariant(), newP.AlwaysShowReactions.ToString().ToLowerInvariant());
            cmp("reactionSensitivity", null, "reactionSensitivity", oldP.ReactionSensitivity ?? "balanced", newP.ReactionSensitivity ?? "balanced");
            cmp("maxReactions", null, "maxReactions", oldP.MaxReactions.ToString(), newP.MaxReactions.ToString());
            cmp("preferredReactionEmojis", null, "preferredReactionEmojis", FormatList(oldP.PreferredReactionEmojis), FormatList(newP.PreferredReactionEmojis));
            cmp("reactionTriggerHints", null, "reactionTriggerHints", FormatList(oldP.ReactionTriggerHints), FormatList(newP.ReactionTriggerHints));

            var allChatNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var o in oldP.PerChatOverrides ?? new List<ChatPolicyOverride>()) allChatNames.Add(o.ChatName);
            foreach (var o in newP.PerChatOverrides ?? new List<ChatPolicyOverride>()) allChatNames.Add(o.ChatName);

            foreach (var cn in allChatNames.OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
            {
                var x = (oldP.PerChatOverrides ?? new List<ChatPolicyOverride>()).FirstOrDefault(o => string.Equals(o.ChatName, cn, StringComparison.OrdinalIgnoreCase)) ?? new ChatPolicyOverride { ChatName = cn };
                var y = (newP.PerChatOverrides ?? new List<ChatPolicyOverride>()).FirstOrDefault(o => string.Equals(o.ChatName, cn, StringComparison.OrdinalIgnoreCase)) ?? new ChatPolicyOverride { ChatName = cn };
                string fk = "perChatOverrides[" + cn + "]";

                cmp(fk, "maxReplyChars", cn + ".maxReplyChars",
                    x.MaxReplyChars.HasValue ? x.MaxReplyChars.Value.ToString() : "继承全局",
                    y.MaxReplyChars.HasValue ? y.MaxReplyChars.Value.ToString() : "继承全局");
                cmp(fk, "maxContextMessages", cn + ".maxContextMessages",
                    x.MaxContextMessages.HasValue ? x.MaxContextMessages.Value.ToString() : "继承全局",
                    y.MaxContextMessages.HasValue ? y.MaxContextMessages.Value.ToString() : "继承全局");
                cmp(fk, "suppressUnlessMentioned", cn + ".suppressUnlessMentioned",
                    x.SuppressUnlessMentioned.HasValue ? x.SuppressUnlessMentioned.Value.ToString().ToLowerInvariant() : "继承全局",
                    y.SuppressUnlessMentioned.HasValue ? y.SuppressUnlessMentioned.Value.ToString().ToLowerInvariant() : "继承全局");
                cmp(fk, "quietModeEnabled", cn + ".quietModeEnabled",
                    x.QuietModeEnabled.HasValue ? x.QuietModeEnabled.Value.ToString().ToLowerInvariant() : "继承全局",
                    y.QuietModeEnabled.HasValue ? y.QuietModeEnabled.Value.ToString().ToLowerInvariant() : "继承全局");
                cmp(fk, "toneNote", cn + ".toneNote", string.IsNullOrEmpty(x.ToneNote) ? "无" : x.ToneNote, string.IsNullOrEmpty(y.ToneNote) ? "无" : y.ToneNote);
                cmp(fk, "reactionSensitivity", cn + ".reactionSensitivity",
                    string.IsNullOrEmpty(x.ReactionSensitivity) ? "继承全局" : x.ReactionSensitivity,
                    string.IsNullOrEmpty(y.ReactionSensitivity) ? "继承全局" : y.ReactionSensitivity);
                cmp(fk, "extraAvoidPhrases", cn + ".extraAvoidPhrases", FormatList(x.ExtraAvoidPhrases), FormatList(y.ExtraAvoidPhrases));
                cmp(fk, "preferredEmojis", cn + ".preferredEmojis", FormatList(x.PreferredEmojis), FormatList(y.PreferredEmojis));
            }
            return list;
        }

        private static string FormatList(List<string> items)
        {
            if (items == null || items.Count == 0) return "[]";
            return "[" + string.Join(", ", items) + "]";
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

        public static bool IsNonTextPlaceholder(string text)
        {
            string t = (text ?? "").Trim().ToLowerInvariant();
            if (t.Length == 0) return false;
            return t == "[sticker]" || t == "[image]" || t == "[file]" || t == "[表情]" || t == "[图片]" || t == "[语音]";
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

        /// <summary>
        /// Mac-aligned outcome classifier:
        /// - Clicked pill with NO verified actual send -> `selected_unverified` (never inflates hit rate!).
        /// - Clicked pill whose actual short reply has similarity < 0.35 -> `short_miss`.
        /// - Clicked reaction droplet (not undone) -> `reaction_hit`.
        /// </summary>
        public static string Classify(string chosenText, string actualSentText, bool dismissedByUser, string chosenReactionEmoji = "", bool reactionUndone = false)
        {
            if (!string.IsNullOrWhiteSpace(chosenReactionEmoji) && !reactionUndone)
            {
                return "reaction_hit";
            }

            string chosen = (chosenText ?? "").Trim();
            string actual = (actualSentText ?? "").Trim();

            if (actual.Length == 0)
            {
                if (chosen.Length > 0) return "selected_unverified";
                return dismissedByUser ? "dismissed_noise" : "silent_ignore";
            }

            if (IsNonTextPlaceholder(actual))
            {
                return chosen.Length > 0 ? "selected_then_abandoned" : "non_text_isolated";
            }

            bool isLong = IsLongForm(actual);
            if (chosen.Length > 0)
            {
                if (isLong) return "assisted_seed";
                double sim = ComputeSimilarity(chosen, actual);
                if (sim >= 0.85) return "exact_hit";
                if (sim >= 0.35) return "edited_hit";
                return "short_miss";
            }

            return isLong ? "long_form_isolated" : "short_miss";
        }

        public static bool IsInScopeShort(string outcome)
        {
            return outcome == "exact_hit" || outcome == "edited_hit" || outcome == "short_miss";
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
        public long LastShownUnix { get; set; }
        public int ReshowCount { get; set; }
        public int PolicyVersion { get; set; }
        public string ChatId { get; set; }
        public string ChatName { get; set; }
        public string ChatType { get; set; }
        public string LastIncomingMsgId { get; set; }
        public string IncomingPreview { get; set; }
        public List<string> ShownSuggestions { get; set; }
        public List<string> ShownReactions { get; set; }
        public int ChosenIndex { get; set; } // -1 if none
        public string ChosenText { get; set; }
        public string ChosenReactionEmoji { get; set; }
        public bool ReactionUndone { get; set; }
        public bool Dismissed { get; set; }
        public bool Reconciled { get; set; }
        public string ActualSentText { get; set; }
        public string ActualSentKey { get; set; }
        public string Outcome { get; set; } // pending | exact_hit | edited_hit | assisted_seed | reaction_hit | short_miss | long_form_isolated | non_text_isolated | selected_then_abandoned | selected_unverified | dismissed_noise | silent_ignore | superseded
        public long LatencyMs { get; set; }
        public long ContextMs { get; set; }
        public long VisualMs { get; set; }
        public long LlmMs { get; set; }
        public long ReactionMs { get; set; }
        public bool UsedVisual { get; set; }
        public string ModelName { get; set; }

        public TelemetryEvent()
        {
            EventId = Guid.NewGuid().ToString("N").Substring(0, 12);
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            CreatedAtUnix = now;
            LastShownUnix = now;
            ReshowCount = 1;
            ChatId = "";
            ChatName = "";
            ChatType = "group";
            LastIncomingMsgId = "";
            ShownSuggestions = new List<string>();
            ShownReactions = new List<string>();
            ChosenIndex = -1;
            ChosenText = "";
            ChosenReactionEmoji = "";
            ActualSentText = "";
            ActualSentKey = "";
            Outcome = "pending";
            ModelName = "";
        }
    }

    public sealed class VersionScoreRow
    {
        public int Version { get; set; }
        public string FirstSeenDate { get; set; }
        public int Impressions { get; set; }
        public double NoReplyRate { get; set; }
        public int VerifiedHits { get; set; }
        public int InScope { get; set; }
        public double AdoptionRate { get; set; }
        public int SelectedUnverified { get; set; }
        public int ReactionHits { get; set; }
        public Dictionary<string, int> GateSuppressed { get; set; }
        public string DominantModel { get; set; }
        public bool Evaluable { get; set; }
        public int? ComparedTo { get; set; }
        public string Conclusion { get; set; } // "better" | "worse" | "flat" | "insufficient" | "modelChanged"

        public double VerifiedHitRate { get { return InScope > 0 ? (double)VerifiedHits / InScope : 0.0; } }

        public VersionScoreRow()
        {
            FirstSeenDate = "";
            GateSuppressed = new Dictionary<string, int>();
            DominantModel = "";
            Conclusion = "insufficient";
        }
    }

    public static class EvolutionGate
    {
        public static bool CanAutoRun(VersionScoreRow score, DateTime effectiveSinceUtc, bool hasPendingProposal, DateTime? lastAutoRunUtc, DateTime? nowUtc = null)
        {
            if (hasPendingProposal || score == null) return false;
            DateTime now = nowUtc ?? DateTime.UtcNow;
            if (lastAutoRunUtc.HasValue && (now - lastAutoRunUtc.Value).TotalHours < 20.0) return false;
            return score.Evaluable || ((now - effectiveSinceUtc).TotalDays >= 7.0 && score.Impressions >= 10);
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
        public int ReactionHits { get; set; }
        public double HitRate { get; set; }
    }

    public sealed class TelemetrySummary
    {
        public int TotalShown { get; set; }
        public int ReconciledTotal { get; set; }
        public int ExactHitCount { get; set; }
        public int EditedHitCount { get; set; }
        public int AssistedSeedCount { get; set; }
        public int ReactionHitCount { get; set; }
        public int ReactionShownCount { get; set; }
        public int ShortMissCount { get; set; }
        public int LongFormIsolatedCount { get; set; }
        public int SelectedAbandonedCount { get; set; }
        public int SelectedUnverifiedCount { get; set; }
        public int NoiseCount { get; set; }
        public long AvgLatencyMs { get; set; }
        public long AvgContextMs { get; set; }
        public long AvgVisualMs { get; set; }
        public long AvgLlmMs { get; set; }
        public long AvgReactionMs { get; set; }
        public double ShortReplyHitRate { get; set; }
        public double ZeroEditHitRate { get; set; }
        public double AdoptionRate { get; set; }
        public double NoReplyRate { get; set; }
        public double LongFormRatio { get; set; }
        public double NoiseRate { get; set; }
        public int NewSamplesSinceLastEvolution { get; set; }
        public bool RegressionAlert { get; set; }
        public string RegressionMessage { get; set; }
        public List<VersionScoreRow> VersionScoreboard { get; set; }
        public Dictionary<string, int> GateSuppressedTotals { get; set; }
        public List<ChatTelemetryStat> PerChat { get; set; }
        public List<TelemetryEvent> TopShortMisses { get; set; }
        public List<TelemetryEvent> TopEditedHits { get; set; }

        public TelemetrySummary()
        {
            RegressionMessage = "";
            VersionScoreboard = new List<VersionScoreRow>();
            GateSuppressedTotals = new Dictionary<string, int>();
            PerChat = new List<ChatTelemetryStat>();
            TopShortMisses = new List<TelemetryEvent>();
            TopEditedHits = new List<TelemetryEvent>();
        }
    }

    public sealed class TelemetryStore
    {
        private readonly object _lock = new object();
        private List<TelemetryEvent> _events = new List<TelemetryEvent>();
        private Dictionary<string, Dictionary<string, int>> _gateCountsByVersion = new Dictionary<string, Dictionary<string, int>>();
        private HashSet<string> _claimedActualSendKeys = new HashSet<string>(StringComparer.Ordinal);
        private long _lastEvolutionUnix = 0;

        private sealed class StoredBlob
        {
            public long LastEvolutionUnix { get; set; }
            public List<TelemetryEvent> Events { get; set; }
            public Dictionary<string, Dictionary<string, int>> GateCountsByVersion { get; set; }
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
                        _gateCountsByVersion = blob.GateCountsByVersion ?? new Dictionary<string, Dictionary<string, int>>();
                        foreach (var e in _events)
                        {
                            if (e.ShownSuggestions == null) e.ShownSuggestions = new List<string>();
                            if (e.ShownReactions == null) e.ShownReactions = new List<string>();
                            if (e.LastShownUnix <= 0) e.LastShownUnix = e.CreatedAtUnix;
                            if (!string.IsNullOrEmpty(e.ActualSentKey)) _claimedActualSendKeys.Add(e.ActualSentKey);
                        }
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
                if (_events.Count > 600)
                {
                    _events = _events.Skip(_events.Count - 600).ToList();
                }
                var blob = new StoredBlob
                {
                    LastEvolutionUnix = _lastEvolutionUnix,
                    Events = _events,
                    GateCountsByVersion = _gateCountsByVersion
                };
                JsonUtil.AtomicWrite(AppPaths.TelemetryPath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(blob)));
            }
            catch (Exception ex)
            {
                AppLog.Error("TelemetryStore.Save failed: " + ex.Message);
            }
        }

        public void RecordGate(int policyVersion, GateReason reason)
        {
            lock (_lock)
            {
                string vk = policyVersion.ToString();
                Dictionary<string, int> map;
                if (!_gateCountsByVersion.TryGetValue(vk, out map))
                {
                    map = new Dictionary<string, int>(StringComparer.Ordinal);
                    _gateCountsByVersion[vk] = map;
                }
                string rk = GateReasonUtil.Key(reason);
                int cur;
                map[rk] = map.TryGetValue(rk, out cur) ? cur + 1 : 1;
                SaveLocked();
            }
        }

        public string RecordShown(
            int policyVersion,
            string chatName,
            string incomingPreview,
            List<ReplySuggestion> suggestions,
            long latencyMs,
            bool usedVisual,
            List<string> shownReactions = null,
            string modelName = "",
            string chatId = "",
            string chatType = "group",
            string lastIncomingMsgId = "",
            long contextMs = 0,
            long visualMs = 0,
            long llmMs = 0,
            long reactionMs = 0)
        {
            lock (_lock)
            {
                string preview = (incomingPreview ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
                if (preview.Length > 100) preview = preview.Substring(0, 100) + "…";
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();

                // Deduplicate reshows of the exact same incoming message within the same policy version
                if (!string.IsNullOrWhiteSpace(lastIncomingMsgId))
                {
                    var existing = _events.LastOrDefault(e =>
                        e.PolicyVersion == policyVersion &&
                        string.Equals(e.ChatName ?? "", chatName ?? "", StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(e.LastIncomingMsgId ?? "", lastIncomingMsgId, StringComparison.Ordinal));
                    if (existing != null)
                    {
                        existing.ReshowCount++;
                        existing.LastShownUnix = now;
                        if (contextMs > 0) existing.ContextMs = contextMs;
                        if (visualMs > 0) existing.VisualMs = visualMs;
                        if (llmMs > 0) existing.LlmMs = llmMs;
                        if (reactionMs > 0) existing.ReactionMs = reactionMs;
                        if (existing.ChosenIndex < 0 && string.IsNullOrEmpty(existing.ChosenReactionEmoji) && string.IsNullOrEmpty(existing.ActualSentText))
                        {
                            existing.Outcome = "pending";
                            existing.Reconciled = false;
                            if (suggestions != null && suggestions.Count > 0)
                                existing.ShownSuggestions = suggestions.Select(s => s.Text).ToList();
                            if (shownReactions != null && shownReactions.Count > 0)
                                existing.ShownReactions = new List<string>(shownReactions);
                        }
                        SaveLocked();
                        return existing.EventId;
                    }
                }

                var ev = new TelemetryEvent
                {
                    PolicyVersion = policyVersion,
                    ChatId = chatId ?? "",
                    ChatName = chatName ?? "",
                    ChatType = string.IsNullOrEmpty(chatType) ? "group" : chatType,
                    LastIncomingMsgId = lastIncomingMsgId ?? "",
                    IncomingPreview = preview,
                    ShownSuggestions = suggestions != null ? suggestions.Select(s => s.Text).ToList() : new List<string>(),
                    ShownReactions = shownReactions != null ? new List<string>(shownReactions) : new List<string>(),
                    LatencyMs = latencyMs,
                    ContextMs = Math.Max(0, contextMs),
                    VisualMs = Math.Max(0, visualMs),
                    LlmMs = Math.Max(0, llmMs),
                    ReactionMs = Math.Max(0, reactionMs),
                    UsedVisual = usedVisual,
                    ModelName = modelName ?? "",
                    CreatedAtUnix = now,
                    LastShownUnix = now
                };
                _events.Add(ev);
                SaveLocked();
                return ev.EventId;
            }
        }

        /// <summary>
        /// Reopens an impression whose pills are back on screen after an interruption. It stays one impression.
        /// </summary>
        public bool ResumeShown(string eventId)
        {
            if (string.IsNullOrEmpty(eventId)) return false;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || ev.Dismissed || ev.ChosenIndex >= 0
                    || !string.IsNullOrEmpty(ev.ChosenReactionEmoji) || !string.IsNullOrEmpty(ev.ActualSentText)) return false;
                ev.Outcome = "pending";
                ev.Reconciled = false;
                ev.LastShownUnix = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                SaveLocked();
                return true;
            }
        }

        public void UpdateShownReactions(string eventId, List<string> shownReactions, long reactionMs = 0)
        {
            if (string.IsNullOrEmpty(eventId) || shownReactions == null) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || !string.IsNullOrEmpty(ev.ChosenReactionEmoji)) return;
                ev.ShownReactions = new List<string>(shownReactions);
                if (reactionMs > 0) ev.ReactionMs = reactionMs;
                SaveLocked();
            }
        }

        public void UpdateShownSuggestions(string eventId, List<ReplySuggestion> suggestions, long latencyMs, bool usedVisual, long contextMs = 0, long visualMs = 0, long llmMs = 0)
        {
            if (string.IsNullOrEmpty(eventId) || suggestions == null || suggestions.Count == 0) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || ev.ChosenIndex >= 0) return;
                ev.ShownSuggestions = suggestions.Select(s => s.Text).ToList();
                if (latencyMs > 0) ev.LatencyMs = latencyMs;
                if (contextMs > 0) ev.ContextMs = contextMs;
                if (visualMs > 0) ev.VisualMs = visualMs;
                if (llmMs > 0) ev.LlmMs = llmMs;
                ev.UsedVisual = usedVisual;
                SaveLocked();
            }
        }

        public bool RecordDraftAbandoned(string eventId)
        {
            if (string.IsNullOrEmpty(eventId)) return false;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || ev.Reconciled || ev.ChosenIndex < 0 || !string.IsNullOrEmpty(ev.ActualSentText))
                    return false;
                ev.Outcome = "selected_then_abandoned";
                ev.Reconciled = true;
                SaveLocked();
                AppLog.Info("Telemetry draft abandoned without send event=" + ev.EventId);
                return true;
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

        public void RecordReactionClicked(string eventId, string emojiType)
        {
            if (string.IsNullOrEmpty(eventId)) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null) return;
                ev.ChosenReactionEmoji = FeishuReactionCatalog.Normalize(emojiType) ?? (emojiType ?? "");
                ev.ReactionUndone = false;
                ev.Outcome = "reaction_hit";
                ev.Reconciled = true;
                SaveLocked();
            }
        }

        public void RecordReactionUndone(string eventId)
        {
            if (string.IsNullOrEmpty(eventId)) return;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null) return;
                ev.ReactionUndone = true;
                if (ev.Outcome == "reaction_hit")
                {
                    ev.Outcome = "dismissed_noise";
                }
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

        /// <summary>
        /// One-to-one attribution: each actual sent message can only reconcile ONE event;
        /// older unreconciled events in the same chat for the same send are marked `superseded`.
        /// </summary>
        public bool ReconcileWithActualSend(string eventId, string actualSentText, string actualSentUniqueKey = "")
        {
            if (string.IsNullOrEmpty(eventId)) return false;
            lock (_lock)
            {
                var ev = _events.LastOrDefault(x => x.EventId == eventId);
                if (ev == null || ev.Reconciled) return false;

                string clipped = (actualSentText ?? "").Trim();
                if (clipped.Length > 260) clipped = clipped.Substring(0, 260) + "…";
                string sendKey = !string.IsNullOrWhiteSpace(actualSentUniqueKey)
                    ? actualSentUniqueKey.Trim()
                    : ((ev.ChatName ?? "") + "|" + (DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 5) + "|" + clipped);

                if (!string.IsNullOrEmpty(clipped) && !_claimedActualSendKeys.Add(sendKey))
                {
                    ev.Outcome = "superseded";
                    ev.Reconciled = true;
                    SaveLocked();
                    return false;
                }

                ev.ActualSentText = clipped;
                ev.ActualSentKey = sendKey;
                ev.Outcome = ReplyScopeClassifier.Classify(ev.ChosenText, clipped, ev.Dismissed, ev.ChosenReactionEmoji, ev.ReactionUndone);
                ev.Reconciled = true;

                // Mark any older pending events for the same chat as superseded so one send never double-counts
                foreach (var older in _events)
                {
                    if (older == ev || older.Reconciled) continue;
                    if (string.Equals(older.ChatName ?? "", ev.ChatName ?? "", StringComparison.OrdinalIgnoreCase) && older.CreatedAtUnix <= ev.CreatedAtUnix)
                    {
                        older.Outcome = "superseded";
                        older.Reconciled = true;
                    }
                }

                SaveLocked();
                AppLog.Info("Telemetry reconciled event=" + ev.EventId + " outcome=" + ev.Outcome + " len=" + clipped.Length);
                return true;
            }
        }

        public int FinalizeExpiredPending(int maxAgeSeconds = 300)
        {
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                int count = 0;
                foreach (var ev in _events)
                {
                    if (ev.Reconciled) continue;
                    long refTime = ev.LastShownUnix > 0 ? ev.LastShownUnix : ev.CreatedAtUnix;
                    if (now - refTime < maxAgeSeconds) continue;
                    ev.Outcome = ReplyScopeClassifier.Classify(ev.ChosenText, "", ev.Dismissed, ev.ChosenReactionEmoji, ev.ReactionUndone);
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
                _gateCountsByVersion.Clear();
                _claimedActualSendKeys.Clear();
                _lastEvolutionUnix = 0;
                SaveLocked();
            }
        }

        public TelemetrySummary BuildSummary(int activePolicyVersion, int minInScope = 20, int minImpressions = 60)
        {
            lock (_lock)
            {
                var sum = new TelemetrySummary();
                long cutoff14d = DateTimeOffset.UtcNow.AddDays(-14).ToUnixTimeSeconds();
                var recent = _events.Where(e => e.CreatedAtUnix >= cutoff14d && e.Outcome != "superseded").ToList();

                sum.TotalShown = recent.Count;
                var reconciled = recent.Where(e => e.Reconciled).ToList();
                sum.ReconciledTotal = reconciled.Count;
                sum.NewSamplesSinceLastEvolution = reconciled.Count(e => e.CreatedAtUnix > _lastEvolutionUnix);

                sum.ExactHitCount = reconciled.Count(e => e.Outcome == "exact_hit");
                sum.EditedHitCount = reconciled.Count(e => e.Outcome == "edited_hit");
                sum.AssistedSeedCount = reconciled.Count(e => e.Outcome == "assisted_seed");
                sum.ReactionHitCount = reconciled.Count(e => e.Outcome == "reaction_hit");
                sum.ReactionShownCount = recent.Count(e => e.ShownReactions != null && e.ShownReactions.Count > 0);
                sum.ShortMissCount = reconciled.Count(e => e.Outcome == "short_miss");
                sum.LongFormIsolatedCount = reconciled.Count(e => e.Outcome == "long_form_isolated");
                sum.SelectedAbandonedCount = reconciled.Count(e => e.Outcome == "selected_then_abandoned");
                sum.SelectedUnverifiedCount = reconciled.Count(e => e.Outcome == "selected_unverified");
                sum.NoiseCount = reconciled.Count(e => e.Outcome == "dismissed_noise" || e.Outcome == "silent_ignore");

                var latRows = recent.Where(e => e.LatencyMs > 0).ToList();
                sum.AvgLatencyMs = latRows.Count > 0 ? (long)latRows.Average(e => e.LatencyMs) : 0;
                var ctxRows = recent.Where(e => e.ContextMs > 0).ToList();
                sum.AvgContextMs = ctxRows.Count > 0 ? (long)ctxRows.Average(e => e.ContextMs) : 0;
                var visRows = recent.Where(e => e.VisualMs > 0).ToList();
                sum.AvgVisualMs = visRows.Count > 0 ? (long)visRows.Average(e => e.VisualMs) : 0;
                var llmRows = recent.Where(e => e.LlmMs > 0).ToList();
                sum.AvgLlmMs = llmRows.Count > 0 ? (long)llmRows.Average(e => e.LlmMs) : 0;
                var rxRows = recent.Where(e => e.ReactionMs > 0).ToList();
                sum.AvgReactionMs = rxRows.Count > 0 ? (long)rxRows.Average(e => e.ReactionMs) : 0;

                int verifiedHits = sum.ExactHitCount + sum.EditedHitCount;
                int inScope = verifiedHits + sum.ShortMissCount;
                sum.ShortReplyHitRate = inScope > 0 ? (double)verifiedHits / inScope : 0.0;

                sum.ZeroEditHitRate = verifiedHits > 0 ? (double)sum.ExactHitCount / verifiedHits : 0.0;

                int adopted = verifiedHits + sum.AssistedSeedCount + sum.ReactionHitCount;
                sum.AdoptionRate = sum.ReconciledTotal > 0 ? (double)adopted / sum.ReconciledTotal : 0.0;
                sum.NoReplyRate = sum.ReconciledTotal > 0 ? (double)sum.NoiseCount / sum.ReconciledTotal : 0.0;

                int sentDenom = inScope + sum.AssistedSeedCount + sum.LongFormIsolatedCount;
                sum.LongFormRatio = sentDenom > 0 ? (double)sum.LongFormIsolatedCount / sentDenom : 0.0;
                sum.NoiseRate = sum.ReconciledTotal > 0 ? (double)sum.NoiseCount / sum.ReconciledTotal : 0.0;

                // Aggregate gate counts
                foreach (var kv in _gateCountsByVersion)
                {
                    if (kv.Value == null) continue;
                    foreach (var g in kv.Value)
                    {
                        int cur;
                        sum.GateSuppressedTotals[g.Key] = sum.GateSuppressedTotals.TryGetValue(g.Key, out cur) ? cur + g.Value : g.Value;
                    }
                }

                // Per-version 14-day scoreboard (aligned 1:1 with macOS VersionScore.swift)
                sum.VersionScoreboard = BuildVersionScoreboardLocked(recent, minInScope, minImpressions);

                // Per-chat stats
                foreach (var grp in recent.GroupBy(e => e.ChatName ?? "").OrderByDescending(g => g.Count()).Take(12))
                {
                    var rec = grp.Where(e => e.Reconciled).ToList();
                    int sh = rec.Count(e => e.Outcome == "exact_hit" || e.Outcome == "edited_hit");
                    int sm = rec.Count(e => e.Outcome == "short_miss");
                    int lf = rec.Count(e => e.Outcome == "long_form_isolated");
                    int ns = rec.Count(e => e.Outcome == "dismissed_noise" || e.Outcome == "silent_ignore");
                    int rh = rec.Count(e => e.Outcome == "reaction_hit");
                    sum.PerChat.Add(new ChatTelemetryStat
                    {
                        ChatName = string.IsNullOrEmpty(grp.Key) ? "未命名会话" : grp.Key,
                        Shown = grp.Count(),
                        ShortHit = sh,
                        ShortMiss = sm,
                        LongForm = lf,
                        Noise = ns,
                        ReactionHits = rh,
                        HitRate = (sh + sm) > 0 ? (double)sh / (sh + sm) : 0.0
                    });
                }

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

                // Regression check via VersionScoreboard: only compare evaluable versions with same DominantModel
                var curRow = sum.VersionScoreboard.FirstOrDefault(r => r.Version == activePolicyVersion);
                if (curRow != null && curRow.Evaluable && curRow.ComparedTo.HasValue)
                {
                    var prevRow = sum.VersionScoreboard.FirstOrDefault(r => r.Version == curRow.ComparedTo.Value);
                    if (prevRow != null && prevRow.Evaluable &&
                        string.Equals(curRow.DominantModel, prevRow.DominantModel, StringComparison.OrdinalIgnoreCase) &&
                        curRow.InScope > 0 && prevRow.InScope > 0 &&
                        (prevRow.VerifiedHitRate - curRow.VerifiedHitRate) > 0.10)
                    {
                        sum.RegressionAlert = true;
                        sum.RegressionMessage = string.Format("策略 v{0} 核实命中率（{1:P0}，{2} 条）较 v{3}（{4:P0}，{5} 条）下降超过 10 个百分点，建议回滚。",
                            curRow.Version, curRow.VerifiedHitRate, curRow.InScope, prevRow.Version, prevRow.VerifiedHitRate, prevRow.InScope);
                    }
                }

                return sum;
            }
        }

        private List<VersionScoreRow> BuildVersionScoreboardLocked(List<TelemetryEvent> recent, int minInScope, int minImpressions)
        {
            var versions = recent.Select(e => e.PolicyVersion).Distinct().OrderBy(v => v).ToList();
            var rows = new List<VersionScoreRow>();
            VersionScoreRow baseline = null;

            foreach (int v in versions)
            {
                var vAll = recent.Where(e => e.PolicyVersion == v).ToList();
                var vRec = vAll.Where(e => e.Reconciled).ToList();
                int impressions = vRec.Count;
                int hits = vRec.Count(e => e.Outcome == "exact_hit" || e.Outcome == "edited_hit");
                int inScope = hits + vRec.Count(e => e.Outcome == "short_miss");
                int rxHits = vRec.Count(e => e.Outcome == "reaction_hit");
                int adopted = hits + vRec.Count(e => e.Outcome == "assisted_seed") + rxHits;
                int noReply = vRec.Count(e => e.Outcome == "dismissed_noise" || e.Outcome == "silent_ignore");
                int unverified = vRec.Count(e => e.Outcome == "selected_unverified");

                string dominantModel = vAll
                    .Where(e => !string.IsNullOrWhiteSpace(e.ModelName))
                    .GroupBy(e => e.ModelName)
                    .OrderByDescending(g => g.Count())
                    .Select(g => g.Key)
                    .FirstOrDefault() ?? "";

                long minTs = vAll.Count > 0 ? vAll.Min(e => e.CreatedAtUnix) : 0;
                string firstDate = minTs > 0
                    ? DateTimeOffset.FromUnixTimeSeconds(minTs).LocalDateTime.ToString("MM-dd")
                    : "";

                double denom = Math.Max(1, impressions);
                double adoptionRate = adopted / denom;
                double noReplyRate = noReply / denom;
                bool ready = inScope >= Math.Max(1, minInScope) || impressions >= Math.Max(1, minImpressions);

                string conclusion = "insufficient";
                if (ready && baseline != null)
                {
                    if (!string.Equals(dominantModel, baseline.DominantModel, StringComparison.OrdinalIgnoreCase))
                    {
                        conclusion = "modelChanged";
                    }
                    else if (adoptionRate >= baseline.AdoptionRate && noReplyRate <= baseline.NoReplyRate &&
                             (adoptionRate > baseline.AdoptionRate || noReplyRate < baseline.NoReplyRate))
                    {
                        conclusion = "better";
                    }
                    else if (adoptionRate <= baseline.AdoptionRate && noReplyRate >= baseline.NoReplyRate &&
                             (adoptionRate < baseline.AdoptionRate || noReplyRate > baseline.NoReplyRate))
                    {
                        conclusion = "worse";
                    }
                    else
                    {
                        conclusion = "flat";
                    }
                }

                Dictionary<string, int> gates;
                var gateCopy = new Dictionary<string, int>();
                if (_gateCountsByVersion.TryGetValue(v.ToString(), out gates) && gates != null)
                {
                    foreach (var g in gates) gateCopy[g.Key] = g.Value;
                }

                var row = new VersionScoreRow
                {
                    Version = v,
                    FirstSeenDate = firstDate,
                    Impressions = impressions,
                    NoReplyRate = noReplyRate,
                    VerifiedHits = hits,
                    InScope = inScope,
                    AdoptionRate = adoptionRate,
                    SelectedUnverified = unverified,
                    ReactionHits = rxHits,
                    GateSuppressed = gateCopy,
                    DominantModel = dominantModel,
                    Evaluable = ready,
                    ComparedTo = baseline != null ? (int?)baseline.Version : null,
                    Conclusion = conclusion
                };
                rows.Add(row);
                if (ready) baseline = row;
            }
            rows.Reverse();
            return rows;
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
