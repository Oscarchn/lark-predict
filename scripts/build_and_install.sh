#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

export TMPDIR="${TMPDIR:-/tmp}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"

APP_NAME="LarkPredict"
APP_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION" 2>/dev/null || echo "0.2.1")"
BUNDLE_ID="${LARK_PREDICT_BUNDLE_ID:-com.oscarchn.lark-predict}"
INSTALL_APP="$HOME/Applications/$APP_NAME.app"
BUILD_APP="$ROOT_DIR/build/$APP_NAME.app"
PLIST="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
CLI_BIN="$HOME/.local/bin/lark-predict"
CONFIG_DIR="$HOME/.config/lark-predict"
LOG_DIR="$CONFIG_DIR/logs"

RESET_TCC="auto"
SKIP_TESTS=false
USE_ADHOC=false
BUNDLE_ONLY_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --reset-tcc) RESET_TCC="true" ;;
    --keep-tcc) RESET_TCC="false" ;;
    --skip-tests) SKIP_TESTS=true ;;
    --adhoc) USE_ADHOC=true ;;
    --bundle-only)
      shift
      BUNDLE_ONLY_DIR="${1:?Missing directory for --bundle-only}"
      ;;
  esac
  shift
done

mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$HOME/Applications" "$HOME/.local/bin"

if [[ "$SKIP_TESTS" == "false" ]]; then
  echo "==> Running unit tests"
  swift test --disable-sandbox
fi

echo "==> Building release binary"
swift build --disable-sandbox -c release
BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/$APP_NAME"
[[ -x "$BIN_PATH" ]] || { echo "Binary missing: $BIN_PATH" >&2; exit 1; }

echo "==> Generating Bear 2 macOS app icon"
ICONSET_DIR="$ROOT_DIR/build/LarkPredict.iconset"
BEAR_MASTER="$ROOT_DIR/assets/larkpredict-bear-1024.png"
BEAR_HEADER_PNG="$ROOT_DIR/build/LarkPredictBear.png"
rm -rf "$ICONSET_DIR" "$BEAR_HEADER_PNG"
swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR" "$BEAR_MASTER" "$BEAR_HEADER_PNG"
iconutil -c icns "$ICONSET_DIR" -o "$ROOT_DIR/build/LarkPredict.icns"

echo "==> Assembling $BUILD_APP (version $APP_VERSION)"
rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"
cp "$BIN_PATH" "$BUILD_APP/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/build/LarkPredict.icns" "$BUILD_APP/Contents/Resources/LarkPredict.icns"
if [[ -f "$BEAR_HEADER_PNG" ]]; then
  cp "$BEAR_HEADER_PNG" "$BUILD_APP/Contents/Resources/LarkPredictBear.png"
fi
if [[ -d "$ROOT_DIR/assets/postman-bear" ]]; then
  mkdir -p "$BUILD_APP/Contents/Resources/PostmanBear"
  cp "$ROOT_DIR"/assets/postman-bear/bear_*.png "$BUILD_APP/Contents/Resources/PostmanBear/"
fi

cat > "$BUILD_APP/Contents/Info.plist" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>LarkPredict</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
    <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M%S)</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST_EOF
plutil -lint "$BUILD_APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$BUILD_APP/Contents/PkgInfo"

OLD_DR=""
if [[ -d "$INSTALL_APP" ]]; then
  OLD_DR="$(codesign -d -r- "$INSTALL_APP" 2>&1 | awk '/^designated =>/{print; exit}' || true)"
fi

NEW_DR=""
if [[ "$USE_ADHOC" == "false" ]]; then
  echo "==> Ensuring persistent local signing certificate"
  SIGN_META="$("$ROOT_DIR/scripts/ensure_local_signing_cert.sh")"
  SIGN_KEYCHAIN="$(printf '%s\n' "$SIGN_META" | awk -F= '/^SIGN_KEYCHAIN=/{print substr($0, index($0, "=")+1); exit}')"
  SIGN_SHA1="$(printf '%s\n' "$SIGN_META" | awk -F= '/^SIGN_SHA1=/{print $2; exit}')"
  [[ -n "$SIGN_KEYCHAIN" && -n "$SIGN_SHA1" ]] || { echo "Error: missing signing metadata" >&2; exit 1; }

  REQ_STR="designated => identifier \"$BUNDLE_ID\" and certificate leaf = H\"$SIGN_SHA1\""
  echo "==> Codesigning $BUILD_APP with persistent certificate ($SIGN_SHA1)"
  codesign --force --deep --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_SHA1" --identifier "$BUNDLE_ID" -r="$REQ_STR" "$BUILD_APP"
  codesign --verify --deep --strict "$BUILD_APP"
  codesign --verify -R="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$SIGN_SHA1\"" "$BUILD_APP"

  NEW_DR="$(codesign -d -r- "$BUILD_APP" 2>&1 | awk '/^designated =>/{print; exit}' || true)"
  if [[ "$NEW_DR" != *'certificate leaf = H"'* ]] || [[ "$NEW_DR" == *"cdhash"* ]]; then
    echo "Error: unexpected designated requirement after persistent signing: $NEW_DR" >&2
    exit 1
  fi
else
  echo "==> Codesigning $BUILD_APP (ad-hoc fallback)"
  codesign --force --deep -s - --identifier "$BUNDLE_ID" "$BUILD_APP"
  codesign --verify --deep --strict "$BUILD_APP"
  NEW_DR="$(codesign -d -r- "$BUILD_APP" 2>&1 | awk '/^designated =>/{print; exit}' || true)"
fi

if [[ -n "$BUNDLE_ONLY_DIR" ]]; then
  mkdir -p "$BUNDLE_ONLY_DIR"
  OUT_APP="$BUNDLE_ONLY_DIR/$APP_NAME.app"
  rm -rf "$OUT_APP"
  ditto "$BUILD_APP" "$OUT_APP"
  rm -rf "$BUILD_APP"
  echo "==> Exported distributable bundle to $OUT_APP (version $APP_VERSION)"
  exit 0
fi

echo "==> Installing to $INSTALL_APP"
UID_NUM="$(id -u)"
# Clean up any legacy LaunchAgent plists pointing to LarkPredict.app under a different label
if [[ -d "$HOME/Library/LaunchAgents" ]]; then
  for old_plist in "$HOME/Library/LaunchAgents"/*.plist; do
    [[ -f "$old_plist" ]] || continue
    [[ "$old_plist" == "$PLIST" ]] && continue
    if grep -q 'LarkPredict.app/Contents/MacOS/LarkPredict' "$old_plist" 2>/dev/null; then
      old_label="$(/usr/bin/plutil -extract Label raw -o - "$old_plist" 2>/dev/null || true)"
      if [[ -n "$old_label" ]]; then
        echo "==> Unloading obsolete LaunchAgent $old_label ($old_plist)"
        launchctl bootout "gui/${UID_NUM}/$old_label" 2>/dev/null || true
      fi
      rm -f "$old_plist"
    fi
  done
fi
launchctl bootout "gui/${UID_NUM}/$BUNDLE_ID" 2>/dev/null || true
curl -fsS -m 1 -X POST http://127.0.0.1:43912/quit >/dev/null 2>&1 || true
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.5
rm -rf "$INSTALL_APP"
ditto "$BUILD_APP" "$INSTALL_APP"
rm -rf "$BUILD_APP"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$INSTALL_APP" >/dev/null 2>&1 || true
fi

SHOULD_RESET_TCC=false
if [[ "$RESET_TCC" == "true" ]]; then
  SHOULD_RESET_TCC=true
elif [[ "$RESET_TCC" == "auto" ]]; then
  if [[ -z "$NEW_DR" ]] || [[ "$NEW_DR" == *"cdhash"* ]] || [[ "$OLD_DR" != "$NEW_DR" ]]; then
    SHOULD_RESET_TCC=true
  fi
fi

if [[ "$SHOULD_RESET_TCC" == "true" ]]; then
  echo "==> Signing requirement changed or ad-hoc ($OLD_DR -> $NEW_DR); resetting TCC entries for $BUNDLE_ID"
  if ! tccutil reset Accessibility "$BUNDLE_ID"; then
    echo "⚠️  tccutil reset Accessibility failed for $BUNDLE_ID; remove LarkPredict via '-' in System Settings before re-adding." >&2
  fi
  if ! tccutil reset ScreenCapture "$BUNDLE_ID"; then
    echo "⚠️  tccutil reset ScreenCapture failed for $BUNDLE_ID; remove LarkPredict via '-' in System Settings before re-adding." >&2
  fi
else
  echo "==> Signing requirement unchanged; preserving existing macOS Accessibility & Screen Recording permissions."
fi

echo "==> Ensuring config exists"
if [[ ! -f "$CONFIG_DIR/config.json" ]]; then
  cat > "$CONFIG_DIR/config.json" <<CFG_EOF
{
  "allowedChats" : [],
  "controlPort" : 43912,
  "continuationModel" : "gemini-3.5-flash-lite",
  "decisionFastReactionsEnabled" : true,
  "decisionModel" : "gemini-decision-1",
  "decisionSemanticGradingEnabled" : true,
  "emojiReactionsEnabled" : true,
  "enabled" : true,
  "feishuConfigPath" : "",
  "inboxSqlitePath" : "",
  "keychainAccount" : "LarkPredict",
  "keychainService" : "LarkPredict.GEMINI_API_KEY",
  "openRouterBaseURL" : "https://openrouter.ai/api/v1",
  "openRouterKeychainAccount" : "LarkPredict",
  "openRouterKeychainService" : "LarkPredict.OPENROUTER_API_KEY",
  "openRouterReasoningEffort" : "low",
  "larkBundleIds" : [
    "com.bytedance.macos.feishu",
    "com.bytedance.lark",
    "com.electron.lark"
  ],
  "larkCliPath" : "/opt/homebrew/bin/lark-cli",
  "mockMode" : false,
  "model" : "gemini-4-hydrogen",
  "mutedChats" : [],
  "overlayVerticalOffset" : 3,
  "ownerContextOverride" : "",
  "shiftClickSendEnabled" : false,
  "adoptAction" : "fill",
  "styleSamples" : [],
  "typingContinuationEnabled" : true,
  "typingPauseMs" : 400,
  "visualFallbackEnabled" : true,
  "whitelistOnly" : true
}
CFG_EOF
  chmod 600 "$CONFIG_DIR/config.json"
else
  /usr/bin/python3 -c '
import json, pathlib
p = pathlib.Path.home() / ".config/lark-predict/config.json"
d = json.loads(p.read_text(encoding="utf-8"))
changed = False
if "whitelistOnly" not in d:
    d["whitelistOnly"] = True
    changed = True
if "allowedChats" not in d:
    d["allowedChats"] = []
    changed = True
if "strategyEvolutionEnabled" not in d:
    d["strategyEvolutionEnabled"] = True
    changed = True
if "strategyExpertModel" not in d:
    d["strategyExpertModel"] = "gemini-4-neon"
    changed = True
if "evolutionMinSamples" not in d:
    d["evolutionMinSamples"] = 25
    changed = True
if d.get("overlayVerticalOffset") == 10:
    d["overlayVerticalOffset"] = 3
    changed = True
if "evolutionDailyHour" not in d:
    d["evolutionDailyHour"] = 22
    changed = True
if "evolutionFeishuDigestEnabled" not in d:
    d["evolutionFeishuDigestEnabled"] = True
    changed = True
if "strategyProposalsDir" not in d:
    d["strategyProposalsDir"] = str(pathlib.Path.home() / "Projects/lark-predict/docs/strategy-proposals")
    changed = True
if "emojiReactionsEnabled" not in d:
    d["emojiReactionsEnabled"] = True
    changed = True
if "decisionModel" not in d:
    d["decisionModel"] = "gemini-decision-1"
    changed = True
if "decisionFastReactionsEnabled" not in d:
    d["decisionFastReactionsEnabled"] = True
    changed = True
if "decisionSemanticGradingEnabled" not in d:
    d["decisionSemanticGradingEnabled"] = True
    changed = True
for legacy_key in ("openCodeBaseURL", "openCodeKeychainService", "openCodeKeychainAccount", "openCodeReasoningEffort"):
    if legacy_key in d:
        del d[legacy_key]
        changed = True
if d.get("model") in ("muse-ember-1.1-free", "opencode/muse-ember-1.1-free"):
    d["model"] = "meta/muse-ember-1.1:free"
    changed = True
if "openRouterBaseURL" not in d:
    d["openRouterBaseURL"] = "https://openrouter.ai/api/v1"
    changed = True
if "openRouterKeychainService" not in d:
    d["openRouterKeychainService"] = "LarkPredict.OPENROUTER_API_KEY"
    changed = True
if "openRouterKeychainAccount" not in d:
    d["openRouterKeychainAccount"] = "LarkPredict"
    changed = True
if "openRouterReasoningEffort" not in d:
    d["openRouterReasoningEffort"] = "low"
    changed = True
if changed:
    p.write_text(json.dumps(d, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")

policy_path = pathlib.Path.home() / ".config/lark-predict/policy.json"
if policy_path.exists():
    pol = json.loads(policy_path.read_text(encoding="utf-8"))
    rp = pol.get("reactionPolicy")
    if isinstance(rp, dict):
        pol_changed = False
        if "alwaysShow" not in rp:
            rp["alwaysShow"] = True
            pol_changed = True
        if rp.get("thresholdOverride") == 0.1:
            del rp["thresholdOverride"]
            pol_changed = True
        if pol_changed:
            policy_path.write_text(json.dumps(pol, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
'
  chmod 600 "$CONFIG_DIR/config.json"
  [[ -f "$CONFIG_DIR/policy.json" ]] && chmod 600 "$CONFIG_DIR/policy.json"
fi

echo "==> Installing CLI at $CLI_BIN"
cat > "$CLI_BIN" <<'CLI_EOF'
#!/usr/bin/env bash
set -euo pipefail
CMD="${1:-status}"
UID_NUM="$(id -u)"
LABEL="${LARK_PREDICT_BUNDLE_ID:-com.oscarchn.lark-predict}"
DOMAIN_TARGET="gui/${UID_NUM}/${LABEL}"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
URL="http://127.0.0.1:43912"

wait_for_ready() {
  for _ in $(seq 1 30); do
    if curl -fsS "$URL/status" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

ensure_loaded() {
  if ! launchctl print "$DOMAIN_TARGET" >/dev/null 2>&1; then
    launchctl bootstrap "gui/${UID_NUM}" "$PLIST"
  fi
}

case "$CMD" in
  status)
    curl -fsS "$URL/status"
    echo
    ;;
  start)
    if curl -fsS "$URL/status" >/dev/null 2>&1; then
      echo "LarkPredict is already running."
      exit 0
    fi
    ensure_loaded
    launchctl kickstart "$DOMAIN_TARGET"
    if wait_for_ready; then
      echo "LarkPredict started."
    else
      echo "LarkPredict failed to start in time." >&2
      exit 1
    fi
    ;;
  stop)
    launchctl bootout "$DOMAIN_TARGET" 2>/dev/null || true
    pkill -x LarkPredict 2>/dev/null || true
    for _ in $(seq 1 30); do
      if ! pgrep -x LarkPredict >/dev/null 2>&1; then
        echo "LarkPredict stopped."
        exit 0
      fi
      sleep 0.2
    done
    echo "LarkPredict did not stop cleanly." >&2
    exit 1
    ;;
  restart)
    launchctl bootout "$DOMAIN_TARGET" 2>/dev/null || true
    pkill -x LarkPredict 2>/dev/null || true
    for _ in $(seq 1 30); do
      pgrep -x LarkPredict >/dev/null 2>&1 || break
      sleep 0.2
    done
    ensure_loaded
    launchctl kickstart -k "$DOMAIN_TARGET"
    if wait_for_ready; then
      echo "LarkPredict restarted."
    else
      echo "LarkPredict failed to restart in time." >&2
      exit 1
    fi
    ;;
  open)
    curl -fsS -X POST "$URL/open" >/dev/null 2>&1 || open -a "$HOME/Applications/LarkPredict.app" --args --open
    ;;
  open-model)
    curl -fsS -X POST "$URL/open/model" >/dev/null 2>&1 || open -a "$HOME/Applications/LarkPredict.app" --args --open-model
    ;;
  openrouter-key)
    SERVICE="LarkPredict.OPENROUTER_API_KEY"
    ACCOUNT="LarkPredict"
    if [[ "${2:-}" == "--delete" ]]; then
      /usr/bin/security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1 || true
      curl -fsS -X POST "$URL/reload" >/dev/null 2>&1 || true
      echo "已从 macOS Keychain 移除 $SERVICE。"
      exit 0
    fi
    if [[ ! -t 0 ]]; then
      echo "请在交互式终端运行 lark-predict openrouter-key（或直接在偏好设置「模型与交互」粘贴），避免密钥进入 shell 历史。" >&2
      exit 1
    fi
    printf "请粘贴 OpenRouter API Key（输入过程隐藏不回显，回车确认）: "
    IFS= read -r -s OR_KEY
    echo
    OR_KEY="$(printf '%s' "$OR_KEY" | /usr/bin/python3 -c 'import sys; print(sys.stdin.read().strip(), end="")')"
    if [[ -z "$OR_KEY" ]]; then
      echo "输入为空，未写入 Keychain。" >&2
      exit 1
    fi
    printf '%s' "$OR_KEY" | /usr/bin/python3 -c '
import subprocess, sys
service, account = sys.argv[1], sys.argv[2]
secret = sys.stdin.read().strip()
hexval = secret.encode("utf-8").hex()
cmd = f"add-generic-password -U -a \"{account}\" -s \"{service}\" -T /usr/bin/security -X {hexval}\n"
p = subprocess.run(["/usr/bin/security", "-i"], input=cmd, text=True, capture_output=True)
if p.returncode != 0:
    sys.stderr.write(f"写入 Keychain 失败 (code={p.returncode})\n")
    sys.exit(1)
' "$SERVICE" "$ACCOUNT"
    unset OR_KEY
    curl -fsS -X POST "$URL/reload" >/dev/null 2>&1 || true
    echo "✓ OpenRouter API Key 已安全写入 macOS Keychain ($SERVICE)，并已通知 LarkPredict 刷新状态。"
    echo "下一步可运行: lark-predict model meta/muse-ember-1.1:free"
    ;;
  model)
    if [[ $# -ge 2 && -n "${2:-}" ]]; then
      /usr/bin/python3 - "$2" <<'PY_MODEL'
import json, pathlib, sys
model = sys.argv[1].strip()
p = pathlib.Path.home() / ".config/lark-predict/config.json"
d = json.loads(p.read_text(encoding="utf-8"))
d["model"] = model
p.write_text(json.dumps(d, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY_MODEL
      chmod 600 "$HOME/.config/lark-predict/config.json"
      curl -fsS -X POST "$URL/reload" >/dev/null 2>&1 || true
      echo "主预测模型已切换为: $2"
    else
      curl -fsS "$URL/status" | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print("mainProvider:", d.get("mainProvider"), "model:", d.get("model"), "openRouterKeychainReady:", d.get("openRouterKeychainReady"), "geminiKeychainReady:", d.get("keychainReady"))'
    fi
    ;;
  trigger)
    curl -fsS -X POST "$URL/trigger"
    echo
    ;;
  toggle)
    curl -fsS -X POST "$URL/toggle"
    echo
    ;;
  mock)
    MODE="${2:-on}"
    curl -fsS -X POST "$URL/mock/${MODE}"
    echo
    ;;
  allow)
    if [[ $# -ge 2 && -n "${2:-}" ]]; then
      /usr/bin/python3 - "$2" <<'PY_ALLOW'
import json, pathlib, sys
name = sys.argv[1].strip()
p = pathlib.Path.home() / ".config/lark-predict/config.json"
d = json.loads(p.read_text(encoding="utf-8"))
chats = d.setdefault("allowedChats", [])
if name and name not in chats:
    chats.append(name)
p.write_text(json.dumps(d, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY_ALLOW
      chmod 600 "$HOME/.config/lark-predict/config.json"
      curl -fsS -X POST "$URL/reload" >/dev/null 2>&1 || true
      echo "Allowed: $2"
    else
      curl -fsS -X POST "$URL/whitelist/add-current"
      echo
    fi
    ;;
  disallow)
    if [[ $# -ge 2 && -n "${2:-}" ]]; then
      /usr/bin/python3 - "$2" <<'PY_DISALLOW'
import json, pathlib, sys
name = sys.argv[1].strip()
p = pathlib.Path.home() / ".config/lark-predict/config.json"
d = json.loads(p.read_text(encoding="utf-8"))
chats = [c for c in d.get("allowedChats", []) if c.strip() != name]
d["allowedChats"] = chats
p.write_text(json.dumps(d, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY_DISALLOW
      chmod 600 "$HOME/.config/lark-predict/config.json"
      curl -fsS -X POST "$URL/reload" >/dev/null 2>&1 || true
      echo "Disallowed: $2"
    else
      curl -fsS -X POST "$URL/whitelist/remove-current"
      echo
    fi
    ;;
  whitelist)
    SUB="${2:-list}"
    case "$SUB" in
      on)
        curl -fsS -X POST "$URL/whitelist/on"
        echo
        ;;
      off)
        curl -fsS -X POST "$URL/whitelist/off"
        echo
        ;;
      list)
        curl -fsS "$URL/status" | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print("whitelistOnly:", d.get("whitelistOnly"), "allowedChats:", d.get("allowedChats"))'
        ;;
      *)
        echo "Usage: lark-predict whitelist {on|off|list}" >&2
        exit 1
        ;;
    esac
    ;;
  logs)
    tail -n 60 "$HOME/.config/lark-predict/logs/lark-predict.log"
    ;;
  metrics)
    curl -fsS "$URL/metrics"
    echo
    ;;
  evolution)
    curl -fsS "$URL/evolution"
    echo
    ;;
  evolve)
    curl -fsS -X POST "$URL/evolve"
    echo
    ;;
  rollback)
    curl -fsS -X POST "$URL/policy/rollback"
    echo
    ;;
  evolution-open)
    curl -fsS -X POST "$URL/evolution/open"
    echo
    ;;
  *)
    echo "Usage: lark-predict {status|start|stop|restart|open|open-model|openrouter-key [--delete]|model [name]|trigger|toggle|mock on|mock off|allow [name]|disallow [name]|whitelist [on|off|list]|metrics|evolution|evolve|rollback|evolution-open|logs}" >&2
    exit 1
    ;;
esac
CLI_EOF
chmod +x "$CLI_BIN"

echo "==> Installing and starting LaunchAgent $PLIST"
cat > "$PLIST" <<LA_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$BUNDLE_ID</string>
  <key>AssociatedBundleIdentifiers</key>
  <string>$BUNDLE_ID</string>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
  </array>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>ProgramArguments</key>
  <array>
    <string>$INSTALL_APP/Contents/MacOS/$APP_NAME</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>AbandonProcessGroup</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>$LOG_DIR/launchd.out</string>
  <key>StandardErrorPath</key>
  <string>$LOG_DIR/launchd.err</string>
</dict>
</plist>
LA_EOF
plutil -lint "$PLIST" >/dev/null

launchctl bootstrap "gui/${UID_NUM}" "$PLIST"
launchctl kickstart -k "gui/${UID_NUM}/$BUNDLE_ID"
for _ in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:43912/status >/dev/null 2>&1; then
    echo "LarkPredict running and responsive."
    exit 0
  fi
  sleep 0.5
done
echo "LarkPredict did not respond on 127.0.0.1:43912 in time." >&2
exit 1
