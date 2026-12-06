#include <catch2/catch_test_macros.hpp>

#include <filesystem>
#include <string>

#include "license/LicenseVerifier.hpp"
#include "logging/Redactor.hpp"

#ifdef _WIN32
#include <windows.h>
#include "license/LicenseStore.hpp"
#endif

namespace {

using sundeck::license::LicenseEntitlements;
using sundeck::license::LicenseValidationStatus;
using sundeck::license::LicenseVerifier;

// RFC 8032 Test Vector 1 public key (matches Mac Swift XCTest shared fixture).
constexpr std::string_view kTestPublicKeyHex =
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";

constexpr std::string_view kV1PerpetualPro =
    "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiIxMTExMTExMS0xMTExLTQxMTEtODExMS0xMTExMTExMTExMTEiLCJtYXhfY29udHJvbGxlcnMiOm51bGwsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.qELK7FdL7aG0DcTlj9lnVwUfPn0wv6DXNPG83-gUCLZ4jS95USmDvnwRkj6vr3rLKcjfHmZn-2ZrJQTzJFdJCw";

constexpr std::string_view kV2TimedPro =
    "SUNDECK1.eyJleHBpcmVzX2F0IjoyMDAwMDAwMDAwLCJob2xkZXJfaGFzaCI6ImFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWEiLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiIyMjIyMjIyMi0yMjIyLTQyMjItODIyMi0yMjIyMjIyMjIyMjIiLCJtYXhfY29udHJvbGxlcnMiOjUsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.jSZmowzfhbhTK0sZblMEPJYW0wV-9aQfliI205uRrB_hw-ka_KTbAwxeKh6u6Pt0GXy6GZA2io_mxTF5Smm8CQ";

constexpr std::string_view kV3ExpiredPro =
    "SUNDECK1.eyJleHBpcmVzX2F0IjoxNzAwMDAwMDAwLCJpc3N1ZWRfYXQiOjE2OTAwMDAwMDAsImxpY2Vuc2VfaWQiOiIzMzMzMzMzMy0zMzMzLTQzMzMtODMzMy0zMzMzMzMzMzMzMzMiLCJtYXhfY29udHJvbGxlcnMiOm51bGwsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.HUbWmQIxfsg5dchakdONNoLAK9QM-nfMpwQwrt3jl_Iisz90dUqRsuxUiNPyNbgKzxQE91NbkNgom1Sa8volAw";

constexpr std::string_view kV4ValidFree =
    "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiI0NDQ0NDQ0NC00NDQ0LTQ0NDQtODQ0NC00NDQ0NDQ0NDQ0NDQiLCJtYXhfY29udHJvbGxlcnMiOjEsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJmcmVlIn0.5nzvw94p6HlKUyfPCST7eZCCKwePERshlckMELDBKPWtx8DEfBZPgxqqkM3z5_YRaCFpFhThJvA9OI3Q3q76Dw";

// Shared V7 pre-signed schema-violation vectors (byte-identical to Mac Swift XCTest).
constexpr std::string_view kV7SignedInvalidJson =
    "SUNDECK1.e25vdC12YWxpZC1qc29u.aZ8dFJVTMRThggfrUuape7-bEoAbJUbms1E7s8N8QFl3eKFFVjFlZ0md7nYXM1yHcsSzFtfDL3lCHRgFtYYlBQ";

constexpr std::string_view kV7SignedMissingLicenseId =
    "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsIm1heF9jb250cm9sbGVycyI6bnVsbCwibWF4X21hY19ob3N0cyI6MSwidGllciI6InBybyJ9.RRqtf9cZ3DoB7Hf2lw5rOpgqJc1uj5BD3KNpEeFyKm-w8vngo20BMqrhWOYPSpA47lvfc6ztwthRpxpdZfNzBQ";

constexpr std::string_view kV7SignedExtraField =
    "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJleHRyYV9maWVsZCI6MSwiaXNzdWVkX2F0IjoxNzMyNTAwMDAwLCJsaWNlbnNlX2lkIjoiMTExMTExMTEtMTExMS00MTExLTgxMTEtMTExMTExMTExMTExIiwibWF4X2NvbnRyb2xsZXJzIjpudWxsLCJtYXhfbWFjX2hvc3RzIjoxLCJ0aWVyIjoicHJvIn0.vJL4RhjwV1BL0NFj_HvS8jp1NSzDoqQ-iAtsrKMHyXZAmcMn8aBcG5_e2Ecuw4klISEozZouQkYQc757v_MtDA";

LicenseVerifier MakeTestVerifier(std::int64_t epochNow = 1750000000) {
    return LicenseVerifier(
        LicenseVerifier::PublicKeyFromHex(kTestPublicKeyHex),
        [epochNow] { return epochNow; });
}

}  // namespace

TEST_CASE("LicenseVerifier validates cross-platform Ed25519 vectors V1-V7", "[license]") {
    const auto verifier = MakeTestVerifier(1750000000);

    SECTION("V1 perpetual Pro key (expires_at: null)") {
        const auto res = verifier.Verify(kV1PerpetualPro);
        REQUIRE(res.status == LicenseValidationStatus::Valid);
        REQUIRE(res.IsValidPro());
        REQUIRE(res.EffectiveTier() == "pro");
        REQUIRE(res.payload.has_value());
        CHECK(res.payload->IsPerpetual());
        CHECK_FALSE(res.payload->max_controllers.has_value());
    }

    SECTION("V2 timed Pro key with holder_hash") {
        const auto res = verifier.Verify(kV2TimedPro);
        REQUIRE(res.status == LicenseValidationStatus::Valid);
        REQUIRE(res.IsValidPro());
        REQUIRE(res.payload.has_value());
        CHECK(res.payload->expires_at == 2000000000);
        CHECK(res.payload->max_controllers == 5);
        CHECK(res.payload->holder_hash == std::string(64, 'a'));
    }

    SECTION("V3 expired Pro key downgrades to Free") {
        const auto res = verifier.Verify(kV3ExpiredPro);
        REQUIRE(res.status == LicenseValidationStatus::Expired);
        REQUIRE_FALSE(res.IsValidPro());
        REQUIRE(res.EffectiveTier() == "free");
        REQUIRE(res.payload.has_value());
        CHECK(res.payload->tier == "pro");
    }

    SECTION("V4 valid Free key") {
        const auto res = verifier.Verify(kV4ValidFree);
        REQUIRE(res.status == LicenseValidationStatus::Valid);
        REQUIRE_FALSE(res.IsValidPro());
        REQUIRE(res.EffectiveTier() == "free");
        REQUIRE(res.payload.has_value());
        CHECK(res.payload->max_controllers == 1);
    }

    SECTION("V5 tampered payload rejected as InvalidSignature") {
        std::string tampered(kV1PerpetualPro);
        const auto dot = tampered.find('.');
        REQUIRE(dot != std::string::npos);
        tampered[dot + 5] = (tampered[dot + 5] == 'A') ? 'B' : 'A';
        const auto res = verifier.Verify(tampered);
        REQUIRE(res.status == LicenseValidationStatus::InvalidSignature);
        REQUIRE(res.EffectiveTier() == "free");
    }

    SECTION("V6 tampered signature rejected as InvalidSignature") {
        std::string tampered(kV1PerpetualPro);
        tampered[tampered.size() - 2] = (tampered[tampered.size() - 2] == 'A') ? 'B' : 'A';
        const auto res = verifier.Verify(tampered);
        REQUIRE(res.status == LicenseValidationStatus::InvalidSignature);
        REQUIRE(res.EffectiveTier() == "free");
    }

    SECTION("V7 malformed inputs rejected cleanly") {
        const std::string badSig85(85, 'A');
        const std::string goodSig86(86, 'A');
        const std::string badSig87(87, 'A');
        const auto dot1 = kV1PerpetualPro.find('.');
        const auto dot2 = kV1PerpetualPro.find('.', dot1 + 1);
        const auto goodPayloadB64 = std::string(kV1PerpetualPro.substr(dot1 + 1, dot2 - dot1 - 1));

        CHECK(verifier.Verify("SUNDECK2." + goodPayloadB64 + "." + goodSig86).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("SUNDECK1." + goodPayloadB64 + "." + badSig85).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("SUNDECK1." + goodPayloadB64 + "." + badSig87).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("SUNDECK1.eyJhIjoxfQ==." + goodSig86).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("SUNDECK1.ab+c." + goodSig86).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("SUNDECK1.ab/c." + goodSig86).status ==
              LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify("not-a-key").status == LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify(kV7SignedInvalidJson).status == LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify(kV7SignedMissingLicenseId).status == LicenseValidationStatus::Malformed);
        CHECK(verifier.Verify(kV7SignedExtraField).status == LicenseValidationStatus::Malformed);
    }
}

TEST_CASE("LicenseEntitlements computes strict-gate vs soft-gate capabilities", "[license]") {
    const auto verifier = MakeTestVerifier();
    const auto proRes = verifier.Verify(kV1PerpetualPro);
    const auto expiredRes = verifier.Verify(kV3ExpiredPro);

    const auto strictFree = LicenseEntitlements::Compute(expiredRes, true);
    CHECK(strictFree.effective_tier == "free");
    CHECK_FALSE(strictFree.dynamic_hidpi);
    CHECK_FALSE(strictFree.uu_office_keymap);
    CHECK_FALSE(strictFree.clipboard_image);
    CHECK_FALSE(strictFree.file_upload);
    CHECK_FALSE(strictFree.file_download);
    CHECK(strictFree.max_controllers == 1);

    const auto strictPro = LicenseEntitlements::Compute(proRes, true);
    CHECK(strictPro.effective_tier == "pro");
    CHECK(strictPro.dynamic_hidpi);
    CHECK(strictPro.uu_office_keymap);
    CHECK(strictPro.clipboard_image);
    CHECK(strictPro.file_upload);
    CHECK(strictPro.file_download);
    CHECK_FALSE(strictPro.max_controllers.has_value());

    const auto softFree = LicenseEntitlements::Compute(expiredRes, false);
    CHECK(softFree.effective_tier == "free");
    CHECK(softFree.dynamic_hidpi);
    CHECK(softFree.uu_office_keymap);
    CHECK(softFree.clipboard_image);
    CHECK(softFree.file_upload);
    CHECK(softFree.file_download);
    CHECK_FALSE(softFree.max_controllers.has_value());
    CHECK_NOTHROW(LicenseVerifier::DefaultPublicKey());
}

TEST_CASE("Redactor masks offline SUNDECK1 license keys", "[license][logging]") {
    const std::string line = "Imported license=" + std::string(kV1PerpetualPro);
    const std::string redacted = sundeck::log::Redact(line);
    CHECK(redacted.find("qELK7FdL7aG0DcTlj9lnVwUfPn0wv6DXNPG83") == std::string::npos);
    CHECK(redacted.find("SUNDECK1.[REDACTED]") != std::string::npos);
}

#ifdef _WIN32
TEST_CASE("LicenseStore encrypts and reloads license key via DPAPI", "[license][dpapi]") {
    const auto tempPath = std::filesystem::temp_directory_path() /
        ("sundeck-lic-dpapi-" + std::to_string(::GetCurrentProcessId()) + ".dat");
    std::error_code ec;
    std::filesystem::remove(tempPath, ec);

    sundeck::license::LicenseStore store(tempPath);
    REQUIRE_FALSE(store.Load().has_value());

    store.Save({std::string(kV1PerpetualPro), "mac_sync"});
    const auto loaded = store.Load();
    REQUIRE(loaded.has_value());
    CHECK(loaded->license_key == kV1PerpetualPro);
    CHECK(loaded->source == "mac_sync");

    store.Clear();
    CHECK_FALSE(store.Load().has_value());
}
#endif
