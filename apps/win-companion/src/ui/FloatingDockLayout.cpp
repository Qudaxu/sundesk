#include "ui/FloatingDockLayout.hpp"

#include <algorithm>
#include <cmath>

namespace sundeck::win {

int ClampDockTopOffset(int requestedLogicalTop, int monitorLogicalHeight) noexcept {
    const int safeHeight = std::max(320, monitorLogicalHeight);
    const int maxTop = std::max(kDockDefaultTopOffset, (safeHeight * 60) / 100);
    return std::clamp(requestedLogicalTop, kDockDefaultTopOffset, maxTop);
}

DockWindowRect ComputeDockWindowRect(
    DockMode mode,
    int topOffsetLogical,
    int logicalWidth,
    int logicalHeight,
    const DockMonitorMetrics& monitor) noexcept {
    if (mode == DockMode::Hidden) {
        return {monitor.right, monitor.top, 0, 0};
    }

    const int effectiveDpi = std::max(96, monitor.dpi);
    const double scale = static_cast<double>(effectiveDpi) / 96.0;
    const int monitorPhysW = std::max(320, monitor.right - monitor.left);
    const int monitorPhysH = std::max(240, monitor.bottom - monitor.top);
    const int monitorLogicalH = std::max(240, static_cast<int>(std::lround(monitorPhysH / scale)));

    const int safeLogicalW = std::max(1, logicalWidth);
    const int safeLogicalH = std::max(1, logicalHeight);
    const int clampedTop = ClampDockTopOffset(topOffsetLogical, monitorLogicalH);
    const int maxFinalTop = std::max(kDockDefaultTopOffset, monitorLogicalH - safeLogicalH - 12);
    const int finalLogicalTop = std::min(clampedTop, maxFinalTop);
    const int rightInsetLogical = (mode == DockMode::Collapsed) ? 0 : kDockRightMargin;

    const int physW = std::min(monitorPhysW, std::max(1, static_cast<int>(std::lround(safeLogicalW * scale))));
    const int physH = std::min(monitorPhysH, std::max(1, static_cast<int>(std::lround(safeLogicalH * scale))));
    const int physRightInset = static_cast<int>(std::lround(rightInsetLogical * scale));
    const int physX = std::max(monitor.left, monitor.right - physRightInset - physW);
    const int physY = std::max(monitor.top, monitor.top + static_cast<int>(std::lround(finalLogicalTop * scale)));

    return {physX, physY, physW, physH};
}

}  // namespace sundeck::win
