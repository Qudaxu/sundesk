#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

namespace sundeck::sync {

inline constexpr std::uint64_t kMaxFileTransferBytes = 4294967296ULL;

[[nodiscard]] bool SupportsGeneration2(const nlohmann::json& probe);

struct Capabilities {
    bool clipboard_text = false;
    bool clipboard_image = false;
    bool file_upload = false;
    std::uint64_t max_clipboard_image_bytes = 0;
    std::uint64_t max_upload_file_bytes = 0;
    bool file_download = true;
    bool remote_control = true;
    bool dynamic_hidpi = true;
    bool uu_office_keymap = true;
    std::uint64_t max_download_file_bytes = kMaxFileTransferBytes;
};

struct NetworkProfile {
    bool remote_access_enabled = false;
    std::optional<std::string> tailscale_host;
    std::vector<std::string> lan_hosts;
    std::vector<std::string> public_ipv6_hosts;
};

struct PairRequest {
    std::string pin;
    std::string client_id;
    std::string client_name;
    std::string client_os = "windows";
    std::string client_version;
};

struct HostEntitlement {
    std::string server_id;
    std::string license_tier;
    unsigned trial_days_remaining = 0;
    std::optional<std::int64_t> trial_expires_at;
    Capabilities capabilities;
};

struct PairResponse : HostEntitlement {
    std::string token;
    std::string server_name;
    std::string cert_sha256;
    std::optional<NetworkProfile> network_profile;
};

struct ServerStatusResponse : HostEntitlement {
    std::string server_name;
    std::string server_version;
    bool virtual_display_active = false;
    std::optional<std::uint32_t> active_display_id;
    std::optional<NetworkProfile> network_profile;
};

struct SunshinePairRequest {
    std::string pin;
    std::string client_name;
};

struct SunshinePairResponse {
    bool ok = true;
};

struct ErrorDetail {
    std::string code;
    std::string message;
    bool retryable = false;
    std::optional<nlohmann::json> details;
};

struct ErrorResponse {
    ErrorDetail error;
};

struct ClipboardSync {
    std::string id;
    std::string mime;
    std::string sha256;
    std::optional<std::string> payload_utf8;
    std::optional<std::string> file_url;
    std::optional<std::uint64_t> size_bytes;
    std::int64_t timestamp = 0;
    std::optional<std::string> origin_device_id;

    static ClipboardSync Text(std::string id, std::string sha256,
                              std::string payload, std::int64_t timestamp,
                              std::optional<std::string> origin = std::nullopt);
    static ClipboardSync Image(std::string id, std::string mime, std::string sha256,
                               std::string fileUrl, std::uint64_t size,
                               std::int64_t timestamp,
                               std::optional<std::string> origin = std::nullopt);
    [[nodiscard]] bool isText() const noexcept;
};

struct ClipboardAck {
    std::string id;
    std::string status;
    std::optional<ErrorDetail> error;
};

struct PingPong {
    std::string type;
    std::int64_t timestamp = 0;
};

struct BlobUploadResponse {
    std::string sha256;
    std::string file_url;
    std::string mime;
    std::uint64_t size_bytes = 0;
    std::int64_t expires_at = 0;
};

struct FileUploadResponse {
    std::string file_id;
    std::string saved_name;
    std::string saved_path;
    std::uint64_t size_bytes = 0;
    std::string sha256;
};

struct RemoteControlChanges {
    std::optional<std::string> keymap_mode;
    std::optional<bool> keymap_paused;
    std::optional<bool> cursor_guard_enabled;
    std::optional<bool> terminal_bypass_enabled;
    std::optional<bool> prevent_sleep_enabled;
    std::optional<std::string> display_scale_mode;
    std::optional<bool> clipboard_sync_enabled;

    [[nodiscard]] bool Empty() const noexcept {
        return !keymap_mode.has_value() && !keymap_paused.has_value() &&
               !cursor_guard_enabled.has_value() && !terminal_bypass_enabled.has_value() &&
               !prevent_sleep_enabled.has_value() && !display_scale_mode.has_value() &&
               !clipboard_sync_enabled.has_value();
    }
};

struct SessionIdentity {
    std::string server_id;
    std::string client_id;
    std::string session_id;

    bool operator==(const SessionIdentity&) const = default;
};

struct CompanionSessionState {
    SessionIdentity identity;
    std::string status;
    std::optional<std::string> reason;
};

[[nodiscard]] nlohmann::json SessionIntent(const SessionIdentity& identity);
[[nodiscard]] CompanionSessionState SessionStateFromJson(const nlohmann::json& value);

struct RemoteControlRequest {
    std::string request_id;
    std::string action;  // "get_state" | "update"
    std::optional<RemoteControlChanges> changes;
    std::optional<std::string> session_id;
    std::int64_t timestamp = 0;
};

struct VirtualDisplaySummary {
    bool active = false;
    bool is_standby = false;
    std::optional<std::uint32_t> display_id;
    std::optional<int> logical_width;
    std::optional<int> logical_height;
    std::optional<int> physical_width;
    std::optional<int> physical_height;
    bool hidpi = false;
    std::optional<int> refresh_rate;
    std::vector<std::string> available_scale_modes;
    std::optional<std::string> app_name;
};

struct RemoteHostState : HostEntitlement {
    std::string keymap_mode;
    bool keymap_paused = false;
    bool cursor_guard_enabled = true;
    bool terminal_bypass_enabled = true;
    bool input_engine_ready = false;
    bool accessibility_granted = false;
    bool prevent_sleep_enabled = false;
    bool session_power_assertion_active = false;
    bool clipboard_sync_enabled = true;
    std::string display_scale_mode;
    VirtualDisplaySummary virtual_display;
    bool strict_gate_enforced = false;
};

struct RemoteStateSync {
    std::optional<std::string> request_id;
    std::string status;  // "sync" | "applied" | "rejected"
    std::string reason;  // "initial_sync" | "query" | "control_request" | "host_changed" | "session_changed" | "license_changed"
    std::int64_t timestamp = 0;
    RemoteHostState state;
    std::vector<std::string> rejected_fields;
    std::optional<ErrorDetail> error;
};

struct FileOffer {
    std::string transfer_id;
    std::string file_name;
    std::uint64_t size_bytes = 0;
    std::string sha256;
    std::optional<std::string> mime;
    std::string download_url;
    std::int64_t expires_at = 0;
    std::int64_t timestamp = 0;
    std::optional<std::string> origin_device_id;
    bool auto_accept_hint = true;
};

struct FileTransferAck {
    std::string transfer_id;
    std::string status;  // "accepted" | "downloading" | "completed" | "rejected" | "failed" | "cancelled"
    std::optional<std::uint64_t> transferred_bytes;
    std::optional<std::uint64_t> total_bytes;
    std::optional<std::string> saved_name;
    std::int64_t timestamp = 0;
    std::optional<ErrorDetail> error;
};

[[nodiscard]] nlohmann::json ToJson(const PairRequest& value);
[[nodiscard]] nlohmann::json ToJson(const PairResponse& value);
[[nodiscard]] nlohmann::json ToJson(const ServerStatusResponse& value);
[[nodiscard]] nlohmann::json ToJson(const SunshinePairRequest& value);
[[nodiscard]] nlohmann::json ToJson(const SunshinePairResponse& value);
[[nodiscard]] nlohmann::json ToJson(const NetworkProfile& value);
[[nodiscard]] nlohmann::json ToJson(const ClipboardSync& value);
[[nodiscard]] nlohmann::json ToJson(const ClipboardAck& value);
[[nodiscard]] nlohmann::json ToJson(const PingPong& value);
[[nodiscard]] nlohmann::json ToJson(const BlobUploadResponse& value);
[[nodiscard]] nlohmann::json ToJson(const FileUploadResponse& value);
[[nodiscard]] nlohmann::json ToJson(const ErrorDetail& value);
[[nodiscard]] nlohmann::json ToJson(const ErrorResponse& value);
[[nodiscard]] nlohmann::json ToJson(const RemoteControlRequest& value);
[[nodiscard]] nlohmann::json ToJson(const RemoteStateSync& value);
[[nodiscard]] nlohmann::json ToJson(const FileOffer& value);
[[nodiscard]] nlohmann::json ToJson(const FileTransferAck& value);

[[nodiscard]] PairRequest PairRequestFromJson(const nlohmann::json& value);
[[nodiscard]] PairResponse PairResponseFromJson(const nlohmann::json& value);
[[nodiscard]] ServerStatusResponse ServerStatusResponseFromJson(const nlohmann::json& value);
[[nodiscard]] SunshinePairRequest SunshinePairRequestFromJson(const nlohmann::json& value);
[[nodiscard]] SunshinePairResponse SunshinePairResponseFromJson(const nlohmann::json& value);
[[nodiscard]] NetworkProfile NetworkProfileFromJson(const nlohmann::json& value);
[[nodiscard]] ClipboardSync ClipboardSyncFromJson(const nlohmann::json& value);
[[nodiscard]] ClipboardAck ClipboardAckFromJson(const nlohmann::json& value);
[[nodiscard]] PingPong PingPongFromJson(const nlohmann::json& value);
[[nodiscard]] BlobUploadResponse BlobUploadResponseFromJson(const nlohmann::json& value);
[[nodiscard]] FileUploadResponse FileUploadResponseFromJson(const nlohmann::json& value);
[[nodiscard]] ErrorDetail ErrorDetailFromJson(const nlohmann::json& value);
[[nodiscard]] ErrorResponse ErrorResponseFromJson(const nlohmann::json& value);
[[nodiscard]] RemoteControlRequest RemoteControlRequestFromJson(const nlohmann::json& value);
[[nodiscard]] RemoteStateSync RemoteStateSyncFromJson(const nlohmann::json& value);
[[nodiscard]] FileOffer FileOfferFromJson(const nlohmann::json& value);
[[nodiscard]] FileTransferAck FileTransferAckFromJson(const nlohmann::json& value);

}  // namespace sundeck::sync
