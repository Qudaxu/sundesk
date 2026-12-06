#include <catch2/catch_test_macros.hpp>

#include <nlohmann/json.hpp>

#include "sync/SafeJson.hpp"

using sundeck::sync::JsonArray;
using sundeck::sync::JsonBool;
using sundeck::sync::JsonInt;
using sundeck::sync::JsonInt64;
using sundeck::sync::JsonObjectOrNull;
using sundeck::sync::JsonString;
using sundeck::sync::JsonUint16;
using sundeck::sync::JsonUint64;
using sundeck::sync::JsonValueOrNull;

TEST_CASE("SafeJson helpers never throw on missing, null, or mistyped fields", "[sync][json]") {
    const nlohmann::json malformed = {
        {"type", "remote_state_sync"},
        {"status", "rejected"},
        {"code", nullptr},
        {"devices", "not-an-array"},
        {"paired", "true"},
        {"port", 999999},
        {"size_bytes", -42},
        {"rtt_ms", true},
        {"error", nullptr},
        {"state", {{"keymap_mode", "uu_office"}}}
    };

    CHECK(JsonString(malformed, "type") == "remote_state_sync");
    CHECK(JsonString(malformed, "code", "fallback") == "fallback");
    CHECK(JsonString(malformed, "missing", "default") == "default");
    CHECK_FALSE(JsonBool(malformed, "paired", false));
    CHECK(JsonUint16(malformed, "port", 48100) == 48100);
    CHECK(JsonUint64(malformed, "size_bytes", 0) == 0);
    CHECK(JsonInt(malformed, "rtt_ms", 12) == 12);
    CHECK(JsonInt64(malformed, "timestamp", -1) == -1);
    CHECK(JsonArray(malformed, "devices").empty());
    CHECK(JsonObjectOrNull(malformed, "error") == nullptr);
    CHECK(JsonObjectOrNull(malformed, "state") != nullptr);
    CHECK(JsonValueOrNull(malformed, "missing").is_null());

    const nlohmann::json valid = {
        {"devices", nlohmann::json::array({{{"id", "mac-1"}, {"name", "Mac"}}})},
        {"paired", true},
        {"port", 48100},
        {"size_bytes", 4294967296ULL},
        {"timestamp", 1750000000LL},
        {"rtt_ms", 8},
        {"error", {{"code", "CONTROL_APPLY_FAILED"}, {"message", "rejected"}}}
    };

    CHECK(JsonBool(valid, "paired", false));
    CHECK(JsonUint16(valid, "port", 0) == 48100);
    CHECK(JsonUint64(valid, "size_bytes", 0) == 4294967296ULL);
    CHECK(JsonInt64(valid, "timestamp", 0) == 1750000000LL);
    CHECK(JsonInt(valid, "rtt_ms", 0) == 8);
    CHECK(JsonArray(valid, "devices").size() == 1);
    const auto* errObj = JsonObjectOrNull(valid, "error");
    REQUIRE(errObj != nullptr);
    CHECK(JsonString(*errObj, "code") == "CONTROL_APPLY_FAILED");
    CHECK(JsonString(*errObj, "message") == "rejected");
    CHECK(JsonString(nlohmann::json::array(), "type", "empty") == "empty");
}
