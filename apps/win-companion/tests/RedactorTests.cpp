// RedactorTests.cpp — sensitive-data redaction coverage (Catch2 v3).

#include <catch2/catch_test_macros.hpp>

#include "logging/Redactor.hpp"

namespace red = sundeck::log;

TEST_CASE("Bearer tokens are redacted") {
    const auto out = red::Redact("pairing ok, Authorization: Bearer AbC123._~+/=-xY token");
    REQUIRE(out.find("Bearer [REDACTED]") != std::string::npos);
    REQUIRE(out.find("AbC123") == std::string::npos);
}

TEST_CASE("bearer lowercase prefix is redacted") {
    const auto out = red::Redact("retry with bearer 1a2b3c4d5e6f7g");
    REQUIRE(out.find("bearer [REDACTED]") != std::string::npos);
}

TEST_CASE("SUNDECK1 license keys are redacted") {
    const auto key = "SUNDECK1.eyJleHAiOjpudWxsfQ.8sV2v0mI_86W-9bXQ";
    const auto out = red::Redact("activated with " + std::string(key));
    REQUIRE(out.find("SUNDECK1.[REDACTED]") != std::string::npos);
    REQUIRE(out.find("eyJleHAi") == std::string::npos);
    REQUIRE(out.find("8sV2v0mI") == std::string::npos);
}

TEST_CASE("pairing PINs in explicit contexts are redacted") {
    SECTION("json field") {
        const auto out = red::Redact(R"({"pin": "482913", "ok": true})");
        REQUIRE(out.find(R"("pin": "[REDACTED]")") != std::string::npos);
        REQUIRE(out.find("482913") == std::string::npos);
    }
    SECTION("query style") {
        const auto out = red::Redact("pair url: pin=482913&fp=abcd");
        REQUIRE(out.find("pin=[REDACTED]") != std::string::npos);
    }
    SECTION("colon style") {
        const auto out = red::Redact("PIN: 482913");
        REQUIRE(out.find("482913") == std::string::npos);
    }
    SECTION("space style") {
        const auto out = red::Redact("user typed pin 482913 to pair");
        REQUIRE(out.find("482913") == std::string::npos);
    }
}

TEST_CASE("bare numbers are NOT redacted") {
    const auto out = red::Redact("resolution 2560x1600, fps 60, id 123456");
    REQUIRE(out.find("2560") != std::string::npos);
    REQUIRE(out.find("123456") != std::string::npos);
}

TEST_CASE("multi-line log lines all get treated") {
    const std::string in =
        "line1 Authorization: Bearer deadbeefcafe\n"
        "line2 pin=778812\n"
        "line3 harmless";
    const auto out = red::Redact(in);
    REQUIRE(out.find("deadbeefcafe") == std::string::npos);
    REQUIRE(out.find("778812") == std::string::npos);
    REQUIRE(out.find("line3 harmless") != std::string::npos);
}

TEST_CASE("clean text passes through unchanged") {
    const auto clean = "moonlight focus gained, profile=uu_office";
    REQUIRE(red::Redact(clean) == clean);
}

TEST_CASE("empty input is safe") {
    REQUIRE(red::Redact("").empty());
}


TEST_CASE("JSON tokens and clipboard payloads are redacted") {
    const auto out = red::Redact(R"({"token":"0f8fad5bd9cb469fa16570867728950e","payload_utf8":"秘密\npassword"})");
    REQUIRE(out.find("0f8fad5b") == std::string::npos);
    REQUIRE(out.find("秘密") == std::string::npos);
    REQUIRE(out.find(R"("token":"[REDACTED]")") != std::string::npos);
    REQUIRE(out.find(R"("payload_utf8":"[REDACTED]")") != std::string::npos);
}

TEST_CASE("pairing URI certificate fingerprint is redacted") {
    const auto out = red::Redact("sundeck://pair?host=::1&pin=123456&fp=" + std::string(64, 'a'));
    REQUIRE(out.find(std::string(64, 'a')) == std::string::npos);
    REQUIRE(out.find("fp=[REDACTED]") != std::string::npos);
    REQUIRE(out.find("123456") == std::string::npos);
}

TEST_CASE("Basic auth and JSON password fields are redacted") {
    const auto out = red::Redact(R"(Authorization: Basic dXNlcjpwYXNz {"password":"MySecretPassword!"})");
    REQUIRE(out.find("dXNlcjpwYXNz") == std::string::npos);
    REQUIRE(out.find("MySecretPassword!") == std::string::npos);
    REQUIRE(out.find("Basic [REDACTED]") != std::string::npos);
    REQUIRE(out.find(R"("password":"[REDACTED]")") != std::string::npos);
}

TEST_CASE("PEM certificate blocks such as Moonlight srvcert are redacted") {
    const std::string cert = "srvcert=@ByteArray(-----BEGIN CERTIFICATE-----\nMIIBIjANBgkqhkiG9w0BAQEF\n-----END CERTIFICATE-----)";
    const auto out = red::Redact(cert);
    REQUIRE(out.find("MIIBIjAN") == std::string::npos);
    REQUIRE(out.find("-----BEGIN CERTIFICATE-----[REDACTED]-----END CERTIFICATE-----") != std::string::npos);
}
