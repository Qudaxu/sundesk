#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace sundeck::clipboard {

[[nodiscard]] bool ContainsPairingOrLicense(std::string_view text) noexcept;

class ClipboardAntiLoop {
public:
    void BeginRemoteApply(std::string normalizedSha256);
    void EndRemoteApply(std::uint32_t sequenceNumber) noexcept;
    void CancelRemoteApply() noexcept;

    [[nodiscard]] bool ShouldIgnoreLocalEvent(std::uint32_t sequenceNumber) const noexcept;
    [[nodiscard]] bool ShouldSuppressByHash(std::string_view normalizedSha256) const noexcept;
    [[nodiscard]] bool applyingRemote() const noexcept;

private:
    bool applyingRemote_ = false;
    std::optional<std::uint32_t> lastWrittenSequence_;
    std::string lastReceivedHash_;
};

}  // namespace sundeck::clipboard
