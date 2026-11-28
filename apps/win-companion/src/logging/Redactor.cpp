// Redactor.cpp — std::regex (ECMAScript) based redaction. Runs on the spdlog
// worker thread (formatting happens off the hook thread), so regex cost never
// touches the WH_KEYBOARD_LL hot path.

#include "logging/Redactor.hpp"

#include <regex>

namespace sundeck::log {

namespace {

constexpr std::string_view kRedacted = "[REDACTED]";

// "Bearer <token>" (case-insensitive), token = RFC 6750 token68 chars.
const std::regex& BearerPattern() {
    static const std::regex kRe(
        R"((bearer\s+)[A-Za-z0-9._~+\/=-]+)",
        std::regex_constants::icase | std::regex_constants::optimize);
    return kRe;
}

// "SUNDECK1.<payload_b64>.<sig_b64>" — URL-safe base64 segments.
const std::regex& LicensePattern() {
    static const std::regex kRe(
        R"((SUNDECK1\.)[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)",
        std::regex_constants::optimize);
    return kRe;
}

// 6-digit PIN in an explicit pin context:
//   "pin": "123456"   pin=123456   pin: 123456   pin 123456
// The context prefix (up to and including the quote/separator) is kept.
const std::regex& PinPattern() {
    static const std::regex kRe(
        R"((\bpin["'\s:=]+\s*"?)(\d{6}))",
        std::regex_constants::icase | std::regex_constants::optimize);
    return kRe;
}

}  // namespace

std::string Redact(std::string_view text) {
    std::string s(text);
    if (s.empty()) {
        return s;
    }
    s = std::regex_replace(s, BearerPattern(),
                           std::string("$1") + std::string(kRedacted));
    s = std::regex_replace(s, LicensePattern(),
                           std::string("$1") + std::string(kRedacted));
    s = std::regex_replace(
        s, PinPattern(),
        std::string("$1") + std::string(kRedacted),
        std::regex_constants::format_default);
    return s;
}

}  // namespace sundeck::log
