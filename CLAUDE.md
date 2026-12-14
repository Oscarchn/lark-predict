# CLAUDE.md (`lark-predict`)

本文件约束 `lark-predict` 项目的开发与交接规范。

## 项目目标

构建 macOS 飞书（Lark）桌面端的原生 Swift 悬浮预测回复助手：基于当前会话上下文调用 `gemini-4-hydrogen` 生成 2–3 条短回复建议，支持点击或 `⌘1/⌘2/⌘3` 一键无痕填入飞书输入框。

## 接手顺序

1. 先读 `README.md` 和 `PLAN.md`。
2. 严格按 `Phase 0 → Phase 1 → Phase 2 → Phase 3` 推进，每个 Phase 完成并实机验证后再进入下一阶段。
3. Swift 工程结构、签名、打包与 LaunchAgent 部署见 `scripts/build_and_install.sh`。

## 关键红线

- **严禁泄露密钥**：Gemini API Key 仅在运行时从 macOS Keychain 读取，禁止写入任何文件、日志、环境变量回显或 Git 提交。
- **严禁默认自动发送**：一键采纳默认只做「无痕粘贴进飞书输入框」，由用户自己按 `Enter` 发送。
- **模型思考档位**：调用 `gemini-4-hydrogen` 时必须显式指定 `thinkingLevel: "LOW"`（避免默认 `HIGH` 拖慢预测响应；且不要传不支持的 `MINIMAL`）。
- **与用户的沟通方式**：简洁直接、ELI5 风格、不堆砌冗长技术术语。

## 验证命令

- Mac 单测 / 编译：`export TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache` 后 `swift test --disable-sandbox`、`swift build --disable-sandbox`。
- Windows 只编译 + 冷启动自检（**不会**杀掉正在运行的 `LarkPredict.exe`）：`./windows-mvp/build_and_deploy_win.sh verify`。`build` / `deploy` / `package` 模式都会先杀进程再换二进制。
- 「立即发送」相关改动不要在用户的真实飞书会话里做端到端自测（会真的发出消息）。
