#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# SunDeck Windows Companion build/package script skeleton.
# Milestone 2/4 will implement:
#   - CMake Release configure & build with vcpkg + MSVC (C++20 + Win32 + WebView2)
#   - Bundle dynamic WebView2Loader.dll alongside SunDeckWinCompanion.exe
#   - Frontend production bundle (React + TypeScript + Tailwind CSS v4)
#   - Inno Setup / MSIX installer packaging (no GPL/LGPL Qt or Sunshine/Moonlight binaries)

Write-Error "TODO: Windows build and packaging is scheduled for Milestone 2/4."
exit 1
