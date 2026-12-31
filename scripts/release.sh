#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PYTHON_BIN="/usr/bin/python3"
if [[ ! -x "$PYTHON_BIN" ]]; then
  PYTHON_BIN="$(command -v python3)"
fi

usage() {
  cat <<'EOF'
Usage:
  ./scripts/release.sh [version] [options]

Options:
  --dry-run                Build artifacts & manifest.json locally under dist-release/v<ver>/ (default)
  --publish                Also publish/upload assets to GitHub Releases via `gh release create`
  --repo <owner/name>      GitHub repo slug (default: Oscarchn/lark-predict)
  --tag <tag>              GitHub Release tag (default: v<ver>; e.g. preview for rolling prerelease)
  --title <title>          GitHub Release title (default: LarkPredict <tag>)
  --target <ref>           Target commit SHA or branch when creating/updating release tag
  --prerelease             Publish as GitHub prerelease (--prerelease --latest=false; never latest)
  --update-tag             Move existing rolling tag ref to --target (requires --prerelease)
  --prune-old-assets       Remove stale release assets not in current upload set (for rolling releases)
  --mac-only               Build only LarkPredict-macOS-v<ver>.zip and exit (for parallel CI jobs)
  --no-sync-version        Skip mutating VERSION / AssemblyInfo.cs / ModelsAndConfig.cs in working tree
  --flavor <public|internal> Windows build flavor (default: public)
  --min-supported <ver>    Set minSupportedVersion in manifest.json (default: 0.1.0)
  --paused                 Mark manifest.json with "paused": true (emergency stop)
  --notes-file <path>      Plain-text file (1 release note per line) for both platforms
  --win-notes-file <path>  Optional Windows-specific notes file (1 line per bullet)
  --mac-notes-file <path>  Optional macOS-specific notes file (1 line per bullet)
  --win-zip <path>         Use an existing Windows zip instead of remote SSH build
  --mac-zip <path>         Use an existing macOS zip instead of rebuilding macOS .app
  --skip-tests             Skip running `swift test` before bundling macOS
  -h, --help               Show this help

Examples:
  # Local dry-run for current VERSION (0.2.0)
  ./scripts/release.sh --dry-run

  # Bump to 0.2.1, build both platforms, generate manifest.json locally
  ./scripts/release.sh 0.2.1 --dry-run

  # Publish 0.2.1 to GitHub Releases (pushes manifest.json + Win/macOS zips)
  ./scripts/release.sh 0.2.1 --publish
EOF
}

VERSION_ARG=""
DO_PUBLISH=false
REPO="Oscarchn/lark-predict"
RELEASE_TAG=""
RELEASE_TITLE=""
TARGET_REF=""
IS_PRERELEASE=false
UPDATE_TAG=false
PRUNE_OLD_ASSETS=false
MAC_ONLY=false
SYNC_VERSION=true
FLAVOR="public"
MIN_SUPPORTED="0.1.0"
PAUSED=false
NOTES_FILE=""
WIN_NOTES_FILE=""
MAC_NOTES_FILE=""
WIN_ZIP_ARG=""
MAC_ZIP_ARG=""
SKIP_TESTS=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DO_PUBLISH=false ;;
    --publish) DO_PUBLISH=true ;;
    --repo) shift; REPO="${1:?Missing value for --repo}" ;;
    --tag) shift; RELEASE_TAG="${1:?Missing value for --tag}" ;;
    --title) shift; RELEASE_TITLE="${1:?Missing value for --title}" ;;
    --target) shift; TARGET_REF="${1:?Missing value for --target}" ;;
    --prerelease) IS_PRERELEASE=true ;;
    --update-tag) UPDATE_TAG=true ;;
    --prune-old-assets) PRUNE_OLD_ASSETS=true ;;
    --mac-only) MAC_ONLY=true ;;
    --no-sync-version) SYNC_VERSION=false ;;
    --flavor) shift; FLAVOR="${1:?Missing value for --flavor}" ;;
    --min-supported) shift; MIN_SUPPORTED="${1:?Missing value for --min-supported}" ;;
    --paused) PAUSED=true ;;
    --notes-file) shift; NOTES_FILE="${1:?Missing path for --notes-file}" ;;
    --win-notes-file) shift; WIN_NOTES_FILE="${1:?Missing path for --win-notes-file}" ;;
    --mac-notes-file) shift; MAC_NOTES_FILE="${1:?Missing path for --mac-notes-file}" ;;
    --win-zip) shift; WIN_ZIP_ARG="${1:?Missing path for --win-zip}" ;;
    --mac-zip) shift; MAC_ZIP_ARG="${1:?Missing path for --mac-zip}" ;;
    --skip-tests) SKIP_TESTS=true ;;
    -*)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -z "$VERSION_ARG" ]]; then
        VERSION_ARG="$1"
      else
        echo "Unexpected positional argument: $1" >&2
        exit 1
      fi
      ;;
  esac
  shift
done

if [[ -n "$VERSION_ARG" ]]; then
  VERSION="${VERSION_ARG#v}"
else
  VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "Invalid SemVer version: '$VERSION'" >&2
  exit 1
fi

if [[ -z "$RELEASE_TAG" ]]; then
  RELEASE_TAG="v${VERSION}"
fi
if [[ -z "$RELEASE_TITLE" ]]; then
  RELEASE_TITLE="LarkPredict ${RELEASE_TAG}"
fi
if [[ "$UPDATE_TAG" == "true" && "$IS_PRERELEASE" != "true" ]]; then
  echo "Error: --update-tag is only permitted together with --prerelease." >&2
  exit 1
fi

CORE_VER="${VERSION%%-*}"
WIN_FILE_VER="${CORE_VER}.0"

if [[ "$SYNC_VERSION" == "true" ]]; then
  echo "==> Syncing unified version to ${VERSION}"
  printf '%s\n' "$VERSION" > "$ROOT_DIR/VERSION"

  "$PYTHON_BIN" - "$ROOT_DIR" "$VERSION" "$WIN_FILE_VER" <<'PY_SYNC'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
ver = sys.argv[2]
win_ver = sys.argv[3]

asm = root / "windows-mvp/src/AssemblyInfo.cs"
asm_txt = asm.read_text(encoding="utf-8")
asm_txt = re.sub(r'AssemblyVersion\("[^"]+"\)', f'AssemblyVersion("{win_ver}")', asm_txt)
asm_txt = re.sub(r'AssemblyFileVersion\("[^"]+"\)', f'AssemblyFileVersion("{win_ver}")', asm_txt)
asm_txt = re.sub(r'AssemblyInformationalVersion\("[^"]+"\)', f'AssemblyInformationalVersion("{ver}")', asm_txt)
asm.write_text(asm_txt, encoding="utf-8")

mc = root / "windows-mvp/src/ModelsAndConfig.cs"
mc_txt = mc.read_text(encoding="utf-8")
mc_txt, n = re.subn(r'public const string Version = "[^"]+";', f'public const string Version = "{ver}";', mc_txt, count=1)
assert n == 1, "Failed to sync AppMeta.Version in ModelsAndConfig.cs"
mc.write_text(mc_txt, encoding="utf-8")
PY_SYNC
fi

OUT_DIR="$ROOT_DIR/dist-release/v${VERSION}"
mkdir -p "$OUT_DIR"

MAC_ZIP_NAME="LarkPredict-macOS-v${VERSION}.zip"
WIN_ZIP_NAME="LarkPredict-Win-v${VERSION}.zip"
if [[ "$FLAVOR" == "internal" ]]; then
  WIN_ZIP_NAME="LarkPredict-Win-v${VERSION}-internal.zip"
fi

MAC_ZIP_PATH="$OUT_DIR/$MAC_ZIP_NAME"
WIN_ZIP_PATH="$OUT_DIR/$WIN_ZIP_NAME"

# 1. Build or import macOS portable .app.zip
if [[ -n "$MAC_ZIP_ARG" ]]; then
  echo "==> Using provided macOS archive: $MAC_ZIP_ARG"
  if [[ ! "$MAC_ZIP_ARG" -ef "$MAC_ZIP_PATH" ]]; then
    cp "$MAC_ZIP_ARG" "$MAC_ZIP_PATH"
  fi
else
  echo "==> Building distributable macOS app bundle (v${VERSION})"
  STAGE_MAC="$(mktemp -d)"
  trap 'rm -rf "$STAGE_MAC"' EXIT
  BUILD_ARGS=(--adhoc --bundle-only "$STAGE_MAC")
  if [[ "$SKIP_TESTS" == "true" ]]; then
    BUILD_ARGS+=(--skip-tests)
  fi
  "$ROOT_DIR/scripts/build_and_install.sh" "${BUILD_ARGS[@]}"
  rm -f "$MAC_ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$STAGE_MAC/LarkPredict.app" "$MAC_ZIP_PATH"
  rm -rf "$STAGE_MAC"
  trap - EXIT
fi

if [[ "$MAC_ONLY" == "true" ]]; then
  echo "==> macOS-only archive ready: $MAC_ZIP_PATH"
  ls -lh "$MAC_ZIP_PATH"
  exit 0
fi

# 2. Build or import Windows portable .zip
if [[ -n "$WIN_ZIP_ARG" ]]; then
  echo "==> Using provided Windows archive: $WIN_ZIP_ARG"
  if [[ ! "$WIN_ZIP_ARG" -ef "$WIN_ZIP_PATH" ]]; then
    cp "$WIN_ZIP_ARG" "$WIN_ZIP_PATH"
  fi
elif [[ -n "${LARK_PREDICT_WIN_HOST:-}" ]]; then
  echo "==> Building & packaging Windows archive via SSH (flavor=${FLAVOR}, v${VERSION})"
  "$ROOT_DIR/windows-mvp/build_and_deploy_win.sh" package "$FLAVOR"
  SRC_WIN_ZIP="$ROOT_DIR/windows-mvp/dist/$WIN_ZIP_NAME"
  [[ -f "$SRC_WIN_ZIP" ]] || { echo "Expected Windows zip missing: $SRC_WIN_ZIP" >&2; exit 1; }
  cp "$SRC_WIN_ZIP" "$WIN_ZIP_PATH"
else
  EXISTING_WIN="$ROOT_DIR/windows-mvp/dist/$WIN_ZIP_NAME"
  if [[ -f "$EXISTING_WIN" ]]; then
    echo "==> Reusing existing Windows archive: $EXISTING_WIN"
    cp "$EXISTING_WIN" "$WIN_ZIP_PATH"
  else
    echo "Error: No --win-zip provided and LARK_PREDICT_WIN_HOST is unset (and $EXISTING_WIN not found)." >&2
    exit 1
  fi
fi

# Verify Windows archive integrity (contains valid MZ PE executable)
"$PYTHON_BIN" - "$WIN_ZIP_PATH" <<'PY_VERIFY_WIN'
import sys, zipfile
zp = sys.argv[1]
with zipfile.ZipFile(zp, "r") as zf:
    names = zf.namelist()
    exes = [n for n in names if n.lower().endswith("larkpredict.exe")]
    assert exes, f"LarkPredict.exe not found inside {zp}: {names}"
    head = zf.read(exes[0])[:2]
    assert head == b"MZ", f"Invalid PE header in {exes[0]}: {head!r}"
print(f"Verified Windows zip OK: {zp} ({exes[0]})")
PY_VERIFY_WIN

# 3. Generate manifest.json, SHA256SUMS.txt, and release-notes.md
echo "==> Generating manifest.json & SHA256SUMS.txt"
"$PYTHON_BIN" - \
  "$VERSION" "$MIN_SUPPORTED" "$PAUSED" "$REPO" \
  "$WIN_ZIP_PATH" "$MAC_ZIP_PATH" "$OUT_DIR" \
  "$NOTES_FILE" "$WIN_NOTES_FILE" "$MAC_NOTES_FILE" \
  "$RELEASE_TAG" "$IS_PRERELEASE" "$TARGET_REF" <<'PY_MANIFEST'
import datetime, hashlib, json, os, pathlib, sys

(
    ver, min_sup, paused_str, repo,
    win_zip, mac_zip, out_dir,
    notes_file, win_notes_file, mac_notes_file,
    release_tag, is_prerelease_str, target_ref
) = sys.argv[1:14]

paused = (paused_str.lower() == "true")
is_prerelease = (is_prerelease_str.lower() == "true")

def sha256_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()

def read_notes(path, fallback):
    if path and os.path.isfile(path):
        lines = [ln.strip().lstrip("-•* ").strip() for ln in pathlib.Path(path).read_text(encoding="utf-8").splitlines()]
        lines = [ln for ln in lines if ln]
        if lines:
            return lines
    return fallback

default_win_notes = [
    "回复建议和表情按钮各自独立弹出，谁快谁先出来，不用互相干等",
    "右上角白名单小条平时自动收成小圆点，鼠标移过去才展开，不再挡视野",
    "新增邮差小熊主动送信与三折短笺更新提醒，支持应用内一键升级"
]
default_mac_notes = [
    "回复建议和表情按钮各自独立弹出，谁快谁先出来，文字不再左右晃动",
    "表情推荐和打字停顿续写更稳、更快",
    "新增邮差小熊主动送信与三折短笺更新提醒，有新版本第一时间知道"
]

shared_notes = read_notes(notes_file, [])
win_notes = read_notes(win_notes_file, shared_notes or default_win_notes)
mac_notes = read_notes(mac_notes_file, shared_notes or default_mac_notes)

win_name = os.path.basename(win_zip)
mac_name = os.path.basename(mac_zip)
win_sha = sha256_file(win_zip)
mac_sha = sha256_file(mac_zip)
win_size = os.path.getsize(win_zip)
mac_size = os.path.getsize(mac_zip)

published_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
tag = release_tag or f"v{ver}"
base_dl = f"https://github.com/{repo}/releases/download/{tag}"
release_url = f"https://github.com/{repo}/releases/tag/{tag}"

manifest = {
    "schemaVersion": 1,
    "publishedAt": published_at,
    "paused": paused,
    "windows": {
        "version": ver,
        "minSupportedVersion": min_sup,
        "notes": win_notes,
        "releaseUrl": release_url,
        "downloadUrl": f"{base_dl}/{win_name}",
        "sha256": win_sha,
        "sizeBytes": win_size
    },
    "macos": {
        "version": ver,
        "minSupportedVersion": min_sup,
        "notes": mac_notes,
        "releaseUrl": release_url,
        "downloadUrl": f"{base_dl}/{mac_name}",
        "sha256": mac_sha,
        "sizeBytes": mac_size,
        "upgradeCommand": "git -C ~/Projects/lark-predict pull && ~/Projects/lark-predict/scripts/build_and_install.sh"
    }
}

out_p = pathlib.Path(out_dir)
(out_p / "manifest.json").write_text(
    json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
    encoding="utf-8"
)
(out_p / "SHA256SUMS.txt").write_text(
    f"{win_sha}  {win_name}\n{mac_sha}  {mac_name}\n",
    encoding="utf-8"
)

if is_prerelease:
    commit_hint = f" (commit `{target_ref[:7]}`)" if target_ref else ""
    md_header = [
        f"## LarkPredict v{ver} (Pre-release)",
        "",
        f"> **Rolling Pre-release{commit_hint}**：此版本为预发布包，**不会**设为 `latest`，不会触发正式版用户的应用内更新（邮差小熊）。",
        "",
    ]
else:
    md_header = [
        f"## LarkPredict {tag}",
        "",
    ]

md_lines = md_header + [
    "### Windows 更新内容",
] + [f"- {n}" for n in win_notes] + [
    "",
    "### macOS 更新内容",
] + [f"- {n}" for n in mac_notes] + [
    "",
    "### 安装包说明",
    f"- **Windows**：下载 `{win_name}` 解压后双击 `LarkPredict.exe` 即可（已安装老版本可直接通过应用内邮差小熊一键更新）。",
    f"- **macOS**：下载 `{mac_name}` 解压后将 `LarkPredict.app` 拖入「应用程序」文件夹（已安装支持应用内更新的版本可直接通过邮差小熊一键下载替换并重启）。",
    ""
]
(out_p / "release-notes.md").write_text("\n".join(md_lines), encoding="utf-8")
print(f"Manifest written: {out_p / 'manifest.json'}")
print(f"  Tag:     {tag} (prerelease={is_prerelease})")
print(f"  Windows: {win_name} ({win_size} bytes, sha256={win_sha[:16]}...)")
print(f"  macOS:   {mac_name} ({mac_size} bytes, sha256={mac_sha[:16]}...)")
PY_MANIFEST

echo ""
echo "==> Release bundle ready under: $OUT_DIR"
ls -lh "$OUT_DIR"

if [[ "$DO_PUBLISH" == "true" ]]; then
  command -v gh >/dev/null 2>&1 || { echo "Error: GitHub CLI 'gh' not found. Install gh or upload $OUT_DIR manually." >&2; exit 1; }
  if [[ "$UPDATE_TAG" == "true" && "$IS_PRERELEASE" != "true" ]]; then
    echo "Error: --update-tag is only permitted together with --prerelease." >&2
    exit 1
  fi

  echo "==> Publishing GitHub Release ${RELEASE_TAG} (version=${VERSION}, prerelease=${IS_PRERELEASE}) to ${REPO}"

  if [[ "$UPDATE_TAG" == "true" && -n "$TARGET_REF" ]]; then
    if gh api "repos/${REPO}/git/refs/tags/${RELEASE_TAG}" >/dev/null 2>&1; then
      echo "==> Moving rolling tag ${RELEASE_TAG} -> ${TARGET_REF}"
      gh api "repos/${REPO}/git/refs/tags/${RELEASE_TAG}" \
        -X PATCH -f sha="$TARGET_REF" -F force=true >/dev/null
    fi
  fi

  if gh release view "$RELEASE_TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "Release ${RELEASE_TAG} already exists; uploading/replacing assets..."
    gh release upload "$RELEASE_TAG" \
      "$WIN_ZIP_PATH" \
      "$MAC_ZIP_PATH" \
      --repo "$REPO" --clobber
    gh release upload "$RELEASE_TAG" \
      "$OUT_DIR/manifest.json" \
      "$OUT_DIR/SHA256SUMS.txt" \
      --repo "$REPO" --clobber

    EDIT_ARGS=(
      "$RELEASE_TAG"
      --repo "$REPO"
      --title "$RELEASE_TITLE"
      --notes-file "$OUT_DIR/release-notes.md"
    )
    if [[ "$IS_PRERELEASE" == "true" ]]; then
      EDIT_ARGS+=(--prerelease --latest=false)
    else
      EDIT_ARGS+=(--prerelease=false --latest)
    fi
    gh release edit "${EDIT_ARGS[@]}"

    if [[ "$PRUNE_OLD_ASSETS" == "true" ]]; then
      echo "==> Pruning superseded assets on ${RELEASE_TAG}"
      EXISTING_ASSETS="$(gh release view "$RELEASE_TAG" --repo "$REPO" --json assets --jq '.assets[].name')"
      while IFS= read -r asset_name; do
        [[ -z "$asset_name" ]] && continue
        case "$asset_name" in
          "$WIN_ZIP_NAME"|"$MAC_ZIP_NAME"|"manifest.json"|"SHA256SUMS.txt") ;;
          *)
            echo "    deleting old asset: $asset_name"
            gh release delete-asset "$RELEASE_TAG" "$asset_name" --yes --repo "$REPO"
            ;;
        esac
      done <<< "$EXISTING_ASSETS"
    fi
  else
    CREATE_ARGS=(
      "$RELEASE_TAG"
      "$WIN_ZIP_PATH"
      "$MAC_ZIP_PATH"
      "$OUT_DIR/manifest.json"
      "$OUT_DIR/SHA256SUMS.txt"
      --repo "$REPO"
      --title "$RELEASE_TITLE"
      --notes-file "$OUT_DIR/release-notes.md"
    )
    if [[ -n "$TARGET_REF" ]]; then
      CREATE_ARGS+=(--target "$TARGET_REF")
    fi
    if [[ "$IS_PRERELEASE" == "true" ]]; then
      CREATE_ARGS+=(--prerelease --latest=false)
    else
      CREATE_ARGS+=(--latest)
    fi
    gh release create "${CREATE_ARGS[@]}"
  fi

  # Verify release flags match intent (prerelease must NEVER become latest)
  IS_PRE_ACTUAL="$(gh release view "$RELEASE_TAG" --repo "$REPO" --json isPrerelease --jq '.isPrerelease')"
  LATEST_TAG="$(gh release view --repo "$REPO" --json tagName --jq '.tagName' 2>/dev/null || true)"
  echo "==> Verified release (${RELEASE_TAG}): isPrerelease=${IS_PRE_ACTUAL}, repoLatest=${LATEST_TAG:-<none>}"
  if [[ "$IS_PRERELEASE" == "true" ]]; then
    if [[ "$IS_PRE_ACTUAL" != "true" || "$LATEST_TAG" == "$RELEASE_TAG" ]]; then
      echo "Error: Prerelease ${RELEASE_TAG} failed safety check (isPrerelease=${IS_PRE_ACTUAL}, repoLatest=${LATEST_TAG})" >&2
      exit 1
    fi
  else
    if [[ "$IS_PRE_ACTUAL" != "false" || "$LATEST_TAG" != "$RELEASE_TAG" ]]; then
      echo "Error: Stable release ${RELEASE_TAG} failed safety check (isPrerelease=${IS_PRE_ACTUAL}, repoLatest=${LATEST_TAG})" >&2
      exit 1
    fi
  fi

  echo "✓ Published https://github.com/${REPO}/releases/tag/${RELEASE_TAG}"
else
  echo ""
  echo "==> Dry-run complete. When ready to push live to users, run:"
  echo "    ./scripts/release.sh ${VERSION} --publish --win-zip \"$WIN_ZIP_PATH\" --mac-zip \"$MAC_ZIP_PATH\""
fi
