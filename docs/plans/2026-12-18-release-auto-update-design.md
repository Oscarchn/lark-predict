# LarkPredict 双端发版与可控推送更新设计文档

- **日期**：2026-12-18
- **状态**：已定稿，实施中
- **初始统一版本号**：`0.2.0`（根目录新增 `VERSION` 单一真相源）
- **托管源**：`Oscarchn/lark-predict` GitHub Releases（零服务器、零额外费用）
- **交互动效**：日式和纸绘本风全身邮差小熊（复古邮差蓝软帽 + 奶油小外套 + 焦糖棕邮差包）6 姿势纯默片递信 × **信笺三折（Letter Z-Fold）** 展开

---

## 1. 目标与边界

1. **开发者完全控版本**：
   - 统一版本号由根目录 `VERSION` 文件驱动，自动同步到 Windows `AssemblyInfo.cs` / `AppMeta.Version` 与 macOS `Info.plist` `CFBundleShortVersionString` / `AppVersion`。
   - 通过 GitHub Releases 固定入口 `https://github.com/Oscarchn/lark-predict/releases/latest/download/manifest.json` 推送新版本；支持 `paused: true` 急停暂停、通过重新指定 `Latest` 快速撤回、以及 `windows` / `macos` 分端独立控版。
2. **安装者无感接收、自主选择更新（UI 零技术黑话）**：
   - **文案原则**：弹窗和托盘/菜单栏面向普通用户，绝不出现 `SHA-256`、`manifest`、`minSupportedVersion`、`热替换`、`回滚`、`域名白名单`、`Keychain` 等技术术语；只清晰说明「有新版本」「更好用了什么」「点哪里更新」，出错时直接给简单可执行的下一步（技术安全机制全在底层静默执行）。
   - 启动延迟 15 秒 + 每 6 小时静默检查一次；仅在 **Windows 托盘菜单** 与 **macOS 菜单栏** 提供手动「检查更新…」（按用户要求，**不在设置页重复放置检查更新入口**）。
   - **主动递信动效（邮差小熊 × 信笺三折）**：检测到新版本且用户当前未在急促打字时，主动在桌角（Windows 右下角 / macOS 右上角）以**非激活透明浮窗**播放 6 姿势纯默片小剧场（无多余说话气泡）：`① 右侧探头 (peek)` → `② 迈步走出 (walk)` → `③ 翻邮差包掏信 (pull)` → `④ 双手递出折叠和纸短笺 (offer)`；用户点击短笺或小熊后，短笺以 **3 段信笺三折（Letter Z-Fold）** 顺势展开，小熊切换为开心举爪陪看 (`happy`)；点击「稍后再说 / 跳过 / ×」或 14 秒未点击时，信笺反方向折回、收回邮差包，小熊回头挥手走回屏幕右侧 (`leave`)。托盘/菜单栏保留「有新版本 vX.Y.Z」入口可随时再次请出小熊。
   - 每个新版本号最多主动轻提示 1 次；用户可选择「立即更新 / 稍后再说 / 跳过这个版本」（跳过版本持久化在本地 `config.json` 的 `SkippedUpdateVersion` / `skippedUpdateVersion`）。
   - 当本地版本低于 `minSupportedVersion` 时，忽略跳过记录并隐藏「跳过此版本」按钮，给出醒目重要更新提示（但仍由用户点击确认，绝不静默强更）。
3. **双端安装体验（务实可靠）**：
   - **Windows**：App 内一键下载 zip → 强制校验域名白名单与 SHA-256 → 解压新 `LarkPredict.exe` → 启动脱离主进程的 `apply-update.cmd` 等待旧进程退出、备份 `.bak`、覆盖新版并自动重启（失败自动回滚 `.bak`）；100% 保留 `%LOCALAPPDATA%\LarkPredict\` 下的配置、DPAPI 密钥、白名单与策略自进化记录。遇到只读安装目录（如 `Program Files`）时提前检测并优雅回落到「打开下载目录手动替换」。
   - **macOS**：App 内弹出原生更新面板，展示版本号与更新日志，提供「前往 GitHub 下载页」「复制一键升级命令」「跳过此版本」（规避无 Apple Developer ID 付费公证证书带来的 Gatekeeper / TCC 权限陷阱）。

---

## 2. 控制清单规范（`manifest.json`）

```json
{
  "schemaVersion": 1,
  "publishedAt": "2026-12-18T12:00:00Z",
  "paused": false,
  "windows": {
    "version": "0.2.0",
    "minSupportedVersion": "0.1.0",
    "notes": [
      "双轨并发解耦：表情水滴与文本回复各自独立渲染不互等",
      "Windows 支持可选 lark-cli 自动检测引导与一键表情水滴",
      "右上角白名单条支持悬停 160ms 平滑折叠动画"
    ],
    "downloadUrl": "https://github.com/Oscarchn/lark-predict/releases/download/v0.2.0/LarkPredict-Win-v0.2.0.zip",
    "sha256": "<64-char lowercase hex>",
    "sizeBytes": 282624
  },
  "macos": {
    "version": "0.2.0",
    "minSupportedVersion": "0.1.0",
    "notes": [
      "双轨并发解耦：表情水滴与文本回复各自独立渲染不互等"
    ],
    "releaseUrl": "https://github.com/Oscarchn/lark-predict/releases/tag/v0.2.0",
    "downloadUrl": "https://github.com/Oscarchn/lark-predict/releases/download/v0.2.0/LarkPredict-macOS-v0.2.0.zip",
    "sha256": "<64-char lowercase hex>",
    "upgradeCommand": "git -C ~/Projects/lark-predict pull && ./scripts/build_and_install.sh"
  }
}
```

---

## 3. 安全红线与防篡改校验

1. **下载 URL 白名单**：客户端仅允许从 `https://github.com/Oscarchn/lark-predict/` 或 `https://objects.githubusercontent.com/`（HTTPS）下载安装包，拒绝任何非官方或 HTTP 链接。
2. **强制 SHA-256 校验**：Windows 下载 zip 后必须计算 SHA-256 并与 `manifest.json` 严格比对；不匹配立即删除临时文件并向用户报错，绝不解压或执行。
3. **PE 头合法性检查**：解压出的 `LarkPredict.exe` 需非空且前 2 字节为 `MZ`，才允许进入替换流程。
4. **原子备份回滚**：`apply-update.cmd` 替换前将当前 `.exe` 移至 `.bak`，若新文件拷贝失败立即把 `.bak` 移回原位；新进程启动后自动清理残留 `.bak` 与临时目录。
5. **不碰用户数据、不静默自动重启**：全程不修改 `%LOCALAPPDATA%\LarkPredict\` 内既有配置与密钥；永远由用户主动点击确认后才开始下载与替换。

---

## 4. 模块拆解

### 4.1 公共发版工程
- `VERSION`：保存当前统一 SemVer（初始 `0.2.0`）。
- `scripts/release.sh`：
  - 支持 `./scripts/release.sh <version> [--dry-run] [--win-zip <path>] [--mac-zip <path>] [--notes-file <path>]`；
  - 读取/校验 `VERSION`，打包 macOS `.app.zip`（与 Windows `LarkPredict-Win-v<ver>.zip`），计算 SHA-256 与文件大小，生成 `manifest.json`；
  - `--dry-run` 仅在本地 `dist-release/` 产出全部产物供本地验证，非 `--dry-run` 时再通过 `gh release create` 发布。

### 4.2 Windows 端（`windows-mvp/src/`）
- `UpdateChecker.cs`（新增）：
  - `SemVer` 解析与比较（支持 `0.1.0-alpha < 0.1.0 < 0.2.0 < 0.10.0`）；
  - `UpdateManifest` / `PlatformReleaseInfo` / `UpdateCheckOutcome`；
  - `FetchLatestAsync`（复用用户 HTTP 代理、10s 超时、TLS 1.2+）；
  - `IsAllowedDownloadUrl` 域名白名单校验；
  - `DownloadAndVerifyZipAsync`（带进度回调 + SHA-256 强制校验）；
  - `StageAndLaunchUpdater`（检测目录写权限 → 解压校验 `MZ` → 生成 `apply-update.cmd` → 拉起并回调主进程优雅退出）；
  - `CleanupPreviousBackup`（启动时清理上次成功升级残留的 `.bak` 与旧临时目录）。
- `UpdateWindow.cs`（新增）：非激活透明桌角浮窗（`WS_EX_NOACTIVATE`），嵌入 6 组透明邮差小熊立绘实现 `peek → walk → pull → offer → happy → leave` 默片演出 + 3 段和纸信笺三折（Letter Z-Fold）垂展/折回动画 + 应用内进度条与友好错误兜底态。
- `ModelsAndConfig.cs`：`AppMeta.Version` 从编译注入或同步为 `0.2.0`；`AppConfig` 新增 `SkippedUpdateVersion` 与 `LastNotifiedUpdateVersion`。
- `Program.cs`：启动 15 秒后 + 每 6 小时静默检查；托盘菜单新增「检查更新…」与顶部高亮「发现新版本 vX.Y.Z（点击更新）」；`--self-test` 增加 SemVer / paused / skip / minSupported / URL 白名单 / SHA-256 篡改拦截测试。
- `windows-mvp/build_and_deploy_win.sh`：读取根目录 `VERSION` 自动同步并编译 `UpdateChecker.cs`、`UpdateWindow.cs`，按版本号命名 zip（`LarkPredict-Win-v<VERSION>.zip`）。

### 4.3 macOS 端（`Sources/`）
- `Sources/LarkPredictCore/UpdateChecker.swift`（新增）：`SemVer` 比较、`UpdateManifest` 解码、`UpdateCheckService`（URLSession 拉取 `manifest.json`、域名校验、跳过与重要版本判定）。
- `Sources/LarkPredictCore/Models.swift`：`AppConfig` 新增 `skippedUpdateVersion` 与 `lastNotifiedUpdateVersion`。
- `Sources/LarkPredictApp/UpdatePanelView.swift`（新增）：非激活透明右上角 `NSPanel` + SwiftUI 邮差小熊 6 姿势默片递信与 3D `rotation3DEffect` 信笺三折（Letter Z-Fold）展开面板（去下载新版本 / 复制更新命令 / 跳过这个版本 / 稍后再说）。
- `Sources/LarkPredictApp/AppDelegate.swift`：启动 15 秒 + 每 6 小时静默检查；菜单栏新增「检查更新…」与发现新版本时的高亮菜单项。
- `scripts/build_and_install.sh`：读取根目录 `VERSION` 写入 `CFBundleShortVersionString`；同时新增打包外部便携 `.app.zip` 的选项供 `release.sh` 复用。
- `Tests/LarkPredictCoreTests/UpdateCheckerTests.swift`（新增）：完整覆盖 SemVer、paused、skip、minSupported、URL 白名单测试。

---

## 5. 验证计划
1. **macOS**：`swift test --disable-sandbox` 与 `swift build --disable-sandbox -c release` 全绿。
2. **Windows**：`./windows-mvp/build_and_deploy_win.sh verify public` 编译 0 错误 0 警告且 `--self-test` 全过。
3. **本地端到端演练**：用本地静态 HTTP 提供测试 `manifest.json` 演练 Windows 下载 → SHA-256 校验 → 解压替换链路（以及篡改 SHA-256 拒绝场景）。
4. **隐私审计**：确保零内部域名、IP、密钥或用户名残留。
