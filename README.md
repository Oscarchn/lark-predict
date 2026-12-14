# Lark Predict (`lark-predict`)

macOS 飞书（Lark）桌面端的**类 ChatGPT 预测回复助手**：根据当前打开的飞书会话上下文，实时在飞书输入框正上方浮出 2–3 条短回复建议，支持点击或快捷键一键无痕采纳（默认仅填入输入框，不自动发送）。

## 项目背景与复用资产

本机已具备完整前置条件，无需重走飞书开放平台审批：

- **目标客户端**：macOS 企业版 Lark 桌面端（Electron 架构）。
- **Swift 原生桌面端范式**：采用 Swift Package + 菜单栏 App + LaunchAgent 打包部署方式。
- **飞书个人态上下文**：通过 `lark-cli --as user`（环境变量 `LARKSUITE_CLI_NO_UPDATE_NOTIFIER=1`）实时拉取近期单聊/群聊消息，也可在配置中可选接入本地缓存库与 `owner_context`。
- **模型推理**：使用本机 macOS Keychain 中已存储的 Gemini API Key，默认调用 **`gemini-4-hydrogen`**（显式设置 `thinking_level = "LOW"` 以兼顾速度与多模态理解力），并保留模型配置项以便随时切换至 `gemini-3.5-flash-lite`。

## 核心交互设计

1. **无感悬浮条（`NSPanel`）**
   - 仅当 Lark 位于前台且处于聊天窗口时显示，锚定在飞书输入框正上方。
   - 使用 `.nonactivatingPanel` + `.borderless` + `.floating`，点击建议胶囊时**不抢夺飞书窗口焦点**。
2. **2–3 条差异化短回复胶囊**
   - 切群/切会话且最后一条消息非本人发送时，先检查展示条件；缓存命中和实时预测都遵守同一条消息的展示上限。
   - 风格贴近本人日常简洁口语（避免模板腔与过度客套），每条默认 ≤ 25 字。
3. **一键采纳（安全默认）**
   - 支持点击胶囊或全局热键 `⌘1` / `⌘2` / `⌘3` 采纳。
   - 默认**仅填入飞书输入框不自动发送**，采用「备份剪贴板 → 写入建议 → 确认输入框聚焦并发送 `⌘V` → 延迟 100ms 还原剪贴板」的无痕注入方式。
   - 设置里的「选中建议后」可选择「填入输入框，我自己按 Enter」（默认）或「立即发送」。立即发送时点击胶囊或按 `⌘1` / `⌘2` / `⌘3` 会在粘贴后发出，`⇧+点击` 表示这一次只填入；发送前会核对输入框内容，已有草稿、读不到输入框或状态不一致时不会自动发送。「允许 ⇧+点击直接发送」仍是填入模式下的可选项。

## 阶段总览

完整任务拆解与验收标准见 [`PLAN.md`](./PLAN.md)：

- **Phase 0（环境与权限探测）**：探测本机 Lark 的 AX 无障碍树结构（会话名、输入框坐标）与 Keychain 中 Gemini API Key 的 Service 名。
- **Phase 1（MVP 闭环：悬浮条 + 一键粘贴）**：搭建 Swift 菜单栏 App，实现无焦点悬浮胶囊跟随飞书输入框定位 + 无痕粘贴写入。
- **Phase 2（上下文接入 + Hydrogen 预测）**：接通本地 SQLite / `lark-cli` 会话上下文与 `gemini-4-hydrogen (thinking_level=LOW)`，实现切群预测、风格对齐、LRU 缓存与快捷键采纳。
- **Phase 3（多模态兜底 + 体验打磨）**：支持聊天区底部局部截图兜底（看懂图片/表格卡片）、输入停顿续写（Tab 采纳）、以及打包为 LaunchAgent 自启应用。

## 目录约定

- `PLAN.md`：分阶段实施计划、接口参数与验收清单（Antigravity 接管入口）。
- `CLAUDE.md`：Agent 协作与安全红线。
- `docs/probe-findings.md`：Phase 0 本机环境探测结论（Lark AX 结构、Keychain、SQLite/`lark-cli`、Gemini 端点实测）。

## 安装与日常命令

```bash
./scripts/build_and_install.sh   # 运行测试、编译打包、签名并安装到 ~/Applications/LarkPredict.app 与 LaunchAgent
```

常用 CLI（`~/.local/bin/lark-predict`）：

```bash
lark-predict status              # 查看运行状态、权限、白名单与上次耗时
lark-predict allow               # 将当前飞书正在看的会话一键加入白名单
lark-predict allow "群名关键词"   # 手动将指定会话加入白名单
lark-predict disallow "群名关键词" # 从白名单移出（不带参数移出当前会话）
lark-predict whitelist list      # 查看白名单开关与允许列表（on/off 可切换）
lark-predict open                # 打开偏好设置窗口
lark-predict trigger             # 立即对当前飞书会话触发一次预测
lark-predict mock on             # 开启 Mock 演示模式（不调用模型，用于测试浮条与无痕粘贴）
lark-predict mock off            # 关闭 Mock 演示模式
lark-predict restart             # 重启后台服务
lark-predict stop                # 停止后台服务（手动退出后不会自动拉起）
lark-predict metrics             # 查看核实命中率、长文隔离和分版本成绩单 JSON
lark-predict evolve              # 立刻触发 Gemini 4 Neon 离线体检诊断
lark-predict evolution           # 查看历史策略进化记录与待审批提案
lark-predict evolution-open      # 打开「策略进化中心」窗口
lark-predict rollback            # 一键回滚到上一版策略参数
lark-predict logs                # 查看运行日志（不含密钥与消息原文）
```

> **默认开启白名单防浪费（`whitelistOnly: true`）**：初始白名单为空时不会调用 Gemini API 或 `lark-cli`，0 Token 消耗。在飞书切到目标群后，可直接在菜单栏点「允许『群名』使用预测」，或在设置页 / CLI 加入白名单。
>
### 策略自进化闭环（Gemini 4 Neon，仅 Mac）

- **少打扰**：同一会话或话题的同一条来信最多自动弹两次，按 `Esc` 或关闭后切回来也不重弹。话题遵守父群的「仅 @ 我」设置，缓存和秒出也不例外。`⌃⌥P` 可手动唤起，仍遵守白名单和静音设置。
- **自动安静**：群里连续关闭 2 次或无视 4 次后，只在被 @ 时自动弹。话题计入父群，私聊不计。采纳、本人发言、手动触发、被 @ 或满 12 小时后恢复。计数和展示上限只在内存，重启清零。策略可调整 `quietAfterDismisses`（1–5）、`quietAfterIgnores`（2–10），全局或单群可关闭 `quietModeEnabled`。
- **真实核对**：约 90 秒后开始找实发消息，每条实发只计一次。点选未找到实发会重查，最后一次展示满 300 秒仍未找到则记「点选未核实」，不算命中或没回复。长文、图片、表情单独统计。首次升级旧库时，重分类前在遥测库同目录生成 `telemetry.backup-YYYYMMDD.sqlite3`。
- **版本成绩单**：进化中心和 `lark-predict metrics` 的 `versionScoreboard` 按版本统计近 14 天的已核对展示、没回复率、核实命中、采纳率、未核实点选及各类拦截。每版与最近可评估的旧版对比；主模型不同不比较。采纳率升、没回复率降是改善方向，指标冲突时记持平。核实命中率下降超过 10 个百分点才提示回滚。
- **体检门槛**：当前版本有 20 条域内短句或 60 次已核对展示即可评估（`evolutionMinInScopePerVersion`、`evolutionMinImpressionsPerVersion`）。没有待审批提案、上次自动体检已过 20 小时才自动跑。生效满 7 天且已有 10 次已核对展示也可体检。手动体检不限，样本不足时仅供参考。
- **批准前看实际改动**：Neon 只做离线诊断。A 类提案展示「字段：旧值 → 新值｜原因」，剔除无变化项；清单与补丁不一致时自动修复一次，仍无效则不能批准。旧提案保留文字提醒。B 类工程需求写入 `docs/strategy-proposals/backlog.md`，不自动修改代码或发送回复。

快捷键（仅在飞书前台且浮条显示时生效）：`⌘1` / `⌘2` / `⌘3` 无痕填入输入框，`Esc` 隐藏，`⌃⌥P` 手动触发当前会话预测，`Tab` 采纳输入停顿续写。
