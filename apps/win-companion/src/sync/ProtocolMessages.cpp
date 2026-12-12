#include "sync/ProtocolMessages.hpp"

#include <algorithm>
#include <cctype>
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
    const auto it = value.find(key);
    if (it == value.end() || it->is_boolean() || it->is_number_float() || !it->is_number_integer()) {
        BadMessage("invalid protocol unsigned integer");
    }
    std::uint64_t result = 0;
    if (it->is_number_unsigned()) {
        result = it->get<std::uint64_t>();
    } else {
        const auto signedVal = it->get<std::int64_t>();
        if (signedVal < 0) BadMessage("negative unsigned protocol integer");
        result = static_cast<std::uint64_t>(signedVal);
    }
    if (result < min || result > max) BadMessage("protocol integer out of range");
    return result;
}

int SignedInt(const Json& value, std::string_view key, int min, int max) {
    const auto u = Unsigned(value, key, static_cast<std::uint64_t>(min), static_cast<std::uint64_t>(max));
    return static_cast<int>(u);
}

std::optional<int> OptionalInt(const Json& value, std::string_view key, int min, int max) {
    const auto it = value.find(key);
    if (it == value.end() || it->is_null()) return std::nullopt;
    return SignedInt(value, key, min, max);
}

std::optional<std::uint32_t> OptionalUInt32(const Json& value, std::string_view key, std::uint32_t min) {
    const auto it = value.find(key);
    if (it == value.end() || it->is_null()) return std::nullopt;
    return static_cast<std::uint32_t>(Unsigned(value, key, min, UINT32_MAX));
}

std::optional<std::string> OptionalString(const Json& value, std::string_view key, std::size_t min, std::size_t max) {
    const auto it = value.find(key);
    if (it == value.end() || it->is_null()) return std::nullopt;
    return String(value, key, min, max);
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

Capabilities CapabilitiesFromJson(const Json& value) {
    KeysExactly(value,
                {"clipboard_text", "clipboard_image", "file_upload",
                 "max_clipboard_image_bytes", "max_upload_file_bytes",
                 "file_download", "remote_control", "dynamic_hidpi",
                 "uu_office_keymap", "max_download_file_bytes"});
    Capabilities caps;
    caps.clipboard_text = Boolean(value, "clipboard_text");
    caps.clipboard_image = Boolean(value, "clipboard_image");
    caps.file_upload = Boolean(value, "file_upload");
    caps.max_clipboard_image_bytes = Unsigned(value, "max_clipboard_image_bytes", 1, 10485760);
    caps.max_upload_file_bytes = Unsigned(value, "max_upload_file_bytes", 1, kMaxFileTransferBytes);
    caps.file_download = Boolean(value, "file_download");
    caps.remote_control = Boolean(value, "remote_control");
    caps.dynamic_hidpi = Boolean(value, "dynamic_hidpi");
    caps.uu_office_keymap = Boolean(value, "uu_office_keymap");
    caps.max_download_file_bytes = Unsigned(value, "max_download_file_bytes", 1, kMaxFileTransferBytes);
    return caps;
}

Json CapabilitiesToJson(const Capabilities& value) {
    Json result = {{"clipboard_text", value.clipboard_text},
                   {"clipboard_image", value.clipboard_image},
                   {"file_upload", value.file_upload},
                   {"file_download", value.file_download},
                   {"remote_control", value.remote_control},
                   {"dynamic_hidpi", value.dynamic_hidpi},
                   {"uu_office_keymap", value.uu_office_keymap},
                   {"max_clipboard_image_bytes", value.max_clipboard_image_bytes},
                   {"max_upload_file_bytes", value.max_upload_file_bytes},
                   {"max_download_file_bytes", value.max_download_file_bytes}};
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
        "FILE_INSUFFICIENT_SPACE", "FILE_IO_ERROR",
        "FILE_OFFER_NOT_FOUND", "FILE_OFFER_EXPIRED", "FILE_OFFER_CANCELLED",
        "FILE_SOURCE_UNREADABLE", "LICENSE_PRO_REQUIRED", "LICENSE_KEY_INVALID",
        "LICENSE_TARGET_MISMATCH", "LICENSE_STORAGE_FAILED", "SESSION_NOT_OWNER",
        "FS_PATH_FORBIDDEN", "FS_TCC_PERMISSION_REQUIRED", "FS_SOURCE_CHANGED", "FS_CONFLICT",
        "CONTROL_UNSUPPORTED_FIELD", "CONTROL_DISPLAY_NOT_ACTIVE", "CONTROL_APPLY_FAILED",
        "PROTO_BAD_REQUEST", "PROTO_UNSUPPORTED_VERSION", "PROTO_INTERNAL_ERROR"};
    return codes;
}

void ValidateKeymapMode(std::string_view mode) {
    if (mode != "uu_office" && mode != "mac_physical" && mode != "bypass") {
        BadMessage("invalid mac keymap mode");
    }
}

void ValidateScaleMode(std::string_view mode) {
    if (mode != "auto" && mode != "hidpi_3x" && mode != "hidpi_2x" &&
        mode != "hidpi_1_5x" && mode != "hidpi_1_25x" && mode != "native_1x") {
        BadMessage("invalid display scale mode");
    }
}

void ValidateRemoteControlField(std::string_view field) {
    static const std::set<std::string_view> allowed = {
        "keymap_mode", "keymap_paused", "cursor_guard_enabled",
        "terminal_bypass_enabled", "prevent_sleep_enabled",
        "display_scale_mode", "clipboard_sync_enabled"};
    if (!allowed.contains(field)) BadMessage("invalid remote control field");
}

void ValidateDownloadUrl(std::string_view url, std::string_view transferId) {
    static const std::regex pattern(
        "^/api/v1/files/download/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
    if (!std::regex_match(url.begin(), url.end(), pattern)) {
        BadMessage("invalid download_url format");
    }
    const auto prefix = std::string_view("/api/v1/files/download/");
    const auto suffix = url.substr(prefix.size());
    if (suffix.size() != transferId.size()) BadMessage("download_url transfer_id mismatch");
    for (std::size_t i = 0; i < suffix.size(); ++i) {
        const char a = static_cast<char>(std::tolower(static_cast<unsigned char>(suffix[i])));
        const char b = static_cast<char>(std::tolower(static_cast<unsigned char>(transferId[i])));
        if (a != b) BadMessage("download_url transfer_id mismatch");
    }
}

std::vector<std::string> UniqueStringArray(const Json& value, std::string_view key,
                                           std::size_t minLen, std::size_t maxLen) {
    const auto& arr = Field(value, key, Json::value_t::array);
    std::vector<std::string> out;
    std::set<std::string> seen;
    out.reserve(arr.size());
    for (const auto& item : arr) {
        if (!item.is_string()) BadMessage("array item must be string");
        auto s = item.get<std::string>();
        if (s.size() < minLen || s.size() > maxLen) BadMessage("array item length out of range");
        if (!seen.insert(s).second) BadMessage("array contains duplicate items");
        out.push_back(std::move(s));
    }
    return out;
}

VirtualDisplaySummary VirtualDisplaySummaryFromJson(const Json& value) {
    KeysExactly(value,
                {"active", "is_standby", "display_id", "logical_width", "logical_height",
                 "physical_width", "physical_height", "hidpi", "refresh_rate", "available_scale_modes"},
                {"app_name"});
    VirtualDisplaySummary summary;
    summary.active = Boolean(value, "active");
    summary.is_standby = Boolean(value, "is_standby");
    summary.display_id = OptionalUInt32(value, "display_id", 1);
    summary.logical_width = OptionalInt(value, "logical_width", 320, 15360);
    summary.logical_height = OptionalInt(value, "logical_height", 240, 8640);
    summary.physical_width = OptionalInt(value, "physical_width", 320, 15360);
    summary.physical_height = OptionalInt(value, "physical_height", 240, 8640);
    summary.hidpi = Boolean(value, "hidpi");
    summary.refresh_rate = OptionalInt(value, "refresh_rate", 1, 240);
    summary.available_scale_modes = UniqueStringArray(value, "available_scale_modes", 1, 32);
    for (const auto& mode : summary.available_scale_modes) ValidateScaleMode(mode);
    summary.app_name = OptionalString(value, "app_name", 1, 256);
    return summary;
}

Json VirtualDisplaySummaryToJson(const VirtualDisplaySummary& value) {
    Json result = {
        {"active", value.active},
        {"is_standby", value.is_standby},
        {"display_id", value.display_id ? Json(*value.display_id) : Json(nullptr)},
        {"logical_width", value.logical_width ? Json(*value.logical_width) : Json(nullptr)},
        {"logical_height", value.logical_height ? Json(*value.logical_height) : Json(nullptr)},
        {"physical_width", value.physical_width ? Json(*value.physical_width) : Json(nullptr)},
        {"physical_height", value.physical_height ? Json(*value.physical_height) : Json(nullptr)},
        {"hidpi", value.hidpi},
        {"refresh_rate", value.refresh_rate ? Json(*value.refresh_rate) : Json(nullptr)},
        {"available_scale_modes", value.available_scale_modes},
        {"app_name", value.app_name ? Json(*value.app_name) : Json(nullptr)}
    };
    return result;
}

void ReadHostEntitlement(const Json& value, HostEntitlement& host) {
    host.server_id = UuidField(value, "server_id");
    host.license_tier = String(value, "license_tier", 1, 8);
    host.trial_days_remaining = static_cast<unsigned>(Unsigned(value, "trial_days_remaining", 0, 7));
    if (!value.at("trial_expires_at").is_null()) {
        host.trial_expires_at = static_cast<std::int64_t>(Unsigned(value, "trial_expires_at", 0, INT64_MAX));
    }
    if (host.license_tier != "pro" && host.license_tier != "trial" && host.license_tier != "expired")
        BadMessage("unknown host entitlement");
    if ((host.license_tier == "pro") == host.trial_expires_at.has_value() ||
        (host.license_tier == "trial") != (host.trial_days_remaining > 0))
        BadMessage("inconsistent host trial");
    host.capabilities = CapabilitiesFromJson(value.at("capabilities"));
}

RemoteHostState RemoteHostStateFromJson(const Json& value) {
    KeysExactly(value,
                {"keymap_mode", "keymap_paused", "cursor_guard_enabled",
                 "terminal_bypass_enabled", "input_engine_ready", "accessibility_granted",
                 "prevent_sleep_enabled", "session_power_assertion_active",
                 "clipboard_sync_enabled", "display_scale_mode", "virtual_display",
                 "server_id", "trial_days_remaining", "trial_expires_at", "license_tier", "strict_gate_enforced", "capabilities"});
    RemoteHostState state;
    state.keymap_mode = String(value, "keymap_mode", 1, 32);
    ValidateKeymapMode(state.keymap_mode);
    state.keymap_paused = Boolean(value, "keymap_paused");
    state.cursor_guard_enabled = Boolean(value, "cursor_guard_enabled");
    state.terminal_bypass_enabled = Boolean(value, "terminal_bypass_enabled");
    state.input_engine_ready = Boolean(value, "input_engine_ready");
    state.accessibility_granted = Boolean(value, "accessibility_granted");
    state.prevent_sleep_enabled = Boolean(value, "prevent_sleep_enabled");
    state.session_power_assertion_active = Boolean(value, "session_power_assertion_active");
    state.clipboard_sync_enabled = Boolean(value, "clipboard_sync_enabled");
    state.display_scale_mode = String(value, "display_scale_mode", 1, 32);
    ValidateScaleMode(state.display_scale_mode);
    state.virtual_display = VirtualDisplaySummaryFromJson(value.at("virtual_display"));
    ReadHostEntitlement(value, state);
    state.strict_gate_enforced = Boolean(value, "strict_gate_enforced");
    return state;
}

Json RemoteHostStateToJson(const RemoteHostState& value) {
    return {
        {"keymap_mode", value.keymap_mode},
        {"keymap_paused", value.keymap_paused},
        {"cursor_guard_enabled", value.cursor_guard_enabled},
        {"terminal_bypass_enabled", value.terminal_bypass_enabled},
        {"input_engine_ready", value.input_engine_ready},
        {"accessibility_granted", value.accessibility_granted},
        {"prevent_sleep_enabled", value.prevent_sleep_enabled},
        {"session_power_assertion_active", value.session_power_assertion_active},
        {"clipboard_sync_enabled", value.clipboard_sync_enabled},
        {"display_scale_mode", value.display_scale_mode},
        {"virtual_display", VirtualDisplaySummaryToJson(value.virtual_display)},
        {"server_id", value.server_id},
        {"trial_days_remaining", value.trial_days_remaining},
        {"trial_expires_at", value.trial_expires_at},
        {"license_tier", value.license_tier},
        {"strict_gate_enforced", value.strict_gate_enforced},
        {"capabilities", CapabilitiesToJson(value.capabilities)}
    };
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

bool SupportsGeneration2(const Json& json) {
    if (!json.is_object() || json.size() != 3 || !json.contains("protocol_version") ||
        json.at("protocol_version") != "v1" || !json.contains("generation") ||
        !json.at("generation").is_number_integer() || json.at("generation") != 2 ||
        !json.contains("features")) return false;
    const auto& features = json.at("features");
    if (!features.is_array() || features.size() != 3) return false;
    for (const auto* required : {"host_license", "session_owner", "fs"}) {
        if (std::find(features.begin(), features.end(), required) == features.end())
            return false;
    }
    return true;
}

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

Json ToJson(const NetworkProfile& value) {
    Json result = {
        {"remote_access_enabled", value.remote_access_enabled},
        {"tailscale_host", value.tailscale_host ? Json(*value.tailscale_host) : Json(nullptr)},
        {"lan_hosts", value.lan_hosts},
        {"public_ipv6_hosts", value.public_ipv6_hosts}
    };
    (void)NetworkProfileFromJson(result);
    return result;
}

Json ToJson(const PairResponse& value) {
    Json result = {{"ok", true}, {"token", value.token}, {"server_id", value.server_id},
                   {"server_name", value.server_name}, {"cert_sha256", value.cert_sha256},
                   {"protocol_version", "v1"}, {"license_tier", value.license_tier},
                   {"trial_expires_at", value.trial_expires_at},
                   {"trial_days_remaining", value.trial_days_remaining},
                   {"capabilities", CapabilitiesToJson(value.capabilities)}};
    if (value.network_profile) result["network_profile"] = ToJson(*value.network_profile);
    (void)PairResponseFromJson(result);
    return result;
}

Json ToJson(const ServerStatusResponse& value) {
    Json result = {{"ok", true}, {"server_id", value.server_id}, {"server_name", value.server_name},
                   {"server_version", value.server_version}, {"protocol_version", "v1"},
                   {"license_tier", value.license_tier}, {"trial_expires_at", value.trial_expires_at},
                   {"trial_days_remaining", value.trial_days_remaining},
                   {"virtual_display_active", value.virtual_display_active},
                   {"active_display_id", value.active_display_id},
                   {"capabilities", CapabilitiesToJson(value.capabilities)}};
    if (value.network_profile) result["network_profile"] = ToJson(*value.network_profile);
    (void)ServerStatusResponseFromJson(result);
    return result;
}

Json ToJson(const SunshinePairRequest& value) {
    Json result = {{"pin", value.pin}, {"client_name", value.client_name}};
    (void)SunshinePairRequestFromJson(result);
    return result;
}

Json ToJson(const SunshinePairResponse& value) {
    if (!value.ok) BadMessage("invalid sunshine pair response");
    Json result = {{"ok", true}};
    (void)SunshinePairResponseFromJson(result);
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

NetworkProfile NetworkProfileFromJson(const Json& value) {
    KeysExactly(value, {"remote_access_enabled"}, {"tailscale_host", "lan_hosts", "public_ipv6_hosts"});
    NetworkProfile profile;
    profile.remote_access_enabled = Boolean(value, "remote_access_enabled");
    profile.tailscale_host = OptionalString(value, "tailscale_host", 1, 255);
    if (value.contains("lan_hosts")) profile.lan_hosts = UniqueStringArray(value, "lan_hosts", 1, 255);
    if (value.contains("public_ipv6_hosts")) {
        profile.public_ipv6_hosts = UniqueStringArray(value, "public_ipv6_hosts", 1, 255);
    }
    return profile;
}

PairResponse PairResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "token", "server_id", "server_name", "cert_sha256",
                        "protocol_version", "capabilities", "license_tier", "trial_days_remaining",
                        "trial_expires_at"}, {"network_profile"});
    if (!Boolean(value, "ok") || String(value, "protocol_version") != "v1") BadMessage("invalid pair response");
    PairResponse result;
    result.token = String(value, "token", 43, 128);
    ReadHostEntitlement(value, result);
    result.server_name = String(value, "server_name", 1, 128);
    result.cert_sha256 = Digest(value, "cert_sha256");
    if (value.contains("network_profile") && !value.at("network_profile").is_null()) {
        result.network_profile = NetworkProfileFromJson(value.at("network_profile"));
    }
    return result;
}

SunshinePairRequest SunshinePairRequestFromJson(const Json& value) {
    KeysExactly(value, {"pin", "client_name"});
    SunshinePairRequest result{String(value, "pin", 4, 4), String(value, "client_name", 1, 128)};
    if (!std::all_of(result.pin.begin(), result.pin.end(), [](char c) { return c >= '0' && c <= '9'; })) {
        BadMessage("invalid sunshine pairing PIN");
    }
    return result;
}

SunshinePairResponse SunshinePairResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok"});
    if (!Boolean(value, "ok")) BadMessage("invalid sunshine pair response");
    return SunshinePairResponse{true};
}

ServerStatusResponse ServerStatusResponseFromJson(const Json& value) {
    KeysExactly(value, {"ok", "server_id", "server_name", "server_version", "protocol_version",
                        "license_tier", "trial_expires_at", "trial_days_remaining",
                        "virtual_display_active", "capabilities"},
                { "active_display_id", "network_profile"});
    if (!Boolean(value, "ok") || String(value, "protocol_version") != "v1") BadMessage("invalid status response");
    ServerStatusResponse result;
    ReadHostEntitlement(value, result);
    result.server_name = String(value, "server_name", 1, 128);
    result.server_version = String(value, "server_version", 1, 64);
    result.virtual_display_active = Boolean(value, "virtual_display_active");
    if (value.contains("active_display_id") && !value.at("active_display_id").is_null()) {
        result.active_display_id = static_cast<std::uint32_t>(Unsigned(value, "active_display_id", 1, UINT32_MAX));
    }
    if (value.contains("network_profile") && !value.at("network_profile").is_null()) {
        result.network_profile = NetworkProfileFromJson(value.at("network_profile"));
    }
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

Json SessionIntent(const SessionIdentity& identity) {
    return {{"type", "session_intent"}, {"server_id", identity.server_id},
            {"client_id", identity.client_id}, {"session_id", identity.session_id}};
}

CompanionSessionState SessionStateFromJson(const Json& value) {
    const auto type = String(value, "type", 1, 64);
    SessionIdentity identity{UuidField(value, "server_id"), UuidField(value, "client_id"),
                             UuidField(value, "session_id")};
    if (type == "session_terminated_by_host") {
        KeysExactly(value, {"type", "server_id", "client_id", "session_id", "timestamp"});
        (void)Timestamp(value);
        return {std::move(identity), "ended", "host_reclaim"};
    }
    if (type != "session_state") BadMessage("invalid session state type");
    KeysExactly(value, {"type", "server_id", "client_id", "session_id", "status", "reason"});
    const auto status = String(value, "status", 1, 12);
    auto reason = OptionalString(value, "reason", 1, 16);
    if (!((status == "pending" || status == "confirmed") && !reason) &&
        !(status == "unknown" && reason == "unknown") &&
        !(status == "ended" && (reason == "normal" || reason == "host_reclaim")))
        BadMessage("invalid session status and reason");
    return {std::move(identity), status, std::move(reason)};
}

Json ToJson(const RemoteControlRequest& value) {
    Json result = {
        {"type", "remote_control_request"},
        {"request_id", value.request_id},
        {"action", value.action},
        {"timestamp", value.timestamp}
    };
    if (value.action == "update") {
        if (!value.changes || value.changes->Empty()) BadMessage("update request requires changes");
        Json changes = Json::object();
        if (value.changes->keymap_mode) changes["keymap_mode"] = *value.changes->keymap_mode;
        if (value.changes->keymap_paused) changes["keymap_paused"] = *value.changes->keymap_paused;
        if (value.changes->display_scale_mode) changes["display_scale_mode"] = *value.changes->display_scale_mode;
        if (value.changes->cursor_guard_enabled || value.changes->terminal_bypass_enabled ||
            value.changes->prevent_sleep_enabled || value.changes->clipboard_sync_enabled)
            BadMessage("settings are managed on the Mac or locally");
        result["session_id"] = value.session_id;
        result["changes"] = std::move(changes);
    }
    (void)RemoteControlRequestFromJson(result);
    return result;
}

RemoteControlRequest RemoteControlRequestFromJson(const Json& value) {
    const auto type = String(value, "type", 1, 64);
    if (type != "remote_control_request") BadMessage("invalid remote_control_request type");
    const auto action = String(value, "action", 1, 16);
    RemoteControlRequest result;
    result.request_id = UuidField(value, "request_id");
    result.action = action;
    result.timestamp = Timestamp(value);
    if (action == "get_state") {
        KeysExactly(value, {"type", "request_id", "action", "timestamp"});
    } else if (action == "update") {
        KeysExactly(value, {"type", "request_id", "action", "changes", "timestamp", "session_id"});
        result.session_id = UuidField(value, "session_id");
        const auto& c = value.at("changes");
        KeysExactly(c, {}, {"keymap_mode", "keymap_paused", "display_scale_mode"});
        RemoteControlChanges changes;
        if (c.contains("keymap_mode")) {
            changes.keymap_mode = String(c, "keymap_mode", 1, 32);
            ValidateKeymapMode(*changes.keymap_mode);
        }
        if (c.contains("keymap_paused")) changes.keymap_paused = Boolean(c, "keymap_paused");
        if (c.contains("display_scale_mode")) {
            changes.display_scale_mode = String(c, "display_scale_mode", 1, 32);
            ValidateScaleMode(*changes.display_scale_mode);
        }
        if (c.contains("clipboard_sync_enabled")) {
            changes.clipboard_sync_enabled = Boolean(c, "clipboard_sync_enabled");
        }
        if (changes.Empty()) BadMessage("remote control changes must not be empty");
        result.changes = std::move(changes);
    } else {
        BadMessage("invalid remote control action");
    }
    return result;
}

Json ToJson(const RemoteStateSync& value) {
    Json result = {
        {"type", "remote_state_sync"},
        {"request_id", value.request_id ? Json(*value.request_id) : Json(nullptr)},
        {"status", value.status},
        {"reason", value.reason},
        {"timestamp", value.timestamp},
        {"state", RemoteHostStateToJson(value.state)},
        {"rejected_fields", value.rejected_fields},
        {"error", value.error ? ToJson(*value.error) : Json(nullptr)}
    };
    (void)RemoteStateSyncFromJson(result);
    return result;
}

RemoteStateSync RemoteStateSyncFromJson(const Json& value) {
    KeysExactly(value, {"type", "status", "reason", "timestamp", "state"},
                {"request_id", "rejected_fields", "error"});
    if (String(value, "type", 1, 64) != "remote_state_sync") BadMessage("invalid remote_state_sync type");
    RemoteStateSync result;
    if (value.contains("request_id") && !value.at("request_id").is_null()) {
        result.request_id = UuidField(value, "request_id");
    }
    result.status = String(value, "status", 1, 16);
    if (result.status != "sync" && result.status != "applied" && result.status != "rejected") {
        BadMessage("invalid remote_state_sync status");
    }
    result.reason = String(value, "reason", 1, 32);
    static const std::set<std::string_view> reasons = {
        "initial_sync", "query", "control_request",
        "host_changed", "session_changed", "license_changed"};
    if (!reasons.contains(result.reason)) BadMessage("invalid remote_state_sync reason");
    result.timestamp = Timestamp(value);
    result.state = RemoteHostStateFromJson(value.at("state"));
    if (value.contains("rejected_fields")) {
        result.rejected_fields = UniqueStringArray(value, "rejected_fields", 1, 64);
        for (const auto& f : result.rejected_fields) ValidateRemoteControlField(f);
    }
    if (value.contains("error") && !value.at("error").is_null()) {
        result.error = ErrorDetailFromJson(value.at("error"));
    }
    if (result.status == "rejected") {
        if (!result.request_id || result.rejected_fields.empty() || !result.error) {
            BadMessage("rejected remote_state_sync missing required rejection fields");
        }
    } else if (result.status == "applied") {
        if (!result.request_id || result.error.has_value()) {
            BadMessage("applied remote_state_sync requires request_id and null error");
        }
    }
    return result;
}

Json ToJson(const FileOffer& value) {
    Json result = {
        {"type", "file_offer"},
        {"transfer_id", value.transfer_id},
        {"file_name", value.file_name},
        {"size_bytes", value.size_bytes},
        {"sha256", value.sha256},
        {"mime", value.mime ? Json(*value.mime) : Json(nullptr)},
        {"download_url", value.download_url},
        {"expires_at", value.expires_at},
        {"timestamp", value.timestamp},
        {"auto_accept_hint", value.auto_accept_hint}
    };
    if (value.origin_device_id) result["origin_device_id"] = *value.origin_device_id;
    (void)FileOfferFromJson(result);
    return result;
}

FileOffer FileOfferFromJson(const Json& value) {
    KeysExactly(value,
                {"type", "transfer_id", "file_name", "size_bytes", "sha256",
                 "download_url", "expires_at", "timestamp"},
                {"mime", "origin_device_id", "auto_accept_hint"});
    if (String(value, "type", 1, 32) != "file_offer") BadMessage("invalid file_offer type");
    FileOffer offer;
    offer.transfer_id = UuidField(value, "transfer_id");
    offer.file_name = String(value, "file_name", 1, 255);
    offer.size_bytes = Unsigned(value, "size_bytes", 0, kMaxFileTransferBytes);
    offer.sha256 = Digest(value);
    offer.mime = OptionalString(value, "mime", 1, 128);
    offer.download_url = String(value, "download_url", 59, 64);
    ValidateDownloadUrl(offer.download_url, offer.transfer_id);
    offer.expires_at = Timestamp(value, "expires_at");
    offer.timestamp = Timestamp(value);
    if (value.contains("origin_device_id")) offer.origin_device_id = UuidField(value, "origin_device_id");
    if (value.contains("auto_accept_hint")) offer.auto_accept_hint = Boolean(value, "auto_accept_hint");
    return offer;
}

Json ToJson(const FileTransferAck& value) {
    Json result = {
        {"type", "file_transfer_ack"},
        {"transfer_id", value.transfer_id},
        {"status", value.status},
        {"timestamp", value.timestamp},
        {"error", value.error ? ToJson(*value.error) : Json(nullptr)}
    };
    if (value.transferred_bytes) result["transferred_bytes"] = *value.transferred_bytes;
    if (value.total_bytes) result["total_bytes"] = *value.total_bytes;
    if (value.saved_name) result["saved_name"] = *value.saved_name;
    (void)FileTransferAckFromJson(result);
    return result;
}

FileTransferAck FileTransferAckFromJson(const Json& value) {
    KeysExactly(value, {"type", "transfer_id", "status", "timestamp"},
                {"transferred_bytes", "total_bytes", "saved_name", "error"});
    if (String(value, "type", 1, 32) != "file_transfer_ack") BadMessage("invalid file_transfer_ack type");
    FileTransferAck ack;
    ack.transfer_id = UuidField(value, "transfer_id");
    ack.status = String(value, "status", 1, 16);
    static const std::set<std::string_view> statuses = {
        "accepted", "downloading", "completed", "rejected", "failed", "cancelled"};
    if (!statuses.contains(ack.status)) BadMessage("invalid file_transfer_ack status");
    ack.timestamp = Timestamp(value);
    if (value.contains("transferred_bytes")) {
        ack.transferred_bytes = Unsigned(value, "transferred_bytes", 0, kMaxFileTransferBytes);
    }
    if (value.contains("total_bytes")) {
        ack.total_bytes = Unsigned(value, "total_bytes", 0, kMaxFileTransferBytes);
    }
    ack.saved_name = OptionalString(value, "saved_name", 1, 255);
    if (value.contains("error") && !value.at("error").is_null()) {
        ack.error = ErrorDetailFromJson(value.at("error"));
    }
    if ((ack.status == "rejected" || ack.status == "failed") && !ack.error) {
        BadMessage("rejected/failed file_transfer_ack requires error");
    }
    if (ack.status == "downloading" && (!ack.transferred_bytes || !ack.total_bytes)) {
        BadMessage("downloading file_transfer_ack requires transferred_bytes and total_bytes");
    }
    if (ack.status == "completed" && (!ack.saved_name || ack.error.has_value())) {
        BadMessage("completed file_transfer_ack requires saved_name and null error");
    }
    return ack;
}

}  // namespace sundeck::sync
