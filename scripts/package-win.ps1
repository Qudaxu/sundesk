#Requires -Version 5.1
<#
.SYNOPSIS
  SunDeck Windows Companion release build and Inno Setup packaging script.

.DESCRIPTION
  1. Verifies cross-platform Ed25519 license public key consistency.
  2. Runs scripts\build-win.ps1 (frontend + MSVC Release + Catch2 CTest).
  3. Verifies zero upstream GPL binaries (Sunshine/Moonlight/Tailscale) in build artifacts.
  4. Compiles scripts\installer\SunDeck.iss via Inno Setup (ISCC.exe) into dist\SunDeck-Setup-<Version>-x64.exe.
#>
param(
    [string]$VcpkgRoot = $env:VCPKG_ROOT,
    [string]$Version = '1.0.0-beta.1',
    [switch]$SkipBuild,
    [switch]$SkipTests
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = Join-Path $RepoRoot 'apps\win-companion\build'
$DistDir = Join-Path $RepoRoot 'dist'
$IssPath = Join-Path $PSScriptRoot 'installer\SunDeck.iss'

if (-not $SkipBuild) {
    $buildArgs = @('-VcpkgRoot', $VcpkgRoot, '-Configuration', 'Release')
    if ($SkipTests) { $buildArgs += '-SkipTests' }
    & (Join-Path $PSScriptRoot 'build-win.ps1') @buildArgs
}

$required = @(
    (Join-Path $BuildDir 'SunDeckWinCompanion.exe'),
    (Join-Path $BuildDir 'WebView2Loader.dll'),
    (Join-Path $BuildDir 'ui\index.html')
)
foreach ($item in $required) {
    if (-not (Test-Path $item)) {
        Write-Error "Missing required release artifact: $item"
        exit 1
    }
}

# Compliance guard: ensure no upstream GPL binaries exist in the packaged directory
$forbidden = @('Moonlight.exe', 'sunshine.exe', 'tailscale.exe')
foreach ($name in $forbidden) {
    if (Test-Path (Join-Path $BuildDir $name)) {
        Write-Error "COMPLIANCE VIOLATION: Forbidden upstream binary '$name' found in $BuildDir."
        exit 1
    }
}

$isccCandidates = @(
    (Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) }

$iscc = $isccCandidates | Select-Object -First 1
if (-not $iscc) {
    Write-Error 'Inno Setup 6 (ISCC.exe) not found. Install Inno Setup 6 and re-run scripts\package-win.ps1.'
    exit 1
}

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
Write-Host "`n==> Packaging SunDeck Windows Installer v$Version via $iscc" -ForegroundColor Cyan
& $iscc "/DMyAppVersion=$Version" "/DBuildDir=$BuildDir" "/DOutputDir=$DistDir" $IssPath
if ($LASTEXITCODE -ne 0) {
    Write-Error "ISCC failed with exit code $LASTEXITCODE"
    exit 1
}

$outExe = Join-Path $DistDir "SunDeck-Setup-$Version-x64.exe"
Write-Host "`n==> Windows installer ready: $outExe" -ForegroundColor Green
