// FocusMonitor.hpp — foreground process detection for Moonlight.exe.
//
// MILESTONE_2_PLAN §2.4: EVENT_SYSTEM_FOREGROUND handler + initial sync via
// GetForegroundWindow(). Uses only kernel process queries
// (GetWindowThreadProcessId + OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION) +
// QueryFullProcessImageNameW) — no messages are sent to the target window, so
// a hung process can never block the hook thread.
//
// Compliance: this is standard OS-level process/window inspection, the exact
// integration boundary allowed by AGENTS.md ("Inspect Moonlight.exe process
// state and foreground window focus via standard OS window/process APIs").

#pragma once

#include <cstdint>

namespace sundeck::win {

// True when the given window belongs to Moonlight.exe. Handles nullptr
// (lock screen / UAC secure desktop) as "not Moonlight".
[[nodiscard]] bool IsMoonlightWindow(void* hwnd);

// Convenience: checks the current foreground window.
[[nodiscard]] bool IsMoonlightForeground();

}  // namespace sundeck::win
