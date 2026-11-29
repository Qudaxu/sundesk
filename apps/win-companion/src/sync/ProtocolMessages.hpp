#pragma once

#include <cstdint>
#include <optional>
#include <string>

#include <nlohmann/json.hpp>

namespace sundeck::sync {

struct Capabilities {
    bool clipboard_text = false;
    bool clipboard_image = false;
    bool file_upload = false;
    std::uint64_t max_clipboard_image_bytes = 0;
    std::uint64_t max_upload_file_bytes = 0;
};

struct PairRequest {
    std::string pin;
    std::string client_id;
    std::string client_name;
    std::string client_os = "windows";
    std::string client_version;
};

struct PairResponse {
    std::string token;
    std::string server_id;
    std::string server_name;
    std::string cert_sha256;
    std::optional<std::string> license_key;
    Capabilities capabilities;
};

struct ServerStatusResponse {
    std::string server_id;
    std::string server_name;
    std::string server_version;
    std::string license_tier;
    std::optional<std::string> license_key;
    bool virtual_display_active = false;
    std::optional<std::uint32_t> active_display_id;
    Capabilities capabilities;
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

[[nodiscard]] nlohmann::json ToJson(const PairRequest& value);
[[nodiscard]] nlohmann::json ToJson(const PairResponse& value);
[[nodiscard]] nlohmann::json ToJson(const ServerStatusResponse& value);
[[nodiscard]] nlohmann::json ToJson(const ClipboardSync& value);
[[nodiscard]] nlohmann::json ToJson(const ClipboardAck& value);
[[nodiscard]] nlohmann::json ToJson(const PingPong& value);
[[nodiscard]] nlohmann::json ToJson(const BlobUploadResponse& value);
[[nodiscard]] nlohmann::json ToJson(const FileUploadResponse& value);
[[nodiscard]] nlohmann::json ToJson(const ErrorDetail& value);
[[nodiscard]] nlohmann::json ToJson(const ErrorResponse& value);

[[nodiscard]] PairRequest PairRequestFromJson(const nlohmann::json& value);
[[nodiscard]] PairResponse PairResponseFromJson(const nlohmann::json& value);
[[nodiscard]] ServerStatusResponse ServerStatusResponseFromJson(const nlohmann::json& value);
[[nodiscard]] ClipboardSync ClipboardSyncFromJson(const nlohmann::json& value);
[[nodiscard]] ClipboardAck ClipboardAckFromJson(const nlohmann::json& value);
[[nodiscard]] PingPong PingPongFromJson(const nlohmann::json& value);
[[nodiscard]] BlobUploadResponse BlobUploadResponseFromJson(const nlohmann::json& value);
[[nodiscard]] FileUploadResponse FileUploadResponseFromJson(const nlohmann::json& value);
[[nodiscard]] ErrorDetail ErrorDetailFromJson(const nlohmann::json& value);
[[nodiscard]] ErrorResponse ErrorResponseFromJson(const nlohmann::json& value);

}  // namespace sundeck::sync
