#include "logging/Redactor.hpp"

#include <regex>

namespace sundeck::log {
namespace {

constexpr std::string_view kRedacted = "[REDACTED]";

const std::regex& BearerPattern() {
    static const std::regex pattern(R"(((?:bearer|basic)\s+)[A-Za-z0-9._~+\/=-]+)",
                                    std::regex_constants::icase | std::regex_constants::optimize);
    return pattern;
}

const std::regex& LicensePattern() {
    static const std::regex pattern(R"((SUNDECK1\.)[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)",
                                    std::regex_constants::optimize);
    return pattern;
}

const std::regex& PinPattern() {
    static const std::regex pattern(R"((\bpin["'\s:=]+\s*"?)(\d{4,8}))",
                                    std::regex_constants::icase | std::regex_constants::optimize);
    return pattern;
}

const std::regex& JsonSecretPattern() {
    static const std::regex pattern(
        R"json(("(?:token|payload_utf8|password)"\s*:\s*")((?:\\.|[^"\\])*)("))json",
        std::regex_constants::icase | std::regex_constants::optimize);
    return pattern;
}

const std::regex& FingerprintPattern() {
    static const std::regex pattern(R"((\bfp=)[0-9a-f]{64}\b)",
                                    std::regex_constants::icase | std::regex_constants::optimize);
    return pattern;
}

const std::regex& PemCertificatePattern() {
    static const std::regex pattern(
        R"((-----BEGIN [A-Z0-9 ]*CERTIFICATE-----)[\s\S]*?(-----END [A-Z0-9 ]*CERTIFICATE-----))",
        std::regex_constants::optimize);
    return pattern;
}

}  // namespace

std::string Redact(std::string_view text) {
    std::string output(text);
    if (output.empty()) return output;
    output = std::regex_replace(output, BearerPattern(), std::string("$1") + std::string(kRedacted));
    output = std::regex_replace(output, LicensePattern(), std::string("$1") + std::string(kRedacted));
    output = std::regex_replace(output, PinPattern(), std::string("$1") + std::string(kRedacted));
    output = std::regex_replace(output, JsonSecretPattern(), std::string("$1") + std::string(kRedacted) + "$3");
    output = std::regex_replace(output, FingerprintPattern(), std::string("$1") + std::string(kRedacted));
    output = std::regex_replace(output, PemCertificatePattern(), std::string("$1") + std::string(kRedacted) + "$2");
    return output;
}

}  // namespace sundeck::log
