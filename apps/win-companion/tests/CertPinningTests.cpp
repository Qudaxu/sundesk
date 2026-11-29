#include <catch2/catch_test_macros.hpp>

#include "sync/CertPinning.hpp"

using sundeck::sync::CertPinning;
using sundeck::sync::CertificateTrustMode;

TEST_CASE("expected pairing fingerprint is enforced before pairing") {
    auto pinning = CertPinning::Expected(std::string(64, 'a'));
    REQUIRE(pinning.VerifyPeer(std::string(64, 'a')));
    REQUIRE_FALSE(pinning.VerifyPeer(std::string(64, 'b')));
}

TEST_CASE("manual TOFU captures once and rejects certificate replacement") {
    auto pinning = CertPinning::TrustOnFirstUse();
    REQUIRE(pinning.mode() == CertificateTrustMode::kTrustOnFirstUse);
    REQUIRE(pinning.VerifyPeer(std::string(64, '1')));
    REQUIRE(pinning.mode() == CertificateTrustMode::kPinned);
    REQUIRE(pinning.pinnedFingerprint() == std::string(64, '1'));
    REQUIRE(pinning.VerifyPeer(std::string(64, '1')));
    REQUIRE_FALSE(pinning.VerifyPeer(std::string(64, '2')));
}

TEST_CASE("invalid fingerprints never become trusted") {
    auto pinning = CertPinning::TrustOnFirstUse();
    REQUIRE_FALSE(pinning.VerifyPeer("not-a-digest"));
    REQUIRE_FALSE(pinning.pinnedFingerprint().has_value());
    REQUIRE_THROWS(CertPinning::Pinned(std::string(64, 'F')));
}
