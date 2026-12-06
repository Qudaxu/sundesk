#include "license/LicenseVerifier.hpp"

#include <chrono>
#include <cstdlib>
#include <limits>
#include <mutex>
#include <set>
#include <stdexcept>
#include <vector>

#include <nlohmann/json.hpp>
#include <sodium.h>

#include "sync/Sha256.hpp"

namespace sundeck::license {
namespace {

void EnsureSodiumInitialized() {
    static std::once_flag once;
    static int initResult = -1;
    std::call_once(once, [] { initResult = sodium_init(); });
    if (initResult < 0) {
        throw std::runtime_error("libsodium initialization failed");
    }
}

bool IsBase64UrlChar(char ch) noexcept {
    return (ch >= 'A' && ch <= 'Z') ||
           (ch >= 'a' && ch <= 'z') ||
           (ch >= '0' && ch <= '9') ||
           ch == '-' || ch == '_';
}

bool IsValidUuid(std::string_view value) noexcept {
    if (value.size() != 36) return false;
    for (std::size_t i = 0; i < value.size(); ++i) {
        const char c = value[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != '-') return false;
        } else {
            const bool isHex = (c >= '0' && c <= '9') ||
                               (c >= 'a' && c <= 'f') ||
                               (c >= 'A' && c <= 'F');
            if (!isHex) return false;
        }
    }
    return true;
}

std::optional<std::int64_t> ExtractStrictInt64(const nlohmann::json& value, std::int64_t minValue) {
    if (value.is_boolean() || value.is_number_float()) {
        return std::nullopt;
    }
    if (value.is_number_unsigned()) {
        const auto u = value.get<std::uint64_t>();
        if (u > static_cast<std::uint64_t>((std::numeric_limits<std::int64_t>::max)())) {
            return std::nullopt;
        }
        const auto s = static_cast<std::int64_t>(u);
        return s >= minValue ? std::optional<std::int64_t>(s) : std::nullopt;
    }
    if (value.is_number_integer()) {
        const auto s = value.get<std::int64_t>();
        return s >= minValue ? std::optional<std::int64_t>(s) : std::nullopt;
    }
    return std::nullopt;
}

bool DecodeBase64UrlNoPadding(
    std::string_view encoded,
    unsigned char* output,
    std::size_t maxOutputLen,
    std::size_t& actualLen) {
    if (encoded.empty() || (encoded.size() % 4 == 1)) {
        return false;
    }
    for (char c : encoded) {
        if (!IsBase64UrlChar(c)) {
            return false;
        }
    }
    const char* endPtr = nullptr;
    actualLen = 0;
    const int rc = sodium_base642bin(
        output,
        maxOutputLen,
        encoded.data(),
        encoded.size(),
        nullptr,
        &actualLen,
        &endPtr,
        sodium_base64_VARIANT_URLSAFE_NO_PADDING);
    return rc == 0 && endPtr == (encoded.data() + encoded.size());
}

}  // namespace

LicenseEntitlements LicenseEntitlements::Compute(
    const LicenseVerificationResult& verification,
    bool strictGateEnforced) {
    LicenseEntitlements result;
    result.effective_tier = verification.EffectiveTier();
    result.strict_gate_enforced = strictGateEnforced;

    const bool unlocked = (result.effective_tier == "pro") || !strictGateEnforced;
    result.dynamic_hidpi = unlocked;
    result.uu_office_keymap = unlocked;
    result.clipboard_image = unlocked;
    result.file_upload = unlocked;
    result.file_download = unlocked;
    if (result.effective_tier == "pro" && verification.payload.has_value()) {
        result.max_controllers = verification.payload->max_controllers;
    } else {
        result.max_controllers = strictGateEnforced ? std::optional<int>(1) : std::nullopt;
    }
    return result;
}

TrialStatus EvaluateTrialState(
    std::int64_t firstLaunchEpoch,
    std::int64_t nowEpoch,
    const LicenseVerificationResult& verification) noexcept {
    if (verification.IsValidPro()) {
        return {TrialAccessState::Licensed, 0, firstLaunchEpoch};
    }

    constexpr std::int64_t kSecondsPerDay = 86400;
    constexpr int kTrialDays = 7;
    constexpr int kReminderStartDay = 5;

    const std::int64_t elapsed = nowEpoch > firstLaunchEpoch ? (nowEpoch - firstLaunchEpoch) : 0;
    if (elapsed >= static_cast<std::int64_t>(kTrialDays) * kSecondsPerDay) {
        return {TrialAccessState::TrialExpired, 0, firstLaunchEpoch};
    }

    const int elapsedDays = static_cast<int>(elapsed / kSecondsPerDay);
    const int remaining = (kTrialDays - elapsedDays) > 1 ? (kTrialDays - elapsedDays) : 1;
    const auto state = elapsedDays < (kReminderStartDay - 1)
        ? TrialAccessState::TrialActive
        : TrialAccessState::TrialReminder;
    return {state, remaining, firstLaunchEpoch};
}

LicenseEntitlements LicenseEntitlements::ComputeForTrial(
    const LicenseVerificationResult& verification,
    const TrialStatus& trial) {
    if (verification.IsValidPro() || trial.state == TrialAccessState::Licensed) {
        return Compute(verification, false);
    }
    return Compute(verification, trial.IsExpired());
}

LicenseVerifier::LicenseVerifier(std::array<unsigned char, 32> publicKey, Clock clock)
    : publicKey_(publicKey), clock_(std::move(clock)) {
    EnsureSodiumInitialized();
}

std::array<unsigned char, 32> LicenseVerifier::DefaultPublicKey() {
    return PublicKeyFromHex(kDefaultPublicKeyHex);
}

std::array<unsigned char, 32> LicenseVerifier::PublicKeyFromHex(std::string_view hex) {
    EnsureSodiumInitialized();
    std::array<unsigned char, 32> key{};
    std::size_t binLen = 0;
    const char* endPtr = nullptr;
    if (hex.size() != 64 ||
        sodium_hex2bin(key.data(), key.size(), hex.data(), hex.size(), nullptr, &binLen, &endPtr) != 0 ||
        binLen != key.size() || endPtr != (hex.data() + hex.size())) {
        throw std::invalid_argument("invalid 32-byte Ed25519 hex public key");
    }
    return key;
}

std::int64_t LicenseVerifier::DefaultClock() {
    return std::chrono::duration_cast<std::chrono::seconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

std::string LicenseVerifier::TrimWhitespace(std::string_view input) {
    std::size_t start = 0;
    while (start < input.size() &&
           (input[start] == ' ' || input[start] == '\t' ||
            input[start] == '\r' || input[start] == '\n')) {
        ++start;
    }
    std::size_t end = input.size();
    while (end > start &&
           (input[end - 1] == ' ' || input[end - 1] == '\t' ||
            input[end - 1] == '\r' || input[end - 1] == '\n')) {
        --end;
    }
    return std::string(input.substr(start, end - start));
}

LicenseVerificationResult LicenseVerifier::Verify(std::string_view rawKey) const {
    const auto firstDot = rawKey.find('.');
    if (firstDot == std::string_view::npos) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "License key must contain 3 dot-separated segments."};
    }
    const auto secondDot = rawKey.find('.', firstDot + 1);
    if (secondDot == std::string_view::npos ||
        rawKey.find('.', secondDot + 1) != std::string_view::npos) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "License key must contain exactly 3 dot-separated segments."};
    }

    const auto prefix = rawKey.substr(0, firstDot);
    const auto payloadB64 = rawKey.substr(firstDot + 1, secondDot - firstDot - 1);
    const auto sigB64 = rawKey.substr(secondDot + 1);

    if (prefix != kPrefix) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Unsupported license key prefix."};
    }
    if (payloadB64.empty()) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Empty license payload segment."};
    }
    if (sigB64.size() != 86) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Signature segment must be 86 unpadded Base64URL characters."};
    }

    std::array<unsigned char, crypto_sign_BYTES> sig{};
    std::size_t sigLen = 0;
    if (!DecodeBase64UrlNoPadding(sigB64, sig.data(), sig.size(), sigLen) ||
        sigLen != crypto_sign_BYTES) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Invalid Base64URL encoding in signature segment."};
    }

    std::vector<unsigned char> payloadBytes((payloadB64.size() * 3) / 4 + 4);
    std::size_t payloadLen = 0;
    if (!DecodeBase64UrlNoPadding(payloadB64, payloadBytes.data(), payloadBytes.size(), payloadLen) ||
        payloadLen == 0) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Invalid Base64URL encoding in payload segment."};
    }
    payloadBytes.resize(payloadLen);

    std::string signedMessage;
    signedMessage.reserve(kPrefix.size() + 1 + payloadB64.size());
    signedMessage.append(kPrefix);
    signedMessage.push_back('.');
    signedMessage.append(payloadB64);

    if (crypto_sign_verify_detached(
            sig.data(),
            reinterpret_cast<const unsigned char*>(signedMessage.data()),
            static_cast<unsigned long long>(signedMessage.size()),
            publicKey_.data()) != 0) {
        return {LicenseValidationStatus::InvalidSignature, std::nullopt,
                "Ed25519 signature verification failed."};
    }

    const std::string payloadJsonText(
        reinterpret_cast<const char*>(payloadBytes.data()), payloadBytes.size());
    const nlohmann::json json = nlohmann::json::parse(payloadJsonText, nullptr, false);
    if (json.is_discarded() || !json.is_object()) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "License payload is not a JSON object."};
    }

    static const std::set<std::string> kRequiredKeys = {
        "license_id", "tier", "issued_at", "expires_at", "max_mac_hosts", "max_controllers"
    };
    static const std::set<std::string> kAllowedKeys = {
        "license_id", "tier", "issued_at", "expires_at", "max_mac_hosts", "max_controllers", "holder_hash"
    };

    for (const auto& req : kRequiredKeys) {
        if (!json.contains(req)) {
            return {LicenseValidationStatus::Malformed, std::nullopt,
                    "Missing required license payload field: " + req};
        }
    }
    for (auto it = json.begin(); it != json.end(); ++it) {
        if (kAllowedKeys.find(it.key()) == kAllowedKeys.end()) {
            return {LicenseValidationStatus::Malformed, std::nullopt,
                    "Unexpected license payload field: " + it.key()};
        }
    }

    LicensePayload parsed;
    if (!json.at("license_id").is_string() ||
        !IsValidUuid(json.at("license_id").get_ref<const std::string&>())) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Field 'license_id' must be a valid UUID."};
    }
    parsed.license_id = json.at("license_id").get<std::string>();

    if (!json.at("tier").is_string()) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Field 'tier' must be a string."};
    }
    parsed.tier = json.at("tier").get<std::string>();
    if (parsed.tier != "free" && parsed.tier != "pro") {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Field 'tier' must be 'free' or 'pro'."};
    }

    const auto issuedAt = ExtractStrictInt64(json.at("issued_at"), 0);
    if (!issuedAt.has_value()) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Field 'issued_at' must be a non-negative integer."};
    }
    parsed.issued_at = *issuedAt;

    const auto& expJson = json.at("expires_at");
    if (expJson.is_null()) {
        parsed.expires_at = std::nullopt;
    } else {
        const auto expVal = ExtractStrictInt64(expJson, 0);
        if (!expVal.has_value()) {
            return {LicenseValidationStatus::Malformed, std::nullopt,
                    "Field 'expires_at' must be null or a non-negative integer."};
        }
        parsed.expires_at = *expVal;
    }

    const auto maxMacHosts = ExtractStrictInt64(json.at("max_mac_hosts"), 1);
    if (!maxMacHosts.has_value() || *maxMacHosts > (std::numeric_limits<int>::max)()) {
        return {LicenseValidationStatus::Malformed, std::nullopt,
                "Field 'max_mac_hosts' must be an integer >= 1."};
    }
    parsed.max_mac_hosts = static_cast<int>(*maxMacHosts);

    const auto& maxCtrlJson = json.at("max_controllers");
    if (maxCtrlJson.is_null()) {
        parsed.max_controllers = std::nullopt;
    } else {
        const auto maxCtrlVal = ExtractStrictInt64(maxCtrlJson, 1);
        if (!maxCtrlVal.has_value() || *maxCtrlVal > (std::numeric_limits<int>::max)()) {
            return {LicenseValidationStatus::Malformed, std::nullopt,
                    "Field 'max_controllers' must be null or an integer >= 1."};
        }
        parsed.max_controllers = static_cast<int>(*maxCtrlVal);
    }

    if (json.contains("holder_hash")) {
        const auto& holderJson = json.at("holder_hash");
        if (!holderJson.is_string() ||
            !sundeck::sync::Sha256::IsLowerHexDigest(holderJson.get_ref<const std::string&>())) {
            return {LicenseValidationStatus::Malformed, std::nullopt,
                    "Field 'holder_hash' must be a 64-character lowercase hex SHA-256 string."};
        }
        parsed.holder_hash = holderJson.get<std::string>();
    }

    if (parsed.expires_at.has_value() && clock_() >= *parsed.expires_at) {
        return {LicenseValidationStatus::Expired, parsed,
                "Offline license has expired; downgraded to Free."};
    }

    return {LicenseValidationStatus::Valid, parsed, "Offline license verified."};
}

bool IsStrictLicenseEnforcementEnabled() {
#ifdef _WIN32
    char* rawValue = nullptr;
    std::size_t len = 0;
    if (_dupenv_s(&rawValue, &len, "SUNDECK_ENFORCE_LICENSE") != 0 || rawValue == nullptr) {
        return false;
    }
    const std::string value(rawValue);
    std::free(rawValue);
    return value == "1";
#else
    const char* rawValue = std::getenv("SUNDECK_ENFORCE_LICENSE");
    return rawValue != nullptr && std::string_view(rawValue) == "1";
#endif
}

}  // namespace sundeck::license
