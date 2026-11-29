#pragma once

#include <cstdint>
#include <string>
#include <string_view>

namespace sundeck::sync {

inline constexpr std::uint16_t kDefaultSyncPort = 48100;

struct PairingTarget {
    std::string host;
    std::uint16_t port = kDefaultSyncPort;

    [[nodiscard]] std::string HostHeader() const;
    [[nodiscard]] std::string PortString() const;
};

struct PairingUri : PairingTarget {
    std::string pin;
    std::string cert_sha256;
};

[[nodiscard]] PairingUri ParsePairingUri(std::string_view uri);
[[nodiscard]] PairingTarget ParsePairingTarget(std::string_view input);
[[nodiscard]] std::string PercentDecode(std::string_view input);

}  // namespace sundeck::sync
