#pragma once

#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "setup/TailscaleStatusParser.hpp"
#include "sync/CredentialStore.hpp"

namespace sundeck::setup {

enum class RouteTier {
    Lan,
    DirectP2P,
    DerpRelay
};

struct EndpointCandidate {
    std::string host;
    std::string route;  // "lan" | "remote"
    RouteTier tier = RouteTier::Lan;
    std::string tailscale_relay;
};

[[nodiscard]] std::string RouteTierToString(RouteTier tier);
[[nodiscard]] bool IsTailscaleAddress(std::string_view host);
[[nodiscard]] bool IsLanIPv4Address(std::string_view host);
[[nodiscard]] bool IsIPv6Address(std::string_view host);
[[nodiscard]] RouteTier ClassifyEndpointTier(
    std::string_view host,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot = std::nullopt);

[[nodiscard]] std::vector<EndpointCandidate> OrderEndpointCandidates(
    const sundeck::sync::SyncCredentials& credentials);

[[nodiscard]] std::vector<EndpointCandidate> OrderEndpointCandidates(
    const sundeck::sync::SyncCredentials& credentials,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot);

[[nodiscard]] std::optional<EndpointCandidate> SelectStreamEndpoint(
    const sundeck::sync::SyncCredentials& credentials,
    const std::function<bool(const EndpointCandidate&)>& sunshineResponds);

[[nodiscard]] std::optional<EndpointCandidate> SelectStreamEndpoint(
    const sundeck::sync::SyncCredentials& credentials,
    const std::optional<TailscaleSnapshot>& tailscaleSnapshot,
    const std::function<bool(const EndpointCandidate&)>& sunshineResponds);

}  // namespace sundeck::setup
