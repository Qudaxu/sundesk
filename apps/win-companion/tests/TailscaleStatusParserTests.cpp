#include <catch2/catch_test_macros.hpp>

#include "setup/TailscaleStatusParser.hpp"

using namespace sundeck::setup;

TEST_CASE("TailscaleStatusParser evaluates all three D6 states accurately") {
    const std::string withMacJson = R"({
      "BackendState": "Running",
      "Self": {"TailscaleIPs": ["100.100.1.10"]},
      "Peer": {
        "nodekey:1": {
          "HostName": "mac-mini",
          "DNSName": "mac-mini.tail.ts.net.",
          "OS": "macOS",
          "Online": true,
          "TailscaleIPs": ["100.100.1.2"]
        },
        "nodekey:2": {
          "HostName": "linux-box",
          "OS": "linux",
          "Online": true,
          "TailscaleIPs": ["100.100.1.3"]
        }
      }
    })";

    const auto snap = ParseTailscaleStatusJson(withMacJson);
    REQUIRE(snap.installed);
    REQUIRE(snap.logged_in);
    REQUIRE(snap.mac_peers.size() == 1);
    CHECK(snap.mac_peers[0].host_name == "mac-mini");

    SECTION("State 1: Mac seen and SunDeck online") {
        const auto eval = EvaluateTailscaleThreeState(snap, std::string("100.100.1.2"), std::string("mac-mini"));
        CHECK(eval.state == TailscaleThreeState::FoundMacSunDeckOnline);
        CHECK(eval.matched_host == "100.100.1.2");
    }

    SECTION("State 2: Mac seen in tailnet but SunDeck not running") {
        const auto eval = EvaluateTailscaleThreeState(snap, std::nullopt, std::nullopt);
        CHECK(eval.state == TailscaleThreeState::MacFoundSunDeckOffline);
        CHECK(eval.matched_name == "mac-mini");
    }

    SECTION("State 3: No macOS device under Tailscale account") {
        const auto noMacSnap = ParseTailscaleStatusJson(R"({
          "BackendState": "Running",
          "Self": {"TailscaleIPs": ["100.100.1.10"]},
          "Peer": {
            "nodekey:2": {"HostName": "win-2", "OS": "windows", "TailscaleIPs": ["100.100.1.9"]}
          }
        })");
        const auto eval = EvaluateTailscaleThreeState(noMacSnap, std::nullopt, std::nullopt);
        CHECK(eval.state == TailscaleThreeState::NoMacInTailnet);
    }

    SECTION("NeedsLogin and malformed JSON are safe") {
        const auto loginSnap = ParseTailscaleStatusJson(R"({"BackendState": "NeedsLogin"})");
        CHECK(EvaluateTailscaleThreeState(loginSnap, std::nullopt, std::nullopt).state ==
              TailscaleThreeState::NeedsLogin);

        const auto badSnap = ParseTailscaleStatusJson("{not valid json");
        CHECK_FALSE(badSnap.logged_in);
    }
}

TEST_CASE("TailscaleStatusParser distinguishes Direct P2P CurAddr vs DERP Relay and finds peers") {
    const std::string json = R"({
      "BackendState": "Running",
      "Self": {"TailscaleIPs": ["100.100.1.10"]},
      "Peer": {
        "nodekey:p2p": {
          "HostName": "mac-p2p",
          "OS": "macOS",
          "Online": true,
          "Active": true,
          "CurAddr": "203.0.113.10:41641",
          "Relay": "hkg",
          "TailscaleIPs": ["100.100.1.2", "fd7a:115c:a1e0::2"]
        },
        "nodekey:relay": {
          "HostName": "mac-derp",
          "OS": "darwin",
          "Online": true,
          "Active": false,
          "CurAddr": "",
          "Relay": "sin",
          "TailscaleIPs": ["100.100.1.9"]
        }
      }
    })";

    const auto snap = ParseTailscaleStatusJson(json);
    REQUIRE(snap.mac_peers.size() == 2);

    const auto p2p = FindTailscalePeerByIp(snap, "100.100.1.2");
    REQUIRE(p2p.has_value());
    CHECK(p2p->IsDirectP2P());
    CHECK_FALSE(p2p->IsDerpRelay());
    CHECK(p2p->cur_addr == "203.0.113.10:41641");
    CHECK(p2p->active);

    const auto p2pV6 = FindTailscalePeerByIp(snap, "[FD7A:115C:A1E0::2]");
    REQUIRE(p2pV6.has_value());
    CHECK(p2pV6->host_name == "mac-p2p");

    const auto relay = FindTailscalePeerByIp(snap, "100.100.1.9");
    REQUIRE(relay.has_value());
    CHECK_FALSE(relay->IsDirectP2P());
    CHECK(relay->IsDerpRelay());
    CHECK(relay->relay == "sin");
}
