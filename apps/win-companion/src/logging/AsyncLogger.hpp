// Process-wide asynchronous, redacted, rotating file logger.
// A full queue drops the oldest entry instead of blocking UI or clipboard handlers.

#pragma once

#include <string>

#include <spdlog/spdlog.h>

namespace sundeck::log {

[[nodiscard]] bool Initialize(const std::wstring& logDir);
[[nodiscard]] spdlog::logger* Log();
void Shutdown();

}  // namespace sundeck::log
