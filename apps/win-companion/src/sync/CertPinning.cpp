#include "sync/CertPinning.hpp"

#include <stdexcept>

#include "sync/Sha256.hpp"

namespace sundeck::sync {

CertPinning::CertPinning(CertificateTrustMode mode, std::optional<std::string> fingerprint)
    : mode_(mode), pinnedFingerprint_(std::move(fingerprint)) {}

CertPinning CertPinning::Expected(std::string fingerprint) {
    if (!Sha256::IsLowerHexDigest(fingerprint)) throw std::invalid_argument("invalid certificate fingerprint");
    return CertPinning(CertificateTrustMode::kExpectedFingerprint, std::move(fingerprint));
}

CertPinning CertPinning::TrustOnFirstUse() {
    return CertPinning(CertificateTrustMode::kTrustOnFirstUse, std::nullopt);
}

CertPinning CertPinning::Pinned(std::string fingerprint) {
    if (!Sha256::IsLowerHexDigest(fingerprint)) throw std::invalid_argument("invalid certificate fingerprint");
    return CertPinning(CertificateTrustMode::kPinned, std::move(fingerprint));
}

bool CertPinning::VerifyPeer(std::string_view actualFingerprint) {
    if (!Sha256::IsLowerHexDigest(actualFingerprint)) return false;
    if (mode_ == CertificateTrustMode::kTrustOnFirstUse && !pinnedFingerprint_) {
        pinnedFingerprint_ = std::string(actualFingerprint);
        mode_ = CertificateTrustMode::kPinned;
        return true;
    }
    return pinnedFingerprint_ && *pinnedFingerprint_ == actualFingerprint;
}

const std::optional<std::string>& CertPinning::pinnedFingerprint() const noexcept {
    return pinnedFingerprint_;
}

CertificateTrustMode CertPinning::mode() const noexcept {
    return mode_;
}

}  // namespace sundeck::sync
