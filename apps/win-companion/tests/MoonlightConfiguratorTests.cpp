#include <catch2/catch_test_macros.hpp>

#include <windows.h>

#include <filesystem>
#include <string>

#include "setup/MoonlightConfigurator.hpp"

using namespace sundeck::setup;

TEST_CASE("MoonlightConfigurator backs up, writes QSettings types, and restores HKCU test key") {
    const std::wstring testSubkey =
        L"Software\\SunDeckTest\\MoonlightCfg_" + std::to_wstring(::GetCurrentProcessId());
    ::RegDeleteTreeW(HKEY_CURRENT_USER, testSubkey.c_str());

    const auto tempRoot = std::filesystem::temp_directory_path() /
        ("sundeck-mlcfg-" + std::to_string(::GetCurrentProcessId()));
    std::error_code ec;
    std::filesystem::remove_all(tempRoot, ec);
    const auto backupPath = tempRoot / "moonlight_reg_backup.json";

    {
        auto store = std::make_unique<Win32HkcuRegistryStore>(testSubkey);
        RegistrySnapshot initial;
        initial["windowmode"] = static_cast<std::uint32_t>(2);  // windowed
        initial["vsync"] = std::string("true");
        initial["custom_keep"] = std::string("keep_me");
        store->WriteAll(initial);
    }

    MoonlightConfigurator cfg(std::make_unique<Win32HkcuRegistryStore>(testSubkey), backupPath);
    const MonitorMetrics monitor{2560, 1440, 144};
    const StreamPresetOptions opts{QualityPreset::Office, RefreshRatePolicy::AutoHighRefresh, false, false, false};
    const GpuDecodeCapability gpu{true, true, "TestGPU", "ok"};

    const auto applyRes = cfg.ApplyPreset(monitor, opts, gpu, true);
    CHECK(applyRes.backup_created);
    CHECK(applyRes.changed_count > 0);
    CHECK(cfg.HasBackup());

    const auto afterApply = Win32HkcuRegistryStore(testSubkey).ReadAll();
    REQUIRE(std::holds_alternative<std::uint32_t>(afterApply.at("windowmode")));
    CHECK(std::get<std::uint32_t>(afterApply.at("windowmode")) == 1);
    REQUIRE(std::holds_alternative<std::string>(afterApply.at("vsync")));
    CHECK(std::get<std::string>(afterApply.at("vsync")) == "false");
    REQUIRE(std::holds_alternative<std::uint32_t>(afterApply.at("fps")));
    CHECK(std::get<std::uint32_t>(afterApply.at("fps")) == 120);
    CHECK(std::get<std::string>(afterApply.at("yuv444")) == "true");
    CHECK(std::get<std::string>(afterApply.at("mouseacceleration")) == "false");
    CHECK_FALSE(afterApply.contains("absmousemode"));
    CHECK(std::get<std::string>(afterApply.at("custom_keep")) == "keep_me");

    REQUIRE(cfg.RestoreBackup());
    const auto afterRestore = Win32HkcuRegistryStore(testSubkey).ReadAll();
    CHECK(std::get<std::uint32_t>(afterRestore.at("windowmode")) == 2);
    CHECK(std::get<std::string>(afterRestore.at("vsync")) == "true");
    CHECK(std::get<std::string>(afterRestore.at("custom_keep")) == "keep_me");
    CHECK_FALSE(afterRestore.contains("yuv444"));
    CHECK_FALSE(afterRestore.contains("mouseacceleration"));

    ::RegDeleteTreeW(HKEY_CURRENT_USER, testSubkey.c_str());
    std::filesystem::remove_all(tempRoot, ec);
}
