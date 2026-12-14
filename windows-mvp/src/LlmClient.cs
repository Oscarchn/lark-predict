using System;
using System.Collections.Generic;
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
            AppConfig cfg, EffectiveChatPolicy policy, string apiKey, FeishuChatSnapshot snap, byte[] screenshotJpeg, CancellationToken ct)
        {
            var sw = Stopwatch.StartNew();
            string sysPrompt = BuildSystemPrompt(cfg, policy);
            string userPrompt = BuildUserPrompt(snap, policy, screenshotJpeg != null && screenshotJpeg.Length > 0);

            bool usedVisual = screenshotJpeg != null && screenshotJpeg.Length > 0;
            string raw = null;
            bool retryTextOnly = false;
            try
            {
                raw = await SendRawTextAsync(
                    cfg.ProviderKind, cfg.BaseUrl, cfg.Model, apiKey, cfg.ProxyUrl,
                    sysPrompt, userPrompt, usedVisual ? screenshotJpeg : null, false, 22, ct);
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
                userPrompt = BuildUserPrompt(snap, policy, false);
                raw = await SendRawTextAsync(
                    cfg.ProviderKind, cfg.BaseUrl, cfg.Model, apiKey, cfg.ProxyUrl,
                    sysPrompt, userPrompt, null, false, 22, ct);
            }

            sw.Stop();
            var list = ParseSuggestionsJson(raw, policy != null ? policy.MaxReplyChars : 25);
            return new PredictionResult
            {
                Suggestions = list,
                ElapsedMs = sw.ElapsedMilliseconds,
                UsedVisual = usedVisual,
                FromCache = false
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
                sysPrompt, userPrompt, null, true, 100, ct);
            sw.Stop();

            return ParseEvolutionJson(raw, model, sw.ElapsedMilliseconds, summary.ReconciledTotal, currentPolicy.Version);
        }

        private async Task<string> SendRawTextAsync(
            string providerKind, string baseUrl, string model, string apiKey, string proxyUrl,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool highThinking, int timeoutSec, CancellationToken ct)
        {
            string cleanBase = (baseUrl ?? "").Trim().TrimEnd('/');
            string cleanModel = (model ?? "").Trim();
            if (cleanBase.Length == 0 || cleanModel.Length == 0)
                throw new InvalidOperationException("请先填写模型名称和接口地址");

            using (var client = CreateHttpClient(proxyUrl, timeoutSec))
            {
                if (string.Equals(providerKind, "gemini", StringComparison.OrdinalIgnoreCase))
                {
                    return await CallGeminiAsync(client, cleanBase, cleanModel, apiKey, sysPrompt, userPrompt, jpegBytes, highThinking, ct);
                }
                else
                {
                    return await CallOpenAiWithFallbackAsync(client, cleanBase, cleanModel, apiKey, sysPrompt, userPrompt, jpegBytes, ct);
                }
            }
        }

        private static async Task<string> CallGeminiAsync(
            HttpClient client, string baseUrl, string model, string apiKey,
            string sysPrompt, string userPrompt, byte[] jpegBytes, bool highThinking, CancellationToken ct)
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

            var genConfig = new Dictionary<string, object> { { "temperature", highThinking ? 0.25 : 0.45 } };
            string lower = model.ToLowerInvariant();
            if (highThinking && (lower.Contains("neon") || lower.Contains("hydrogen") || lower.Contains("pro")))
            {
                genConfig["thinkingConfig"] = new Dictionary<string, object> { { "thinkingLevel", "HIGH" } };
                genConfig["maxOutputTokens"] = 8192;
            }
            else if (lower.Contains("hydrogen"))
            {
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
                    var content = first != null && first.ContainsKey("content") ? first["content"] as Dictionary<string, object> : null;
                    var parts = content != null && content.ContainsKey("parts") ? content["parts"] as object[] : null;
                    if (parts == null) throw new InvalidOperationException("模型响应缺少 parts");

                    var sb = new StringBuilder();
                    foreach (var pObj in parts)
                    {
                        var p = pObj as Dictionary<string, object>;
                        if (p == null) continue;
                        if (p.ContainsKey("thought") && p["thought"] is bool && (bool)p["thought"]) continue;
                        if (p.ContainsKey("text") && p["text"] is string) sb.Append((string)p["text"]);
                    }
                    return sb.ToString();
                }
            }
        }

        private static async Task<string> CallOpenAiWithFallbackAsync(
            HttpClient client, string baseUrl, string model, string apiKey,
            string sysPrompt, string userPrompt, byte[] jpegBytes, CancellationToken ct)
        {
            if (baseUrl.EndsWith("/responses", StringComparison.OrdinalIgnoreCase))
            {
                return await CallOpenAiResponsesAsync(client, baseUrl, model, apiKey, sysPrompt, userPrompt, ct);
            }

            bool fallbackToResponses = false;
            try
            {
                return await CallOpenAiChatCompletionsAsync(client, baseUrl, model, apiKey, sysPrompt, userPrompt, jpegBytes, ct);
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
            string sysPrompt, string userPrompt, byte[] jpegBytes, CancellationToken ct)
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
                { "temperature", 0.45 },
                { "messages", new object[]
                    {
                        new Dictionary<string, object> { { "role", "system" }, { "content", sysPrompt } },
                        new Dictionary<string, object> { { "role", "user" }, { "content", userContent } }
                    }
                }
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
                    var choices = root != null && root.ContainsKey("choices") ? root["choices"] as object[] : null;
                    if (choices == null || choices.Length == 0) throw new InvalidOperationException("模型返回空 choices");
                    var first = choices[0] as Dictionary<string, object>;
                    var msg = first != null && first.ContainsKey("message") ? first["message"] as Dictionary<string, object> : null;
                    return (msg != null && msg.ContainsKey("content") ? msg["content"] as string : "") ?? "";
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

        private static string BuildUserPrompt(FeishuChatSnapshot snap, EffectiveChatPolicy policy, bool hasVisual)
        {
            int limit = policy != null ? Math.Max(4, Math.Min(20, policy.MaxContextMessages)) : 12;
            var sb = new StringBuilder();
            sb.AppendLine("当前会话：" + (string.IsNullOrEmpty(snap.ChatName) ? "未命名会话" : snap.ChatName));
            if (hasVisual)
                sb.AppendLine("（已附带当前飞书聊天区底部截图；注意飞书默认全员靠左同侧布局，请结合名字、气泡颜色和图片内容准确理解是谁说的以及说了什么。）");
            sb.AppendLine();
            sb.AppendLine("近期可见对话（按时间从上到下；其中 [我] 是你本人发出的消息，其他名字是对方发出的消息）：");
            if (snap.Messages != null && snap.Messages.Count > 0)
            {
                foreach (var m in snap.Messages.Skip(Math.Max(0, snap.Messages.Count - limit)))
                {
                    string who = m.IsSelf ? "我" : (string.IsNullOrEmpty(m.Sender) ? "对方" : m.Sender);
                    string body = m.Text.Length > 220 ? m.Text.Substring(0, 220) + "…" : m.Text;
                    sb.AppendLine("[" + who + "]: " + body);
                }
            }
            else
            {
                sb.AppendLine("（未读取到文字，请结合截图或会话名给出礼貌简短的切入回复）");
            }

            if (snap.IsLastMessageFromSelf)
            {
                sb.AppendLine();
                sb.AppendLine("（注：最后一条消息是 [我] 本人发出的；请严格站在 [我] 的视角，给出 3 条自然的补充说明、跟进追问或承接下一句的短句，绝不要重复自己刚说过的话，也不要把 [我] 说的话当成对方说的。）");
            }
            sb.AppendLine();
            sb.AppendLine("请返回 JSON：");
            return sb.ToString();
        }

        private static string BuildEvolutionSystemPrompt()
        {
            var sb = new StringBuilder();
            sb.AppendLine("你是飞书回复预测助手 LarkPredict 的「离线策略运营专家」。");
            sb.AppendLine("你的职责：基于用户本地脱敏后的真实采纳指标、短句错题本和改写样本，诊断为什么某些预测没命中或 AI 味重，并提出安全、克制的策略参数热更新提案（policy.json）。");
            sb.AppendLine("严格红线：");
            sb.AppendLine("1. 短回复胶囊只服务 ≤35 字的快回短句，绝不允许将 maxReplyChars 调超过 35；长文小作文已被隔离，不要试图把短胶囊改成长文。");
            sb.AppendLine("2. 若样本量极少或当前表现已经很好，请诚实将 shouldUpdate 设为 false，不要为了改而改。");
            sb.AppendLine("3. 必须严格输出纯 JSON（不要 Markdown 代码块、不要多余说明），格式如下：");
            sb.AppendLine("{");
            sb.AppendLine("  \"overallDiagnosis\": \"2-3句大白话总体体检结论\",");
            sb.AppendLine("  \"keyFindings\": [\"关键发现1\", \"关键发现2\"],");
            sb.AppendLine("  \"policyProposal\": {");
            sb.AppendLine("    \"shouldUpdate\": true,");
            sb.AppendLine("    \"rationale\": \"为什么建议这样改（引用数据/样本证据）\",");
            sb.AppendLine("    \"expectedLift\": \"预期改善效果\",");
            sb.AppendLine("    \"confidence\": \"high|medium|low\",");
            sb.AppendLine("    \"patch\": {");
            sb.AppendLine("      \"maxReplyChars\": 20,");
            sb.AppendLine("      \"toneDirectives\": [\"更简洁直接，少用感叹号\"],");
            sb.AppendLine("      \"avoidPhrases\": [\"好的收到，辛苦了\"],");
            sb.AppendLine("      \"intentPresets\": [\"确认\", \"追问\", \"推进\"],");
            sb.AppendLine("      \"extraStyleSamples\": [\"从用户真实改写/手打里提炼的自然短句\"],");
            sb.AppendLine("      \"perChatOverrides\": [{\"chatName\": \"某群名\", \"maxReplyChars\": 16, \"toneNote\": \"群内偏干脆推进\"}]");
            sb.AppendLine("    }");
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
            sb.AppendLine("=== 本机运营指标摘要（长文小作文已自动隔离） ===");
            sb.AppendLine(string.Format("总曝光={0} | 已核对={1} | 短句采纳率={2:P1} | 零改命中率={3:P1} | 小作文隔离占比={4:P1} | 打扰率={5:P1}",
                sum.TotalShown, sum.ReconciledTotal, sum.ShortReplyHitRate, sum.ZeroEditHitRate, sum.LongFormRatio, sum.NoiseRate));
            sb.AppendLine(string.Format("明细: exactHit={0}, editedHit={1}, assistedSeed={2}, shortMiss={3}, longFormIsolated={4}, noise={5}",
                sum.ExactHitCount, sum.EditedHitCount, sum.AssistedSeedCount, sum.ShortMissCount, sum.LongFormIsolatedCount, sum.NoiseCount));

            if (sum.PerChat != null && sum.PerChat.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("=== 分会话表现 ===");
                foreach (var c in sum.PerChat.Take(8))
                {
                    sb.AppendLine(string.Format("- [{0}] 曝光={1}, 短句命中={2}, 短句错题={3}, 小作文={4}, 打扰={5}, 命中率={6:P0}",
                        c.ChatName, c.Shown, c.ShortHit, c.ShortMiss, c.LongForm, c.Noise, c.HitRate));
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
            sb.AppendLine("请输出纯 JSON 诊断与策略提案：");
            return sb.ToString();
        }

        public static List<ReplySuggestion> ParseSuggestionsJson(string raw, int maxChars = 35)
        {
            var list = new List<ReplySuggestion>();
            if (string.IsNullOrWhiteSpace(raw)) return list;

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
                        string label = (item.ContainsKey("label") ? item["label"] as string : "") ?? "建议";
                        string text = (item.ContainsKey("text") ? item["text"] as string : "") ?? "";
                        text = text.Trim().Trim('"', '“', '”');
                        if (maxChars > 0 && text.Length > Math.Max(35, maxChars + 8))
                            text = text.Substring(0, Math.Max(35, maxChars + 8));
                        label = label.Trim();
                        if (label.Length > 6) label = label.Substring(0, 6);
                        if (text.Length > 0)
                        {
                            list.Add(new ReplySuggestion { Label = label.Length > 0 ? label : "回复", Text = text });
                        }
                        if (list.Count >= 3) break;
                    }
                }
            }
            catch (Exception ex)
            {
                AppLog.Error("ParseSuggestionsJson failed: " + ex.Message);
            }
            return list;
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
                    Confidence = GetStr(propDict, "confidence")
                };
                if (string.IsNullOrEmpty(prop.Confidence)) prop.Confidence = "medium";

                var patchDict = propDict.ContainsKey("patch") ? propDict["patch"] as Dictionary<string, object> : null;
                if (patchDict != null)
                {
                    var patch = new PolicyPatch
                    {
                        MaxReplyChars = GetNullableInt(patchDict, "maxReplyChars"),
                        CooldownSeconds = GetNullableInt(patchDict, "cooldownSeconds"),
                        MaxContextMessages = GetNullableInt(patchDict, "maxContextMessages"),
                        SuppressInGroupUnlessMentioned = GetNullableBool(patchDict, "suppressInGroupUnlessMentioned"),
                        ToneDirectives = GetStrList(patchDict, "toneDirectives"),
                        AvoidPhrases = GetStrList(patchDict, "avoidPhrases"),
                        IntentPresets = GetStrList(patchDict, "intentPresets"),
                        ExtraStyleSamples = GetStrList(patchDict, "extraStyleSamples"),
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
                                MaxContextMessages = GetNullableInt(od, "maxContextMessages"),
                                ToneNote = GetStr(od, "toneNote"),
                                ExtraAvoidPhrases = GetStrList(od, "extraAvoidPhrases")
                            };
                            if (ov.MaxReplyChars.HasValue)
                                ov.MaxReplyChars = Math.Max(8, Math.Min(35, ov.MaxReplyChars.Value));
                            patch.PerChatOverrides.Add(ov);
                        }
                    }
                    prop.Patch = patch;
                }
                rec.Proposal = prop;
                rec.Status = shouldUpdate && prop.Patch != null ? "pending" : "no_change";
            }
            return rec;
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
            int v;
            if (int.TryParse(d[k].ToString(), out v)) return v;
            double dv;
            if (double.TryParse(d[k].ToString(), out dv)) return (int)Math.Round(dv);
            return null;
        }

        private static bool? GetNullableBool(Dictionary<string, object> d, string k)
        {
            if (d == null || !d.ContainsKey(k) || d[k] == null) return null;
            if (d[k] is bool) return (bool)d[k];
            bool b;
            return bool.TryParse(d[k].ToString(), out b) ? (bool?)b : null;
        }

        private static List<string> GetStrList(Dictionary<string, object> d, string k)
        {
            var res = new List<string>();
            if (d == null || !d.ContainsKey(k) || !(d[k] is object[])) return res;
            foreach (var x in (object[])d[k])
            {
                if (x == null) continue;
                string t = x.ToString().Trim();
                if (t.Length > 0) res.Add(t);
            }
            return res;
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
            suggestions = null;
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
                usedVisual = e.UsedVisual;
                return true;
            }
        }

        public void Set(string key, List<ReplySuggestion> suggestions, bool usedVisual)
        {
            if (string.IsNullOrEmpty(key) || suggestions == null || suggestions.Count == 0) return;
            lock (_lock)
            {
                _order.Remove(key);
                _order.AddFirst(key);
                _map[key] = new Entry { Suggestions = suggestions, UsedVisual = usedVisual, StoredAt = DateTime.UtcNow };
                while (_order.Count > _capacity)
                {
                    var last = _order.Last.Value;
                    _order.RemoveLast();
                    _map.Remove(last);
                }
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
