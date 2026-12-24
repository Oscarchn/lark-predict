#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$ROOT_DIR/.." && pwd)"
APP_VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/VERSION" 2>/dev/null || echo "0.2.2")"
WIN_HOST="${LARK_PREDICT_WIN_HOST:?Set LARK_PREDICT_WIN_HOST (e.g. 192.0.2.10 or your Windows SSH host)}"
WIN_USER="${LARK_PREDICT_WIN_USER:?Set LARK_PREDICT_WIN_USER (e.g. alice)}"
WIN_DOMAIN_USER="${LARK_PREDICT_WIN_DOMAIN_USER:-$WIN_USER}"
WIN_DIR="${LARK_PREDICT_WIN_DIR:-C:\\lark-predict-mvp}"
WIN_DIR_UNIX="${WIN_DIR//\\//}"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o "User=$WIN_USER")
SCP_OPTS=(-O -q -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o "User=$WIN_USER")

MODE="${1:-deploy}"        # build | selftest | deploy | package | verify
FLAVOR="${2:-public}"      # internal | public

DEFINE_FLAG=""
ZIP_NAME="LarkPredict-Win-v${APP_VERSION}.zip"
if [[ "$FLAVOR" == "internal" ]]; then
  DEFINE_FLAG="/define:INTERNAL_ALPHA"
  ZIP_NAME="LarkPredict-Win-v${APP_VERSION}-internal.zip"
fi

SRC_SUBDIR="src"
COMPILE_EXE_NAME="LarkPredict.tmp.exe"
if [[ "$MODE" == "verify" ]]; then
  SRC_SUBDIR="src-verify"
  COMPILE_EXE_NAME="LarkPredict.verify.exe"
fi

echo "==> Uploading Windows C# sources, manifest, Bear 2 icon & 6 Postman Bear sprites (v${APP_VERSION}) via single zip"
UPLOAD_STAGE="$(mktemp -d)"
UPLOAD_ZIP="$(mktemp).zip"
mkdir -p "$UPLOAD_STAGE/${SRC_SUBDIR}" "$UPLOAD_STAGE/assets/postman-bear"
cp "$ROOT_DIR/app.manifest" "$UPLOAD_STAGE/"
cp "$ROOT_DIR/assets/larkpredict.ico" "$ROOT_DIR/assets/larkpredict-bear-128.png" "$UPLOAD_STAGE/assets/"
cp "$REPO_ROOT"/assets/postman-bear/bear_*.png "$UPLOAD_STAGE/assets/postman-bear/"
cp "$ROOT_DIR"/src/*.cs "$UPLOAD_STAGE/${SRC_SUBDIR}/"
python3 - "$UPLOAD_STAGE" "$UPLOAD_ZIP" <<'PY_PACK_UPLOAD'
import os, sys, zipfile
stage, out_zip = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for root, _, files in os.walk(stage):
        for fn in sorted(files):
            full = os.path.join(root, fn)
            rel = os.path.relpath(full, stage).replace(os.sep, "/")
            zf.write(full, arcname=rel)
PY_PACK_UPLOAD
scp "${SCP_OPTS[@]}" "$UPLOAD_ZIP" "${WIN_HOST}:${WIN_DIR_UNIX}/upload-bundle.zip"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "powershell -NoProfile -Command \"\$ErrorActionPreference='Stop'; New-Item -ItemType Directory -Force -Path '${WIN_DIR}\\${SRC_SUBDIR}','${WIN_DIR}\\assets\\postman-bear','${WIN_DIR}\\release' | Out-Null; Expand-Archive -LiteralPath '${WIN_DIR}\\upload-bundle.zip' -DestinationPath '${WIN_DIR}' -Force; Remove-Item -LiteralPath '${WIN_DIR}\\upload-bundle.zip' -Force\""
rm -rf "$UPLOAD_STAGE" "$UPLOAD_ZIP"

echo "==> Compiling ${COMPILE_EXE_NAME} (v${APP_VERSION}, flavor=$FLAVOR, standalone .NET 4.x x64 with Postman Bear sprites)"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe /nologo /target:winexe /optimize+ /platform:x64 ${DEFINE_FLAG} /main:LarkPredictWin.Program /win32manifest:${WIN_DIR}\\app.manifest /win32icon:${WIN_DIR}\\assets\\larkpredict.ico /resource:${WIN_DIR}\\assets\\larkpredict-bear-128.png,LarkPredict.Bear128.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_peek.png,LarkPredict.PostmanPeek.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_walk.png,LarkPredict.PostmanWalk.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_pull.png,LarkPredict.PostmanPull.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_offer.png,LarkPredict.PostmanOffer.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_happy.png,LarkPredict.PostmanHappy.png /resource:${WIN_DIR}\\assets\\postman-bear\\bear_leave.png,LarkPredict.PostmanLeave.png /out:${WIN_DIR}\\${COMPILE_EXE_NAME} /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\PresentationFramework.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\PresentationCore.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\WindowsBase.dll /reference:System.Xaml.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Security.dll /reference:System.Net.Http.dll /reference:System.Web.Extensions.dll /reference:System.Core.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll ${WIN_DIR}\\${SRC_SUBDIR}\\AssemblyInfo.cs ${WIN_DIR}\\${SRC_SUBDIR}\\ModelsAndConfig.cs ${WIN_DIR}\\${SRC_SUBDIR}\\FeishuReactionCatalog.cs ${WIN_DIR}\\${SRC_SUBDIR}\\LarkCliClient.cs ${WIN_DIR}\\${SRC_SUBDIR}\\WashiTheme.cs ${WIN_DIR}\\${SRC_SUBDIR}\\StrategyEvolution.cs ${WIN_DIR}\\${SRC_SUBDIR}\\FeishuUiaReader.cs ${WIN_DIR}\\${SRC_SUBDIR}\\WindowCapture.cs ${WIN_DIR}\\${SRC_SUBDIR}\\LlmClient.cs ${WIN_DIR}\\${SRC_SUBDIR}\\InputAndClipboard.cs ${WIN_DIR}\\${SRC_SUBDIR}\\UpdateChecker.cs ${WIN_DIR}\\${SRC_SUBDIR}\\UpdateWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\OverlayWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\ChatBadgeWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\OnboardingWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\SetupWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\EvolutionCenterWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\Program.cs"

if [[ "$MODE" != "verify" ]]; then
echo "==> Stopping any previous LarkPredict process and swapping binary"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "taskkill /F /IM LarkPredictWin.exe >nul 2>&1 & taskkill /F /IM LarkPredict.exe >nul 2>&1 & ping -n 2 127.0.0.1 >nul & move /Y \"${WIN_DIR}\\LarkPredict.tmp.exe\" \"${WIN_DIR}\\LarkPredict.exe\" >nul & dir \"${WIN_DIR}\\LarkPredict.exe\" | findstr LarkPredict.exe"

echo "==> Checking PE FileVersionInfo metadata"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "powershell -NoProfile -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; (Get-Item '${WIN_DIR}\\LarkPredict.exe').VersionInfo | Select-Object ProductName,FileVersion,ProductVersion,FileDescription | Format-List\"" || true
fi

if [[ "$MODE" == "build" ]]; then
  exit 0
fi

make_task_xml() {
  local task_name="$1"
  local args="$2"
  local out_file="$3"
  local exe_name="${4:-LarkPredict.exe}"
  python3 - "$task_name" "$args" "$out_file" "$exe_name" "$WIN_DOMAIN_USER" "$WIN_DIR" <<'PY'
import sys, pathlib
name, args, out, exe_name, domain_user, win_dir = sys.argv[1:7]
args_xml = f"<Arguments>{args}</Arguments>" if args else ""
xml = f"""<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>{domain_user}</Author>
    <Description>LarkPredict Windows Alpha ({name})</Description>
    <URI>\\{name}</URI>
  </RegistrationInfo>
  <Principals>
    <Principal id="Author">
      <UserId>{domain_user}</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>false</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>5</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>{win_dir}\\{exe_name}</Command>
      {args_xml}
      <WorkingDirectory>{win_dir}</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"""
pathlib.Path(out).write_bytes(b"\xff\xfe" + xml.encode("utf-16le"))
PY
}

TMP_TEST_XML="$(mktemp)"
TMP_FRESH_XML="$(mktemp)"
TMP_RUN_XML="$(mktemp)"
trap 'rm -f "$TMP_TEST_XML" "$TMP_FRESH_XML" "$TMP_RUN_XML"' EXIT

if [[ "$MODE" == "verify" ]]; then
  echo "==> Running isolated verify cold-start self-test (never touches running LarkPredict.exe)"
  ssh "${SSH_OPTS[@]}" "$WIN_HOST" "rmdir /S /Q \"${WIN_DIR}\\verify-selftest\" >nul 2>&1 || ver >nul"
  make_task_xml "LarkPredictAlphaVerifyTest" "--data-dir=${WIN_DIR}\\verify-selftest --self-test" "$TMP_TEST_XML" "LarkPredict.verify.exe"
  scp "${SCP_OPTS[@]}" "$TMP_TEST_XML" "${WIN_HOST}:${WIN_DIR_UNIX}/verify-test-task.xml"
  ssh "${SSH_OPTS[@]}" "$WIN_HOST" "schtasks /Create /TN LarkPredictAlphaVerifyTest /XML \"${WIN_DIR}\\verify-test-task.xml\" /F >nul && schtasks /Run /TN LarkPredictAlphaVerifyTest >nul"
  sleep 3
  VERIFY_OUTPUT="$(ssh "${SSH_OPTS[@]}" "$WIN_HOST" "powershell -NoProfile -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$p='${WIN_DIR}\\verify-selftest\\self-test.txt'; if(Test-Path \$p){ Get-Content -Encoding UTF8 \$p } else { Write-Output NO_VERIFY_SELFTEST_OUTPUT }\"")"
  printf '%s\n' "$VERIFY_OUTPUT"
  ssh "${SSH_OPTS[@]}" "$WIN_HOST" "schtasks /Delete /TN LarkPredictAlphaVerifyTest /F >nul 2>&1 & rmdir /S /Q \"${WIN_DIR}\\verify-selftest\" >nul 2>&1 & del /F /Q \"${WIN_DIR}\\LarkPredict.verify.exe\" >nul 2>&1 & del /F /Q \"${WIN_DIR}\\verify-test-task.xml\" >nul 2>&1 & rmdir /S /Q \"${WIN_DIR}\\src-verify\" >nul 2>&1 || ver >nul"
  if [[ "$VERIFY_OUTPUT" == SELF_TEST_OK* ]]; then
    exit 0
  fi
  exit 1
fi

echo "==> Running Session-1 Cold-Start Simulation (--data-dir isolated --self-test)"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "rmdir /S /Q \"${WIN_DIR}\\fresh-selftest\" >nul 2>&1 || ver >nul"
make_task_xml "LarkPredictAlphaFreshTest" "--data-dir=${WIN_DIR}\\fresh-selftest --self-test" "$TMP_FRESH_XML"
scp "${SCP_OPTS[@]}" "$TMP_FRESH_XML" "${WIN_HOST}:${WIN_DIR_UNIX}/fresh-test-task.xml"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "schtasks /Create /TN LarkPredictAlphaFreshTest /XML \"${WIN_DIR}\\fresh-test-task.xml\" /F >nul && schtasks /Run /TN LarkPredictAlphaFreshTest >nul"
sleep 3
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "powershell -NoProfile -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$p='${WIN_DIR}\\fresh-selftest\\self-test.txt'; if(Test-Path \$p){ Get-Content -Encoding UTF8 \$p } else { Write-Output NO_FRESH_SELFTEST_OUTPUT }\""
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "schtasks /Delete /TN LarkPredictAlphaFreshTest /F >nul 2>&1 & rmdir /S /Q \"${WIN_DIR}\\fresh-selftest\" >nul 2>&1 || ver >nul"

if [[ "$MODE" == "selftest" ]]; then
  exit 0
fi

if [[ "$MODE" == "package" ]]; then
  echo "==> Packaging zero-manual portable Alpha zip ($ZIP_NAME)"
  DIST_DIR="$ROOT_DIR/dist"
  STAGE_DIR="$(mktemp -d)"
  mkdir -p "$DIST_DIR"
  scp "${SCP_OPTS[@]}" "${WIN_HOST}:${WIN_DIR_UNIX}/LarkPredict.exe" "$STAGE_DIR/LarkPredict.exe"
  rm -f "$DIST_DIR/$ZIP_NAME"
  python3 - "$STAGE_DIR" "$DIST_DIR/$ZIP_NAME" <<'PY'
import os, sys, zipfile
stage_dir, out_zip = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    zf.write(os.path.join(stage_dir, "LarkPredict.exe"), arcname="LarkPredict.exe")
PY
  rm -rf "$STAGE_DIR"
  ls -lh "$DIST_DIR/$ZIP_NAME"
fi

echo "==> Launching LarkPredict.exe in Session 1 (preserving owner config via auto-migration)"
make_task_xml "LarkPredictWinAlpha" "" "$TMP_RUN_XML"
scp "${SCP_OPTS[@]}" "$TMP_RUN_XML" "${WIN_HOST}:${WIN_DIR_UNIX}/run-task.xml"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "schtasks /Create /TN LarkPredictWinAlpha /XML \"${WIN_DIR}\\run-task.xml\" /F >nul && schtasks /Run /TN LarkPredictWinAlpha >nul"
sleep 2.5
ssh "${SSH_OPTS[@]}" "$WIN_HOST" 'tasklist /FI "IMAGENAME eq LarkPredict.exe" /FO TABLE'
ssh "${SSH_OPTS[@]}" "$WIN_HOST" 'powershell -NoProfile -Command "[Console]::OutputEncoding=[Text.Encoding]::UTF8; $lp=[IO.Path]::Combine([Environment]::GetFolderPath(28),'\''LarkPredict'\'','\''logs'\'','\''lark-predict.log'\''); if(Test-Path $lp){ Get-Content -Encoding UTF8 $lp -Tail 12 }"'
ssh "${SSH_OPTS[@]}" "$WIN_HOST" 'schtasks /Delete /TN LarkPredictWinAlpha /F >nul 2>&1' || true
