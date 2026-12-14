# LarkPredict Windows Alpha v0.1 打包与产品化设计

- **日期**：2026-12-09
- **目标**：在不改动 macOS 版一行代码的前提下，将 `windows-mvp` 从个人测试版升级为可交付公司同事试用的 **Windows Alpha v0.1 绿色便携包**。

## 1. 已确认的产品决策

1. **AI 模型接入（最大转化卡点）**
   - 内置可选的 **`企业内部 AI 网关（推荐）`** 预设（默认占位地址 `https://internal-ai-gateway.example.com/openai/v1`，默认实时快模型 `deepseek-v4.1-flash`，策略体检专家默认复用同一把 Key + `qwen4-max`）。
   - 该内网预设通过编译宏 `INTERNAL_ALPHA` 隔离；保留 DeepSeek / 豆包 / 通义千问 / Gemini / OpenAI / Kimi / OpenRouter / 自定义接口，后续对外发公版时去掉宏即可 0 残留。
2. **交付形态（零外部说明书）**
   - **极简绿色便携 `.zip` 包**（`LarkPredict-Win-v0.1-alpha.zip`），压缩包内**仅包含唯一的 `LarkPredict.exe`**（嵌入多尺寸「探头白熊」`.ico` 图标与版本元数据，彻底取消外部 `使用说明.html`）。
3. **首次打开：3 步直达可用态的 In-App Landing（`OnboardingWindow.cs`）**
   - 遵循 **Washi Bauhaus（和纸墨迹）** 视觉规范、无顶部 tip 标签、留白克制原则：
     - **01 欢迎与安心承诺**：探头白熊 + 一句话介绍 + 3 条细线隐私承诺 + `先开演示模式试手感` / `开始配置 →`。
     - **02 连接模型（验证与下一步合一）**：默认预置内网网关，粘 Key 后一键「验证并继续」测通自动滑入下一步；模型名/地址/代理折叠在轻入口下。
     - **03 实时侦测飞书并直接激活**：在 Landing 页内后台实时识别已打开的飞书窗口，自动预勾当前会话（或一键切换全量会话生效）、选填飞书名/风格、默认开启免管理员开机自启，并以 1 行极简快捷键条替代说明书；点「完成并开始使用」后自动切回飞书并立刻进入可用态。
   - 走完首次引导后，日常设置收敛至精简 `SetupWindow`（含折叠高级区、策略自进化、脱敏诊断复制与一键清数据退出）。
4. **Alpha 防呆、隐私与反馈闭环**
   - **重复双击唤醒**：通过命名 `EventWaitHandle` 将第二次双击 `.exe` 转为唤醒已有后台实例并打开设置窗，避免新人误以为“点不开”。
   - **首次保存引导**：保存后若白名单为空，温和托盘气泡提示去飞书右上角点 `＋ 加白名单`。
   - **免管理员开机自启**：写入/删除当前用户 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`。
   - **一键复制脱敏诊断**：复制版本、OS/DPI、配置概览与最近 25 行脱敏日志（严禁含聊天内容与 API Key），方便同事粘飞书反馈。
   - **一键清空本机数据并退出**：二次确认后清理配置、DPAPI 密钥、自进化记录与自启注册表项，删除 `.exe` 即 0 残留。

## 2. 数据目录兼容策略

- 新同事使用干净目录 `%LOCALAPPDATA%\LarkPredict\`。
- 首次启动若 `%LOCALAPPDATA%\LarkPredict\config.json` 不存在、但旧目录 `%LOCALAPPDATA%\LarkPredictMVP\config.json` 存在，自动无损迁移旧配置、DPAPI 密钥与策略（保持原 DPAPI `Entropy` 不变），保障开发者本机零损失平滑升级。
- 支持 `--data-dir <path>` CLI 参数，用于在不污染本机真实配置的前提下做全新同事冷启动自检。

## 3. 验证与验收标准

1. `csc.exe`（.NET Framework 4.x x64，零外部运行时依赖）0 错误 0 警告编译产出单文件 `LarkPredict.exe`。
2. 核验 `LarkPredict.exe` 文件版本元数据、多尺寸「探头白熊」图标资源内嵌完整。
3. 在 Windows 测试机 Session 1 执行两组 `--self-test`：
   - **全新用户冷启动模拟（`--data-dir <temp>`）**：验证默认选中预设、DPAPI 加密往返、脱敏诊断零密钥泄露、小作文隔离与 35 字硬护栏、开机自启开关 API、实机飞书 UIA8 读取全部通过。
   - **开发者本机升级验证**：验证开发者测试机既有密钥、模型与白名单完整保留且后台正常运行。
4. 审计最终 `LarkPredict-Win-v0.1-alpha.zip`：仅含 `LarkPredict.exe` + `使用说明.html`，无任何密钥、日志或个人隐私残留。
