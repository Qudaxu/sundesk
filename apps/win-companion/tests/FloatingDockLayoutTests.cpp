#include <catch2/catch_test_macros.hpp>

#include "ui/FloatingDockLayout.hpp"
#include "ui/FileTransferWindowLayout.hpp"

using namespace sundeck::win;

TEST_CASE("ClampDockTopOffset enforces [44px, 60% height] safe zone") {
    REQUIRE(ClampDockTopOffset(0, 1080) == 44);
    REQUIRE(ClampDockTopOffset(43, 1080) == 44);
    REQUIRE(ClampDockTopOffset(44, 1080) == 44);
    REQUIRE(ClampDockTopOffset(220, 1080) == 220);
    REQUIRE(ClampDockTopOffset(900, 1080) == 648);
}

TEST_CASE("ComputeDockWindowRect positions collapsed, expanded, and panel modes across DPIs and monitors") {
    const DockMonitorMetrics hd100{0, 0, 1920, 1080, 96};

    const auto hidden = ComputeDockWindowRect(DockMode::Hidden, 44, 10, 52, hd100);
    REQUIRE(hidden.width == 0);
    REQUIRE(hidden.height == 0);

    const auto collapsed = ComputeDockWindowRect(DockMode::Collapsed, 44, 10, 52, hd100);
    REQUIRE(collapsed.width == 10);
    REQUIRE(collapsed.height == 52);
    REQUIRE(collapsed.x == 1910);
    REQUIRE(collapsed.y == 44);

    const auto expanded = ComputeDockWindowRect(DockMode::ExpandedBar, 44, 328, 40, hd100);
    REQUIRE(expanded.width == 340);
    REQUIRE(expanded.height == 52);
    REQUIRE(expanded.x == 1920 - 12 - 328);
    REQUIRE(expanded.y == 44);

    const DockMonitorMetrics uhd150{1920, 0, 1920 + 3840, 2160, 144};
    const auto scaledPanel = ComputeDockWindowRect(DockMode::PanelOpen, 120, 328, 300, uhd150);
    REQUIRE(scaledPanel.width == 510);
    REQUIRE(scaledPanel.height == 450);
    REQUIRE(scaledPanel.x == (1920 + 3840) - 18 - 492);
    REQUIRE(scaledPanel.y == 180);

    const DockMonitorMetrics scale200{0, 0, 3840, 2160, 192};
    const auto expanded200 = ComputeDockWindowRect(DockMode::ExpandedBar, 44, 288, 58, scale200);
    REQUIRE(expanded200.width == 600);
    REQUIRE(expanded200.height == 116);
    REQUIRE(expanded200.x == 3840 - 24 - 576);
    REQUIRE(expanded200.y == 88);

    // Tall panel near max topOffset gets clamped upward so it never overflows monitor bottom.
    const auto bottomClamped = ComputeDockWindowRect(DockMode::PanelOpen, 648, 328, 420, hd100);
    REQUIRE(bottomClamped.y + bottomClamped.height <= hd100.bottom);
}

TEST_CASE("Expanding the dock keeps the edge trigger inside its new hit area") {
    const DockMonitorMetrics monitor{0, 0, 3120, 2080, 144};
    const auto strip = ComputeDockWindowRect(DockMode::Collapsed, 44, 10, 52, monitor);
    const auto expanded = ComputeDockWindowRect(DockMode::ExpandedBar, 44, 268, 40, monitor);
    REQUIRE(expanded.x + expanded.width == strip.x + strip.width);
    REQUIRE(expanded.y == strip.y);
    REQUIRE(expanded.height >= strip.height);
}

TEST_CASE("file window fits small and negative-coordinate monitor work areas") {
    const auto ordinary = TransferWindowPlacement(0, 0, 1920, 1040, 96);
    CHECK(ordinary.width == 920);
    CHECK(ordinary.height == 620);
    CHECK(ordinary.minimumWidth == 760);
    CHECK(ordinary.minimumHeight == 500);
    const auto small = TransferWindowPlacement(-1280, 24, 0, 750, 192);
    CHECK(small.x == -1280);
    CHECK(small.y == 24);
    CHECK(small.width == 1280);
    CHECK(small.height == 726);
    CHECK(small.minimumWidth == 1280);
    CHECK(small.minimumHeight == 726);
    const auto mixed = TransferWindowPlacement(1920, 0, 4480, 1400, 144);
    CHECK(mixed.width == 1380);
    CHECK(mixed.height == 930);
}

TEST_CASE("file window returns focus only to the still-current origin") {
    CHECK(CanReturnTransferFocus(true, true, true));
    CHECK_FALSE(CanReturnTransferFocus(false, true, true));
    CHECK_FALSE(CanReturnTransferFocus(true, false, true));
    CHECK_FALSE(CanReturnTransferFocus(true, true, false));
}

TEST_CASE("floating dock shows for companion-launched streams even when ownership is unknown and hides on reclaim") {
    DockVisibilityInput base{};
    base.dockAvailable = true;
    base.dockEnabled = true;
    base.moonlightStreaming = true;
    base.moonlightMinimized = false;
    base.moonlightOrDockFocused = true;
    base.hasActiveStreamRoute = true;
    base.remoteDataPaused = false;
    base.companionSessionStatus = "unknown";

    CHECK(ShouldShowFloatingDock(base));

    auto confirmed = base;
    confirmed.companionSessionStatus = "confirmed";
    CHECK(ShouldShowFloatingDock(confirmed));

    auto pending = base;
    pending.companionSessionStatus = "pending";
    CHECK(ShouldShowFloatingDock(pending));

    auto reclaimedStatus = base;
    reclaimedStatus.companionSessionStatus = "host_reclaim";
    CHECK_FALSE(ShouldShowFloatingDock(reclaimedStatus));

    auto pausedData = base;
    pausedData.remoteDataPaused = true;
    CHECK_FALSE(ShouldShowFloatingDock(pausedData));

    auto ended = base;
    ended.companionSessionStatus = "ended";
    CHECK_FALSE(ShouldShowFloatingDock(ended));

    auto directMoonlight = base;
    directMoonlight.hasActiveStreamRoute = false;
    CHECK_FALSE(ShouldShowFloatingDock(directMoonlight));

    auto unfocused = base;
    unfocused.moonlightOrDockFocused = false;
    CHECK_FALSE(ShouldShowFloatingDock(unfocused));
}
