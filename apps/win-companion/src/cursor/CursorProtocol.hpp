#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace sundeck::cursor {

inline constexpr std::uint16_t kMaxCursorBitmapDim = 128;
inline constexpr std::size_t kMaxCursorDecompressedBytes = 65536;  // 128 * 128 * 4
inline constexpr std::size_t kMaxCursorDeflateBase64Chars = 90000;
inline constexpr std::size_t kMaxCursorWsFrameBytes = 131072;      // 128 KiB
inline constexpr std::size_t kMaxKnownHashes = 64;
inline constexpr int kDefaultLeaseTtlMs = 5000;
inline constexpr int kLeaseRenewIntervalMs = 1500;

enum class PixelFormat {
    Rgba8Premul,
    Bgra8Premul
};

enum class ShapeMode {
    MacBitmap,
    HostReset,
    UnknownVisibility
};

enum class HostCursorVisibility {
    Visible,
    AppHidden,
    Unknown
};

enum class RevokeReason {
    HostReclaim,
    LicenseExpired,
    Revoked,
    SessionEnded,
    PhysicalInput,
    LeaseTimeout,
    ClientReleased,
    ClientDisconnected,
    FeatureDisabled,
    NotOwner,
    Replaced,
    SystemError
};

struct ShapeUpdate {
    std::int64_t seq = 0;
    std::string lease_id;
    std::int64_t lease_epoch = 0;
    ShapeMode mode = ShapeMode::UnknownVisibility;
    HostCursorVisibility host_cursor_visibility = HostCursorVisibility::Unknown;
    std::optional<std::string> hash_sha256;
    std::optional<int> width;
    std::optional<int> height;
    std::optional<double> hotspot_x;
    std::optional<double> hotspot_y;
    std::optional<double> mac_backing_scale;
    std::optional<PixelFormat> pixel_format;
    std::optional<bool> alpha_premultiplied;
    std::optional<std::string> bitmap_deflate_base64;
};

struct PrepareAck {
    std::int64_t req_seq = 0;
    std::string lease_id;
    std::int64_t lease_epoch = 0;
    std::int64_t session_epoch = 0;
    int ttl_ms = kDefaultLeaseTtlMs;
    bool dock_edge_warning = false;
    std::optional<ShapeUpdate> initial_shape;
};

struct Activated {
    std::string lease_id;
    std::int64_t lease_epoch = 0;
    int ttl_ms = kDefaultLeaseTtlMs;
};

struct RenewAck {
    std::int64_t req_seq = 0;
    std::string lease_id;
    std::int64_t lease_epoch = 0;
    int ttl_ms = kDefaultLeaseTtlMs;
};

struct LeaseRevoked {
    std::string lease_id;
    std::int64_t lease_epoch = 0;
    RevokeReason reason = RevokeReason::SystemError;
    std::optional<std::string> message;
};

using InboundMessage = std::variant<PrepareAck, Activated, RenewAck, LeaseRevoked, ShapeUpdate>;

[[nodiscard]] std::string RevokeReasonToString(RevokeReason reason);
[[nodiscard]] std::optional<RevokeReason> RevokeReasonFromString(std::string_view value);
[[nodiscard]] bool IsLowercaseSha256(std::string_view value);
[[nodiscard]] bool IsValidUuidString(std::string_view value);

[[nodiscard]] std::string EncodePrepare(
    std::int64_t reqSeq,
    const std::string& sessionId,
    int winDpi,
    int cursorBaseSize,
    int maxBitmapDim = kMaxCursorBitmapDim);

[[nodiscard]] std::string EncodeReady(
    std::int64_t reqSeq,
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::optional<std::string>& initialHashSha256 = std::nullopt);

[[nodiscard]] std::string EncodeRenew(
    std::int64_t reqSeq,
    const std::string& leaseId,
    std::int64_t leaseEpoch);

[[nodiscard]] std::string EncodeRelease(
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    RevokeReason reason);

[[nodiscard]] std::string EncodeShapeAck(
    std::int64_t seq,
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::string& hashSha256);

[[nodiscard]] std::string EncodeBitmapRequest(
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::string& hashSha256);

[[nodiscard]] std::string EncodeResync(
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::vector<std::string>& knownHashes);

[[nodiscard]] std::optional<InboundMessage> ParseInboundMessage(std::string_view rawJson, std::string* errorOut = nullptr);

[[nodiscard]] std::optional<std::vector<std::uint8_t>> DecodeBase64Strict(std::string_view encoded, std::size_t maxOutputBytes);

}  // namespace sundeck::cursor
