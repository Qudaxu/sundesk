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

TEST_CASE("Moonlight v6 registry model disables mouse acceleration for remote desktop") {
    const MoonlightTargetSettings target;
    const auto snap = TargetRegistryValues(target);
    REQUIRE(std::holds_alternative<std::string>(snap.at("mouseacceleration")));
    CHECK(std::get<std::string>(snap.at("mouseacceleration")) == "false");
    CHECK_FALSE(snap.contains("absmousemode"));
}

TEST_CASE("CLI arg builder rejects shell metacharacters and builds Moonlight v6 actions") {
    MoonlightTargetSettings s;
    s.fps = 120;
    s.bitrate_kbps = 50000;
    const auto args = BuildMoonlightStreamArgs("192.168.1.20", "Desktop", s);
    REQUIRE(args.size() == 10);
    CHECK(args[0] == "stream");
    CHECK(args[1] == "--display-mode");
    CHECK(args[2] == "borderless");
    CHECK(args[3] == "--absolute-mouse");
    CHECK(args[4] == "--fps");
    CHECK(args[5] == "120");

    const auto listArgs = BuildMoonlightListArgs("192.168.1.20");
    REQUIRE(listArgs.size() == 2);
    CHECK(listArgs[0] == "list");
    CHECK(listArgs[1] == "192.168.1.20");

    REQUIRE_THROWS(BuildMoonlightStreamArgs("192.168.1.20;calc.exe", "Desktop", s));
    REQUIRE_THROWS(BuildMoonlightPairArgs("bad\"host", "4829"));
    REQUIRE_THROWS(BuildMoonlightPairArgs("192.168.1.20", "48x9"));
    REQUIRE_THROWS(BuildMoonlightListArgs("bad\"host"));

    const auto pairArgs = BuildMoonlightPairArgs("192.168.1.20", "4829");
    REQUIRE(pairArgs.size() == 4);
    CHECK(pairArgs[0] == "pair");
    CHECK(pairArgs[1] == "--pin");
    CHECK(pairArgs[2] == "4829");
    CHECK(pairArgs[3] == "192.168.1.20");
}

TEST_CASE("PacketSize toggles 0 on LAN vs 1024 on P2P/DERP and DERP applies weak-net cap") {
    const MonitorMetrics monitor144{2560, 1440, 144};
    const StreamPresetOptions officeOpts{QualityPreset::Office, RefreshRatePolicy::AutoHighRefresh, false, false, false};
    const StreamPresetOptions smoothOpts{QualityPreset::Smooth, RefreshRatePolicy::AutoHighRefresh, false, false, false};
    const GpuDecodeCapability gpu444{true, true, "RTX", "ok"};

    const auto lan = ComputeMoonlightTargetSettings(monitor144, officeOpts, gpu444, RouteTier::Lan);
    CHECK(lan.packet_size == 0);
    CHECK(std::get<std::uint32_t>(TargetRegistryValues(lan).at("packetsize")) == 0U);

    const auto p2p = ComputeMoonlightTargetSettings(monitor144, officeOpts, gpu444, RouteTier::DirectP2P);
    CHECK(p2p.packet_size == 1024);
    CHECK(p2p.bitrate_kbps == 20000);
    CHECK(std::get<std::uint32_t>(TargetRegistryValues(p2p).at("packetsize")) == 1024U);

    const auto derpOffice = ComputeMoonlightTargetSettings(monitor144, officeOpts, gpu444, RouteTier::DerpRelay);
    CHECK(derpOffice.packet_size == 1024);
    CHECK(derpOffice.fps == 60);
    CHECK_FALSE(derpOffice.yuv444);
    CHECK(derpOffice.bitrate_kbps == 8000);

    const auto derpSmooth = ComputeMoonlightTargetSettings(monitor144, smoothOpts, gpu444, RouteTier::DerpRelay);
    CHECK(derpSmooth.packet_size == 1024);
    CHECK(derpSmooth.bitrate_kbps == 6000);
}

TEST_CASE("Serverinfo uniqueid parsing, hosts\\<idx>\\uuid matching, patch computation, and srvcert exclusion") {
    const std::string serverInfoXml = R"(<?xml version="1.0" encoding="utf-8"?>
<root status_code="200">
  <hostname>StudioMac</hostname>
  <appversion>7.1.431.-1</appversion>
  <uniqueid> A1B2C3D4-E5F6-7890-ABCD-EF1234567890 </uniqueid>
</root>)";
    const auto uid = ParseSunshineServerInfoUniqueId(serverInfoXml);
    REQUIRE(uid.has_value());
    CHECK(*uid == "A1B2C3D4-E5F6-7890-ABCD-EF1234567890");
    CHECK(FormatWinHttpHost("2409:8a00::1") == "[2409:8a00::1]");
    CHECK(FormatWinHttpHost("[2409:8a00::1]") == "[2409:8a00::1]");
    CHECK(FormatWinHttpHost("192.168.3.72") == "192.168.3.72");

    std::map<std::string, RegistrySnapshot> hosts;
    hosts["hosts\\1"] = {{"uuid", std::string("11111111-1111-1111-1111-111111111111")}};
    hosts["hosts\\2"] = {{"uuid", std::string("a1b2c3d4-e5f6-7890-abcd-ef1234567890")}};
    const auto matched = FindMatchingHostSubkey(hosts, *uid);
    REQUIRE(matched.has_value());
    CHECK(*matched == "hosts\\2");

    const auto lanPatch = ComputeHostRoamingPatch("192.168.3.72", true);
    CHECK(std::get<std::string>(lanPatch.at("localaddress")) == "192.168.3.72");
    CHECK(std::get<std::uint32_t>(lanPatch.at("localport")) == 47989U);
    CHECK(std::get<std::string>(lanPatch.at("manualaddress")) == "192.168.3.72");

    const auto tsPatch = ComputeHostRoamingPatch("100.64.0.9", false);
    CHECK_FALSE(tsPatch.contains("localaddress"));
    CHECK(std::get<std::string>(tsPatch.at("manualaddress")) == "100.64.0.9");
    CHECK(std::get<std::uint32_t>(tsPatch.at("manualport")) == 47989U);

    const auto v6Patch = ComputeHostRoamingPatch("[2409:8a00::1]", false);
    CHECK(std::get<std::string>(v6Patch.at("ipv6address")) == "2409:8a00::1");
    CHECK(std::get<std::uint32_t>(v6Patch.at("ipv6port")) == 47989U);
    CHECK(std::get<std::string>(v6Patch.at("manualaddress")) == "2409:8a00::1");

    RegistryBackupDocument doc;
    doc.entries["windowmode"] = static_cast<std::uint32_t>(1);
    doc.host_entries["hosts\\2"] = {
        {"localaddress", std::string("192.168.3.10")},
        {"localport", static_cast<std::uint32_t>(47989)},
        {"srvcert", std::string("@ByteArray(-----BEGIN CERTIFICATE-----\nSECRET\n-----END CERTIFICATE-----)")},
        {"uuid", std::string("a1b2c3d4-e5f6-7890-abcd-ef1234567890")}
    };
    const auto serialized = SerializeRegistryBackupDocument(doc);
    CHECK(serialized.find("srvcert") == std::string::npos);
    CHECK(serialized.find("BEGIN CERTIFICATE") == std::string::npos);

    const auto roundTrip = DeserializeRegistryBackupDocument(serialized);
    REQUIRE(roundTrip.host_entries.contains("hosts\\2"));
    CHECK(std::get<std::string>(roundTrip.host_entries.at("hosts\\2").at("localaddress")) == "192.168.3.10");
    CHECK_FALSE(roundTrip.host_entries.at("hosts\\2").contains("srvcert"));
}
