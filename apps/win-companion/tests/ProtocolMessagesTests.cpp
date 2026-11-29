#include <catch2/catch_test_macros.hpp>

#include "sync/ProtocolMessages.hpp"

using namespace sundeck::sync;
using nlohmann::json;

namespace {
const std::string kId = "550e8400-e29b-41d4-a716-446655440000";
const std::string kOtherId = "550e8400-e29b-41d4-a716-446655440001";
const std::string kDigest(64, 'a');

Capabilities Caps() {
    return {true, true, true, 10485760, 4294967296ULL};
}
}

TEST_CASE("pairing messages round trip with schema fields") {
    const PairRequest request{"482910", kId, "DESKTOP-WORK", "windows", "0.1.0"};
    const auto requestJson = ToJson(request);
    REQUIRE(PairRequestFromJson(requestJson).client_id == kId);

    PairResponse response;
    response.token = std::string(64, 'b');
    response.server_id = kOtherId;
    response.server_name = "Mac-mini.local";
    response.cert_sha256 = kDigest;
    response.license_key = std::nullopt;
    response.capabilities = Caps();
    const auto responseJson = ToJson(response);
    REQUIRE(responseJson.at("license_key").is_null());
    REQUIRE(PairResponseFromJson(responseJson).capabilities.max_upload_file_bytes == 4294967296ULL);
}

TEST_CASE("server status round trip includes nullable optional fields") {
    ServerStatusResponse status;
    status.server_id = kOtherId;
    status.server_name = "Mac mini";
    status.server_version = "0.1.0";
    status.license_tier = "free";
    status.virtual_display_active = false;
    status.capabilities = Caps();
    const auto encoded = ToJson(status);
    REQUIRE(ServerStatusResponseFromJson(encoded).active_display_id == std::nullopt);
}

TEST_CASE("text and image clipboard messages use their distinct strict shapes") {
    const auto text = ClipboardSync::Text(kId, kDigest, "中文\nEmoji 🙂", 1732500000, kOtherId);
    const auto textJson = ToJson(text);
    REQUIRE(ClipboardSyncFromJson(textJson).payload_utf8 == text.payload_utf8);

    const auto image = ClipboardSync::Image(kId, "image/png", kDigest,
                                             "/api/v1/blobs/" + kDigest, 420150,
                                             1732500005, kOtherId);
    const auto imageJson = ToJson(image);
    REQUIRE_FALSE(imageJson.contains("payload_utf8"));
    REQUIRE(ClipboardSyncFromJson(imageJson).size_bytes == 420150);

    auto invalid = imageJson;
    invalid["file_url"] = "/api/v1/blobs/" + std::string(64, 'b');
    REQUIRE_THROWS(ClipboardSyncFromJson(invalid));
    invalid = textJson;
    invalid["file_url"] = "/api/v1/blobs/" + kDigest;
    REQUIRE_THROWS(ClipboardSyncFromJson(invalid));
}

TEST_CASE("clipboard ack heartbeat and errors round trip") {
    const ClipboardAck ack{kId, "applied", std::nullopt};
    REQUIRE(ClipboardAckFromJson(ToJson(ack)).status == "applied");
    REQUIRE(PingPongFromJson(ToJson(PingPong{"ping", 1732500000})).type == "ping");
    REQUIRE(PingPongFromJson(ToJson(PingPong{"pong", 1732500001})).type == "pong");

    ErrorResponse error{{"AUTH_RATE_LIMITED", "Too many attempts.", true,
                         json{{"remaining_attempts", 0}}}};
    const auto decoded = ErrorResponseFromJson(ToJson(error));
    REQUIRE(decoded.error.code == "AUTH_RATE_LIMITED");
    REQUIRE(decoded.error.details->at("remaining_attempts") == 0);
}

TEST_CASE("blob and file upload responses round trip") {
    const BlobUploadResponse blob{kDigest, "/api/v1/blobs/" + kDigest, "image/jpeg", 100, 1732500300};
    REQUIRE(BlobUploadResponseFromJson(ToJson(blob)).mime == "image/jpeg");
    const FileUploadResponse file{kId, "设计稿 v2.pdf", "~/Downloads/SunDeckInbox/设计稿 v2.pdf",
                                  52428800, kDigest};
    REQUIRE(FileUploadResponseFromJson(ToJson(file)).saved_name == "设计稿 v2.pdf");
}

TEST_CASE("unknown fields malformed UUIDs and invalid enums are rejected") {
    PairRequest request{"482910", kId, "DESKTOP-WORK", "windows", "0.1.0"};
    auto value = ToJson(request);
    value["unexpected"] = true;
    REQUIRE_THROWS(PairRequestFromJson(value));
    value = ToJson(request);
    value["client_id"] = "not-a-uuid";
    REQUIRE_THROWS(PairRequestFromJson(value));
    value = ToJson(request);
    value["client_os"] = "linux";
    REQUIRE_THROWS(PairRequestFromJson(value));
    REQUIRE_THROWS(PingPongFromJson(json{{"type", "ping"}, {"timestamp", 0}, {"x", 1}}));
    REQUIRE_THROWS(ErrorDetailFromJson(json{{"code", "MADE_UP"}, {"message", "bad"}, {"retryable", false}}));
}
