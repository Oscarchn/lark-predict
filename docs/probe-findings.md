# Phase 0 环境探测报告 (`lark-predict`)

探测时间：2026-12-06（macOS 27.0 Build 26A428, arm64, Swift 6.4）

## 1. Keychain Gemini API Key 条目

- **目标条目**：
  - `svce`（Service Name）：`LarkPredict.GEMINI_API_KEY`（可在 `config.json` 自定义）
  - `acct`（Account）：`LarkPredict`
- **格式验证**：长度为 53 字符，`AQ.` 前缀（Vertex/Gemini API Key）；其余名为 `gemini` / `Gemini Safe Storage` 的条目为客户端内部 token 或配置数据，非 API Key。
- **鉴权方式实测**：通过 HTTP Header `x-goog-api-key` 传入（禁止放 URL 参数，禁止写入日志或文件）。

## 2. Lark 桌面端进程与 AX 无障碍树

- **进程信息**：
  - Bundle ID：`com.bytedance.macos.feishu`（本地化名称 `Feishu` / `Lark`；代码中同时兼容 `com.bytedance.lark`、`com.electron.lark`）
  - 窗口结构：主窗口 `AXWindow "Feishu"`（忽略无标题辅助小窗）
- **AX 子树结构**：
  - 窗口路径：`AXWindow "Feishu"` → `MultiWebView - messenger:messenger-chat:default` → `AXWebArea "messenger-chat"`
  - **当前会话名称**：`AXWebArea "messenger-chat"` 内首个非空 `AXStaticText` 即为当前群聊/私聊名称（例如 `产品研发讨论群`）。
  - **可见消息流**：聊天区消息发送者、引用回复、正文、`@mention` 文本，以及 `AXImage`（路径包含 `/image?resource_type=image`）或 `[Image]`/`[File]` 占位符均可直接从子树读取。
  - **输入框节点**：直接暴露为 `AXTextArea`，具有 `AXPosition`、`AXSize`、`AXFocused`、`AXValue`、`AXPlaceholderValue`；空值时常含 `\u{200B}`（零宽空格）或前缀 `"Message <会话名>"` / `"发送给 <会话名>"`。
- **悬浮条锚点策略**：
  - **主策略**：读取 `AXTextArea` 的 `AXPosition` / `AXSize`（CoreGraphics 顶左坐标系），转换为 AppKit 底左坐标后锚定在输入框正上方 `10pt`。
  - **兜底策略**：若未取到有效 `AXTextArea` 坐标，则按 Lark 主窗口矩形底部右侧区域兜底：`x = win.minX + max(320, win.width * 0.28)`，`bottom = win.maxY - 140`（CG 顶左坐标）。

## 3. 上下文数据源与耗时实测

### 3.1 本地 SQLite（可选 `inboxSqlitePath`）

- **核心表**：
  - `messages`（17,124 行，覆盖 136 个会话）：`id, chat_id, payload, created_at`；`payload` 为 JSON，含 `id, chat_id, chat_name, chat_type, sender_id, sender_name, sender_type, type, text, created_at`。
  - `context_cache`（2,831 行）：同结构 JSON `payload`。
  - `profiles`（104 行）：含 `chat_id` 与 `data`（JSON，含 `purpose`、`mode`、`owner_role`）。
- **时效性观察**：当前库内最新消息时间为 `2026-11-04 23:19:00`，说明后台同步服务当前未写入最新消息。因此 SQLite 适合做**毫秒级 `chat_name -> chat_id` 反查**与**60 秒内新鲜缓存命中**，过期时自动回退至 `lark-cli --as user` 与实时 AX 可见消息。

### 3.2 本人信息（可选 `feishuConfigPath`）

- `self_id`: `ou_example_owner_id`
- `self_name`: `Alex Chen (陈明)`
- `self_aliases`: `["Alex Chen", "陈明", "Alex"]`
- `owner_context`: 产品经理职责摘要（用于注入 Gemini System Prompt）。

### 3.3 `lark-cli --as user` 实时拉取

- **环境要求**：必须剔除 `http_proxy` / `https_proxy` / `all_proxy` 环境变量，并设置 `LARKSUITE_CLI_NO_UPDATE_NOTIFIER=1`、`LARKSUITE_CLI_NO_SKILLS_NOTIFIER=1`。
- **实测耗时**：
  - `lark-cli im +chat-search --query "<会话名>" --as user --format json`：**1,159 ms**（返回 `data.chats[]` 含 `chat_id`）。
  - `lark-cli im +chat-messages-list --chat-id <chat_id> --order desc --page-size 15 --no-reactions --as user --format json`：**818 ms**（返回最近 15 条消息）。

## 4. Gemini 模型端点实测

- **`gemini-4-hydrogen`**（`thinkingConfig: { "thinkingLevel": "LOW" }`, `responseMimeType: "application/json"`, `responseSchema`）：
  - HTTP 200，端到端耗时 **5,532–5,650 ms**（`thoughtsTokenCount ≈ 450–487`），稳定输出结构化 JSON 建议。
  - 注意：必须显式设置 `thinkingLevel: "LOW"`（不支持 `MINIMAL`）。
- **`gemini-3.5-flash-lite`**（`thinkingConfig: { "thinkingLevel": "MINIMAL" }`）：
  - HTTP 200，端到端耗时 **1,788 ms**（`thoughtsTokenCount = 0`），适合输入停顿续写与极速切换档位。

## 5. 签名与沙盒构建说明

- 无 Apple Developer 签名证书时可使用本地自签证书或 ad-hoc 签名：`codesign --force --deep -s - --identifier com.oscarchn.lark-predict`。
- 沙盒内执行 `swift test` / `swift build` 时需指定 `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache`。

## 6. 聊天区底部几何实测（2026-12-10，浮窗防遮挡用）

- **Mac**（窗口 1865×1095pt，Retina 像素扫描 + AX 对照）：
  - 输入框盒子高 48pt；`AXTextArea` 顶 = 盒子顶 + 13pt（高 22pt）。
  - 最后一个气泡底 → 盒子顶 = 19pt（两个会话样本：19 / ≈20）；即「末条气泡底 → 输入文字区顶」≈ 32pt。
  - 盒子底 → 窗口底 = 28pt（其中 web area 内 22pt），右下角有一行 11pt 提示小字。
- **Windows**（Windows 11 测试机，150% 缩放，复核 12-08 的 `probe-report.txt`）：输入框文字顶距聊天文档底 85px ≈ 57 DIP（Mac 同为 57pt）；末条文字底 → 输入文字顶 67px ≈ 44.7 DIP（Mac 44pt）。结论：两端在 DIP 级布局一致。
- **改造前的遮挡量**：Mac 可见胶囊（高 35）底 = 盒子顶 + 3 → 压住末条气泡约 13pt；Windows 可见外壳（高约 45，按 WPF 布局推算、未截图实测）底 = 盒子顶 − 9 → 压住约 35 DIP。
- **样本局限**：Mac 仅 2 个会话、Windows 仅 1 份历史探测；未覆盖话题侧栏、展开式输入框、引用回复条。
- 可点对比 Demo：`docs/demos/overlay-placement/index.html`（按以上数字绘制）。

### 6.1 A 方案（瘦身贴缝）实施记录（2026-12-10，用户已选定）

- 统一锚点语义：两端输入元素顶 = 输入文字行顶 T = 盒子顶 + 13；末条气泡底 ≈ T − 32。目标：胶囊/外壳可视底边落在 T − 3（Mac）/ T − 2（Windows），即压进盒子上padding条但不碰文字行；高度压到 ~24 / ~26，顶边与气泡底留 4–7pt 净空。
- **Mac**：不改 `computeOverlayFrame` 数学——外层 SwiftUI 呼吸 padding 由 10 改为「横向 10 / 纵向 3」，各状态胶囊内部 padding 同步压缩（实测面板高 28pt = 胶囊 22 + 边距 6），`panelBreathingMargin` 10→3 保持净偏移 0 → 面板底边恰好 = T，悬空窗框不侵入输入行、不吞点击。`overlayVerticalOffset` 默认 10→3（语义不变：胶囊底边距 T 的距离；安装脚本迁移旧模板值 10→3）。`OverlayPanelController` 最小面板高 58→30。
- **Windows**：外壳 padding (12,7)→(6,1.5)、建议项 (8,5,11,5)→(6,0.5,9,0.5)、工具壳 4→1、圆钮 26→20、阴影 BlurRadius 11→5 / Depth 2→1；定位 `targetTop = InputTop − barH + 4`（窗底 = T + 4，其中 6 DIP 透明边距在 WPF 分层窗里 alpha=0 可穿透点击；可视壳底 = T − 2），fallback barH 44→38。
- **验证**：Mac mock 实测面板 28pt 高（CGWindowList）；Windows 运行时 barH 与 InputHeight 靠 `Overlay pos` 日志（本次新增、按值去重）回读确认——关键项已确认：12-08 `probe-report.txt` 中输入元素高 33px@150% = 22 DIP（值=占位文本的 Custom 控件），即 Windows 锚点 = 文字行顶 T，与 Mac 一致，定位数学成立。运行时 barH 由日志自记录，待用户回到机器后自然触发即可核对。
