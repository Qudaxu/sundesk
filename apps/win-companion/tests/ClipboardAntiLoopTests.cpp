#include <catch2/catch_test_macros.hpp>

#include "clipboard/ClipboardAntiLoop.hpp"
#include "sync/Sha256.hpp"

using sundeck::clipboard::ClipboardAntiLoop;
using sundeck::sync::Sha256;

TEST_CASE("normalized CRLF text hashes suppress duplicate remote text") {
    const auto windowsHash = Sha256::HashNormalizedText("中文\r\nsecond\r\n");
    const auto macHash = Sha256::HashNormalizedText("中文\nsecond\n");
    REQUIRE(windowsHash == macHash);
    ClipboardAntiLoop state;
    state.BeginRemoteApply(macHash);
    state.EndRemoteApply(42);
    REQUIRE(state.ShouldSuppressByHash(windowsHash));
    REQUIRE_FALSE(state.ShouldSuppressByHash(Sha256::Hex("different")));
}

TEST_CASE("write lock and sequence number suppress image re-encoding echoes") {
    ClipboardAntiLoop state;
    state.BeginRemoteApply(std::string(64, 'a'));
    REQUIRE(state.ShouldIgnoreLocalEvent(50));
    state.EndRemoteApply(51);
    REQUIRE(state.ShouldIgnoreLocalEvent(51));
    REQUIRE_FALSE(state.ShouldIgnoreLocalEvent(52));
    REQUIRE(state.ShouldSuppressByHash(std::string(64, 'a')));
}

TEST_CASE("failed apply releases lock while retaining content suppression") {
    ClipboardAntiLoop state;
    state.BeginRemoteApply(std::string(64, 'b'));
    state.CancelRemoteApply();
    REQUIRE_FALSE(state.applyingRemote());
    REQUIRE(state.ShouldSuppressByHash(std::string(64, 'b')));
}

TEST_CASE("clipboard filters pairing links and license codes anywhere in copied text") {
    using sundeck::clipboard::ContainsPairingOrLicense;
    CHECK(ContainsPairingOrLicense("Invite: SUndeck://Pair?pin=000000"));
    CHECK(ContainsPairingOrLicense("Setup note\nSUNDECK1.example.placeholder"));
    CHECK_FALSE(ContainsPairingOrLicense("Open SunDeck and pair your Mac."));
}
