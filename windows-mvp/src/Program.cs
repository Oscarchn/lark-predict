using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Forms;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace LarkPredictWin
{
    public static class AppIconHelper
    {
        private static ImageSource _cachedHeaderImg;
        private static ImageSource _cachedWinIcon;
        private static readonly Dictionary<string, ImageSource> _cachedPostmanPoses = new Dictionary<string, ImageSource>(StringComparer.OrdinalIgnoreCase);

        public static ImageSource LoadPostmanPoseImage(string poseKey)
        {
            if (string.IsNullOrWhiteSpace(poseKey)) return null;
            string key = poseKey.Trim().ToLowerInvariant();
            ImageSource cached;
            if (_cachedPostmanPoses.TryGetValue(key, out cached)) return cached;

            string cap = char.ToUpperInvariant(key[0]) + (key.Length > 1 ? key.Substring(1) : "");
            string resName = "LarkPredict.Postman" + cap + ".png";
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(resName))
                {
                    if (stream != null)
                    {
                        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                        frame.Freeze();
                        _cachedPostmanPoses[key] = frame;
                        return frame;
                    }
                }
            }
            catch { }
            return null;
        }

        public static Icon LoadTrayIcon()
        {
            try
            {
                string exePath = Process.GetCurrentProcess().MainModule.FileName;
                if (!string.IsNullOrWhiteSpace(exePath) && File.Exists(exePath))
                {
                    var extracted = Icon.ExtractAssociatedIcon(exePath);
                    if (extracted != null) return extracted;
                }
            }
            catch { }
            return CreateFallbackBearIcon();
        }

        public static ImageSource LoadBearHeaderImage()
        {
            if (_cachedHeaderImg != null) return _cachedHeaderImg;
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("LarkPredict.Bear128.png"))
                {
                    if (stream != null)
                    {
                        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                        frame.Freeze();
                        _cachedHeaderImg = frame;
                        return _cachedHeaderImg;
                    }
                }
            }
            catch { }
            return LoadWpfWindowIcon();
        }

        public static ImageSource LoadWpfWindowIcon()
        {
            if (_cachedWinIcon != null) return _cachedWinIcon;
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("LarkPredict.Bear128.png"))
                {
                    if (stream != null)
                    {
                        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                        frame.Freeze();
                        _cachedWinIcon = frame;
                        return _cachedWinIcon;
                    }
                }
            }
            catch { }

            try
            {
                using (var ico = LoadTrayIcon())
                {
                    var src = Imaging.CreateBitmapSourceFromHIcon(ico.Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                    src.Freeze();
                    _cachedWinIcon = src;
                    return _cachedWinIcon;
                }
            }
            catch
            {
                return null;
            }
        }

        private static Icon CreateFallbackBearIcon()
        {
            using (var bmp = new Bitmap(32, 32))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using (var bg = new SolidBrush(System.Drawing.Color.FromArgb(28, 27, 24)))
                    g.FillEllipse(bg, 1, 1, 30, 30);
                using (var bear = new SolidBrush(System.Drawing.Color.FromArgb(246, 244, 238)))
                {
                    g.FillEllipse(bear, 6, 10, 20, 17);
                    g.FillEllipse(bear, 6, 8, 7, 7);
                    g.FillEllipse(bear, 19, 8, 7, 7);
                }
                using (var ink = new SolidBrush(System.Drawing.Color.FromArgb(17, 17, 17)))
                {
                    g.FillEllipse(ink, 11, 16, 2.5f, 2.5f);
                    g.FillEllipse(ink, 18.5f, 16, 2.5f, 2.5f);
                    g.FillEllipse(ink, 14.5f, 18.5f, 3f, 2.2f);
                }
                return Icon.FromHandle(bmp.GetHicon());
            }
        }
    }

    public static class Program
    {
        private const string SingleInstanceMutexName = @"Local\LarkPredictWin_SingleInstance";
        private const string WakeEventName = @"Local\LarkPredictWin_WakeEvent";

        private static Mutex _singleInstanceMutex;
        private static EventWaitHandle _wakeEvent;

        [STAThread]
        public static int Main(string[] args)
        {
            ParseDataDirArg(args);

            if (args.Any(a => string.Equals(a, "--self-test", StringComparison.OrdinalIgnoreCase)))
            {
                return RunSelfTest();
            }

            int waitPid = ParseWaitPidArg(args);
            if (waitPid > 0)
            {
                WaitForPreviousProcessExit(waitPid, 10000);
                Thread.Sleep(150);
            }

            bool createdNew = false;
            int maxAttempts = waitPid > 0 ? 30 : 1;
            for (int attempt = 0; attempt < maxAttempts; attempt++)
            {
                _singleInstanceMutex = new Mutex(true, SingleInstanceMutexName, out createdNew);
                if (createdNew) break;
                try { _singleInstanceMutex.Dispose(); } catch { }
                _singleInstanceMutex = null;
                if (attempt + 1 < maxAttempts) Thread.Sleep(100);
            }
            if (!createdNew)
            {
                // Wake the already-running instance so double-clicking LarkPredict.exe opens Settings instead of doing nothing.
                try
                {
                    using (var existing = EventWaitHandle.OpenExisting(WakeEventName))
                    {
                        existing.Set();
                    }
                }
                catch { }
                AppLog.Info("Second instance detected; signaled running instance to open settings.");
                return 0;
            }

            _wakeEvent = new EventWaitHandle(false, EventResetMode.AutoReset, WakeEventName);

            bool forceOpenSetup = args.Any(a => string.Equals(a, "--setup", StringComparison.OrdinalIgnoreCase));
            bool forceOpenOnboarding = args.Any(a => string.Equals(a, "--onboarding", StringComparison.OrdinalIgnoreCase));
            bool forceOpenEvo = args.Any(a => string.Equals(a, "--evolution", StringComparison.OrdinalIgnoreCase));

            var app = new System.Windows.Application
            {
                ShutdownMode = ShutdownMode.OnExplicitShutdown
            };

            app.Startup += (s, e) =>
            {
                var coordinator = new WinCoordinator(app.Dispatcher, _wakeEvent);
                coordinator.Start(forceOpenSetup, forceOpenOnboarding, forceOpenEvo);
                app.Exit += (s2, e2) =>
                {
                    coordinator.Dispose();
                    if (_wakeEvent != null) { try { _wakeEvent.Dispose(); } catch { } _wakeEvent = null; }
                    if (_singleInstanceMutex != null)
                    {
                        try { _singleInstanceMutex.ReleaseMutex(); } catch { }
                        try { _singleInstanceMutex.Dispose(); } catch { }
                        _singleInstanceMutex = null;
                    }
                };
            };

            return app.Run();
        }

        public static int ParseWaitPidArg(string[] args)
        {
            if (args == null) return 0;
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                int parsed;
                if (string.Equals(a, "--wait-pid", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    if (int.TryParse((args[i + 1] ?? "").Trim(), out parsed) && parsed > 0) return parsed;
                }
                if (a.StartsWith("--wait-pid=", StringComparison.OrdinalIgnoreCase))
                {
                    if (int.TryParse(a.Substring("--wait-pid=".Length).Trim('"').Trim(), out parsed) && parsed > 0) return parsed;
                }
            }
            return 0;
        }

        private static void WaitForPreviousProcessExit(int pid, int timeoutMs)
        {
            if (pid <= 0 || pid == Process.GetCurrentProcess().Id) return;
            try
            {
                using (var prev = Process.GetProcessById(pid))
                {
                    prev.WaitForExit(timeoutMs);
                }
            }
            catch { }
        }

        private static void ParseDataDirArg(string[] args)
        {
            if (args == null) return;
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                if (string.Equals(a, "--data-dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    AppPaths.OverrideDataDir = args[i + 1];
                    return;
                }
                if (a.StartsWith("--data-dir=", StringComparison.OrdinalIgnoreCase))
                {
                    AppPaths.OverrideDataDir = a.Substring("--data-dir=".Length).Trim('"');
                    return;
                }
            }
        }

        private static int RunSelfTest()
        {
            try
            {
                // 0. Default fresh config preset verification
                var freshCfg = new AppConfig();
#if INTERNAL_ALPHA
                bool defaultGatewayOk = freshCfg.ProviderId == "company_gateway"
                    && freshCfg.Model == "deepseek-v4.1-flash"
                    && freshCfg.EvolutionModel == "qwen4-max";
#else
                bool defaultGatewayOk = !string.IsNullOrWhiteSpace(freshCfg.ProviderId);
#endif
                if (!defaultGatewayOk) throw new Exception("Default preset mismatch: " + freshCfg.ProviderId + "/" + freshCfg.Model);

                // 1. DPAPI round-trip
                string testId = "_selftest_tmp";
                SecureKeyStore.SaveKey(testId, "sk-test-123456");
                string back = SecureKeyStore.LoadKey(testId);
                SecureKeyStore.SaveKey(testId, "");
                if (back != "sk-test-123456") throw new Exception("DPAPI round-trip mismatch");

                // 2. JSON suggestion parser
                var parsed = LlmClient.ParseSuggestionsJson("```json\n{\"suggestions\":[{\"label\":\"确认\",\"text\":\"好的我马上看\"},{\"label\":\"追问\",\"text\":\"大概几点同步？\"}]}\n```");
                if (parsed.Count != 2 || parsed[0].Text != "好的我马上看") throw new Exception("JSON parse failed");

                // 3. Same-side self detection
                var cfg = new AppConfig { UserDisplayName = "Alex Chen (陈林)" };
                if (!cfg.IsSelfSender("Alex Chen (陈林)") || !cfg.IsSelfSender("陈林") || cfg.IsSelfSender("李四"))
                    throw new Exception("Self sender check failed");

                // 4. ReplyScopeClassifier (Mac-aligned: selected_unverified, <0.35 short_miss, reaction_hit, long-form isolation)
                if (ReplyScopeClassifier.Classify("好的我马上看", "好的，我马上看", false) != "exact_hit")
                    throw new Exception("Classifier exact_hit failed");
                if (ReplyScopeClassifier.Classify("好的我马上看", "好的我待会看", false) != "edited_hit")
                    throw new Exception("Classifier edited_hit failed");
                if (ReplyScopeClassifier.Classify("好的我马上看", "明天再说吧", false) != "short_miss")
                    throw new Exception("Classifier low-sim <0.35 short_miss failed");
                if (ReplyScopeClassifier.Classify("好的我马上看", "", false) != "selected_unverified")
                    throw new Exception("Classifier selected_unverified failed");
                if (ReplyScopeClassifier.Classify("", "", false, "OK", false) != "reaction_hit")
                    throw new Exception("Classifier reaction_hit failed");
                if (ReplyScopeClassifier.Classify("", "收到明天上午发你", false) != "short_miss")
                    throw new Exception("Classifier short_miss failed");
                string essay = "这是一段超过四十个字的详细业务说明，包含多步背景分析、数据口径确认以及后续排期同步细节，用来测试小作文隔离桶是否生效。";
                if (ReplyScopeClassifier.Classify("", essay, false) != "long_form_isolated")
                    throw new Exception("Classifier long_form_isolated failed");
                if (ReplyScopeClassifier.Classify("好的", essay, false) != "assisted_seed")
                    throw new Exception("Classifier assisted_seed failed");

                // 5. StrategyPolicy hard guardrail clamp (maxReplyChars <= 35) + atomic edit proposal validation + empty-list guard
                string evoRaw = "{\"overallDiagnosis\":\"测试诊断\",\"keyFindings\":[\"发现1\"],\"policyProposal\":{\"shouldUpdate\":true,\"rationale\":\"缩短回复\",\"expectedLift\":\"+10%\",\"confidence\":\"high\",\"globalEdits\":[{\"field\":\"maxReplyChars\",\"value\":80,\"reason\":\"测试上限钳位\"},{\"field\":\"cooldownSeconds\",\"value\":12,\"reason\":\"减少高频打扰\"}],\"chatEdits\":[{\"chatName\":\"项目群\",\"field\":\"toneNote\",\"value\":\"简短推进\",\"reason\":\"群内回复普遍简短\"}]}}";
                var evoRec = LlmClient.ParseEvolutionJson(evoRaw, "test-expert", 120, 10, 1);
                if (evoRec.Proposal == null || evoRec.Proposal.Patch == null || evoRec.Proposal.Patch.MaxReplyChars != 35)
                    throw new Exception("Evolution clamp guardrail <=35 failed");
                var basePol = new StrategyPolicy();
                var validRev = StrategyProposalValidator.Validate(evoRec.Proposal, basePol, false);
                if (!validRev.Valid || validRev.Differences.Count < 2)
                    throw new Exception("Atomic proposal validator rejected valid proposal: " + string.Join("; ", validRev.Errors));
                string emptyListEvo = "{\"overallDiagnosis\":\"误删测试\",\"policyProposal\":{\"shouldUpdate\":true,\"rationale\":\"清空列表\",\"globalEdits\":[{\"field\":\"avoidPhrases\",\"value\":[],\"reason\":\"尝试清空\"}]}}";
                var emptyRec = LlmClient.ParseEvolutionJson(emptyListEvo, "test-expert", 50, 10, 1);
                var emptyRev = StrategyProposalValidator.Validate(emptyRec.Proposal, basePol, false);
                if (emptyRev.Valid || emptyRev.Errors.Count == 0)
                    throw new Exception("Empty-list guardrail failed to reject empty avoidPhrases");

                // 5b. 182/42/28 Feishu Reaction Catalog & group/P2P split + DualTrackOverlayState + Reaction/Continuation parsers
                if (FeishuReactionCatalog.OfficialSpecs.Length != 182 || FeishuReactionCatalog.CuratedSpecs.Length != 42 || FeishuReactionCatalog.WorkCuratedSpecs.Length != 28)
                    throw new Exception("Reaction catalog size mismatch: " + FeishuReactionCatalog.OfficialSpecs.Length + "/" + FeishuReactionCatalog.CuratedSpecs.Length + "/" + FeishuReactionCatalog.WorkCuratedSpecs.Length);
                if (FeishuReactionCatalog.Normalize("SaluteFace") != "SALUTE")
                    throw new Exception("Reaction alias SaluteFace -> SALUTE failed");
                var groupPool = FeishuReactionCatalog.BuildCandidatePool("group", null, null, null);
                var p2pPool = FeishuReactionCatalog.BuildCandidatePool("p2p", null, null, null);
                if (groupPool.Any(x => x.EmojiType == "HUSKY") || !p2pPool.Any(x => x.EmojiType == "HUSKY"))
                    throw new Exception("Reaction group vs p2p pool split failed");
                var rxParsed = LlmClient.ParseReactionsJson("{\"reactions\":[{\"emojiType\":\"HUSKY\",\"label\":\"二哈\"},{\"emojiType\":\"OK\",\"label\":\"收到\"}]}");
                var rxFinalGroup = FeishuReactionCatalog.FinalizeReactions(rxParsed, "group", new List<MessageReactionSummary> { new MessageReactionSummary { EmojiType = "OK", Count = 1, IncludesSelf = true } }, basePol.ResolveForChat("工作群"));
                if (rxFinalGroup.Any(x => x.EmojiType == "HUSKY") || rxFinalGroup.Any(x => x.EmojiType == "OK"))
                    throw new Exception("FinalizeReactions failed to block casual in group or self-reacted emoji");
                var dtState = new DualTrackOverlayState { TextStatus = TextTrackStatus.Failed, ReactionStatus = ReactionTrackStatus.Ready, Reactions = rxFinalGroup };
                if (!dtState.ShouldBeVisible || !dtState.HasReactions || dtState.HasText)
                    throw new Exception("DualTrackOverlayState independent survival check failed");
                string contParsed = LlmClient.ParseContinuationJson("{\"continuation\":\"明天下午三点我来同步下\"}", "明天下午");
                if (contParsed != "三点我来同步下")
                    throw new Exception("Continuation overlap stripping failed: " + contParsed);

                // 5c. ImpressionGate + ChatQuietTracker + EvolutionGate + LarkCli auth parser
                var iGate = new ImpressionGate();
                string ik = ImpressionGate.MakeKey("chatA", "msg1");
                iGate.Shown(ik, false);
                iGate.Shown(ik, false);
                if (iGate.Rejection(ik, false) != GateReason.MessageCap || iGate.Rejection(ik, true) != null)
                    throw new Exception("ImpressionGate cap/manual bypass failed");
                iGate.Dismiss(ik);
                if (iGate.Rejection(ik, false) != GateReason.DismissedMessage)
                    throw new Exception("ImpressionGate dismiss memory failed");

                var qTracker = new ChatQuietTracker();
                var effPol = basePol.ResolveForChat("热闹群");
                string ik1 = ImpressionGate.MakeKey("热闹群", "m1");
                string ik2 = ImpressionGate.MakeKey("热闹群", "m2");
                qTracker.Shown(ik1, "热闹群", "热闹群", "group", effPol);
                qTracker.Record(ChatQuietTracker.Interaction.Dismissed, ik1, "热闹群", "热闹群", effPol);
                qTracker.Shown(ik2, "热闹群", "热闹群", "group", effPol);
                qTracker.Record(ChatQuietTracker.Interaction.Dismissed, ik2, "热闹群", "热闹群", effPol);
                if (!qTracker.IsQuiet("k3", "热闹群", "热闹群", "group", effPol, false, false))
                    throw new Exception("ChatQuietTracker failed to quiet group after 2 dismisses");
                if (qTracker.IsQuiet("k3", "热闹群", "热闹群", "group", effPol, true, false))
                    throw new Exception("ChatQuietTracker failed to wake on mention");
                if (qTracker.IsQuiet("k3", "私聊", "私聊", "p2p", effPol, false, false))
                    throw new Exception("ChatQuietTracker must never quiet P2P");

                var evoRowReady = new VersionScoreRow { Version = 2, Impressions = 25, InScope = 20, Evaluable = true };
                var evoRowSmall = new VersionScoreRow { Version = 2, Impressions = 12, InScope = 5, Evaluable = false };
                DateTime nowUtc = DateTime.UtcNow;
                if (!EvolutionGate.CanAutoRun(evoRowReady, nowUtc.AddHours(-1), false, null, nowUtc))
                    throw new Exception("EvolutionGate should allow evaluable version");
                if (EvolutionGate.CanAutoRun(evoRowReady, nowUtc.AddHours(-1), true, null, nowUtc))
                    throw new Exception("EvolutionGate should block when pending proposal exists");
                if (EvolutionGate.CanAutoRun(evoRowReady, nowUtc.AddHours(-1), false, nowUtc.AddHours(-5), nowUtc))
                    throw new Exception("EvolutionGate should block within 20h cooldown");
                if (!EvolutionGate.CanAutoRun(evoRowSmall, nowUtc.AddDays(-8), false, null, nowUtc))
                    throw new Exception("EvolutionGate should allow >=7d && >=10 impressions");

                var cliStatusOk = new LarkCliEnvStatus { Installed = true };
                LarkCliClient.ParseAuthStatusJson("{\"identities\":{\"user\":{\"status\":\"ready\",\"available\":true,\"verified\":true,\"userName\":\"测试用户\",\"openId\":\"ou_123\",\"tokenStatus\":\"valid\"}},\"identity\":\"user\",\"verified\":true}", "", 0, cliStatusOk);
                if (!cliStatusOk.UserLoggedIn || cliStatusOk.UserOpenId != "ou_123" || !cliStatusOk.IsReadyForUserIm)
                    throw new Exception("LarkCli auth status parser (v1.0 ready) failed");
                var cliStatusExpired = new LarkCliEnvStatus { Installed = true };
                LarkCliClient.ParseAuthStatusJson("{\"identities\":{\"user\":{\"status\":\"expired\",\"available\":false,\"verified\":false,\"tokenStatus\":\"expired\"}},\"identity\":\"user\",\"verified\":false}", "", 0, cliStatusExpired);
                if (cliStatusExpired.UserLoggedIn || !cliStatusExpired.ConfigInitialized)
                    throw new Exception("LarkCli auth status parser (expired) failed");
                var cliStatusUninit = new LarkCliEnvStatus { Installed = true };
                LarkCliClient.ParseAuthStatusJson("{\"ok\":false,\"error\":{\"type\":\"config\",\"subtype\":\"not_configured\",\"message\":\"not configured\",\"hint\":\"run lark-cli config init --new\"}}", "", 3, cliStatusUninit);
                if (cliStatusUninit.UserLoggedIn || cliStatusUninit.ConfigInitialized)
                    throw new Exception("LarkCli auth status parser (uninitialized) failed");

                // 5d. BurstDebouncePolicy + DraftAdoptionTracker + non-text abandoned classifier
                if (BurstDebouncePolicy.DelayMilliseconds(true, "group", false, true) != 0)
                    throw new Exception("BurstDebouncePolicy chat switch must be 0ms");
                if (BurstDebouncePolicy.DelayMilliseconds(false, "p2p", false, false) != 200)
                    throw new Exception("BurstDebouncePolicy P2P idle must be 200ms");
                if (BurstDebouncePolicy.DelayMilliseconds(false, "group", true, false) != 200)
                    throw new Exception("BurstDebouncePolicy group @mention idle must be 200ms");
                if (BurstDebouncePolicy.DelayMilliseconds(false, "group", false, false) != 1200)
                    throw new Exception("BurstDebouncePolicy group burst idle must be 1200ms");
                if (BurstDebouncePolicy.DelayMilliseconds(false, "group", false, true) != 1500)
                    throw new Exception("BurstDebouncePolicy group burst in-flight must be 1500ms");

                var draftTracker = new DraftAdoptionTracker();
                DateTime t0 = new DateTime(2026, 12, 19, 12, 0, 0, DateTimeKind.Utc);
                string affectedEv;
                draftTracker.BeginTracking("ev_ab", "项目群", "好的我马上看", t0);
                if (draftTracker.ObserveDraft("好的我马上看", "项目群", out affectedEv, t0.AddMilliseconds(200)) != DraftAdoptionTransition.StayTracking)
                    throw new Exception("DraftAdoptionTracker should keep tracking non-empty draft");
                if (draftTracker.ObserveDraft("", "项目群", out affectedEv, t0.AddMilliseconds(900)) != DraftAdoptionTransition.Abandoned || affectedEv != "ev_ab")
                    throw new Exception("DraftAdoptionTracker failed to detect draft-clear abandonment");

                draftTracker.BeginTracking("ev_sent", "项目群", "收到", t0);
                draftTracker.ObserveDraft("收到", "项目群", out affectedEv, t0.AddMilliseconds(200));
                draftTracker.NoteEnterPressed("项目群", t0.AddMilliseconds(800));
                if (draftTracker.ObserveDraft("", "项目群", out affectedEv, t0.AddMilliseconds(1000)) != DraftAdoptionTransition.LikelySent || affectedEv != "ev_sent")
                    throw new Exception("DraftAdoptionTracker failed to detect Enter-sent draft");

                draftTracker.BeginTracking("ev_sw", "群A", "收到", t0);
                draftTracker.ObserveDraft("收到", "群A", out affectedEv, t0.AddMilliseconds(200));
                if (draftTracker.ObserveDraft("", "群B", out affectedEv, t0.AddMilliseconds(1500)) != DraftAdoptionTransition.Cleared)
                    throw new Exception("DraftAdoptionTracker must clear (not abandon) on chat switch");
                if (ReplyScopeClassifier.Classify("收到", "[Sticker]", false) != "selected_then_abandoned")
                    throw new Exception("Classifier sticker after pill click should be selected_then_abandoned");

                // 5e. Suggestion sanitizer (quote/numbering strip, deduplication, incoming echo filter, soft clamp, time/decimal preservation)
                var dirtySugs = LlmClient.ParseSuggestionsJson(
                    "{\"suggestions\":[{\"label\":\"【确认】\",\"text\":\"1. 「好的，我马上看」\"},{\"label\":\"确认\",\"text\":\"好的我马上看\"},{\"label\":\"复读\",\"text\":\"明天下午三点方便对齐一下吗\"},{\"label\":\"时间\",\"text\":\"3:30 会议室见，2.5 小时搞定\"}]}",
                    25,
                    "明天下午三点方便对齐一下吗");
                if (dirtySugs.Count != 2 || dirtySugs[0].Label != "确认" || dirtySugs[0].Text != "好的，我马上看" || dirtySugs[1].Text != "3:30 会议室见，2.5 小时搞定")
                    throw new Exception("SuggestionSanitizer dedup/strip/time-preserve check failed");

                // 6. Bubble color classifier test (dark mode & light mode)
                using (var testBmp = new Bitmap(200, 120))
                using (var g = Graphics.FromImage(testBmp))
                {
                    g.Clear(System.Drawing.Color.FromArgb(24, 24, 24));
                    using (var bSelf = new SolidBrush(System.Drawing.Color.FromArgb(22, 43, 88))) g.FillRectangle(bSelf, 10, 10, 140, 34);
                    using (var bOther = new SolidBrush(System.Drawing.Color.FromArgb(45, 45, 43))) g.FillRectangle(bOther, 10, 56, 140, 34);
                    var bg = System.Drawing.Color.FromArgb(24, 24, 24);
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 18, 90, 18, 1.0) != BubbleVisualKind.SelfBlue)
                        throw new Exception("Dark self blue bubble check failed");
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 64, 90, 18, 1.0) != BubbleVisualKind.OtherBubble)
                        throw new Exception("Dark other gray bubble check failed");
                    if (WindowCapture.ClassifyTextRowBubble(testBmp, bg, 0, 0, 22, 100, 90, 12, 1.0) != BubbleVisualKind.HeaderOnBg)
                        throw new Exception("Dark header on bg check failed");
                }

                // 7. Diagnostics secret redaction check
                string dirty = "err key=sk-1234567890abcdef and AIzaSyFakeSecret987654321 and Bearer mySecretToken999";
                string cleaned = DiagnosticsBuilder.SanitizeLine(dirty);
                if (cleaned.Contains("sk-123456") || cleaned.Contains("AIzaSyFake") || cleaned.Contains("mySecretToken"))
                    throw new Exception("Diagnostics redaction failed: " + cleaned);

                // 8. Embedded Bear 2 icon & header PNG + native OnboardingWindow instantiation check
                bool iconLoaded = false;
                using (var trayIco = AppIconHelper.LoadTrayIcon())
                {
                    var hdrImg = AppIconHelper.LoadBearHeaderImage();
                    iconLoaded = trayIco != null && hdrImg != null;
                }
                if (!iconLoaded) throw new Exception("Embedded Bear icon resource failed to load");

                var testCli = new LarkCliClient();
                var probeOnboarding = new OnboardingWindow(freshCfg, new LlmClient(), testCli, () => "", null);
                bool onboardingUiOk = probeOnboarding != null && probeOnboarding.Title == "LarkPredict";
                probeOnboarding.Close();
                if (!onboardingUiOk) throw new Exception("OnboardingWindow instantiation failed");
                var probeSetup = new SetupWindow(freshCfg, new LlmClient(), testCli, () => "", () => "", null, null, null);
                bool setupUiOk = probeSetup != null && probeSetup.Title == "LarkPredict · 设置";
                probeSetup.Close();
                if (!setupUiOk) throw new Exception("SetupWindow instantiation failed");

                var probeBadge = new ChatBadgeWindow();
                bool badgeFoldOk = !probeBadge.IsExpanded;
                probeBadge.SetExpanded(true, false);
                badgeFoldOk = badgeFoldOk && probeBadge.IsExpanded;
                probeBadge.SetExpanded(false, false);
                badgeFoldOk = badgeFoldOk && !probeBadge.IsExpanded;
                probeBadge.Close();
                if (!badgeFoldOk) throw new Exception("ChatBadgeWindow collapse state check failed");

                // 8b. UpdateChecker (SemVer, paused, skip, minSupported, URL allowlist, SHA-256 tamper block) + 6 Postman Bear sprites + UpdateWindow
                SemVer svA, svB, svC, svD;
                if (!SemVer.TryParse("0.1.0-alpha", out svA) || !SemVer.TryParse("0.1.0", out svB)
                    || !SemVer.TryParse("v0.2.0", out svC) || !SemVer.TryParse("0.10.0", out svD)
                    || !(svA.CompareTo(svB) < 0 && svB.CompareTo(svC) < 0 && svC.CompareTo(svD) < 0))
                    throw new Exception("SemVer ordering check failed");

                if (!UpdateChecker.IsAllowedDownloadUrl("https://github.com/Oscarchn/lark-predict/releases/download/v0.2.1/LarkPredict-Win-v0.2.1.zip", false)
                    || !UpdateChecker.IsAllowedDownloadUrl("https://objects.githubusercontent.com/test/a.zip", false)
                    || UpdateChecker.IsAllowedDownloadUrl("http://github.com/Oscarchn/lark-predict/releases/download/v0.2.1/a.zip", false)
                    || UpdateChecker.IsAllowedDownloadUrl("https://evil.example.com/a.zip", false))
                    throw new Exception("UpdateChecker URL allowlist check failed");

                var testManifest = UpdateChecker.ParseManifestJson(
                    "{\"schemaVersion\":1,\"paused\":false,\"windows\":{\"version\":\"0.2.1\",\"minSupportedVersion\":\"0.2.0\",\"notes\":[\"更快\"],\"downloadUrl\":\"https://github.com/Oscarchn/lark-predict/releases/download/v0.2.1/LarkPredict-Win-v0.2.1.zip\",\"sha256\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"sizeBytes\":300000}}");
                var evalNorm = UpdateChecker.Evaluate(testManifest, "0.2.0", "", "", false, false);
                if (evalNorm.Kind != UpdateCheckKind.UpdateAvailable || evalNorm.IsImportant || !evalNorm.ShouldShowProactively)
                    throw new Exception("UpdateChecker normal eval failed");
                var evalSkip = UpdateChecker.Evaluate(testManifest, "0.2.0", "0.2.1", "", false, false);
                if (evalSkip.Kind != UpdateCheckKind.UpToDate)
                    throw new Exception("UpdateChecker skip suppression failed");
                var evalImportant = UpdateChecker.Evaluate(testManifest, "0.1.5", "0.2.1", "0.2.1", false, false);
                if (evalImportant.Kind != UpdateCheckKind.UpdateAvailable || !evalImportant.IsImportant || !evalImportant.ShouldShowProactively)
                    throw new Exception("UpdateChecker minSupportedVersion bypass failed");
                testManifest.Paused = true;
                if (UpdateChecker.Evaluate(testManifest, "0.2.0", "", "", true, false).Kind != UpdateCheckKind.Paused)
                    throw new Exception("UpdateChecker paused check failed");

                string shaProbe = Path.Combine(AppPaths.DataDir, "_sha_probe.bin");
                File.WriteAllText(shaProbe, "lark-predict-sha-test", System.Text.Encoding.UTF8);
                string goodSha = UpdateChecker.ComputeFileSha256Hex(shaProbe);
                bool shaGoodOk = UpdateChecker.VerifySha256Match(shaProbe, goodSha);
                bool shaBadBlocked = !UpdateChecker.VerifySha256Match(shaProbe, new string('0', 64));
                try { File.Delete(shaProbe); } catch { }
                if (!shaGoodOk || !shaBadBlocked) throw new Exception("UpdateChecker SHA-256 verification failed");

                string[] poseNames = new[] { "peek", "walk", "pull", "offer", "happy", "leave" };
                foreach (string pn in poseNames)
                {
                    if (AppIconHelper.LoadPostmanPoseImage(pn) == null)
                        throw new Exception("Embedded Postman Bear sprite missing: " + pn);
                }
                var probeUpdateWin = new UpdateWindow(() => freshCfg);
                bool updateUiOk = probeUpdateWin != null && !probeUpdateWin.IsPresenting;
                probeUpdateWin.Close();
                if (!updateUiOk) throw new Exception("UpdateWindow instantiation failed");

                // 9. Live UIA reader + bubble speaker classification check
                var reader = new FeishuUiaReader();
                reader.EnsureInitialized();
                IntPtr hwnd;
                FeishuUiaReader.RECT rect;
                string liveInfo = "feishu_not_visible";
                if (reader.IsForegroundFeishu(out hwnd, out rect) || reader.FindAnyVisibleFeishu(out hwnd, out rect))
                {
                    var snap = reader.ReadSnapshot(hwnd, rect, cfg);
                    if (snap != null)
                    {
                        int selfCnt = snap.Messages.Count(m => m.IsSelf);
                        int otherCnt = snap.Messages.Count - selfCnt;
                        string seq = string.Join(",", snap.Messages.Select(m => m.IsSelf ? "ME" : "OT"));
                        liveInfo = string.Format("feishu_ok readMs={0} chatLen={1} msgs={2} self={3} other={4} lastIsSelf={5} seq=[{6}] hasInput={7} darkTheme={8}",
                            snap.ReadElapsedMs, (snap.ChatName ?? "").Length, snap.Messages.Count, selfCnt, otherCnt, snap.IsLastMessageFromSelf, seq, snap.HasInputBox, snap.IsDarkFeishuTheme);
                    }
                }

                // 8. Guarded immediate-send pure logic
                if (new AppConfig().AdoptAction != "fill") throw new Exception("AdoptAction default mismatch");
                if (AutoSendGuard.ShouldSend("fill", false) || AutoSendGuard.ShouldSend("fill", true))
                    throw new Exception("AutoSendGuard fill truth table failed");
                if (!AutoSendGuard.ShouldSend("send", false)) throw new Exception("AutoSendGuard send click failed");
                if (AutoSendGuard.ShouldSend("send", true)) throw new Exception("AutoSendGuard shift bypass failed");
                if (AutoSendGuard.Decide("好的我马上看", "好的我马上看") != AutoSendDecision.Send)
                    throw new Exception("AutoSendGuard exact match failed");
                if (AutoSendGuard.Decide(null, "x") != AutoSendDecision.Wait) throw new Exception("AutoSendGuard null wait failed");
                if (AutoSendGuard.Decide("", "x") != AutoSendDecision.Wait) throw new Exception("AutoSendGuard empty wait failed");
                if (AutoSendGuard.Decide("我先说 好的", "好的") != AutoSendDecision.Abort) throw new Exception("AutoSendGuard draft mismatch failed");
                if (AutoSendGuard.Decide("x", "  ") != AutoSendDecision.Abort) throw new Exception("AutoSendGuard blank pasted failed");

                // 9b. Thread placeholder draft filter + manual trigger protection + defer-loading + timeout classification
                if (!FeishuUiaReader.IsThreadReplyPlaceholder("回复话题") || !FeishuUiaReader.IsThreadReplyPlaceholder("Reply in thread"))
                    throw new Exception("IsThreadReplyPlaceholder failed");
                if (FeishuUiaReader.ExtractUnsentDraft("回复话题", "", "核心群") != "")
                    throw new Exception("ExtractUnsentDraft leaked thread placeholder 回复话题");
                if (FeishuUiaReader.ExtractUnsentDraft("Reply in thread", "", "核心群") != "")
                    throw new Exception("ExtractUnsentDraft leaked Reply in thread");
                if (FeishuUiaReader.ExtractUnsentDraft("发送给 核心群...", "", "核心群") != "")
                    throw new Exception("ExtractUnsentDraft leaked truncated chat placeholder");
                if (FeishuUiaReader.ExtractUnsentDraft("好的马上看", "回复话题", "核心群") != "好的马上看")
                    throw new Exception("ExtractUnsentDraft dropped real draft");
                if (PredictionFlowGuard.ShouldAutoHideForSelfLast(true, "fp1", "fp1"))
                    throw new Exception("Manual trigger should not be auto-hidden on same fingerprint self-last");
                if (!PredictionFlowGuard.ShouldAutoHideForSelfLast(true, "fp1", "fp2") || !PredictionFlowGuard.ShouldAutoHideForSelfLast(false, "", "fp1"))
                    throw new Exception("Auto-hide for self-last failed when non-manual or new message");
                if (!PredictionFlowGuard.ShouldKeepManualOverDraft(true, "fp1", "fp1", "草稿", "草稿")
                    || PredictionFlowGuard.ShouldKeepManualOverDraft(true, "fp1", "fp1", "草稿", "草稿2"))
                    throw new Exception("Manual trigger draft guard failed");
                if (!PredictionFlowGuard.ShouldDeferLoadingBar(false, true, true, false, "group", false, false))
                    throw new Exception("ShouldDeferLoadingBar must defer for unmentioned group under SuppressUnlessMentioned");
                if (PredictionFlowGuard.ShouldDeferLoadingBar(true, true, true, false, "group", false, false)
                    || PredictionFlowGuard.ShouldDeferLoadingBar(false, true, true, false, "p2p", false, false)
                    || PredictionFlowGuard.ShouldDeferLoadingBar(false, true, true, true, "group", false, false))
                    throw new Exception("ShouldDeferLoadingBar incorrectly deferred manual/p2p/mentioned trigger");
                if (PredictionFlowGuard.IsCallerCancellation(new TaskCanceledException(), false)
                    || !PredictionFlowGuard.IsCallerCancellation(new TaskCanceledException(), true))
                    throw new Exception("IsCallerCancellation failed to distinguish HTTP timeout from caller cancel");
                if (!GlobalInputHook.IsHeldKeyRepeat(0x31, 0x31, 500, 0)
                    || GlobalInputHook.IsHeldKeyRepeat(0x31, 0x31, 5000, 0)
                    || GlobalInputHook.IsHeldKeyRepeat(0x32, 0x31, 500, 0)
                    || GlobalInputHook.IsHeldKeyRepeat(0, 0, 0, 0))
                    throw new Exception("IsHeldKeyRepeat must only swallow auto-repeat of the adopted digit");
                var shownAt = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
                if (PredictionFlowGuard.CooldownRemainingMs(shownAt, shownAt.AddSeconds(3), 8, false) != 5000
                    || PredictionFlowGuard.CooldownRemainingMs(shownAt, shownAt.AddSeconds(8), 8, false) != 0
                    || PredictionFlowGuard.CooldownRemainingMs(DateTime.MinValue, shownAt, 8, false) != 0
                    || PredictionFlowGuard.CooldownRemainingMs(shownAt, shownAt.AddSeconds(-60), 8, false) != 8000)
                    throw new Exception("CooldownRemainingMs returned a wrong wait");
                if (PredictionFlowGuard.CooldownRemainingMs(shownAt, shownAt.AddSeconds(3), 8, true) != 0)
                    throw new Exception("Switching chats must be exempt from the cooldown");
                if (!PredictionFlowGuard.IsStalePrediction("fp1", "fp2") || PredictionFlowGuard.IsStalePrediction("fp1", "fp1"))
                    throw new Exception("IsStalePrediction must only match pills of another message");
                if (PasteTargetGuard.Decide("A群", "A群") != PasteTargetDecision.Paste)
                    throw new Exception("PasteTargetGuard must allow the chat the text was generated for");
                if (PasteTargetGuard.Decide("A群", "B群") != PasteTargetDecision.ChatChanged)
                    throw new Exception("PasteTargetGuard must block another chat");
                if (PasteTargetGuard.Decide("A群", "") != PasteTargetDecision.Unreadable
                    || PasteTargetGuard.Decide("A群", null) != PasteTargetDecision.Unreadable
                    || PasteTargetGuard.Decide("", "") != PasteTargetDecision.Unreadable)
                    throw new Exception("PasteTargetGuard must block when the chat is unknown");
                if (PasteTargetGuard.Decide("A群", "A群", "我看", "我看\r\n") != PasteTargetDecision.Paste
                    || PasteTargetGuard.Decide("A群", "A群", null, "随便") != PasteTargetDecision.Paste)
                    throw new Exception("PasteTargetGuard must allow the draft the continuation was generated from");
                if (PasteTargetGuard.Decide("A群", "A群", "我看", "我看看") != PasteTargetDecision.DraftChanged
                    || PasteTargetGuard.Decide("A群", "A群", "我看", null) != PasteTargetDecision.DraftChanged
                    || PasteTargetGuard.Decide("A群", "B群", "我看", "我看") != PasteTargetDecision.ChatChanged)
                    throw new Exception("PasteTargetGuard must block a continuation for another draft or chat");
                if (ClipboardPaster.ToTypableText("好的\r\n明天\t见\n") != "好的 明天 见 ")
                    throw new Exception("ToTypableText must never let a typed line break send the message");
                Func<uint, string, uint[], ClipboardFormatAction> decideFormat = (f, name, all) => ClipboardFormatPolicy.Decide(f, name, all);
                if (decideFormat(8, "", new uint[] { 2, 8 }) != ClipboardFormatAction.Copy
                    || decideFormat(2, "", new uint[] { 2, 8 }) != ClipboardFormatAction.Skip
                    || decideFormat(15, "", new uint[] { 15 }) != ClipboardFormatAction.Copy
                    || decideFormat(14, "", new uint[] { 3, 14 }) != ClipboardFormatAction.CopyMetafile
                    || decideFormat(0xC123, "HTML Format", new uint[] { 0xC123 }) != ClipboardFormatAction.Copy
                    || decideFormat(0xC123, "FileContents", new uint[] { 15, 0xC123 }) != ClipboardFormatAction.Skip)
                    throw new Exception("ClipboardFormatPolicy must back up images, files and rich text");
                if (decideFormat(2, "", new uint[] { 2 }) != ClipboardFormatAction.Unsafe
                    || decideFormat(0x80, "", new uint[] { 0x80 }) != ClipboardFormatAction.Unsafe
                    || decideFormat(0x201, "", new uint[] { 0x201, 13 }) != ClipboardFormatAction.Unsafe
                    || decideFormat(0xC123, "FileContents", new uint[] { 0xC123 }) != ClipboardFormatAction.Unsafe)
                    throw new Exception("ClipboardFormatPolicy must not replace content it cannot restore");
                if (PredictionFlowGuard.DecideResume("fp1", true, "fp1", 5000) != ResumeDecision.RestoreFromCache
                    || PredictionFlowGuard.DecideResume("fp1", false, "fp1", 5000) != ResumeDecision.PredictAgain)
                    throw new Exception("DecideResume must bring back pills of the same message");
                if (PredictionFlowGuard.DecideResume("fp1", true, "fp1", 100) != ResumeDecision.Wait)
                    throw new Exception("DecideResume must wait until a just-emptied draft is known not to be a sent reply");
                if (PredictionFlowGuard.DecideResume("fp1", true, "fp2", 5000) != ResumeDecision.None
                    || PredictionFlowGuard.DecideResume(null, true, "", 5000) != ResumeDecision.None)
                    throw new Exception("DecideResume must ignore another message");
                if (!PredictionFlowGuard.IsFullyShown(true, false) || PredictionFlowGuard.IsFullyShown(true, true) || PredictionFlowGuard.IsFullyShown(false, false))
                    throw new Exception("IsFullyShown must treat pills with a pending half as unfinished");
                var halfText = new List<ReplySuggestion> { new ReplySuggestion { Label = "确认", Text = "在的" } };
                var halfRx = new List<ReactionSuggestion> { new ReactionSuggestion("OK", "收到") };
                List<ReplySuggestion> gotText;
                List<ReactionSuggestion> gotRx;
                bool gotVisual;
                var halfCache = new PredictionMemoryCache();
                halfCache.UpdateReactions("rxOnly", halfRx);
                halfCache.RemoveIfUnfinished("rxOnly", true, false);
                halfCache.UpdateSuggestions("textOnly", halfText, false);
                halfCache.RemoveIfUnfinished("textOnly", false, true);
                if (halfCache.TryGet("rxOnly", out gotText, out gotRx, out gotVisual) || halfCache.TryGet("textOnly", out gotText, out gotRx, out gotVisual))
                    throw new Exception("RemoveIfUnfinished must drop an entry whose other half was cancelled");
                halfCache.UpdateSuggestions("noReactions", halfText, false);
                halfCache.RemoveIfUnfinished("noReactions", false, false);
                halfCache.UpdateSuggestions("full", halfText, false);
                halfCache.UpdateReactions("full", halfRx);
                halfCache.RemoveIfUnfinished("full", true, true);
                halfCache.RemoveIfUnfinished("missing", true, true);
                if (!halfCache.TryGet("noReactions", out gotText, out gotRx, out gotVisual) || !halfCache.TryGet("full", out gotText, out gotRx, out gotVisual) || gotRx == null)
                    throw new Exception("RemoveIfUnfinished must keep finished entries");
                string longAsk = "开头" + new string('中', 900) + "所以明天能上线吗？";
                string clippedAsk = PromptText.ClipMiddle(longAsk, 600);
                if (PromptText.ClipMiddle("短消息", 600) != "短消息"
                    || !clippedAsk.StartsWith("开头", StringComparison.Ordinal) || !clippedAsk.EndsWith("所以明天能上线吗？", StringComparison.Ordinal)
                    || clippedAsk.IndexOf("中间省略", StringComparison.Ordinal) < 0 || clippedAsk.Length > 620)
                    throw new Exception("ClipMiddle must keep both ends of a long message");
                for (int budget = 20; budget < 30; budget++)
                {
                    string emoji = PromptText.ClipMiddle("a" + string.Concat(Enumerable.Repeat("\U0001F600", 40)), budget);
                    for (int i = 0; i < emoji.Length; i++)
                    {
                        if (char.IsHighSurrogate(emoji[i]) && i + 1 < emoji.Length && char.IsLowSurrogate(emoji[i + 1])) i++;
                        else if (char.IsSurrogate(emoji[i])) throw new Exception("ClipMiddle must not split an emoji");
                    }
                }
                if (PromptText.NowLine(new DateTimeOffset(2026, 12, 31, 9, 5, 0, TimeSpan.FromHours(8))) != "当前本地时间：2026-12-31 周四 09:05（UTC+08:00）"
                    || !PromptText.NowLine(new DateTimeOffset(2027, 1, 3, 9, 5, 0, TimeSpan.FromHours(-3.5))).EndsWith("周日 09:05（UTC-03:30）", StringComparison.Ordinal))
                    throw new Exception("NowLine must state the local date, weekday, time and offset");
                var promptNow = new DateTimeOffset(new DateTime(2026, 6, 15, 14, 30, 0, DateTimeKind.Local));
                Func<DateTime, double> unixOf = local => (local.ToUniversalTime() - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
                double sentToday = unixOf(new DateTime(2026, 6, 15, 14, 5, 0, DateTimeKind.Local));
                if (PromptText.TimeLabel(sentToday, promptNow) != "14:05"
                    || PromptText.TimeLabel(unixOf(new DateTime(2026, 6, 14, 18, 20, 0, DateTimeKind.Local)), promptNow) != "06-14 18:20"
                    || PromptText.TimeLabel(unixOf(new DateTime(2025, 6, 14, 18, 20, 0, DateTimeKind.Local)), promptNow) != "2025-06-14 18:20")
                    throw new Exception("TimeLabel must show the local send time");
                if (PromptText.TimeLabel(0, promptNow) != "" || PromptText.TimeLabel(double.NaN, promptNow) != "" || PromptText.TimeLabel(sentToday + 10 * 86400, promptNow) != "")
                    throw new Exception("TimeLabel must stay empty when the send time is unknown");
                var promptSnap = new FeishuChatSnapshot
                {
                    ChatName = "测试群",
                    Messages = new List<ParsedMessage>
                    {
                        new ParsedMessage { Sender = "我", IsSelf = true, Text = "我来处理", TimeLabel = "昨天 18:20" },
                        new ParsedMessage { Sender = "李雷", Text = longAsk }
                    }
                };
                var promptCli = new LarkCliResolvedContext
                {
                    ChatName = "测试群",
                    Messages = new List<LarkCliMessage>
                    {
                        new LarkCliMessage { SenderName = "张三", IsSelf = true, Text = "我来处理", CreatedAtUnix = sentToday },
                        new LarkCliMessage { SenderName = "李雷", Text = longAsk }
                    }
                };
                foreach (bool viaCli in new[] { false, true })
                {
                    var cli = viaCli ? promptCli : null;
                    string ownLine = viaCli ? "[我](14:05): 我来处理" : "[我](昨天 18:20): 我来处理";
                    foreach (string prompt in new[]
                    {
                        LlmClient.BuildUserPrompt(promptSnap, cli, null, false, promptNow),
                        LlmClient.BuildReactionUserPrompt(promptSnap, cli, "group", null, promptNow),
                        LlmClient.BuildContinuationUserPrompt(promptSnap, cli, "草稿", promptNow)
                    })
                    {
                        if (prompt.IndexOf("当前本地时间：2026-06-15 周一 14:30", StringComparison.Ordinal) < 0
                            || prompt.IndexOf(ownLine, StringComparison.Ordinal) < 0
                            || prompt.IndexOf("[李雷]: 开头", StringComparison.Ordinal) < 0
                            || prompt.IndexOf("所以明天能上线吗？", StringComparison.Ordinal) < 0)
                            throw new Exception("Prompt lost the local time, the own-message mark, or the end of the latest message");
                    }
                }
                string realDataDir = AppPaths.OverrideDataDir;
                string probeDataDir = Path.Combine(Path.GetTempPath(), "LarkPredictSelfTest-" + Guid.NewGuid().ToString("N"));
                AppPaths.OverrideDataDir = probeDataDir;
                try
                {
                    var resumeStore = new TelemetryStore();
                    string resumeId = resumeStore.RecordShown(1, "群", "在吗", new List<ReplySuggestion> { new ReplySuggestion { Label = "确认", Text = "在的" } }, 10, false);
                    resumeStore.FinalizeExpiredPending(0);
                    if (!resumeStore.ResumeShown(resumeId) || resumeStore.ResumeShown("missing"))
                        throw new Exception("ResumeShown must reopen exactly the existing impression");
                    if (resumeStore.BuildSummary(1).TotalShown != 1 || resumeStore.FinalizeExpiredPending(0) != 1)
                        throw new Exception("ResumeShown must not add an impression");
                    resumeStore.RecordClicked(resumeId, 0, "在的");
                    if (resumeStore.ResumeShown(resumeId))
                        throw new Exception("ResumeShown must not reopen an adopted impression");
                }
                finally
                {
                    AppPaths.OverrideDataDir = realDataDir;
                    try { Directory.Delete(probeDataDir, true); } catch { }
                }

                // 9c. Zero-PowerShell native in-place executable swap & --wait-pid parser
                if (ParseWaitPidArg(new[] { "--wait-pid=4242" }) != 4242
                    || ParseWaitPidArg(new[] { "--wait-pid", "99" }) != 99
                    || ParseWaitPidArg(new[] { "--other" }) != 0)
                    throw new Exception("ParseWaitPidArg failed");

                string swapDir = Path.Combine(AppPaths.DataDir, "_swap_probe_" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(swapDir);
                try
                {
                    string targetBin = Path.Combine(swapDir, "LarkPredict.exe");
                    string stagedBin = Path.Combine(swapDir, "staged.exe");
                    string badBin = Path.Combine(swapDir, "bad.exe");
                    byte[] oldBytes = new byte[4096]; oldBytes[0] = (byte)'M'; oldBytes[1] = (byte)'Z'; oldBytes[2] = 1;
                    byte[] newBytes = new byte[4096]; newBytes[0] = (byte)'M'; newBytes[1] = (byte)'Z'; newBytes[2] = 2;
                    byte[] badBytes = new byte[4096]; badBytes[0] = (byte)'X'; badBytes[1] = (byte)'X';
                    File.WriteAllBytes(targetBin, oldBytes);
                    File.WriteAllBytes(stagedBin, newBytes);
                    File.WriteAllBytes(badBin, badBytes);

                    bool badRejected = false;
                    try { UpdateChecker.SwapExecutableInPlace(badBin, targetBin); }
                    catch { badRejected = true; }
                    if (!badRejected || File.ReadAllBytes(targetBin)[2] != 1)
                        throw new Exception("SwapExecutableInPlace failed to reject invalid PE");

                    string bakBin = UpdateChecker.SwapExecutableInPlace(stagedBin, targetBin);
                    if (!File.Exists(bakBin) || File.ReadAllBytes(bakBin)[2] != 1 || File.ReadAllBytes(targetBin)[2] != 2)
                        throw new Exception("SwapExecutableInPlace failed to swap and back up target");
                }
                finally
                {
                    try { Directory.Delete(swapDir, true); } catch { }
                }

                string report = "SELF_TEST_OK version=" + AppMeta.Version
                    + " flavor=" + AppMeta.BuildFlavor.Replace(" ", "_")
                    + " defaultGateway=true dpapi=true json=true selfMatch=true classifier=true clamp35=true atomicProposalGuard=true reactionCatalog182=true reactionPoolSplit=true dualTrack=true continuationParser=true impressionGate=true quietTracker=true versionScoreboard=true larkCliParser=true bubbleColor=true diagRedacted=true iconLoaded=true onboardingUi=true setupUi=true badgeFold=true updaterCore=true nativeSwap=true postmanSprites6=true updateUi=true autoSendGuard=true flowGuard=true pasteTargetGuard=true pillResume=true clipboardPolicy=true promptContext=true uia=" + liveInfo;
                File.WriteAllText(Path.Combine(AppPaths.DataDir, "self-test.txt"), report, System.Text.Encoding.UTF8);
                AppLog.Info(report);
                return 0;
            }
            catch (Exception ex)
            {
                string err = "SELF_TEST_FAIL: " + ex.Message;
                try { File.WriteAllText(Path.Combine(AppPaths.DataDir, "self-test.txt"), err, System.Text.Encoding.UTF8); } catch { }
                AppLog.Error(err);
                return 1;
            }
        }
    }

    internal enum ResumeDecision
    {
        None,
        Wait,
        RestoreFromCache,
        PredictAgain
    }

    internal static class PredictionFlowGuard
    {
        // Own bubble shows up within this time after a reply was sent, so an emptied draft was really deleted
        private const double DraftClearedSettleMs = 600;

        /// <summary>
        /// Decides what to do with pills that were interrupted (left Feishu, typed a draft) once the chat is idle again.
        /// </summary>
        public static ResumeDecision DecideResume(string suspendedFp, bool wasShown, string latestFp, double msSinceDraft)
        {
            if (string.IsNullOrEmpty(suspendedFp) || !string.Equals(suspendedFp, latestFp, StringComparison.Ordinal)) return ResumeDecision.None;
            if (msSinceDraft < DraftClearedSettleMs) return ResumeDecision.Wait;
            return wasShown ? ResumeDecision.RestoreFromCache : ResumeDecision.PredictAgain;
        }

        /// <summary>
        /// Text and reactions arrive separately. Pills whose other half is still loading cannot come back from the cache.
        /// </summary>
        public static bool IsFullyShown(bool pillsOnScreen, bool tracksPending)
        {
            return pillsOnScreen && !tracksPending;
        }

        public static bool ShouldAutoHideForSelfLast(bool manualActive, string manualFp, string snapFp)
        {
            if (manualActive && string.Equals(manualFp ?? "", snapFp ?? "", StringComparison.Ordinal))
                return false;
            return true;
        }

        public static bool ShouldKeepManualOverDraft(bool manualActive, string manualFp, string snapFp, string manualDraft, string snapDraft)
        {
            return manualActive
                && string.Equals(manualFp ?? "", snapFp ?? "", StringComparison.Ordinal)
                && string.Equals(manualDraft ?? "", snapDraft ?? "", StringComparison.Ordinal);
        }

        public static bool ShouldDeferLoadingBar(
            bool isManual, bool larkCliEnabled, bool suppressUnlessMentioned,
            bool snapMentioned, string cachedChatType, bool hasRecentMedia, bool isThreadPaneInput)
        {
            if (isManual || !larkCliEnabled || isThreadPaneInput) return false;
            bool knownP2p = string.Equals(cachedChatType ?? "", "p2p", StringComparison.OrdinalIgnoreCase);
            if (suppressUnlessMentioned && !snapMentioned && !knownP2p) return true;
            if (hasRecentMedia) return true;
            return false;
        }

        public static bool IsCallerCancellation(Exception ex, bool callerCancelled)
        {
            return callerCancelled && ex is OperationCanceledException;
        }

        public static int CooldownRemainingMs(DateTime lastShownUtc, DateTime nowUtc, double cooldownSeconds, bool skipCooldown)
        {
            if (skipCooldown) return 0;
            double totalMs = Math.Max(0, cooldownSeconds * 1000);
            double remaining = totalMs - (nowUtc - lastShownUtc).TotalMilliseconds;
            return (int)Math.Ceiling(Math.Max(0, Math.Min(totalMs, remaining)));
        }

        public static bool IsStalePrediction(string predictionFp, string latestFp)
        {
            return !string.Equals(predictionFp ?? "", latestFp ?? "", StringComparison.Ordinal);
        }
    }

    internal enum PasteTargetDecision
    {
        Paste,
        Unreadable,
        ChatChanged,
        DraftChanged
    }

    internal static class PasteTargetGuard
    {
        /// <summary>
        /// Compares the chat (and, for a continuation, the draft) a text was generated for with a fresh read taken
        /// right before pasting. A null <paramref name="expectedDraft"/> skips the draft check.
        /// </summary>
        public static PasteTargetDecision Decide(string expectedChat, string currentChat, string expectedDraft = null, string currentDraft = null)
        {
            if (string.IsNullOrEmpty(expectedChat) || string.IsNullOrEmpty(currentChat)) return PasteTargetDecision.Unreadable;
            if (!string.Equals(expectedChat, currentChat, StringComparison.Ordinal)) return PasteTargetDecision.ChatChanged;
            if (expectedDraft == null || string.Equals(TrimNewlines(expectedDraft), TrimNewlines(currentDraft), StringComparison.Ordinal))
                return PasteTargetDecision.Paste;
            return PasteTargetDecision.DraftChanged;
        }

        private static string TrimNewlines(string draft)
        {
            return (draft ?? "").TrimEnd('\r', '\n');
        }
    }

    internal sealed class WinCoordinator : IDisposable
    {
        [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        private readonly Dispatcher _ui;
        private readonly EventWaitHandle _wakeEvent;
        private readonly LlmClient _llm = new LlmClient();
        private readonly LarkCliClient _larkCli = new LarkCliClient();
        private readonly PredictionMemoryCache _cache = new PredictionMemoryCache(64, 30);
        private readonly TelemetryStore _telemetry = new TelemetryStore();
        private readonly ImpressionGate _impressionGate = new ImpressionGate();
        private readonly ChatQuietTracker _quietTracker = new ChatQuietTracker();
        private readonly OverlayWindow _overlay;
        private readonly ChatBadgeWindow _badge;
        private readonly UpdateWindow _updateWin;
        private readonly GlobalInputHook _hook;
        private readonly NotifyIcon _tray;

        private PlatformReleaseInfo _availableUpdate;
        private bool _availableUpdateIsImportant;
        private bool _availableUpdateAllowLocal;
        private bool _isCheckingUpdates;
        private DispatcherTimer _updateInitialTimer;
        private DispatcherTimer _updatePeriodicTimer;
        private DispatcherTimer _updateDeferredTimer;
        private int _deferredUpdateRetries;

        private AppConfig _cfg;
        private StrategyPolicy _policy;
        private OnboardingWindow _onboardingWin;
        private SetupWindow _setupWin;
        private EvolutionCenterWindow _evoWin;
        private volatile bool _isOnboardingOpen;
        private volatile string _backgroundFeishuChatName = "";
        private IntPtr _backgroundFeishuHwnd = IntPtr.Zero;
        private Thread _uiaThread;
        private Thread _wakeThread;
        private volatile bool _running;
        private readonly AutoResetEvent _clickWake = new AutoResetEvent(false);
        private readonly AutoResetEvent _pasteWake = new AutoResetEvent(false);
        private PasteRequest _pasteReadRequest;
        private DispatcherTimer _reconcileTimer;
        private DispatcherTimer _typingPauseTimer;
        private DispatcherTimer _reactionFeedbackTimer;
        private DispatcherTimer _burstDebounceTimer;
        private string _burstDebounceChat = "";
        private DispatcherTimer _cooldownRetryTimer;
        private string _cooldownRetryChat = "";
        private string _cooldownRetryFingerprint = "";
        private readonly DraftAdoptionTracker _draftTracker = new DraftAdoptionTracker();

        private FeishuChatSnapshot _latestSnap;
        private DualTrackOverlayState _dualTrack = new DualTrackOverlayState();
        private LarkCliResolvedContext _activeLarkCtx;
        private List<ReplySuggestion> _currentSuggestions = new List<ReplySuggestion>();
        private string _currentSuggestionsFingerprint = "";
        private string _currentSuggestionsChat = "";
        private string _shownEventId = "";
        private string _suspendedFingerprint;
        private bool _suspendedWasShown;
        private bool _suspendedWasPartlyShown;
        private string _activeCacheKey = "";
        private DateTime _lastDraftSeenUtc = DateTime.MinValue;
        private bool _lastUsedVisual;
        private bool _lastIsMock;
        private string _lastChatName = "";
        private string _lastTriggeredFingerprint = "";
        private string _activeImpressionKey = "";
        private string _activeConversationKey = "";
        private string _activeChatKey = "";
        private string _activeChatType = "group";
        private EffectiveChatPolicy _activeEffPolicy;
        private readonly HashSet<string> _dismissedFingerprints = new HashSet<string>();
        private readonly Dictionary<string, DateTime> _chatLastShownUtc = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        private int _generation;
        private CancellationTokenSource _textCts;
        private CancellationTokenSource _reactionCts;
        private CancellationTokenSource _ctxCts;
        private bool _trackAInFlight;
        private bool _trackBInFlight;
        private bool _manualTriggerActive;
        private string _manualTriggerFingerprint = "";
        private string _manualTriggerDraft = "";
        private bool _lastFrontmost;

        // Tab typing continuation state (strictly paste-only, NEVER auto-sends)
        private int _continuationGeneration;
        private CancellationTokenSource _continuationCts;
        private string _activeContinuationSuffix = "";
        private string _activeContinuationDraft = "";
        private string _activeContinuationChat = "";
        private DateTime _lastTypingKeyUtc = DateTime.MinValue;
        private DateTime _lastSnapshotAtUtc = DateTime.MinValue;
        private bool _continuationPendingAfterPause;
        private string _lastObservedDraft = "";
        private string _lastObservedDraftChat = "";

        // Reaction 3s undo state
        private string _lastAppliedReactionMsgId = "";
        private string _lastAppliedReactionId = "";
        private string _lastAppliedReactionGlyph = "";
        private string _lastAppliedReactionEventId = "";
        private bool _isShowingReactionFeedback;

        // Instant send reconciliation state
        private string _pendingEventId = "";
        private string _pendingEventChat = "";
        private DateTime _pendingEventAt = DateTime.MinValue;
        private string _pendingBaselineLastSelfText = "";
        private string _lastNonEmptyDraft = "";
        private string _lastNonEmptyDraftChat = "";
        private bool _awaitingPostEnterCheck;

        // A suggestion chosen by the user whose Ctrl+V has not been issued yet (at most one)
        private const double PasteModifierTimeoutSeconds = 5.0;
        private const double PasteCheckTimeoutSeconds = 1.5;
        private PasteRequest _pendingPaste;
        private DispatcherTimer _pendingPasteTimer;

        // Guarded immediate-send state
        private string _autoSendText;
        private string _autoSendChat = "";
        private IntPtr _autoSendHwnd = IntPtr.Zero;
        private DateTime _autoSendDeadlineUtc = DateTime.MinValue;

        // Evolution diagnosis state
        private bool _isEvolutionRunning;
        private string _lastEvolutionError = "";
        private int _cachedPendingProposals;

        public WinCoordinator(Dispatcher ui, EventWaitHandle wakeEvent)
        {
            _ui = ui;
            _wakeEvent = wakeEvent;
            _cfg = ConfigStore.Load();
            _policy = PolicyStore.Load();
            _cachedPendingProposals = CountPendingProposals();
            _overlay = new OverlayWindow();
            _badge = new ChatBadgeWindow();
            _updateWin = new UpdateWindow(() => _cfg);
            _hook = new GlobalInputHook(ui);
            _tray = new NotifyIcon
            {
                Icon = AppIconHelper.LoadTrayIcon(),
                Text = "LarkPredict · 飞书智能回复助手",
                Visible = true
            };

            WireEvents();
            RebuildTrayMenu();
        }

        private void WireEvents()
        {
            _overlay.OnSelectSuggestion += (idx, shift) => AdoptSuggestion(idx, shift);
            _overlay.OnSelectReaction += AdoptReaction;
            _overlay.OnUndoReaction += UndoLastReaction;
            _overlay.OnAcceptContinuation += suffix => AcceptContinuation();
            _overlay.OnRefreshClicked += () => TriggerPrediction(true);
            _overlay.OnDismissClicked += DismissCurrent;
            _overlay.OnOpenSetupClicked += OpenSetupWindow;

            _badge.OnToggleWhitelistClicked += ToggleCurrentChatWhitelist;
            _badge.OnManualTriggerClicked += () => TriggerPrediction(true);
            _badge.OnOpenEvolutionClicked += OpenEvolutionCenter;
            _badge.OnOpenSettingsClicked += OpenSetupWindow;

            _updateWin.OnSkipVersion += skippedVer =>
            {
                _cfg.SkippedUpdateVersion = skippedVer ?? "";
                _cfg.LastNotifiedUpdateVersion = skippedVer ?? "";
                ConfigStore.Save(_cfg);
                _availableUpdate = null;
                _availableUpdateIsImportant = false;
                RebuildTrayMenu();
            };
            _updateWin.OnDismissLater += () =>
            {
                if (_availableUpdate != null)
                {
                    _cfg.LastNotifiedUpdateVersion = _availableUpdate.Version ?? "";
                    ConfigStore.Save(_cfg);
                }
            };
            _updateWin.OnRequestShutdownForSwap += () =>
            {
                AppLog.Info("Exiting gracefully for Windows hot-swap update.");
                Dispose();
                System.Windows.Application.Current.Shutdown();
            };

            _hook.OnAdoptIndex += (idx, shift) => AdoptSuggestion(idx, shift);
            _hook.OnAcceptContinuation += AcceptContinuation;
            _hook.OnDismiss += DismissCurrent;
            _hook.OnManualTrigger += () => TriggerPrediction(true);
            _hook.OnFeishuMouseClick += () => _clickWake.Set();
            _hook.OnFeishuEnterPressed += HandleFeishuEnterPressed;
            _hook.OnFeishuTypingKey += HandleFeishuTypingKey;

            _tray.DoubleClick += (s, e) => _ui.BeginInvoke(new Action(OpenSetupWindow));
        }

        public void Start(bool forceOpenSetup, bool forceOpenOnboarding, bool forceOpenEvo)
        {
            _running = true;
            _hook.Start();

            if (_wakeEvent != null)
            {
                _wakeThread = new Thread(() =>
                {
                    while (_running)
                    {
                        try
                        {
                            if (_wakeEvent.WaitOne(500) && _running)
                            {
                                _ui.BeginInvoke(new Action(() =>
                                {
                                    if (_isOnboardingOpen || !_cfg.OnboardingCompleted)
                                        OpenOnboardingWindow();
                                    else
                                        OpenSetupWindow();
                                }));
                            }
                        }
                        catch { break; }
                    }
                })
                {
                    Name = "LarkPredict.Wake",
                    IsBackground = true
                };
                _wakeThread.Start();
            }

            _uiaThread = new Thread(UiaPollLoop)
            {
                Name = "LarkPredict.UIA",
                IsBackground = true
            };
            _uiaThread.SetApartmentState(ApartmentState.STA);
            _uiaThread.Start();

            // Background timer every 30s to finalize expired pending events (>300s) & check auto-evolution trigger
            _reconcileTimer = new DispatcherTimer(DispatcherPriority.Background, _ui)
            {
                Interval = TimeSpan.FromSeconds(30)
            };
            _reconcileTimer.Tick += (s, e) =>
            {
                int finalized = _telemetry.FinalizeExpiredPending(300);
                if (finalized > 0)
                {
                    RefreshEvoWindowIfOpen();
                    MaybeTriggerAutoEvolution();
                }
            };
            _reconcileTimer.Start();

            // Typing pause timer for Tab inline continuation
            _typingPauseTimer = new DispatcherTimer(DispatcherPriority.Normal, _ui)
            {
                Interval = TimeSpan.FromMilliseconds(Math.Max(200, Math.Min(1500, _cfg.TypingPauseMs)))
            };
            _typingPauseTimer.Tick += (s, e) =>
            {
                _typingPauseTimer.Stop();
                TriggerTypingContinuation();
            };

            // Adaptive group burst debounce timer (ENG-002)
            _burstDebounceTimer = new DispatcherTimer(DispatcherPriority.Normal, _ui)
            {
                Interval = TimeSpan.FromMilliseconds(BurstDebouncePolicy.GroupBurstIdleDelayMs)
            };
            _burstDebounceTimer.Tick += (s, e) =>
            {
                _burstDebounceTimer.Stop();
                if (!_lastFrontmost || !_cfg.Enabled || _latestSnap == null) return;
                if (!string.Equals(_latestSnap.ChatName ?? "", _burstDebounceChat, StringComparison.Ordinal)) return;
                if (!string.IsNullOrWhiteSpace(_latestSnap.DraftText) || _latestSnap.IsLastMessageFromSelf) return;
                TriggerPrediction(false);
            };

            _cooldownRetryTimer = new DispatcherTimer(DispatcherPriority.Normal, _ui);
            _cooldownRetryTimer.Tick += (s, e) => RetryAfterCooldown();

            // Reaction feedback / 3s undo auto-hide timer
            _reactionFeedbackTimer = new DispatcherTimer(DispatcherPriority.Normal, _ui)
            {
                Interval = TimeSpan.FromMilliseconds(3200)
            };
            _reactionFeedbackTimer.Tick += (s, e) =>
            {
                _reactionFeedbackTimer.Stop();
                ClearReactionFeedbackState();
                if (_isShowingReactionFeedback)
                {
                    _isShowingReactionFeedback = false;
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.IsContinuationVisible = false;
                    _hook.SuggestionCount = 0;
                }
            };

            // Clean up any leftover .bak or old staged update folders from previous successful self-update
            UpdateChecker.CleanupPreviousBackup();
            StartBackgroundUpdateChecks();

            // Warm lark-cli owner identity quietly in background if enabled (never blocks startup)
            if (_cfg.LarkCliEnabled)
            {
                Task.Run(() => _larkCli.DetectEnvironmentAsync(_cfg.LarkCliPath, CancellationToken.None));
            }

            bool hasKey = SecureKeyStore.HasKey(_cfg.ProviderId)
                || string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);

            AppLog.Info(string.Format("LarkPredict started version={0} provider={1} model={2} expertModel={3} policy=v{4} hasKey={5} mock={6}",
                AppMeta.Version, _cfg.ProviderId, _cfg.Model, _cfg.EffectiveEvolutionModel(), _policy.Version, hasKey, _cfg.MockMode));

            if (forceOpenOnboarding)
            {
                OpenOnboardingWindow();
            }
            else if (forceOpenEvo)
            {
                OpenEvolutionCenter();
            }
            else if (forceOpenSetup)
            {
                OpenSetupWindow();
            }
            else if (!_cfg.OnboardingCompleted && !hasKey && !_cfg.MockMode)
            {
                OpenOnboardingWindow();
            }
        }

        private void UiaPollLoop()
        {
            var reader = new FeishuUiaReader();
            reader.EnsureInitialized();
            DateTime lastFullRead = DateTime.MinValue;
            DateTime lastBgProbe = DateTime.MinValue;
            string lastGeomKey = "";
            var wakeHandles = new WaitHandle[] { _pasteWake, _clickWake };

            while (_running)
            {
                try
                {
                    int signaled = WaitHandle.WaitAny(wakeHandles, 140);
                    if (!_running) break;
                    if (signaled == 0)
                    {
                        ReadForPendingPaste(reader);
                        continue;
                    }

                    bool woken = signaled == 1;
                    if (woken && _pasteWake.WaitOne(_awaitingPostEnterCheck ? 240 : 75))
                    {
                        ReadForPendingPaste(reader);
                        _clickWake.Set();
                        continue;
                    }

                    IntPtr setupHwnd = IntPtr.Zero;
                    IntPtr evoHwnd = IntPtr.Zero;
                    _ui.Invoke(new Action(() =>
                    {
                        if (_setupWin != null && _setupWin.IsVisible)
                            setupHwnd = new WindowInteropHelper(_setupWin).Handle;
                        if (_evoWin != null && _evoWin.IsVisible)
                            evoHwnd = new WindowInteropHelper(_evoWin).Handle;
                    }));

                    IntPtr hwnd;
                    FeishuUiaReader.RECT rect;
                    bool feishuFg = reader.IsForegroundFeishu(out hwnd, out rect);

                    if (!feishuFg)
                    {
                        if (!reader.IsOurWindowForeground(_overlay.Handle, setupHwnd)
                            && !reader.IsOurWindowForeground(_badge.Handle, evoHwnd))
                        {
                            _hook.IsFeishuFrontmost = false;
                            if (_lastFrontmost)
                            {
                                _lastFrontmost = false;
                                lastGeomKey = "";
                                _ui.BeginInvoke(new Action(HandleFeishuLeftForeground));
                            }
                        }

                        // While the 3-step Landing Onboarding window is open, live-detect any visible Feishu window behind it
                        if (_isOnboardingOpen && (DateTime.UtcNow - lastBgProbe).TotalMilliseconds >= 1000)
                        {
                            lastBgProbe = DateTime.UtcNow;
                            IntPtr bgHwnd;
                            FeishuUiaReader.RECT bgRect;
                            if (reader.FindAnyVisibleFeishu(out bgHwnd, out bgRect))
                            {
                                var bgSnap = reader.ReadSnapshot(bgHwnd, bgRect, _cfg);
                                _backgroundFeishuHwnd = bgHwnd;
                                _backgroundFeishuChatName = (bgSnap != null && !string.IsNullOrWhiteSpace(bgSnap.ChatName))
                                    ? bgSnap.ChatName.Trim()
                                    : "";
                            }
                            else
                            {
                                _backgroundFeishuHwnd = IntPtr.Zero;
                                _backgroundFeishuChatName = "";
                            }
                        }
                        continue;
                    }

                    bool justEntered = !_lastFrontmost;
                    _lastFrontmost = true;
                    _hook.IsFeishuFrontmost = true;

                    string geomKey = string.Format("{0},{1},{2},{3}", rect.Left, rect.Top, rect.Width, rect.Height);
                    bool geomChanged = geomKey != lastGeomKey;
                    bool pollDue = (DateTime.UtcNow - lastFullRead).TotalMilliseconds >= 450;

                    if (justEntered || woken || geomChanged || pollDue)
                    {
                        lastGeomKey = geomKey;
                        lastFullRead = DateTime.UtcNow;
                        var snap = reader.ReadSnapshot(hwnd, rect, _cfg);
                        if (snap != null)
                        {
                            _ui.BeginInvoke(new Action(() => HandleSnapshot(snap)));
                        }
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Error("UiaPollLoop error: " + ex.Message);
                    Thread.Sleep(400);
                }
            }
        }

        private void ReadForPendingPaste(FeishuUiaReader reader)
        {
            var req = Interlocked.Exchange(ref _pasteReadRequest, null);
            if (req == null) return;
            FeishuChatSnapshot fresh = null;
            try
            {
                IntPtr hwnd;
                FeishuUiaReader.RECT rect;
                if (reader.TryGetPasteTarget(req.WindowHwnd, out hwnd, out rect))
                {
                    // A failed read drops the reader's cached chat element, so the second try looks it up again
                    fresh = reader.ReadSnapshot(hwnd, rect, _cfg) ?? reader.ReadSnapshot(hwnd, rect, _cfg);
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("Paste check read failed: " + ex.Message);
            }
            PostUi(() => HandlePasteCheck(req, fresh));
        }

        private void HandleFeishuLeftForeground()
        {
            CancelPendingPaste("left_foreground");
            SuspendPills();
            ClearPendingAutoSend();
            ClearManualTriggerState();
            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            CancelPendingPrediction();
            CancelTypingContinuation();
            _isShowingReactionFeedback = false;
            if (_reactionFeedbackTimer != null) _reactionFeedbackTimer.Stop();
            _overlay.HideBar();
            _badge.HideBadge();
            _hook.IsOverlayVisible = false;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;
        }

        private void ToggleCurrentChatWhitelist()
        {
            string chatName = !string.IsNullOrEmpty(_lastChatName)
                ? _lastChatName
                : (_latestSnap != null ? _latestSnap.ChatName : "");
            if (string.IsNullOrWhiteSpace(chatName)) return;

            if (!_cfg.WhitelistOnly)
            {
                bool muted = _cfg.MutedChats.Any(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                if (muted)
                {
                    _cfg.MutedChats.RemoveAll(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    AppLog.Info("MiniBadge unmuted chat");
                }
                else
                {
                    _cfg.MutedChats.Add(chatName);
                    DismissCurrent();
                    AppLog.Info("MiniBadge muted chat");
                }
            }
            else
            {
                bool allowed = _cfg.IsChatAllowed(chatName);
                if (allowed)
                {
                    _cfg.AllowedChats.RemoveAll(x => chatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    CancelPendingPrediction();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.SuggestionCount = 0;
                    AppLog.Info("MiniBadge removed chat from whitelist");
                }
                else
                {
                    _cfg.AllowedChats.Add(chatName);
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    AppLog.Info("MiniBadge added chat to whitelist");
                }
            }

            ConfigStore.Save(_cfg);
            RebuildTrayMenu();
            RefreshBadge();

            if (_cfg.IsChatAllowed(chatName) && _latestSnap != null && !_latestSnap.IsLastMessageFromSelf)
            {
                TriggerPrediction(false);
            }
        }

        private static int CountPendingProposals()
        {
            return EvolutionRunStore.Load().Count(r => r.Status == "pending" && r.Proposal != null && r.Proposal.ShouldUpdate);
        }

        private bool ShouldUseDarkOverlay(FeishuChatSnapshot snap)
        {
            string mode = (_cfg != null && !string.IsNullOrWhiteSpace(_cfg.OverlayThemeMode))
                ? _cfg.OverlayThemeMode.Trim()
                : "auto";
            if (string.Equals(mode, "washi", StringComparison.OrdinalIgnoreCase)) return false;
            if (string.Equals(mode, "sumi", StringComparison.OrdinalIgnoreCase)) return true;
            return snap != null ? snap.IsDarkFeishuTheme : true;
        }

        private void RefreshBadge()
        {
            if (!_lastFrontmost || _latestSnap == null || string.IsNullOrWhiteSpace(_latestSnap.ChatName))
            {
                _badge.HideBadge();
                return;
            }
            bool allowed = _cfg.IsChatAllowed(_latestSnap.ChatName);
            _badge.UpdateState(_latestSnap, _latestSnap.ChatName, allowed, _cfg.WhitelistOnly, _cachedPendingProposals, ShouldUseDarkOverlay(_latestSnap));
        }

        private void HandleFeishuEnterPressed()
        {
            ClearManualTriggerState();
            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            string enterChat = _latestSnap != null ? (_latestSnap.ChatName ?? "") : _activeChatKey;
            _draftTracker.NoteEnterPressed(enterChat);
            CancelTypingContinuation();
            if (_suspendedFingerprint != null)
            {
                _dismissedFingerprints.Add(_suspendedFingerprint);
                _suspendedFingerprint = null;
            }
            if (_overlay.IsBarVisible || HasPendingPredictionTasks())
            {
                CancelPendingPrediction();
                if (_latestSnap != null) _dismissedFingerprints.Add(_latestSnap.ContentFingerprint);
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
                _hook.IsContinuationVisible = false;
                _hook.SuggestionCount = 0;
                AppLog.Info("Overlay hidden immediately on Feishu Enter send");
            }

            if (!string.IsNullOrEmpty(_activeChatKey))
            {
                _quietTracker.Reset(_activeChatKey);
            }

            if (_cfg.EvolutionEnabled && !_cfg.MockMode && !string.IsNullOrEmpty(_pendingEventId)
                && (DateTime.UtcNow - _pendingEventAt).TotalSeconds <= 300)
            {
                _awaitingPostEnterCheck = true;
            }
            _clickWake.Set();
        }

        private void CheckInstantSendReconciliation(FeishuChatSnapshot snap)
        {
            if (!_cfg.EvolutionEnabled || _cfg.MockMode || snap == null) return;

            if (!string.IsNullOrWhiteSpace(snap.DraftText))
            {
                _lastNonEmptyDraft = snap.DraftText.Trim();
                _lastNonEmptyDraftChat = snap.ChatName;
            }

            if (string.IsNullOrEmpty(_pendingEventId))
            {
                _awaitingPostEnterCheck = false;
                return;
            }

            if ((DateTime.UtcNow - _pendingEventAt).TotalSeconds > 120)
            {
                _telemetry.FinalizeExpiredPending(120);
                ClearPendingEvent();
                return;
            }

            if (!string.Equals(snap.ChatName, _pendingEventChat, StringComparison.Ordinal))
            {
                return;
            }

            string currentBottomSelf = GetBottomSelfMessageText(snap);
            bool newSelfBubbleAppeared = !string.IsNullOrEmpty(currentBottomSelf)
                && !string.Equals(currentBottomSelf, _pendingBaselineLastSelfText, StringComparison.Ordinal);

            bool draftClearedAfterSend = string.IsNullOrWhiteSpace(snap.DraftText)
                && !string.IsNullOrEmpty(_lastNonEmptyDraft)
                && string.Equals(_lastNonEmptyDraftChat, snap.ChatName, StringComparison.Ordinal)
                && (_awaitingPostEnterCheck || newSelfBubbleAppeared);

            if (newSelfBubbleAppeared)
            {
                string groundTruth = currentBottomSelf;
                if (draftClearedAfterSend && _lastNonEmptyDraft.Length > groundTruth.Length && _lastNonEmptyDraft.StartsWith(groundTruth.Substring(0, Math.Min(8, groundTruth.Length))))
                {
                    groundTruth = _lastNonEmptyDraft;
                }
                CompleteReconciliation(groundTruth);
            }
            else if (draftClearedAfterSend)
            {
                CompleteReconciliation(_lastNonEmptyDraft);
            }
            else if (_awaitingPostEnterCheck)
            {
                _awaitingPostEnterCheck = false;
            }
        }

        private void CompleteReconciliation(string actualSentText)
        {
            string evId = _pendingEventId;
            ClearPendingEvent();
            if (_telemetry.ReconcileWithActualSend(evId, actualSentText))
            {
                RefreshEvoWindowIfOpen();
                MaybeTriggerAutoEvolution();
            }
        }

        private void ClearPendingEvent()
        {
            _pendingEventId = "";
            _pendingEventChat = "";
            _pendingBaselineLastSelfText = "";
            _lastNonEmptyDraft = "";
            _lastNonEmptyDraftChat = "";
            _awaitingPostEnterCheck = false;
        }

        private static string GetBottomSelfMessageText(FeishuChatSnapshot snap)
        {
            if (snap == null || snap.Messages == null || snap.Messages.Count == 0) return "";
            var last = snap.Messages[snap.Messages.Count - 1];
            return last.IsSelf ? (last.Text ?? "").Trim() : "";
        }

        private void HandleSnapshot(FeishuChatSnapshot snap)
        {
            TryCompletePendingAutoSend(snap);

            bool chatSwitched = !string.IsNullOrEmpty(snap.ChatName)
                && !string.Equals(snap.ChatName, _lastChatName, StringComparison.Ordinal);

            CheckInstantSendReconciliation(snap);

            string abandonedEventId;
            var draftTransition = _draftTracker.ObserveDraft(snap.DraftText, snap.ChatName, out abandonedEventId);
            if (draftTransition == DraftAdoptionTransition.Abandoned && !string.IsNullOrEmpty(abandonedEventId))
            {
                if (_cfg.EvolutionEnabled && _telemetry.RecordDraftAbandoned(abandonedEventId))
                {
                    if (string.Equals(_pendingEventId, abandonedEventId, StringComparison.Ordinal))
                    {
                        ClearPendingEvent();
                    }
                    RefreshEvoWindowIfOpen();
                    MaybeTriggerAutoEvolution();
                }
            }

            _latestSnap = snap;
            _lastSnapshotAtUtc = DateTime.UtcNow;
            string snapDraft = (snap.DraftText ?? "").TrimEnd('\r', '\n');

            if (!string.IsNullOrEmpty(snap.ChatName) && chatSwitched)
            {
                _lastChatName = snap.ChatName;
                ClearPendingAutoSend();
                ClearManualTriggerState();
                if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
                _dismissedFingerprints.Clear();
                _suspendedFingerprint = null;
                _lastTriggeredFingerprint = "";
                _lastNonEmptyDraft = "";
                _lastNonEmptyDraftChat = "";
                _lastObservedDraft = snapDraft;
                _lastObservedDraftChat = snap.ChatName;
                _activeContinuationDraft = "";
                _activeContinuationChat = "";
                _continuationPendingAfterPause = false;
                _activeLarkCtx = null;
                _activeChatType = "group";
                _isShowingReactionFeedback = false;
                if (_reactionFeedbackTimer != null) _reactionFeedbackTimer.Stop();
                ClearReactionFeedbackState();
                CancelPendingPrediction();
                CancelTypingContinuation();
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
                _hook.IsContinuationVisible = false;
                _hook.SuggestionCount = 0;
                RebuildTrayMenu();
                int selfCnt = snap.Messages.Count(m => m.IsSelf);
                int otherCnt = snap.Messages.Count - selfCnt;
                AppLog.Info(string.Format("Chat switched readMs={0} msgs={1} self={2} other={3} lastIsSelf={4} hasInput={5}",
                    snap.ReadElapsedMs, snap.Messages.Count, selfCnt, otherCnt, snap.IsLastMessageFromSelf, snap.HasInputBox));
            }

            if (_overlay.IsBarVisible)
            {
                _overlay.UpdateAnchor(snap);
            }

            RefreshBadge();

            if (!_cfg.Enabled || string.IsNullOrEmpty(snap.ChatName)) return;

            if (!_cfg.MockMode && !_cfg.IsChatAllowed(snap.ChatName))
            {
                if (_overlay.IsBarVisible)
                {
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.IsContinuationVisible = false;
                }
                return;
            }

            if (_isShowingReactionFeedback)
            {
                return;
            }

            if (_manualTriggerActive && !string.Equals(snap.ContentFingerprint ?? "", _manualTriggerFingerprint, StringComparison.Ordinal))
            {
                ClearManualTriggerState();
            }

            // Active draft handling & Tab typing continuation (handles UIA latency & CJK IME commits reliably)
            if (!string.IsNullOrWhiteSpace(snapDraft) && !_lastIsMock)
            {
                if (PredictionFlowGuard.ShouldKeepManualOverDraft(_manualTriggerActive, _manualTriggerFingerprint, snap.ContentFingerprint, _manualTriggerDraft, snapDraft))
                {
                    return;
                }
                _lastDraftSeenUtc = DateTime.UtcNow;
                SuspendPills();
                ClearManualTriggerState();
                if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
                if (!_hook.IsContinuationVisible && (_overlay.IsBarVisible || HasPendingPredictionTasks()))
                {
                    CancelPendingPrediction();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.SuggestionCount = 0;
                }

                bool draftChanged = !string.Equals(snapDraft, _lastObservedDraft, StringComparison.Ordinal)
                    || !string.Equals(snap.ChatName, _lastObservedDraftChat, StringComparison.Ordinal);

                if (draftChanged)
                {
                    _lastObservedDraft = snapDraft;
                    _lastObservedDraftChat = snap.ChatName;
                    if (_hook.IsContinuationVisible && !string.Equals(snapDraft, _activeContinuationDraft, StringComparison.Ordinal))
                    {
                        CancelTypingContinuation();
                        _overlay.HideBar();
                        _hook.IsOverlayVisible = false;
                    }
                    if (_cfg.TypingContinuationEnabled && !_cfg.MockMode && snapDraft.Trim().Length >= 2 && snapDraft.Length <= 120)
                    {
                        _continuationPendingAfterPause = true;
                        if (_typingPauseTimer != null)
                        {
                            _typingPauseTimer.Stop();
                            _typingPauseTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(200, Math.Min(1500, _cfg.TypingPauseMs)));
                            _typingPauseTimer.Start();
                        }
                    }
                }
                else if (_continuationPendingAfterPause && (_typingPauseTimer == null || !_typingPauseTimer.IsEnabled))
                {
                    // Pause timer already elapsed while UIA was catching up -> fire continuation now!
                    TriggerTypingContinuation();
                }
                return;
            }
            else
            {
                _lastObservedDraft = "";
                _lastObservedDraftChat = snap.ChatName ?? "";
                _continuationPendingAfterPause = false;
                if (_hook.IsContinuationVisible)
                {
                    CancelTypingContinuation();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                }
            }

            if (snap.IsLastMessageFromSelf)
            {
                if (!PredictionFlowGuard.ShouldAutoHideForSelfLast(_manualTriggerActive, _manualTriggerFingerprint, snap.ContentFingerprint))
                {
                    return;
                }
                if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
                _suspendedFingerprint = null;
                _quietTracker.Reset(snap.ChatName);
                if (_overlay.IsBarVisible || HasPendingPredictionTasks())
                {
                    CancelPendingPrediction();
                    _overlay.HideBar();
                    _hook.IsOverlayVisible = false;
                    _hook.SuggestionCount = 0;
                    AppLog.Info("Overlay hidden: latest bubble in chat is self");
                }
                _lastTriggeredFingerprint = snap.ContentFingerprint;
                return;
            }

            if (_dismissedFingerprints.Contains(snap.ContentFingerprint)) return;
            switch (PredictionFlowGuard.DecideResume(
                _suspendedFingerprint, _suspendedWasShown, snap.ContentFingerprint, (DateTime.UtcNow - _lastDraftSeenUtc).TotalMilliseconds))
            {
                case ResumeDecision.Wait:
                    return;
                case ResumeDecision.RestoreFromCache:
                    if (RestoreSuspendedPills(snap)) return;
                    _lastTriggeredFingerprint = ""; // Expired or cleared by a settings change
                    break;
                case ResumeDecision.PredictAgain:
                    _suspendedFingerprint = null;
                    _lastTriggeredFingerprint = "";
                    if (!_suspendedWasPartlyShown) break;
                    // The half already shown started the cooldown; it must not hold up the rest of the same prediction
                    TriggerPrediction(false, true);
                    return;
            }
            if (string.Equals(_lastTriggeredFingerprint, snap.ContentFingerprint, StringComparison.Ordinal)) return;

            string cachedDebounceChatType = _cfg.LarkCliEnabled ? _larkCli.TryGetCachedChatType(snap.ChatName) : "";
            string debounceChatType = (_activeLarkCtx != null && string.Equals(_activeLarkCtx.ChatName ?? "", snap.ChatName ?? "", StringComparison.Ordinal))
                ? _activeLarkCtx.ChatType
                : (!string.IsNullOrEmpty(cachedDebounceChatType) ? cachedDebounceChatType : _activeChatType);
            int debounceMs = BurstDebouncePolicy.DelayMilliseconds(
                chatSwitched,
                debounceChatType,
                DetectMentionedInSnap(snap, _cfg),
                HasPendingPredictionTasks());
            if (debounceMs <= 0)
            {
                if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
                TriggerPrediction(false, chatSwitched);
            }
            else
            {
                _lastTriggeredFingerprint = snap.ContentFingerprint;
                _burstDebounceChat = snap.ChatName ?? "";
                if (_burstDebounceTimer != null)
                {
                    _burstDebounceTimer.Stop();
                    _burstDebounceTimer.Interval = TimeSpan.FromMilliseconds(debounceMs);
                    _burstDebounceTimer.Start();
                }
            }
        }

        private static bool DetectMentionedInSnap(FeishuChatSnapshot snap, AppConfig cfg)
        {
            if (snap == null || snap.Messages == null || snap.Messages.Count == 0) return false;
            string text = snap.Messages[snap.Messages.Count - 1].Text ?? "";
            if (text.IndexOf("@所有人", StringComparison.Ordinal) >= 0 || text.IndexOf("@All", StringComparison.OrdinalIgnoreCase) >= 0)
                return true;
            if (cfg != null)
            {
                foreach (var alias in cfg.GetSelfAliases())
                {
                    if (alias.Length >= 2 && text.IndexOf("@" + alias, StringComparison.OrdinalIgnoreCase) >= 0)
                        return true;
                }
            }
            return false;
        }

        private void BindSuggestions(List<ReplySuggestion> suggestions, string chat, string fingerprint)
        {
            _currentSuggestions = suggestions;
            _currentSuggestionsChat = chat;
            _currentSuggestionsFingerprint = fingerprint;
        }

        // Remembers the pills (or the prediction still on its way) that leaving Feishu or typing is about to hide.
        private void SuspendPills()
        {
            if (_burstDebounceTimer != null && _burstDebounceTimer.IsEnabled)
            {
                _suspendedFingerprint = _lastTriggeredFingerprint;
                _suspendedWasShown = false;
                _suspendedWasPartlyShown = false;
                return;
            }
            bool pillsOnScreen = _overlay.IsBarVisible && !_hook.IsContinuationVisible && !_isShowingReactionFeedback
                && (_dualTrack.HasText || _dualTrack.HasReactions);
            bool tracksPending = HasPendingPredictionTasks();
            if (!pillsOnScreen && !tracksPending) return;
            _suspendedFingerprint = _currentSuggestionsFingerprint;
            _suspendedWasShown = PredictionFlowGuard.IsFullyShown(pillsOnScreen, tracksPending) && !_lastIsMock;
            _suspendedWasPartlyShown = pillsOnScreen && tracksPending;
        }

        // Same impression as before: skips the gates, the shown counters, the cooldown and the model.
        private bool RestoreSuspendedPills(FeishuChatSnapshot snap)
        {
            string fingerprint = _suspendedFingerprint;
            _suspendedFingerprint = null;

            var effPolicy = _policy.ResolveForChat(snap.ChatName);
            bool wantReactions = WantReactions(snap, effPolicy);
            if (!TryLoadCachedTrack(BuildCacheKey(effPolicy, wantReactions, fingerprint), wantReactions, snap.ChatName, fingerprint)) return false;

            _lastTriggeredFingerprint = fingerprint;
            if (_cooldownRetryTimer != null) _cooldownRetryTimer.Stop();
            RenderDualTrackOverlay(snap);
            if (_telemetry.ResumeShown(_shownEventId)) TrackPendingEvent(_shownEventId, snap);
            AppLog.Info("Pills restored from cache text=" + _dualTrack.Suggestions.Count + " rx=" + _dualTrack.Reactions.Count);
            return true;
        }

        private bool WantReactions(FeishuChatSnapshot snap, EffectiveChatPolicy effPolicy)
        {
            return _cfg.IsEmojiReactionsActive && effPolicy.ReactionEnabled && !snap.IsLastMessageFromSelf;
        }

        private string BuildCacheKey(EffectiveChatPolicy effPolicy, bool wantReactions, string fingerprint)
        {
            return string.Format("{0}|{1}|{2}|v{3}|{4}|{5}",
                _cfg.ProviderId, _cfg.Model, wantReactions ? _cfg.EffectiveReactionModel() : "norx",
                effPolicy.PolicyVersion, _cfg.LarkCliEnabled ? "cli1" : "cli0", fingerprint);
        }

        private bool TryLoadCachedTrack(string cacheKey, bool wantReactions, string chat, string fingerprint)
        {
            List<ReplySuggestion> cachedText;
            List<ReactionSuggestion> cachedRx;
            bool cachedVis;
            if (!_cache.TryGet(cacheKey, out cachedText, out cachedRx, out cachedVis)) return false;

            var useRx = wantReactions ? (cachedRx ?? new List<ReactionSuggestion>()) : new List<ReactionSuggestion>();
            _dualTrack = new DualTrackOverlayState
            {
                TextStatus = (cachedText != null && cachedText.Count > 0) ? TextTrackStatus.Ready : TextTrackStatus.Failed,
                Suggestions = cachedText ?? new List<ReplySuggestion>(),
                UsedVisual = cachedVis,
                IsMock = false,
                ReactionStatus = useRx.Count > 0 ? ReactionTrackStatus.Ready : ReactionTrackStatus.Disabled,
                Reactions = useRx
            };
            BindSuggestions(_dualTrack.Suggestions, chat, fingerprint);
            _lastUsedVisual = cachedVis;
            _lastIsMock = false;
            return _dualTrack.ShouldBeVisible;
        }

        private void BlockByGate(GateReason reason, EffectiveChatPolicy effPolicy, string blockedFp)
        {
            _telemetry.RecordGate(effPolicy.PolicyVersion, reason);
            _lastTriggeredFingerprint = blockedFp;
            if (!PredictionFlowGuard.IsStalePrediction(_currentSuggestionsFingerprint, blockedFp)) return;

            CancelPendingPrediction();
            if (_overlay.IsBarVisible)
            {
                _overlay.HideBar();
                AppLog.Info("Overlay hidden: newer message blocked by gate " + reason);
            }
            _hook.IsOverlayVisible = false;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;
        }

        private void ScheduleCooldownRetry(string chat, string blockedFp, int remainingMs)
        {
            if (_cooldownRetryTimer == null) return;
            _cooldownRetryChat = chat;
            _cooldownRetryFingerprint = blockedFp;
            _cooldownRetryTimer.Stop();
            _cooldownRetryTimer.Interval = TimeSpan.FromMilliseconds(remainingMs + 50);
            _cooldownRetryTimer.Start();
        }

        private void RetryAfterCooldown()
        {
            _cooldownRetryTimer.Stop();
            var snap = _latestSnap;
            if (snap == null || !string.Equals(snap.ChatName ?? "", _cooldownRetryChat, StringComparison.Ordinal)) return;

            // Busy right now (left Feishu, typing, reaction feedback): let the next idle snapshot trigger it instead
            if (!_lastFrontmost || _isShowingReactionFeedback || !string.IsNullOrWhiteSpace(snap.DraftText))
            {
                if (string.Equals(_lastTriggeredFingerprint, _cooldownRetryFingerprint, StringComparison.Ordinal))
                {
                    _lastTriggeredFingerprint = "";
                }
                return;
            }

            // A newer message still settling in the burst debounce triggers by itself
            if (_burstDebounceTimer != null && _burstDebounceTimer.IsEnabled) return;
            if (!_cfg.Enabled || !_cfg.IsChatAllowed(snap.ChatName) || snap.IsLastMessageFromSelf) return;
            if (_dismissedFingerprints.Contains(snap.ContentFingerprint)) return;
            TriggerPrediction(false);
        }

        private void TriggerPrediction(bool isManual, bool skipCooldown = false)
        {
            var snap = _latestSnap;
            if (snap == null || string.IsNullOrEmpty(snap.ChatName))
            {
                AppLog.Info("TriggerPrediction skipped: no active Feishu chat snapshot.");
                return;
            }

            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            CancelTypingContinuation();
            _isShowingReactionFeedback = false;
            if (_reactionFeedbackTimer != null) _reactionFeedbackTimer.Stop();

            var effPolicy = _policy.ResolveForChat(snap.ChatName);
            string chatKey = snap.ChatName;
            string convKey = snap.ChatName;
            string incomingFp = snap.ContentFingerprint ?? "";
            string impressionKey = ImpressionGate.MakeKey(convKey, incomingFp);
            bool snapMentioned = DetectMentionedInSnap(snap, _cfg);

            // Unified gating (applied identically to both cache hits & live requests; manual trigger bypasses)
            string cachedChatType = _cfg.LarkCliEnabled ? _larkCli.TryGetCachedChatType(chatKey) : "";
            if (isManual)
            {
                _manualTriggerActive = true;
                _manualTriggerFingerprint = incomingFp;
                _manualTriggerDraft = (snap.DraftText ?? "").TrimEnd('\r', '\n');
                _quietTracker.Reset(chatKey);
                _dismissedFingerprints.Remove(incomingFp);
            }
            else if (!_cfg.MockMode)
            {
                ClearManualTriggerState();
                var gateReject = _impressionGate.Rejection(impressionKey, false);
                if (gateReject.HasValue)
                {
                    if (gateReject.Value == GateReason.MessageCap)
                    {
                        _quietTracker.IsQuiet(impressionKey, convKey, chatKey, _activeChatType, effPolicy, snapMentioned, false, true);
                    }
                    BlockByGate(gateReject.Value, effPolicy, incomingFp);
                    return;
                }

                if (_quietTracker.IsQuiet(impressionKey, convKey, chatKey, _activeChatType, effPolicy, snapMentioned, false, false))
                {
                    BlockByGate(GateReason.QuietMode, effPolicy, incomingFp);
                    return;
                }

                DateTime lastShown;
                int cooldownMs = _chatLastShownUtc.TryGetValue(chatKey, out lastShown)
                    ? PredictionFlowGuard.CooldownRemainingMs(lastShown, DateTime.UtcNow, effPolicy.CooldownSeconds, skipCooldown)
                    : 0;
                if (cooldownMs > 0)
                {
                    BlockByGate(GateReason.Cooldown, effPolicy, incomingFp);
                    ScheduleCooldownRetry(chatKey, incomingFp, cooldownMs);
                    return;
                }

                if (effPolicy.SuppressUnlessMentioned && !_cfg.LarkCliEnabled && !snapMentioned)
                {
                    BlockByGate(GateReason.GroupMentionGate, effPolicy, incomingFp);
                    return;
                }
            }

            if (_cooldownRetryTimer != null) _cooldownRetryTimer.Stop();
            _suspendedFingerprint = null;
            _lastTriggeredFingerprint = incomingFp;
            _activeImpressionKey = impressionKey;
            _activeConversationKey = convKey;
            _activeChatKey = chatKey;
            _activeChatType = !string.IsNullOrEmpty(cachedChatType) ? cachedChatType : "group";
            _activeEffPolicy = effPolicy;

            if (_cfg.MockMode)
            {
                var mocks = new List<ReplySuggestion>
                {
                    new ReplySuggestion { Label = "收到", Text = "好的，我这就看下回复你" },
                    new ReplySuggestion { Label = "追问", Text = "这个具体口径方便同步下吗？" },
                    new ReplySuggestion { Label = "推进", Text = "明白，我晚点拉大家对齐一下" }
                };
                var mockRx = _cfg.IsEmojiReactionsActive
                    ? new List<ReactionSuggestion> { new ReactionSuggestion("OK", "收到"), new ReactionSuggestion("THUMBSUP", "点赞") }
                    : new List<ReactionSuggestion>();
                _dualTrack = new DualTrackOverlayState
                {
                    TextStatus = TextTrackStatus.Ready,
                    Suggestions = mocks,
                    UsedVisual = false,
                    IsMock = true,
                    ReactionStatus = mockRx.Count > 0 ? ReactionTrackStatus.Ready : ReactionTrackStatus.Disabled,
                    Reactions = mockRx
                };
                BindSuggestions(mocks, chatKey, incomingFp);
                _lastUsedVisual = false;
                _lastIsMock = true;
                _overlay.ShowDualTrack(_dualTrack, _cfg.Model, snap, ShouldUseDarkOverlay(snap), _cfg.AdoptAction == "send");
                _hook.IsOverlayVisible = true;
                _hook.IsContinuationVisible = false;
                _hook.SuggestionCount = mocks.Count;
                return;
            }

            string apiKey = SecureKeyStore.LoadKey(_cfg.ProviderId);
            bool keyOptional = string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);
            if (!keyOptional && string.IsNullOrWhiteSpace(apiKey))
            {
                if (isManual)
                {
                    _overlay.ShowNotice("尚未配置 API Key，点击右侧按钮 30 秒完成设置", true, snap, ShouldUseDarkOverlay(snap));
                    _hook.IsOverlayVisible = true;
                    _hook.IsContinuationVisible = false;
                    _hook.SuggestionCount = 0;
                }
                return;
            }

            bool wantReactions = WantReactions(snap, effPolicy);
            string cacheKey = BuildCacheKey(effPolicy, wantReactions, incomingFp);
            if (!isManual && TryLoadCachedTrack(cacheKey, wantReactions, chatKey, incomingFp))
            {
                _impressionGate.Shown(impressionKey, false);
                _quietTracker.Shown(impressionKey, convKey, chatKey, _activeChatType, effPolicy);
                _chatLastShownUtc[chatKey] = DateTime.UtcNow;
                RenderDualTrackOverlay(snap);
                RecordDualTrackTelemetry(snap, effPolicy.PolicyVersion, 0, _dualTrack.UsedVisual, _dualTrack.Suggestions, _dualTrack.Reactions, _activeLarkCtx, false);
                AppLog.Info("Prediction cache hit text=" + _dualTrack.Suggestions.Count + " rx=" + _dualTrack.Reactions.Count);
                return;
            }

            // Launch TWO completely independent concurrent tracks (Track A = Text, Track B = Reactions).
            // Whichever arrives first renders immediately; neither waits for or cancels the other!
            CancelPendingPrediction();
            _activeCacheKey = cacheKey;
            int gen = ++_generation;
            _textCts = new CancellationTokenSource();
            _reactionCts = new CancellationTokenSource();
            _ctxCts = new CancellationTokenSource();
            var textCt = _textCts.Token;
            var rxCt = _reactionCts.Token;
            var ctxCt = _ctxCts.Token;

            _dualTrack = new DualTrackOverlayState
            {
                TextStatus = TextTrackStatus.Loading,
                ReactionStatus = wantReactions ? ReactionTrackStatus.Loading : ReactionTrackStatus.Disabled
            };
            BindSuggestions(new List<ReplySuggestion>(), chatKey, incomingFp);
            _lastIsMock = false;
            _trackAInFlight = true;
            _trackBInFlight = wantReactions;

            bool deferLoadingUntilContext = PredictionFlowGuard.ShouldDeferLoadingBar(
                isManual, _cfg.LarkCliEnabled, effPolicy.SuppressUnlessMentioned,
                snapMentioned, cachedChatType, snap.HasRecentMedia, snap.IsThreadPaneInput);
            bool overlayLoadingPresented = !deferLoadingUntilContext;
            if (overlayLoadingPresented)
            {
                RenderDualTrackOverlay(snap);
            }

            bool wantVisual = (_cfg.AlwaysAttachScreenshot || (_cfg.VisualFallbackEnabled && snap.HasRecentMedia))
                && ProviderCatalog.ModelLikelySupportsVision(_cfg.ProviderId, _cfg.Model);

            bool impressionRecorded = false;
            string currentEventId = "";
            long recordedContextMs = 0;
            long recordedVisualMs = 0;
            long recordedLlmMs = 0;
            long recordedReactionMs = 0;

            Action<FeishuChatSnapshot, LarkCliResolvedContext, long, bool, long, long, long, long> ensureImpressionRecorded = (curSnap, lctx, latMs, vis, cMs, vMs, lMs, rMs) =>
            {
                if (impressionRecorded) return;
                impressionRecorded = true;
                string cType = lctx != null && !string.IsNullOrEmpty(lctx.ChatType) ? lctx.ChatType : "group";
                string realImpKey = (lctx != null && !string.IsNullOrEmpty(lctx.LastMessageId))
                    ? ImpressionGate.MakeKey(lctx.ChatId + "|" + (lctx.ThreadId ?? ""), lctx.LastMessageId)
                    : impressionKey;
                _activeChatType = cType;
                _activeImpressionKey = realImpKey;
                _impressionGate.Shown(impressionKey, isManual);
                if (realImpKey != impressionKey) _impressionGate.Shown(realImpKey, isManual);
                _quietTracker.Shown(realImpKey, convKey, chatKey, cType, effPolicy);
                _chatLastShownUtc[chatKey] = DateTime.UtcNow;

                currentEventId = RecordDualTrackTelemetry(curSnap, effPolicy.PolicyVersion, latMs, vis, _dualTrack.Suggestions, _dualTrack.Reactions, lctx, false, cMs, vMs, lMs, rMs);
            };

            // Shared optional lark-cli enrichment task (never throws; silently falls back to UIA8 on error/timeout)
            Task<LarkCliResolvedContext> ctxTask = _cfg.LarkCliEnabled
                ? Task.Run(async () =>
                {
                    var ctxSw = Stopwatch.StartNew();
                    try
                    {
                        if (ctxCt.IsCancellationRequested) return null;
                        using (var linked = CancellationTokenSource.CreateLinkedTokenSource(ctxCt))
                        {
                            linked.CancelAfter(6500);
                            var resCtx = await _larkCli.ResolveContextForSnapshotAsync(snap, _cfg, effPolicy.MaxContextMessages, linked.Token);
                            ctxSw.Stop();
                            Interlocked.Exchange(ref recordedContextMs, ctxSw.ElapsedMilliseconds);
                            return resCtx;
                        }
                    }
                    catch (Exception ex)
                    {
                        ctxSw.Stop();
                        Interlocked.Exchange(ref recordedContextMs, ctxSw.ElapsedMilliseconds);
                        if (ctxCt.IsCancellationRequested && ex is OperationCanceledException)
                        {
                            return null;
                        }
                        string reason = (ex is OperationCanceledException) ? "lark-cli 超过 6.5s 超时" : ex.Message;
                        AppLog.Info("LarkCli context enrich skipped (falling back to UIA8): " + reason);
                        return null;
                    }
                })
                : Task.FromResult<LarkCliResolvedContext>(null);

            // Track A: Text Reply Generation (independent; waits at most 2.6s for optional lark-cli enrichment then falls back to UIA8)
            Task.Run(async () =>
            {
                try
                {
                    LarkCliResolvedContext lctx = null;
                    long trackACtxWaitMs = 0;
                    if (_cfg.LarkCliEnabled)
                    {
                        var ctxWaitSw = Stopwatch.StartNew();
                        var waitDone = await Task.WhenAny(ctxTask, Task.Delay(2600, textCt));
                        ctxWaitSw.Stop();
                        trackACtxWaitMs = ctxWaitSw.ElapsedMilliseconds;
                        if (waitDone == ctxTask) lctx = await ctxTask;
                        else Interlocked.Exchange(ref recordedContextMs, trackACtxWaitMs);
                    }
                    if (textCt.IsCancellationRequested) return;

                    // If lark-cli gave ground-truth that latest message is self or group mention-gated, honor it cleanly
                    if (lctx != null && !isManual)
                    {
                        if (lctx.IsLastMessageFromSelf && !snap.IsThreadPaneInput)
                        {
                            AppLog.Info("TrackA skipped: lctx.IsLastMessageFromSelf");
                            PostUi(() =>
                            {
                                if (gen != _generation) return;
                                _quietTracker.Reset(chatKey);
                                CancelPendingPrediction();
                                _overlay.HideBar();
                                _hook.IsOverlayVisible = false;
                                _hook.SuggestionCount = 0;
                            });
                            return;
                        }
                        if (effPolicy.SuppressUnlessMentioned && ChatQuietTracker.IsGroupChatType(lctx.ChatType) && !lctx.IsOwnerMentioned)
                        {
                            AppLog.Info("TrackA skipped: groupMentionGate chatType=" + lctx.ChatType);
                            PostUi(() =>
                            {
                                if (gen != _generation) return;
                                _telemetry.RecordGate(effPolicy.PolicyVersion, GateReason.GroupMentionGate);
                                CancelPendingPrediction();
                                _overlay.HideBar();
                                _hook.IsOverlayVisible = false;
                                _hook.SuggestionCount = 0;
                            });
                            return;
                        }
                    }
                    else if (lctx == null && !isManual && effPolicy.SuppressUnlessMentioned && !snapMentioned
                        && (string.Equals(cachedChatType, "group", StringComparison.OrdinalIgnoreCase)
                            || LarkCliClient.LooksLikeMultiPersonGroupName(chatKey)))
                    {
                        AppLog.Info("TrackA skipped: groupMentionGate (cached group fallback)");
                        PostUi(() =>
                        {
                            if (gen != _generation) return;
                            _telemetry.RecordGate(effPolicy.PolicyVersion, GateReason.GroupMentionGate);
                            CancelPendingPrediction();
                            _overlay.HideBar();
                            _hook.IsOverlayVisible = false;
                            _hook.SuggestionCount = 0;
                        });
                        return;
                    }

                    if (deferLoadingUntilContext)
                    {
                        PostUi(() =>
                        {
                            if (gen != _generation || !_lastFrontmost) return;
                            overlayLoadingPresented = true;
                            if (_dualTrack.IsTextLoading || _dualTrack.HasReactions)
                            {
                                RenderDualTrackOverlay(_latestSnap ?? snap);
                            }
                        });
                    }

                    byte[] jpeg = null;
                    long visElapsed = 0;
                    if (wantVisual)
                    {
                        var visSw = Stopwatch.StartNew();
                        jpeg = WindowCapture.CaptureChatPaneJpeg(snap);
                        visSw.Stop();
                        if (jpeg != null && jpeg.Length > 0)
                        {
                            visElapsed = visSw.ElapsedMilliseconds;
                            Interlocked.Exchange(ref recordedVisualMs, visElapsed);
                        }
                    }
                    var res = await _llm.PredictRepliesAsync(_cfg, effPolicy, apiKey, snap, jpeg, textCt, lctx);
                    if (textCt.IsCancellationRequested) return;
                    Interlocked.Exchange(ref recordedLlmMs, res.ElapsedMs);
                    long rxMsNow = Interlocked.Read(ref recordedReactionMs);

                    PostUi(() =>
                    {
                        if (gen != _generation || !_lastFrontmost) return;
                        _trackAInFlight = false;
                        if (lctx != null) _activeLarkCtx = lctx;

                        if (res.Suggestions == null || res.Suggestions.Count == 0)
                        {
                            AppLog.Info("TrackA(Text) returned 0 suggestions model=" + _cfg.Model);
                            _dualTrack.TextStatus = TextTrackStatus.Failed;
                            var emptySnap = _latestSnap ?? snap;
                            if (!_dualTrack.ShouldBeVisible && isManual)
                            {
                                _overlay.ShowNotice("模型未返回有效回复建议，请稍后重试", false, emptySnap, ShouldUseDarkOverlay(emptySnap));
                                _hook.IsOverlayVisible = true;
                                _hook.SuggestionCount = 0;
                            }
                            else
                            {
                                RenderDualTrackOverlay(emptySnap);
                            }
                            return;
                        }

                        _cache.UpdateSuggestions(cacheKey, res.Suggestions, res.UsedVisual);
                        _dualTrack.Suggestions = res.Suggestions;
                        _dualTrack.UsedVisual = res.UsedVisual;
                        _dualTrack.TextStatus = TextTrackStatus.Ready;
                        BindSuggestions(res.Suggestions, chatKey, incomingFp);
                        _lastUsedVisual = res.UsedVisual;
                        overlayLoadingPresented = true;

                        var curSnap = _latestSnap ?? snap;
                        RenderDualTrackOverlay(curSnap);
                        long endToEndLatencyMs = trackACtxWaitMs + visElapsed + res.ElapsedMs;
                        if (!impressionRecorded)
                        {
                            ensureImpressionRecorded(curSnap, _activeLarkCtx, endToEndLatencyMs, res.UsedVisual, trackACtxWaitMs, visElapsed, res.ElapsedMs, rxMsNow);
                        }
                        else if (!string.IsNullOrEmpty(currentEventId))
                        {
                            _telemetry.UpdateShownSuggestions(currentEventId, res.Suggestions, endToEndLatencyMs, res.UsedVisual, trackACtxWaitMs, visElapsed, res.ElapsedMs);
                        }
                        AppLog.Info(string.Format("TrackA(Text) OK model={0} v={1} totalMs={2} stages(ctx={3},vis={4},llm={5},rx={6}) visual={7} count={8} cli={9}",
                            _cfg.Model, effPolicy.PolicyVersion, endToEndLatencyMs, trackACtxWaitMs, visElapsed, res.ElapsedMs, rxMsNow, res.UsedVisual, res.Suggestions.Count, lctx != null));
                    });
                }
                catch (Exception ex)
                {
                    if (PredictionFlowGuard.IsCallerCancellation(ex, textCt.IsCancellationRequested)) return;
                    string errMsg = (ex is OperationCanceledException) ? "模型响应超时（22秒）" : ex.Message;
                    AppLog.Error("TrackA(Text) failed: " + errMsg);
                    PostUi(() =>
                    {
                        if (gen != _generation) return;
                        _trackAInFlight = false;
                        _dualTrack.TextStatus = TextTrackStatus.Failed;
                        var errSnap = _latestSnap ?? snap;
                        if (_dualTrack.ShouldBeVisible && (overlayLoadingPresented || _dualTrack.HasReactions))
                        {
                            // Keep reaction droplets (or loading) alive even if text failed!
                            RenderDualTrackOverlay(errSnap);
                        }
                        else if (isManual)
                        {
                            _overlay.ShowNotice("预测失败：" + (errMsg.Length > 42 ? errMsg.Substring(0, 42) + "…" : errMsg), true, errSnap, ShouldUseDarkOverlay(errSnap));
                            _hook.IsOverlayVisible = true;
                            _hook.SuggestionCount = 0;
                        }
                        else
                        {
                            _overlay.HideBar();
                            _hook.IsOverlayVisible = false;
                            _hook.SuggestionCount = 0;
                        }
                    });
                }
            });

            // Track B: Emoji Reaction Matching (100% independent concurrent track; ONLY runs when lark-cli enabled & resolved om_ messageId)
            if (wantReactions)
            {
                Task.Run(async () =>
                {
                    try
                    {
                        var lctx = await ctxTask;
                        if (rxCt.IsCancellationRequested) return;

                        if (lctx == null || (lctx.IsLastMessageFromSelf && !snap.IsThreadPaneInput)
                            || (!isManual && effPolicy.SuppressUnlessMentioned && ChatQuietTracker.IsGroupChatType(lctx.ChatType) && !lctx.IsOwnerMentioned)
                            || string.IsNullOrEmpty(lctx.LastMessageId)
                            || !lctx.LastMessageId.StartsWith("om_", StringComparison.Ordinal))
                        {
                            PostUi(() =>
                            {
                                if (gen != _generation) return;
                                _trackBInFlight = false;
                                _dualTrack.ReactionStatus = ReactionTrackStatus.Failed;
                                if (overlayLoadingPresented || _dualTrack.HasText)
                                {
                                    RenderDualTrackOverlay(_latestSnap ?? snap);
                                }
                            });
                            return;
                        }

                        var rxRes = await _llm.PredictReactionsAsync(_cfg, effPolicy, apiKey, snap, lctx, rxCt);
                        if (rxCt.IsCancellationRequested) return;

                        PostUi(() =>
                        {
                            if (gen != _generation || !_lastFrontmost) return;
                            _trackBInFlight = false;
                            _activeLarkCtx = lctx;
                            if (rxRes.Reactions == null || rxRes.Reactions.Count == 0)
                            {
                                _dualTrack.ReactionStatus = ReactionTrackStatus.Failed;
                                if (overlayLoadingPresented || _dualTrack.HasText)
                                {
                                    RenderDualTrackOverlay(_latestSnap ?? snap);
                                }
                                return;
                            }

                            _cache.UpdateReactions(cacheKey, rxRes.Reactions);
                            _dualTrack.Reactions = rxRes.Reactions;
                            _dualTrack.ReactionStatus = ReactionTrackStatus.Ready;
                            overlayLoadingPresented = true;

                            var curSnap = _latestSnap ?? snap;
                            RenderDualTrackOverlay(curSnap);
                            var rxCodes = rxRes.Reactions.Select(r => r.EmojiType).ToList();
                            Interlocked.Exchange(ref recordedReactionMs, rxRes.ElapsedMs);
                            long ctxMsForRx = Interlocked.Read(ref recordedContextMs);
                            long visMsForRx = Interlocked.Read(ref recordedVisualMs);
                            long llmMsForRx = Interlocked.Read(ref recordedLlmMs);
                            if (!impressionRecorded)
                            {
                                ensureImpressionRecorded(curSnap, lctx, ctxMsForRx + rxRes.ElapsedMs, false, ctxMsForRx, visMsForRx, llmMsForRx, rxRes.ElapsedMs);
                            }
                            else if (!string.IsNullOrEmpty(currentEventId))
                            {
                                _telemetry.UpdateShownReactions(currentEventId, rxCodes, rxRes.ElapsedMs);
                            }
                            AppLog.Info(string.Format("TrackB(Reaction) OK model={0} ms={1} count={2} emojis=[{3}]",
                                rxRes.ModelUsed, rxRes.ElapsedMs, rxRes.Reactions.Count, string.Join(",", rxCodes)));
                        });
                    }
                    catch (Exception ex)
                    {
                        if (PredictionFlowGuard.IsCallerCancellation(ex, rxCt.IsCancellationRequested)) return;
                        string errMsg = (ex is OperationCanceledException) ? "表情模型响应超时（12秒）" : ex.Message;
                        AppLog.Info("TrackB(Reaction) failed (text unaffected): " + errMsg);
                        PostUi(() =>
                        {
                            if (gen != _generation) return;
                            _trackBInFlight = false;
                            _dualTrack.ReactionStatus = ReactionTrackStatus.Failed;
                            if (overlayLoadingPresented || _dualTrack.HasText)
                            {
                                RenderDualTrackOverlay(_latestSnap ?? snap);
                            }
                        });
                    }
                });
            }
        }

        private void PostUi(Action action)
        {
            if (action == null) return;
            _ui.BeginInvoke(action);
        }

        private void RenderDualTrackOverlay(FeishuChatSnapshot snap)
        {
            if (snap == null || _dualTrack == null || !_dualTrack.ShouldBeVisible)
            {
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
                _hook.IsContinuationVisible = false;
                _hook.SuggestionCount = 0;
                return;
            }
            _overlay.ShowDualTrack(_dualTrack, _cfg.Model, snap, ShouldUseDarkOverlay(snap), _cfg.AdoptAction == "send");
            _hook.IsOverlayVisible = true;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = _dualTrack.HasText ? _dualTrack.Suggestions.Count : 0;
        }

        private string RecordDualTrackTelemetry(
            FeishuChatSnapshot snap, int policyVersion, long latencyMs, bool usedVisual,
            List<ReplySuggestion> suggestions, List<ReactionSuggestion> reactions, LarkCliResolvedContext lctx, bool skip,
            long contextMs = 0, long visualMs = 0, long llmMs = 0, long reactionMs = 0)
        {
            _shownEventId = "";
            if (skip || !_cfg.EvolutionEnabled || _cfg.MockMode || snap == null) return "";
            string incoming = "";
            if (lctx != null && lctx.Messages != null && lctx.Messages.Count > 0)
                incoming = lctx.Messages[lctx.Messages.Count - 1].Text ?? "";
            else if (snap.Messages != null && snap.Messages.Count > 0)
                incoming = snap.Messages[snap.Messages.Count - 1].Text ?? "";

            var rxCodes = (reactions != null && reactions.Count > 0)
                ? reactions.Select(r => r.EmojiType).ToList()
                : new List<string>();
            string msgId = (lctx != null && !string.IsNullOrEmpty(lctx.LastMessageId))
                ? lctx.LastMessageId
                : (snap.ContentFingerprint ?? "");

            _shownEventId = _telemetry.RecordShown(
                policyVersion,
                snap.ChatName,
                incoming,
                suggestions,
                latencyMs,
                usedVisual,
                rxCodes,
                _cfg.Model,
                lctx != null ? lctx.ChatId : "",
                lctx != null ? lctx.ChatType : "group",
                msgId,
                contextMs,
                visualMs,
                llmMs,
                reactionMs);
            TrackPendingEvent(_shownEventId, snap);
            return _pendingEventId;
        }

        private void TrackPendingEvent(string eventId, FeishuChatSnapshot snap)
        {
            _pendingEventId = eventId;
            _pendingEventChat = snap.ChatName;
            _pendingEventAt = DateTime.UtcNow;
            _pendingBaselineLastSelfText = GetBottomSelfMessageText(snap);
            _awaitingPostEnterCheck = false;
        }

        private void AdoptReaction(ReactionSuggestion rx)
        {
            if (rx == null) return;
            var snap = _latestSnap;
            if (_cfg.MockMode)
            {
                _isShowingReactionFeedback = true;
                _overlay.ShowReactionFeedback("applied", rx.DisplayGlyph, "演示表态 " + rx.Label, snap, ShouldUseDarkOverlay(snap));
                _reactionFeedbackTimer.Interval = TimeSpan.FromMilliseconds(2200);
                _reactionFeedbackTimer.Start();
                return;
            }

            if (_activeLarkCtx == null || string.IsNullOrEmpty(_activeLarkCtx.LastMessageId)
                || !_activeLarkCtx.LastMessageId.StartsWith("om_", StringComparison.Ordinal))
            {
                _isShowingReactionFeedback = true;
                _overlay.ShowReactionFeedback("failed", rx.DisplayGlyph, "未能定位消息 ID，请确认 lark-cli 已登录", snap, ShouldUseDarkOverlay(snap));
                _reactionFeedbackTimer.Interval = TimeSpan.FromMilliseconds(2500);
                _reactionFeedbackTimer.Start();
                return;
            }

            string msgId = _activeLarkCtx.LastMessageId;
            string evId = _pendingEventId;
            ClearManualTriggerState();
            _impressionGate.Dismiss(_activeImpressionKey);
            _quietTracker.Reset(_activeChatKey);
            if (snap != null) _dismissedFingerprints.Add(snap.ContentFingerprint);
            CancelPendingPrediction();
            ClearPendingEvent();

            _isShowingReactionFeedback = true;
            _overlay.ShowReactionFeedback("sending", rx.DisplayGlyph, "正在表态 " + rx.Label + "…", snap, ShouldUseDarkOverlay(snap));
            _hook.IsOverlayVisible = true;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;

            Task.Run(async () =>
            {
                try
                {
                    string rid = await _larkCli.AddReactionAsync(_cfg, msgId, rx.EmojiType, CancellationToken.None);
                    PostUi(() =>
                    {
                        _lastAppliedReactionMsgId = msgId;
                        _lastAppliedReactionId = rid;
                        _lastAppliedReactionGlyph = rx.DisplayGlyph;
                        _lastAppliedReactionEventId = evId;
                        if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(evId))
                        {
                            _telemetry.RecordReactionClicked(evId, rx.EmojiType);
                            RefreshEvoWindowIfOpen();
                            MaybeTriggerAutoEvolution();
                        }
                        var curSnap = _latestSnap ?? snap;
                        _isShowingReactionFeedback = true;
                        _overlay.ShowReactionFeedback("applied", rx.DisplayGlyph, "已表态 " + rx.Label, curSnap, ShouldUseDarkOverlay(curSnap));
                        _reactionFeedbackTimer.Stop();
                        _reactionFeedbackTimer.Interval = TimeSpan.FromMilliseconds(3200);
                        _reactionFeedbackTimer.Start();
                        AppLog.Info("Applied reaction emoji=" + rx.EmojiType + " rid=" + rid);
                    });
                }
                catch (Exception ex)
                {
                    AppLog.Error("AddReaction failed: " + ex.Message);
                    PostUi(() =>
                    {
                        var curSnap = _latestSnap ?? snap;
                        string err = ex.Message.Length > 34 ? ex.Message.Substring(0, 34) + "…" : ex.Message;
                        _isShowingReactionFeedback = true;
                        _overlay.ShowReactionFeedback("failed", rx.DisplayGlyph, "表态失败：" + err, curSnap, ShouldUseDarkOverlay(curSnap));
                        _reactionFeedbackTimer.Stop();
                        _reactionFeedbackTimer.Interval = TimeSpan.FromMilliseconds(2600);
                        _reactionFeedbackTimer.Start();
                    });
                }
            });
        }

        private void UndoLastReaction()
        {
            if (string.IsNullOrEmpty(_lastAppliedReactionMsgId) || string.IsNullOrEmpty(_lastAppliedReactionId))
            {
                _isShowingReactionFeedback = false;
                _overlay.HideBar();
                return;
            }
            _reactionFeedbackTimer.Stop();
            string msgId = _lastAppliedReactionMsgId;
            string rid = _lastAppliedReactionId;
            string glyph = _lastAppliedReactionGlyph;
            string evId = _lastAppliedReactionEventId;
            ClearReactionFeedbackState();

            var snap = _latestSnap;
            _overlay.ShowReactionFeedback("sending", glyph, "正在撤销…", snap, ShouldUseDarkOverlay(snap));

            Task.Run(async () =>
            {
                try
                {
                    await _larkCli.DeleteReactionAsync(_cfg, msgId, rid, CancellationToken.None);
                    PostUi(() =>
                    {
                        if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(evId))
                        {
                            _telemetry.RecordReactionUndone(evId);
                            RefreshEvoWindowIfOpen();
                        }
                        _isShowingReactionFeedback = false;
                        _overlay.HideBar();
                        _hook.IsOverlayVisible = false;
                        AppLog.Info("Undid reaction rid=" + rid);
                    });
                }
                catch (Exception ex)
                {
                    AppLog.Error("UndoReaction failed: " + ex.Message);
                    PostUi(() =>
                    {
                        var curSnap = _latestSnap ?? snap;
                        _overlay.ShowReactionFeedback("failed", glyph, "撤销失败", curSnap, ShouldUseDarkOverlay(curSnap));
                        _reactionFeedbackTimer.Interval = TimeSpan.FromMilliseconds(2000);
                        _reactionFeedbackTimer.Start();
                    });
                }
            });
        }

        private void ClearReactionFeedbackState()
        {
            _lastAppliedReactionMsgId = "";
            _lastAppliedReactionId = "";
            _lastAppliedReactionGlyph = "";
            _lastAppliedReactionEventId = "";
        }

        private void HandleFeishuTypingKey()
        {
            if (!_lastFrontmost || !_cfg.Enabled || _cfg.MockMode) return;

            // User is actively typing -> cancel current continuation and restart pause timer
            ClearManualTriggerState();
            _lastTypingKeyUtc = DateTime.UtcNow;
            CancelTypingContinuation();
            if (_hook.IsContinuationVisible)
            {
                _overlay.HideBar();
                _hook.IsOverlayVisible = false;
            }

            if (_cfg.TypingContinuationEnabled && _typingPauseTimer != null)
            {
                _continuationPendingAfterPause = true;
                _typingPauseTimer.Stop();
                _typingPauseTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(200, Math.Min(1500, _cfg.TypingPauseMs)));
                _typingPauseTimer.Start();
                _clickWake.Set();
            }
        }

        private void TriggerTypingContinuation()
        {
            if (!_lastFrontmost || !_cfg.Enabled || !_cfg.TypingContinuationEnabled || _cfg.MockMode) return;
            if (_autoSendText != null || _isShowingReactionFeedback) return;

            // If UIA hasn't finished reading after the user's latest keystroke yet, wait for the imminent fresh snapshot!
            if (_lastSnapshotAtUtc < _lastTypingKeyUtc && (DateTime.UtcNow - _lastTypingKeyUtc).TotalMilliseconds < 1500)
            {
                _continuationPendingAfterPause = true;
                _clickWake.Set();
                return;
            }

            var snap = _latestSnap;
            if (snap == null || string.IsNullOrEmpty(snap.ChatName) || !_cfg.IsChatAllowed(snap.ChatName))
            {
                _continuationPendingAfterPause = false;
                return;
            }
            bool recentKey = (DateTime.UtcNow - _lastTypingKeyUtc).TotalSeconds <= 6.0;
            if (!snap.HasInputBox && !recentKey)
            {
                _continuationPendingAfterPause = false;
                return;
            }

            string draft = (snap.DraftText ?? "").TrimEnd('\r', '\n');
            if (draft.Trim().Length < 2 || draft.Length > 120)
            {
                _continuationPendingAfterPause = false;
                return;
            }
            if (string.Equals(draft, _activeContinuationDraft, StringComparison.Ordinal)
                && string.Equals(snap.ChatName, _activeContinuationChat, StringComparison.Ordinal))
            {
                _continuationPendingAfterPause = false;
                return;
            }

            string apiKey = SecureKeyStore.LoadKey(_cfg.ProviderId);
            bool keyOptional = string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);
            if (!keyOptional && string.IsNullOrWhiteSpace(apiKey))
            {
                _continuationPendingAfterPause = false;
                return;
            }

            _continuationPendingAfterPause = false;
            CancelPendingPrediction();
            CancelTypingContinuation();
            int cGen = ++_continuationGeneration;
            _continuationCts = new CancellationTokenSource();
            var ct = _continuationCts.Token;
            var lctx = _activeLarkCtx;
            AppLog.Info("Continuation trigger draftLen=" + draft.Length + " focused=" + snap.IsInputFocused);

            Task.Run(async () =>
            {
                try
                {
                    var res = await _llm.PredictContinuationAsync(_cfg, apiKey, snap, lctx, draft, ct);
                    if (ct.IsCancellationRequested) return;
                    if (string.IsNullOrWhiteSpace(res.Continuation))
                    {
                        AppLog.Info("Continuation empty ms=" + res.ElapsedMs);
                        return;
                    }

                    PostUi(() =>
                    {
                        if (cGen != _continuationGeneration || !_lastFrontmost) return;
                        var cur = _latestSnap;
                        if (cur == null || !string.Equals(cur.ChatName, snap.ChatName, StringComparison.Ordinal)) return;
                        string curDraft = (cur.DraftText ?? "").TrimEnd('\r', '\n');
                        if (!string.Equals(curDraft, draft, StringComparison.Ordinal)) return;

                        _activeContinuationSuffix = res.Continuation;
                        _activeContinuationDraft = draft;
                        _activeContinuationChat = cur.ChatName;
                        _overlay.ShowContinuation(res.Continuation, cur, ShouldUseDarkOverlay(cur));
                        _hook.IsOverlayVisible = true;
                        _hook.IsContinuationVisible = true;
                        _hook.SuggestionCount = 0;
                        AppLog.Info(string.Format("Continuation OK model={0} ms={1} len={2}", res.ModelUsed, res.ElapsedMs, res.Continuation.Length));
                    });
                }
                catch (Exception ex)
                {
                    if (PredictionFlowGuard.IsCallerCancellation(ex, ct.IsCancellationRequested)) return;
                    string errMsg = (ex is OperationCanceledException) ? "续写请求超时（8秒）" : ex.Message;
                    AppLog.Info("Continuation skipped: " + errMsg);
                }
            });
        }

        private void AcceptContinuation()
        {
            if (_pendingPaste != null || _latestSnap == null) return;
            if (string.IsNullOrWhiteSpace(_activeContinuationSuffix)) return;

            BeginPaste(new PasteRequest
            {
                IsContinuation = true,
                Text = _activeContinuationSuffix,
                Chat = _activeContinuationChat,
                Draft = _activeContinuationDraft ?? "",
                WindowHwnd = _latestSnap.WindowHwnd
            });
        }

        private void CompleteContinuation(PasteRequest req)
        {
            string expectedNextDraft = req.Draft + req.Text;
            CancelTypingContinuation();
            _lastObservedDraft = expectedNextDraft;
            _activeContinuationDraft = expectedNextDraft;
            _continuationPendingAfterPause = false;
            _overlay.HideBar();
            _hook.IsOverlayVisible = false;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;
            AppLog.Info("Accepted Tab continuation len=" + req.Text.Length);
        }

        private void CancelTypingContinuation()
        {
            _continuationGeneration++;
            if (_typingPauseTimer != null) _typingPauseTimer.Stop();
            if (_continuationCts != null)
            {
                var cts = _continuationCts;
                _continuationCts = null;
                try { cts.Cancel(); } catch { }
            }
            _activeContinuationSuffix = "";
            _hook.IsContinuationVisible = false;
        }

        private void ClearManualTriggerState()
        {
            _manualTriggerActive = false;
            _manualTriggerFingerprint = "";
            _manualTriggerDraft = "";
        }

        private void AdoptSuggestion(int idx, bool shiftHeld)
        {
            if (_pendingPaste != null || _latestSnap == null) return;
            if (idx < 0 || idx >= _currentSuggestions.Count) return;

            BeginPaste(new PasteRequest
            {
                Text = _currentSuggestions[idx].Text,
                Chat = _currentSuggestionsChat,
                WindowHwnd = _latestSnap.WindowHwnd,
                SuggestionIndex = idx,
                WillAutoSend = AutoSendGuard.ShouldSend(_cfg.AdoptAction, shiftHeld),
                EventId = _pendingEventId,
                Fingerprint = _latestSnap.ContentFingerprint,
                ImpressionKey = _activeImpressionKey,
                ConversationKey = _activeConversationKey,
                ChatKey = _activeChatKey,
                Policy = _activeEffPolicy
            });
        }

        private sealed class PasteRequest
        {
            public bool IsContinuation;
            public string Text;
            public string Chat;
            public string Draft; // Continuation only: the draft it was generated from
            public IntPtr WindowHwnd;
            public int SuggestionIndex;
            public bool WillAutoSend;
            public string EventId;
            public string Fingerprint;
            public string ImpressionKey;
            public string ConversationKey;
            public string ChatKey;
            public EffectiveChatPolicy Policy;
            public ClipboardBackup Backup;
            public DateTime BackupDeadlineUtc;
            public bool CheckRequested;
            public DateTime DeadlineUtc;
        }

        private void BeginPaste(PasteRequest req)
        {
            _pendingPaste = req;
            req.Backup = ClipboardPaster.BeginBackup();
            req.BackupDeadlineUtc = DateTime.UtcNow.AddMilliseconds(ClipboardPaster.BackupTimeoutMs);
            req.DeadlineUtc = DateTime.UtcNow.AddSeconds(PasteModifierTimeoutSeconds);
            if (_pendingPasteTimer == null)
            {
                _pendingPasteTimer = new DispatcherTimer(DispatcherPriority.Send, _ui) { Interval = TimeSpan.FromMilliseconds(10) };
                _pendingPasteTimer.Tick += (s, e) => AdvancePendingPaste();
            }
            _pendingPasteTimer.Start();
            AdvancePendingPaste();
        }

        private void AdvancePendingPaste()
        {
            var req = _pendingPaste;
            if (req == null)
            {
                _pendingPasteTimer.Stop();
                return;
            }
            if (DateTime.UtcNow > req.DeadlineUtc)
            {
                CancelPendingPaste(req.CheckRequested ? "check_timeout" : "modifier_held");
                return;
            }

            // Alt from Alt+1/2/3 is usually still held; Ctrl+V only works once it is released.
            if (req.CheckRequested || ClipboardPaster.IsPasteModifierDown()) return;
            // A slow backup must finish before the chat is checked, not between the check and the paste.
            if (!req.Backup.IsReady && DateTime.UtcNow < req.BackupDeadlineUtc) return;
            req.CheckRequested = true;
            req.DeadlineUtc = DateTime.UtcNow.AddSeconds(PasteCheckTimeoutSeconds);
            Interlocked.Exchange(ref _pasteReadRequest, req);
            _pasteWake.Set();
        }

        // _latestSnap can lag behind a chat switch by several hundred ms, so the target is decided on a fresh read.
        private void HandlePasteCheck(PasteRequest req, FeishuChatSnapshot fresh)
        {
            if (!ReferenceEquals(_pendingPaste, req)) return;
            var decision = PasteTargetGuard.Decide(
                req.Chat, fresh != null ? fresh.ChatName : "",
                req.Draft, fresh != null ? fresh.DraftText : "");
            if (decision == PasteTargetDecision.Paste)
            {
                IssuePaste(req, fresh);
                return;
            }
            CancelPendingPaste(decision.ToString());
            if (decision != PasteTargetDecision.Unreadable) HandleSnapshot(fresh);
        }

        private void CancelPendingPaste(string reason)
        {
            if (_pendingPasteTimer != null) _pendingPasteTimer.Stop();
            if (_pendingPaste == null) return;
            if (_pendingPaste.Backup != null) ClipboardPaster.Release(_pendingPaste.Backup);
            _pendingPaste = null;
            AppLog.Info("Paste cancelled: " + reason);
        }

        private void IssuePaste(PasteRequest req, FeishuChatSnapshot snap)
        {
            // Safety redline: Tab continuation ONLY pastes suffix at current caret; NEVER clicks mid-box and NEVER auto-sends!
            var backup = req.Backup;
            req.Backup = null;
            ClipboardPaster.PasteIntoFeishu(req.Text, backup, snap, _ui,
                () => ReferenceEquals(_pendingPaste, req),
                issued =>
                {
                    if (!issued)
                    {
                        if (ReferenceEquals(_pendingPaste, req)) CancelPendingPaste("not_issued");
                        return;
                    }
                    _pendingPaste = null;
                    if (req.IsContinuation) CompleteContinuation(req);
                    else CompleteAdoption(req, snap);
                },
                req.IsContinuation);
        }

        // Runs only after Ctrl+V was really issued, so a failed paste keeps the pills and is never counted as adopted.
        private void CompleteAdoption(PasteRequest req, FeishuChatSnapshot snap)
        {
            _quietTracker.Record(ChatQuietTracker.Interaction.Adopted, req.ImpressionKey, req.ConversationKey, req.ChatKey, req.Policy);
            if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(req.EventId))
            {
                _telemetry.RecordClicked(req.EventId, req.SuggestionIndex, req.Text);
                _lastNonEmptyDraft = req.Text;
                _lastNonEmptyDraftChat = snap.ChatName;
                if (!req.WillAutoSend)
                {
                    _draftTracker.BeginTracking(req.EventId, _lastNonEmptyDraftChat, req.Text);
                }
                else
                {
                    _draftTracker.Reset();
                }
            }

            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            ClearManualTriggerState();
            CancelPendingPrediction();
            CancelTypingContinuation();
            _dismissedFingerprints.Add(req.Fingerprint);
            _suspendedFingerprint = null;
            _overlay.HideBar();
            _hook.IsOverlayVisible = false;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;

            AppLog.Info("Adopted suggestion idx=" + req.SuggestionIndex + " len=" + req.Text.Length);

            if (req.WillAutoSend)
            {
                _autoSendText = req.Text;
                _autoSendChat = snap.ChatName ?? "";
                _autoSendHwnd = snap.WindowHwnd;
                _autoSendDeadlineUtc = DateTime.UtcNow.AddMilliseconds(1500);
                _clickWake.Set();
            }
        }

        private void ClearPendingAutoSend()
        {
            _autoSendText = null;
            _autoSendChat = "";
            _autoSendHwnd = IntPtr.Zero;
            _autoSendDeadlineUtc = DateTime.MinValue;
        }

        private void TryCompletePendingAutoSend(FeishuChatSnapshot snap)
        {
            if (_autoSendText == null) return;
            if (snap == null)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: no_snapshot");
                return;
            }
            if (DateTime.UtcNow > _autoSendDeadlineUtc)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: timeout");
                return;
            }
            if (!string.Equals(snap.ChatName, _autoSendChat, StringComparison.Ordinal))
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: chat_changed");
                return;
            }
            if (snap.WindowHwnd != _autoSendHwnd)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: window_changed");
                return;
            }

            AutoSendDecision decision = AutoSendGuard.Decide(snap.DraftText, _autoSendText);
            if (decision == AutoSendDecision.Send)
            {
                ClearPendingAutoSend();
                if (ClipboardPaster.SendEnterIfForeground(snap.WindowHwnd))
                {
                    AppLog.Info("Auto-send Enter posted");
                }
                else
                {
                    AppLog.Info("Auto-send skipped: not_foreground");
                }
            }
            else if (decision == AutoSendDecision.Abort)
            {
                ClearPendingAutoSend();
                AppLog.Info("Auto-send skipped: draft_mismatch");
            }
            else
            {
                _clickWake.Set();
            }
        }

        private void DismissCurrent()
        {
            CancelPendingPaste("dismissed");
            _suspendedFingerprint = null;
            ClearPendingAutoSend();
            ClearManualTriggerState();
            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            _isShowingReactionFeedback = false;
            if (_reactionFeedbackTimer != null) _reactionFeedbackTimer.Stop();
            ClearReactionFeedbackState();

            if (!_hook.IsContinuationVisible)
            {
                _impressionGate.Dismiss(_activeImpressionKey);
                _quietTracker.Record(ChatQuietTracker.Interaction.Dismissed, _activeImpressionKey, _activeConversationKey, _activeChatKey, _activeEffPolicy);
                if (_cfg.EvolutionEnabled && !string.IsNullOrEmpty(_pendingEventId))
                {
                    _telemetry.RecordDismissed(_pendingEventId);
                }
            }

            CancelPendingPrediction();
            CancelTypingContinuation();
            if (_latestSnap != null) _dismissedFingerprints.Add(_latestSnap.ContentFingerprint);
            _overlay.HideBar();
            _hook.IsOverlayVisible = false;
            _hook.IsContinuationVisible = false;
            _hook.SuggestionCount = 0;
        }

        private bool HasPendingPredictionTasks()
        {
            return _trackAInFlight || _trackBInFlight;
        }

        private void CancelPendingPrediction()
        {
            _cache.RemoveIfUnfinished(_activeCacheKey, _trackAInFlight, _trackBInFlight);
            _generation++;
            _trackAInFlight = false;
            _trackBInFlight = false;
            if (_textCts != null)
            {
                var cts = _textCts;
                _textCts = null;
                try { cts.Cancel(); } catch { }
            }
            if (_reactionCts != null)
            {
                var cts = _reactionCts;
                _reactionCts = null;
                try { cts.Cancel(); } catch { }
            }
            if (_ctxCts != null)
            {
                var cts = _ctxCts;
                _ctxCts = null;
                try { cts.Cancel(); } catch { }
            }
        }

        private void MaybeTriggerAutoEvolution()
        {
            if (!_cfg.EvolutionEnabled || _cfg.MockMode || _isEvolutionRunning) return;
            var sum = _telemetry.BuildSummary(_policy.Version, _cfg.EvolutionMinInScopePerVersion, _cfg.EvolutionMinImpressionsPerVersion);
            var curRow = sum.VersionScoreboard.FirstOrDefault(r => r.Version == _policy.Version);
            DateTime effectiveSince;
            if (!DateTime.TryParse(_policy.UpdatedAtUtc, out effectiveSince))
                effectiveSince = DateTime.UtcNow;
            effectiveSince = effectiveSince.ToUniversalTime();
            DateTime? lastAuto = _telemetry.LastEvolutionUnix > 0
                ? (DateTime?)DateTimeOffset.FromUnixTimeSeconds(_telemetry.LastEvolutionUnix).UtcDateTime
                : null;
            bool hasPending = CountPendingProposals() > 0;

            if (EvolutionGate.CanAutoRun(curRow, effectiveSince, hasPending, lastAuto))
            {
                AppLog.Info(string.Format("Auto-triggering strategy evolution v={0} inScope={1} impressions={2}",
                    _policy.Version, curRow != null ? curRow.InScope : 0, curRow != null ? curRow.Impressions : 0));
                TriggerEvolutionDiagnosis(false);
            }
        }

        private void TriggerEvolutionDiagnosis(bool manual)
        {
            if (_isEvolutionRunning) return;
            string expertModel = _cfg.EffectiveEvolutionModel();
            string expertBase = _cfg.EffectiveEvolutionBaseUrl();
            string expertKey = SecureKeyStore.LoadKey(_cfg.EffectiveEvolutionSecretSlot());
            bool keyOptional = string.Equals(_cfg.EffectiveEvolutionProviderId(), "custom", StringComparison.OrdinalIgnoreCase);

            if (string.IsNullOrWhiteSpace(expertModel) || string.IsNullOrWhiteSpace(expertBase))
            {
                _lastEvolutionError = "尚未配置策略体检模型，请先在设置的高级区中配置。";
                RefreshEvoWindowIfOpen();
                if (manual) OpenSetupWindow();
                return;
            }
            if (!keyOptional && string.IsNullOrWhiteSpace(expertKey))
            {
                _lastEvolutionError = "策略体检模型缺少 API Key，请在设置中补齐。";
                RefreshEvoWindowIfOpen();
                if (manual) OpenSetupWindow();
                return;
            }

            _telemetry.FinalizeExpiredPending(300);
            var sum = _telemetry.BuildSummary(_policy.Version, _cfg.EvolutionMinInScopePerVersion, _cfg.EvolutionMinImpressionsPerVersion);
            var policySnap = _policy.Clone();

            _isEvolutionRunning = true;
            _lastEvolutionError = "";
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();

            Task.Run(async () =>
            {
                try
                {
                    using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(105)))
                    {
                        var record = await _llm.DiagnoseStrategyAsync(_cfg, policySnap, sum, expertKey, cts.Token);
                        EvolutionRunStore.Prepend(record);
                        _telemetry.MarkEvolutionCompleted();
                        AppLog.Info(string.Format("Evolution run #{0} done model={1} ms={2} status={3}",
                            record.RunId, record.ExpertModel, record.ElapsedMs, record.Status));

                        var op = _ui.BeginInvoke(new Action(() =>
                        {
                            _isEvolutionRunning = false;
                            _lastEvolutionError = "";
                            _cachedPendingProposals = CountPendingProposals();
                            RefreshEvoWindowIfOpen();
                            RebuildTrayMenu();
                            RefreshBadge();
                            if (record.Status == "pending")
                            {
                                _tray.ShowBalloonTip(4000, "LarkPredict 策略体检完成",
                                    "生成了新的调优提案，点击托盘「策略进化中心」查看并决定是否批准。", ToolTipIcon.Info);
                            }
                        }));
                        if (op == null) return;
                    }
                }
                catch (Exception ex)
                {
                    AppLog.Error("Evolution diagnosis failed: " + ex.Message);
                    var op = _ui.BeginInvoke(new Action(() =>
                    {
                        _isEvolutionRunning = false;
                        _lastEvolutionError = ex.Message;
                        RefreshEvoWindowIfOpen();
                        RebuildTrayMenu();
                    }));
                    if (op == null) return;
                }
            });
        }

        private void ApproveProposal(EvolutionRunRecord run)
        {
            if (run == null || run.Proposal == null || run.Proposal.Patch == null) return;
            var review = StrategyProposalValidator.Validate(run.Proposal, _policy, true);
            if (!review.Valid)
            {
                System.Windows.MessageBox.Show(
                    "该提案未通过确定性校验，已阻止热更新：\n\n• " + string.Join("\n• ", review.Errors),
                    "无法批准提案",
                    MessageBoxButton.OK,
                    MessageBoxImage.Warning);
                return;
            }
            string rationale = !string.IsNullOrWhiteSpace(review.Rationale) ? review.Rationale : run.Proposal.Rationale;
            _policy = PolicyStore.ApplyPatch(_policy, run.Proposal.Patch, rationale);
            EvolutionRunStore.UpdateStatus(run.RunId, "approved", _policy.Version);
            _cachedPendingProposals = CountPendingProposals();
            _cache.Clear();
            _lastTriggeredFingerprint = "";
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();
            RefreshBadge();
            System.Windows.MessageBox.Show("已热更新至策略 v" + _policy.Version + "，下一次飞书切群立即生效。", "策略已生效",
                MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private void RejectProposal(EvolutionRunRecord run)
        {
            if (run == null) return;
            EvolutionRunStore.UpdateStatus(run.RunId, "rejected", null);
            _cachedPendingProposals = CountPendingProposals();
            RefreshEvoWindowIfOpen();
            RebuildTrayMenu();
            RefreshBadge();
        }

        private void RollbackPolicy()
        {
            string msg;
            var prev = PolicyStore.Rollback(_policy, out msg);
            if (prev != null)
            {
                _policy = prev;
                _cache.Clear();
                _lastTriggeredFingerprint = "";
                RefreshEvoWindowIfOpen();
                RebuildTrayMenu();
            }
            System.Windows.MessageBox.Show(msg, "策略回滚", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private string BuildDiagnosticsText()
        {
            return DiagnosticsBuilder.BuildSanitizedReport(_cfg, _policy, _latestSnap, 25);
        }

        private void CopyDiagnosticsFromTray()
        {
            try
            {
                string report = BuildDiagnosticsText();
                System.Windows.Clipboard.SetText(report);
                _tray.ShowBalloonTip(3500, "已复制脱敏诊断信息",
                    "不含任何聊天内容和 API Key，直接粘贴到飞书发送即可帮助定位问题。", ToolTipIcon.Info);
            }
            catch (Exception ex)
            {
                AppLog.Error("CopyDiagnostics failed: " + ex.Message);
            }
        }

        private void OpenOnboardingWindow()
        {
            if (_onboardingWin != null && _onboardingWin.IsVisible)
            {
                if (_onboardingWin.WindowState == WindowState.Minimized)
                    _onboardingWin.WindowState = WindowState.Normal;
                _onboardingWin.Activate();
                return;
            }
            _isOnboardingOpen = true;
            _onboardingWin = new OnboardingWindow(
                _cfg,
                _llm,
                _larkCli,
                () =>
                {
                    if (!string.IsNullOrWhiteSpace(_backgroundFeishuChatName))
                        return _backgroundFeishuChatName;
                    return !string.IsNullOrWhiteSpace(_lastChatName) ? _lastChatName : "";
                },
                (updated, hadFeishu) =>
                {
                    _cfg = updated;
                    _cache.Clear();
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    RebuildTrayMenu();
                    RefreshEvoWindowIfOpen();
                    AppLog.Info("Onboarding completed provider=" + _cfg.ProviderId + " model=" + _cfg.Model + " whitelistOnly=" + _cfg.WhitelistOnly + " allowed=" + (_cfg.AllowedChats != null ? _cfg.AllowedChats.Count : 0) + " mock=" + _cfg.MockMode);

                    if (_backgroundFeishuHwnd != IntPtr.Zero)
                    {
                        try
                        {
                            ShowWindow(_backgroundFeishuHwnd, 9); // SW_RESTORE if minimized
                            SetForegroundWindow(_backgroundFeishuHwnd);
                        }
                        catch { }
                        _clickWake.Set();
                    }
                    else if (!hadFeishu)
                    {
                        _tray.ShowBalloonTip(4500, "LarkPredict 已就绪",
                            "现在打开飞书即可体验（默认随时可按 Ctrl+Alt+P 手动唤出）。", ToolTipIcon.Info);
                    }
                });
            _onboardingWin.Closed += (s, e) =>
            {
                _isOnboardingOpen = false;
                _onboardingWin = null;
            };
            _onboardingWin.Show();
            _onboardingWin.Activate();
        }

        private void ResetAllDataAndExit()
        {
            try
            {
                if (_onboardingWin != null) { try { _onboardingWin.Close(); } catch { } }
                if (_setupWin != null) { try { _setupWin.Close(); } catch { } }
                if (_evoWin != null) { try { _evoWin.Close(); } catch { } }
                Dispose();
                AppPaths.ResetAllLocalData();
                System.Windows.MessageBox.Show(
                    "已清空本机全部 LarkPredict 配置、密钥与记录，并关闭开机自启。\n\n直接删除 LarkPredict.exe 即可完成彻底卸载。",
                    "清理完成",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
            }
            finally
            {
                System.Windows.Application.Current.Shutdown();
            }
        }

        private void OpenSetupWindow()
        {
            if (_setupWin != null && _setupWin.IsVisible)
            {
                if (_setupWin.WindowState == WindowState.Minimized)
                    _setupWin.WindowState = WindowState.Normal;
                _setupWin.Activate();
                return;
            }
            bool wasFirstRun = !_cfg.OnboardingCompleted;
            _setupWin = new SetupWindow(
                _cfg,
                _llm,
                _larkCli,
                () => _lastChatName,
                BuildDiagnosticsText,
                updated =>
                {
                    _cfg = updated;
                    _cache.Clear();
                    _lastTriggeredFingerprint = "";
                    _dismissedFingerprints.Clear();
                    RebuildTrayMenu();
                    RefreshEvoWindowIfOpen();
                    RefreshBadge();
                    if (!_cfg.IsEmojiReactionsActive && _dualTrack != null)
                    {
                        _dualTrack.ReactionStatus = ReactionTrackStatus.Disabled;
                        _dualTrack.Reactions = new List<ReactionSuggestion>();
                    }
                    if (_overlay.IsBarVisible && _dualTrack != null && _dualTrack.ShouldBeVisible && _latestSnap != null)
                    {
                        RenderDualTrackOverlay(_latestSnap);
                    }
                    AppLog.Info("Config updated provider=" + _cfg.ProviderId + " model=" + _cfg.Model + " larkCli=" + _cfg.LarkCliEnabled + " rx=" + _cfg.IsEmojiReactionsActive + " expert=" + _cfg.EffectiveEvolutionModel() + " theme=" + _cfg.OverlayThemeMode);
                    if (wasFirstRun && _cfg.WhitelistOnly && (_cfg.AllowedChats == null || _cfg.AllowedChats.Count == 0))
                    {
                        _tray.ShowBalloonTip(5000, "LarkPredict 已就绪",
                            "切到飞书聊天窗，点右上角「＋ 加白名单」即可开始体验（或随时按 Ctrl+Alt+P 手动触发）。", ToolTipIcon.Info);
                    }
                },
                OpenEvolutionCenter,
                ResetAllDataAndExit);
            _setupWin.Closed += (s, e) => _setupWin = null;
            _setupWin.Show();
            _setupWin.Activate();
        }

        private void OpenEvolutionCenter()
        {
            if (_evoWin != null && _evoWin.IsVisible)
            {
                if (_evoWin.WindowState == WindowState.Minimized)
                    _evoWin.WindowState = WindowState.Normal;
                _evoWin.RefreshView();
                _evoWin.Activate();
                return;
            }
            _evoWin = new EvolutionCenterWindow(
                () => _cfg,
                () => _policy,
                () => _telemetry.BuildSummary(_policy.Version, _cfg.EvolutionMinInScopePerVersion, _cfg.EvolutionMinImpressionsPerVersion),
                () => EvolutionRunStore.Load(),
                () => _isEvolutionRunning,
                () => _lastEvolutionError,
                () => TriggerEvolutionDiagnosis(true),
                ApproveProposal,
                RejectProposal,
                RollbackPolicy,
                OpenSetupWindow,
                () =>
                {
                    _telemetry.ClearAll();
                    RefreshEvoWindowIfOpen();
                    RebuildTrayMenu();
                });
            _evoWin.Closed += (s, e) => _evoWin = null;
            _evoWin.Show();
            _evoWin.Activate();
        }

        private void RefreshEvoWindowIfOpen()
        {
            if (_evoWin != null && _evoWin.IsVisible)
            {
                _evoWin.RefreshView();
            }
        }

        private void RebuildTrayMenu()
        {
            var menu = new ContextMenuStrip();
            bool hasKey = SecureKeyStore.HasKey(_cfg.ProviderId)
                || string.Equals(_cfg.ProviderId, "custom", StringComparison.OrdinalIgnoreCase);

            string statusText = _cfg.MockMode
                ? ("LarkPredict v" + AppMeta.Version + " · 演示模式 (0 Token)")
                : (hasKey ? ("LarkPredict v" + AppMeta.Version + " · " + _cfg.Model + " (策略 v" + _policy.Version + ")") : ("LarkPredict v" + AppMeta.Version + " · 尚未配置 API Key"));

            menu.Items.Add(new ToolStripMenuItem(statusText) { Enabled = false });

            if (_availableUpdate != null)
            {
                var updItem = new ToolStripMenuItem("✨ 有新版本 v" + _availableUpdate.Version + "（点击查看）");
                updItem.Click += (s, e) => PresentAvailableUpdate(false);
                menu.Items.Add(updItem);
            }
            menu.Items.Add(new ToolStripSeparator());

            if (!string.IsNullOrEmpty(_lastChatName))
            {
                string shortChat = _lastChatName.Length > 18 ? _lastChatName.Substring(0, 18) + "…" : _lastChatName;
                bool allowed = _cfg.IsChatAllowed(_lastChatName);
                var allowItem = new ToolStripMenuItem(allowed ? ("✓ 已允许「" + shortChat + "」（点击移出）") : ("＋ 允许「" + shortChat + "」自动预测"));
                allowItem.Click += (s, e) =>
                {
                    if (allowed)
                        _cfg.AllowedChats.RemoveAll(x => _lastChatName.IndexOf(x, StringComparison.OrdinalIgnoreCase) >= 0);
                    else
                        _cfg.AllowedChats.Add(_lastChatName);
                    ConfigStore.Save(_cfg);
                    _lastTriggeredFingerprint = "";
                    RebuildTrayMenu();
                    RefreshBadge();
                    if (!allowed) TriggerPrediction(false);
                };
                menu.Items.Add(allowItem);
            }

            var triggerItem = new ToolStripMenuItem("立即预测当前会话 (Ctrl+Alt+P)");
            triggerItem.Click += (s, e) => TriggerPrediction(true);
            menu.Items.Add(triggerItem);

            menu.Items.Add(new ToolStripSeparator());

            var pendingCount = EvolutionRunStore.Load().Count(r => r.Status == "pending" && r.Proposal != null && r.Proposal.ShouldUpdate);
            string evoLabel = pendingCount > 0
                ? string.Format("策略进化中心 (v{0} · {1}条待审批)", _policy.Version, pendingCount)
                : string.Format("策略进化中心 (v{0})...", _policy.Version);
            var evoItem = new ToolStripMenuItem(evoLabel);
            evoItem.Click += (s, e) => OpenEvolutionCenter();
            menu.Items.Add(evoItem);

            var runEvoItem = new ToolStripMenuItem(_isEvolutionRunning ? "策略专家正在体检…" : ("让 " + _cfg.EffectiveEvolutionModel() + " 立刻体检"))
            {
                Enabled = !_isEvolutionRunning
            };
            runEvoItem.Click += (s, e) => { OpenEvolutionCenter(); TriggerEvolutionDiagnosis(true); };
            menu.Items.Add(runEvoItem);

            menu.Items.Add(new ToolStripSeparator());

            var mockItem = new ToolStripMenuItem("演示模式 (Mock · 0 Token)") { Checked = _cfg.MockMode };
            mockItem.Click += (s, e) =>
            {
                _cfg.MockMode = !_cfg.MockMode;
                ConfigStore.Save(_cfg);
                _lastTriggeredFingerprint = "";
                RebuildTrayMenu();
            };
            menu.Items.Add(mockItem);

            var enableItem = new ToolStripMenuItem(_cfg.Enabled ? "暂停自动预测" : "恢复自动预测");
            enableItem.Click += (s, e) =>
            {
                _cfg.Enabled = !_cfg.Enabled;
                ConfigStore.Save(_cfg);
                if (!_cfg.Enabled) DismissCurrent();
                RebuildTrayMenu();
            };
            menu.Items.Add(enableItem);

            var autoStartItem = new ToolStripMenuItem("开机自动启动") { Checked = StartupManager.IsEnabled() };
            autoStartItem.Click += (s, e) =>
            {
                StartupManager.SetEnabled(!StartupManager.IsEnabled());
                RebuildTrayMenu();
            };
            menu.Items.Add(autoStartItem);

            var setupItem = new ToolStripMenuItem("设置与模型配置...");
            setupItem.Click += (s, e) => OpenSetupWindow();
            menu.Items.Add(setupItem);

            var onboardingItem = new ToolStripMenuItem("重新查看新手引导...");
            onboardingItem.Click += (s, e) => OpenOnboardingWindow();
            menu.Items.Add(onboardingItem);

            var diagItem = new ToolStripMenuItem("复制脱敏诊断信息（反馈排障）");
            diagItem.Click += (s, e) => CopyDiagnosticsFromTray();
            menu.Items.Add(diagItem);

            var logItem = new ToolStripMenuItem("打开运行日志");
            logItem.Click += (s, e) => { try { Process.Start("notepad.exe", AppPaths.LogPath); } catch { } };
            menu.Items.Add(logItem);

            var checkUpdateItem = new ToolStripMenuItem(_isCheckingUpdates
                ? "正在检查更新…"
                : ("检查更新 (v" + UpdateChecker.CurrentVersion + ")..."))
            {
                Enabled = !_isCheckingUpdates
            };
            checkUpdateItem.Click += (s, e) => CheckForUpdates(true);
            menu.Items.Add(checkUpdateItem);

            menu.Items.Add(new ToolStripSeparator());

            var exitItem = new ToolStripMenuItem("退出 LarkPredict");
            exitItem.Click += (s, e) =>
            {
                Dispose();
                System.Windows.Application.Current.Shutdown();
            };
            menu.Items.Add(exitItem);

            _tray.ContextMenuStrip = menu;
        }

        private void StartBackgroundUpdateChecks()
        {
            _updateInitialTimer = new DispatcherTimer(DispatcherPriority.Background, _ui)
            {
                Interval = TimeSpan.FromSeconds(15)
            };
            _updateInitialTimer.Tick += (s, e) =>
            {
                _updateInitialTimer.Stop();
                CheckForUpdates(false);
            };
            _updateInitialTimer.Start();

            _updatePeriodicTimer = new DispatcherTimer(DispatcherPriority.Background, _ui)
            {
                Interval = TimeSpan.FromHours(6)
            };
            _updatePeriodicTimer.Tick += (s, e) => CheckForUpdates(false);
            _updatePeriodicTimer.Start();
        }

        private void CheckForUpdates(bool manual)
        {
            if (_isCheckingUpdates) return;
            _isCheckingUpdates = true;
            if (manual) RebuildTrayMenu();

            var cfgSnapshot = _cfg;
            Task.Run(async () =>
            {
                var res = await UpdateChecker.FetchLatestAsync(cfgSnapshot, manual, CancellationToken.None).ConfigureAwait(false);
                PostUi(() => HandleUpdateCheckResult(res, manual));
            });
        }

        private void HandleUpdateCheckResult(UpdateCheckResult res, bool manual)
        {
            _isCheckingUpdates = false;
            if (res == null)
            {
                RebuildTrayMenu();
                return;
            }

            if (res.Kind == UpdateCheckKind.UpdateAvailable && res.Release != null)
            {
                _availableUpdate = res.Release;
                _availableUpdateIsImportant = res.IsImportant;
                _availableUpdateAllowLocal = res.AllowLocalDev;
                RebuildTrayMenu();

                if (res.ShouldShowProactively)
                {
                    _cfg.LastNotifiedUpdateVersion = res.Release.Version ?? "";
                    ConfigStore.Save(_cfg);

                    if (manual)
                    {
                        PresentAvailableUpdate(false);
                    }
                    else
                    {
                        ScheduleProactiveUpdateWhenIdle();
                    }
                }
                return;
            }

            RebuildTrayMenu();
            if (manual)
            {
                if (res.Kind == UpdateCheckKind.UpToDate || res.Kind == UpdateCheckKind.Paused)
                {
                    System.Windows.MessageBox.Show(
                        "你正在使用 LarkPredict v" + res.CurrentVersion + "，暂时不需要更新。",
                        "当前已是最新版本",
                        MessageBoxButton.OK,
                        MessageBoxImage.Information);
                }
                else
                {
                    System.Windows.MessageBox.Show(
                        string.IsNullOrWhiteSpace(res.FriendlyMessage) ? "暂时连不上网络，请稍后再试。" : res.FriendlyMessage,
                        "检查更新遇到一点问题",
                        MessageBoxButton.OK,
                        MessageBoxImage.Information);
                }
            }
        }

        private void ScheduleProactiveUpdateWhenIdle()
        {
            if (_updateDeferredTimer != null) _updateDeferredTimer.Stop();
            _deferredUpdateRetries = 0;

            if ((DateTime.UtcNow - _lastTypingKeyUtc).TotalSeconds >= 2.0 && !_isOnboardingOpen)
            {
                PresentAvailableUpdate(true);
                return;
            }

            _updateDeferredTimer = new DispatcherTimer(DispatcherPriority.Background, _ui)
            {
                Interval = TimeSpan.FromSeconds(6)
            };
            _updateDeferredTimer.Tick += (s, e) =>
            {
                _deferredUpdateRetries++;
                if (((DateTime.UtcNow - _lastTypingKeyUtc).TotalSeconds >= 2.0 && !_isOnboardingOpen) || _deferredUpdateRetries >= 10)
                {
                    _updateDeferredTimer.Stop();
                    PresentAvailableUpdate(true);
                }
            };
            _updateDeferredTimer.Start();
        }

        private void PresentAvailableUpdate(bool autoRetreatWhenIgnored)
        {
            if (_availableUpdate == null) return;
            _updateWin.PresentUpdate(
                _availableUpdate,
                UpdateChecker.CurrentVersion,
                _availableUpdateIsImportant,
                _availableUpdateAllowLocal,
                autoRetreatWhenIgnored);
        }

        public void Dispose()
        {
            _running = false;
            _clickWake.Set();
            if (_wakeEvent != null) { try { _wakeEvent.Set(); } catch { } }
            if (_reconcileTimer != null) _reconcileTimer.Stop();
            if (_typingPauseTimer != null) _typingPauseTimer.Stop();
            if (_reactionFeedbackTimer != null) _reactionFeedbackTimer.Stop();
            if (_burstDebounceTimer != null) _burstDebounceTimer.Stop();
            if (_cooldownRetryTimer != null) _cooldownRetryTimer.Stop();
            CancelPendingPaste("exit");
            if (_updateInitialTimer != null) _updateInitialTimer.Stop();
            if (_updatePeriodicTimer != null) _updatePeriodicTimer.Stop();
            if (_updateDeferredTimer != null) _updateDeferredTimer.Stop();
            CancelPendingPrediction();
            CancelTypingContinuation();
            _hook.Dispose();
            _overlay.HideBar();
            _overlay.Close();
            _badge.HideBadge();
            _badge.Close();
            _updateWin.HideImmediately();
            _updateWin.Close();
            _tray.Visible = false;
            _tray.Dispose();
        }
    }
}
