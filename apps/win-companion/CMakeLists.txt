cmake_minimum_required(VERSION 3.24)
project(SunDeckWinCompanion VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Skeleton only — Milestone 2+ will configure:
# - Win32 GUI executable target (WIN32) linking user32, shell32, and Edge WebView2 SDK
#   (dynamic WebView2Loader.dll distributed alongside the installer)
# - vcpkg dependencies (MIT/Apache-2.0/BSD/ISC/BSL-1.0 whitelist only):
#     find_package(Boost CONFIG REQUIRED COMPONENTS beast)
#     find_package(OpenSSL REQUIRED)
#     find_package(nlohmann_json CONFIG REQUIRED)
#     find_package(unofficial-sodium CONFIG REQUIRED)
#     find_package(spdlog CONFIG REQUIRED)
#     find_package(webview2 CONFIG REQUIRED)
#     find_package(wil CONFIG REQUIRED)
# - Unit test target under tests/:
#     find_package(Catch2 3 CONFIG REQUIRED)
#
# Compliance red line: NEVER link or include GPL/LGPL Qt or Sunshine/Moonlight code.
