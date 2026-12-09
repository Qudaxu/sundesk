#include <catch2/catch_test_macros.hpp>

#include <windows.h>

#include <filesystem>
#include <fstream>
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

TEST_CASE("MoonlightConfigurator roams hosts\\<idx>\\uuid without touching srvcert or apps and restores cleanly") {
    const std::wstring testSubkey =
        L"Software\\SunDeckTest\\MoonlightRoam_" + std::to_wstring(::GetCurrentProcessId());
    ::RegDeleteTreeW(HKEY_CURRENT_USER, testSubkey.c_str());

    const auto tempRoot = std::filesystem::temp_directory_path() /
        ("sundeck-mlroam-" + std::to_string(::GetCurrentProcessId()));
    std::error_code ec;
    std::filesystem::remove_all(tempRoot, ec);
    const auto backupPath = tempRoot / "moonlight_reg_backup.json";

    const std::string hostUuid = "F0E1D2C3-B4A5-6789-0123-456789ABCDEF";
    const std::string fakeSrvCert = "@ByteArray(-----BEGIN CERTIFICATE-----\nDO_NOT_TOUCH\n-----END CERTIFICATE-----)";

    {
        Win32HkcuRegistryStore rootStore(testSubkey);
        rootStore.WriteAll({{"windowmode", static_cast<std::uint32_t>(0)}});
        rootStore.WriteSubkeyValues("hosts\\1", {
            {"uuid", hostUuid},
            {"hostname", std::string("StudioMac")},
            {"localaddress", std::string("192.168.1.20")},
            {"localport", static_cast<std::uint32_t>(47989)},
            {"manualaddress", std::string("192.168.1.20")},
            {"manualport", static_cast<std::uint32_t>(47989)},
            {"ipv6address", std::string("")},
            {"ipv6port", static_cast<std::uint32_t>(0)},
            {"srvcert", fakeSrvCert}
        });
        rootStore.WriteSubkeyValues("hosts\\1\\apps\\1", {
            {"name", std::string("Desktop")}
        });
    }

    MoonlightConfigurator cfg(std::make_unique<Win32HkcuRegistryStore>(testSubkey), backupPath);
    const MonitorMetrics monitor{2560, 1440, 120};
    const StreamPresetOptions opts{QualityPreset::Office, RefreshRatePolicy::AutoHighRefresh, false, false, false};
    const GpuDecodeCapability gpu{true, true, "TestGPU", "ok"};

    // Roam to Tailscale (remote): packetsize=1024, manualaddress=100.64.0.5, localaddress untouched
    const auto tsPreset = cfg.ApplyPreset(monitor, opts, gpu, RouteTier::DirectP2P);
    CHECK(tsPreset.settings.packet_size == 1024);
    const auto roamTs = cfg.UpdateHostAddressByUuid("f0e1d2c3-b4a5-6789-0123-456789abcdef", "100.64.0.5", false);
    CHECK(roamTs.matched);
    CHECK(roamTs.updated);
    CHECK(roamTs.backup_updated);
    CHECK(roamTs.matched_subkey == "hosts\\1");

    // Return home to LAN: packetsize=0, localaddress & manualaddress=192.168.1.88
    const auto lanPreset = cfg.ApplyPreset(monitor, opts, gpu, RouteTier::Lan);
    CHECK(lanPreset.settings.packet_size == 0);
    const auto roamLan = cfg.UpdateHostAddressByUuid(hostUuid, "192.168.1.88", true);
    CHECK(roamLan.matched);
    CHECK(roamLan.updated);
    CHECK_FALSE(roamLan.backup_updated);  // Original backup values preserved.

    // Verify srvcert and apps\1 untouched and srvcert excluded from backup JSON.
    Win32HkcuRegistryStore verifyStore(testSubkey);
    const auto rootAfter = verifyStore.ReadAll();
    CHECK(std::get<std::uint32_t>(rootAfter.at("packetsize")) == 0U);
    const auto hostAfter = verifyStore.ReadSubkeyValues("hosts\\1", {
        "uuid", "localaddress", "manualaddress", "srvcert"
    });
    CHECK(std::get<std::string>(hostAfter.at("localaddress")) == "192.168.1.88");
    CHECK(std::get<std::string>(hostAfter.at("manualaddress")) == "192.168.1.88");
    CHECK(std::get<std::string>(hostAfter.at("srvcert")) == fakeSrvCert);
    const auto appAfter = verifyStore.ReadSubkeyValues("hosts\\1\\apps\\1", {"name"});
    CHECK(std::get<std::string>(appAfter.at("name")) == "Desktop");

    std::ifstream backupIn(backupPath, std::ios::binary);
    const std::string backupJson((std::istreambuf_iterator<char>(backupIn)), std::istreambuf_iterator<char>());
    CHECK(backupJson.find("srvcert") == std::string::npos);
    CHECK(backupJson.find("DO_NOT_TOUCH") == std::string::npos);

    // RestoreBackup rolls back both root (removing packetsize) and hosts\1 addresses while keeping srvcert/apps.
    REQUIRE(cfg.RestoreBackup());
    const auto rootRestored = verifyStore.ReadAll();
    CHECK(std::get<std::uint32_t>(rootRestored.at("windowmode")) == 0U);
    CHECK_FALSE(rootRestored.contains("packetsize"));

    const auto hostRestored = verifyStore.ReadSubkeyValues("hosts\\1", {
        "uuid", "localaddress", "manualaddress", "ipv6address", "srvcert"
    });
    CHECK(std::get<std::string>(hostRestored.at("localaddress")) == "192.168.1.20");
    CHECK(std::get<std::string>(hostRestored.at("manualaddress")) == "192.168.1.20");
    CHECK(std::get<std::string>(hostRestored.at("ipv6address")).empty());
    CHECK(std::get<std::string>(hostRestored.at("srvcert")) == fakeSrvCert);

    ::RegDeleteTreeW(HKEY_CURRENT_USER, testSubkey.c_str());
    std::filesystem::remove_all(tempRoot, ec);
}
