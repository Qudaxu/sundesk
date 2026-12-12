#include "clipboard/ClipboardAntiLoop.hpp"

#include <algorithm>
#include <stdexcept>

#include "sync/Sha256.hpp"

namespace sundeck::clipboard {

bool ContainsPairingOrLicense(std::string_view text) noexcept {
    const auto contains = [text](std::string_view marker) {
        const auto same = [](char a, char lower) {
            return (a >= 'A' && a <= 'Z' ? static_cast<char>(a + ('a' - 'A')) : a) == lower;
        };
        return std::search(text.begin(), text.end(), marker.begin(), marker.end(), same) != text.end();
    };
    return contains("sundeck://pair") || contains("sundeck1.");
}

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
