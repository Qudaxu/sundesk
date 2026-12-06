#pragma once

#include <array>
#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <string_view>

namespace sundeck::license {

enum class LicenseValidationStatus {
    Unlicensed,
    Valid,
    Expired,
    InvalidSignature,
    Malformed
};

struct LicensePayload {
    std::string license_id;
    std::string tier;  // "free" | "pro"
    std::int64_t issued_at = 0;
    std::optional<std::int64_t> expires_at;
    int max_mac_hosts = 1;
    std::optional<int> max_controllers;
    std::optional<std::string> holder_hash;

    [[nodiscard]] bool IsPerpetual() const noexcept {
        return !expires_at.has_value();
    }
};

struct LicenseVerificationResult {
    LicenseValidationStatus status = LicenseValidationStatus::Unlicensed;
    std::optional<LicensePayload> payload;
    std::string message;

    [[nodiscard]] bool IsValidPro() const noexcept {
        return status == LicenseValidationStatus::Valid && payload.has_value() && payload->tier == "pro";
    }

    [[nodiscard]] std::string EffectiveTier() const {
        if (status == LicenseValidationStatus::Valid && payload.has_value()) {
            return payload->tier;
        }
        return "free";
    }
};

struct LicenseEntitlements {
    std::string effective_tier = "free";
    bool strict_gate_enforced = false;
    bool dynamic_hidpi = true;
    bool uu_office_keymap = true;
    bool clipboard_image = true;
    bool file_upload = true;
    bool file_download = true;
    std::optional<int> max_controllers;

    [[nodiscard]] static LicenseEntitlements Compute(
        const LicenseVerificationResult& verification,
        bool strictGateEnforced);
};

class LicenseVerifier {
public:
    using Clock = std::function<std::int64_t()>;

    static constexpr std::string_view kPrefix = "SUNDECK1";
    // Replaceable 32-byte production Ed25519 public key (private key is NEVER stored in repo).
    // May also be overridden at build time via -DSUNDECK_LICENSE_PUBKEY_HEX="\"<64-hex>\"".
#ifdef SUNDECK_LICENSE_PUBKEY_HEX
    static constexpr std::string_view kDefaultPublicKeyHex = SUNDECK_LICENSE_PUBKEY_HEX;
#else
    static constexpr std::string_view kDefaultPublicKeyHex =
        "8237eb4fe6a19199566fe8767f6893cd9b86fe843b5a76c94c90074bac641773";
#endif

    explicit LicenseVerifier(
        std::array<unsigned char, 32> publicKey = DefaultPublicKey(),
        Clock clock = DefaultClock);

    [[nodiscard]] LicenseVerificationResult Verify(std::string_view rawKey) const;

    [[nodiscard]] static std::array<unsigned char, 32> DefaultPublicKey();
    [[nodiscard]] static std::array<unsigned char, 32> PublicKeyFromHex(std::string_view hex);
    [[nodiscard]] static std::int64_t DefaultClock();
    [[nodiscard]] static std::string TrimWhitespace(std::string_view input);

private:
    std::array<unsigned char, 32> publicKey_;
    Clock clock_;
};

[[nodiscard]] bool IsStrictLicenseEnforcementEnabled();

}  // namespace sundeck::license
