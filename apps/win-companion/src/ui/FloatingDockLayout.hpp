#pragma once

#include <string_view>

namespace sundeck::win {

enum class DockMode {
    Hidden,
    Collapsed,
    ExpandedBar,
    PanelOpen
};

struct DockMonitorMetrics {
    int left = 0;
    int top = 0;
    int right = 1920;
    int bottom = 1080;
    int dpi = 96;
    bool operator==(const DockMonitorMetrics&) const = default;
};

struct DockWindowRect {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
};

inline constexpr int kDockDefaultTopOffset = 44;
inline constexpr int kDockCollapsedWidth = 10;
inline constexpr int kDockCollapsedHeight = 52;
inline constexpr int kDockRightMargin = 12;

[[nodiscard]] int ClampDockTopOffset(int requestedLogicalTop, int monitorLogicalHeight) noexcept;

[[nodiscard]] DockWindowRect ComputeDockWindowRect(
    DockMode mode,
    int topOffsetLogical,
    int logicalWidth,
    int logicalHeight,
    const DockMonitorMetrics& monitor) noexcept;

struct DockVisibilityInput {
    bool dockAvailable = false;
    bool dockEnabled = false;
    bool moonlightStreaming = false;
    bool moonlightMinimized = false;
    bool moonlightOrDockFocused = false;
    bool hasActiveStreamRoute = false;
    bool remoteDataPaused = false;
    std::string_view companionSessionStatus;
};

[[nodiscard]] constexpr bool ShouldShowFloatingDock(const DockVisibilityInput& input) noexcept {
    if (!input.dockAvailable || !input.dockEnabled || !input.moonlightStreaming ||
        input.moonlightMinimized || !input.moonlightOrDockFocused ||
        !input.hasActiveStreamRoute || input.remoteDataPaused) {
        return false;
    }
    return input.companionSessionStatus == "confirmed" ||
           input.companionSessionStatus == "unknown" ||
           input.companionSessionStatus == "pending" ||
           input.companionSessionStatus.empty();
}

}  // namespace sundeck::win
