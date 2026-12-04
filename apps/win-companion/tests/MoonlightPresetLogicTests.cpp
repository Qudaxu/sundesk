#include <catch2/catch_test_macros.hpp>

#include "setup/MoonlightPresetLogic.hpp"

using namespace sundeck::setup;

TEST_CASE("Moonlight target settings align 120Hz on LAN and degrade 4:4:4 cleanly") {
    const MonitorMetrics monitor144{2560, 1440, 144};
    const StreamPresetOptions officeOpts{QualityPreset::Office, RefreshRatePolicy::AutoHighRefresh, false, false, false};

    SECTION("LAN 144Hz monitor with 4:4:4 HW decode selects 120fps and YUV 4:4:4") {
        const GpuDecodeCapability gpu444{true, true, "RTX", "ok"};
        const auto s = ComputeMoonlightTargetSettings(monitor144, officeOpts, gpu444, true);
        CHECK(s.window_mode == 1);
        CHECK(s.capture_sys_keys == 1);
        CHECK(s.abs_mouse_mode);
        CHECK_FALSE(s.vsync);
        CHECK_FALSE(s.frame_pacing);
        CHECK(s.fps == 120);
        CHECK(s.yuv444);
        CHECK_FALSE(s.yuv444_degraded_to_420);
        CHECK(s.bitrate_kbps == 50000);
    }

    SECTION("GPU without 4:4:4 HW decode degrades safely to 4:2:0") {
        const GpuDecodeCapability gpu420{true, false, "Intel UHD", "420 only"};
        const auto s = ComputeMoonlightTargetSettings(monitor144, officeOpts, gpu420, true);
        CHECK_FALSE(s.yuv444);
        CHECK(s.yuv444_degraded_to_420);
        CHECK(s.bitrate_kbps == 40000);
        CHECK(s.fps == 120);
    }

    SECTION("WAN caps default fps to 60 and smooth lowers bitrate") {
        const GpuDecodeCapability gpu444{true, true, "RTX", "ok"};
        const StreamPresetOptions smoothOpts{QualityPreset::Smooth, RefreshRatePolicy::AutoHighRefresh, true, true, false};
        const auto s = ComputeMoonlightTargetSettings(monitor144, smoothOpts, gpu444, false);
        CHECK(s.fps == 60);
        CHECK_FALSE(s.yuv444);
        CHECK(s.vsync);
        CHECK(s.frame_pacing);
        CHECK(s.bitrate_kbps == 10000);
    }
}

TEST_CASE("Registry diff and JSON backup serialization round-trip cleanly") {
    RegistrySnapshot existing;
    existing["windowmode"] = static_cast<std::uint32_t>(0);
    existing["vsync"] = std::string("true");

    MoonlightTargetSettings target;
    target.fps = 120;
    target.yuv444 = true;
    const auto targetSnap = TargetRegistryValues(target);
    const auto diff = ComputeRegistryDiff(existing, targetSnap);
    CHECK(diff.size() == targetSnap.size());

    const auto jsonText = SerializeRegistryBackupJson(existing);
    const auto restored = DeserializeRegistryBackupJson(jsonText);
    CHECK(restored == existing);
}

TEST_CASE("CLI arg builder rejects shell metacharacters and extracts 4-digit PIN") {
    MoonlightTargetSettings s;
    s.fps = 120;
    s.bitrate_kbps = 50000;
    const auto args = BuildMoonlightStreamArgs("192.168.1.20", "Desktop", s);
    REQUIRE(args.size() == 9);
    CHECK(args[0] == "stream");
    CHECK(args[1] == "--display-mode");
    CHECK(args[2] == "borderless");
    CHECK(args[3] == "--fps");
    CHECK(args[4] == "120");

    REQUIRE_THROWS(BuildMoonlightStreamArgs("192.168.1.20;calc.exe", "Desktop", s));
    REQUIRE_THROWS(BuildMoonlightPairArgs("bad\"host"));

    const auto pin = ExtractMoonlightFourDigitPin("Please enter PIN: 4829 in Sunshine Web UI");
    REQUIRE(pin.has_value());
    CHECK(*pin == "4829");
}
