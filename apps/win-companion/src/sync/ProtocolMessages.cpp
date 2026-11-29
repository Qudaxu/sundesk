#include "sync/ProtocolMessages.hpp"

#include <algorithm>
#include <regex>
#include <set>
#include <stdexcept>
#include <string_view>
#include <vector>

#include "sync/Sha256.hpp"

namespace sundeck::sync {
namespace {

using Json = nlohmann::json;
using Keys = std::vector<std::string_view>;

[[noreturn]] void BadMessage(std::string_view message) {
    throw std::invalid_argument(std::string(message));
}

void Object(const Json& value) {
    if (!value.is_object()) BadMessage("protocol message must be an object");
}

void KeysExactly(const Json& value, Keys required, Keys optional = {}) {
    Object(value);
    std::set<std::string> allowed(required.begin(), required.end());
    allowed.insert(optional.begin(), optional.end());
    for (const auto& key : required) {
        if (!value.contains(key)) BadMessage("missing required protocol field");
    }
    for (auto it = value.begin(); it != value.end(); ++it) {
        if (!allowed.contains(it.key())) BadMessage("unknown protocol field");
    }
}

const Json& Field(const Json& value, std::string_view key, Json::value_t type) {
    const auto it = value.find(key);
    if (it == value.end() || it->type() != type) BadMessage("invalid protocol field type");
    return *it;
}

std::string String(const Json& value, std::string_view key, std::size_t min = 0,
                   std::size_t max = std::string::npos) {
    auto result = Field(value, key, Json::value_t::string).get<std::string>();
    if (result.size() < min || result.size() > max) BadMessage("invalid protocol string length");
    return result;
}

bool Boolean(const Json& value, std::string_view key) {
    return Field(value, key, Json::value_t::boolean).get<bool>();
}

std::uint64_t Unsigned(const Json& value, std::string_view key, std::uint64_t min = 0,
                       std::uint64_t max = UINT64_MAX) {
    const auto& field = Field(value, key, Json::value_t::number_unsigned);
    const auto result = field.get<std::uint64_t>();
    if (result < min || result > max) BadMessage("protocol integer out of range");
    return result;
}

std::int64_t Timestamp(const Json& value, std::string_view key = "timestamp") {
    const auto& field = value.at(key);
    if (!field.is_number_integer() || field.is_number_unsigned()) {
        if (!field.is_number_unsigned()) BadMessage("invalid timestamp");
    }
    const auto result = field.get<std::int64_t>();
    if (result < 0) BadMessage("negative timestamp");
    return result;
}

bool Uuid(std::string_view value) {
    static const std::regex pattern(
        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$");
    return std::regex_match(value.begin(), value.end(), pattern);
}

std::string UuidField(const Json& value, std::string_view key) {
    auto result = String(value, key, 36, 36);
    if (!Uuid(result)) BadMessage("invalid UUID");
    return result;
}

std::string Digest(const Json& value, std::string_view key = "sha256") {
    auto result = String(value, key, 64, 64);
    if (!Sha256::IsLowerHexDigest(result)) BadMessage("invalid SHA-256 digest");
    return result;
}

void ValidLicense(const std::optional<std::string>& license) {
    if (!license) return;
    static const std::regex pattern("^SUNDECK1\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]{86}$");
    if (!std::regex_match(*license, pattern)) BadMessage("invalid license key encoding");
}

std::optional<std::string> OptionalLicense(const Json& value) {
    const auto it = value.find("license_key");
    if (it == value.end() || it->is_null()) return std::nullopt;
    if (!it->is_string()) BadMessage("invalid optional license key");
    std::optional<std::string> result = it->get<std::string>();
    ValidLicense(result);
    return result;
}

Capabilities CapabilitiesFromJson(const Json& value) {
    KeysExactly(value, {"clipboard_text", "clipboard_image", "file_upload",
                        "max_clipboard_image_bytes", "max_upload_file_bytes"});
    return {Boolean(value, "clipboard_text"), Boolean(value, "clipboard_image"),
            Boolean(value, "file_upload"), Unsigned(value, "max_clipboard_image_bytes", 1, 10485760),
            Unsigned(value, "max_upload_file_bytes", 1)};
}

Json CapabilitiesToJson(const Capabilities& value) {
    Json result = {{"clipboard_text", value.clipboard_text},
                   {"clipboard_image", value.clipboard_image},
                   {"file_upload", value.file_upload},
                   {"max_clipboard_image_bytes", value.max_clipboard_image_bytes},
                   {"max_upload_file_bytes", value.max_upload_file_bytes}};
    (void)CapabilitiesFromJson(result);
    return result;
}

const std::set<std::string>& ErrorCodes() {
    static const std::set<std::string> codes = {
        "IPC_INVALID_REQUEST", "IPC_MISSING_ENV", "IPC_DISPLAY_CREATE_FAILED",
        "IPC_DISPLAY_NOT_ACTIVE", "IPC_PERMISSION_DENIED", "IPC_TIMEOUT",
        "AUTH_PIN_INVALID", "AUTH_PIN_EXPIRED", "AUTH_RATE_LIMITED",
        "AUTH_TOKEN_MISSING", "AUTH_TOKEN_INVALID", "AUTH_TOKEN_REVOKED",
        "AUTH_TLS_FINGERPRINT_MISMATCH", "CLIPBOARD_PAYLOAD_TOO_LARGE",
        "CLIPBOARD_UNSUPPORTED_MIME", "CLIPBOARD_HASH_MISMATCH",
        "CLIPBOARD_BLOB_NOT_FOUND", "CLIPBOARD_WRITE_FAILED", "FILE_INVALID_FILENAME",
        "FILE_MISSING_HEADER", "FILE_HASH_MISMATCH", "FILE_TOO_LARGE",
        "FILE_INSUFFICIENT_SPACE", "FILE_IO_ERROR", "PROTO_BAD_REQUEST",
        "PROTO_UNSUPPORTED_VERSION", "PROTO_INTERNAL_ERROR"};
    return codes;
}

void ValidateBlobUrl(std::string_view url, std::string_view digest) {
    if (url != "/api/v1/blobs/" + std::string(digest)) BadMessage("blob URL does not match digest");
}

void ValidateAckStatus(std::string_view status) {
    if (status != "applied" && status != "ignored_duplicate" && status != "rejected") {
        BadMessage("invalid clipboard acknowledgement status");
    }
}

}  // namespace

ClipboardSync ClipboardSync::Text(std::string messageId, std::string digest, std::string payload,
                                  std::int64_t time, std::optional<std::string> origin) {
    ClipboardSync value;
    value.id = std::move(messageId);
    value.mime = "text/plain";
    value.sha256 = std::move(digest);
    value.payload_utf8 = std::move(payload);
    value.timestamp = time;
    value.origin_device_id = std::move(origin);
    return value;
}

ClipboardSync ClipboardSync::Image(std::string messageId, std::string imageMime, std::string digest,
                                   std::string fileUrl, std::uint64_t size, std::int64_t time,
                                   std::optional<std::string> origin) {
    ClipboardSync value;
    value.id = std::move(messageId);
    value.mime = std::move(imageMime);
    value.sha256 = std::move(digest);
    value.file_url = std::move(fileUrl);
    value.size_bytes = size;
    value.timestamp = time;
    value.origin_device_id = std::move(origin);
    return value;
}

bool ClipboardSync::isText() const noexcept { return mime == "text/plain"; }

Json ToJson(const PairRequest& value) {
    Json result = {{"pin", value.pin}, {"client_id", value.client_id},
                   {"client_name", value.client_name}, {"client_os", value.client_os},
                   {"client_version", value.client_version}};
    (void)PairRequestFromJson(result);
    return result;
}

Json ToJson(const PairResponse& value) {
    Json result = {{"ok", true}, {"token", value.token}, {"server_id", value.server_id},
                   {"server_name", value.server_name}, {"cert_sha256", value.cert_sha256},
                   {"protocol_version", "v1"}, {"license_key", value.license_key},
                   {"capabilities", CapabilitiesToJson(value.capabilities)}};
    (void)PairResponseFromJson(result);
    return result;
}

Json ToJson(const ServerStatusResponse& value) {
    Json result = {{"ok", true}, {"server_id", value.server_id}, {"server_name", value.server_name},
                   {"server_version", value.server_version}, {"protocol_version", "v1"},
                   {"license_tier", value.license_tier}, {"license_key", value.license_key},
                   {"virtual_display_active", value.virtual_display_active},
                   {"active_display_id", value.active_display_id},
                   {"capabilities", CapabilitiesToJson(value.capabilities)}};
    (void)ServerStatusResponseFromJson(result);
    return result;
}

Json ToJson(const ClipboardSync& value) {
    Json result = {{"type", "clipboard_sync"}, {"id", value.id}, {"mime", value.mime},
                   {"sha256", value.sha256}, {"timestamp", value.timestamp}};
    if (value.payload_utf8) result["payload_utf8"] = *value.payload_utf8;
    if (value.file_url) result["file_url"] = *value.file_url;
    if (value.size_bytes) result["size_bytes"] = *value.size_bytes;
    if (value.origin_device_id) result["origin_device_id"] = *value.origin_device_id;
    (void)ClipboardSyncFromJson(result);
    return result;
}

Json ToJson(const ClipboardAck& value) {
    Json result = {{"type", "clipboard_ack"}, {"id", value.id}, {"status", value.status}};
    if (value.error) result["error"] = ToJson(*value.error);
    (void)ClipboardAckFromJson(result);
    return result;
}

Json ToJson(const PingPong& value) {
    Json result = {{"type", value.type}, {"timestamp", value.timestamp}};
    (void)PingPongFromJson(result);
    return result;
}

Json ToJson(const BlobUploadResponse& value) {
    Json result = {{"ok", true}, {"sha256", value.sha256}, {"file_url", value.file_url},
                   {"mime", value.mime}, {"size_bytes", value.size_bytes},
                   {"expires_at", value.expires_at}};
    (void)BlobUploadResponseFromJson(result);
    return result;
}

Json ToJson(const FileUploadResponse& value) {
    Json result = {{"ok", true}, {"file_id", value.file_id}, {"saved_name", value.saved_name},
                   {"saved_path", value.saved_path}, {"size_bytes", value.size_bytes},
                   {"sha256", value.sha256}};
    (void)FileUploadResponseFromJson(result);
    return result;
}

Json ToJson(const ErrorDetail& value) {
    Json result = {{"code", value.code}, {"message", value.message}, {"retryable", value.retryable}};
    if (value.details) result["details"] = *value.details;
    (void)ErrorDetailFromJson(result);
    return result;
}

Json ToJson(const ErrorResponse& value) {
    Json result = {{"ok", false}, {"error", ToJson(value.error)}};
    (void)ErrorResponseFromJson(result);
    return result;
}

PairRequest PairRequestFromJson(const Json& value) {
    KeysExactly(value, {"pin", "client_id", "client_name", "client_os", "client_version"});
    PairRequest result{String(value, "pin", 6, 6), UuidField(value, "client_id"),
                       String(value, "client_name", 1, 128), String(value, "client_os", 1, 16),
                       String(value, "client_version", 1, 64)};
    if (!std::all_of(result.pin.begin(), result.pin.end(), [](char c) { return c >= '0' && c <= '9'; })) {
        BadMessage("invalid pairing PIN");
    }
    static const std::set<std::string> systems = {"windows", "macos", "ios", "harmonyos", "web"};
    if (!systems.contains(result.client_os)) BadMessage("invalid client OS");
    return result;
}

PairResponse PairResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "token", "server_id", "server_name", "cert_sha256",
                        "protocol_version", "capabilities"}, {"license_key"});
    if (!Boolean(value, "ok") || String(value, "protocol_version") != "v1") BadMessage("invalid pair response");
    PairResponse result;
    result.token = String(value, "token", 43, 128);
    result.server_id = UuidField(value, "server_id");
    result.server_name = String(value, "server_name", 1, 128);
    result.cert_sha256 = Digest(value, "cert_sha256");
    result.license_key = OptionalLicense(value);
    result.capabilities = CapabilitiesFromJson(value.at("capabilities"));
    return result;
}

ServerStatusResponse ServerStatusResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "server_id", "server_name", "server_version", "protocol_version",
                        "license_tier", "virtual_display_active", "capabilities"},
                {"license_key", "active_display_id"});
    if (!Boolean(value, "ok") || String(value, "protocol_version") != "v1") BadMessage("invalid status response");
    ServerStatusResponse result;
    result.server_id = UuidField(value, "server_id");
    result.server_name = String(value, "server_name", 1, 128);
    result.server_version = String(value, "server_version", 1, 64);
    result.license_tier = String(value, "license_tier", 1, 8);
    if (result.license_tier != "free" && result.license_tier != "pro") BadMessage("invalid license tier");
    result.license_key = OptionalLicense(value);
    result.virtual_display_active = Boolean(value, "virtual_display_active");
    if (value.contains("active_display_id") && !value.at("active_display_id").is_null()) {
        result.active_display_id = static_cast<std::uint32_t>(Unsigned(value, "active_display_id", 1, UINT32_MAX));
    }
    result.capabilities = CapabilitiesFromJson(value.at("capabilities"));
    return result;
}

ClipboardSync ClipboardSyncFromJson(const Json& value) {
    KeysExactly(value, {"type", "id", "mime", "sha256", "timestamp"},
                {"payload_utf8", "file_url", "size_bytes", "origin_device_id"});
    if (String(value, "type") != "clipboard_sync") BadMessage("invalid clipboard message type");
    ClipboardSync result;
    result.id = UuidField(value, "id");
    result.mime = String(value, "mime", 1, 32);
    result.sha256 = Digest(value);
    result.timestamp = Timestamp(value);
    if (value.contains("origin_device_id")) result.origin_device_id = UuidField(value, "origin_device_id");
    if (result.mime == "text/plain") {
        KeysExactly(value, {"type", "id", "mime", "sha256", "payload_utf8", "timestamp"},
                    {"origin_device_id"});
        result.payload_utf8 = String(value, "payload_utf8", 0, 1048576);
    } else if (result.mime == "image/png" || result.mime == "image/jpeg") {
        KeysExactly(value, {"type", "id", "mime", "sha256", "file_url", "size_bytes", "timestamp"},
                    {"origin_device_id"});
        result.file_url = String(value, "file_url", 78, 78);
        result.size_bytes = Unsigned(value, "size_bytes", 1, 10485760);
        ValidateBlobUrl(*result.file_url, result.sha256);
    } else {
        BadMessage("unsupported clipboard MIME");
    }
    return result;
}

ClipboardAck ClipboardAckFromJson(const Json& value) {
    KeysExactly(value, {"type", "id", "status"}, {"error"});
    if (String(value, "type") != "clipboard_ack") BadMessage("invalid clipboard ack type");
    ClipboardAck result{UuidField(value, "id"), String(value, "status", 1, 32), std::nullopt};
    ValidateAckStatus(result.status);
    if (value.contains("error")) result.error = ErrorDetailFromJson(value.at("error"));
    return result;
}

PingPong PingPongFromJson(const Json& value) {
    KeysExactly(value, {"type", "timestamp"});
    PingPong result{String(value, "type", 3, 4), Timestamp(value)};
    if (result.type != "ping" && result.type != "pong") BadMessage("invalid heartbeat type");
    return result;
}

BlobUploadResponse BlobUploadResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "sha256", "file_url", "mime", "size_bytes", "expires_at"});
    if (!Boolean(value, "ok")) BadMessage("invalid blob response");
    BlobUploadResponse result;
    result.sha256 = Digest(value);
    result.file_url = String(value, "file_url", 78, 78);
    result.mime = String(value, "mime", 1, 32);
    if (result.mime != "image/png" && result.mime != "image/jpeg") BadMessage("invalid blob MIME");
    result.size_bytes = Unsigned(value, "size_bytes", 1, 10485760);
    result.expires_at = Timestamp(value, "expires_at");
    ValidateBlobUrl(result.file_url, result.sha256);
    return result;
}

FileUploadResponse FileUploadResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "file_id", "saved_name", "saved_path", "size_bytes", "sha256"});
    if (!Boolean(value, "ok")) BadMessage("invalid file upload response");
    FileUploadResponse result;
    result.file_id = UuidField(value, "file_id");
    result.saved_name = String(value, "saved_name", 1, 255);
    result.saved_path = String(value, "saved_path", 1, 1024);
    result.size_bytes = Unsigned(value, "size_bytes");
    result.sha256 = Digest(value);
    return result;
}

ErrorDetail ErrorDetailFromJson(const Json& value) {
    KeysExactly(value, {"code", "message", "retryable"}, {"details"});
    ErrorDetail result{String(value, "code", 1, 64), String(value, "message", 1, 1024),
                       Boolean(value, "retryable"), std::nullopt};
    if (!ErrorCodes().contains(result.code)) BadMessage("unknown protocol error code");
    if (value.contains("details")) {
        if (!value.at("details").is_object()) BadMessage("error details must be an object");
        result.details = value.at("details");
    }
    return result;
}

ErrorResponse ErrorResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "error"});
    if (Boolean(value, "ok")) BadMessage("error response ok must be false");
    return {ErrorDetailFromJson(value.at("error"))};
}

}  // namespace sundeck::sync
