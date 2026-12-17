# LarkPredict Mac & Windows 能力对齐与表情/文本双轨解耦设计

- **日期**：2026-12-17
- **目标**：
  1. 将 Mac 与 Windows 的核心体验与策略自进化能力全面对齐（含 Windows 补齐 `Tab` 停顿续写与 12-14 策略自进化完整闭环）。
  2. 将飞书「表情水滴」开放给 Windows（通过 Setup/Onboarding 自动检测与引导接入可选 `lark-cli`，不装/不选则自动隐藏水滴），并在双端实现**表情与文本候选完全解耦并发**，快的先上屏、慢的后补齐，互不阻塞、互不取消。

---

## 1. 表情与文本「双轨解耦并发」架构（Mac + Windows 统一）

### 1.1 核心契约
- **请求解耦**：
  - **文本通道（Track A）**：只负责生成 2–3 条短回复建议，主文本 Prompt 不再夹带表情推荐字段，降低 Prompt 复杂度与输出 Token。
  - **表情通道（Track B）**：独立并发请求，只负责从候选池（群/话题 28 个工作安全表情、私聊 42 个精选表情，叠加同事已点的 182 官方安全跟队表情）选出 Top-2 表情。
  - **零互等、零互杀**：两条任务独立生命周期、独立缓存、独立错误处理。删掉 Mac 原先「文本先返回时硬等 650ms 并取消表情任务」的耦合逻辑。
- **渲染解耦（先到先显 + 防跳动占位）**：
  - 浮条采用双轨组合状态：`textTrack`（`idle | loading | ready([ReplySuggestion], usedVisual) | failed`）与 `reactionTrack`（`disabled | loading | ready([ReactionSuggestion]) | failed`）。
  - 浮条结构保持 `[水滴区] [文字药丸区] [刷新/关闭]`：
    - 表情先到、文本仍在跑 → 左侧立刻亮出可点击水滴，右侧显示思考指示；文本到达后原地切换为 3 条药丸。
    - 文本先到、表情仍在跑 → 右侧立刻亮出可点击/快捷键采纳的文字药丸，左侧保留固定宽度迷你呼吸占位（防表情后到时把文字药丸往右推引发误点）；表情到达原地亮出，若表情为空/失败则收起占位。
    - 任一通道失败仅收起该侧，另一通道保持可用；仅当两侧均无内容且均非加载态时隐藏浮条。
    - 切换会话或用户主动采纳/关闭/输入时，同时取消当前 generation 的两条在途任务。

### 1.2 模型路由策略
- **Mac 端**：
  - 文本通道：沿用配置的主模型（`gemini-4-hydrogen`、`gemini-3.5-flash-lite` 或 OpenRouter 模型）。
  - 表情通道：开启 `decisionFastReactionsEnabled` 且 Gemini Key 可用时，默认走 `gemini-decision-1`（`/v1beta/decisions`）；关闭 Decision 或使用非 Gemini 主模型且无 Gemini Key 时，走同款独立轻量 JSON 表情匹配接口（低思考强度、极短输出）。
- **Windows 端**：
  - 所有供应商统一走**轻量 JSON 表情匹配接口**（OpenAI 兼容接口 & Gemini 通用接口，压低/关闭思考强度，短输出，无需依赖 `gemini-decision-1`）。
  - 默认复用当前已配快模型，在设置页高级区提供可选「表情匹配模型」覆盖项（留空即跟随主模型）。

---

## 2. Windows 可选 `lark-cli` 自动检测、安装引导与增强链路

### 2.1 Setup & Onboarding 三态引导
在 `OnboardingWindow`（首次引导）与 `SetupWindow`（日常设置）内置「飞书增强连接（`lark-cli` · 可选）」卡片，后台异步检测本机 `lark-cli` 可执行文件与 `lark-cli auth status --json --verify`（注入 `LARKSUITE_CLI_NO_UPDATE_NOTIFIER=1`、`LARKSUITE_CLI_NO_SKILLS_NOTIFIER=1`）：

1. **已安装且已登录（User 态就绪）**：展示已登录飞书名，提供开关「连接 `lark-cli`（提升聊天上下文准确度并解锁一键表情水滴）」；用户可自由关闭（关闭即隐藏水滴，走纯 UIA8）。
2. **已安装但未配置 / 未登录**：
   - 未初始化应用配置 → 提供按钮拉起终端执行 `lark-cli config init --new`。
   - 未登录用户态 → 执行 `lark-cli auth login --domain im --no-wait --json`（最小权限 `im` 域），展示/打开授权链接并后台轮询完成授权，完成后自动点亮绿灯。
3. **未安装 `lark-cli`**：
   - 自动检测 `npm`：存在则提供「一键安装 `lark-cli`」（可见终端执行 `npm install -g @larksuite/cli`）；不存在则提供 Node.js 下载入口 + 一键复制安装命令 +「重新检测」。
4. **随时可跳过**：任何状态均可选择「暂不使用 / 跳过」，纯 UIA8 照常运行文字预测与自进化，彻底隐藏表情水滴。

### 2.2 增强运行链路（零回归 83ms 速度）
- **UIA8 仍为首触发**：切群立即由 83ms UIA8 驱动，绝不因 `lark-cli` 网络拉取阻塞首帧。
- **持久化会话映射缓存**：`%LOCALAPPDATA%\LarkPredict\chat-id-cache.json`，沿用 Mac 验证过的私聊 `--sort active_time` 翻页与严禁多人名 `contains` 错绑规则。
- **表情水滴闭环**：通过 `lark-cli` 获取当前会话/话题末条非本人消息的 `om_...` message_id 与同事已点表情列表（182 官方码识别跟队 + 42 精选群/私聊分流）；点击水滴调 `lark-cli im reactions create --as user`，浮条展示 `已表态 👍｜撤销` 3 秒（点击撤销调 `reactions delete`）。
- **上下文增强与静默兜底**：补齐屏幕外被图片/卡片顶出的历史消息、话题上下文与准确 `@` 识别；单次超时或登录失效时静默降回纯 UIA8，不影响文字建议，并在设置页提示重新登录。

---

## 3. Windows 补齐 Mac 完整能力

### 3.1 打字停顿 `Tab` 续写
- 复用 `GlobalInputHook` 键盘事件 + `FeishuUiaReader.ExtractUnsentDraft`：飞书前台停止打字约 `400ms`（可配）且输入框已有 ≥ 2 字未发草稿时，发起轻量续写请求。
- 浮条切为单条 `Tab 续写：…` 胶囊；按 `Tab` 或点击无痕粘贴补全，**严禁自动发送**；继续敲字或 `Esc` 立即取消。

### 3.2 策略自进化完整版对齐
- **统一门控（`ImpressionGate` + `ChatQuietTracker`）**：
  - 同会话/话题的同一来信最多自动弹 2 次；按 `Esc`/关闭后切回来也不重弹（手动 `Ctrl+Alt+P` 不受限）。
  - 群/话题连续关闭 2 次或无视 4 次自动安静（最长 12 小时，采纳/本人发言/被 @/手动触发即恢复；支持全局与单群开关 `QuietModeEnabled`）。
  - 实时预测与缓存共用门控，记录 `gateCounts`（`messageCap` / `dismissedMessage` / `groupQuiet` / `cooldown` / `groupUnlessMentioned`）。
- **遥测去重、一对一核对与分版本成绩单**：
  - 一条实发消息仅核销一次，重复归因记 `superseded`；点选未核实实发单列 `selectedUnverified`，不计入虚高命中；新增表情水滴采纳/撤销统计。
  - `EvolutionCenterWindow` 新增近 14 天分版本成绩单（同主模型对比，采纳率升 & 没回复率降为改善，命中率降 > 10pp 提示回滚）。
  - 自动体检门槛对齐：当前版本满 20 条域内短句或 60 次已核对展示（或生效满 7 天且 ≥ 10 次已核对展示）、无待批提案且距上次自动体检 ≥ 20 小时。
- **防漏改 / 防清空护栏**：
  - 专家模型输出改为原子改动数组（`globalEdits` + `chatEdits`），确定性组装 `PolicyPatch` 与逐条「字段：旧值 → 新值｜原因」。
  - 空列表 `[]` 保留原规则不清空；清单与补丁不一致时自动返工 1 次，仍不一致则锁定禁止批准。

---

## 4. 验证计划
- **Mac 端**：补充双轨解耦、零阻塞、单边容错与主 Prompt 无表情耦合单元测试；执行 `swift test --disable-sandbox` 与 `swift build --disable-sandbox -c release`。
- **Windows 端**：在 `--self-test` 中覆盖双轨状态机、182/42 表情池、统一门控/自动安静、一对一核对/版本成绩单、原子改动数组与空列表护栏、`Tab` 续写防自动发送、`lark-cli` 检测与解析；通过 `./windows-mvp/build_and_deploy_win.sh verify` 在 Windows 测试机做隔离编译与冷启动自检（不停止现网运行进程，绝不在真实飞书会话自动发消息）。
