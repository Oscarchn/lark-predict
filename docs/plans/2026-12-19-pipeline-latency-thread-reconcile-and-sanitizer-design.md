# LarkPredict 迭代设计（第二轮）：审阅修复、链路提速、主群转话题对答案与回复清洗护栏

- **日期**：2026-12-19
- **前提约束**：纯本地工作树迭代与验证；不提交 Git、不覆盖安装、不发版、不修改生产目录状态，不远程连接 Windows 宿主机。

## 1. 上一轮改动审阅结论（3 项细节修复）

1. **端到端总耗时口径统一（Mac + Windows）**：
   - 上一轮 `latency_ms` / `lastLatencyMs` 仍只填了 `llmMs`，导致进化中心展示的「总耗时」小于「读上下文 + 截图 + 生成」之和。
   - **修复**：改为端到端感知耗时 `totalLatencyMs = contextMs + (visualMs ?? 0) + llmMs`（并发截图时取实际等待墙钟时间 `resolveAndVisualMs + llmMs`），`llm_ms` 保持纯模型推理耗时。
2. **macOS `handleLarkEnterPressed` 焦点防护**：
   - 当用户在飞书 `⌘K` 快捷搜索或左侧列表按回车切会话时，`isInputFocused` 为 `false`；原逻辑会误触发取消预测与重置旧会话静默状态。
   - **修复**：仅当输入框聚焦、存在未发草稿或存在活跃点选草稿追踪时才响应回车；同时记录短暂的 `recentSentDraft`（3 秒内同会话精确匹配 AX 末尾消息），避免自己刚发出的气泡立刻触发一次无谓的 `lark-cli` 子进程拉取。
3. **补全 macOS 药丸原生 Tooltip 提示**：
   - 悬停药丸时通过系统原生 `.help(...)` 展示完整回复文本与 `⌘N` / `⇧⌘N` 快捷提示（不增加任何界面元素或视觉噪音）。

## 2. 本轮新增高收益本地改进

### 改进 A：上下文拉取降载与并行截图提速（macOS）
1. **对答案拉取跳过冗余表情接口 (`includeReactions: false`)**：
   - `ContextProvider.fetchRecentMessagesDirect` 被每 30 秒后台对答案循环调用，原默认拉取 50 条历史消息的全部表情，浪费大量飞书 API 配额与子进程时间。改为固定传 `includeReactions: false`（单个来信的表情已在后文独立调用 `fetchMessageReactionsDirect`）。
2. **正常预测按需拉取表情 (`resolveContext(..., includeReactions:)`)**：
   - 当用户关闭表情表态或当前会话策略关闭表情时，直接向 `lark-cli` 传 `--no-reactions`。
3. **未解析会话负缓存（120 秒 TTL）**：
   - 针对机器人/系统通知等无法通过 `+chat-search` / `+chat-list` 解析出 `oc_` 的会话，缓存 120 秒未命中状态（`forceRefresh` 或 `warmChatIdCache` 时自动失效），避免每来一条消息重复启动 2–3 次 `lark-cli` 子进程。
4. **视觉截图与上下文解析并发（Speculative Parallel Capture）**：
   - 当 `visualFallbackEnabled == true` 且预判策略为 `.always` 或（`.onMiss` 且 AX 已检测到图片/卡片）时，用 `async let` 与 `resolveContext` 并发执行 `captureBottomChatJPEG`，将 150–400ms 截图耗时隐藏在上下文拉取时间内；若最终有效策略为 `.off` 则丢弃截图，若拉取 API 后才发现媒体仍保留原有补截路径。

### 改进 B：补齐 `ER-2026-03` 主群转话题（Thread）对答案核对（macOS）
- **根因**：用户在主群看到建议后，常点击该条消息「回复话题」并在子话题内发出回复；主群消息列表不会包含子话题正文，且 `ReconcileMatcher` 原条件 `$0.threadId == nil || $0.threadId == item.threadId` 会拒绝匹配。
- **方案**：
  1. `ReconcileMatcher.match`：当 `item.threadId == nil` 且对应来信 `incoming?.threadId` 非空时，允许匹配属于该 `incoming.threadId` 的本人回复。
  2. `PredictionCoordinator.reconcilePendingNow()`：若主群待核对事件未在主群命中，但来信 `incomingMsg?.threadId` 指向有效话题（`omt_...` / `om_...`），自动拉取该话题最近消息（`includeReactions: false`）并二次运行 `ReconcileMatcher.match`（共享 `consumed` 集合防重复认领）。

### 改进 C：候选回复清洗与去重护栏 `SuggestionSanitizer`（Mac + Windows）
- 新增纯函数模块 `Sources/LarkPredictCore/SuggestionSanitizer.swift`（Windows 镜像至 `LlmClient.cs`）：
  1. 去除包裹引号（`""` / `“”` / `「」` / `''`）、列表编号前缀（`1. ` / `2、` / `- ` / `• `），将多行换行折叠为空格；
  2. 过滤重复及近似重复候选（归一化一致或 Dice/编辑相似度 `>= 0.90`）；
  3. 过滤原样复读对方最后一句来信的回声幻觉（当来信 `>= 6` 字且归一化完全一致时剔除；若全被过滤则安全回退保留清洗后的非空结果，绝不凭空清空）；
  4. 按有效 `maxReplyChars` 实施单行长度上限软截断（优先在句读/空格处收尾），防止偶发长文撑爆浮条；
  5. 标签清洗（去括号、上限 6 字、空值回退 `"回复"`）。

## 3. 验证计划
- macOS：新增单元/回归测试覆盖负缓存、主群转话题 `ReconcileMatcher`、`SuggestionSanitizer`、回车焦点与 `recentSentDraft` 自发去重、并行阶段耗时口径；运行 `swift test --disable-sandbox` 与 `swift build --disable-sandbox -c release`。
- Windows：镜像同步端到端耗时口径与 `SuggestionSanitizer` 并补充 `--self-test` 断言，本机运行 C# 5 静态语法检查与隐私扫描（实机 `csc.exe` 编译与 `--self-test` 待 Windows 宿主机验证）。
