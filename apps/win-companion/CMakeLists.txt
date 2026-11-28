# SunDeck Win Companion — Milestone 2 build definition.
#
# Layered targets (MILESTONE_2_PLAN §2.1):
#   1. sundeck_keymap_core  — pure C++20 STATIC library, no <windows.h>,
#      fully deterministic & unit-testable (VirtualKeys / KeymapConfig /
#      KeymapEngine / Redactor).
#   2. sundeck_win_tests    — Catch2 v3 executable linked against the core.
#   3. SunDeckWinCompanion  — WIN32 GUI executable (tray + WH_KEYBOARD_LL +
#      WebView2 settings window).
#
# Compliance red lines (AGENTS.md): every dependency below is on the
# permissive whitelist; never add GPL/AGPL/LGPL (e.g. Qt) or any
# Sunshine/Moonlight source/headers/libs.

cmake_minimum_required(VERSION 3.24)

project(SunDeckWinCompanion VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
    enable_language(RC)
endif()

# -----------------------------------------------------------------------
# 1) Pure C++20 keymap core (platform independent)
# -----------------------------------------------------------------------
add_library(sundeck_keymap_core STATIC
    src/keymap/KeymapConfig.cpp
    src/keymap/KeymapEngine.cpp
    src/logging/Redactor.cpp
)
add_library(SunDeck::KeymapCore ALIAS sundeck_keymap_core)
target_include_directories(sundeck_keymap_core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/src)
target_link_libraries(sundeck_keymap_core
    PRIVATE nlohmann_json::nlohmann_json)
if(MSVC)
    target_compile_options(sundeck_keymap_core PRIVATE /W4 /utf-8 /permissive-)
else()
    target_compile_options(sundeck_keymap_core PRIVATE -Wall -Wextra)
endif()

# -----------------------------------------------------------------------
# 2) Catch2 v3 unit tests
# -----------------------------------------------------------------------
find_package(Catch2 3 CONFIG REQUIRED)
# Catch2 v3 ships its CMake helper modules next to its package config; make
# sure include(Catch) / catch_discover_tests resolve on all layouts.
if(Catch2_DIR)
    list(APPEND CMAKE_MODULE_PATH "${Catch2_DIR}")
endif()
add_executable(sundeck_win_tests
    tests/KeymapConfigTests.cpp
    tests/KeymapEngineTests.cpp
    tests/RedactorTests.cpp
)
target_link_libraries(sundeck_win_tests PRIVATE
    SunDeck::KeymapCore
    Catch2::Catch2WithMain)
if(MSVC)
    target_compile_options(sundeck_win_tests PRIVATE /W4 /utf-8 /permissive-)
endif()
include(CTest)
include(Catch)
catch_discover_tests(sundeck_win_tests)

# -----------------------------------------------------------------------
# 3) Windows GUI application
# -----------------------------------------------------------------------
if(WIN32)
    find_package(spdlog CONFIG REQUIRED)
    find_package(nlohmann_json CONFIG REQUIRED)
    find_package(wil CONFIG REQUIRED)

    # WebView2 SDK: the vcpkg "webview2" port ships headers (and the runtime
    # DLL under installed/bin). Prefer its unofficial CMake package when the
    # port provides one, fall back to raw header discovery otherwise; the app
    # resolves WebView2Loader.dll at runtime via LoadLibrary so no import
    # library is needed either way.
    find_package(unofficial-webview2 CONFIG QUIET)
    if(TARGET unofficial::webview2)
        set(SUNDECK_WEBVIEW2_TARGET unofficial::webview2)
        set(WEBVIEW2_INCLUDE_DIR "")
    else()
        find_path(WEBVIEW2_INCLUDE_DIR NAMES WebView2.h REQUIRED)
        set(SUNDECK_WEBVIEW2_TARGET "")
    endif()

    # Locate WebView2Loader.dll for the post-build copy.
    set(_webview2_dll_hints
        "${CMAKE_BINARY_DIR}/vcpkg_installed/${VCPKG_TARGET_TRIPLET}/bin"
        "${CMAKE_BINARY_DIR}/vcpkg_installed/${VCPKG_TARGET_TRIPLET}/debug/bin"
        "$ENV{VCPKG_ROOT}/installed/${VCPKG_TARGET_TRIPLET}/bin"
        "$ENV{VCPKG_ROOT}/installed/${VCPKG_TARGET_TRIPLET}/debug/bin"
    )
    find_file(WEBVIEW2_LOADER_DLL
        NAMES WebView2Loader.dll
        HINTS ${_webview2_dll_hints}
        NO_DEFAULT_PATH)

    add_executable(SunDeckWinCompanion WIN32
        src/main.cpp
        src/app.manifest
        src/app.rc
        src/hook/FocusMonitor.cpp
        src/hook/KeyInjector.cpp
        src/hook/KeyboardHookService.cpp
        src/logging/AsyncLogger.cpp
        src/ui/TrayController.cpp
        src/ui/SettingsWindow.cpp
    )
    add_executable(SunDeck::WinCompanion ALIAS SunDeckWinCompanion)

    target_link_libraries(SunDeckWinCompanion PRIVATE
        SunDeck::KeymapCore
        spdlog::spdlog
        WIL::WIL
        ${SUNDECK_WEBVIEW2_TARGET}
        nlohmann_json::nlohmann_json
        user32 shell32 ole32 shlwapi advapi32 dwmapi
    )
    if(NOT "${WEBVIEW2_INCLUDE_DIR}" STREQUAL "")
        target_include_directories(SunDeckWinCompanion PRIVATE ${WEBVIEW2_INCLUDE_DIR})
    endif()

    target_compile_definitions(SunDeckWinCompanion PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN)
    target_compile_options(SunDeckWinCompanion PRIVATE /W4 /utf-8 /permissive-)

    # Post-build: ship WebView2Loader.dll next to the exe (dynamic loader).
    if(WEBVIEW2_LOADER_DLL)
        add_custom_command(TARGET SunDeckWinCompanion POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                    "${WEBVIEW2_LOADER_DLL}"
                    $<TARGET_FILE_DIR:SunDeckWinCompanion>
            COMMAND ${CMAKE_COMMAND} -E echo
                    "Copied WebView2Loader.dll next to SunDeckWinCompanion.exe")
    else()
        message(WARNING
            "WebView2Loader.dll not found in the vcpkg install tree; it will not "
            "be copied next to SunDeckWinCompanion.exe. Place it in the exe "
            "directory manually before running the app.")
    endif()

    # Post-build: copy the built frontend (frontend/dist -> build/ui).
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/frontend/dist")
        add_custom_command(TARGET SunDeckWinCompanion POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_directory
                    "${CMAKE_CURRENT_SOURCE_DIR}/frontend/dist"
                    $<TARGET_FILE_DIR:SunDeckWinCompanion>/ui
            COMMAND ${CMAKE_COMMAND} -E echo
                    "Copied frontend/dist to $<TARGET_FILE_DIR:SunDeckWinCompanion>/ui")
    else()
        message(STATUS
            "frontend/dist not present yet — the settings window will show the "
            "embedded fallback page. Run 'npm install && npm run build' in "
            "apps/win-companion/frontend and rebuild to bundle the real UI.")
    endif()
endif()
