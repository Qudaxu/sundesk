#include "cursor/CursorProtocol.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <set>

#include <nlohmann/json.hpp>

namespace sundeck::cursor {
namespace {

bool IsAllowedKeys(const nlohmann::json& obj, const std::set<std::string>& allowed) {
    if (!obj.is_object()) return false;
    for (auto it = obj.begin(); it != obj.end(); ++it) {
        if (allowed.find(it.key()) == allowed.end()) return false;
    }
    return true;
}

bool GetPositiveInt64(const nlohmann::json& obj, const char* key, std::int64_t& out) {
    if (!obj.contains(key)) return false;
    const auto& v = obj.at(key);
    if (!v.is_number_integer() && !v.is_number_unsigned()) return false;
    if (v.is_boolean()) return false;
    const auto val = v.get<std::int64_t>();
    if (val < 1) return false;
    out = val;
    return true;
}

bool GetNonNegativeInt64(const nlohmann::json& obj, const char* key, std::int64_t& out) {
    if (!obj.contains(key)) return false;
    const auto& v = obj.at(key);
    if (!v.is_number_integer() && !v.is_number_unsigned()) return false;
    if (v.is_boolean()) return false;
    const auto val = v.get<std::int64_t>();
    if (val < 0) return false;
    out = val;
    return true;
}

std::optional<ShapeUpdate> ParseShapeUpdateObject(const nlohmann::json& obj, std::string* err) {
    static const std::set<std::string> kAllowed = {
        "type", "seq", "lease_id", "lease_epoch", "mode", "host_cursor_visibility",
        "hash_sha256", "width", "height", "hotspot_x", "hotspot_y",
        "mac_backing_scale", "pixel_format", "alpha_premultiplied", "bitmap_deflate_base64"
    };
    if (!IsAllowedKeys(obj, kAllowed)) {
        if (err) *err = "unexpected field in cursor_shape_update";
        return std::nullopt;
    }
    ShapeUpdate u;
    if (!GetPositiveInt64(obj, "seq", u.seq) ||
        !obj.contains("lease_id") || !obj.at("lease_id").is_string() ||
        !IsValidUuidString(obj.at("lease_id").get<std::string>()) ||
        !GetPositiveInt64(obj, "lease_epoch", u.lease_epoch) ||
        !obj.contains("mode") || !obj.at("mode").is_string() ||
        !obj.contains("host_cursor_visibility") || !obj.at("host_cursor_visibility").is_string()) {
        if (err) *err = "invalid required fields in cursor_shape_update";
        return std::nullopt;
    }
    u.lease_id = obj.at("lease_id").get<std::string>();

    const auto modeStr = obj.at("mode").get<std::string>();
    if (modeStr == "mac_bitmap") u.mode = ShapeMode::MacBitmap;
    else if (modeStr == "host_reset") u.mode = ShapeMode::HostReset;
    else if (modeStr == "unknown_visibility") u.mode = ShapeMode::UnknownVisibility;
    else {
        if (err) *err = "invalid cursor shape mode";
        return std::nullopt;
    }

    const auto visStr = obj.at("host_cursor_visibility").get<std::string>();
    if (visStr == "visible") u.host_cursor_visibility = HostCursorVisibility::Visible;
    else if (visStr == "app_hidden") u.host_cursor_visibility = HostCursorVisibility::AppHidden;
    else if (visStr == "unknown") u.host_cursor_visibility = HostCursorVisibility::Unknown;
    else {
        if (err) *err = "invalid host_cursor_visibility";
        return std::nullopt;
    }

    if (obj.contains("hash_sha256")) {
        if (!obj.at("hash_sha256").is_string()) return std::nullopt;
        const auto h = obj.at("hash_sha256").get<std::string>();
        if (!IsLowercaseSha256(h)) return std::nullopt;
        u.hash_sha256 = h;
    }
    if (obj.contains("width")) {
        if (!obj.at("width").is_number_integer() || obj.at("width").is_boolean()) return std::nullopt;
        const int w = obj.at("width").get<int>();
        if (w < 1 || w > kMaxCursorBitmapDim) return std::nullopt;
        u.width = w;
    }
    if (obj.contains("height")) {
        if (!obj.at("height").is_number_integer() || obj.at("height").is_boolean()) return std::nullopt;
        const int h = obj.at("height").get<int>();
        if (h < 1 || h > kMaxCursorBitmapDim) return std::nullopt;
        u.height = h;
    }
    if (obj.contains("hotspot_x")) {
        if (!obj.at("hotspot_x").is_number() || obj.at("hotspot_x").is_boolean()) return std::nullopt;
        const double hx = obj.at("hotspot_x").get<double>();
        if (hx < 0.0 || hx > kMaxCursorBitmapDim) return std::nullopt;
        u.hotspot_x = hx;
    }
    if (obj.contains("hotspot_y")) {
        if (!obj.at("hotspot_y").is_number() || obj.at("hotspot_y").is_boolean()) return std::nullopt;
        const double hy = obj.at("hotspot_y").get<double>();
        if (hy < 0.0 || hy > kMaxCursorBitmapDim) return std::nullopt;
        u.hotspot_y = hy;
    }
    if (obj.contains("mac_backing_scale")) {
        if (!obj.at("mac_backing_scale").is_number() || obj.at("mac_backing_scale").is_boolean()) return std::nullopt;
        const double s = obj.at("mac_backing_scale").get<double>();
        if (s < 0.5 || s > 4.0) return std::nullopt;
        u.mac_backing_scale = s;
    }
    if (obj.contains("pixel_format")) {
        if (!obj.at("pixel_format").is_string()) return std::nullopt;
        const auto pf = obj.at("pixel_format").get<std::string>();
        if (pf == "rgba8_premul") u.pixel_format = PixelFormat::Rgba8Premul;
        else if (pf == "bgra8_premul") u.pixel_format = PixelFormat::Bgra8Premul;
        else return std::nullopt;
    }
    if (obj.contains("alpha_premultiplied")) {
        if (!obj.at("alpha_premultiplied").is_boolean()) return std::nullopt;
        u.alpha_premultiplied = obj.at("alpha_premultiplied").get<bool>();
    }
    if (obj.contains("bitmap_deflate_base64")) {
        if (!obj.at("bitmap_deflate_base64").is_string()) return std::nullopt;
        const auto b64 = obj.at("bitmap_deflate_base64").get<std::string>();
        if (b64.empty() || b64.size() > kMaxCursorDeflateBase64Chars) return std::nullopt;
        u.bitmap_deflate_base64 = b64;
    }

    if (u.mode == ShapeMode::MacBitmap) {
        if (!u.hash_sha256 || !u.width || !u.height || !u.hotspot_x || !u.hotspot_y ||
            !u.mac_backing_scale || !u.pixel_format || !u.alpha_premultiplied) {
            if (err) *err = "mac_bitmap missing required metadata";
            return std::nullopt;
        }
        const std::size_t pixelBytes = static_cast<std::size_t>(*u.width) * static_cast<std::size_t>(*u.height) * 4;
        if (pixelBytes == 0 || pixelBytes > kMaxCursorDecompressedBytes) {
            if (err) *err = "bitmap byte size out of bounds";
            return std::nullopt;
        }
    }
    return u;
}

}  // namespace

std::string RevokeReasonToString(RevokeReason reason) {
    switch (reason) {
        case RevokeReason::HostReclaim: return "host_reclaim";
        case RevokeReason::LicenseExpired: return "license_expired";
        case RevokeReason::Revoked: return "revoked";
        case RevokeReason::SessionEnded: return "session_ended";
        case RevokeReason::PhysicalInput: return "physical_input";
        case RevokeReason::LeaseTimeout: return "lease_timeout";
        case RevokeReason::ClientReleased: return "client_released";
        case RevokeReason::ClientDisconnected: return "client_disconnected";
        case RevokeReason::FeatureDisabled: return "feature_disabled";
        case RevokeReason::NotOwner: return "not_owner";
        case RevokeReason::Replaced: return "replaced";
        case RevokeReason::SystemError: return "system_error";
    }
    return "system_error";
}

std::optional<RevokeReason> RevokeReasonFromString(std::string_view value) {
    if (value == "host_reclaim") return RevokeReason::HostReclaim;
    if (value == "license_expired") return RevokeReason::LicenseExpired;
    if (value == "revoked") return RevokeReason::Revoked;
    if (value == "session_ended") return RevokeReason::SessionEnded;
    if (value == "physical_input") return RevokeReason::PhysicalInput;
    if (value == "lease_timeout") return RevokeReason::LeaseTimeout;
    if (value == "client_released") return RevokeReason::ClientReleased;
    if (value == "client_disconnected") return RevokeReason::ClientDisconnected;
    if (value == "feature_disabled") return RevokeReason::FeatureDisabled;
    if (value == "not_owner") return RevokeReason::NotOwner;
    if (value == "replaced") return RevokeReason::Replaced;
    if (value == "system_error") return RevokeReason::SystemError;
    return std::nullopt;
}

bool IsLowercaseSha256(std::string_view value) {
    if (value.size() != 64) return false;
    return std::all_of(value.begin(), value.end(), [](unsigned char c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
    });
}

bool IsValidUuidString(std::string_view value) {
    if (value.size() != 36) return false;
    for (std::size_t i = 0; i < value.size(); ++i) {
        const unsigned char c = static_cast<unsigned char>(value[i]);
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != '-') return false;
        } else {
            if (!std::isxdigit(c)) return false;
        }
    }
    return true;
}

std::string EncodePrepare(
    std::int64_t reqSeq,
    const std::string& sessionId,
    int winDpi,
    int cursorBaseSize,
    int maxBitmapDim) {
    nlohmann::json j = {
        {"type", "cursor_prepare"},
        {"req_seq", reqSeq},
        {"session_id", sessionId},
        {"win_dpi", std::clamp(winDpi, 48, 576)},
        {"cursor_base_size", std::clamp(cursorBaseSize, 16, 256)},
        {"max_bitmap_dim", std::clamp(maxBitmapDim, 16, static_cast<int>(kMaxCursorBitmapDim))}
    };
    return j.dump();
}

std::string EncodeReady(
    std::int64_t reqSeq,
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::string& initialHashSha256) {
    return nlohmann::json{
        {"type", "cursor_ready"},
        {"req_seq", reqSeq},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch},
        {"initial_hash_sha256", initialHashSha256}
    }.dump();
}

std::string EncodeRenew(std::int64_t reqSeq, const std::string& leaseId, std::int64_t leaseEpoch) {
    return nlohmann::json{
        {"type", "cursor_lease_renew"},
        {"req_seq", reqSeq},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch}
    }.dump();
}

std::string EncodeRelease(const std::string& leaseId, std::int64_t leaseEpoch, RevokeReason reason) {
    return nlohmann::json{
        {"type", "cursor_lease_release"},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch},
        {"reason", RevokeReasonToString(reason)}
    }.dump();
}

std::string EncodeShapeAck(
    std::int64_t seq,
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::string& hashSha256) {
    return nlohmann::json{
        {"type", "cursor_shape_ack"},
        {"seq", seq},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch},
        {"hash_sha256", hashSha256}
    }.dump();
}

std::string EncodeBitmapRequest(
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::string& hashSha256) {
    return nlohmann::json{
        {"type", "cursor_bitmap_request"},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch},
        {"hash_sha256", hashSha256}
    }.dump();
}

std::string EncodeResync(
    const std::string& leaseId,
    std::int64_t leaseEpoch,
    const std::vector<std::string>& knownHashes) {
    nlohmann::json arr = nlohmann::json::array();
    for (const auto& h : knownHashes) {
        if (arr.size() >= kMaxKnownHashes) break;
        if (IsLowercaseSha256(h)) arr.push_back(h);
    }
    return nlohmann::json{
        {"type", "cursor_resync"},
        {"lease_id", leaseId},
        {"lease_epoch", leaseEpoch},
        {"known_hashes", std::move(arr)}
    }.dump();
}

std::optional<InboundMessage> ParseInboundMessage(std::string_view rawJson, std::string* errorOut) {
    if (rawJson.empty() || rawJson.size() > kMaxCursorWsFrameBytes) {
        if (errorOut) *errorOut = "cursor message exceeds 128 KiB limit";
        return std::nullopt;
    }
    const auto obj = nlohmann::json::parse(rawJson, nullptr, false);
    if (obj.is_discarded() || !obj.is_object() || !obj.contains("type") || !obj.at("type").is_string()) {
        if (errorOut) *errorOut = "malformed cursor JSON message";
        return std::nullopt;
    }
    const auto type = obj.at("type").get<std::string>();

    if (type == "cursor_prepare_ack") {
        static const std::set<std::string> kAllowed = {
            "type", "req_seq", "lease_id", "lease_epoch", "session_epoch", "ttl_ms", "dock_edge_warning", "initial_shape"
        };
        if (!IsAllowedKeys(obj, kAllowed)) return std::nullopt;
        PrepareAck ack;
        if (!GetPositiveInt64(obj, "req_seq", ack.req_seq) ||
            !obj.contains("lease_id") || !obj.at("lease_id").is_string() ||
            !IsValidUuidString(obj.at("lease_id").get<std::string>()) ||
            !GetPositiveInt64(obj, "lease_epoch", ack.lease_epoch) ||
            !GetNonNegativeInt64(obj, "session_epoch", ack.session_epoch) ||
            !obj.contains("ttl_ms") || !obj.at("ttl_ms").is_number_integer() ||
            !obj.contains("dock_edge_warning") || !obj.at("dock_edge_warning").is_boolean()) {
            if (errorOut) *errorOut = "invalid cursor_prepare_ack fields";
            return std::nullopt;
        }
        ack.lease_id = obj.at("lease_id").get<std::string>();
        ack.ttl_ms = obj.at("ttl_ms").get<int>();
        if (ack.ttl_ms < 1000 || ack.ttl_ms > 15000) return std::nullopt;
        ack.dock_edge_warning = obj.at("dock_edge_warning").get<bool>();
        if (!obj.contains("initial_shape") || obj.at("initial_shape").is_null()) {
            if (errorOut) *errorOut = "cursor_prepare_ack missing required initial_shape";
            return std::nullopt;
        }
        auto shape = ParseShapeUpdateObject(obj.at("initial_shape"), errorOut);
        if (!shape) return std::nullopt;
        ack.initial_shape = std::move(*shape);
        return ack;
    }

    if (type == "cursor_activated") {
        static const std::set<std::string> kAllowed = {"type", "lease_id", "lease_epoch", "ttl_ms"};
        if (!IsAllowedKeys(obj, kAllowed)) return std::nullopt;
        Activated act;
        if (!obj.contains("lease_id") || !obj.at("lease_id").is_string() ||
            !IsValidUuidString(obj.at("lease_id").get<std::string>()) ||
            !GetPositiveInt64(obj, "lease_epoch", act.lease_epoch) ||
            !obj.contains("ttl_ms") || !obj.at("ttl_ms").is_number_integer()) {
            return std::nullopt;
        }
        act.lease_id = obj.at("lease_id").get<std::string>();
        act.ttl_ms = obj.at("ttl_ms").get<int>();
        if (act.ttl_ms < 1000 || act.ttl_ms > 15000) return std::nullopt;
        return act;
    }

    if (type == "cursor_lease_renew_ack") {
        static const std::set<std::string> kAllowed = {"type", "req_seq", "lease_id", "lease_epoch", "ttl_ms"};
        if (!IsAllowedKeys(obj, kAllowed)) return std::nullopt;
        RenewAck ack;
        if (!GetPositiveInt64(obj, "req_seq", ack.req_seq) ||
            !obj.contains("lease_id") || !obj.at("lease_id").is_string() ||
            !IsValidUuidString(obj.at("lease_id").get<std::string>()) ||
            !GetPositiveInt64(obj, "lease_epoch", ack.lease_epoch) ||
            !obj.contains("ttl_ms") || !obj.at("ttl_ms").is_number_integer()) {
            return std::nullopt;
        }
        ack.lease_id = obj.at("lease_id").get<std::string>();
        ack.ttl_ms = obj.at("ttl_ms").get<int>();
        if (ack.ttl_ms < 1000 || ack.ttl_ms > 15000) return std::nullopt;
        return ack;
    }

    if (type == "cursor_lease_revoked") {
        static const std::set<std::string> kAllowed = {"type", "lease_id", "lease_epoch", "reason", "message"};
        if (!IsAllowedKeys(obj, kAllowed)) return std::nullopt;
        LeaseRevoked rev;
        if (!obj.contains("lease_id") || !obj.at("lease_id").is_string() ||
            !IsValidUuidString(obj.at("lease_id").get<std::string>()) ||
            !GetPositiveInt64(obj, "lease_epoch", rev.lease_epoch) ||
            !obj.contains("reason") || !obj.at("reason").is_string()) {
            return std::nullopt;
        }
        const auto reason = RevokeReasonFromString(obj.at("reason").get<std::string>());
        if (!reason) return std::nullopt;
        rev.lease_id = obj.at("lease_id").get<std::string>();
        rev.reason = *reason;
        if (obj.contains("message") && obj.at("message").is_string()) {
            rev.message = obj.at("message").get<std::string>();
        }
        return rev;
    }

    if (type == "cursor_shape_update") {
        auto shape = ParseShapeUpdateObject(obj, errorOut);
        if (!shape) return std::nullopt;
        return std::move(*shape);
    }

    if (errorOut) *errorOut = "unsupported cursor message type";
    return std::nullopt;
}

std::optional<std::vector<std::uint8_t>> DecodeBase64Strict(std::string_view encoded, std::size_t maxOutputBytes) {
    if (encoded.empty() || (encoded.size() % 4) != 0) return std::nullopt;
    static const std::array<int, 256> kTable = [] {
        std::array<int, 256> t{};
        t.fill(-1);
        for (int i = 'A'; i <= 'Z'; ++i) t[static_cast<std::size_t>(i)] = i - 'A';
        for (int i = 'a'; i <= 'z'; ++i) t[static_cast<std::size_t>(i)] = 26 + (i - 'a');
        for (int i = '0'; i <= '9'; ++i) t[static_cast<std::size_t>(i)] = 52 + (i - '0');
        t['+'] = 62;
        t['/'] = 63;
        return t;
    }();

    std::vector<std::uint8_t> out;
    out.reserve((encoded.size() / 4) * 3);
    for (std::size_t i = 0; i < encoded.size(); i += 4) {
        const unsigned char c0 = static_cast<unsigned char>(encoded[i]);
        const unsigned char c1 = static_cast<unsigned char>(encoded[i + 1]);
        const unsigned char c2 = static_cast<unsigned char>(encoded[i + 2]);
        const unsigned char c3 = static_cast<unsigned char>(encoded[i + 3]);
        const int v0 = kTable[c0];
        const int v1 = kTable[c1];
        if (v0 < 0 || v1 < 0) return std::nullopt;
        out.push_back(static_cast<std::uint8_t>((v0 << 2) | (v1 >> 4)));
        if (c2 != '=') {
            const int v2 = kTable[c2];
            if (v2 < 0) return std::nullopt;
            out.push_back(static_cast<std::uint8_t>(((v1 & 0x0F) << 4) | (v2 >> 2)));
            if (c3 != '=') {
                const int v3 = kTable[c3];
                if (v3 < 0) return std::nullopt;
                out.push_back(static_cast<std::uint8_t>(((v2 & 0x03) << 6) | v3));
            }
        } else if (c3 != '=') {
            return std::nullopt;
        }
        if (out.size() > maxOutputBytes) return std::nullopt;
    }
    return out;
}

}  // namespace sundeck::cursor
