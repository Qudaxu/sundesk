#pragma once

#include <string>
#include <string_view>

namespace sundeck::log {

// Redacts Bearer tokens, license keys, pairing PINs, JSON token and clipboard
// payloads, and certificate fingerprints embedded in pairing URIs.
[[nodiscard]] std::string Redact(std::string_view text);

}  // namespace sundeck::log
