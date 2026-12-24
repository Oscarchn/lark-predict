using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace LarkPredictWin
{
    public sealed class SemVer : IComparable<SemVer>, IEquatable<SemVer>
    {
        public int Major { get; private set; }
        public int Minor { get; private set; }
        public int Patch { get; private set; }
        public string Prerelease { get; private set; }

        public SemVer(int major, int minor, int patch, string prerelease)
        {
            Major = major;
            Minor = minor;
            Patch = patch;
            Prerelease = string.IsNullOrWhiteSpace(prerelease) ? null : prerelease.Trim();
        }

        public static bool TryParse(string raw, out SemVer result)
        {
            result = null;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            string s = raw.Trim();
            if (s.StartsWith("v", StringComparison.OrdinalIgnoreCase))
            {
                s = s.Substring(1);
            }
            if (s.Length == 0) return false;

            int plusIdx = s.IndexOf('+');
            if (plusIdx >= 0) s = s.Substring(0, plusIdx);

            string pre = null;
            int dashIdx = s.IndexOf('-');
            if (dashIdx >= 0)
            {
                pre = s.Substring(dashIdx + 1);
                s = s.Substring(0, dashIdx);
            }

            string[] parts = s.Split('.');
            if (parts.Length < 2 || parts.Length > 3) return false;

            int maj, min, pat = 0;
            if (!int.TryParse(parts[0], out maj) || maj < 0) return false;
            if (!int.TryParse(parts[1], out min) || min < 0) return false;
            if (parts.Length == 3 && (!int.TryParse(parts[2], out pat) || pat < 0)) return false;

            result = new SemVer(maj, min, pat, pre);
            return true;
        }

        public int CompareTo(SemVer other)
        {
            if (other == null) return 1;
            if (Major != other.Major) return Major.CompareTo(other.Major);
            if (Minor != other.Minor) return Minor.CompareTo(other.Minor);
            if (Patch != other.Patch) return Patch.CompareTo(other.Patch);

            bool lPre = !string.IsNullOrEmpty(Prerelease);
            bool rPre = !string.IsNullOrEmpty(other.Prerelease);
            if (!lPre && !rPre) return 0;
            if (lPre && !rPre) return -1;
            if (!lPre && rPre) return 1;

            string[] lp = Prerelease.Split('.');
            string[] rp = other.Prerelease.Split('.');
            int count = Math.Max(lp.Length, rp.Length);
            for (int i = 0; i < count; i++)
            {
                if (i >= lp.Length) return -1;
                if (i >= rp.Length) return 1;
                string a = lp[i];
                string b = rp[i];
                if (string.Equals(a, b, StringComparison.Ordinal)) continue;
                int ai, bi;
                bool aNum = int.TryParse(a, out ai);
                bool bNum = int.TryParse(b, out bi);
                if (aNum && bNum) return ai.CompareTo(bi);
                if (aNum) return -1;
                if (bNum) return 1;
                return string.Compare(a, b, StringComparison.Ordinal);
            }
            return 0;
        }

        public bool Equals(SemVer other)
        {
            return other != null && CompareTo(other) == 0;
        }

        public override bool Equals(object obj)
        {
            return Equals(obj as SemVer);
        }

        public override int GetHashCode()
        {
            return ToString().GetHashCode();
        }

        public override string ToString()
        {
            return string.IsNullOrEmpty(Prerelease)
                ? string.Format("{0}.{1}.{2}", Major, Minor, Patch)
                : string.Format("{0}.{1}.{2}-{3}", Major, Minor, Patch, Prerelease);
        }
    }

    public sealed class PlatformReleaseInfo
    {
        public string Version { get; set; }
        public string MinSupportedVersion { get; set; }
        public List<string> Notes { get; set; }
        public string ReleaseUrl { get; set; }
        public string DownloadUrl { get; set; }
        public string Sha256 { get; set; }
        public long SizeBytes { get; set; }

        public PlatformReleaseInfo()
        {
            Version = "";
            MinSupportedVersion = "";
            Notes = new List<string>();
            ReleaseUrl = "";
            DownloadUrl = "";
            Sha256 = "";
            SizeBytes = 0;
        }
    }

    public sealed class UpdateManifest
    {
        public int SchemaVersion { get; set; }
        public string PublishedAt { get; set; }
        public bool Paused { get; set; }
        public PlatformReleaseInfo Windows { get; set; }
        public PlatformReleaseInfo MacOS { get; set; }

        public UpdateManifest()
        {
            SchemaVersion = 1;
            PublishedAt = "";
            Paused = false;
        }
    }

    public enum UpdateCheckKind
    {
        UpToDate,
        Paused,
        UpdateAvailable,
        Failed
    }

    public sealed class UpdateCheckResult
    {
        public UpdateCheckKind Kind { get; set; }
        public string CurrentVersion { get; set; }
        public PlatformReleaseInfo Release { get; set; }
        public bool IsImportant { get; set; }
        public bool ShouldShowProactively { get; set; }
        public bool AllowLocalDev { get; set; }
        public string FriendlyMessage { get; set; }
    }

    public sealed class UpdateInstallOutcome
    {
        public bool LaunchedHotSwap { get; set; }
        public bool NeedsManualReplace { get; set; }
        public string FallbackFolderPath { get; set; }
        public string FriendlyMessage { get; set; }
    }

    public static class UpdateChecker
    {
        public const string DefaultManifestUrl = "https://github.com/Oscarchn/lark-predict/releases/latest/download/manifest.json";
        private const string AllowedRepoPrefix = "/oscarchn/lark-predict/";

        public static string CurrentVersion
        {
            get
            {
                string envVer = Environment.GetEnvironmentVariable("LARK_PREDICT_CURRENT_VERSION");
                SemVer parsed;
                if (!string.IsNullOrWhiteSpace(envVer) && SemVer.TryParse(envVer, out parsed))
                {
                    return envVer.Trim();
                }
                return AppMeta.Version;
            }
        }

        public static string ResolveManifestUrl(out bool isLocalDevOverride)
        {
            isLocalDevOverride = false;
            string raw = Environment.GetEnvironmentVariable("LARK_PREDICT_UPDATE_MANIFEST_URL");
            if (!string.IsNullOrWhiteSpace(raw))
            {
                Uri u;
                if (Uri.TryCreate(raw.Trim(), UriKind.Absolute, out u))
                {
                    string h = (u.Host ?? "").ToLowerInvariant();
                    isLocalDevOverride = (h == "127.0.0.1" || h == "localhost");
                    return u.AbsoluteUri;
                }
            }
            return DefaultManifestUrl;
        }

        public static bool IsAllowedDownloadUrl(string raw, bool allowLocalDev)
        {
            if (string.IsNullOrWhiteSpace(raw)) return false;
            Uri u;
            if (!Uri.TryCreate(raw.Trim(), UriKind.Absolute, out u)) return false;
            string scheme = (u.Scheme ?? "").ToLowerInvariant();
            string host = (u.Host ?? "").ToLowerInvariant();

            if (allowLocalDev && (scheme == "http" || scheme == "https") && (host == "127.0.0.1" || host == "localhost"))
            {
                return true;
            }
            if (scheme != "https") return false;
            if (host == "github.com")
            {
                return (u.AbsolutePath ?? "").ToLowerInvariant().StartsWith(AllowedRepoPrefix, StringComparison.Ordinal);
            }
            if (host == "objects.githubusercontent.com" || host == "release-assets.githubusercontent.com")
            {
                return true;
            }
            return false;
        }

        public static UpdateManifest ParseManifestJson(string json)
        {
            var js = new JavaScriptSerializer { MaxJsonLength = 1024 * 1024 };
            var root = js.DeserializeObject(json) as Dictionary<string, object>;
            if (root == null) throw new InvalidDataException("Empty manifest");

            var m = new UpdateManifest();
            m.SchemaVersion = ReadInt(root, "schemaVersion", 1);
            m.PublishedAt = ReadStr(root, "publishedAt");
            m.Paused = ReadBool(root, "paused", false);

            var winDict = ReadDict(root, "windows");
            if (winDict != null) m.Windows = ParsePlatformInfo(winDict);

            var macDict = ReadDict(root, "macos");
            if (macDict != null) m.MacOS = ParsePlatformInfo(macDict);

            return m;
        }

        private static PlatformReleaseInfo ParsePlatformInfo(Dictionary<string, object> d)
        {
            var info = new PlatformReleaseInfo
            {
                Version = ReadStr(d, "version"),
                MinSupportedVersion = ReadStr(d, "minSupportedVersion"),
                ReleaseUrl = ReadStr(d, "releaseUrl"),
                DownloadUrl = ReadStr(d, "downloadUrl"),
                Sha256 = ReadStr(d, "sha256"),
                SizeBytes = ReadLong(d, "sizeBytes", 0)
            };
            object notesObj;
            if (d.TryGetValue("notes", out notesObj) && notesObj != null)
            {
                var arr = notesObj as object[];
                if (arr != null)
                {
                    foreach (var item in arr)
                    {
                        string s = item == null ? "" : item.ToString().Trim();
                        if (!string.IsNullOrEmpty(s)) info.Notes.Add(s);
                    }
                }
            }
            return info;
        }

        public static UpdateCheckResult Evaluate(
            UpdateManifest manifest,
            string currentVersion,
            string skippedVersion,
            string lastNotifiedVersion,
            bool manual,
            bool allowLocalDev)
        {
            if (manifest == null)
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.Failed,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "更新信息读取失败，请稍后再试。"
                };
            }
            if (manifest.Paused)
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.Paused,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "你正在使用最新版本，暂时不需要更新。"
                };
            }

            var win = manifest.Windows;
            SemVer remoteVer, localVer;
            if (win == null || !SemVer.TryParse(win.Version, out remoteVer) || !SemVer.TryParse(currentVersion, out localVer))
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.UpToDate,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "你正在使用最新版本，暂时不需要更新。"
                };
            }

            if (remoteVer.CompareTo(localVer) <= 0)
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.UpToDate,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "你正在使用最新版本，暂时不需要更新。"
                };
            }

            if (!IsAllowedDownloadUrl(win.DownloadUrl, allowLocalDev))
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.Failed,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "更新链接暂时不可用，请稍后再试。"
                };
            }

            bool isImportant = false;
            SemVer minVer;
            if (!string.IsNullOrWhiteSpace(win.MinSupportedVersion)
                && SemVer.TryParse(win.MinSupportedVersion, out minVer)
                && localVer.CompareTo(minVer) < 0)
            {
                isImportant = true;
            }

            SemVer skippedVer;
            if (!manual && !isImportant
                && SemVer.TryParse(skippedVersion, out skippedVer)
                && skippedVer.CompareTo(remoteVer) == 0)
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.UpToDate,
                    CurrentVersion = currentVersion,
                    FriendlyMessage = "你正在使用最新版本，暂时不需要更新。"
                };
            }

            SemVer notifiedVer;
            bool alreadyNotified = SemVer.TryParse(lastNotifiedVersion, out notifiedVer)
                && notifiedVer.CompareTo(remoteVer) == 0;

            return new UpdateCheckResult
            {
                Kind = UpdateCheckKind.UpdateAvailable,
                CurrentVersion = currentVersion,
                Release = win,
                IsImportant = isImportant,
                ShouldShowProactively = manual || isImportant || !alreadyNotified,
                AllowLocalDev = allowLocalDev
            };
        }

        public static async Task<UpdateCheckResult> FetchLatestAsync(AppConfig cfg, bool manual, CancellationToken ct)
        {
            string currentVer = CurrentVersion;
            bool isLocalDev;
            string url = ResolveManifestUrl(out isLocalDev);

            try
            {
                EnsureTls12();
                using (var client = CreateHttpClient(cfg != null ? cfg.ProxyUrl : "", TimeSpan.FromSeconds(10)))
                {
                    var req = new HttpRequestMessage(HttpMethod.Get, url);
                    req.Headers.TryAddWithoutValidation("User-Agent", "LarkPredict/" + currentVer + " (Windows)");
                    req.Headers.TryAddWithoutValidation("Accept", "application/json");
                    req.Headers.TryAddWithoutValidation("Cache-Control", "no-cache");

                    using (var resp = await client.SendAsync(req, ct).ConfigureAwait(false))
                    {
                        if (resp.StatusCode == HttpStatusCode.NotFound)
                        {
                            return new UpdateCheckResult
                            {
                                Kind = UpdateCheckKind.UpToDate,
                                CurrentVersion = currentVer,
                                FriendlyMessage = "你正在使用最新版本，暂时不需要更新。"
                            };
                        }
                        if (!resp.IsSuccessStatusCode)
                        {
                            AppLog.Error("Update check HTTP " + (int)resp.StatusCode);
                            return new UpdateCheckResult
                            {
                                Kind = UpdateCheckKind.Failed,
                                CurrentVersion = currentVer,
                                FriendlyMessage = "暂时无法连接到更新服务，请稍后再试。"
                            };
                        }

                        string body = await resp.Content.ReadAsStringAsync().ConfigureAwait(false);
                        var manifest = ParseManifestJson(body);
                        return Evaluate(
                            manifest,
                            currentVer,
                            cfg != null ? cfg.SkippedUpdateVersion : "",
                            cfg != null ? cfg.LastNotifiedUpdateVersion : "",
                            manual,
                            isLocalDev);
                    }
                }
            }
            catch (OperationCanceledException)
            {
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.Failed,
                    CurrentVersion = currentVer,
                    FriendlyMessage = "连接超时，请稍后再试。"
                };
            }
            catch (Exception ex)
            {
                AppLog.Error("Update check error: " + ex.Message);
                return new UpdateCheckResult
                {
                    Kind = UpdateCheckKind.Failed,
                    CurrentVersion = currentVer,
                    FriendlyMessage = "暂时连不上网络，请稍后再试。"
                };
            }
        }

        public static string ComputeFileSha256Hex(string filePath)
        {
            using (var sha = SHA256.Create())
            using (var fs = File.OpenRead(filePath))
            {
                byte[] hash = sha.ComputeHash(fs);
                var sb = new StringBuilder(hash.Length * 2);
                for (int i = 0; i < hash.Length; i++)
                {
                    sb.Append(hash[i].ToString("x2"));
                }
                return sb.ToString();
            }
        }

        public static bool VerifySha256Match(string filePath, string expectedHex)
        {
            if (string.IsNullOrWhiteSpace(expectedHex)) return false;
            string actual = ComputeFileSha256Hex(filePath);
            return string.Equals(actual, expectedHex.Trim().ToLowerInvariant(), StringComparison.OrdinalIgnoreCase);
        }

        public static bool HasValidPeHeader(string exePath)
        {
            try
            {
                if (!File.Exists(exePath)) return false;
                var fi = new FileInfo(exePath);
                if (fi.Length < 4096) return false;
                byte[] head = new byte[2];
                using (var fs = File.OpenRead(exePath))
                {
                    int read = fs.Read(head, 0, 2);
                    return read == 2 && head[0] == (byte)'M' && head[1] == (byte)'Z';
                }
            }
            catch
            {
                return false;
            }
        }

        public static async Task<string> DownloadAndVerifyZipAsync(
            PlatformReleaseInfo info,
            AppConfig cfg,
            bool allowLocalDev,
            Action<int, string> onProgress,
            CancellationToken ct)
        {
            if (info == null || !IsAllowedDownloadUrl(info.DownloadUrl, allowLocalDev))
            {
                throw new InvalidOperationException("更新链接暂时不可用，请稍后再试。");
            }
            if (string.IsNullOrWhiteSpace(info.Sha256) || info.Sha256.Trim().Length != 64)
            {
                throw new InvalidOperationException("更新包信息不完整，请稍后再试。");
            }

            string updatesRoot = Path.Combine(AppPaths.DataDir, "updates");
            Directory.CreateDirectory(updatesRoot);
            string workDir = Path.Combine(updatesRoot, "v" + SanitizePathToken(info.Version) + "_" + DateTime.UtcNow.Ticks);
            Directory.CreateDirectory(workDir);
            string zipPath = Path.Combine(workDir, "LarkPredict-update.zip");

            EnsureTls12();
            if (onProgress != null) onProgress(5, "正在下载新版本…");

            using (var client = CreateHttpClient(cfg != null ? cfg.ProxyUrl : "", TimeSpan.FromMinutes(3)))
            {
                var req = new HttpRequestMessage(HttpMethod.Get, info.DownloadUrl);
                req.Headers.TryAddWithoutValidation("User-Agent", "LarkPredict/" + CurrentVersion + " (Windows)");

                using (var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false))
                {
                    if (!resp.IsSuccessStatusCode)
                    {
                        throw new InvalidOperationException("下载新版本失败，请稍后再试。");
                    }
                    // Verify final redirected URI also stays within allowlist!
                    if (resp.RequestMessage != null && resp.RequestMessage.RequestUri != null)
                    {
                        if (!IsAllowedDownloadUrl(resp.RequestMessage.RequestUri.AbsoluteUri, allowLocalDev))
                        {
                            throw new InvalidOperationException("更新链接异常，已取消下载。");
                        }
                    }

                    long total = resp.Content.Headers.ContentLength ?? info.SizeBytes;
                    using (var netStream = await resp.Content.ReadAsStreamAsync().ConfigureAwait(false))
                    using (var fileStream = new FileStream(zipPath, FileMode.Create, FileAccess.Write, FileShare.None, 32768, true))
                    {
                        byte[] buf = new byte[32768];
                        long received = 0;
                        int lastPct = 5;
                        while (true)
                        {
                            int n = await netStream.ReadAsync(buf, 0, buf.Length, ct).ConfigureAwait(false);
                            if (n <= 0) break;
                            await fileStream.WriteAsync(buf, 0, n, ct).ConfigureAwait(false);
                            received += n;
                            if (total > 0 && onProgress != null)
                            {
                                int pct = Math.Min(80, 5 + (int)(received * 75L / total));
                                if (pct > lastPct)
                                {
                                    lastPct = pct;
                                    onProgress(pct, "正在下载新版本…");
                                }
                            }
                        }
                    }
                }
            }

            if (onProgress != null) onProgress(86, "正在检查安装包是否完整…");
            if (!VerifySha256Match(zipPath, info.Sha256))
            {
                try { File.Delete(zipPath); } catch { }
                AppLog.Error("Update zip integrity mismatch; deleted staged archive.");
                throw new InvalidOperationException("下载的文件不完整，请稍后再试一次。");
            }

            return zipPath;
        }

        public static bool CanWriteToDirectory(string dirPath)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(dirPath) || !Directory.Exists(dirPath)) return false;
                string probe = Path.Combine(dirPath, ".lp_write_probe_" + Guid.NewGuid().ToString("N"));
                File.WriteAllText(probe, "ok");
                File.Delete(probe);
                return true;
            }
            catch
            {
                return false;
            }
        }

        public static string SwapExecutableInPlace(string stagedExe, string targetExe)
        {
            if (string.IsNullOrWhiteSpace(stagedExe) || !HasValidPeHeader(stagedExe))
            {
                throw new InvalidOperationException("新版安装包校验失败，已取消更新。");
            }
            if (string.IsNullOrWhiteSpace(targetExe))
            {
                throw new InvalidOperationException("无法定位当前程序路径。");
            }

            string bakExe = targetExe + ".bak";
            if (File.Exists(bakExe))
            {
                try { File.Delete(bakExe); }
                catch
                {
                    bakExe = targetExe + ".bak." + DateTime.UtcNow.Ticks;
                }
            }

            bool movedOriginal = false;
            try
            {
                if (File.Exists(targetExe))
                {
                    File.Move(targetExe, bakExe);
                    movedOriginal = true;
                }

                File.Copy(stagedExe, targetExe, true);
                if (!HasValidPeHeader(targetExe))
                {
                    throw new InvalidOperationException("替换后的程序文件校验失败，已自动回滚。");
                }
                return bakExe;
            }
            catch
            {
                if (movedOriginal && File.Exists(bakExe))
                {
                    try
                    {
                        if (File.Exists(targetExe)) File.Delete(targetExe);
                        File.Move(bakExe, targetExe);
                    }
                    catch { }
                }
                throw;
            }
        }

        public static UpdateInstallOutcome StageAndLaunchUpdater(string zipPath, string version)
        {
            string stageDir = Path.Combine(Path.GetDirectoryName(zipPath), "extracted");
            if (Directory.Exists(stageDir)) Directory.Delete(stageDir, true);
            Directory.CreateDirectory(stageDir);

            ZipFile.ExtractToDirectory(zipPath, stageDir);

            string stagedExe = FindExtractedExe(stageDir);
            if (string.IsNullOrEmpty(stagedExe) || !HasValidPeHeader(stagedExe))
            {
                throw new InvalidOperationException("新版安装包结构异常，已取消更新。");
            }

            string currentExe = Process.GetCurrentProcess().MainModule.FileName;
            string installDir = Path.GetDirectoryName(currentExe);

            if (!CanWriteToDirectory(installDir))
            {
                return new UpdateInstallOutcome
                {
                    LaunchedHotSwap = false,
                    NeedsManualReplace = true,
                    FallbackFolderPath = Path.GetDirectoryName(stagedExe),
                    FriendlyMessage = "当前安装文件夹暂时没有写入权限，已为你把新版本下载好了，点下面按钮打开文件夹手动替换即可。"
                };
            }

            // Native zero-script hot-swap: rename running .exe in place on NTFS, copy verified new .exe into place,
            // then relaunch the exact same executable path with --wait-pid=<pid>. Never spawns powershell.exe or cmd.exe,
            // avoiding corporate AppLocker / Software Restriction Policy blocks (Win32 error 1260).
            try
            {
                SwapExecutableInPlace(stagedExe, currentExe);
            }
            catch (Exception ex)
            {
                AppLog.Error("In-place binary swap failed: " + ex.Message);
                return new UpdateInstallOutcome
                {
                    LaunchedHotSwap = false,
                    NeedsManualReplace = true,
                    FallbackFolderPath = Path.GetDirectoryName(stagedExe),
                    FriendlyMessage = "自动替换文件时被系统拦截，已为你把新版本准备好了，点下面按钮打开文件夹手动覆盖即可。"
                };
            }

            int pid = Process.GetCurrentProcess().Id;
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = currentExe,
                    Arguments = "--wait-pid=" + pid,
                    UseShellExecute = true,
                    WorkingDirectory = installDir
                };
                Process.Start(psi);
                AppLog.Info("Swapped binary in-place and launched v" + version + " (--wait-pid=" + pid + ")");
                return new UpdateInstallOutcome
                {
                    LaunchedHotSwap = true,
                    NeedsManualReplace = false,
                    FriendlyMessage = "准备好了，正在为你更新并重新打开…"
                };
            }
            catch (Exception ex)
            {
                AppLog.Error("Native relaunch after swap failed: " + ex.Message);
                return new UpdateInstallOutcome
                {
                    LaunchedHotSwap = false,
                    NeedsManualReplace = true,
                    FallbackFolderPath = installDir,
                    FriendlyMessage = "新版本文件已经自动换好了，但系统策略限制了自动重启。请退出后重新双击 LarkPredict.exe 即可。"
                };
            }
        }

        public static void CleanupPreviousBackup()
        {
            try
            {
                string currentExe = Process.GetCurrentProcess().MainModule.FileName;
                string installDir = Path.GetDirectoryName(currentExe);
                string exeName = Path.GetFileName(currentExe);
                if (!string.IsNullOrEmpty(installDir) && Directory.Exists(installDir))
                {
                    var bakCandidates = new List<string>();
                    string primaryBak = currentExe + ".bak";
                    if (File.Exists(primaryBak)) bakCandidates.Add(primaryBak);
                    try
                    {
                        foreach (string extra in Directory.GetFiles(installDir, exeName + ".bak.*"))
                        {
                            bakCandidates.Add(extra);
                        }
                    }
                    catch { }

                    foreach (string bakPath in bakCandidates)
                    {
                        for (int attempt = 0; attempt < 5; attempt++)
                        {
                            try
                            {
                                if (File.Exists(bakPath)) File.Delete(bakPath);
                                break;
                            }
                            catch
                            {
                                Thread.Sleep(100);
                            }
                        }
                    }
                }

                string updatesRoot = Path.Combine(AppPaths.DataDir, "updates");
                if (Directory.Exists(updatesRoot))
                {
                    foreach (string dir in Directory.GetDirectories(updatesRoot))
                    {
                        try
                        {
                            if ((DateTime.UtcNow - Directory.GetLastWriteTimeUtc(dir)).TotalMinutes > 2)
                            {
                                Directory.Delete(dir, true);
                            }
                        }
                        catch { }
                    }
                }
            }
            catch { }
        }

        private static string FindExtractedExe(string stageDir)
        {
            string direct = Path.Combine(stageDir, "LarkPredict.exe");
            if (File.Exists(direct)) return direct;
            string[] found = Directory.GetFiles(stageDir, "LarkPredict.exe", SearchOption.AllDirectories);
            return found.Length > 0 ? found[0] : "";
        }

        private static void EnsureTls12()
        {
            try
            {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            }
            catch { }
        }

        private static HttpClient CreateHttpClient(string proxyUrl, TimeSpan timeout)
        {
            var handler = new HttpClientHandler
            {
                AllowAutoRedirect = true,
                AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate
            };
            if (!string.IsNullOrWhiteSpace(proxyUrl))
            {
                try
                {
                    handler.UseProxy = true;
                    handler.Proxy = new WebProxy(proxyUrl.Trim());
                }
                catch { }
            }
            return new HttpClient(handler) { Timeout = timeout };
        }

        private static string SanitizePathToken(string raw)
        {
            var sb = new StringBuilder();
            foreach (char c in (raw ?? "0"))
            {
                if (char.IsLetterOrDigit(c) || c == '.' || c == '-' || c == '_') sb.Append(c);
            }
            return sb.Length > 0 ? sb.ToString() : "0";
        }

        private static string ReadStr(Dictionary<string, object> d, string key)
        {
            object v;
            return (d != null && d.TryGetValue(key, out v) && v != null) ? v.ToString().Trim() : "";
        }

        private static int ReadInt(Dictionary<string, object> d, string key, int fallback)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return fallback;
            int n;
            return int.TryParse(v.ToString(), out n) ? n : fallback;
        }

        private static long ReadLong(Dictionary<string, object> d, string key, long fallback)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return fallback;
            long n;
            return long.TryParse(v.ToString(), out n) ? n : fallback;
        }

        private static bool ReadBool(Dictionary<string, object> d, string key, bool fallback)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return fallback;
            if (v is bool) return (bool)v;
            bool b;
            return bool.TryParse(v.ToString(), out b) ? b : fallback;
        }

        private static Dictionary<string, object> ReadDict(Dictionary<string, object> d, string key)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v)) return v as Dictionary<string, object>;
            return null;
        }
    }
}
