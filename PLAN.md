# 实施计划与阶段拆分（Antigravity Handoff）

本文档为 `lark-predict` 的分阶段开发与验收清单，供 Antigravity 接管执行。

## 技术选型与固定约束

- **语言与工程形态**：Swift（Swift Package Manager + `.app` 打包脚本），运行为 macOS 菜单栏常驻 App。
- **推理模型**：
  - 默认模型：`gemini-4-hydrogen`
  - 端点：`https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen:generateContent`
  - **关键参数**：必须显式传入 `thinkingConfig: { "thinkingLevel": "LOW" }`（该模型默认 `HIGH`，不改会导致预测延迟偏高；且该模型不支持 `MINIMAL`）。
  - 输出格式：强制 `responseMimeType: "application/json"` + `responseSchema`，返回 2–3 条候选回复及简短意图标签（如「确认」「追问」「拉人」）。
  - 备选模型配置项：支持在本地配置切换 `gemini-3.5-flash-lite`（`thinkingLevel: "MINIMAL"`）以追求极致首字延迟。
- **凭证安全**：
  - 运行时通过 macOS Keychain API（`SecItemCopyMatching` 或 `security find-generic-password`）动态读取 Gemini API Key。
  - **严禁**将 API Key 写入代码、配置文件、日志或控制台输出。
- **发送安全**：默认「一键采纳 = 填入输入框，不触发回车发送」。

## Phase 0：本机环境探测（开工第一步）

目标：在写正式 UI 前，确认两个关键前提，避免盲写返工。

1. **探测 Keychain 条目名**
   - 在本机查询包含 `gemini` 关键词的通用密码条目（只读 `svce` / `acct` 元数据，不打印密钥明文），确认 App 读取时使用的 Service Name。
2. **探测 Lark 桌面端 AX 树能力**
   - 写一个极简 Swift / Python 探测脚本，在 Lark 打开任意群聊时检查：
     - 进程 Bundle ID（如 `com.electron.lark` / `com.bytedance.lark` 等实际值）。
     - 窗口主标题与 AX 子树中是否能稳定读出**当前会话名称**（例如 `项目同步群`、`产品评审群`）。
     - 能否直接读到输入框元素的 `AXPosition` / `AXSize`；若 Electron 未完整暴露输入框节点，记录窗口底部相对坐标作为回退锚点。
3. **验证上下文数据源**
   - 检查本地可选 SQLite 缓存库（`inboxSqlitePath`）的表结构，确认能否按会话名快速反查 `chat_id` 并取最近 10–15 条消息；同时验证 `lark-cli --as user` 实时拉取单会话近 15 条消息的命令与耗时。

**Phase 0 产出**：在 `docs/probe-findings.md` 记录实测的 Lark Bundle ID、AX 定位策略、Keychain Service 名和 SQLite/CLI 查询耗时。

## Phase 1：MVP 闭环（悬浮条 + 一键无痕采纳）

目标：不接模型，先用 Mock 建议跑通「悬浮条贴合飞书 + 不抢焦点 + 一键填入输入框」。

- [ ] 初始化 Swift Package（`Package.swift` + `Sources/LarkPredict/`），支持菜单栏图标（启用/暂停、手动触发、打开配置、退出）。
- [ ] 实现辅助功能权限（Accessibility）检测与引导。
- [ ] 实现 `OverlayPanel`（`NSPanel`：`[.nonactivatingPanel, .borderless]`、`level = .floating`）：
  - 监听 `NSWorkspace` 前台应用切换，仅当 Lark 激活时显示，切去其他 App 立即隐藏。
  - 监听 Lark 窗口移动/缩放事件，实时将悬浮条锚定在飞书输入框正上方（优先 AX 输入框坐标，失败则按窗口底部偏移兜底）。
- [ ] 实现 `ClipboardPaster` 一键采纳：
  - 备份当前 `NSPasteboard`（支持还原纯文本/常规类型）→ 写入选中建议 → 确保飞书输入框聚焦 → 通过 `CGEvent` 发送 `⌘V` → 100ms 后恢复原剪贴板。
- [ ] 注册局部/全局快捷键（仅在悬浮条可见且 Lark 在前台时生效）：`⌘1` / `⌘2` / `⌘3` 采纳对应胶囊，`Esc` 隐藏当前悬浮条。

**Phase 1 验收标准**：
- 在飞书任意会话窗口拖动、缩放、切换其他 App 时，悬浮条跟随流畅且不残留。
- 点击胶囊或按 `⌘1` 后，Mock 文本准确落入飞书输入框，飞书焦点不丢失，原剪贴板内容未被破坏，消息不会误发。

## Phase 2：上下文接入 + `gemini-4-hydrogen` 预测引擎

目标：接入真实会话记录与 Gemini 4 Hydrogen，实现切群自动预测与去 AI 味风格对齐。

- [ ] 实现 `ContextProvider`：
  - 监听当前飞书会话变化（带 250ms 防抖）。
  - 优先从本地可选 SQLite 缓存库（`inboxSqlitePath`）按会话名查 `chat_id` 及近 15 条消息；若未命中或最新消息时间戳滞后，再调用 `lark-cli --as user` 实时拉取。
  - 判断最后一条消息发送者：若是本人发送则默认不主动弹出（保留快捷键手动触发）。
- [ ] 实现 `GeminiClient`：
  - 从 Keychain 读取 Gemini API Key。
  - 调用 `gemini-4-hydrogen`（`thinkingLevel: "LOW"`），要求结构化 JSON 输出 3 条回复建议（每条 ≤ 25 字）及 2–4 字意图标签。
  - System Prompt 注入用户角色背景（可读取 `owner_context`）与本人简洁口语风格约束，禁止套话。
  - 统计并记录单次请求首响/总耗时日志（不记录敏感消息原文与密钥）。
- [ ] 实现 `PredictionCache`：按 `(chat_id, last_message_id)` 做内存 LRU 缓存，切回同一会话且无新消息时零延迟命中。
- [ ] 悬浮条增加轻量加载态（骨架/微动效）与刷新按钮，预测失败时静默降级不弹窗打扰。

**Phase 2 验收标准**：
- 切换到他人刚发言的飞书群聊/私聊后，1–2 秒内浮出 3 条贴合语境的简短回复。
- 端到端一键采纳可用，连续切群无重复并发请求堆积（旧请求自动 cancel）。

## Phase 3：多模态兜底、输入续写与常驻部署

目标：覆盖「发图/表格卡片」场景，并做成日常无感自启工具。

- [ ] **视觉兜底（ScreenCaptureKit）**：当最新消息包含图片、`.xlsx`/文档卡片预览，或 `lark-cli` 缓存存在索引延迟导致拿不到最新一句时，截取飞书聊天区底部局部图（裁剪掉敏感水印外围），连同文本上下文一并传给 `gemini-4-hydrogen` 多模态接口。
- [ ] **输入停顿续写（可选开关）**：检测输入框已有未发送草稿且停顿 400ms 时，生成续写补全，按 `Tab` 采纳。
- [ ] **风格微调配置**：本地配置文件 `~/.config/lark-predict/config.json` 支持切换模型（`gemini-4-hydrogen` / `gemini-3.5-flash-lite`）、自定义口吻样本、黑名单群（静音不弹出）与 `⇧+点击直接发送` 开关。
- [ ] **打包与自启**：提供 `scripts/build_and_install.sh` 与 LaunchAgent plist，支持一键编译安装与开机自启。
