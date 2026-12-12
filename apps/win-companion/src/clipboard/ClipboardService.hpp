#pragma once

#include <cstddef>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include <windows.h>

#include "clipboard/ClipboardAntiLoop.hpp"

namespace sundeck::clipboard {

class ClipboardService {
public:
    using LocalText = std::function<void(std::string text, std::string sha256)>;
    using LocalImage = std::function<void(std::vector<std::byte> png, std::string sha256)>;

    ClipboardService();
    ~ClipboardService();
    ClipboardService(const ClipboardService&) = delete;
    ClipboardService& operator=(const ClipboardService&) = delete;

    [[nodiscard]] bool Start(HWND messageWindow, LocalText onText, LocalImage onImage);
    void Stop();
    void HandleClipboardUpdate();
    void SetPaused(bool paused) noexcept;
    void SetPeerEligible(bool eligible) noexcept;

    void ApplyRemoteText(const std::string& text, const std::string& sha256);
    void ApplyRemoteImage(const std::vector<std::byte>& encodedImage,
                          const std::string& mime, const std::string& sha256);

private:
    [[nodiscard]] bool OpenWithRetry();
    [[nodiscard]] bool HasSensitiveMarkers() const;

    HWND window_ = nullptr;
    bool listening_ = false;
    bool paused_ = false;
    bool peerEligible_ = false;
    std::optional<DWORD> suppressedSequence_;
    LocalText onText_;
    LocalImage onImage_;
    ClipboardAntiLoop antiLoop_;
};

}  // namespace sundeck::clipboard
