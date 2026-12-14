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

MODE="${1:-run}" # build | run

echo "==> Ensuring $WIN_DIR exists on ${WIN_HOST}"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "if not exist \"$WIN_DIR\" mkdir \"$WIN_DIR\""

echo "==> Uploading FeishuUiaProbe.cs and app.manifest"
scp "${SCP_OPTS[@]}" \
  "$ROOT_DIR/FeishuUiaProbe.cs" \
  "$ROOT_DIR/app.manifest" \
  "${WIN_HOST}:${WIN_DIR_UNIX}/"

echo "==> Compiling FeishuUiaProbe.exe with built-in .NET Framework 4.x csc.exe"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe /nologo /target:winexe /optimize+ /platform:x64 /win32manifest:${WIN_DIR}\\app.manifest /out:${WIN_DIR}\\FeishuUiaProbe.exe /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\UIAutomationClient.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\UIAutomationTypes.dll /reference:C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\WPF\\WindowsBase.dll /reference:System.Drawing.dll /reference:System.Core.dll ${WIN_DIR}\\FeishuUiaProbe.cs"

if [[ "$MODE" == "build" ]]; then
  echo "==> Build succeeded (skipping Session-1 run)."
  exit 0
fi

echo "==> Running FeishuUiaProbe.exe in Session 1 via temporary interactive scheduled task"
TASK_XML="$(mktemp)"
trap 'rm -f "$TASK_XML"' EXIT

python3 - "$TASK_XML" "$WIN_DOMAIN_USER" "$WIN_DIR" <<'PY'
import sys, pathlib
out, domain_user, win_dir = sys.argv[1:4]
xml = f"""<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>{domain_user}</Author>
    <Description>One-shot read-only UIA probe for LarkPredict Windows MVP</Description>
    <URI>\\LarkPredictProbe</URI>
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
    <Hidden>true</Hidden>
    <ExecutionTimeLimit>PT1M</ExecutionTimeLimit>
    <Priority>5</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>{win_dir}\\FeishuUiaProbe.exe</Command>
      <Arguments>{win_dir}\\probe-report.txt</Arguments>
      <WorkingDirectory>{win_dir}</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"""
pathlib.Path(out).write_bytes(b"\xff\xfe" + xml.encode("utf-16le"))
PY

scp "${SCP_OPTS[@]}" "$TASK_XML" "${WIN_HOST}:${WIN_DIR_UNIX}/probe-task.xml"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "if exist \"${WIN_DIR}\\probe-report.txt\" del /f /q \"${WIN_DIR}\\probe-report.txt\" & schtasks /Create /TN LarkPredictProbe /XML \"${WIN_DIR}\\probe-task.xml\" /F && schtasks /Run /TN LarkPredictProbe"

echo "==> Waiting for probe-report.txt..."
for i in 1 2 3 4 5 6 7 8; do
  sleep 1
  if ssh "${SSH_OPTS[@]}" "$WIN_HOST" "if exist \"${WIN_DIR}\\probe-report.txt\" exit 0 else exit 1"; then
    break
  fi
done

echo "==> Probe Report:"
ssh "${SSH_OPTS[@]}" "$WIN_HOST" "powershell -NoProfile -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; if(Test-Path '${WIN_DIR}\\probe-report.txt'){ Get-Content -Encoding UTF8 '${WIN_DIR}\\probe-report.txt' } else { Write-Output 'NO_REPORT_YET' }\""

ssh "${SSH_OPTS[@]}" "$WIN_HOST" 'schtasks /Delete /TN LarkPredictProbe /F >nul 2>&1' || true
