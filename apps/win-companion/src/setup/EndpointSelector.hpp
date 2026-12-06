#pragma once

#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "sync/CredentialStore.hpp"

namespace sundeck::setup {

struct EndpointCandidate {
    std::string host;
    std::string route;  // "lan" | "remote"
};

[[nodiscard]] bool IsTailscaleAddress(std::string_view host);
[[nodiscard]] bool IsLanIPv4Address(std::string_view host);

[[nodiscard]] std::vector<EndpointCandidate> OrderEndpointCandidates(
    const sundeck::sync::SyncCredentials& credentials);

[[nodiscard]] std::optional<EndpointCandidate> SelectStreamEndpoint(
    const sundeck::sync::SyncCredentials& credentials,
    const std::function<bool(const EndpointCandidate&)>& sunshineResponds);

}  // namespace sundeck::setup
