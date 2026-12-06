cmake_minimum_required(VERSION 3.24)

project(SunDeckWinCompanion VERSION 0.1.0 LANGUAGES CXX)

if(POLICY CMP0167)
    cmake_policy(SET CMP0167 NEW)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
    enable_language(RC)
endif()

find_package(nlohmann_json CONFIG REQUIRED)
find_package(OpenSSL REQUIRED)
find_package(unofficial-sodium CONFIG REQUIRED)

add_library(sundeck_sync_core STATIC
    src/clipboard/ClipboardAntiLoop.cpp
    src/license/LicenseVerifier.cpp
    src/logging/Redactor.cpp
    src/setup/EndpointSelector.cpp
    src/setup/MoonlightPresetLogic.cpp
    src/setup/TailscaleStatusParser.cpp
    src/sync/CertPinning.cpp
    src/sync/FileDownloadReceiver.cpp
    src/sync/MultipartBuilder.cpp
    src/sync/PairingUri.cpp
    src/sync/ProtocolMessages.cpp
    src/sync/ReconnectBackoff.cpp
    src/sync/Sha256.cpp
    src/ui/FloatingDockLayout.cpp
)
add_library(SunDeck::SyncCore ALIAS sundeck_sync_core)
target_include_directories(sundeck_sync_core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/src)
target_link_libraries(sundeck_sync_core PUBLIC
    nlohmann_json::nlohmann_json
    OpenSSL::Crypto
    unofficial-sodium::sodium
)
set(SUNDECK_LICENSE_PUBKEY_HEX "" CACHE STRING "Optional Ed25519 license public key in hex")
set(_license_public_key "${SUNDECK_LICENSE_PUBKEY_HEX}")
if(_license_public_key STREQUAL "")
    set(_license_public_key "$ENV{SUNDECK_LICENSE_PUBKEY_HEX}")
endif()
if(NOT _license_public_key STREQUAL "")
    string(LENGTH "${_license_public_key}" _license_public_key_length)
    if(NOT _license_public_key_length EQUAL 64 OR NOT _license_public_key MATCHES "^[0-9a-fA-F]+$")
        message(FATAL_ERROR "SUNDECK_LICENSE_PUBKEY_HEX must contain exactly 64 hexadecimal digits")
    endif()
    target_compile_definitions(sundeck_sync_core PUBLIC
        SUNDECK_LICENSE_PUBKEY_HEX="${_license_public_key}")
endif()
if(MSVC)
    target_compile_options(sundeck_sync_core PRIVATE /W4 /utf-8 /permissive-)
else()
    target_compile_options(sundeck_sync_core PRIVATE -Wall -Wextra)
endif()

find_package(Catch2 3 CONFIG REQUIRED)
if(Catch2_DIR)
    list(APPEND CMAKE_MODULE_PATH "${Catch2_DIR}")
endif()
add_executable(sundeck_win_tests
    tests/CertPinningTests.cpp
    tests/ClipboardAntiLoopTests.cpp
    tests/EndpointSelectorTests.cpp
    tests/FileDownloadReceiverTests.cpp
    tests/FloatingDockLayoutTests.cpp
    tests/LicenseVerifierTests.cpp
    tests/MoonlightPresetLogicTests.cpp
    tests/MultipartBuilderTests.cpp
    tests/PairingUriTests.cpp
    tests/ProtocolMessagesTests.cpp
    tests/ReconnectBackoffTests.cpp
    tests/RedactorTests.cpp
    tests/SafeJsonTests.cpp
    tests/Sha256Tests.cpp
    tests/TailscaleStatusParserTests.cpp
)
target_link_libraries(sundeck_win_tests PRIVATE
    SunDeck::SyncCore
    Catch2::Catch2WithMain
)
if(MSVC)
    target_compile_options(sundeck_win_tests PRIVATE /W4 /utf-8 /permissive-)
endif()
include(CTest)
include(Catch)
catch_discover_tests(sundeck_win_tests)

if(WIN32)
    find_package(spdlog CONFIG REQUIRED)
    find_package(wil CONFIG REQUIRED)
    find_package(boost_beast CONFIG REQUIRED)
    target_sources(sundeck_win_tests PRIVATE
        tests/CredentialStoreTests.cpp
        tests/MoonlightConfiguratorTests.cpp
        tests/MoonlightDetectorTests.cpp
        tests/SyncClientServiceTests.cpp
        tests/SyncHttpClientTests.cpp
        src/hook/MoonlightDetector.cpp
        src/license/LicenseStore.cpp
        src/logging/AsyncLogger.cpp
        src/setup/LanDiscovery.cpp
        src/setup/MoonlightConfigurator.cpp
        src/sync/ConnectionRoutes.cpp
        src/sync/CredentialStore.cpp
        src/sync/SyncClientService.cpp
        src/sync/SyncHttpClient.cpp
        src/sync/TlsContext.cpp
    )
    target_link_libraries(sundeck_win_tests PRIVATE
        Boost::beast
        OpenSSL::SSL
        spdlog::spdlog
        ws2_32 crypt32 bcrypt psapi advapi32 user32 winhttp iphlpapi dnsapi
    )
    target_compile_definitions(sundeck_win_tests PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
    find_package(unofficial-webview2 CONFIG QUIET)
    if(TARGET unofficial::webview2)
        set(SUNDECK_WEBVIEW2_TARGET unofficial::webview2)
        set(WEBVIEW2_INCLUDE_DIR "")
    else()
        find_path(WEBVIEW2_INCLUDE_DIR NAMES WebView2.h REQUIRED)
        set(SUNDECK_WEBVIEW2_TARGET "")
    endif()

    set(_webview2_dll_hints
        "${CMAKE_BINARY_DIR}/vcpkg_installed/${VCPKG_TARGET_TRIPLET}/bin"
        "${CMAKE_BINARY_DIR}/vcpkg_installed/${VCPKG_TARGET_TRIPLET}/debug/bin"
        "$ENV{VCPKG_ROOT}/installed/${VCPKG_TARGET_TRIPLET}/bin"
        "$ENV{VCPKG_ROOT}/installed/${VCPKG_TARGET_TRIPLET}/debug/bin"
    )
    find_file(WEBVIEW2_LOADER_DLL NAMES WebView2Loader.dll HINTS ${_webview2_dll_hints} NO_DEFAULT_PATH)

    add_executable(SunDeckWinCompanion WIN32
        src/main.cpp
        src/app.manifest
        src/app.rc
        src/hook/FocusMonitor.cpp
        src/hook/MoonlightDetector.cpp
        src/hook/MoonlightWindowController.cpp
        src/license/LicenseStore.cpp
        src/logging/AsyncLogger.cpp
        src/setup/DependencyInstaller.cpp
        src/setup/GpuCapabilityDetector.cpp
        src/setup/LanDiscovery.cpp
        src/setup/MoonlightConfigurator.cpp
        src/clipboard/ClipboardService.cpp
        src/clipboard/ImageCodecWic.cpp
        src/sync/ConnectionRoutes.cpp
        src/sync/CredentialStore.cpp
        src/sync/SyncClientService.cpp
        src/sync/SyncHttpClient.cpp
        src/sync/TlsContext.cpp
        src/ui/ExplorerSelection.cpp
        src/ui/FloatingDockWindow.cpp
        src/ui/TrayController.cpp
        src/ui/SettingsWindow.cpp
    )
    add_executable(SunDeck::WinCompanion ALIAS SunDeckWinCompanion)
    target_link_libraries(SunDeckWinCompanion PRIVATE
        SunDeck::SyncCore
        Boost::beast
        OpenSSL::SSL
        OpenSSL::Crypto
        spdlog::spdlog
        WIL::WIL
        ${SUNDECK_WEBVIEW2_TARGET}
        nlohmann_json::nlohmann_json
        user32 shell32 ole32 shlwapi advapi32 dwmapi
        ws2_32 crypt32 windowscodecs bcrypt oleaut32 psapi
        dnsapi d3d11 dxgi winhttp iphlpapi
    )
    if(NOT "${WEBVIEW2_INCLUDE_DIR}" STREQUAL "")
        target_include_directories(SunDeckWinCompanion PRIVATE ${WEBVIEW2_INCLUDE_DIR})
    endif()
    target_compile_definitions(SunDeckWinCompanion PRIVATE
        UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
    target_compile_options(SunDeckWinCompanion PRIVATE /W4 /utf-8 /permissive-)

    if(WEBVIEW2_LOADER_DLL)
        add_custom_command(TARGET SunDeckWinCompanion POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different "${WEBVIEW2_LOADER_DLL}" $<TARGET_FILE_DIR:SunDeckWinCompanion>
        )
    else()
        message(WARNING "WebView2Loader.dll not found; place it next to SunDeckWinCompanion.exe before running.")
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/frontend/dist")
        add_custom_target(SunDeckFrontendAssets ALL
            COMMAND ${CMAKE_COMMAND} -E copy_directory
                    "${CMAKE_CURRENT_SOURCE_DIR}/frontend/dist"
                    "$<TARGET_FILE_DIR:SunDeckWinCompanion>/ui"
            COMMENT "Copying the current React frontend to the runtime UI directory"
        )
    endif()
endif()
