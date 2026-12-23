#Requires -Version 5.1
<#
.SYNOPSIS
  SunDeck Windows Companion one-shot build script (Milestone 4).

.DESCRIPTION
  Pipeline (all optional stages controllable via switches):
    1. Frontend build (React 19 + TypeScript + Tailwind v4 -> frontend/dist)
    2. CMake Release configure (Ninja + vcpkg manifest + MSVC + Boost.Beast/OpenSSL)
    3. CMake build (SunDeckWinCompanion.exe + sundeck_win_tests)
    4. CTest run (Catch2 v3 unit tests)
    5. Post-build validation (WebView2Loader.dll + ui\ next to the exe)

  The MSVC environment (vcvars64) is imported automatically via vswhere, so
  the script works from any PowerShell session.

.PARAMETER VcpkgRoot   vcpkg checkout (defaults to $env:VCPKG_ROOT).
.PARAMETER SkipInstall Skip "npm install" (node_modules already present).
.PARAMETER SkipFrontend  Skip the frontend build entirely.
.PARAMETER SkipTests   Skip the CTest stage.
.PARAMETER Configuration Debug | Release (default Release).
#>
param(
    [string]$VcpkgRoot = $env:VCPKG_ROOT,
    [switch]$SkipInstall,
    [switch]$SkipFrontend,
    [switch]$SkipTests,
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $RepoRoot 'apps\win-companion'
$FrontendDir = Join-Path $AppDir 'frontend'
$BuildDir = Join-Path $AppDir 'build'

function Write-Stage([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text) { Write-Host "    $Text" -ForegroundColor Green }

# ---------------------------------------------------------------------------
# 0) Preconditions: vcpkg + MSVC environment
# ---------------------------------------------------------------------------
if (-not $VcpkgRoot -or -not (Test-Path (Join-Path $VcpkgRoot 'scripts\buildsystems\vcpkg.cmake'))) {
    Write-Error @"
VCPKG_ROOT is not set or invalid ('$VcpkgRoot').
Install vcpkg and set the environment variable, e.g.:
  git clone https://github.com/microsoft/vcpkg.git D:\vcpkg
  D:\vcpkg\bootstrap-vcpkg.bat
  setx VCPKG_ROOT D:\vcpkg
"@
    exit 1
}
$env:VCPKG_ROOT = $VcpkgRoot
Write-Stage "Using vcpkg at $VcpkgRoot"

Write-Stage 'Locating Visual Studio 2022 (MSVC v143) and importing vcvars64'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { Write-Error 'vswhere.exe not found; install VS 2022 with C++ tools.'; exit 1 }
$vsPath = & $vswhere -latest -products * `
    -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
    -property installationPath
if (-not $vsPath) { Write-Error 'VS 2022 with MSVC v143 not found.'; exit 1 }
$vcvars = Join-Path $vsPath 'VC\Auxiliary\Build\vcvars64.bat'
if (-not (Test-Path $vcvars)) { Write-Error "vcvars64.bat not found under $vsPath"; exit 1 }

$envDump = cmd /c " `"$vcvars`" >nul && set" | Out-String
foreach ($line in $envDump -split "`r?`n") {
    if ($line -match '^([^=]+)=(.*)$') {
        Set-Item -Path "Env:$($Matches[1])" -Value $Matches[2]
    }
}
# Preserve caller's VCPKG_ROOT in case vcvars64.bat overwrote it with Visual Studio's built-in stub vcpkg.
$env:VCPKG_ROOT = $VcpkgRoot
Write-Ok "MSVC environment imported from $vcvars"

# ---------------------------------------------------------------------------
# 1) Frontend
# ---------------------------------------------------------------------------
if (-not $SkipFrontend) {
    Write-Stage 'Building frontend (React 19 + TypeScript + Tailwind CSS v4)'
    Push-Location $FrontendDir
    try {
        if (-not (Test-Path (Join-Path $FrontendDir 'node_modules'))) {
            if ($SkipInstall) { Write-Error 'node_modules missing and -SkipInstall given.'; exit 1 }
            npm install --no-audit --no-fund
        } elseif (-not $SkipInstall) {
            npm install --no-audit --no-fund
        }
        npm run build
        Write-Ok "frontend bundle -> $FrontendDir\dist"
    } finally {
        Pop-Location
    }
} else {
    Write-Stage 'Skipping frontend build (-SkipFrontend)'
}

# ---------------------------------------------------------------------------
# 2) CMake configure + build
# ---------------------------------------------------------------------------
Write-Stage "CMake configure ($Configuration, Ninja + vcpkg x64-windows)"
Push-Location $AppDir
try {
    & cmake --preset "win-msvc-$($Configuration.ToLower())"
    if ($LASTEXITCODE -ne 0) { Write-Error "CMake configure failed (exit $LASTEXITCODE)."; exit 1 }

    Write-Stage 'CMake build'
    & cmake --build --preset "win-msvc-$($Configuration.ToLower())"
    if ($LASTEXITCODE -ne 0) { Write-Error "CMake build failed (exit $LASTEXITCODE)."; exit 1 }
} finally {
    Pop-Location
}

# ---------------------------------------------------------------------------
# 3) Unit tests
# ---------------------------------------------------------------------------
if (-not $SkipTests) {
    Write-Stage 'Running Catch2 v3 unit tests via CTest'
    & ctest --test-dir $BuildDir --output-on-failure -C $Configuration
    if ($LASTEXITCODE -ne 0) { Write-Error "ctest failed (exit $LASTEXITCODE)."; exit 1 }
    Write-Ok 'all unit tests passed'
} else {
    Write-Stage 'Skipping tests (-SkipTests)'
}

# ---------------------------------------------------------------------------
# 4) Artifact report
# ---------------------------------------------------------------------------
Write-Stage 'Artifacts'
$exe = Join-Path $BuildDir 'SunDeckWinCompanion.exe'
if (Test-Path $exe) { Write-Ok "app: $exe" } else { Write-Error "expected exe missing: $exe" }
$loader = Join-Path $BuildDir 'WebView2Loader.dll'
if (Test-Path $loader) { Write-Ok "webview2 loader: $loader" }
else { Write-Host '    WARNING: WebView2Loader.dll missing next to exe' -ForegroundColor Yellow }
$ui = Join-Path $BuildDir 'ui\index.html'
if (Test-Path $ui) { Write-Ok "frontend assets: $BuildDir\ui" }
else { Write-Host '    WARNING: ui\index.html missing - settings window will show the fallback page' -ForegroundColor Yellow }

Write-Host ''
Write-Host 'Build complete. Run it with:' -ForegroundColor Green
Write-Host "  $exe"
Write-Host "  $exe --settings   (auto-open the settings window)"
