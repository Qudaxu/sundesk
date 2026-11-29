#include "clipboard/ClipboardAntiLoop.hpp"

#include <stdexcept>

#include "sync/Sha256.hpp"

namespace sundeck::clipboard {

void ClipboardAntiLoop::BeginRemoteApply(std::string normalizedSha256) {
    if (!sundeck::sync::Sha256::IsLowerHexDigest(normalizedSha256)) {
        throw std::invalid_argument("invalid remote clipboard digest");
    }
    if (applyingRemote_) throw std::logic_error("remote clipboard apply already active");
    lastReceivedHash_ = std::move(normalizedSha256);
    applyingRemote_ = true;
}

void ClipboardAntiLoop::EndRemoteApply(std::uint32_t sequenceNumber) noexcept {
    lastWrittenSequence_ = sequenceNumber;
    applyingRemote_ = false;
}

void ClipboardAntiLoop::CancelRemoteApply() noexcept {
    applyingRemote_ = false;
}

bool ClipboardAntiLoop::ShouldIgnoreLocalEvent(std::uint32_t sequenceNumber) const noexcept {
    return applyingRemote_ || (lastWrittenSequence_ && *lastWrittenSequence_ == sequenceNumber);
}

bool ClipboardAntiLoop::ShouldSuppressByHash(std::string_view normalizedSha256) const noexcept {
    return !lastReceivedHash_.empty() && normalizedSha256 == lastReceivedHash_;
}

bool ClipboardAntiLoop::applyingRemote() const noexcept {
    return applyingRemote_;
}

}  // namespace sundeck::clipboard
