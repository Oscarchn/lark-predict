#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
WIN_HOST="${LARK_PREDICT_WIN_HOST:?Set LARK_PREDICT_WIN_HOST (e.g. 192.0.2.10 or your Windows SSH host)}"
WIN_USER="${LARK_PREDICT_WIN_USER:?Set LARK_PREDICT_WIN_USER (e.g. alice)}"
WIN_DOMAIN_USER="${LARK_PREDICT_WIN_DOMAIN_USER:-$WIN_USER}"
WIN_DIR="${LARK_PREDICT_WIN_DIR:-C:\\lark-predict-mvp}"
WIN_DIR_UNIX="${WIN_DIR//\\//}"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o "User=$WIN_USER")
SCP_OPTS=(-q -o BatchMode=yes -o ConnectTimeout=10 -o "User=$WIN_USER")

MODE="${1:-deploy}"        # build | selftest | deploy | package | verify
FLAVOR="${2:-public}"      # internal | public

DEFINE_FLAG=""
ZIP_NAME="LarkPredict-Win-v0.1-alpha-public.zip"
if [[ "$FLAVOR" == "internal" ]]; then
  DEFINE_FLAG="/define:INTERNAL_ALPHA"
  ZIP_NAME="LarkPredict-Win-v0.1-alpha.zip"
fi

SRC_SUBDIR="src"
COMPILE_EXE_NAME="LarkPredict.tmp.exe"
if [[ "$MODE" == "verify" ]]; then
  SRC_SUBDIR="src-verify"
  COMPILE_EXE_NAME="LarkPredict.verify.exe"
fi

echo "==> Ensuring remote directories exist on ${WIN_HOST}"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "if not exist \"${WIN_DIR}\\${SRC_SUBDIR}\" (mkdir \"${WIN_DIR}\\${SRC_SUBDIR}\") & if not exist \"${WIN_DIR}\\assets\" (mkdir \"${WIN_DIR}\\assets\") & if not exist \"${WIN_DIR}\\release\" (mkdir \"${WIN_DIR}\\release\")"

echo "==> Uploading Windows Alpha C# sources, manifest & Bear 2 icon assets"
scp "${SCP_OPTS[@]}" \
  "$ROOT_DIR/app.manifest" \
  "${WIN_HOST}:${WIN_DIR_UNIX}/"
scp "${SCP_OPTS[@]}" \
  "$ROOT_DIR"/assets/larkpredict.ico \
  "$ROOT_DIR"/assets/larkpredict-bear-128.png \
  "${WIN_HOST}:${WIN_DIR_UNIX}/assets/"
scp "${SCP_OPTS[@]}" \
  "$ROOT_DIR"/src/*.cs \
  "${WIN_HOST}:${WIN_DIR_UNIX}/${SRC_SUBDIR}/"

echo "==> Compiling ${COMPILE_EXE_NAME} (flavor=$FLAVOR, standalone .NET 4.x x64 with Bear 2 icon)"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe /nologo /target:winexe /optimize+ /platform:x64 ${DEFINE_FLAG} /main:LarkPredictWin.Program /win32manifest:${WIN_DIR}\\app.manifest /win32icon:${WIN_DIR}\\assets\\larkpredict.ico /resource:${WIN_DIR}\\assets\\larkpredict-bear-128.png,LarkPredict.Bear128.png /out:${WIN_DIR}\\${COMPILE_EXE_NAME} /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\PresentationFramework.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\PresentationCore.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\WindowsBase.dll /reference:System.Xaml.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Security.dll /reference:System.Net.Http.dll /reference:System.Web.Extensions.dll /reference:System.Core.dll ${WIN_DIR}\\${SRC_SUBDIR}\\AssemblyInfo.cs ${WIN_DIR}\\${SRC_SUBDIR}\\ModelsAndConfig.cs ${WIN_DIR}\\${SRC_SUBDIR}\\FeishuReactionCatalog.cs ${WIN_DIR}\\${SRC_SUBDIR}\\LarkCliClient.cs ${WIN_DIR}\\${SRC_SUBDIR}\\WashiTheme.cs ${WIN_DIR}\\${SRC_SUBDIR}\\StrategyEvolution.cs ${WIN_DIR}\\${SRC_SUBDIR}\\FeishuUiaReader.cs ${WIN_DIR}\\${SRC_SUBDIR}\\WindowCapture.cs ${WIN_DIR}\\${SRC_SUBDIR}\\LlmClient.cs ${WIN_DIR}\\${SRC_SUBDIR}\\InputAndClipboard.cs ${WIN_DIR}\\${SRC_SUBDIR}\\OverlayWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\ChatBadgeWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\OnboardingWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\SetupWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\EvolutionCenterWindow.cs ${WIN_DIR}\\${SRC_SUBDIR}\\Program.cs"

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
