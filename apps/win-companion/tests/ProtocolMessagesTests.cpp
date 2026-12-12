#include <catch2/catch_test_macros.hpp>

#include "sync/ProtocolMessages.hpp"
#include "sync/SyncError.hpp"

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
    response.license_tier = "pro";
    response.capabilities = Caps();
    const auto responseJson = ToJson(response);
    REQUIRE_FALSE(responseJson.contains("license_key"));
    REQUIRE(responseJson.at("trial_expires_at").is_null());
    auto invalid = responseJson;
    invalid["license_key"] = nullptr;
    REQUIRE_THROWS(PairResponseFromJson(invalid));
    REQUIRE(PairResponseFromJson(responseJson).capabilities.max_upload_file_bytes == 4294967296ULL);
}

TEST_CASE("server status round trip includes nullable optional fields") {
    ServerStatusResponse status;
    status.server_id = kOtherId;
    status.server_name = "Mac mini";
    status.server_version = "0.1.0";
    status.license_tier = "expired";
    status.trial_expires_at = 1750000000;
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

TEST_CASE("G2 requires complete capabilities and consistent host trial state") {
    const json legacyCaps = {
        {"clipboard_text", true},
        {"clipboard_image", true},
        {"file_upload", true},
        {"max_clipboard_image_bytes", 10485760},
        {"max_upload_file_bytes", 4294967296ULL}
    };
    const json fullCaps = {
        {"clipboard_text", true},
        {"clipboard_image", true},
        {"file_upload", false},
        {"file_download", false},
        {"remote_control", true},
        {"dynamic_hidpi", false},
        {"uu_office_keymap", false},
        {"max_clipboard_image_bytes", 10485760},
        {"max_upload_file_bytes", 4294967296ULL},
        {"max_download_file_bytes", 4294967296ULL}
    };
    NetworkProfile profile;
    profile.remote_access_enabled = true;
    profile.tailscale_host = "100.100.1.2";
    profile.lan_hosts = {"192.168.1.20"};
    profile.public_ipv6_hosts = {"2408:8207::1"};

    const json pairLegacy = {
        {"ok", true},
        {"token", std::string(64, 'b')},
        {"server_id", kOtherId},
        {"server_name", "Mac-mini"},
        {"cert_sha256", kDigest},
        {"protocol_version", "v1"},
        {"license_key", nullptr},
        {"capabilities", legacyCaps}
    };
    REQUIRE_THROWS(PairResponseFromJson(pairLegacy));


    json pairWithProfile = pairLegacy;
    pairWithProfile.erase("license_key");
    pairWithProfile["license_tier"] = "trial";
    pairWithProfile["trial_expires_at"] = 1750000000;
    pairWithProfile["trial_days_remaining"] = 0;
    REQUIRE_THROWS(PairResponseFromJson(pairWithProfile));
    pairWithProfile["trial_days_remaining"] = 7;
    REQUIRE_THROWS(PairResponseFromJson(pairWithProfile));
    pairWithProfile["capabilities"] = fullCaps;
    pairWithProfile["network_profile"] = ToJson(profile);
    const auto parsedFull = PairResponseFromJson(pairWithProfile);
    REQUIRE_FALSE(parsedFull.capabilities.file_download);
    REQUIRE_FALSE(parsedFull.capabilities.dynamic_hidpi);
    REQUIRE(parsedFull.network_profile.has_value());
    REQUIRE(parsedFull.network_profile->tailscale_host == "100.100.1.2");
    REQUIRE(parsedFull.network_profile->lan_hosts == std::vector<std::string>{"192.168.1.20"});

    json invalidProfile = ToJson(profile);
    invalidProfile["unexpected"] = 1;
    REQUIRE_THROWS(NetworkProfileFromJson(invalidProfile));
}

TEST_CASE("remote_control_request and remote_state_sync enforce G2 shapes") {
    RemoteControlRequest queryReq;
    queryReq.request_id = kId;
    queryReq.action = "get_state";
    queryReq.timestamp = 1732500100;
    const auto queryDecoded = RemoteControlRequestFromJson(ToJson(queryReq));
    REQUIRE(queryDecoded.action == "get_state");
    REQUIRE_FALSE(queryDecoded.changes.has_value());

    RemoteControlRequest updateReq;
    updateReq.request_id = kId;
    updateReq.action = "update";
    updateReq.session_id = kOtherId;
    RemoteControlChanges changes;
    changes.keymap_mode = "uu_office";
    changes.display_scale_mode = "hidpi_2x";
    updateReq.changes = changes;
    updateReq.timestamp = 1732500101;
    const auto updateDecoded = RemoteControlRequestFromJson(ToJson(updateReq));
    CHECK(updateDecoded.session_id == kOtherId);
    auto invalidUpdate = ToJson(updateReq);
    invalidUpdate["changes"]["prevent_sleep_enabled"] = true;
    CHECK_THROWS(RemoteControlRequestFromJson(invalidUpdate));
    invalidUpdate = ToJson(updateReq);
    invalidUpdate.erase("session_id");
    CHECK_THROWS(RemoteControlRequestFromJson(invalidUpdate));
    REQUIRE(updateDecoded.changes->keymap_mode == "uu_office");
    REQUIRE(updateDecoded.changes->display_scale_mode == "hidpi_2x");

    REQUIRE_THROWS(RemoteControlRequestFromJson(json{
        {"type", "remote_control_request"},
        {"request_id", kId},
        {"action", "update"},
        {"changes", json::object()},
        {"timestamp", 1732500102}
    }));
    REQUIRE_THROWS(RemoteControlRequestFromJson(json{
        {"type", "remote_control_request"},
        {"request_id", kId},
        {"action", "update"},
        {"changes", {{"unknown_field", true}}},
        {"timestamp", 1732500102}
    }));

    RemoteStateSync stateSync;
    stateSync.request_id = kId;
    stateSync.status = "applied";
    stateSync.reason = "control_request";
    stateSync.timestamp = 1732500103;
    stateSync.state.server_id = kOtherId;
    stateSync.state.license_tier = "pro";
    stateSync.state.keymap_mode = "uu_office";
    stateSync.state.display_scale_mode = "hidpi_2x";
    stateSync.state.virtual_display.active = true;
    stateSync.state.virtual_display.display_id = 42;
    stateSync.state.virtual_display.logical_width = 1280;
    stateSync.state.virtual_display.logical_height = 800;
    stateSync.state.virtual_display.physical_width = 2560;
    stateSync.state.virtual_display.physical_height = 1600;
    stateSync.state.virtual_display.hidpi = true;
    stateSync.state.virtual_display.refresh_rate = 120;
    stateSync.state.virtual_display.available_scale_modes = {"auto", "hidpi_2x", "native_1x"};
    stateSync.state.capabilities = Caps();
    const auto stateSyncJson = ToJson(stateSync);
    REQUIRE(RemoteStateSyncFromJson(stateSyncJson).state.virtual_display.refresh_rate == 120);

    json rejected = stateSyncJson;
    rejected["status"] = "rejected";
    rejected["rejected_fields"] = {"display_scale_mode"};
    rejected["error"] = {{"code", "LICENSE_PRO_REQUIRED"},
                         {"message", "Pro license required."},
                         {"retryable", false}};
    REQUIRE(RemoteStateSyncFromJson(rejected).error->code == "LICENSE_PRO_REQUIRED");

    rejected["error"] = nullptr;
    REQUIRE_THROWS(RemoteStateSyncFromJson(rejected));
}

TEST_CASE("file_offer file_transfer_ack and v1.0 error codes validate strictly") {
    FileOffer offer;
    offer.transfer_id = kId;
    offer.file_name = "设计稿 v2.pdf";
    offer.size_bytes = 52428800;
    offer.sha256 = kDigest;
    offer.mime = "application/pdf";
    offer.download_url = "/api/v1/files/download/" + kId;
    offer.expires_at = 1732500600;
    offer.timestamp = 1732500000;
    offer.auto_accept_hint = true;
    const auto offerJson = ToJson(offer);
    REQUIRE(FileOfferFromJson(offerJson).file_name == "设计稿 v2.pdf");

    json externalUrl = offerJson;
    externalUrl["download_url"] = "https://evil.example.com/payload.exe";
    REQUIRE_THROWS(FileOfferFromJson(externalUrl));

    json wrongUuidUrl = offerJson;
    wrongUuidUrl["download_url"] = "/api/v1/files/download/" + kOtherId;
    REQUIRE_THROWS(FileOfferFromJson(wrongUuidUrl));

    json oversize = offerJson;
    oversize["size_bytes"] = kMaxFileTransferBytes + 1ULL;
    REQUIRE_THROWS(FileOfferFromJson(oversize));

    FileTransferAck ack;
    ack.transfer_id = kId;
    ack.status = "downloading";
    ack.transferred_bytes = 65536;
    ack.total_bytes = 52428800;
    ack.timestamp = 1732500002;
    REQUIRE(FileTransferAckFromJson(ToJson(ack)).status == "downloading");

    FileTransferAck completed;
    completed.transfer_id = kId;
    completed.status = "completed";
    completed.transferred_bytes = 52428800;
    completed.total_bytes = 52428800;
    completed.saved_name = "设计稿 v2 (1).pdf";
    completed.timestamp = 1732500005;
    REQUIRE(FileTransferAckFromJson(ToJson(completed)).saved_name == "设计稿 v2 (1).pdf");

    REQUIRE_THROWS(FileTransferAckFromJson(json{
        {"type", "file_transfer_ack"},
        {"transfer_id", kId},
        {"status", "failed"},
        {"timestamp", 1732500006}
    }));

    const std::vector<std::string> v1Codes = {
        "FILE_OFFER_NOT_FOUND", "FILE_OFFER_EXPIRED", "FILE_OFFER_CANCELLED",
        "FILE_SOURCE_UNREADABLE", "LICENSE_PRO_REQUIRED",
        "CONTROL_UNSUPPORTED_FIELD", "CONTROL_DISPLAY_NOT_ACTIVE", "CONTROL_APPLY_FAILED"
    };
    for (const auto& code : v1Codes) {
        const auto err = ErrorDetailFromJson(json{{"code", code}, {"message", "ok"}, {"retryable", false}});
        REQUIRE(err.code == code);
    }
}

TEST_CASE("successful remote state sync clears only recovered remote control errors") {
    std::string code = "PROTO_BAD_REQUEST";
    std::string message = "Unsupported WebSocket frame type 'remote_control_request'.";

    ClearRecoveredRemoteControlError("rejected", code, message);
    REQUIRE(code == "PROTO_BAD_REQUEST");
    REQUIRE_FALSE(message.empty());

    ClearRecoveredRemoteControlError("sync", code, message);
    REQUIRE(code.empty());
    REQUIRE(message.empty());

    code = "CONTROL_DISPLAY_NOT_ACTIVE";
    message = "The virtual display is not active.";
    ClearRecoveredRemoteControlError("applied", code, message);
    REQUIRE(code.empty());
    REQUIRE(message.empty());

    code = "PROTO_BAD_REQUEST";
    message = "Invalid clipboard_sync payload.";
    ClearRecoveredRemoteControlError("sync", code, message);
    REQUIRE(code == "PROTO_BAD_REQUEST");
    REQUIRE(message == "Invalid clipboard_sync payload.");

    code = "FILE_OFFER_EXPIRED";
    message = "The file offer expired.";
    ClearRecoveredRemoteControlError("sync", code, message);
    REQUIRE(code == "FILE_OFFER_EXPIRED");
    REQUIRE(message == "The file offer expired.");
}

TEST_CASE("SunshinePairRequest and SunshinePairResponse validate strictly") {
    SunshinePairRequest req{"1234", "DESKTOP-WORK"};
    const auto reqJson = ToJson(req);
    REQUIRE(SunshinePairRequestFromJson(reqJson).pin == "1234");
    REQUIRE(SunshinePairResponseFromJson(ToJson(SunshinePairResponse{true})).ok);

    REQUIRE_THROWS(SunshinePairRequestFromJson(json{{"pin", "12a4"}, {"client_name", "PC"}}));
    REQUIRE_THROWS(SunshinePairRequestFromJson(json{{"pin", "123456"}, {"client_name", "PC"}}));
}

TEST_CASE("only a complete G2 protocol probe allows business requests") {
    json probe = {{"protocol_version", "v1"}, {"generation", 2},
                  {"features", {"fs", "session_owner", "host_license"}}};
    CHECK(SupportsGeneration2(probe));
    SECTION("older generation") { probe["generation"] = 1; }
    SECTION("future generation") { probe["generation"] = 3; }
    SECTION("wrong version") { probe["protocol_version"] = "v2"; }
    SECTION("missing feature") { probe["features"].erase(0); }
    SECTION("duplicate feature") { probe["features"].push_back("fs"); }
    SECTION("substituted feature") { probe["features"][0] = "unexpected"; }
    SECTION("extra field") { probe["license_key"] = nullptr; }
    SECTION("invalid JSON") { probe = json::parse("invalid", nullptr, false); }
    CHECK_FALSE(SupportsGeneration2(probe));
}

TEST_CASE("session state applies only to the matching launch identity") {
    const SessionIdentity launch{kOtherId, kId, "550e8400-e29b-41d4-a716-446655440009"};
    const auto intent = SessionIntent(launch);
    CHECK(intent.at("type") == "session_intent");
    auto state = intent;
    state["type"] = "session_state";
    state["status"] = "unknown";
    state["reason"] = "unknown";
    CHECK(SessionStateFromJson(state).identity == launch);
    state["session_id"] = kOtherId;
    CHECK_FALSE(SessionStateFromJson(state).identity == launch);
    state["status"] = "ended";
    CHECK_THROWS(SessionStateFromJson(state));
    state["reason"] = "host_reclaim";
    CHECK(SessionStateFromJson(state).reason == "host_reclaim");
}
