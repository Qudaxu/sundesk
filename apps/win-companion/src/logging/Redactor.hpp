// Redactor.hpp — sensitive-data redaction for all SunDeck log output
// (AGENTS.md Execution Iron Law #3: Bearer tokens, 6-digit pairing PINs,
// Ed25519 license keys and any future clipboard bodies must never reach disk).
//
// Pure C++20, part of `sundeck_keymap_core`; applied by the app's spdlog
// formatter so every line written through AsyncLogger passes through Redact().

#pragma once

#include <string>
#include <string_view>

namespace sundeck::log {

// Redacts, in one pass:
//   * Bearer tokens:   "Authorization: Bearer <token>" / "bearer xyz" -> "Bearer [REDACTED]"
//   * License keys:     "SUNDECK1.<payload>.<sig>"       -> "SUNDECK1.[REDACTED]"
//   * Pairing PINs:     "pin": "123456" / pin=123456 / pin 123456 / PIN: 123456
//                      -> "pin": "[REDACTED]" etc. (only 6-digit numbers in an
//                      explicit pin context; bare numbers are left untouched)
[[nodiscard]] std::string Redact(std::string_view text);

}  // namespace sundeck::log
