#include <catch2/catch_test_macros.hpp>

#include "setup/EndpointSelector.hpp"

using namespace sundeck::setup;
using namespace sundeck::sync;

TEST_CASE("EndpointSelector orders LAN hosts before Tailscale and IPv6 without duplicates") {
    SyncCredentials creds;
    creds.host = "100.100.1.2";
    creds.port = 48100;
    NetworkProfile np;
    np.remote_access_enabled = true;
    np.lan_hosts = {"192.168.3.72", "10.0.0.5"};
    np.tailscale_host = "100.100.1.2";
    np.public_ipv6_hosts = {"2409:8a00::1"};
    creds.network_profile = np;

    const auto list = OrderEndpointCandidates(creds);
    REQUIRE(list.size() == 4);
    CHECK(list[0].host == "192.168.3.72");
    CHECK(list[0].route == "lan");
    CHECK(list[1].host == "10.0.0.5");
    CHECK(list[1].route == "lan");
    CHECK(list[2].host == "100.100.1.2");
    CHECK(list[2].route == "remote");
    CHECK(list[3].host == "2409:8a00::1");
    CHECK(list[3].route == "remote");
}

TEST_CASE("IsTailscaleAddress and IsLanIPv4Address classify CGNAT, ULA, and RFC1918 accurately") {
    CHECK(IsTailscaleAddress("100.64.0.1"));
    CHECK(IsTailscaleAddress("100.127.255.254"));
    CHECK(IsTailscaleAddress("[fd7a:115c:a1e0::42]"));
    CHECK_FALSE(IsTailscaleAddress("100.128.0.1"));
    CHECK_FALSE(IsTailscaleAddress("192.168.1.1"));

    CHECK(IsLanIPv4Address("192.168.3.72"));
    CHECK(IsLanIPv4Address("10.0.1.2"));
    CHECK(IsLanIPv4Address("172.16.0.5"));
    CHECK_FALSE(IsLanIPv4Address("172.32.0.5"));
    CHECK_FALSE(IsLanIPv4Address("100.100.1.2"));
}

TEST_CASE("Stream selection requires a Sunshine response and prefers a restored LAN") {
    SyncCredentials creds;
    creds.host = "100.100.1.2";  // The synchronized route is already remote.
    NetworkProfile profile;
    profile.lan_hosts = {"192.168.3.72"};
    profile.tailscale_host = creds.host;
    creds.network_profile = profile;
    std::vector<std::string> checked;
    bool lanResponds = false;
    bool tailscaleResponds = true;
    const auto probe = [&](const EndpointCandidate& candidate) {
        checked.push_back(candidate.host);
        return candidate.route == "lan" ? lanResponds : tailscaleResponds;
    };

    const auto remote = SelectStreamEndpoint(creds, probe);
    REQUIRE(remote);
    CHECK(remote->host == "100.100.1.2");
    CHECK(remote->route == "remote");
    CHECK(checked == std::vector<std::string>{"192.168.3.72", "100.100.1.2"});

    checked.clear();
    lanResponds = true;
    const auto lan = SelectStreamEndpoint(creds, probe);
    REQUIRE(lan);
    CHECK(lan->host == "192.168.3.72");
    CHECK(checked == std::vector<std::string>{"192.168.3.72"});

    lanResponds = false;
    tailscaleResponds = false;
    CHECK_FALSE(SelectStreamEndpoint(creds, probe));
}

TEST_CASE("EndpointSelector applies 3-tier LAN -> IPv6/P2P -> DERP Relay ordering") {
    SyncCredentials creds;
    creds.host = "100.100.1.9";
    NetworkProfile profile;
    profile.lan_hosts = {"192.168.3.72"};
    profile.tailscale_host = "100.100.1.9";
    profile.public_ipv6_hosts = {"[2409:8a00::1]"};
    creds.network_profile = profile;

    SECTION("DERP-relayed Tailscale drops behind public IPv6 P2P") {
        TailscaleSnapshot snap;
        snap.installed = true;
        snap.logged_in = true;
        TailscalePeer derpPeer;
        derpPeer.host_name = "mac-mini";
        derpPeer.os = "macOS";
        derpPeer.tailscale_ips = {"100.100.1.9"};
        derpPeer.cur_addr = "";
        derpPeer.relay = "tok";
        snap.mac_peers.push_back(derpPeer);

        const auto ordered = OrderEndpointCandidates(creds, snap);
        REQUIRE(ordered.size() == 3);
        CHECK(ordered[0].host == "192.168.3.72");
        CHECK(ordered[0].tier == RouteTier::Lan);
        CHECK(ordered[1].host == "2409:8a00::1");
        CHECK(ordered[1].tier == RouteTier::DirectP2P);
        CHECK(ordered[2].host == "100.100.1.9");
        CHECK(ordered[2].tier == RouteTier::DerpRelay);
        CHECK(ordered[2].tailscale_relay == "tok");
        CHECK(RouteTierToString(ordered[2].tier) == "derp_relay");
    }

    SECTION("Direct P2P Tailscale stays in Tier 2 before public IPv6") {
        TailscaleSnapshot snap;
        snap.installed = true;
        snap.logged_in = true;
        TailscalePeer p2pPeer;
        p2pPeer.host_name = "mac-mini";
        p2pPeer.os = "macOS";
        p2pPeer.tailscale_ips = {"100.100.1.9"};
        p2pPeer.cur_addr = "198.51.100.20:41641";
        p2pPeer.relay = "tok";
        snap.mac_peers.push_back(p2pPeer);

        const auto ordered = OrderEndpointCandidates(creds, snap);
        REQUIRE(ordered.size() == 3);
        CHECK(ordered[1].host == "100.100.1.9");
        CHECK(ordered[1].tier == RouteTier::DirectP2P);
        CHECK(ordered[2].host == "2409:8a00::1");
        CHECK(ordered[2].tier == RouteTier::DirectP2P);
        CHECK(IsIPv6Address("[2409:8a00::1]"));
        CHECK_FALSE(IsIPv6Address("192.168.3.72"));
        CHECK(ClassifyEndpointTier("100.100.1.9", snap) == RouteTier::DirectP2P);
    }
}
