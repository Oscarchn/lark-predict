# LarkPredict 迭代设计：精准降噪、耗时透明与端到端可靠性加固

- **日期**：2026-12-19
- **目标范围**：macOS (`LarkPredictCore` + `LarkPredictApp`) 与 Windows (`windows-mvp`) 同步增强，纯本地开发与测试验证（不执行外部发布或主机覆盖部署）。

## 1. 为什么选择这个方向

`v0.2.0` 已完成双端双轨解耦回复/表情水滴、Windows `lark-cli` 引导接入、Tab 续写、可折叠右侧徽章、策略自进化对齐以及 GitHub Releases 自动更新。结合项目实机策略反馈 backlog 与双端源码审计，目前价值最高、用户体感最明显的下一步聚焦于 **关闭最后两项 P1 策略工程需求** + **修复 5 处高影响隐蔽缺陷**：

1. **关闭 `ENG-002`（群聊连发智能防抖 + 全链路分段耗时埋点）**：
   - 现状：macOS 对所有会话内更新一律使用固定 `180ms`（在途时 `700ms`）防抖，Windows 更是 `0ms` 触发；活跃群聊连续刷屏时频繁产出过期建议。同时遥测仅记录单一总耗时 `latency_ms`，无法判断瓶颈在上下文拉取、视觉截图还是模型推理。
2. **关闭 `ER-2026-03`（药丸点选后草稿弃用 vs. 回车发送生命周期 + 双轨遥测补全）**：
   - 现状：macOS 未被动监听飞书内的 `Enter` 发送键，发送后无法瞬间收起旧浮条，也无法区分用户点选填框后是「已发出」还是「清空草稿放弃」；大量未核实点选被迫等待 300s 落入 `selectedUnverified`。同时 macOS 双轨在文本轨失败而表情轨成功时存在遥测漏记（`activeShownEventId == nil`）。
3. **5 处跨端可靠性与操作手感加固**：
   - macOS `Tab` 续写使用 `ClipboardPaster.paste` 时，在聚焦回退路径可能点击输入框中心导致光标跳到草稿中间（补齐 `preserveCaret: true`）。
   - macOS `TypingContinuationEngine` 硬编码 Gemini Key/Client，切换 OpenRouter 主模型后 `Tab` 续写静默失效，且未注入个人口吻样本。
   - macOS `HotkeyManager` 仅识别 `⌘1/2/3`，未与 Windows `Shift+Alt+1/2/3` 及 `AdoptPolicy.shouldSend` 对齐 `⇧⌘1/2/3` 临时切换填框/直发。
   - Gemini 4 思考与最终输出共享 `maxOutputTokens`：离线策略诊断上限（Mac `16384` / Win `8192`）与独立表情轨上限（`256`/`320`）偏紧，存在 `finishReason=MAX_TOKENS` 静默截断 JSON 的风险。

## 2. 方案设计

### 模块 A：群聊连发智能防抖 & 分段耗时遥测（`ENG-002`）

1. **确定性防抖策略 `BurstDebouncePolicy`**（macOS `Sources/LarkPredictCore/BurstDebouncePolicy.swift`，Windows `windows-mvp/src/StrategyEvolution.cs`）：
   - 切换会话（`isChatSwitch == true`）：`0 ms`（即时响应，配合 SWR 缓存零闪烁）。
   - 单聊（`p2p`/`single`/`private`）或群内显式 `@本人` / `@所有人`：`200 ms`（在途请求时 `550 ms`），保持秒回敏捷度。
   - 活跃群聊/话题非 `@` 连发更新：`1200 ms`（在途请求时 `1500 ms`）；连续新消息自动重置计时并取消旧的在途预测，等发言短暂停顿后再出建议。
2. **分段耗时模型 `PredictionStageTimings`**：
   - 记录 `contextMs`（上下文解析）、`visualMs`（视觉截图）、`llmMs`（文本模型推理）、`reactionMs`（独立表情轨）。
   - macOS `TelemetryStore` 通过幂等 `ALTER TABLE` 增量新增 4 列（`context_ms`、`visual_ms`、`llm_ms`、`reaction_ms`），100% 兼容既有 `telemetry.sqlite3`；旧行保持 `NULL` 不拉低均值。
   - 汇总进 `TelemetrySummary`（`avgContextMs` / `avgVisualMs` / `avgLlmMs` / `avgReactionMs`），同步透传给 Neon 离线诊断提示词与策略进化中心指标栏；Windows `TelemetryEvent` 与 `TelemetrySummary` 同构镜像。

### 模块 B：点选后草稿生命周期追踪 & 飞书回车被动感知（`ER-2026-03`）

1. **纯状态机 `DraftAdoptionTracker`**（macOS `Sources/LarkPredictCore/DraftAdoptionTracker.swift`，Windows `windows-mvp/src/StrategyEvolution.cs`）：
   - 仅追踪「填框模式（`shouldSend == false`）」点选后的草稿状态：
     - 粘贴后观测到输入框非空（`sawDraftNonEmpty = true`），若随后草稿被清空且距最近一次 `Enter` 超过 2.5s（且距粘贴超过 0.35s 过滤短暂粘贴抖动），判定为 `.abandoned(eventId)`。
     - 若清空前观测到 `Enter` 发送，判定为 `.likelySent(eventId)`，交由既有对答案核对流程匹配实际发送内容。
     - 切换会话时仅停止前台追踪（因飞书会保留各会话草稿），绝不误判为弃用。
   - `TelemetryStore.recordDraftAbandoned(eventId:)` 仅在 `outcome = 'pending' AND chosen_index IS NOT NULL AND shift_used = 0 AND actual_sent_text IS NULL` 时更新为 `selectedThenAbandoned`（Windows 对应 `selected_then_abandoned`），绝不覆盖已核实发送记录。
2. **macOS 被动监听飞书回车（`HotkeyManager`）**：
   - 当飞书位于前台且按下无修饰键 `Return` / 小键盘 `Enter` 时，触发 `onLarkEnterPressed` 并**始终原样放行事件**（绝不拦截）。
   - 触发后：通知 `DraftAdoptionTracker`、重置当前会话静默计数、取消待发预测与续写并立刻收起过期浮条。
3. **修复 macOS 双轨「仅表情存活」遥测漏记**：
   - 当 Track A 文本轨失败但 Track B 表情水滴仍在屏幕展示且 `activeShownEventId == nil` 时（或 Track B 晚于 Track A 失败后到达时），立即落库 `reaction-only` 展示事件，确保后续关闭/无视/点选可闭环统计。

### 模块 C：5 项跨端可靠性与手感修复

1. **macOS `ClipboardPaster.paste(..., preserveCaret: Bool = false)`**：`Tab` 续写传入 `preserveCaret: true`，禁止回退点击输入框中心坐标，杜绝光标跳回草稿中间。
2. **macOS `TypingContinuationEngine` 支持 OpenRouter + 个人口吻注入**：在 `OpenRouterClient` 新增 `buildContinuationRequestBody` / `parseChatCompletionsContinuationEnvelope` / `predictContinuation`；`PromptBuilder.buildContinuationSystemInstruction` 支持注入 `styleSamples` 与 `chatToneNote`；`TypingContinuationEngine` 按当前 `mainModelProvider` 路由并在缺失 Key 时优雅回退。
3. **macOS `⇧⌘1/2/3` 对齐 Windows `Shift+Alt+1/2/3`**：`HotkeyManager` 同时识别 `⌘1/2/3` 与 `⇧⌘1/2/3`，将 `shiftHeld` 传给 `adoptSuggestion` 经由 `AdoptPolicy.shouldSend` 统一决策（绝不破坏默认安全边界）。
4. **Gemini 4 `MAX_TOKENS` 充裕配额与明确报错（双端）**：
   - 离线策略诊断 `maxOutputTokens` 提升至 `65536`（macOS `GeminiClient` & Windows `LlmClient`），避免 `HIGH` 思考耗尽额度导致截断 JSON。
   - 独立表情轨与短续写 `maxOutputTokens`/`max_tokens` 提升至 `1024`（双端）。
   - 解析响应时显式检测 `finishReason == "MAX_TOKENS"` 并输出可诊断的截断错误（macOS 新增 `GeminiClientError.truncatedMaxTokens`）。

## 3. 安全红线与验证计划

- **安全红线**：默认仍为只填框不直发；`Tab` 续写永不直发；`gemini-4-hydrogen` 强制 `thinkingLevel: "LOW"`；不写入任何个人密钥、内部域名/IP 或真实会话/人员名；不执行 `git push`、Release 发布或外部主机部署。
- **验证方式**：
  1. 新增 macOS 单元测试覆盖 `BurstDebouncePolicy`、`DraftAdoptionTracker`、SQLite 分段耗时迁移/聚合/Neon Prompt、OpenRouter 续写请求与解析、Gemini `65536`/`1024`/`MAX_TOKENS` 处理与 `AdoptPolicy` Shift 矩阵。
  2. 执行 `swift test --disable-sandbox` 与 `swift build --disable-sandbox -c release`。
  3. Windows 同步补齐 `--self-test` 断言并做静态一致性复核（因不操作外部主机，Windows 实机编译留待后续发布前执行）。
  4. 执行改动文件隐私扫描。
