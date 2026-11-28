// AsyncLogger.hpp — process-wide asynchronous, redacted, rotating file logger.
//
// MILESTONE_2_PLAN §2.2 hard constraints:
//  * spdlog::async_logger with a 4096-slot ring queue and
//    spdlog::async_overflow_policy::overrun_oldest — a full queue overwrites
//    the oldest entry and NEVER blocks the WH_KEYBOARD_LL hook thread.
//  * 5 MiB x 3 rotating files under %LOCALAPPDATA%\SunDeck\logs\win-companion.log.
//  * Every formatted line passes through sundeck::log::Redact().
//  * The hook path only logs rare lifecycle/focus/mode/error events — never
//    per-keystroke noise — and never performs disk I/O inside the callback.

#pragma once

#include <string>

#include <spdlog/spdlog.h>

namespace sundeck::log {

// Initializes the async logger (idempotent; safe to call once at startup).
// Returns false when the log file could not be opened.
[[nodiscard]] bool Initialize(const std::wstring& logDir);

// The process logger; falls back to spdlog's default logger (stderr) before
// initialization so early startup errors still surface. Never null.
[[nodiscard]] spdlog::logger* Log();

// Flushes and tears down the thread pool. Call once at process exit, after
// the hook thread has been joined.
void Shutdown();

}  // namespace sundeck::log
