#include "sync/PairingUri.hpp"

#include <algorithm>
#include <cctype>
#include <stdexcept>

#include "sync/Sha256.hpp"

namespace sundeck::sync {
namespace {

[[noreturn]] void Invalid(std::string_view message) {
    throw std::invalid_argument(std::string(message));
}

int HexValue(char value) {
    if (value >= '0' && value <= '9') return value - '0';
    if (value >= 'a' && value <= 'f') return value - 'a' + 10;
    if (value >= 'A' && value <= 'F') return value - 'A' + 10;
    return -1;
}

std::uint16_t ParsePort(std::string_view value) {
    if (value.empty() || value.size() > 5) Invalid("invalid sync port");
    unsigned int port = 0;
    for (const char c : value) {
        if (c < '0' || c > '9') Invalid("invalid sync port");
        port = port * 10 + static_cast<unsigned int>(c - '0');
    }
    if (port == 0 || port > 65535) Invalid("sync port out of range");
    return static_cast<std::uint16_t>(port);
}

void ValidateHost(std::string_view host) {
    if (host.empty() || host.size() > 253) Invalid("empty or invalid sync host");
    for (const unsigned char c : host) {
        if (std::isspace(c) || c == '/' || c == '\\' || c == '?' || c == '#' ||
            c == '@' || c == '[' || c == ']' || c == '\0') {
            Invalid("invalid sync host");
        }
    }
}

}  // namespace

std::string PercentDecode(std::string_view input) {
    std::string output;
    output.reserve(input.size());
    for (std::size_t i = 0; i < input.size(); ++i) {
        if (input[i] == '+') {
            output.push_back(' ');
        } else if (input[i] == '%') {
            if (i + 2 >= input.size()) Invalid("invalid percent escape");
            const int high = HexValue(input[i + 1]);
            const int low = HexValue(input[i + 2]);
            if (high < 0 || low < 0) Invalid("invalid percent escape");
            const char decoded = static_cast<char>((high << 4) | low);
            if (decoded == '\0') Invalid("NUL in URI value");
            output.push_back(decoded);
            i += 2;
        } else {
            output.push_back(input[i]);
        }
    }
    return output;
}

std::string PairingTarget::HostHeader() const {
    const bool ipv6 = host.find(':') != std::string::npos;
    return (ipv6 ? "[" + host + "]" : host) + ":" + PortString();
}

std::string PairingTarget::PortString() const {
    return std::to_string(port);
}

PairingTarget ParsePairingTarget(std::string_view input) {
    if (input.empty()) Invalid("empty sync target");
    PairingTarget target;
    if (input.front() == '[') {
        const auto close = input.find(']');
        if (close == std::string_view::npos || close == 1) Invalid("invalid bracketed IPv6 host");
        target.host = std::string(input.substr(1, close - 1));
        if (target.host.find(':') == std::string::npos) Invalid("brackets require an IPv6 host");
        const auto suffix = input.substr(close + 1);
        if (!suffix.empty()) {
            if (suffix.front() != ':') Invalid("invalid characters after IPv6 host");
            target.port = ParsePort(suffix.substr(1));
        }
    } else {
        const auto colonCount = static_cast<std::size_t>(std::count(input.begin(), input.end(), ':'));
        if (colonCount > 1) {
            target.host = std::string(input);
        } else if (colonCount == 1) {
            const auto colon = input.rfind(':');
            target.host = std::string(input.substr(0, colon));
            target.port = ParsePort(input.substr(colon + 1));
        } else {
            target.host = std::string(input);
        }
    }
    ValidateHost(target.host);
    return target;
}

PairingUri ParsePairingUri(std::string_view uri) {
    constexpr std::string_view prefix = "sundeck://pair?";
    if (!uri.starts_with(prefix)) Invalid("invalid SunDeck pairing URI");
    const auto query = uri.substr(prefix.size());
    if (query.empty() || query.find('#') != std::string_view::npos) Invalid("invalid pairing query");

    std::string host;
    std::string port;
    std::string pin;
    std::string fingerprint;
    bool seenHost = false;
    bool seenPort = false;
    bool seenPin = false;
    bool seenFingerprint = false;

    std::size_t start = 0;
    while (start <= query.size()) {
        const auto end = query.find('&', start);
        const auto item = query.substr(start, end == std::string_view::npos ? end : end - start);
        const auto equals = item.find('=');
        if (equals == std::string_view::npos || equals == 0) Invalid("invalid pairing query item");
        const auto key = item.substr(0, equals);
        const auto value = PercentDecode(item.substr(equals + 1));
        if (key == "host" && !seenHost) {
            host = value;
            seenHost = true;
        } else if (key == "port" && !seenPort) {
            port = value;
            seenPort = true;
        } else if (key == "pin" && !seenPin) {
            pin = value;
            seenPin = true;
        } else if (key == "fp" && !seenFingerprint) {
            fingerprint = value;
            seenFingerprint = true;
        } else {
            Invalid("unknown or duplicate pairing query item");
        }
        if (end == std::string_view::npos) break;
        start = end + 1;
    }
    if (!seenHost || !seenPin || !seenFingerprint) Invalid("incomplete pairing URI");
    if (pin.size() != 6 || !std::all_of(pin.begin(), pin.end(), [](char c) { return c >= '0' && c <= '9'; })) {
        Invalid("pairing PIN must contain six digits");
    }
    if (!Sha256::IsLowerHexDigest(fingerprint)) Invalid("invalid certificate fingerprint");

    PairingUri result;
    static_cast<PairingTarget&>(result) = ParsePairingTarget(host);
    if (seenPort) result.port = ParsePort(port);
    result.pin = std::move(pin);
    result.cert_sha256 = std::move(fingerprint);
    return result;
}

}  // namespace sundeck::sync
