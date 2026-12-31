using System;
using System.Collections.Generic;
using System.Globalization;
using System.Diagnostics;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace LarkPredictWin
{
    public sealed class PredictionResult
    {
        public List<ReplySuggestion> Suggestions { get; set; }
        public long ElapsedMs { get; set; }
        public bool UsedVisual { get; set; }
        public bool FromCache { get; set; }
    }

    public sealed class ReactionPredictionResult
    {
        public List<ReactionSuggestion> Reactions { get; set; }
        public long ElapsedMs { get; set; }
        public string ModelUsed { get; set; }

        public ReactionPredictionResult()
        {
            Reactions = new List<ReactionSuggestion>();
            ModelUsed = "";
        }
    }

    public sealed class ContinuationResult
    {
        public string Continuation { get; set; }
        public long ElapsedMs { get; set; }
        public string ModelUsed { get; set; }

        public ContinuationResult()
        {
            Continuation = "";
            ModelUsed = "";
        }
    }

    public sealed class ConnectionTestResult
    {
        public bool Ok { get; set; }
        public long ElapsedMs { get; set; }
        public string Message { get; set; }
    }

    /// <summary>
    /// Multi-provider BYOK LLM client supporting Google Gemini native API, OpenAI Chat Completions,
    /// automatic OpenAI Responses API fallback (/responses), and Strategy Expert offline diagnosis.
    /// </summary>
    public static class PromptText
    {
        private const string OmittedMark = " …（中间省略）… ";
        private static readonly DateTimeOffset UnixEpoch = new DateTimeOffset(1970, 1, 1, 0, 0, 0, TimeSpan.Zero);

        /// <summary>Keeps both ends of a long message, with more room for the end, where the question usually is.</summary>
        public static string ClipMiddle(string text, int maxChars)
        {
            string s = text ?? "";
            if (s.Length <= maxChars) return s;
            int head = maxChars * 2 / 5;
            int tailStart = s.Length - (maxChars - head);
            if (char.IsHighSurrogate(s[head - 1])) head--;
            if (char.IsLowSurrogate(s[tailStart])) tailStart++;
            return s.Substring(0, head) + OmittedMark + s.Substring(tailStart);
        }

        public static string NowLine(DateTimeOffset now)
        {
            string weekday = "日一二三四五六".Substring((int)now.DayOfWeek, 1);
            string sign = now.Offset < TimeSpan.Zero ? "-" : "+";
            return "当前本地时间：" + now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + " 周" + weekday + " "
                + now.ToString("HH:mm", CultureInfo.InvariantCulture) + "（UTC" + sign + now.Offset.Duration().ToString(@"hh\:mm", CultureInfo.InvariantCulture) + "）";
        }

        /// <summary>Local send time, or "" when the source gave none or an implausible one.</summary>
        public static string TimeLabel(double unixSeconds, DateTimeOffset now)
        {
            if (!(unixSeconds >= 1e9) || unixSeconds > (now - UnixEpoch).TotalSeconds + 86400) return "";
            DateTimeOffset sent = UnixEpoch.AddSeconds(unixSeconds).ToLocalTime();
            string format = sent.Date == now.Date ? "HH:mm" : (sent.Year == now.Year ? "MM-dd HH:mm" : "yyyy-MM-dd HH:mm");
            return sent.ToString(format, CultureInfo.InvariantCulture);
        }
    }
    public sealed class LlmClient
    {
        private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 8 * 1024 * 1024 };

        static LlmClient()
        {
            try
            {
                ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12 | (SecurityProtocolType)12288;
            }
            catch
            {
                ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            }
        }

        private static HttpClient CreateHttpClient(string proxyUrl, int timeoutSec = 22)
        {
            var handler = new HttpClientHandler();
            if (!string.IsNullOrWhiteSpace(proxyUrl))
            {
                handler.Proxy = new WebProxy(proxyUrl.Trim());
                handler.UseProxy = true;
            }
            else
            {
                handler.UseProxy = true;
            }
            return new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(timeoutSec) };
        }

        public async Task<ConnectionTestResult> TestConnectionAsync(
            string providerKind, string baseUrl, string model, string apiKey, string proxyUrl, CancellationToken ct)
        {
            var sw = Stopwatch.StartNew();
            try
            {
                string reply = await SendRawTextAsync(
                    providerKind, baseUrl, model, apiKey, proxyUrl,
                    "你是连通性测试助手。", "请仅回复 OK 两个字母。", null, false, 20, ct);
                sw.Stop();
                string clipped = (reply ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
                if (clipped.Length > 30) clipped = clipped.Substring(0, 30) + "…";
                return new ConnectionTestResult
                {
                    Ok = true,
                    ElapsedMs = sw.ElapsedMilliseconds,
                    Message = string.Format("连接成功 ({0} ms) · 模型返回：{1}", sw.ElapsedMilliseconds, clipped)
                };
            }
            catch (Exception ex)
            {
                sw.Stop();
                AppLog.Error("TestConnection failed url=" + baseUrl + " model=" + model + " err=" + SimplifyError(ex));
                return new ConnectionTestResult
                {
                    Ok = false,
                    ElapsedMs = sw.ElapsedMilliseconds,
                    Message = "连接失败：" + SimplifyError(ex)
                };
            }
        }

        public async Task<PredictionResult> PredictRepliesAsync(
            AppConfig cfg, EffectiveChatPolicy policy, string apiKey, FeishuChatSnapshot snap, byte[] screenshotJpeg, CancellationToken ct, LarkCliResolvedContext larkCtx = null)
        {
            var sw = Stopwatch.StartNew();
            string sysPrompt = BuildSystemPrompt(cfg, policy);
            string userPrompt = BuildUserPrompt(snap, larkCtx, policy, screenshotJpeg != null && screenshotJpeg.Length > 0, DateTimeOffset.Now);

            bool usedVisual = screenshotJpeg != null && screenshotJpeg.Length > 0;
            string raw = null;
            bool retryTextOnly = false;
            try
            {
                raw = await SendRawTextAsync(
                    cfg.ProviderKind, cfg.BaseUrl, cfg.Model, apiKey, cfg.ProxyUrl,
                    sysPrompt, userPrompt, usedVisual ? screenshotJpeg : null, false, false, 22, ct);
            }
            catch (Exception ex)
            {
                if (!usedVisual || ct.IsCancellationRequested) throw;
                AppLog.Info("Vision call rejected, retrying text-only: " + ex.Message);
                retryTextOnly = true;
            }
            if (retryTextOnly)
            {
                usedVisual = false;
                userPrompt = BuildUserPrompt(snap, larkCtx, policy, false, DateTimeOffset.Now);
                raw = await SendRawTextAsync(
                    cfg.ProviderKind, cfg.BaseUrl, cfg.Model, apiKey, cfg.ProxyUrl,
                    sysPrompt, userPrompt, null, false, false, 22, ct);
            }

            sw.Stop();
            string latestIncoming = "";
            if (larkCtx != null && larkCtx.Messages != null && larkCtx.Messages.Count > 0)
                latestIncoming = larkCtx.Messages[larkCtx.Messages.Count - 1].Text ?? "";
            else if (snap != null && snap.Messages != null && snap.Messages.Count > 0)
                latestIncoming = snap.Messages[snap.Messages.Count - 1].Text ?? "";
            var list = ParseSuggestionsJson(raw, policy != null ? policy.MaxReplyChars : 25, latestIncoming);
            if (list.Count == 0)
            {
                AppLog.Info("PredictRepliesAsync parsed 0 suggestions model=" + cfg.Model + " rawLen=" + (raw != null ? raw.Length : 0));
            }
            return new PredictionResult
            {
                Suggestions = list,
                ElapsedMs = sw.ElapsedMilliseconds,
                UsedVisual = usedVisual,
                FromCache = false
            };
        }

        /// <summary>
        /// Independent non-Decision reaction matching track across all BYOK providers.
        /// Uses lightweight fast JSON mode so emoji droplets never wait on text replies.
        /// </summary>
        public async Task<ReactionPredictionResult> PredictReactionsAsync(
            AppConfig cfg, EffectiveChatPolicy policy, string apiKey, FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, CancellationToken ct)
        {
            var sw = Stopwatch.StartNew();
            string model = cfg.EffectiveReactionModel();
            string chatType = (larkCtx != null && !string.IsNullOrEmpty(larkCtx.ChatType)) ? larkCtx.ChatType : "group";
            var lastReactions = larkCtx != null ? larkCtx.LastMessageReactions : null;

            var colleagueEmojis = new List<string>();
            if (lastReactions != null)
            {
                foreach (var r in lastReactions)
                {
                    if (!r.IncludesSelf && FeishuReactionCatalog.IsAutoFollowAlongAllowed(r.EmojiType))
                        colleagueEmojis.Add(r.EmojiType);
                }
            }

            var pool = FeishuReactionCatalog.BuildCandidatePool(
                chatType,
                policy != null ? policy.PreferredReactionEmojis : null,
                policy != null ? policy.PerChatPreferredReactionEmojis : null,
                colleagueEmojis);

            string sysPrompt = BuildReactionSystemPrompt(policy, chatType, pool);
            string userPrompt = BuildReactionUserPrompt(snap, larkCtx, chatType, lastReactions, DateTimeOffset.Now);

            string raw = await SendRawTextAsync(
                cfg.ProviderKind, cfg.BaseUrl, model, apiKey, cfg.ProxyUrl,
                sysPrompt, userPrompt, null, false, true, 12, ct);
            sw.Stop();

            var parsed = ParseReactionsJson(raw);
            var finalized = FeishuReactionCatalog.FinalizeReactions(parsed, chatType, lastReactions, policy);
            return new ReactionPredictionResult
            {
                Reactions = finalized,
                ElapsedMs = sw.ElapsedMilliseconds,
                ModelUsed = model
            };
        }

        /// <summary>
        /// Lightweight Tab typing continuation: completes the unsent draft suffix (<= 20 chars)
        /// without repeating what the user already typed.
        /// </summary>
        public async Task<ContinuationResult> PredictContinuationAsync(
            AppConfig cfg, string apiKey, FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, string draftText, CancellationToken ct)
        {
            var sw = Stopwatch.StartNew();
            string model = cfg.EffectiveContinuationModel();
            string cleanDraft = (draftText ?? "").TrimEnd('\r', '\n');
            if (cleanDraft.Trim().Length < 2)
            {
                return new ContinuationResult { Continuation = "", ElapsedMs = 0, ModelUsed = model };
            }

            string sysPrompt = BuildContinuationSystemPrompt(cfg);
            string userPrompt = BuildContinuationUserPrompt(snap, larkCtx, cleanDraft, DateTimeOffset.Now);

            string raw = await SendRawTextAsync(
                cfg.ProviderKind, cfg.BaseUrl, model, apiKey, cfg.ProxyUrl,
                sysPrompt, userPrompt, null, false, true, 8, ct);
            sw.Stop();

            string suffix = ParseContinuationJson(raw, cleanDraft);
            return new ContinuationResult
            {
                Continuation = suffix,
                ElapsedMs = sw.ElapsedMilliseconds,
                ModelUsed = model
            };
        }

        public async Task<EvolutionRunRecord> DiagnoseStrategyAsync(
            AppConfig cfg, StrategyPolicy currentPolicy, TelemetrySummary summary, string expertApiKey, CancellationToken ct)
        {
            string kind = cfg.EffectiveEvolutionProviderKind();
            string baseUrl = cfg.EffectiveEvolutionBaseUrl();
            string model = cfg.EffectiveEvolutionModel();
            string proxy = cfg.EffectiveEvolutionProxyUrl();

            string sysPrompt = BuildEvolutionSystemPrompt();
            string userPrompt = BuildEvolutionUserPrompt(currentPolicy, summary);

            var sw = Stopwatch.StartNew();
            string raw = await SendRawTextAsync(
                kind, baseUrl, model, expertApiKey, proxy,
                sysPrompt, userPrompt, null, true, false, 100, ct);

            var rec = ParseEvolutionJson(raw, model, sw.ElapsedMilliseconds, summary.ReconciledTotal, currentPolicy.Version);

            // Deterministic validation + 1x automatic repair retry (aligned with macOS StrategyEvolution)
            if (rec.Proposal != null && rec.Proposal.ShouldUpdate)
            {
                var review = StrategyProposalValidator.Validate(rec.Proposal, currentPolicy, false);
                if (!review.Valid && !ct.IsCancellationRequested)
                {
                    AppLog.Info("Evolution proposal failed validation (" + string.Join("; ", review.Errors) + "), running 1x repair retry...");
                    var repairSb = new StringBuilder();
                    repairSb.AppendLine(userPrompt);
                    repairSb.AppendLine();
                    repairSb.AppendLine("=== 上一次输出未通过确定性校验，请严格修复以下错误后重新输出完整纯 JSON ===");
                    foreach (var err in review.Errors)
                    {
                        repairSb.AppendLine("- " + err);
                    }
                    try
                    {
                        string repairedRaw = await SendRawTextAsync(
                            kind, baseUrl, model, expertApiKey, proxy,
                            sysPrompt, repairSb.ToString(), null, true, false, 90, ct);
                        var repairedRec = ParseEvolutionJson(repairedRaw, model, sw.ElapsedMilliseconds, summary.ReconciledTotal, currentPolicy.Version);
                        rec = repairedRec;
                    }
                    catch (Exception ex)
                    {
                        AppLog.Error("Evolution repair retry failed: " + ex.Message);
                    }
                }
            }

            sw.Stop();
            rec.ElapsedMs = sw.ElapsedMilliseconds;
            return rec;
        }

        private async Task<string> SendRawTextAsync(
            string providerKind, string baseUrl, string model, string apiKey, string proxyUrl,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool highThinking, int timeoutSec, CancellationToken ct)
        {
            return await SendRawTextAsync(providerKind, baseUrl, model, apiKey, proxyUrl, sysPrompt, userPrompt, jpegBytes, highThinking, false, timeoutSec, ct);
        }

        private async Task<string> SendRawTextAsync(
            string providerKind, string baseUrl, string model, string apiKey, string proxyUrl,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool highThinking, bool fastShortJson, int timeoutSec, CancellationToken ct)
        {
            string cleanBase = (baseUrl ?? "").Trim().TrimEnd('/');
            string cleanModel = (model ?? "").Trim();
            if (cleanBase.Length == 0 || cleanModel.Length == 0)
                throw new InvalidOperationException("请先填写模型名称和接口地址");

            using (var client = CreateHttpClient(proxyUrl, timeoutSec))
            {
                if (string.Equals(providerKind, "gemini", StringComparison.OrdinalIgnoreCase))
                {
                    return await CallGeminiAsync(client, cleanBase, cleanModel, apiKey, sysPrompt, userPrompt, jpegBytes, highThinking, fastShortJson, ct);
                }
                else
                {
                    return await CallOpenAiWithFallbackAsync(client, cleanBase, cleanModel, apiKey, sysPrompt, userPrompt, jpegBytes, fastShortJson, ct);
                }
            }
        }

        private static async Task<string> CallGeminiAsync(
            HttpClient client, string baseUrl, string model, string apiKey,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool highThinking, bool fastShortJson, CancellationToken ct)
        {
            if (string.IsNullOrWhiteSpace(apiKey))
                throw new InvalidOperationException("请先填写 Gemini API Key");

            string url = baseUrl + "/models/" + Uri.EscapeDataString(model) + ":generateContent";
            var userParts = new List<object> { new Dictionary<string, object> { { "text", userPrompt } } };
            if (jpegBytes != null && jpegBytes.Length > 0)
            {
                userParts.Add(new Dictionary<string, object>
                {
                    { "inlineData", new Dictionary<string, object>
                        {
                            { "mimeType", "image/jpeg" },
                            { "data", Convert.ToBase64String(jpegBytes) }
                        }
                    }
                });
            }

            double temp = fastShortJson ? 0.2 : (highThinking ? 0.25 : 0.45);
            var genConfig = new Dictionary<string, object> { { "temperature", temp } };
            if (fastShortJson)
            {
                genConfig["maxOutputTokens"] = 1024;
            }
            string lower = model.ToLowerInvariant();
            if (highThinking && (lower.Contains("neon") || lower.Contains("hydrogen") || lower.Contains("pro")))
            {
                genConfig["thinkingConfig"] = new Dictionary<string, object> { { "thinkingLevel", "HIGH" } };
                genConfig["maxOutputTokens"] = 65536;
            }
            else if (lower.Contains("hydrogen"))
            {
                // Safety: gemini-4-hydrogen rejects MINIMAL; must use LOW
                genConfig["thinkingConfig"] = new Dictionary<string, object> { { "thinkingLevel", "LOW" } };
            }
            else if (lower.Contains("flash-lite") && lower.Contains("3.5"))
            {
                genConfig["thinkingConfig"] = new Dictionary<string, object> { { "thinkingLevel", "MINIMAL" } };
            }

            var body = new Dictionary<string, object>
            {
                { "systemInstruction", new Dictionary<string, object> { { "parts", new[] { new Dictionary<string, object> { { "text", sysPrompt } } } } } },
                { "contents", new[] { new Dictionary<string, object> { { "role", "user" }, { "parts", userParts } } } },
                { "generationConfig", genConfig }
            };

            using (var req = new HttpRequestMessage(HttpMethod.Post, url))
            {
                req.Headers.Add("x-goog-api-key", apiKey.Trim());
                req.Content = new StringContent(Json.Serialize(body), Encoding.UTF8, "application/json");
                using (var resp = await client.SendAsync(req, ct))
                {
                    string respStr = await resp.Content.ReadAsStringAsync();
                    if (!resp.IsSuccessStatusCode)
                    {
                        throw new InvalidOperationException("HTTP " + (int)resp.StatusCode + ": " + ClipErr(respStr));
                    }
                    var root = Json.DeserializeObject(respStr) as Dictionary<string, object>;
                    var cands = root != null && root.ContainsKey("candidates") ? root["candidates"] as object[] : null;
                    if (cands == null || cands.Length == 0) throw new InvalidOperationException("模型返回空候选");
                    var first = cands[0] as Dictionary<string, object>;
                    string finishReason = (first != null && first.ContainsKey("finishReason") ? first["finishReason"] as string : "") ?? "";
                    var content = first != null && first.ContainsKey("content") ? first["content"] as Dictionary<string, object> : null;
                    var parts = content != null && content.ContainsKey("parts") ? content["parts"] as object[] : null;
                    if (parts == null)
                    {
                        if (string.Equals(finishReason, "MAX_TOKENS", StringComparison.OrdinalIgnoreCase))
                            throw new InvalidOperationException("模型思考触发 MAX_TOKENS 截断，未能输出完整 JSON");
                        throw new InvalidOperationException("模型响应缺少 parts");
                    }

                    var sb = new StringBuilder();
                    foreach (var pObj in parts)
                    {
                        var p = pObj as Dictionary<string, object>;
                        if (p == null) continue;
                        if (p.ContainsKey("thought") && p["thought"] is bool && (bool)p["thought"]) continue;
                        if (p.ContainsKey("text") && p["text"] is string) sb.Append((string)p["text"]);
                    }
                    if (string.Equals(finishReason, "MAX_TOKENS", StringComparison.OrdinalIgnoreCase))
                    {
                        AppLog.Error("Gemini response hit finishReason=MAX_TOKENS model=" + model + " outLen=" + sb.Length);
                        if (sb.Length == 0)
                            throw new InvalidOperationException("模型思考触发 MAX_TOKENS 截断，未能输出完整 JSON");
                    }
                    return sb.ToString();
                }
            }
        }

        private static async Task<string> CallOpenAiWithFallbackAsync(
            HttpClient client, string baseUrl, string model, string apiKey,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool fastShortJson, CancellationToken ct)
        {
            if (baseUrl.EndsWith("/responses", StringComparison.OrdinalIgnoreCase))
            {
                return await CallOpenAiResponsesAsync(client, baseUrl, model, apiKey, sysPrompt, userPrompt, ct);
            }

            bool fallbackToResponses = false;
            try
            {
                return await CallOpenAiChatCompletionsAsync(client, baseUrl, model, apiKey, sysPrompt, userPrompt, jpegBytes, fastShortJson, ct);
            }
            catch (HttpStatusException hex)
            {
                if (hex.StatusCode == 404 || (hex.StatusCode == 400 && hex.Message.IndexOf("responses", StringComparison.OrdinalIgnoreCase) >= 0))
                {
                    fallbackToResponses = true;
                }
                else throw;
            }

            if (fallbackToResponses)
            {
                string respUrl = baseUrl.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
                    ? baseUrl.Substring(0, baseUrl.Length - "/chat/completions".Length) + "/responses"
                    : baseUrl + "/responses";
                AppLog.Info("OpenAI /chat/completions returned 404/unsupported; retrying /responses at " + respUrl);
                return await CallOpenAiResponsesAsync(client, respUrl, model, apiKey, sysPrompt, userPrompt, ct);
            }

            throw new InvalidOperationException("Unexpected OpenAI client state");
        }

        private sealed class HttpStatusException : Exception
        {
            public int StatusCode { get; private set; }
            public HttpStatusException(int code, string msg) : base("HTTP " + code + ": " + msg)
            {
                StatusCode = code;
            }
        }

        private static async Task<string> CallOpenAiChatCompletionsAsync(
            HttpClient client, string baseUrl, string model, string apiKey,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool fastShortJson, CancellationToken ct)
        {
            string url = baseUrl.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
                ? baseUrl
                : baseUrl + "/chat/completions";

            object userContent;
            if (jpegBytes != null && jpegBytes.Length > 0)
            {
                userContent = new object[]
                {
                    new Dictionary<string, object> { { "type", "text" }, { "text", userPrompt } },
                    new Dictionary<string, object>
                    {
                        { "type", "image_url" },
                        { "image_url", new Dictionary<string, object> { { "url", "data:image/jpeg;base64," + Convert.ToBase64String(jpegBytes) } } }
                    }
                };
            }
            else
            {
                userContent = userPrompt;
            }

            var body = new Dictionary<string, object>
            {
                { "model", model },
                { "temperature", fastShortJson ? 0.2 : 0.45 },
                { "messages", new object[]
                    {
                        new Dictionary<string, object> { { "role", "system" }, { "content", sysPrompt } },
                        new Dictionary<string, object> { { "role", "user" }, { "content", userContent } }
                    }
                }
            };
            if (fastShortJson)
            {
                body["max_tokens"] = 1024;
            }

            using (var req = new HttpRequestMessage(HttpMethod.Post, url))
            {
                if (!string.IsNullOrWhiteSpace(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());
                req.Content = new StringContent(Json.Serialize(body), Encoding.UTF8, "application/json");
                using (var resp = await client.SendAsync(req, ct))
                {
                    string respStr = await resp.Content.ReadAsStringAsync();
                    if (!resp.IsSuccessStatusCode)
                    {
                        throw new HttpStatusException((int)resp.StatusCode, ClipErr(respStr));
                    }
                    var root = Json.DeserializeObject(respStr) as Dictionary<string, object>;
                    var choices = root != null && root.ContainsKey("choices") ? root["choices"] as object[] : null;
                    if (choices == null || choices.Length == 0) throw new InvalidOperationException("模型返回空 choices");
                    var first = choices[0] as Dictionary<string, object>;
                    string finishReason = (first != null && first.ContainsKey("finish_reason") ? first["finish_reason"] as string : "") ?? "";
                    var msg = first != null && first.ContainsKey("message") ? first["message"] as Dictionary<string, object> : null;
                    string contentText = (msg != null && msg.ContainsKey("content") ? msg["content"] as string : "") ?? "";
                    if (string.IsNullOrWhiteSpace(contentText) && string.Equals(finishReason, "length", StringComparison.OrdinalIgnoreCase))
                    {
                        AppLog.Error("OpenAI response hit finish_reason=length with empty content model=" + model);
                        throw new InvalidOperationException("模型思考触发长度截断，未能输出完整 JSON");
                    }
                    return contentText;
                }
            }
        }

        private static async Task<string> CallOpenAiResponsesAsync(
            HttpClient client, string url, string model, string apiKey,
            string sysPrompt, string userPrompt, CancellationToken ct)
        {
            var body = new Dictionary<string, object>
            {
                { "model", model },
                { "instructions", sysPrompt },
                { "input", userPrompt }
            };

            using (var req = new HttpRequestMessage(HttpMethod.Post, url))
            {
                if (!string.IsNullOrWhiteSpace(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());
                req.Content = new StringContent(Json.Serialize(body), Encoding.UTF8, "application/json");
                using (var resp = await client.SendAsync(req, ct))
                {
                    string respStr = await resp.Content.ReadAsStringAsync();
                    if (!resp.IsSuccessStatusCode)
                    {
                        throw new HttpStatusException((int)resp.StatusCode, ClipErr(respStr));
                    }
                    var root = Json.DeserializeObject(respStr) as Dictionary<string, object>;
                    if (root != null && root.ContainsKey("output_text") && root["output_text"] is string)
                    {
                        return (string)root["output_text"];
                    }
                    var sb = new StringBuilder();
                    var output = root != null && root.ContainsKey("output") ? root["output"] as object[] : null;
                    if (output != null)
                    {
                        foreach (var itemObj in output)
                        {
                            var item = itemObj as Dictionary<string, object>;
                            if (item == null || !item.ContainsKey("content")) continue;
                            var contentArr = item["content"] as object[];
                            if (contentArr == null) continue;
                            foreach (var cObj in contentArr)
                            {
                                var c = cObj as Dictionary<string, object>;
                                if (c != null && c.ContainsKey("text") && c["text"] is string)
                                    sb.Append((string)c["text"]);
                            }
                        }
                    }
                    return sb.ToString();
                }
            }
        }

        private static string BuildSystemPrompt(AppConfig cfg, EffectiveChatPolicy policy)
        {
            int maxChars = policy != null ? Math.Max(8, Math.Min(35, policy.MaxReplyChars)) : 25;
            var intents = (policy != null && policy.IntentPresets != null && policy.IntentPresets.Count > 0)
                ? policy.IntentPresets
                : new List<string> { "确认", "追问", "推进" };

            var samples = new List<string>();
            if (cfg.StyleSamples != null) samples.AddRange(cfg.StyleSamples);
            if (policy != null && policy.ExtraStyleSamples != null) samples.AddRange(policy.ExtraStyleSamples);
            samples = samples.Where(s => !string.IsNullOrWhiteSpace(s)).Distinct().Take(10).ToList();

            var sb = new StringBuilder();
            sb.AppendLine("你是一个专为飞书（Lark）办公与日常沟通设计的「本人嘴替」回复预测助手。");
            sb.AppendLine("请严格站在用户本人视角，根据当前对话上下文生成 3 条简短、自然、可直接发出的候选回复。");
            if (!string.IsNullOrWhiteSpace(cfg.UserDisplayName))
                sb.AppendLine("- 用户本人姓名/别名：" + cfg.UserDisplayName.Trim());
            if (!string.IsNullOrWhiteSpace(cfg.UserRoleContext))
                sb.AppendLine("- 用户角色与背景：" + cfg.UserRoleContext.Trim());
            if (samples.Count > 0)
                sb.AppendLine("- 本人常用口吻参考：" + string.Join(" / ", samples));
            if (policy != null && !string.IsNullOrWhiteSpace(policy.ChatToneNote))
                sb.AppendLine("- 当前会话专属语气备注：" + policy.ChatToneNote);
            sb.AppendLine();
            sb.AppendLine("严格输出规范（必须严格输出纯 JSON，不要任何解释文字或 Markdown 代码块）：");
            sb.AppendLine("{\"suggestions\":[{\"label\":\"2到4字意图\",\"text\":\"" + maxChars + "字以内自然口语回复\"}, ...]}");
            sb.AppendLine("1. 必须输出 3 条不同意图的候选（如：" + string.Join("、", intents) + "）。");
            sb.AppendLine("2. 每条 text 严格 <= " + maxChars + " 字，口语自然、去 AI 味；即使对方发了长文，也绝不生成多行长文小作文。");
            if (policy != null && policy.AvoidPhrases != null && policy.AvoidPhrases.Count > 0)
                sb.AppendLine("3. 禁止使用以下客服/大模型套话：「" + string.Join("」「", policy.AvoidPhrases.Take(8)) + "」；禁止 Markdown 符号。");
            if (policy != null && policy.ToneDirectives != null)
            {
                foreach (var d in policy.ToneDirectives.Take(4))
                {
                    sb.AppendLine("- 风格指令：" + d);
                }
            }
            sb.AppendLine("4. 跟随当前会话语言（中文用中文，英文用英文）。");
            return sb.ToString();
        }

        private const int LatestMessageChars = 600;

        private static bool AppendMessages(StringBuilder sb, FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, int limit, int olderChars, DateTimeOffset now)
        {
            if (larkCtx != null && larkCtx.Messages != null && larkCtx.Messages.Count > 0)
            {
                int count = larkCtx.Messages.Count;
                for (int i = Math.Max(0, count - limit); i < count; i++)
                {
                    var m = larkCtx.Messages[i];
                    AppendMessage(sb, m.IsSelf, m.SenderName, PromptText.TimeLabel(m.CreatedAtUnix, now), m.Text, i == count - 1 ? LatestMessageChars : olderChars);
                }
                return true;
            }
            if (snap != null && snap.Messages != null && snap.Messages.Count > 0)
            {
                int count = snap.Messages.Count;
                for (int i = Math.Max(0, count - limit); i < count; i++)
                {
                    var m = snap.Messages[i];
                    AppendMessage(sb, m.IsSelf, m.Sender, m.TimeLabel, m.Text, i == count - 1 ? LatestMessageChars : olderChars);
                }
                return true;
            }
            return false;
        }

        private static void AppendMessage(StringBuilder sb, bool isSelf, string sender, string timeLabel, string text, int maxChars)
        {
            string who = isSelf ? "我" : (string.IsNullOrEmpty(sender) ? "对方" : sender);
            string time = string.IsNullOrEmpty(timeLabel) ? "" : "(" + timeLabel + ")";
            sb.AppendLine("[" + who + "]" + time + ": " + PromptText.ClipMiddle(text, maxChars));
        }

        internal static string BuildUserPrompt(FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, EffectiveChatPolicy policy, bool hasVisual, DateTimeOffset now)
        {
            int limit = policy != null ? Math.Max(4, Math.Min(20, policy.MaxContextMessages)) : 12;
            var sb = new StringBuilder();
            string chatName = (larkCtx != null && !string.IsNullOrEmpty(larkCtx.ChatName))
                ? larkCtx.ChatName
                : (snap != null && !string.IsNullOrEmpty(snap.ChatName) ? snap.ChatName : "未命名会话");
            string chatTypeLabel = (larkCtx != null && FeishuReactionCatalog.IsCasualChatType(larkCtx.ChatType))
                ? "私聊"
                : (larkCtx != null ? "群聊" : "");
            sb.AppendLine("当前会话：" + chatName + (chatTypeLabel.Length > 0 ? ("（" + chatTypeLabel + "）") : ""));
            sb.AppendLine(PromptText.NowLine(now));
            if (hasVisual)
                sb.AppendLine("（已附带当前飞书聊天区底部截图；注意飞书默认全员靠左同侧布局，请结合名字、气泡颜色和图片内容准确理解是谁说的以及说了什么。）");
            sb.AppendLine();
            sb.AppendLine("近期可见对话（按时间从上到下；其中 [我] 是你本人发出的消息，其他名字是对方发出的消息；名字后的圆括号是发送时间，没有标注就是未知，不要猜）：");

            bool lastIsSelf = larkCtx != null && larkCtx.Messages != null && larkCtx.Messages.Count > 0
                ? larkCtx.IsLastMessageFromSelf
                : snap != null && snap.IsLastMessageFromSelf;
            if (!AppendMessages(sb, snap, larkCtx, limit, 220, now))
            {
                sb.AppendLine("（未读取到文字，请结合截图或会话名给出礼貌简短的切入回复）");
            }

            if (lastIsSelf)
            {
                sb.AppendLine();
                sb.AppendLine("（注：最后一条消息是 [我] 本人发出的；请严格站在 [我] 的视角，给出 3 条自然的补充说明、跟进追问或承接下一句的短句，绝不要重复自己刚说过的话，也不要把 [我] 说的话当成对方说的。）");
            }
            sb.AppendLine();
            sb.AppendLine("请返回 JSON：");
            return sb.ToString();
        }

        private static string BuildReactionSystemPrompt(EffectiveChatPolicy policy, string chatType, List<ReactionSpec> pool)
        {
            int maxReactions = policy != null ? Math.Max(1, Math.Min(3, policy.MaxReactions)) : 2;
            string sensitivity = policy != null ? policy.ReactionSensitivity : "balanced";
            bool alwaysShow = policy != null && policy.AlwaysShowReactions;
            bool isCasual = FeishuReactionCatalog.IsCasualChatType(chatType);

            var sb = new StringBuilder();
            sb.AppendLine("你是飞书（Lark）消息「一键表情表态」选择器。只需给对方最后一条消息推荐最贴切的表情反应，不要生成任何文字回复。");
            sb.AppendLine("严格输出纯 JSON（不要 Markdown 代码块、不要解释）：");
            sb.AppendLine("{\"reactions\":[{\"emojiType\":\"枚举名\",\"label\":\"2到4字中文短标签\"}]}");
            sb.AppendLine();
            sb.AppendLine("规则：");
            sb.AppendLine(string.Format("1. 最多返回 {0} 个最自然、最符合语境且不重复的 emojiType，必须从下方候选池精确选择（区分大小写）。", maxReactions));
            sb.AppendLine("2. 当前会话类型：" + (isCasual ? "私聊（可使用轻松、调侃表情）" : "工作群/话题群（优先稳重职场表态，除非同事已先贴同款跟贴）") + "；灵敏度：" + sensitivity + "。");
            if (alwaysShow)
                sb.AppendLine("3. 只要对方消息能用表态表达收到/认同/感谢/跟进/鼓励，就返回 1~" + maxReactions + " 个最合适候选。");
            else
                sb.AppendLine("3. 若消息是复杂提问或不适合用表情表态，可返回空数组 {\"reactions\":[]}。");

            if (policy != null && policy.ReactionTriggerHints != null && policy.ReactionTriggerHints.Count > 0)
            {
                foreach (var h in policy.ReactionTriggerHints.Take(4))
                {
                    sb.AppendLine("- 表态提示：" + h);
                }
            }
            sb.AppendLine();
            sb.AppendLine("可用候选 emojiType 列表（格式：emojiType=含义）：");
            var entries = new List<string>();
            foreach (var spec in pool)
            {
                entries.Add(spec.EmojiType + "=" + spec.DefaultLabel + "(" + spec.Criteria + ")");
            }
            sb.AppendLine(string.Join("；", entries));
            return sb.ToString();
        }

        internal static string BuildReactionUserPrompt(
            FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, string chatType, List<MessageReactionSummary> lastReactions, DateTimeOffset now)
        {
            var sb = new StringBuilder();
            string chatName = (larkCtx != null && !string.IsNullOrEmpty(larkCtx.ChatName))
                ? larkCtx.ChatName
                : (snap != null ? (snap.ChatName ?? "") : "");
            sb.AppendLine("会话：" + chatName + "（" + (FeishuReactionCatalog.IsCasualChatType(chatType) ? "私聊" : "群聊") + "）");
            sb.AppendLine(PromptText.NowLine(now));
            sb.AppendLine("最近对话（仅取最后 6 条）：");

            AppendMessages(sb, snap, larkCtx, 6, 160, now);

            if (lastReactions != null && lastReactions.Count > 0)
            {
                var rxParts = new List<string>();
                foreach (var r in lastReactions.Take(6))
                {
                    rxParts.Add(r.EmojiType + "×" + r.Count + (r.IncludesSelf ? "(含我)" : ""));
                }
                sb.AppendLine("最后一条消息已有表态：" + string.Join("、", rxParts) + "（不要重复推荐「含我」的表情；同事已贴的安全表情可考虑优先跟贴）。");
            }
            sb.AppendLine("请只针对最后一条对方消息返回表情表态 JSON：");
            return sb.ToString();
        }

        private static string BuildContinuationSystemPrompt(AppConfig cfg)
        {
            var sb = new StringBuilder();
            sb.AppendLine("你是飞书输入法级「行内续写」助手。用户正在飞书输入框打字并短暂停顿，请只补全用户还没打完的后半句。");
            if (!string.IsNullOrWhiteSpace(cfg.UserRoleContext))
                sb.AppendLine("- 用户角色：" + cfg.UserRoleContext.Trim());
            sb.AppendLine("严格规则：");
            sb.AppendLine("1. 必须输出纯 JSON：{\"continuation\":\"仅续写的后半段文字\"}。");
            sb.AppendLine("2. 绝对不要重复用户已输入的任何前缀文字，只返回紧接在光标后的剩余部分。");
            sb.AppendLine("3. 续写长度严格 <= 20 字，单行自然口语，无 Markdown，无引号；若草稿已经语义完整或不确定如何接，返回 {\"continuation\":\"\"}。");
            return sb.ToString();
        }

        internal static string BuildContinuationUserPrompt(FeishuChatSnapshot snap, LarkCliResolvedContext larkCtx, string draftText, DateTimeOffset now)
        {
            var sb = new StringBuilder();
            string chatName = (larkCtx != null && !string.IsNullOrEmpty(larkCtx.ChatName))
                ? larkCtx.ChatName
                : (snap != null ? (snap.ChatName ?? "") : "");
            sb.AppendLine("会话：" + chatName);
            sb.AppendLine(PromptText.NowLine(now));
            sb.AppendLine("最近 5 条对话：");
            AppendMessages(sb, snap, larkCtx, 5, 140, now);
            sb.AppendLine();
            sb.AppendLine("用户当前输入框已打完的草稿（请严格接着末尾续写，不要重复这部分）：");
            sb.AppendLine(draftText);
            sb.AppendLine("请输出 JSON：");
            return sb.ToString();
        }

        private static string BuildEvolutionSystemPrompt()
        {
            var sb = new StringBuilder();
            sb.AppendLine("你是飞书回复预测助手 LarkPredict 的「离线策略运营专家」。");
            sb.AppendLine("职责：基于本机近 14 天分版本成绩单、短句错题本、改写样本、门控拦截统计与表情命中数据，判断策略是否需要微调，并输出确定性的原子编辑清单（globalEdits / chatEdits）。");
            sb.AppendLine("严格红线：");
            sb.AppendLine("1. 短回复胶囊只服务 ≤35 字的快回短句，绝不允许将 maxReplyChars 调超过 35；长文小作文已被隔离。");
            sb.AppendLine("2. 若当前版本样本不足、表现已经很好、或换了模型不可比，请诚实将 shouldUpdate 设为 false，并让 globalEdits / chatEdits 为空数组。");
            sb.AppendLine("3. 严禁给列表字段传入空数组 []（会触发空列表防误删拦截）；如需保留现值，请直接不要出现在 globalEdits / chatEdits 中。");
            sb.AppendLine("4. 每条编辑项都必须包含清晰的 reason，且只能修改实际与当前策略不同的字段。");
            sb.AppendLine("5. 允许的 globalEdits.field：maxReplyChars(8..35), cooldownSeconds(3..60), maxContextMessages(4..20), suppressInGroupUnlessMentioned(bool), quietModeEnabled(bool), quietAfterDismisses(1..5), quietAfterIgnores(2..10), toneDirectives(string[]), avoidPhrases(string[]), intentPresets(string[]), extraStyleSamples(string[]), reactionEnabled(bool), alwaysShowReactions(bool), reactionSensitivity(\"conservative\"|\"balanced\"|\"proactive\"), maxReactions(1..3), preferredReactionEmojis(string[]), reactionTriggerHints(string[])。");
            sb.AppendLine("6. 允许的 chatEdits.field：maxReplyChars, maxContextMessages, suppressUnlessMentioned, quietModeEnabled, toneNote, reactionSensitivity, extraAvoidPhrases, preferredEmojis。");
            sb.AppendLine("7. 必须严格输出纯 JSON（不要 Markdown 代码块、不要多余说明），格式如下：");
            sb.AppendLine("{");
            sb.AppendLine("  \"overallDiagnosis\": \"2-3句大白话总体体检结论\",");
            sb.AppendLine("  \"keyFindings\": [\"关键发现1\", \"关键发现2\"],");
            sb.AppendLine("  \"policyProposal\": {");
            sb.AppendLine("    \"shouldUpdate\": true,");
            sb.AppendLine("    \"rationale\": \"整体为什么建议这样改（引用数据/样本证据）\",");
            sb.AppendLine("    \"expectedLift\": \"预期改善效果\",");
            sb.AppendLine("    \"confidence\": \"high|medium|low\",");
            sb.AppendLine("    \"globalEdits\": [");
            sb.AppendLine("      {\"field\": \"maxReplyChars\", \"value\": 20, \"reason\": \"近14天微调样本平均仅14字\"}");
            sb.AppendLine("    ],");
            sb.AppendLine("    \"chatEdits\": [");
            sb.AppendLine("      {\"chatName\": \"某群名\", \"field\": \"toneNote\", \"value\": \"群内偏简短干脆\", \"reason\": \"该群用户手打回复均在10字内\"}");
            sb.AppendLine("    ]");
            sb.AppendLine("  },");
            sb.AppendLine("  \"productSuggestions\": [\"可选：改参数解决不了的体验优化建议\"]");
            sb.AppendLine("}");
            return sb.ToString();
        }

        private static string BuildEvolutionUserPrompt(StrategyPolicy policy, TelemetrySummary sum)
        {
            var sb = new StringBuilder();
            sb.AppendLine("=== 当前生效策略 (v" + policy.Version + ") ===");
            sb.AppendLine(Json.Serialize(policy));
            sb.AppendLine();
            sb.AppendLine("=== 近 14 天总体指标（长文小作文与重复曝光已自动隔离） ===");
            sb.AppendLine(string.Format("总曝光={0} | 已核对={1} | 核实命中率={2:P1} | 零改直发率={3:P1} | 总采纳率={4:P1} | 不回/打扰率={5:P1} | 小作文隔离占比={6:P1}",
                sum.TotalShown, sum.ReconciledTotal, sum.ShortReplyHitRate, sum.ZeroEditHitRate, sum.AdoptionRate, sum.NoReplyRate, sum.LongFormRatio));
            sb.AppendLine(string.Format("明细: exactHit={0}, editedHit={1}, assistedSeed={2}, reactionHit={3}/{4}曝光, shortMiss={5}, selectedAbandoned={6}, selectedUnverified={7}, longFormIsolated={8}, noise={9}",
                sum.ExactHitCount, sum.EditedHitCount, sum.AssistedSeedCount, sum.ReactionHitCount, sum.ReactionShownCount, sum.ShortMissCount, sum.SelectedAbandonedCount, sum.SelectedUnverifiedCount, sum.LongFormIsolatedCount, sum.NoiseCount));
            if (sum.AvgLatencyMs > 0)
            {
                var stageParts = new List<string>();
                if (sum.AvgContextMs > 0) stageParts.Add("上下文 " + sum.AvgContextMs + "ms");
                if (sum.AvgVisualMs > 0) stageParts.Add("截图 " + sum.AvgVisualMs + "ms");
                if (sum.AvgLlmMs > 0) stageParts.Add("文本模型 " + sum.AvgLlmMs + "ms");
                if (sum.AvgReactionMs > 0) stageParts.Add("表情轨 " + sum.AvgReactionMs + "ms");
                string stageText = stageParts.Count > 0 ? ("｜分段：" + string.Join(" / ", stageParts)) : "";
                sb.AppendLine("均值延迟: " + sum.AvgLatencyMs + "ms" + stageText);
            }

            if (sum.GateSuppressedTotals != null && sum.GateSuppressedTotals.Count > 0)
            {
                var parts = sum.GateSuppressedTotals.Select(kv => kv.Key + "=" + kv.Value).ToList();
                sb.AppendLine("门控拦截累计：" + string.Join(", ", parts));
            }

            if (sum.VersionScoreboard != null && sum.VersionScoreboard.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("=== 近 14 天分版本成绩单 ===");
                foreach (var r in sum.VersionScoreboard.Take(8))
                {
                    sb.AppendLine(string.Format("- v{0} ({1}) | 核对={2} | 核实命中={3}/{4} ({5:P0}) | 采纳率={6:P0} | 不回率={7:P0} | 未核实点选={8} | 表情命中={9} | 主模型={10} | 结论={11}",
                        r.Version, r.FirstSeenDate, r.Impressions, r.VerifiedHits, r.InScope, r.VerifiedHitRate,
                        r.AdoptionRate, r.NoReplyRate, r.SelectedUnverified, r.ReactionHits,
                        string.IsNullOrEmpty(r.DominantModel) ? "-" : r.DominantModel, r.Conclusion));
                }
            }

            if (sum.PerChat != null && sum.PerChat.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("=== 分会话表现 ===");
                foreach (var c in sum.PerChat.Take(8))
                {
                    sb.AppendLine(string.Format("- [{0}] 曝光={1}, 短句命中={2}, 短句错题={3}, 表情命中={4}, 小作文={5}, 打扰={6}, 命中率={7:P0}",
                        c.ChatName, c.Shown, c.ShortHit, c.ShortMiss, c.ReactionHits, c.LongForm, c.Noise, c.HitRate));
                }
            }

            if (sum.TopEditedHits != null && sum.TopEditedHits.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("=== 采纳后微调样本（AI 原句 -> 用户改完发的，重点学口吻） ===");
                foreach (var e in sum.TopEditedHits.Take(8))
                {
                    sb.AppendLine(string.Format("- [{0}] 来信: \"{1}\" | AI给: \"{2}\" -> 用户改为: \"{3}\"",
                        e.ChatName, e.IncomingPreview, e.ChosenText, e.ActualSentText));
                }
            }

            if (sum.TopShortMisses != null && sum.TopShortMisses.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("=== 短句有效错题（AI 没猜中，用户手打 ≤40 字标准答案） ===");
                foreach (var e in sum.TopShortMisses.Take(8))
                {
                    sb.AppendLine(string.Format("- [{0}] 来信: \"{1}\" | AI猜: [{2}] | 用户实际发: \"{3}\"",
                        e.ChatName, e.IncomingPreview, string.Join(" / ", e.ShownSuggestions ?? new List<string>()), e.ActualSentText));
                }
            }

            if (sum.ReconciledTotal == 0)
            {
                sb.AppendLine();
                sb.AppendLine("（注：当前刚启用自进化，尚无足够核对样本；请结合当前策略给出温和的体检说明，并将 shouldUpdate 设为 false。）");
            }

            sb.AppendLine();
            sb.AppendLine("请输出纯 JSON 诊断与原子编辑策略提案：");
            return sb.ToString();
        }

        public static List<ReplySuggestion> ParseSuggestionsJson(string raw, int maxChars = 35, string incomingText = "")
        {
            var rawList = new List<ReplySuggestion>();
            if (string.IsNullOrWhiteSpace(raw)) return rawList;

            string s = ExtractJsonObject(raw);
            try
            {
                var obj = Json.DeserializeObject(s) as Dictionary<string, object>;
                if (obj != null && obj.ContainsKey("suggestions") && obj["suggestions"] is object[])
                {
                    foreach (var itemObj in (object[])obj["suggestions"])
                    {
                        var item = itemObj as Dictionary<string, object>;
                        if (item == null) continue;
                        string label = (item.ContainsKey("label") ? item["label"] as string : "") ?? "";
                        string text = (item.ContainsKey("text") ? item["text"] as string : "") ?? "";
                        rawList.Add(new ReplySuggestion { Label = label, Text = text });
                    }
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("ParseSuggestionsJson failed: " + ex.Message);
            }
            return SanitizeSuggestions(rawList, maxChars, incomingText, 3);
        }

        public static List<ReplySuggestion> SanitizeSuggestions(List<ReplySuggestion> items, int maxReplyChars = 35, string incomingText = "", int limit = 3)
        {
            var deduped = new List<ReplySuggestion>();
            if (items == null || items.Count == 0 || limit <= 0) return deduped;

            int hardCap = Math.Max(35, Math.Min(50, (maxReplyChars > 0 ? maxReplyChars : 25) + 10));
            foreach (var item in items)
            {
                if (item == null) continue;
                string cleanedText = CleanSuggestionText(item.Text, hardCap);
                if (cleanedText.Length == 0) continue;

                bool isDup = false;
                for (int i = 0; i < deduped.Count; i++)
                {
                    if (ReplyScopeClassifier.ComputeSimilarity(deduped[i].Text, cleanedText) >= 0.90)
                    {
                        isDup = true;
                        break;
                    }
                }
                if (isDup) continue;

                string cleanedLabel = CleanSuggestionLabel(item.Label);
                deduped.Add(new ReplySuggestion { Label = cleanedLabel, Text = cleanedText });
            }

            string cleanIncoming = (incomingText ?? "").Trim();
            if (cleanIncoming.Length >= 6 && deduped.Count > 1)
            {
                var withoutEcho = deduped.Where(x => ReplyScopeClassifier.ComputeSimilarity(x.Text, cleanIncoming) < 0.98).ToList();
                if (withoutEcho.Count > 0) return withoutEcho.Take(limit).ToList();
            }
            return deduped.Take(limit).ToList();
        }

        private static string CleanSuggestionLabel(string raw)
        {
            string s = (raw ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
            bool stripped = true;
            while (stripped && s.Length >= 2)
            {
                stripped = false;
                char first = s[0];
                char last = s[s.Length - 1];
                if ((first == '[' && last == ']') || (first == '【' && last == '】') ||
                    (first == '(' && last == ')') || (first == '（' && last == '）') ||
                    (first == '"' && last == '"') || (first == '“' && last == '”'))
                {
                    s = s.Substring(1, s.Length - 2).Trim();
                    stripped = true;
                }
            }
            if (s.Length == 0) return "回复";
            return s.Length > 6 ? s.Substring(0, 6) : s;
        }

        private static string CleanSuggestionText(string raw, int maxChars)
        {
            string s = (raw ?? "").Replace("\r\n", " ").Replace("\r", " ").Replace("\n", " ").Trim();
            if (s.Length == 0) return "";

            // Strip leading single-digit list numbering/bullet prefixes (e.g. "1. ", "2、", "- ", "• ").
            // Require whitespace after '.'/':'/'：' so times/decimals/dates like "3:30 见" or "2.5 小时" are never mangled.
            for (int pass = 0; pass < 2; pass++)
            {
                if (s.Length >= 2 && (s[0] == '-' || s[0] == '•' || s[0] == '·' || s[0] == '*') && char.IsWhiteSpace(s[1]))
                {
                    s = s.Substring(2).Trim();
                    continue;
                }
                if (s.Length >= 2 && s[0] >= '1' && s[0] <= '9')
                {
                    char sep = s[1];
                    if (sep == '、' || sep == ')' || sep == '）')
                    {
                        s = s.Substring(2).Trim();
                        continue;
                    }
                    if ((sep == '.' || sep == ':' || sep == '：') && s.Length >= 3 && char.IsWhiteSpace(s[2]))
                    {
                        s = s.Substring(2).Trim();
                        continue;
                    }
                }
                break;
            }

            // Strip matching outer quotes
            bool unwrapped = true;
            while (unwrapped && s.Length >= 2)
            {
                unwrapped = false;
                char first = s[0];
                char last = s[s.Length - 1];
                if ((first == '"' && last == '"') || (first == '“' && last == '”') ||
                    (first == '「' && last == '」') || (first == '『' && last == '』') ||
                    (first == '\'' && last == '\'') || (first == '‘' && last == '’'))
                {
                    s = s.Substring(1, s.Length - 2).Trim();
                    unwrapped = true;
                }
            }

            while (s.IndexOf("  ", StringComparison.Ordinal) >= 0)
                s = s.Replace("  ", " ");
            s = s.Trim();
            if (s.Length == 0) return "";

            int cap = Math.Max(20, maxChars);
            if (s.Length <= cap) return s;

            int minBreak = Math.Max(12, (cap * 65) / 100);
            for (int idx = cap - 1; idx >= minBreak; idx--)
            {
                char c = s[idx];
                if (c == '。' || c == '！' || c == '？' || c == '!' || c == '?' || c == '；' || c == ';' || c == '，' || c == ',' || c == ' ')
                {
                    int end = (c == ' ' || c == '，' || c == ',' || c == '；' || c == ';') ? idx : (idx + 1);
                    string cand = s.Substring(0, end).Trim();
                    if (cand.Length > 0) return cand;
                }
            }
            return s.Substring(0, cap).Trim();
        }

        public static List<ReactionSuggestion> ParseReactionsJson(string raw)
        {
            var list = new List<ReactionSuggestion>();
            if (string.IsNullOrWhiteSpace(raw)) return list;

            string s = ExtractJsonObject(raw);
            try
            {
                var obj = Json.DeserializeObject(s) as Dictionary<string, object>;
                if (obj == null) return list;
                object arrObj = null;
                if (obj.ContainsKey("reactions")) arrObj = obj["reactions"];
                else if (obj.ContainsKey("emojis")) arrObj = obj["emojis"];

                var arr = arrObj as object[];
                if (arr != null)
                {
                    foreach (var itemObj in arr)
                    {
                        if (itemObj is string)
                        {
                            string canonical = FeishuReactionCatalog.Normalize((string)itemObj);
                            if (canonical != null) list.Add(new ReactionSuggestion(canonical, null));
                            continue;
                        }
                        var item = itemObj as Dictionary<string, object>;
                        if (item == null) continue;
                        string et = GetStr(item, "emojiType");
                        if (string.IsNullOrEmpty(et)) et = GetStr(item, "emoji_type");
                        if (string.IsNullOrEmpty(et)) et = GetStr(item, "emoji");
                        string canonicalCode = FeishuReactionCatalog.Normalize(et);
                        if (canonicalCode == null) continue;
                        string label = GetStr(item, "label");
                        list.Add(new ReactionSuggestion(canonicalCode, label));
                        if (list.Count >= 4) break;
                    }
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("ParseReactionsJson failed: " + ex.Message);
            }
            return list;
        }

        public static string ParseContinuationJson(string raw, string draftText)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            string s = ExtractJsonObject(raw);
            try
            {
                var obj = Json.DeserializeObject(s) as Dictionary<string, object>;
                if (obj == null) return "";
                string cont = GetStr(obj, "continuation");
                if (string.IsNullOrEmpty(cont)) cont = GetStr(obj, "suffix");
                cont = cont.Replace("\r", " ").Replace("\n", " ").Trim('"', '“', '”');
                if (cont.Length == 0) return "";

                // Strip accidental repetition of draft prefix
                string cleanDraft = (draftText ?? "").Trim();
                if (cleanDraft.Length > 0 && cont.StartsWith(cleanDraft, StringComparison.OrdinalIgnoreCase))
                {
                    cont = cont.Substring(cleanDraft.Length);
                }
                else if (cleanDraft.Length >= 3)
                {
                    // Check partial tail overlap (e.g. draft ends with "明天下午", model starts with "下午3点")
                    int maxOverlap = Math.Min(cleanDraft.Length, Math.Min(cont.Length, 12));
                    for (int len = maxOverlap; len >= 2; len--)
                    {
                        string tail = cleanDraft.Substring(cleanDraft.Length - len);
                        if (cont.StartsWith(tail, StringComparison.OrdinalIgnoreCase))
                        {
                            cont = cont.Substring(len);
                            break;
                        }
                    }
                }

                cont = cont.TrimEnd();
                if (cont.Length > 24) cont = cont.Substring(0, 24);
                return cont;
            }
            catch (Exception ex)
            {
                AppLog.Error("ParseContinuationJson failed: " + ex.Message);
                return "";
            }
        }

        public static EvolutionRunRecord ParseEvolutionJson(string raw, string model, long elapsedMs, int sampleCount, int baseVersion)
        {
            var rec = new EvolutionRunRecord
            {
                ExpertModel = model,
                ElapsedMs = elapsedMs,
                SampleCount = sampleCount,
                BasePolicyVersion = baseVersion
            };

            string s = ExtractJsonObject(raw);
            var obj = Json.DeserializeObject(s) as Dictionary<string, object>;
            if (obj == null)
                throw new InvalidOperationException("策略专家未返回合法 JSON");

            rec.OverallDiagnosis = GetStr(obj, "overallDiagnosis");
            if (string.IsNullOrEmpty(rec.OverallDiagnosis)) rec.OverallDiagnosis = "已完成策略体检。";
            rec.KeyFindings = GetStrList(obj, "keyFindings");
            rec.ProductSuggestions = GetStrList(obj, "productSuggestions");

            var propDict = obj.ContainsKey("policyProposal") ? obj["policyProposal"] as Dictionary<string, object> : null;
            if (propDict != null)
            {
                bool shouldUpdate = propDict.ContainsKey("shouldUpdate") && propDict["shouldUpdate"] is bool && (bool)propDict["shouldUpdate"];
                var prop = new PolicyProposal
                {
                    ShouldUpdate = shouldUpdate,
                    Rationale = GetStr(propDict, "rationale"),
                    ExpectedLift = GetStr(propDict, "expectedLift"),
                    Confidence = GetStr(propDict, "confidence"),
                    Changes = new List<PolicyChange>(),
                    EditAssemblyErrors = new List<string>()
                };
                if (string.IsNullOrEmpty(prop.Confidence)) prop.Confidence = "medium";

                bool hasAtomicEdits = propDict.ContainsKey("globalEdits") || propDict.ContainsKey("chatEdits");
                if (hasAtomicEdits)
                {
                    AssembleAtomicEdits(propDict, prop);
                }
                else
                {
                    ParseLegacyPatch(propDict, prop);
                }

                rec.Proposal = prop;
                rec.Status = shouldUpdate && prop.Patch != null ? "pending" : "no_change";
            }
            return rec;
        }

        private static void AssembleAtomicEdits(Dictionary<string, object> propDict, PolicyProposal prop)
        {
            var patch = new PolicyPatch { PerChatOverrides = new List<ChatPolicyOverride>() };
            bool anyEdit = false;

            var globalArr = propDict.ContainsKey("globalEdits") ? propDict["globalEdits"] as object[] : null;
            if (globalArr != null)
            {
                foreach (var itemObj in globalArr)
                {
                    var ed = itemObj as Dictionary<string, object>;
                    if (ed == null) continue;
                    string field = GetStr(ed, "field");
                    string reason = GetStr(ed, "reason");
                    object val = ed.ContainsKey("value") ? ed["value"] : null;
                    if (string.IsNullOrEmpty(field))
                    {
                        prop.EditAssemblyErrors.Add("globalEdits 存在缺少 field 的项");
                        continue;
                    }
                    anyEdit = true;
                    prop.Changes.Add(new PolicyChange { Field = field, Reason = reason });

                    string fl = field.ToLowerInvariant();
                    if (fl == "maxreplychars")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.MaxReplyChars = Math.Max(8, Math.Min(35, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.maxReplyChars 需要整数");
                    }
                    else if (fl == "cooldownseconds")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.CooldownSeconds = Math.Max(3, Math.Min(60, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.cooldownSeconds 需要整数");
                    }
                    else if (fl == "maxcontextmessages")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.MaxContextMessages = Math.Max(4, Math.Min(20, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.maxContextMessages 需要整数");
                    }
                    else if (fl == "suppressingroupunlessmentioned")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) patch.SuppressInGroupUnlessMentioned = b.Value;
                        else prop.EditAssemblyErrors.Add("globalEdits.suppressInGroupUnlessMentioned 需要布尔值");
                    }
                    else if (fl == "quietmodeenabled")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) patch.QuietModeEnabled = b.Value;
                        else prop.EditAssemblyErrors.Add("globalEdits.quietModeEnabled 需要布尔值");
                    }
                    else if (fl == "quietafterdismisses")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.QuietAfterDismisses = Math.Max(1, Math.Min(5, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.quietAfterDismisses 需要整数");
                    }
                    else if (fl == "quietafterignores")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.QuietAfterIgnores = Math.Max(2, Math.Min(10, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.quietAfterIgnores 需要整数");
                    }
                    else if (fl == "tonedirectives")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.toneDirectives 不能传入空列表");
                        else patch.ToneDirectives = ls;
                    }
                    else if (fl == "avoidphrases")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.avoidPhrases 不能传入空列表");
                        else patch.AvoidPhrases = ls;
                    }
                    else if (fl == "intentpresets")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.intentPresets 不能传入空列表");
                        else patch.IntentPresets = ls;
                    }
                    else if (fl == "extrastylesamples")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.extraStyleSamples 不能传入空列表");
                        else patch.ExtraStyleSamples = ls;
                    }
                    else if (fl == "reactionenabled")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) patch.ReactionEnabled = b.Value;
                        else prop.EditAssemblyErrors.Add("globalEdits.reactionEnabled 需要布尔值");
                    }
                    else if (fl == "alwaysshowreactions")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) patch.AlwaysShowReactions = b.Value;
                        else prop.EditAssemblyErrors.Add("globalEdits.alwaysShowReactions 需要布尔值");
                    }
                    else if (fl == "reactionsensitivity")
                    {
                        string sv = StrategyPolicy.NormalizeSensitivity(Convert.ToString(val), "");
                        if (sv.Length > 0) patch.ReactionSensitivity = sv;
                        else prop.EditAssemblyErrors.Add("globalEdits.reactionSensitivity 仅支持 conservative/balanced/proactive");
                    }
                    else if (fl == "maxreactions")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) patch.MaxReactions = Math.Max(1, Math.Min(3, v.Value));
                        else prop.EditAssemblyErrors.Add("globalEdits.maxReactions 需要 1..3 整数");
                    }
                    else if (fl == "preferredreactionemojis")
                    {
                        var ls = StrategyPolicy.CleanEmojiList(ParseObjStrList(val), 12);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.preferredReactionEmojis 不含合法飞书表情码");
                        else patch.PreferredReactionEmojis = ls;
                    }
                    else if (fl == "reactiontriggerhints")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("globalEdits.reactionTriggerHints 不能传入空列表");
                        else patch.ReactionTriggerHints = ls;
                    }
                    else
                    {
                        prop.EditAssemblyErrors.Add("不支持的 globalEdits 字段：" + field);
                    }
                }
            }

            var chatArr = propDict.ContainsKey("chatEdits") ? propDict["chatEdits"] as object[] : null;
            if (chatArr != null)
            {
                foreach (var itemObj in chatArr)
                {
                    var ed = itemObj as Dictionary<string, object>;
                    if (ed == null) continue;
                    string chatName = GetStr(ed, "chatName");
                    string field = GetStr(ed, "field");
                    string reason = GetStr(ed, "reason");
                    object val = ed.ContainsKey("value") ? ed["value"] : null;
                    if (string.IsNullOrEmpty(chatName) || string.IsNullOrEmpty(field))
                    {
                        prop.EditAssemblyErrors.Add("chatEdits 存在缺少 chatName 或 field 的项");
                        continue;
                    }
                    anyEdit = true;
                    prop.Changes.Add(new PolicyChange { Field = "perChatOverrides", ChatName = chatName, ChatField = field, Reason = reason });

                    var ov = patch.PerChatOverrides.FirstOrDefault(x => string.Equals(x.ChatName, chatName, StringComparison.OrdinalIgnoreCase));
                    if (ov == null)
                    {
                        ov = new ChatPolicyOverride { ChatName = chatName };
                        patch.PerChatOverrides.Add(ov);
                    }

                    string fl = field.ToLowerInvariant();
                    if (fl == "maxreplychars")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) ov.MaxReplyChars = Math.Max(8, Math.Min(35, v.Value));
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].maxReplyChars 需要整数");
                    }
                    else if (fl == "maxcontextmessages")
                    {
                        int? v = ParseObjInt(val);
                        if (v.HasValue) ov.MaxContextMessages = Math.Max(4, Math.Min(20, v.Value));
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].maxContextMessages 需要整数");
                    }
                    else if (fl == "suppressunlessmentioned")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) ov.SuppressUnlessMentioned = b.Value;
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].suppressUnlessMentioned 需要布尔值");
                    }
                    else if (fl == "quietmodeenabled")
                    {
                        bool? b = ParseObjBool(val);
                        if (b.HasValue) ov.QuietModeEnabled = b.Value;
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].quietModeEnabled 需要布尔值");
                    }
                    else if (fl == "tonenote")
                    {
                        string tn = (Convert.ToString(val) ?? "").Trim();
                        if (tn.Length > 0) ov.ToneNote = tn;
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].toneNote 不能为空");
                    }
                    else if (fl == "reactionsensitivity")
                    {
                        string sv = StrategyPolicy.NormalizeSensitivity(Convert.ToString(val), "");
                        if (sv.Length > 0) ov.ReactionSensitivity = sv;
                        else prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].reactionSensitivity 非法");
                    }
                    else if (fl == "extraavoidphrases")
                    {
                        var ls = ParseObjStrList(val);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].extraAvoidPhrases 不能传入空列表");
                        else ov.ExtraAvoidPhrases = ls;
                    }
                    else if (fl == "preferredemojis")
                    {
                        var ls = StrategyPolicy.CleanEmojiList(ParseObjStrList(val), 8);
                        if (ls.Count == 0) prop.EditAssemblyErrors.Add("chatEdits[" + chatName + "].preferredEmojis 不含合法表情码");
                        else ov.PreferredEmojis = ls;
                    }
                    else
                    {
                        prop.EditAssemblyErrors.Add("不支持的 chatEdits 字段：" + field);
                    }
                }
            }

            if (anyEdit) prop.Patch = patch;
        }

        private static void ParseLegacyPatch(Dictionary<string, object> propDict, PolicyProposal prop)
        {
            var patchDict = propDict.ContainsKey("patch") ? propDict["patch"] as Dictionary<string, object> : null;
            if (patchDict == null) return;
            var patch = new PolicyPatch
            {
                MaxReplyChars = GetNullableInt(patchDict, "maxReplyChars"),
                CooldownSeconds = GetNullableInt(patchDict, "cooldownSeconds"),
                MaxContextMessages = GetNullableInt(patchDict, "maxContextMessages"),
                SuppressInGroupUnlessMentioned = GetNullableBool(patchDict, "suppressInGroupUnlessMentioned"),
                QuietModeEnabled = GetNullableBool(patchDict, "quietModeEnabled"),
                QuietAfterDismisses = GetNullableInt(patchDict, "quietAfterDismisses"),
                QuietAfterIgnores = GetNullableInt(patchDict, "quietAfterIgnores"),
                ToneDirectives = GetStrList(patchDict, "toneDirectives"),
                AvoidPhrases = GetStrList(patchDict, "avoidPhrases"),
                IntentPresets = GetStrList(patchDict, "intentPresets"),
                ExtraStyleSamples = GetStrList(patchDict, "extraStyleSamples"),
                ReactionEnabled = GetNullableBool(patchDict, "reactionEnabled"),
                AlwaysShowReactions = GetNullableBool(patchDict, "alwaysShowReactions"),
                ReactionSensitivity = GetStr(patchDict, "reactionSensitivity"),
                MaxReactions = GetNullableInt(patchDict, "maxReactions"),
                PreferredReactionEmojis = GetStrList(patchDict, "preferredReactionEmojis"),
                ReactionTriggerHints = GetStrList(patchDict, "reactionTriggerHints"),
                PerChatOverrides = new List<ChatPolicyOverride>()
            };
            if (patch.MaxReplyChars.HasValue)
                patch.MaxReplyChars = Math.Max(8, Math.Min(35, patch.MaxReplyChars.Value));

            var ovArr = patchDict.ContainsKey("perChatOverrides") ? patchDict["perChatOverrides"] as object[] : null;
            if (ovArr != null)
            {
                foreach (var ovObj in ovArr)
                {
                    var od = ovObj as Dictionary<string, object>;
                    if (od == null) continue;
                    string cn = GetStr(od, "chatName");
                    if (string.IsNullOrEmpty(cn)) continue;
                    var ov = new ChatPolicyOverride
                    {
                        ChatName = cn,
                        MaxReplyChars = GetNullableInt(od, "maxReplyChars"),
                        SuppressUnlessMentioned = GetNullableBool(od, "suppressUnlessMentioned"),
                        QuietModeEnabled = GetNullableBool(od, "quietModeEnabled"),
                        MaxContextMessages = GetNullableInt(od, "maxContextMessages"),
                        ToneNote = GetStr(od, "toneNote"),
                        ReactionSensitivity = GetStr(od, "reactionSensitivity"),
                        ExtraAvoidPhrases = GetStrList(od, "extraAvoidPhrases"),
                        PreferredEmojis = GetStrList(od, "preferredEmojis")
                    };
                    if (ov.MaxReplyChars.HasValue)
                        ov.MaxReplyChars = Math.Max(8, Math.Min(35, ov.MaxReplyChars.Value));
                    patch.PerChatOverrides.Add(ov);
                }
            }
            prop.Patch = patch;
        }

        private static int? ParseObjInt(object val)
        {
            if (val == null) return null;
            int iv;
            if (int.TryParse(val.ToString(), out iv)) return iv;
            double dv;
            if (double.TryParse(val.ToString(), out dv)) return (int)Math.Round(dv);
            return null;
        }

        private static bool? ParseObjBool(object val)
        {
            if (val == null) return null;
            if (val is bool) return (bool)val;
            bool b;
            return bool.TryParse(val.ToString(), out b) ? (bool?)b : null;
        }

        private static List<string> ParseObjStrList(object val)
        {
            var res = new List<string>();
            var arr = val as object[];
            if (arr == null) return res;
            foreach (var x in arr)
            {
                if (x == null) continue;
                string t = x.ToString().Trim();
                if (t.Length > 0) res.Add(t);
            }
            return res;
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

        private static int? GetNullableInt(Dictionary<string, object> d, string k)
        {
            if (d == null || !d.ContainsKey(k) || d[k] == null) return null;
            return ParseObjInt(d[k]);
        }

        private static bool? GetNullableBool(Dictionary<string, object> d, string k)
        {
            if (d == null || !d.ContainsKey(k) || d[k] == null) return null;
            return ParseObjBool(d[k]);
        }

        private static List<string> GetStrList(Dictionary<string, object> d, string k)
        {
            if (d == null || !d.ContainsKey(k)) return new List<string>();
            return ParseObjStrList(d[k]);
        }

        private static string ClipErr(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            s = s.Replace("\r", " ").Replace("\n", " ").Trim();
            return s.Length > 180 ? s.Substring(0, 180) + "…" : s;
        }

        private static string SimplifyError(Exception ex)
        {
            if (ex is TaskCanceledException) return "请求超时或已取消";
            var inner = ex;
            while (inner.InnerException != null) inner = inner.InnerException;
            return inner.Message;
        }
    }

    public sealed class PredictionMemoryCache
    {
        private sealed class Entry
        {
            public List<ReplySuggestion> Suggestions;
            public List<ReactionSuggestion> Reactions;
            public bool UsedVisual;
            public DateTime StoredAt;
        }

        private readonly object _lock = new object();
        private readonly Dictionary<string, Entry> _map = new Dictionary<string, Entry>();
        private readonly LinkedList<string> _order = new LinkedList<string>();
        private readonly int _capacity;
        private readonly TimeSpan _ttl;

        public PredictionMemoryCache(int capacity = 64, int ttlMinutes = 30)
        {
            _capacity = capacity;
            _ttl = TimeSpan.FromMinutes(ttlMinutes);
        }

        public bool TryGet(string key, out List<ReplySuggestion> suggestions, out bool usedVisual)
        {
            List<ReactionSuggestion> ignored;
            return TryGet(key, out suggestions, out ignored, out usedVisual);
        }

        public bool TryGet(string key, out List<ReplySuggestion> suggestions, out List<ReactionSuggestion> reactions, out bool usedVisual)
        {
            suggestions = null;
            reactions = null;
            usedVisual = false;
            if (string.IsNullOrEmpty(key)) return false;
            lock (_lock)
            {
                Entry e;
                if (!_map.TryGetValue(key, out e)) return false;
                if (DateTime.UtcNow - e.StoredAt > _ttl)
                {
                    _map.Remove(key);
                    _order.Remove(key);
                    return false;
                }
                suggestions = e.Suggestions;
                reactions = e.Reactions;
                usedVisual = e.UsedVisual;
                return (suggestions != null && suggestions.Count > 0) || (reactions != null && reactions.Count > 0);
            }
        }

        public void Set(string key, List<ReplySuggestion> suggestions, bool usedVisual)
        {
            UpdateSuggestions(key, suggestions, usedVisual);
        }

        public void UpdateSuggestions(string key, List<ReplySuggestion> suggestions, bool usedVisual)
        {
            if (string.IsNullOrEmpty(key) || suggestions == null || suggestions.Count == 0) return;
            lock (_lock)
            {
                Entry e;
                if (!_map.TryGetValue(key, out e))
                {
                    e = new Entry();
                    _map[key] = e;
                }
                e.Suggestions = suggestions;
                e.UsedVisual = usedVisual;
                e.StoredAt = DateTime.UtcNow;
                TouchLocked(key);
            }
        }

        public void UpdateReactions(string key, List<ReactionSuggestion> reactions)
        {
            if (string.IsNullOrEmpty(key) || reactions == null) return;
            lock (_lock)
            {
                Entry e;
                if (!_map.TryGetValue(key, out e))
                {
                    e = new Entry();
                    _map[key] = e;
                }
                e.Reactions = reactions;
                e.StoredAt = DateTime.UtcNow;
                TouchLocked(key);
            }
        }

        /// <summary>
        /// Drops an entry whose missing half was cancelled while loading, so it is not served as a complete result.
        /// </summary>
        public void RemoveIfUnfinished(string key, bool textPending, bool reactionsPending)
        {
            if (string.IsNullOrEmpty(key)) return;
            lock (_lock)
            {
                Entry e;
                if (!_map.TryGetValue(key, out e)) return;
                if ((!textPending || e.Suggestions != null) && (!reactionsPending || e.Reactions != null)) return;
                _map.Remove(key);
                _order.Remove(key);
            }
        }

        private void TouchLocked(string key)
        {
            _order.Remove(key);
            _order.AddFirst(key);
            while (_order.Count > _capacity)
            {
                var last = _order.Last.Value;
                _order.RemoveLast();
                _map.Remove(last);
            }
        }

        public void Clear()
        {
            lock (_lock)
            {
                _map.Clear();
                _order.Clear();
            }
        }
    }
}
