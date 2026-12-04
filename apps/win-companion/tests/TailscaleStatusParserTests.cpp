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
