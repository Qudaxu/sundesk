#include "cursor/CursorIsolationPolicy.hpp"

namespace sundeck::cursor {

bool CanApplyLocalCursor(const IsolationInputs& in) noexcept {
    if (!in.feature_enabled || !in.lease_active || !in.helper_ready) return false;
    const bool fgOk = in.target_window_foreground || (in.dock_window_foreground && in.target_window_visible);
    if (!fgOk) return false;
    if (!in.cursor_showing || !in.cursor_slot_is_arrow) return false;
    if (!in.point_hits_target_window || !in.point_inside_target_client_rect || in.point_over_floating_dock) {
        return false;
    }
    if (in.active_lease_id.empty() || in.active_lease_epoch < 1) return false;
    if (in.active_lease_id != in.incoming_lease_id || in.active_lease_epoch != in.incoming_lease_epoch) {
        return false;
    }
    return true;
}

bool ShouldShowLocalCursorHint(
    bool featureEnabled,
    bool targetWindowForeground,
    bool cursorShowing,
    bool cursorSlotIsArrow) noexcept {
    (void)cursorSlotIsArrow;
    if (!featureEnabled || !targetWindowForeground) return false;
    return !cursorShowing;
}

}  // namespace sundeck::cursor
