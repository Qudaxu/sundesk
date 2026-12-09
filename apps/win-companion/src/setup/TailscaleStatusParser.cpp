#include "setup/TailscaleStatusParser.hpp"

#include <algorithm>
#include <cctype>

#include <nlohmann/json.hpp>

namespace sundeck::setup {
namespace {

std::string TrimAscii(std::string_view raw) {
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front()))) {
        raw.remove_prefix(1);
    }
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back()))) {
        raw.remove_suffix(1);
    }
    return std::string(raw);
}

std::string NormalizeIpForMatch(std::string_view raw) {
    auto cleaned = TrimAscii(raw);
    if (cleaned.size() >= 2 && cleaned.front() == '[' && cleaned.back() == ']') {
        cleaned = cleaned.substr(1, cleaned.size() - 2);
    }
    for (char& ch : cleaned) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    }
    return cleaned;
}

bool IsMacOSString(std::string_view os) {
    std::string lower;
    lower.reserve(os.size());
    for (char c : os) {
        lower.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
    }
    return lower == "macos" || lower == "darwin" || lower == "mac os x";
}

std::vector<std::string> ExtractStringList(const nlohmann::json& obj, const char* key) {
    std::vector<std::string> out;
    if (!obj.contains(key) || !obj.at(key).is_array()) return out;
    for (const auto& item : obj.at(key)) {
        if (item.is_string()) {
            const auto val = item.get<std::string>();
            if (!val.empty()) out.push_back(val);
        }
    }
    return out;
}

}  // namespace

TailscaleSnapshot ParseTailscaleStatusJson(std::string_view jsonText) {
    TailscaleSnapshot snap;
    snap.installed = true;

    const auto root = nlohmann::json::parse(jsonText, nullptr, false);
    if (root.is_discarded() || !root.is_object()) {
        snap.backend_state = "ParseError";
        return snap;
    }

    if (root.contains("BackendState") && root.at("BackendState").is_string()) {
        snap.backend_state = root.at("BackendState").get<std::string>();
    }
    snap.logged_in = (snap.backend_state == "Running");

    if (root.contains("Self") && root.at("Self").is_object()) {
        snap.self_ips = ExtractStringList(root.at("Self"), "TailscaleIPs");
    }

    if (root.contains("Peer") && root.at("Peer").is_object()) {
        for (auto it = root.at("Peer").begin(); it != root.at("Peer").end(); ++it) {
            const auto& peerJson = it.value();
            if (!peerJson.is_object()) continue;
            const auto os = peerJson.contains("OS") && peerJson.at("OS").is_string()
                ? peerJson.at("OS").get<std::string>()
                : std::string{};
            if (!IsMacOSString(os)) continue;

            TailscalePeer peer;
            peer.os = os;
            if (peerJson.contains("HostName") && peerJson.at("HostName").is_string()) {
                peer.host_name = peerJson.at("HostName").get<std::string>();
            }
            if (peerJson.contains("DNSName") && peerJson.at("DNSName").is_string()) {
                peer.dns_name = peerJson.at("DNSName").get<std::string>();
            }
            if (peerJson.contains("Online") && peerJson.at("Online").is_boolean()) {
                peer.online = peerJson.at("Online").get<bool>();
            }
            if (peerJson.contains("Active") && peerJson.at("Active").is_boolean()) {
                peer.active = peerJson.at("Active").get<bool>();
            }
            if (peerJson.contains("CurAddr") && peerJson.at("CurAddr").is_string()) {
                peer.cur_addr = TrimAscii(peerJson.at("CurAddr").get<std::string>());
            }
            if (peerJson.contains("Relay") && peerJson.at("Relay").is_string()) {
                peer.relay = TrimAscii(peerJson.at("Relay").get<std::string>());
            }
            peer.tailscale_ips = ExtractStringList(peerJson, "TailscaleIPs");
            if (!peer.tailscale_ips.empty()) {
                snap.mac_peers.push_back(std::move(peer));
            }
        }
    }

    return snap;
}

TailscaleMacEvaluation EvaluateTailscaleThreeState(
    const TailscaleSnapshot& snapshot,
    const std::optional<std::string>& reachableMacIp,
    const std::optional<std::string>& reachableMacName) {
    TailscaleMacEvaluation eval;
    if (!snapshot.installed) {
        eval.state = TailscaleThreeState::NotInstalled;
        return eval;
    }
    if (!snapshot.logged_in) {
        eval.state = TailscaleThreeState::NeedsLogin;
        return eval;
    }
    if (reachableMacIp && !reachableMacIp->empty()) {
        eval.state = TailscaleThreeState::FoundMacSunDeckOnline;
        eval.matched_host = reachableMacIp;
        eval.matched_name = reachableMacName;
        return eval;
    }
    if (!snapshot.mac_peers.empty()) {
        eval.state = TailscaleThreeState::MacFoundSunDeckOffline;
        eval.matched_host = snapshot.mac_peers.front().tailscale_ips.front();
        eval.matched_name = snapshot.mac_peers.front().host_name;
        return eval;
    }
    eval.state = TailscaleThreeState::NoMacInTailnet;
    return eval;
}

std::optional<TailscalePeer> FindTailscalePeerByIp(
    const TailscaleSnapshot& snapshot,
    std::string_view ip) {
    const auto target = NormalizeIpForMatch(ip);
    if (target.empty()) return std::nullopt;
    for (const auto& peer : snapshot.mac_peers) {
        for (const auto& candidate : peer.tailscale_ips) {
            if (NormalizeIpForMatch(candidate) == target) {
                return peer;
            }
        }
    }
    return std::nullopt;
}

}  // namespace sundeck::setup
