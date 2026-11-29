#include <catch2/catch_test_macros.hpp>

#include "sync/PairingUri.hpp"

using sundeck::sync::ParsePairingTarget;
using sundeck::sync::ParsePairingUri;

namespace {
const std::string kFp(64, 'a');
}

TEST_CASE("pairing URI parses IPv4 and defaults") {
    const auto value = ParsePairingUri("sundeck://pair?host=100.100.1.2&pin=482910&fp=" + kFp);
    REQUIRE(value.host == "100.100.1.2");
    REQUIRE(value.port == 48100);
    REQUIRE(value.pin == "482910");
    REQUIRE(value.HostHeader() == "100.100.1.2:48100");
}

TEST_CASE("pairing URI parses bracketed IPv6 and custom port") {
    const auto value = ParsePairingUri(
        "sundeck://pair?host=%5B240e%3A%3A1%5D&port=48123&pin=000042&fp=" + kFp);
    REQUIRE(value.host == "240e::1");
    REQUIRE(value.port == 48123);
    REQUIRE(value.HostHeader() == "[240e::1]:48123");
}

TEST_CASE("manual targets support host port and raw IPv6") {
    REQUIRE(ParsePairingTarget("localhost").HostHeader() == "localhost:48100");
    REQUIRE(ParsePairingTarget("192.168.1.2:49000").port == 49000);
    REQUIRE(ParsePairingTarget("240e::1").HostHeader() == "[240e::1]:48100");
}

TEST_CASE("invalid pairing values are rejected") {
    REQUIRE_THROWS(ParsePairingUri("https://pair?host=localhost&pin=123456&fp=" + kFp));
    REQUIRE_THROWS(ParsePairingUri("sundeck://pair?host=localhost&pin=12345&fp=" + kFp));
    REQUIRE_THROWS(ParsePairingUri("sundeck://pair?host=localhost&pin=123456&fp=" + std::string(64, 'A')));
    REQUIRE_THROWS(ParsePairingUri("sundeck://pair?host=localhost&pin=123456&fp=" + kFp + "&extra=1"));
    REQUIRE_THROWS(ParsePairingTarget("[::1]:0"));
    REQUIRE_THROWS(ParsePairingTarget("example.com:70000"));
}
