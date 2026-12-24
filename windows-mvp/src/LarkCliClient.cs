using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace LarkPredictWin
{
    public sealed class LarkCliEnvStatus
    {
        public bool Installed { get; set; }
        public string BinaryPath { get; set; }
        public bool NpmAvailable { get; set; }
        public string NpmPath { get; set; }
        public bool ConfigInitialized { get; set; }
        public bool UserLoggedIn { get; set; }
        public string UserName { get; set; }
        public string UserOpenId { get; set; }
        public string TokenStatus { get; set; }
        public string DetailMessage { get; set; }

        public bool IsReadyForUserIm
        {
            get { return Installed && UserLoggedIn; }
        }
    }

    public sealed class LarkCliLoginStartResult
    {
        public bool Ok { get; set; }
        public string VerificationUrl { get; set; }
        public string DeviceCode { get; set; }
        public string Message { get; set; }
    }

    public sealed class LarkCliMessage
    {
        public string MessageId { get; set; }
        public string ChatId { get; set; }
        public string ThreadId { get; set; }
        public string SenderId { get; set; }
        public string SenderName { get; set; }
        public string MsgType { get; set; }
        public string Text { get; set; }
        public bool IsSelf { get; set; }
        public bool IsMedia { get; set; }
        public double CreatedAtUnix { get; set; }
        public List<MessageReactionSummary> Reactions { get; set; }

        public LarkCliMessage()
        {
            Reactions = new List<MessageReactionSummary>();
        }
    }

    public sealed class LarkCliResolvedContext
    {
        public string ChatId { get; set; }
        public string ChatName { get; set; }
        public string ChatType { get; set; } // "p2p" | "group" | "thread"
        public string ThreadId { get; set; }
        public string LastMessageId { get; set; }
        public bool IsLastMessageFromSelf { get; set; }
        public bool IsOwnerMentioned { get; set; }
        public List<LarkCliMessage> Messages { get; set; }
        public List<MessageReactionSummary> LastMessageReactions { get; set; }

        public LarkCliResolvedContext()
        {
            ChatId = "";
            ChatName = "";
            ChatType = "group";
            ThreadId = "";
            LastMessageId = "";
            Messages = new List<LarkCliMessage>();
            LastMessageReactions = new List<MessageReactionSummary>();
        }
    }

    /// <summary>
    /// Optional Windows wrapper around `@larksuite/cli` (`lark-cli --as user --format json`):
    /// - Auto-detects lark-cli / npm and verifies user auth state (`auth status --json --verify`).
    /// - Provides guided terminal install (`npm install -g @larksuite/cli`), `config init --new`,
    ///   and minimal-scope IM login (`auth login --domain im --no-wait --json` + `--device-code`).
    /// - Resolves chat_id with persistent cache (`chat-id-cache.json`), active_time P2P paging,
    ///   multi-person anti-misbinding guard, message history enrichment, and 1-click emoji reactions + undo.
    /// </summary>
    public sealed class LarkCliClient
    {
        private sealed class ChatIdCacheEntry
        {
            public string ChatId { get; set; }
            public string ChatType { get; set; }
            public string CanonicalName { get; set; }
            public long UpdatedUtcTicks { get; set; }
        }

        private readonly object _cacheLock = new object();
        private Dictionary<string, ChatIdCacheEntry> _chatIdCache;
        private string _cachedBinaryPath = "";
        private string _ownerOpenId = "";
        private string _ownerName = "";

        public string OwnerOpenId { get { return _ownerOpenId; } }
        public string OwnerName { get { return _ownerName; } }

        // =========================================================================
        // 1. Discovery, Auth Status & Guided Setup Helpers
        // =========================================================================

        public static string FindBinary(string configuredPath = "")
        {
            if (!string.IsNullOrWhiteSpace(configuredPath))
            {
                string p = configuredPath.Trim().Trim('"');
                if (File.Exists(p)) return p;
            }

            var candidates = new List<string>();
            try
            {
                string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
                if (!string.IsNullOrEmpty(appData))
                {
                    candidates.Add(Path.Combine(appData, "npm", "lark-cli.cmd"));
                    candidates.Add(Path.Combine(appData, "npm", "lark-cli.exe"));
                }
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!string.IsNullOrEmpty(localAppData))
                {
                    candidates.Add(Path.Combine(localAppData, "Programs", "lark-cli", "lark-cli.exe"));
                    candidates.Add(Path.Combine(localAppData, "Volta", "bin", "lark-cli.exe"));
                    candidates.Add(Path.Combine(localAppData, "Volta", "bin", "lark-cli.cmd"));
                    candidates.Add(Path.Combine(localAppData, "pnpm", "lark-cli.cmd"));
                }
                string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                if (!string.IsNullOrEmpty(userProfile))
                {
                    candidates.Add(Path.Combine(userProfile, "scoop", "shims", "lark-cli.cmd"));
                    candidates.Add(Path.Combine(userProfile, "scoop", "shims", "lark-cli.exe"));
                }
            }
            catch { }

            foreach (var c in candidates)
            {
                if (File.Exists(c)) return c;
            }

            string fromWhere = RunWhere("lark-cli");
            if (!string.IsNullOrEmpty(fromWhere)) return fromWhere;
            return "";
        }

        public static string FindNpm()
        {
            var candidates = new List<string>();
            try
            {
                string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
                if (!string.IsNullOrEmpty(pf)) candidates.Add(Path.Combine(pf, "nodejs", "npm.cmd"));
                string pfx86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
                if (!string.IsNullOrEmpty(pfx86)) candidates.Add(Path.Combine(pfx86, "nodejs", "npm.cmd"));
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!string.IsNullOrEmpty(localAppData))
                {
                    candidates.Add(Path.Combine(localAppData, "Volta", "bin", "npm.exe"));
                    candidates.Add(Path.Combine(localAppData, "fnm_multishells", "npm.cmd"));
                }
            }
            catch { }

            foreach (var c in candidates)
            {
                if (File.Exists(c)) return c;
            }
            return RunWhere("npm");
        }

        private static string RunWhere(string exeName)
        {
            try
            {
                var psi = new ProcessStartInfo("where.exe", exeName)
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8
                };
                using (var p = Process.Start(psi))
                {
                    string output = p.StandardOutput.ReadToEnd();
                    p.WaitForExit(3000);
                    if (p.ExitCode == 0 && !string.IsNullOrWhiteSpace(output))
                    {
                        var lines = output.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries)
                            .Select(l => l.Trim())
                            .Where(l => File.Exists(l))
                            .ToList();
                        string preferred = lines.FirstOrDefault(l => l.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                            ?? lines.FirstOrDefault(l => l.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
                            ?? lines.FirstOrDefault();
                        return preferred ?? "";
                    }
                }
            }
            catch { }
            return "";
        }

        public async Task<LarkCliEnvStatus> DetectEnvironmentAsync(string configuredPath = "", CancellationToken ct = default(CancellationToken))
        {
            var status = new LarkCliEnvStatus();
            string npm = FindNpm();
            status.NpmPath = npm;
            status.NpmAvailable = !string.IsNullOrEmpty(npm);

            string bin = FindBinary(configuredPath);
            status.BinaryPath = bin;
            status.Installed = !string.IsNullOrEmpty(bin);
            if (!status.Installed)
            {
                status.DetailMessage = status.NpmAvailable
                    ? "未检测到 lark-cli（已检测到 npm，可一键安装 @larksuite/cli）"
                    : "未检测到 lark-cli 与 Node.js / npm";
                return status;
            }
            _cachedBinaryPath = bin;

            try
            {
                var res = await RunRawAsync(bin, new[] { "auth", "status", "--json", "--verify" }, 12, ct);
                ParseAuthStatusJson(res.StdOut, res.StdErr, res.ExitCode, status);
                // If --verify failed due to transient network error while local token exists, retry local-only --json
                if (!status.UserLoggedIn && status.ConfigInitialized && res.ExitCode != 0
                    && (status.DetailMessage ?? "").IndexOf("dpapi", StringComparison.OrdinalIgnoreCase) < 0)
                {
                    try
                    {
                        var resLocal = await RunRawAsync(bin, new[] { "auth", "status", "--json" }, 8, ct);
                        var localStatus = new LarkCliEnvStatus { Installed = true, BinaryPath = bin };
                        ParseAuthStatusJson(resLocal.StdOut, resLocal.StdErr, resLocal.ExitCode, localStatus);
                        if (localStatus.UserLoggedIn)
                        {
                            status.ConfigInitialized = localStatus.ConfigInitialized;
                            status.UserLoggedIn = true;
                            status.UserName = localStatus.UserName;
                            status.UserOpenId = localStatus.UserOpenId;
                            status.TokenStatus = localStatus.TokenStatus;
                            status.DetailMessage = localStatus.DetailMessage;
                        }
                    }
                    catch { }
                }
                if (status.UserLoggedIn)
                {
                    if (!string.IsNullOrEmpty(status.UserOpenId)) _ownerOpenId = status.UserOpenId;
                    if (!string.IsNullOrEmpty(status.UserName)) _ownerName = status.UserName;
                }
                AppLog.Info(string.Format("LarkCli detect installed=True configInit={0} userLoggedIn={1} tokenStatus={2} exit={3}",
                    status.ConfigInitialized, status.UserLoggedIn, status.TokenStatus ?? "", res.ExitCode));
            }
            catch (Exception ex)
            {
                status.DetailMessage = "检测登录态失败：" + ex.Message;
                AppLog.Error("LarkCli detect failed: " + ex.Message);
            }
            return status;
        }

        public static void ParseAuthStatusJson(string stdout, string stderr, int exitCode, LarkCliEnvStatus target)
        {
            if (target == null) return;
            try
            {
                string json = ExtractJsonObject(stdout);
                var root = JsonUtil.Serializer.DeserializeObject(json) as Dictionary<string, object>;
                if (root == null)
                {
                    string errText = ((stderr ?? "") + " " + (stdout ?? "")).Trim();
                    target.ConfigInitialized = errText.IndexOf("config init", StringComparison.OrdinalIgnoreCase) < 0
                        && errText.IndexOf("not configured", StringComparison.OrdinalIgnoreCase) < 0;
                    target.UserLoggedIn = false;
                    target.DetailMessage = errText.Length > 0 ? Clip(errText, 120) : "尚未登录飞书账号";
                    return;
                }

                // Detect error envelope (e.g. uninitialized config or DPAPI error)
                if (root.ContainsKey("ok") && root["ok"] is bool && !(bool)root["ok"])
                {
                    var errObj = root.ContainsKey("error") ? root["error"] as Dictionary<string, object> : null;
                    string subtype = errObj != null ? GetStr(errObj, "subtype") : "";
                    string msg = errObj != null && errObj.ContainsKey("message") ? Convert.ToString(errObj["message"]) : "";
                    string hint = errObj != null && errObj.ContainsKey("hint") ? Convert.ToString(errObj["hint"]) : "";
                    string combined = (msg + " " + hint).Trim();
                    target.ConfigInitialized = !string.Equals(subtype, "not_configured", StringComparison.OrdinalIgnoreCase)
                        && combined.IndexOf("config init", StringComparison.OrdinalIgnoreCase) < 0;
                    target.UserLoggedIn = false;
                    target.DetailMessage = combined.Length > 0 ? Clip(combined, 140) : "请先初始化并登录 lark-cli";
                    return;
                }

                target.ConfigInitialized = true;
                var data = root.ContainsKey("data") ? root["data"] as Dictionary<string, object> : root;
                if (data == null) data = root;

                var identities = data.ContainsKey("identities") ? data["identities"] as Dictionary<string, object> : null;
                var user = identities != null && identities.ContainsKey("user") ? identities["user"] as Dictionary<string, object> : null;

                if (user != null)
                {
                    string uStatus = GetStr(user, "status");
                    string tokenStatus = GetStr(user, "tokenStatus");
                    if (string.IsNullOrEmpty(tokenStatus)) tokenStatus = GetStr(user, "token_status");
                    string uName = GetStr(user, "userName");
                    if (string.IsNullOrEmpty(uName)) uName = GetStr(user, "name");
                    string openId = GetStr(user, "openId");
                    if (string.IsNullOrEmpty(openId)) openId = GetStr(user, "open_id");

                    target.UserName = uName;
                    target.UserOpenId = openId;
                    target.TokenStatus = tokenStatus;

                    bool available = user.ContainsKey("available") && user["available"] is bool && (bool)user["available"];
                    // @larksuite/cli v1.0.x reports status="ready" + available=true + tokenStatus="valid"
                    bool active = available
                        || string.Equals(uStatus, "ready", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(uStatus, "logged_in", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(uStatus, "active", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(uStatus, "valid", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(uStatus, "authenticated", StringComparison.OrdinalIgnoreCase);
                    bool tokenValid = string.IsNullOrEmpty(tokenStatus)
                        || string.Equals(tokenStatus, "valid", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(tokenStatus, "ok", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(tokenStatus, "active", StringComparison.OrdinalIgnoreCase);
                    bool userVerified = !user.ContainsKey("verified") || !(user["verified"] is bool) || (bool)user["verified"];
                    bool topVerified = !data.ContainsKey("verified") || !(data["verified"] is bool) || (bool)data["verified"];

                    target.UserLoggedIn = active && tokenValid && userVerified && topVerified;
                    if (target.UserLoggedIn)
                    {
                        target.DetailMessage = string.IsNullOrEmpty(uName)
                            ? "已登录飞书个人态（IM 增强与表情水滴可用）"
                            : ("已登录飞书：" + uName);
                    }
                    else
                    {
                        target.DetailMessage = string.IsNullOrEmpty(tokenStatus)
                            ? ("已安装 lark-cli，但飞书个人态尚未登录" + (string.IsNullOrEmpty(uStatus) ? "" : (" (" + uStatus + ")")))
                            : ("飞书登录态已失效 (" + tokenStatus + ")，需重新授权");
                    }
                    return;
                }

                // Fallback top-level identity check
                string idType = GetStr(data, "identity");
                bool isUser = string.Equals(idType, "user", StringComparison.OrdinalIgnoreCase);
                target.UserLoggedIn = isUser && exitCode == 0;
                target.DetailMessage = target.UserLoggedIn ? "已登录飞书个人态" : "已安装 lark-cli，请完成飞书个人授权";
            }
            catch (Exception ex)
            {
                target.UserLoggedIn = false;
                target.DetailMessage = "解析 lark-cli 状态失败：" + ex.Message;
            }
        }

        public static void LaunchInstallInTerminal(string npmPath = "")
        {
            string npmCmd = !string.IsNullOrWhiteSpace(npmPath) && File.Exists(npmPath)
                ? ("\"" + npmPath + "\"")
                : "npm";
            string script = string.Format(
                "title LarkPredict - 安装 lark-cli && echo 正在安装飞书官方命令行工具 @larksuite/cli ... && {0} install -g @larksuite/cli && echo. && echo [OK] 安装完成！接下来请按引导完成配置，或回到 LarkPredict 点击【重新检测】。 && echo. && pause",
                npmCmd);
            Process.Start(new ProcessStartInfo("cmd.exe", "/k " + script) { UseShellExecute = true });
        }

        public static void LaunchConfigInitInTerminal(string binaryPath)
        {
            string bin = !string.IsNullOrWhiteSpace(binaryPath) ? ("\"" + binaryPath + "\"") : "lark-cli";
            string script = string.Format(
                "title LarkPredict - 初始化 lark-cli && echo 请按终端提示打开浏览器完成飞书应用初始化 ... && {0} config init --new && echo. && echo [OK] 初始化完成！回到 LarkPredict 点击【重新检测】即可继续。 && pause",
                bin);
            Process.Start(new ProcessStartInfo("cmd.exe", "/k " + script) { UseShellExecute = true });
        }

        public static void LaunchInteractiveLoginInTerminal(string binaryPath)
        {
            string bin = !string.IsNullOrWhiteSpace(binaryPath) ? ("\"" + binaryPath + "\"") : "lark-cli";
            string script = string.Format(
                "title LarkPredict - 飞书账号授权 && echo 正在为 LarkPredict 申请飞书 IM 权限（用于读取历史上下文与表情表态）... && {0} auth login --domain im && echo. && echo [OK] 授权完成！回到 LarkPredict 点击【重新检测】即可生效。 && pause",
                bin);
            Process.Start(new ProcessStartInfo("cmd.exe", "/k " + script) { UseShellExecute = true });
        }

        public async Task<LarkCliLoginStartResult> StartDeviceLoginAsync(string binaryPath, CancellationToken ct)
        {
            var res = new LarkCliLoginStartResult();
            if (string.IsNullOrWhiteSpace(binaryPath))
            {
                res.Message = "未找到 lark-cli";
                return res;
            }
            try
            {
                var run = await RunRawAsync(binaryPath, new[] { "auth", "login", "--domain", "im", "--no-wait", "--json" }, 15, ct);
                string json = ExtractJsonObject(run.StdOut);
                var root = JsonUtil.Serializer.DeserializeObject(json) as Dictionary<string, object>;
                var data = root != null && root.ContainsKey("data") ? root["data"] as Dictionary<string, object> : root;
                if (data != null)
                {
                    string url = GetStr(data, "verification_uri_complete");
                    if (string.IsNullOrEmpty(url)) url = GetStr(data, "verificationUriComplete");
                    if (string.IsNullOrEmpty(url)) url = GetStr(data, "verification_url");
                    if (string.IsNullOrEmpty(url)) url = GetStr(data, "verification_uri");
                    if (string.IsNullOrEmpty(url)) url = GetStr(data, "verificationUri");
                    string code = GetStr(data, "device_code");
                    if (string.IsNullOrEmpty(code)) code = GetStr(data, "deviceCode");
                    if (!string.IsNullOrEmpty(url) && !string.IsNullOrEmpty(code))
                    {
                        res.Ok = true;
                        res.VerificationUrl = url;
                        res.DeviceCode = code;
                        res.Message = "已生成飞书授权链接，请在浏览器确认授权…";
                        return res;
                    }
                }
                res.Message = "未能自动生成免终端授权链接，请使用终端完成登录";
            }
            catch (Exception ex)
            {
                res.Message = "发起授权失败：" + ex.Message;
            }
            return res;
        }

        public async Task<bool> CompleteDeviceLoginAsync(string binaryPath, string deviceCode, CancellationToken ct)
        {
            if (string.IsNullOrWhiteSpace(binaryPath) || string.IsNullOrWhiteSpace(deviceCode)) return false;
            try
            {
                var run = await RunRawAsync(binaryPath, new[] { "auth", "login", "--device-code", deviceCode, "--json" }, 90, ct);
                return run.ExitCode == 0;
            }
            catch
            {
                return false;
            }
        }

        // =========================================================================
        // 2. Context Resolution, Chat Search & Reaction Operations
        // =========================================================================

        public string TryGetCachedChatType(string chatName)
        {
            if (string.IsNullOrWhiteSpace(chatName)) return "";
            var cached = GetCachedChat(chatName.Trim());
            return cached != null ? (cached.ChatType ?? "") : "";
        }

        public async Task<LarkCliResolvedContext> ResolveContextForSnapshotAsync(
            FeishuChatSnapshot snap, AppConfig cfg, int messageLimit, CancellationToken ct)
        {
            if (snap == null || string.IsNullOrWhiteSpace(snap.ChatName)) return null;
            string bin = ResolveBinary(cfg);
            if (string.IsNullOrEmpty(bin)) return null;

            string chatName = snap.ChatName.Trim();
            string chatId = "";
            string chatType = "group";

            var cached = GetCachedChat(chatName);
            if (cached != null)
            {
                chatId = cached.ChatId;
                chatType = string.IsNullOrEmpty(cached.ChatType) ? "group" : cached.ChatType;
            }
            else
            {
                var found = await ResolveChatIdAsync(bin, chatName, ct);
                if (found == null || string.IsNullOrEmpty(found.ChatId)) return null;
                chatId = found.ChatId;
                chatType = found.ChatType;
                SaveCachedChat(chatName, found);
            }

            var messages = await FetchChatMessagesAsync(bin, chatId, Math.Max(5, Math.Min(20, messageLimit)), cfg, ct);
            if (messages == null || messages.Count == 0) return null;

            var last = messages[messages.Count - 1];
            bool lastIsSelf = last.IsSelf;
            bool ownerMentioned = DetectMentioned(last.Text, cfg, _ownerName);

            return new LarkCliResolvedContext
            {
                ChatId = chatId,
                ChatName = chatName,
                ChatType = chatType,
                ThreadId = last.ThreadId ?? "",
                LastMessageId = last.MessageId ?? "",
                IsLastMessageFromSelf = lastIsSelf,
                IsOwnerMentioned = ownerMentioned,
                Messages = messages,
                LastMessageReactions = last.Reactions ?? new List<MessageReactionSummary>()
            };
        }

        public async Task<string> AddReactionAsync(AppConfig cfg, string messageId, string emojiType, CancellationToken ct)
        {
            string bin = ResolveBinary(cfg);
            if (string.IsNullOrEmpty(bin)) throw new InvalidOperationException("未检测到 lark-cli");
            string canonical = FeishuReactionCatalog.Normalize(emojiType);
            if (canonical == null) throw new InvalidOperationException("不支持的飞书表情：" + emojiType);

            string paramsJson = JsonUtil.Serializer.Serialize(new Dictionary<string, object> { { "message_id", messageId } });
            string dataJson = JsonUtil.Serializer.Serialize(new Dictionary<string, object>
            {
                { "reaction_type", new Dictionary<string, object> { { "emoji_type", canonical } } }
            });

            var obj = await RunUserJsonAsync(bin, new[]
            {
                "im", "reactions", "create",
                "--params", paramsJson,
                "--data", dataJson,
                "--as", "user",
                "--format", "json"
            }, 12, ct);

            var data = obj.ContainsKey("data") ? obj["data"] as Dictionary<string, object> : null;
            string rid = GetStr(data, "reaction_id");
            if (string.IsNullOrEmpty(rid)) throw new InvalidOperationException("飞书接口未返回 reaction_id");
            return rid;
        }

        public async Task DeleteReactionAsync(AppConfig cfg, string messageId, string reactionId, CancellationToken ct)
        {
            string bin = ResolveBinary(cfg);
            if (string.IsNullOrEmpty(bin)) throw new InvalidOperationException("未检测到 lark-cli");

            string paramsJson = JsonUtil.Serializer.Serialize(new Dictionary<string, object>
            {
                { "message_id", messageId },
                { "reaction_id", reactionId }
            });

            await RunUserJsonAsync(bin, new[]
            {
                "im", "reactions", "delete",
                "--params", paramsJson,
                "--as", "user",
                "--format", "json"
            }, 12, ct);
        }

        public async Task<List<LarkCliMessage>> FetchChatMessagesAsync(
            string bin, string chatId, int limit, AppConfig cfg, CancellationToken ct)
        {
            var obj = await RunUserJsonAsync(bin, new[]
            {
                "im", "+chat-messages-list",
                "--chat-id", chatId,
                "--order", "desc",
                "--page-size", limit.ToString(),
                "--as", "user",
                "--format", "json"
            }, 15, ct);

            var data = obj.ContainsKey("data") ? obj["data"] as Dictionary<string, object> : null;
            var rawMsgs = data != null && data.ContainsKey("messages") ? data["messages"] as object[] : null;
            var list = new List<LarkCliMessage>();
            if (rawMsgs == null) return list;

            foreach (var item in rawMsgs)
            {
                var d = item as Dictionary<string, object>;
                if (d == null) continue;
                var msg = NormalizeMessage(d, chatId, _ownerOpenId, cfg);
                if (msg != null) list.Add(msg);
            }
            list.Reverse();
            return list;
        }

        private async Task<ChatIdCacheEntry> ResolveChatIdAsync(string bin, string chatName, CancellationToken ct)
        {
            // Parallel group search + P2P active_time list: return immediately as soon as either finds a match
            // and cancel the loser instead of blocking on 2 full P2P pages after a fast group hit.
            if (LooksLikeMultiPersonGroupName(chatName))
            {
                return await SearchGroupChatAsync(bin, chatName, ct);
            }

            using (var raceCts = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                var grpTask = SearchGroupChatAsync(bin, chatName, raceCts.Token);
                var p2pTask = SearchP2PChatAsync(bin, chatName, raceCts.Token);

                var firstDone = await Task.WhenAny(grpTask, p2pTask);
                ChatIdCacheEntry firstResult = null;
                try { firstResult = await firstDone; } catch { }
                if (firstResult != null)
                {
                    try { raceCts.Cancel(); } catch { }
                    return firstResult;
                }

                var secondTask = (firstDone == grpTask) ? p2pTask : grpTask;
                ChatIdCacheEntry secondResult = null;
                try { secondResult = await secondTask; } catch { }
                if (secondResult != null)
                {
                    return secondResult;
                }
            }

            // Fallback: contact +search-user --has-chatted for single person DMs outside recent pages
            ct.ThrowIfCancellationRequested();
            return await SearchP2PByContactAsync(bin, chatName, ct);
        }

        private async Task<ChatIdCacheEntry> SearchGroupChatAsync(string bin, string query, CancellationToken ct)
        {
            try
            {
                var obj = await RunUserJsonAsync(bin, new[]
                {
                    "im", "+chat-search",
                    "--query", query,
                    "--page-size", "10",
                    "--as", "user",
                    "--format", "json"
                }, 12, ct);
                var data = obj.ContainsKey("data") ? obj["data"] as Dictionary<string, object> : null;
                var chats = data != null && data.ContainsKey("chats") ? data["chats"] as object[] : null;
                if (chats == null) return null;

                foreach (var cObj in chats)
                {
                    var c = cObj as Dictionary<string, object>;
                    string id = GetStr(c, "chat_id");
                    string name = GetStr(c, "name");
                    if (!string.IsNullOrEmpty(id) && MatchesGroupTitle(query, name))
                    {
                        return new ChatIdCacheEntry { ChatId = id, ChatType = "group", CanonicalName = name, UpdatedUtcTicks = DateTime.UtcNow.Ticks };
                    }
                }
            }
            catch { }
            return null;
        }

        private async Task<ChatIdCacheEntry> SearchP2PChatAsync(string bin, string query, CancellationToken ct)
        {
            try
            {
                string pageToken = "";
                for (int page = 0; page < 2; page++)
                {
                    var args = new List<string>
                    {
                        "im", "+chat-list",
                        "--types", "p2p",
                        "--sort", "active_time",
                        "--page-size", "100",
                        "--as", "user",
                        "--format", "json"
                    };
                    if (!string.IsNullOrEmpty(pageToken))
                    {
                        args.Add("--page-token");
                        args.Add(pageToken);
                    }
                    var obj = await RunUserJsonAsync(bin, args.ToArray(), 12, ct);
                    var data = obj.ContainsKey("data") ? obj["data"] as Dictionary<string, object> : null;
                    var chats = data != null && data.ContainsKey("chats") ? data["chats"] as object[] : null;
                    if (chats == null) break;

                    foreach (var cObj in chats)
                    {
                        var c = cObj as Dictionary<string, object>;
                        string id = GetStr(c, "chat_id");
                        string name = GetStr(c, "name");
                        if (!string.IsNullOrEmpty(id) && IsExactP2PNameMatch(query, name))
                        {
                            return new ChatIdCacheEntry { ChatId = id, ChatType = "p2p", CanonicalName = name, UpdatedUtcTicks = DateTime.UtcNow.Ticks };
                        }
                    }

                    bool hasMore = data != null && data.ContainsKey("has_more") && data["has_more"] is bool && (bool)data["has_more"];
                    pageToken = GetStr(data, "page_token");
                    if (!hasMore || string.IsNullOrEmpty(pageToken)) break;
                }
            }
            catch { }
            return null;
        }

        private async Task<ChatIdCacheEntry> SearchP2PByContactAsync(string bin, string query, CancellationToken ct)
        {
            try
            {
                string q = query.Length > 50 ? query.Substring(0, 50) : query;
                var obj = await RunUserJsonAsync(bin, new[]
                {
                    "contact", "+search-user",
                    "--query", q,
                    "--has-chatted",
                    "--page-size", "10",
                    "--as", "user",
                    "--format", "json"
                }, 12, ct);
                var data = obj.ContainsKey("data") ? obj["data"] as Dictionary<string, object> : null;
                var users = data != null && data.ContainsKey("users") ? data["users"] as object[] : null;
                if (users == null) return null;

                var chatted = new List<ChatIdCacheEntry>();
                foreach (var uObj in users)
                {
                    var u = uObj as Dictionary<string, object>;
                    string cid = GetStr(u, "p2p_chat_id");
                    if (string.IsNullOrEmpty(cid) || !cid.StartsWith("oc_", StringComparison.Ordinal)) continue;
                    string loc = GetStr(u, "localized_name");
                    if (string.IsNullOrEmpty(loc)) loc = GetStr(u, "name");
                    chatted.Add(new ChatIdCacheEntry { ChatId = cid, ChatType = "p2p", CanonicalName = loc, UpdatedUtcTicks = DateTime.UtcNow.Ticks });
                }
                if (chatted.Count == 0) return null;

                var exact = chatted.FirstOrDefault(x => !string.IsNullOrEmpty(x.CanonicalName) && IsExactP2PNameMatch(query, x.CanonicalName));
                if (exact != null) return exact;
                if (chatted.Count == 1) return chatted[0];
            }
            catch { }
            return null;
        }

        public static bool LooksLikeMultiPersonGroupName(string chatName)
        {
            string s = (chatName ?? "").Trim();
            return s.IndexOf(',') >= 0 || s.IndexOf('，') >= 0 || s.IndexOf('、') >= 0;
        }

        public static bool MatchesGroupTitle(string query, string candidate)
        {
            string q = (query ?? "").Trim().ToLowerInvariant();
            string c = (candidate ?? "").Trim().ToLowerInvariant();
            if (q.Length == 0 || c.Length == 0) return false;
            if (q == c) return true;
            string cPrefix = StripEllipsis(c);
            if (cPrefix != null && cPrefix.Length >= 12 && q.StartsWith(cPrefix, StringComparison.Ordinal)) return true;
            string qPrefix = StripEllipsis(q);
            if (qPrefix != null && qPrefix.Length >= 12 && c.StartsWith(qPrefix, StringComparison.Ordinal)) return true;
            return false;
        }

        private static string StripEllipsis(string s)
        {
            if (s.EndsWith("...", StringComparison.Ordinal)) return s.Substring(0, s.Length - 3).Trim();
            if (s.EndsWith("…", StringComparison.Ordinal)) return s.Substring(0, s.Length - 1).Trim();
            return null;
        }

        public static bool IsExactP2PNameMatch(string chatName, string candidateName)
        {
            if (LooksLikeMultiPersonGroupName(chatName)) return false;
            var a = SinglePersonNameVariants(chatName);
            var b = SinglePersonNameVariants(candidateName);
            foreach (var x in a)
            {
                foreach (var y in b)
                {
                    if (string.Equals(x, y, StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            return false;
        }

        private static List<string> SinglePersonNameVariants(string raw)
        {
            var res = new List<string>();
            string s = (raw ?? "").Trim();
            if (s.Length == 0) return res;
            res.Add(s);
            var parts = s.Split(new[] { '(', ')', '（', '）' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (var p in parts)
            {
                string t = p.Trim();
                if (t.Length >= 2 && !res.Contains(t, StringComparer.OrdinalIgnoreCase)) res.Add(t);
            }
            return res;
        }

        public static LarkCliMessage NormalizeMessage(Dictionary<string, object> raw, string fallbackChatId, string ownerOpenId, AppConfig cfg)
        {
            string msgId = GetStr(raw, "message_id");
            if (string.IsNullOrEmpty(msgId)) return null;
            if (raw.ContainsKey("deleted") && raw["deleted"] is bool && (bool)raw["deleted"]) return null;

            var sender = raw.ContainsKey("sender") ? raw["sender"] as Dictionary<string, object> : null;
            string senderId = GetStr(sender, "id");
            if (string.IsNullOrEmpty(senderId)) senderId = GetStr(sender, "open_id");
            string senderName = GetStr(sender, "name");
            string msgType = GetStr(raw, "msg_type");
            if (string.IsNullOrEmpty(msgType)) msgType = GetStr(raw, "message_type");
            if (string.IsNullOrEmpty(msgType)) msgType = "text";

            string text = "";
            if (raw.ContainsKey("content"))
            {
                if (raw["content"] is string) text = (string)raw["content"];
                else if (raw["content"] is Dictionary<string, object>)
                {
                    var cd = (Dictionary<string, object>)raw["content"];
                    text = GetStr(cd, "text");
                    if (string.IsNullOrEmpty(text)) text = JsonUtil.Serializer.Serialize(cd);
                }
            }
            text = (text ?? "").Trim();

            bool isSelf = (!string.IsNullOrEmpty(ownerOpenId) && string.Equals(senderId, ownerOpenId, StringComparison.Ordinal))
                || (cfg != null && cfg.IsSelfSender(senderName));

            string lowerType = msgType.ToLowerInvariant();
            bool isMedia = lowerType == "image" || lowerType == "file" || lowerType == "interactive"
                || lowerType == "media" || lowerType == "post" || lowerType == "sticker";

            var reactions = ParseMessageReactions(raw.ContainsKey("reactions") ? raw["reactions"] : null, ownerOpenId);

            return new LarkCliMessage
            {
                MessageId = msgId,
                ChatId = string.IsNullOrEmpty(GetStr(raw, "chat_id")) ? fallbackChatId : GetStr(raw, "chat_id"),
                ThreadId = GetStr(raw, "thread_id"),
                SenderId = senderId,
                SenderName = senderName,
                MsgType = msgType,
                Text = text.Length > 0 ? text : ("[" + msgType + "]"),
                IsSelf = isSelf,
                IsMedia = isMedia,
                CreatedAtUnix = ParseCreateTime(raw.ContainsKey("create_time") ? raw["create_time"] : null),
                Reactions = reactions
            };
        }

        public static List<MessageReactionSummary> ParseMessageReactions(object rawReactions, string ownerOpenId)
        {
            var list = new List<MessageReactionSummary>();
            var arr = rawReactions as object[];
            if (arr == null) return list;

            var byEmoji = new Dictionary<string, MessageReactionSummary>(StringComparer.OrdinalIgnoreCase);
            foreach (var itemObj in arr)
            {
                var d = itemObj as Dictionary<string, object>;
                if (d == null) continue;
                string rawEmoji = GetStr(d, "emoji_type");
                if (string.IsNullOrEmpty(rawEmoji)) rawEmoji = GetStr(d, "emoji");
                if (string.IsNullOrEmpty(rawEmoji) && d.ContainsKey("reaction_type"))
                {
                    var rt = d["reaction_type"] as Dictionary<string, object>;
                    rawEmoji = GetStr(rt, "emoji_type");
                }
                string canonical = FeishuReactionCatalog.Normalize(rawEmoji);
                if (canonical == null) continue;

                int cnt = 1;
                if (d.ContainsKey("count"))
                {
                    int parsed;
                    if (int.TryParse(Convert.ToString(d["count"]), out parsed) && parsed > 0) cnt = parsed;
                }
                bool includesSelf = false;
                if (!string.IsNullOrEmpty(ownerOpenId))
                {
                    var op = d.ContainsKey("operator") ? d["operator"] as Dictionary<string, object> : null;
                    string opId = GetStr(op, "operator_id");
                    if (string.Equals(opId, ownerOpenId, StringComparison.Ordinal)) includesSelf = true;
                    var ops = d.ContainsKey("operators") ? d["operators"] as object[] : null;
                    if (ops != null)
                    {
                        foreach (var o in ops)
                        {
                            var od = o as Dictionary<string, object>;
                            string oid = od != null ? (GetStr(od, "open_id") + "|" + GetStr(od, "operator_id") + "|" + GetStr(od, "id")) : Convert.ToString(o);
                            if (oid != null && oid.IndexOf(ownerOpenId, StringComparison.Ordinal) >= 0) includesSelf = true;
                        }
                    }
                }

                MessageReactionSummary existing;
                if (byEmoji.TryGetValue(canonical, out existing))
                {
                    existing.Count = Math.Max(existing.Count + 1, cnt);
                    existing.IncludesSelf = existing.IncludesSelf || includesSelf;
                }
                else
                {
                    var sum = new MessageReactionSummary { EmojiType = canonical, Count = cnt, IncludesSelf = includesSelf };
                    byEmoji[canonical] = sum;
                    list.Add(sum);
                }
            }
            return list;
        }

        private static bool DetectMentioned(string text, AppConfig cfg, string ownerName)
        {
            if (string.IsNullOrEmpty(text)) return false;
            if (text.IndexOf("@所有人", StringComparison.Ordinal) >= 0 || text.IndexOf("@All", StringComparison.OrdinalIgnoreCase) >= 0)
                return true;
            var names = new List<string>();
            if (cfg != null) names.AddRange(cfg.GetSelfAliases());
            if (!string.IsNullOrWhiteSpace(ownerName)) names.AddRange(SinglePersonNameVariants(ownerName));
            foreach (var n in names.Where(x => !string.IsNullOrWhiteSpace(x) && x.Length >= 2).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                if (text.IndexOf("@" + n, StringComparison.OrdinalIgnoreCase) >= 0) return true;
            }
            return false;
        }

        private static double ParseCreateTime(object raw)
        {
            if (raw == null) return 0;
            double v;
            if (double.TryParse(Convert.ToString(raw), out v))
            {
                if (v > 1e12) return v / 1000.0;
                return v;
            }
            DateTime dt;
            if (DateTime.TryParse(Convert.ToString(raw), out dt))
            {
                return (dt.ToUniversalTime() - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
            }
            return 0;
        }

        // =========================================================================
        // 3. Process Runner (Direct node.exe for npm .cmd shims -> zero UTF-8 quoting bugs)
        // =========================================================================

        private sealed class RawRunResult
        {
            public int ExitCode;
            public string StdOut;
            public string StdErr;
        }

        private string ResolveBinary(AppConfig cfg)
        {
            if (cfg != null && !string.IsNullOrWhiteSpace(cfg.LarkCliPath) && File.Exists(cfg.LarkCliPath.Trim()))
                return cfg.LarkCliPath.Trim();
            if (!string.IsNullOrEmpty(_cachedBinaryPath) && File.Exists(_cachedBinaryPath))
                return _cachedBinaryPath;
            _cachedBinaryPath = FindBinary(cfg != null ? cfg.LarkCliPath : "");
            return _cachedBinaryPath;
        }

        private async Task<Dictionary<string, object>> RunUserJsonAsync(string bin, string[] args, int timeoutSec, CancellationToken ct)
        {
            var res = await RunRawAsync(bin, args, timeoutSec, ct);
            if (res.ExitCode != 0)
            {
                throw new InvalidOperationException("lark-cli exited " + res.ExitCode + ": " + Clip(res.StdErr, 160));
            }
            string json = ExtractJsonObject(res.StdOut);
            var obj = JsonUtil.Serializer.DeserializeObject(json) as Dictionary<string, object>;
            if (obj == null) throw new InvalidOperationException("lark-cli returned invalid JSON");
            bool ok = obj.ContainsKey("ok") && obj["ok"] is bool && (bool)obj["ok"];
            string identity = GetStr(obj, "identity");
            if (!ok || !string.Equals(identity, "user", StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("lark-cli ok=" + ok + " identity=" + identity);
            }
            return obj;
        }

        private static ProcessStartInfo BuildProcessStartInfo(string binaryPath, string[] args)
        {
            string fileName = binaryPath;
            var finalArgs = new List<string>();

            // When installed via `npm -g @larksuite/cli`, prefer invoking node.exe directly on run.js
            // to guarantee full UTF-8 argument fidelity (Chinese chat names & JSON params) without cmd.exe escaping quirks.
            if (binaryPath.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || binaryPath.EndsWith(".bat", StringComparison.OrdinalIgnoreCase))
            {
                string dir = Path.GetDirectoryName(binaryPath) ?? "";
                string runJs = Path.Combine(dir, "node_modules", "@larksuite", "cli", "scripts", "run.js");
                string nodeExe = FindNodeNear(dir);
                if (File.Exists(runJs) && !string.IsNullOrEmpty(nodeExe))
                {
                    fileName = nodeExe;
                    finalArgs.Add(runJs);
                    finalArgs.AddRange(args);
                }
                else
                {
                    fileName = "cmd.exe";
                    finalArgs.Add("/d");
                    finalArgs.Add("/c");
                    finalArgs.Add(binaryPath);
                    finalArgs.AddRange(args);
                }
            }
            else
            {
                finalArgs.AddRange(args);
            }

            var psi = new ProcessStartInfo(fileName, JoinArguments(finalArgs))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };

            // Suppress update/skills banners and strip proxy env vars for direct Feishu API access
            psi.EnvironmentVariables["LARKSUITE_CLI_NO_UPDATE_NOTIFIER"] = "1";
            psi.EnvironmentVariables["LARKSUITE_CLI_NO_SKILLS_NOTIFIER"] = "1";
            foreach (var k in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy" })
            {
                if (psi.EnvironmentVariables.ContainsKey(k)) psi.EnvironmentVariables.Remove(k);
            }
            return psi;
        }

        private static string FindNodeNear(string shimDir)
        {
            if (!string.IsNullOrEmpty(shimDir))
            {
                string beside = Path.Combine(shimDir, "node.exe");
                if (File.Exists(beside)) return beside;
            }
            string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            if (!string.IsNullOrEmpty(pf))
            {
                string std = Path.Combine(pf, "nodejs", "node.exe");
                if (File.Exists(std)) return std;
            }
            return RunWhere("node");
        }

        private static string JoinArguments(List<string> args)
        {
            var sb = new StringBuilder();
            for (int i = 0; i < args.Count; i++)
            {
                if (i > 0) sb.Append(' ');
                sb.Append(QuoteWindowsArg(args[i] ?? ""));
            }
            return sb.ToString();
        }

        private static string QuoteWindowsArg(string arg)
        {
            if (arg.Length == 0) return "\"\"";
            bool needsQuotes = arg.Any(c => char.IsWhiteSpace(c) || c == '"' || c == '&' || c == '|' || c == '<' || c == '>' || c == '^');
            if (!needsQuotes) return arg;

            var sb = new StringBuilder();
            sb.Append('"');
            int backslashes = 0;
            foreach (char ch in arg)
            {
                if (ch == '\\')
                {
                    backslashes++;
                }
                else if (ch == '"')
                {
                    sb.Append('\\', backslashes * 2 + 1);
                    sb.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0) { sb.Append('\\', backslashes); backslashes = 0; }
                    sb.Append(ch);
                }
            }
            if (backslashes > 0) sb.Append('\\', backslashes * 2);
            sb.Append('"');
            return sb.ToString();
        }

        private static Task<RawRunResult> RunRawAsync(string bin, string[] args, int timeoutSec, CancellationToken ct)
        {
            return Task.Run(() =>
            {
                var psi = BuildProcessStartInfo(bin, args);
                using (var proc = new Process { StartInfo = psi })
                {
                    proc.Start();
                    var outTask = proc.StandardOutput.ReadToEndAsync();
                    var errTask = proc.StandardError.ReadToEndAsync();

                    using (ct.Register(() => { try { if (!proc.HasExited) proc.Kill(); } catch { } }))
                    {
                        bool exited = proc.WaitForExit(timeoutSec * 1000);
                        if (!exited)
                        {
                            try { proc.Kill(); } catch { }
                            throw new TimeoutException("lark-cli timed out after " + timeoutSec + "s");
                        }
                    }

                    ct.ThrowIfCancellationRequested();
                    string stdout = outTask.Wait(2000) ? outTask.Result : "";
                    string stderr = errTask.Wait(2000) ? errTask.Result : "";
                    return new RawRunResult { ExitCode = proc.ExitCode, StdOut = stdout ?? "", StdErr = stderr ?? "" };
                }
            }, ct);
        }

        // =========================================================================
        // 4. Persistent Chat-ID Cache
        // =========================================================================

        private void EnsureCacheLoadedLocked()
        {
            if (_chatIdCache != null) return;
            _chatIdCache = new Dictionary<string, ChatIdCacheEntry>(StringComparer.OrdinalIgnoreCase);
            try
            {
                if (File.Exists(AppPaths.ChatIdCachePath))
                {
                    string json = File.ReadAllText(AppPaths.ChatIdCachePath, Encoding.UTF8);
                    var loaded = JsonUtil.Serializer.Deserialize<Dictionary<string, ChatIdCacheEntry>>(json);
                    if (loaded != null)
                    {
                        foreach (var kv in loaded) _chatIdCache[kv.Key] = kv.Value;
                    }
                }
            }
            catch { }
        }

        private ChatIdCacheEntry GetCachedChat(string chatName)
        {
            lock (_cacheLock)
            {
                EnsureCacheLoadedLocked();
                ChatIdCacheEntry e;
                if (_chatIdCache.TryGetValue(chatName, out e) && !string.IsNullOrEmpty(e.ChatId))
                {
                    if ((DateTime.UtcNow - new DateTime(e.UpdatedUtcTicks, DateTimeKind.Utc)).TotalDays < 14)
                        return e;
                }
                return null;
            }
        }

        private void SaveCachedChat(string chatName, ChatIdCacheEntry entry)
        {
            lock (_cacheLock)
            {
                EnsureCacheLoadedLocked();
                _chatIdCache[chatName] = entry;
                try
                {
                    JsonUtil.AtomicWrite(AppPaths.ChatIdCachePath, JsonUtil.Pretty(JsonUtil.Serializer.Serialize(_chatIdCache)));
                }
                catch { }
            }
        }

        private static string ExtractJsonObject(string raw)
        {
            string s = (raw ?? "").Trim();
            int start = s.IndexOf('{');
            int end = s.LastIndexOf('}');
            return (start >= 0 && end > start) ? s.Substring(start, end - start + 1) : s;
        }

        private static string GetStr(Dictionary<string, object> d, string k)
        {
            if (d == null || !d.ContainsKey(k) || d[k] == null) return "";
            return d[k].ToString().Trim();
        }

        private static string Clip(string s, int max)
        {
            if (string.IsNullOrEmpty(s)) return "";
            s = s.Replace("\r", " ").Replace("\n", " ").Trim();
            return s.Length > max ? s.Substring(0, max) + "…" : s;
        }
    }
}
