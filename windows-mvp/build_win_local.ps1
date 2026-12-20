param(
    [string]$Version = "",
    [ValidateSet("public", "internal")]
    [string]$Flavor = "public",
    [string]$OutputDir = "",
    [switch]$SkipSelfTest,
    [switch]$NoSyncVersion
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = (Resolve-Path (Join-Path $ScriptDir "..")).Path

if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content -LiteralPath (Join-Path $RepoRoot "VERSION") -Raw -Encoding UTF8).Trim()
}
$Version = $Version.Trim() -replace '^[vV]', ''

if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$') {
    throw "Invalid SemVer version: '$Version'"
}

$CoreVer = ($Version -split '-', 2)[0]
$WinFileVer = "$CoreVer.0"

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $ScriptDir "dist"
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (-not $NoSyncVersion) {
    Write-Host "==> Syncing Windows version metadata to $Version (FileVersion=$WinFileVer)"
    [System.IO.File]::WriteAllText((Join-Path $RepoRoot "VERSION"), "$Version`n", $Utf8NoBom)

    $AsmPath = Join-Path $ScriptDir "src\AssemblyInfo.cs"
    $AsmTxt = [System.IO.File]::ReadAllText($AsmPath, $Utf8NoBom)
    $AsmTxt = [regex]::Replace($AsmTxt, 'AssemblyVersion\("[^"]+"\)', "AssemblyVersion(`"$WinFileVer`")")
    $AsmTxt = [regex]::Replace($AsmTxt, 'AssemblyFileVersion\("[^"]+"\)', "AssemblyFileVersion(`"$WinFileVer`")")
    $AsmTxt = [regex]::Replace($AsmTxt, 'AssemblyInformationalVersion\("[^"]+"\)', "AssemblyInformationalVersion(`"$Version`")")
    [System.IO.File]::WriteAllText($AsmPath, $AsmTxt, $Utf8NoBom)

    $McPath = Join-Path $ScriptDir "src\ModelsAndConfig.cs"
    $McTxt = [System.IO.File]::ReadAllText($McPath, $Utf8NoBom)
    $McRegex = [regex]'public const string Version = "[^"]+";'
    if (-not $McRegex.IsMatch($McTxt)) {
        throw "Failed to locate AppMeta.Version in $McPath"
    }
    $McTxt = $McRegex.Replace($McTxt, "public const string Version = `"$Version`";", 1)
    [System.IO.File]::WriteAllText($McPath, $McTxt, $Utf8NoBom)
}

$FwDir = Join-Path $env:windir "Microsoft.NET\Framework64\v4.0.30319"
$CscPath = Join-Path $FwDir "csc.exe"
if (-not (Test-Path -LiteralPath $CscPath)) {
    throw ".NET Framework 4.x csc.exe not found at $CscPath"
}

function Resolve-WpfDll {
    param([string]$DllName)
    $Candidates = @(
        (Join-Path $FwDir "WPF\$DllName"),
        (Join-Path ${env:ProgramFiles(x86)} "Reference Assemblies\Microsoft\Framework\.NETFramework\v4.8\$DllName"),
        (Join-Path ${env:ProgramFiles(x86)} "Reference Assemblies\Microsoft\Framework\.NETFramework\v4.7.2\$DllName"),
        (Join-Path ${env:ProgramFiles(x86)} "Reference Assemblies\Microsoft\Framework\.NETFramework\v4.6.2\$DllName")
    )
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) {
            return $c
        }
    }
    throw "Required WPF assembly '$DllName' not found in: $($Candidates -join ', ')"
}

$ManifestPath = Join-Path $ScriptDir "app.manifest"
$IconPath = Join-Path $ScriptDir "assets\larkpredict.ico"
$Bear128Path = Join-Path $ScriptDir "assets\larkpredict-bear-128.png"
$PostmanDir = Join-Path $RepoRoot "assets\postman-bear"

$ResourceSpecs = @(
    @{ Path = $Bear128Path; Name = "LarkPredict.Bear128.png" },
    @{ Path = (Join-Path $PostmanDir "bear_peek.png"); Name = "LarkPredict.PostmanPeek.png" },
    @{ Path = (Join-Path $PostmanDir "bear_walk.png"); Name = "LarkPredict.PostmanWalk.png" },
    @{ Path = (Join-Path $PostmanDir "bear_pull.png"); Name = "LarkPredict.PostmanPull.png" },
    @{ Path = (Join-Path $PostmanDir "bear_offer.png"); Name = "LarkPredict.PostmanOffer.png" },
    @{ Path = (Join-Path $PostmanDir "bear_happy.png"); Name = "LarkPredict.PostmanHappy.png" },
    @{ Path = (Join-Path $PostmanDir "bear_leave.png"); Name = "LarkPredict.PostmanLeave.png" }
)

foreach ($reqPath in @($ManifestPath, $IconPath) + ($ResourceSpecs | ForEach-Object { $_.Path })) {
    if (-not (Test-Path -LiteralPath $reqPath)) {
        throw "Required Windows build asset missing: $reqPath"
    }
}

$SrcDir = Join-Path $ScriptDir "src"
$SourceFiles = @(Get-ChildItem -LiteralPath $SrcDir -Filter "*.cs" | Sort-Object Name | ForEach-Object { $_.FullName })
if ($SourceFiles.Count -eq 0) {
    throw "No C# source files found under $SrcDir"
}

$StageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("lark-predict-win-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

try {
    $ExePath = Join-Path $StageDir "LarkPredict.exe"
    $CscArgs = New-Object System.Collections.Generic.List[string]
    $CscArgs.Add("/nologo")
    $CscArgs.Add("/target:winexe")
    $CscArgs.Add("/optimize+")
    $CscArgs.Add("/platform:x64")
    $CscArgs.Add("/codepage:65001")
    $CscArgs.Add("/utf8output")
    if ($Flavor -eq "internal") {
        $CscArgs.Add("/define:INTERNAL_ALPHA")
    }
    $CscArgs.Add("/main:LarkPredictWin.Program")
    $CscArgs.Add("/win32manifest:$ManifestPath")
    $CscArgs.Add("/win32icon:$IconPath")

    foreach ($res in $ResourceSpecs) {
        $CscArgs.Add("/resource:$($res.Path),$($res.Name)")
    }

    $CscArgs.Add("/out:$ExePath")
    $CscArgs.Add("/reference:$(Resolve-WpfDll 'PresentationFramework.dll')")
    $CscArgs.Add("/reference:$(Resolve-WpfDll 'PresentationCore.dll')")
    $CscArgs.Add("/reference:$(Resolve-WpfDll 'WindowsBase.dll')")
    foreach ($sysRef in @(
        "System.Xaml.dll",
        "System.Windows.Forms.dll",
        "System.Drawing.dll",
        "System.Security.dll",
        "System.Net.Http.dll",
        "System.Web.Extensions.dll",
        "System.Core.dll",
        "System.IO.Compression.dll",
        "System.IO.Compression.FileSystem.dll"
    )) {
        $CscArgs.Add("/reference:$sysRef")
    }
    foreach ($src in $SourceFiles) {
        $CscArgs.Add($src)
    }

    Write-Host "==> Compiling LarkPredict.exe (v$Version, flavor=$Flavor, $($SourceFiles.Count) C# files)"
    & $CscPath @CscArgs
    if ($LASTEXITCODE -ne 0) {
        throw "csc.exe failed with exit code $LASTEXITCODE"
    }
    if (-not (Test-Path -LiteralPath $ExePath)) {
        throw "Expected executable missing after compile: $ExePath"
    }

    $Header = [System.IO.File]::ReadAllBytes($ExePath)[0..1]
    if ($Header[0] -ne 0x4D -or $Header[1] -ne 0x5A) {
        throw "Invalid PE header in compiled executable: $ExePath"
    }

    Write-Host "==> PE FileVersionInfo"
    (Get-Item -LiteralPath $ExePath).VersionInfo |
        Select-Object ProductName, FileVersion, ProductVersion, FileDescription |
        Format-List | Out-String | Write-Host

    if (-not $SkipSelfTest) {
        Write-Host "==> Running isolated cold-start --self-test"
        $SelfTestDir = Join-Path $StageDir "selftest"
        New-Item -ItemType Directory -Force -Path $SelfTestDir | Out-Null

        $Psi = New-Object System.Diagnostics.ProcessStartInfo
        $Psi.FileName = $ExePath
        $Psi.Arguments = "--data-dir `"$SelfTestDir`" --self-test"
        $Psi.WorkingDirectory = $StageDir
        $Psi.UseShellExecute = $false

        $Proc = [System.Diagnostics.Process]::Start($Psi)
        if (-not $Proc.WaitForExit(60000)) {
            try { $Proc.Kill() } catch { }
            throw "LarkPredict.exe --self-test timed out after 60s"
        }

        $ReportPath = Join-Path $SelfTestDir "self-test.txt"
        $Report = if (Test-Path -LiteralPath $ReportPath) {
            (Get-Content -LiteralPath $ReportPath -Raw -Encoding UTF8).Trim()
        } else {
            "NO_SELFTEST_OUTPUT"
        }
        Write-Host $Report
        if ($Proc.ExitCode -ne 0 -or -not $Report.StartsWith("SELF_TEST_OK")) {
            throw "LarkPredict.exe --self-test failed (exit=$($Proc.ExitCode)): $Report"
        }
    }

    $ZipName = if ($Flavor -eq "internal") {
        "LarkPredict-Win-v$Version-internal.zip"
    } else {
        "LarkPredict-Win-v$Version.zip"
    }
    $ZipPath = Join-Path $OutputDir $ZipName
    if (Test-Path -LiteralPath $ZipPath) {
        Remove-Item -LiteralPath $ZipPath -Force
    }

    Write-Host "==> Packaging $ZipPath"
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $Archive = [System.IO.Compression.ZipFile]::Open($ZipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $Archive,
            $ExePath,
            "LarkPredict.exe",
            [System.IO.Compression.CompressionLevel]::Optimal
        ) | Out-Null
    } finally {
        $Archive.Dispose()
    }

    $Item = Get-Item -LiteralPath $ZipPath
    Write-Host "==> Windows archive ready: $($Item.FullName) ($($Item.Length) bytes)"
} finally {
    if (Test-Path -LiteralPath $StageDir) {
        Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
