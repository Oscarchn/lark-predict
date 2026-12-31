# macOS 应用内一键更新与跨版本防双开设计

- **日期**：2026-12-21
- **状态**：已确认，实施中
- **背景**：
  1. macOS 端点击「去下载新版本」目前仅跳转 GitHub Release 页面手动下载，未对齐 Windows 端的应用内下载、校验、替换与自动重启体验。
  2. 老版本与新版本安装在不同的应用程序目录或使用不同历史 Bundle ID 时，原有 `NSRunningApplication.runningApplications(withBundleIdentifier:)` 单开检测互相识别不到，且发现已有实例时让新版自行退出而非接管老版，导致系统中出现两个版本同时运行。

---

## 1. 目标与边界

1. **macOS 应用内闭环更新（与 Windows 体验一致）**：
   - 用户点击邮差小熊短笺里的「立即更新」后，卡片内直接展示进度条：下载 zip → 校验重定向域名白名单与 SHA-256 → 解压并验证 Mach-O 与版本 → 去除隔离属性 → 自动沿用本机持久化签名证书重签以保留辅助功能/录屏权限 → 脱离主进程执行原子替换与重启。
   - 不展示终端命令、不展示 `SHA-256`/`manifest`/`TCC` 等技术黑话；权限不足或不可写目录时优雅回退为「打开已下载的新版文件夹」。
2. **彻底根治双开与新版覆盖接管**：
   - 使用 OS 级 `flock` 共享锁文件（`~/.config/lark-predict/instance.lock`，记录 PID/版本/路径/控制端口）+ 跨 Bundle ID 的 `LarkPredict` 进程发现。
   - **新版接管老版**：启动时若检测到更老版本正在运行，礼貌触发其正常退出（`POST /quit` + `NSRunningApplication.terminate()`，退出码 `0` 避免 `launchd` 自动拉起），等待锁释放后由新版接管。
   - **同版/旧版唤醒已有**：若运行中的版本大于等于自身，唤醒已有实例设置页（`POST /open` + 分布式通知）并静默退出。
   - **安装脚本去重**：`build_and_install.sh` 安装前自动清理指向同一 `LarkPredict.app` 的旧标签 LaunchAgent，避免双自启。

---

## 2. 模块拆解

### 2.1 `Sources/LarkPredictCore/UpdateChecker.swift`
- `PlatformReleaseInfo` 新增 `preferredDownloadURLString` 与 `canAutoUpdate(allowLocalDev:)`（校验 `downloadUrl` 白名单与 64 位 SHA-256）。
- `evaluate()` 强制校验已提供的 `downloadUrl` 与 `releaseUrl` 均在允许的 HTTPS 域名白名单内。

### 2.2 `Sources/LarkPredictCore/MacAppUpdater.swift`（新增）
- `UpdateInstallOutcome`：`launchedHotSwap` / `needsManualReplace` / `fallbackFolderPath` / `friendlyMessage`。
- `MacUpdateError`：面向普通用户的纯中文友好错误文案。
- `resolveInstallTarget(bundleURL:)`：优先原地替换当前 `.app`；若运行在只读卷或 App Translocation，则目标转向 `~/Applications/LarkPredict.app`；替换前实测目录写权限。
- `downloadAndVerifyZip(...)`：`URLSession` 流式下载 + `willPerformHTTPRedirection` 每跳白名单校验 + `CryptoKit.SHA256` 严格核验 + 进度回调（`5% → 86%`）。
- `extractAndValidateApp(zipURL:expectedVersion:)`：`/usr/bin/ditto -x -k` 解压、校验 `Info.plist` 版本与可执行文件 Mach-O 魔数、清除 `com.apple.quarantine`。
- `reSignForTCCPreservation(appURL:)`：优先沿用 `~/.config/lark-predict/signing/lark-predict-signing.keychain-db` 对新版重签（保持 Designated Requirement 一致，不丢辅助功能/录屏权限）；首次无证书时尝试静默创建，失败则安全保留原 ad-hoc 签名并校验 `codesign --verify --deep --strict`。
- `buildSwapShellScript(...)` & `stageAndLaunchUpdater(...)`：生成独立 `apply-update.sh`，等待旧 PID 退出、卸载并同步指向该 App 的 LaunchAgent、`mv` 备份 `.bak` 后原子替换（失败自动回滚 `.bak`）、`lsregister` 刷新并用 LaunchAgent 或 `open` 拉起新版。
- `cleanupPreviousArtifacts(currentBundleURL:)`：启动时自动清理残留 `.bak` 与超过 2 分钟的历史暂存目录。

### 2.3 `Sources/LarkPredictCore/SingleInstanceGuard.swift`（新增）
- `InstanceLockInfo`：JSON 元数据（`pid`、`version`、`bundleId`、`bundlePath`、`controlPort`、`startedAt`）。
- `SingleInstanceDecision`（纯逻辑可单测）：根据运行中其他实例的版本与当前版本比较，输出 `.proceed`、`.takeOverOlder` 或 `.activateExisting`。
- `SingleInstanceGuard`：持有 `flock` 文件句柄直到进程退出；结合锁文件 + `NSWorkspace` 通用可执行文件名/包名匹配（不硬编码历史私有 Bundle ID）实现跨编号识别与优雅接管。

### 2.4 `Sources/LarkPredictApp/`
- `LocalControlServer.swift`：新增 `POST /quit`（供新版接管或更新器请求正常退出，退出码 `0`）。
- `main.swift`：替换原有单一 Bundle ID 检查为 `SingleInstanceGuard.acquireOrCoordinate(...)`，并注册 `SIGTERM` 优雅退出。
- `UpdatePanelView.swift` & `AppDelegate.swift`：升级邮差小熊三折卡片支持应用内下载/校验进度条、取消按钮、友好错误兜底态，移除「复制更新命令」，修复顶部标题截断；启动时调用 `MacAppUpdater.cleanupPreviousArtifacts()`。

---

## 3. 验证计划
1. 单元测试：`swift test --disable-sandbox` 覆盖 SHA-256 校验与篡改拦截、重定向域名白名单、Mach-O/版本包验证、替换脚本生成与引号转义、单开版本决策（新版接管 / 同版唤醒 / 旧版让位）、真实 `flock` 跨进程锁竞争。
2. 本地端到端演练：启动本地临时 HTTP 服务提供测试 `manifest.json` 与 `.zip`，完整跑通下载 → 校验 → 解压 → 签名 → 临时目录替换脚本（含失败回滚路径）。
3. 实机清理与验收：清理本机遗留的旧版 `LaunchAgent` 与双开进程，执行 `./scripts/build_and_install.sh` 实机部署并验证单实例运行、版本、端口与权限完整保留。
