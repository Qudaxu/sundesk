// Read-only foreground process detection for Moonlight.exe. Uses standard
// window/process queries and never sends messages or hooks the target window.

#pragma once

#include <cstdint>

namespace sundeck::win {

// True when the given window belongs to Moonlight.exe. Handles nullptr
// (lock screen / UAC secure desktop) as "not Moonlight".
[[nodiscard]] bool IsMoonlightWindow(void* hwnd);

// Convenience: checks the current foreground window.
[[nodiscard]] bool IsMoonlightForeground();

}  // namespace sundeck::win
