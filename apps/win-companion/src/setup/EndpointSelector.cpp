#include "setup/EndpointSelector.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <charconv>
#include <cstdint>
#include <set>

namespace sundeck::setup {
namespace {

std::string StripBrackets(std::string_view raw) {
    if (raw.size() >= 2 && raw.front() == '[' && raw.back() == ']') {
        return std::string(raw.substr(1, raw.size() - 2));
    }
    return std::string(raw);
}

bool ParseIPv4Octets(std::string_view ip, std::array<std::uint8_t, 4>& octets) {
    std::size_t start = 0;
    for (std::size_t i = 0; i < 4; ++i) {
        const auto dot = ip.find('.', start);
        if (i < 3 && dot == std::string_view::npos) return false;
        if (i == 3 && dot != std::string_view::npos) return false;
        const auto part = (i < 3) ? ip.substr(start, dot - start) : ip.substr(start);
        if (part.empty() || part.size() > 3) return false;
        int val = -1;
        const auto [ptr, ec] = std::from_chars(part.data(), part.data() + part.size(), val);
        if (ec != std::errc{} || ptr != part.data() + part.size() || val < 0 || val > 255) {
            return false;
        }
        octets[i] = static_cast<std::uint8_t>(val);
        start = dot + 1;
    }
    return true;
}

void AddUnique(std::vector<EndpointCandidate>& out,
               std::set<std::string>& seen,
               const std::string& host,
               std::string_view route,
               RouteTier tier,
               std::string tailscaleRelay = {}) {
    const auto clean = StripBrackets(host);
    if (clean.empty()) return;
    if (seen.insert(clean).second) {
        out.push_back(EndpointCandidate{
            clean,
            std::string(route),
            tier,
            std::move(tailscaleRelay)
        });
    }
}

}  // namespace

std::string RouteTierToString(RouteTier tier) {
    switch (tier) {
        case RouteTier::Lan:
            return "lan";
        case RouteTier::DirectP2P:
            return "direct_p2p";
        case RouteTier::DerpRelay:
            return "derp_relay";
    }
    return "direct_p2p";
}

bool IsIPv6Address(std::string_view host) {
    const auto clean = StripBrackets(host);
    return !clean.empty() && clean.find(':') != std::string_view::npos;
}

bool IsTailscaleAddress(std::string_view host) {
    const auto clean = StripBrackets(host);
    std::array<std::uint8_t, 4> octets{};
    if (ParseIPv4Octets(clean, octets)) {
        // 100.64.0.0/10
        return octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127;
    }
    std::string lower;
    lower.reserve(clean.size());
    for (char c : clean) {
        lower.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
    }
    return lower.rfind("fd7a:115c:a1e0:", 0) == 0;
}

bool IsLanIPv4Address(std::string_view host) {
    const auto clean = StripBrackets(host);
    std::array<std::uint8_t, 4> octets{};
    if (!ParseIPv4Octets(clean, octets)) return false;
    if (octets[0] == 10) return true;
    if (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) return true;
    if (octets[0] == 192 && octets[1] == 168) return true;
    return false;
}

RouteTier ClassifyEndpointTier(
    std::string_view host,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot) {
    if (IsLanIPv4Address(host)) {
        return RouteTier::Lan;
    }
    if (IsTailscaleAddress(host) && tailscaleSnapshot.has_value()) {
        if (const auto peer = FindTailscalePeerByIp(*tailscaleSnapshot, host);
            peer.has_value() && peer->IsDerpRelay()) {
            return RouteTier::DerpRelay;
        }
    }
    return RouteTier::DirectP2P;
}

std::vector<EndpointCandidate> OrderEndpointCandidates(
    const sundeck::sync::SyncCredentials& credentials) {
    return OrderEndpointCandidates(credentials, std::nullopt);
}

std::vector<EndpointCandidate> OrderEndpointCandidates(
    const sundeck::sync::SyncCredentials& credentials,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot) {
    std::vector<EndpointCandidate> out;
    std::set<std::string> seen;

    if (credentials.network_profile) {
        for (const auto& lan : credentials.network_profile->lan_hosts) {
            AddUnique(out, seen, lan, "lan", RouteTier::Lan);
        }
    }

    if (IsLanIPv4Address(credentials.host)) {
        AddUnique(out, seen, credentials.host, "lan", RouteTier::Lan);
    }

    if (credentials.network_profile) {
        const auto& tsHostOpt = credentials.network_profile->tailscale_host;
        const bool hasTsHost = tsHostOpt.has_value() && !tsHostOpt->empty();
        std::optional<TailscalePeer> tsPeer;
        if (hasTsHost && tailscaleSnapshot.has_value()) {
            tsPeer = FindTailscalePeerByIp(*tailscaleSnapshot, *tsHostOpt);
        }
        const bool tsIsDerp = tsPeer.has_value() && tsPeer->IsDerpRelay();
        const std::string tsRelay = tsPeer.has_value() ? tsPeer->relay : std::string{};

        if (tsIsDerp) {
            for (const auto& v6 : credentials.network_profile->public_ipv6_hosts) {
                AddUnique(out, seen, v6, "remote", RouteTier::DirectP2P);
            }
            if (hasTsHost) {
                AddUnique(out, seen, *tsHostOpt, "remote", RouteTier::DerpRelay, tsRelay);
            }
        } else {
            if (hasTsHost) {
                AddUnique(out, seen, *tsHostOpt, "remote", RouteTier::DirectP2P, tsRelay);
            }
            for (const auto& v6 : credentials.network_profile->public_ipv6_hosts) {
                AddUnique(out, seen, v6, "remote", RouteTier::DirectP2P);
            }
        }
    }

    const auto fallbackTier = ClassifyEndpointTier(credentials.host, tailscaleSnapshot);
    const auto fallbackRoute = (fallbackTier == RouteTier::Lan) ? "lan" : "remote";
    std::string fallbackRelay;
    if (fallbackTier == RouteTier::DerpRelay && tailscaleSnapshot.has_value()) {
        if (const auto peer = FindTailscalePeerByIp(*tailscaleSnapshot, credentials.host)) {
            fallbackRelay = peer->relay;
        }
    }
    AddUnique(out, seen, credentials.host, fallbackRoute, fallbackTier, std::move(fallbackRelay));
    return out;
}

std::optional<EndpointCandidate> SelectStreamEndpoint(
    const sundeck::sync::SyncCredentials& credentials,
    const std::function<bool(const EndpointCandidate&)>& sunshineResponds) {
    return SelectStreamEndpoint(credentials, std::nullopt, sunshineResponds);
}

std::optional<EndpointCandidate> SelectStreamEndpoint(
    const sundeck::sync::SyncCredentials& credentials,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot,
    const std::function<bool(const EndpointCandidate&)>& sunshineResponds) {
    for (const auto& candidate : OrderEndpointCandidates(credentials, tailscaleSnapshot)) {
        if (sunshineResponds(candidate)) return candidate;
    }
    return std::nullopt;
}

}  // namespace sundeck::setup
