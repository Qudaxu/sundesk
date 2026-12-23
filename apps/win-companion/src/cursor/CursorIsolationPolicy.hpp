#pragma once

#include <cstdint>
#include <string>

namespace sundeck::cursor {

struct IsolationInputs {
    bool feature_enabled = false;
    bool lease_active = false;
    bool helper_ready = false;
    bool target_window_foreground = false;
    bool dock_window_foreground = false;
    bool target_window_visible = true;
    bool cursor_showing = false;
    /// True when the active cursor belongs to the default arrow slot (or our currently swapped arrow).
    /// Must be FALSE when Windows/Moonlight is showing IDC_IBEAM / other non-arrow cursor before swap.
    bool cursor_slot_is_arrow = false;
    bool point_hits_target_window = false;
    bool point_inside_target_client_rect = false;
    bool point_over_floating_dock = false;
    std::string active_lease_id;
    std::int64_t active_lease_epoch = 0;
    std::string incoming_lease_id;
    std::int64_t incoming_lease_epoch = 0;
};

/// Pure 5-condition isolation decision: returns true ONLY when it is safe
/// to replace OCR_NORMAL with a Mac cursor bitmap.
[[nodiscard]] bool CanApplyLocalCursor(const IsolationInputs& in) noexcept;

/// True when the "Press Ctrl+Alt+Shift+C to enable 0ms cursor" hint should be displayed.
[[nodiscard]] bool ShouldShowLocalCursorHint(
    bool featureEnabled,
    bool targetWindowForeground,
    bool cursorShowing,
    bool cursorSlotIsArrow) noexcept;

}  // namespace sundeck::cursor
