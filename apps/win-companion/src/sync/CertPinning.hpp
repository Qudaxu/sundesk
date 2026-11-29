#pragma once

#include <optional>
#include <string>
#include <string_view>

namespace sundeck::sync {

inline constexpr std::string_view kFingerprintMismatchError =
    "AUTH_TLS_FINGERPRINT_MISMATCH";

enum class CertificateTrustMode {
    kExpectedFingerprint,
    kTrustOnFirstUse,
    kPinned,
};

class CertPinning {
public:
    static CertPinning Expected(std::string fingerprint);
    static CertPinning TrustOnFirstUse();
    static CertPinning Pinned(std::string fingerprint);

    [[nodiscard]] bool VerifyPeer(std::string_view actualFingerprint);
    [[nodiscard]] const std::optional<std::string>& pinnedFingerprint() const noexcept;
    [[nodiscard]] CertificateTrustMode mode() const noexcept;

private:
    CertPinning(CertificateTrustMode mode, std::optional<std::string> fingerprint);

    CertificateTrustMode mode_;
    std::optional<std::string> pinnedFingerprint_;
};

}  // namespace sundeck::sync
