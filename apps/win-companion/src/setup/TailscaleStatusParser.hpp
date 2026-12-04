#pragma once

#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace sundeck::setup {

struct TailscalePeer {
    std::string host_name;
    std::string dns_name;
    std::string os;
    std::vector<std::string> tailscale_ips;
    bool online = false;
};

struct TailscaleSnapshot {
    bool installed = false;
    bool logged_in = false;
    std::string backend_state;
    std::vector<std::string> self_ips;
    std::vector<TailscalePeer> mac_peers;
};

enum class TailscaleThreeState {
    NotInstalled,
    NeedsLogin,
    FoundMacSunDeckOnline,
    MacFoundSunDeckOffline,
    NoMacInTailnet
};

struct TailscaleMacEvaluation {
    TailscaleThreeState state = TailscaleThreeState::NotInstalled;
    std::optional<std::string> matched_host;
    std::optional<std::string> matched_name;
};

[[nodiscard]] TailscaleSnapshot ParseTailscaleStatusJson(std::string_view jsonText);

[[nodiscard]] TailscaleMacEvaluation EvaluateTailscaleThreeState(
    const TailscaleSnapshot& snapshot,
    const std::optional<std::string>& reachableMacIp,
    const std::optional<std::string>& reachableMacName);

}  // namespace sundeck::setup
