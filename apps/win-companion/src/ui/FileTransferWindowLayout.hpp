#pragma once

#include <algorithm>
#include <cstdint>

namespace sundeck::win {

struct FileTransferWindowBounds {
    int x;
    int y;
    int width;
    int height;
    int minimumWidth;
    int minimumHeight;
};

constexpr FileTransferWindowBounds TransferWindowPlacement(int left, int top, int right, int bottom,
                                                           unsigned dpi) noexcept {
    const auto scale = [dpi](int value) { return static_cast<int>((std::int64_t{value} * dpi + 48) / 96); };
    const int workWidth = std::max(1, right - left);
    const int workHeight = std::max(1, bottom - top);
    const int width = std::min(workWidth, scale(920));
    const int height = std::min(workHeight, scale(620));
    return {left + (workWidth - width) / 2, top + (workHeight - height) / 2, width, height,
            std::min(workWidth, scale(760)), std::min(workHeight, scale(500))};
}

constexpr bool CanReturnTransferFocus(bool foregroundIsTransfer, bool sameWindowAndProcess,
                                      bool originStillCurrent) noexcept {
    return foregroundIsTransfer && sameWindowAndProcess && originStillCurrent;
}

}  // namespace sundeck::win
