// KeyInjector.hpp — hybrid delivery of engine output batches.
//
// Current baseline: modifiers use PostMessage to Moonlight's foreground HWND;
// other keys use tagged SendInput. Real-machine testing showed that this does
// not reliably produce remote modifier combinations. The two Moonlight capture
// settings also fail in different ways; see docs/MILESTONE_2_PLAN.md §4.2.
// Milestone 2 real-machine acceptance remains blocked until this input boundary
// is redesigned; the existing code is retained only as the diagnostic baseline.

#pragma once

#include <cstddef>
#include <span>

#include "keymap/KeymapEngine.hpp"
#include "keymap/VirtualKeys.hpp"

namespace sundeck::win {

// The foreground window must still belong to Moonlight.exe (verified via
// QueryFullProcessImageNameW); otherwise the batch is dropped. Returns events
// delivered through the two channels.
[[nodiscard]] std::size_t DeliverKeyBatch(
    std::span<const sundeck::keymap::InjectedKeyEvent> events);

}  // namespace sundeck::win
