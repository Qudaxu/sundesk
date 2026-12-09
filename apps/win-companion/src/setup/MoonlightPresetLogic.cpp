#include "setup/MoonlightPresetLogic.hpp"

#include <algorithm>
#include <cctype>
#include <stdexcept>

#include <nlohmann/json.hpp>

namespace sundeck::setup {
namespace {

const char* BoolText(bool value) {
    return value ? "true" : "false";
}

std::string StripHostBrackets(std::string_view raw) {
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front()))) raw.remove_prefix(1);
    while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back()))) raw.remove_suffix(1);
    if (raw.size() >= 2 && raw.front() == '[' && raw.back() == ']') {
        return std::string(raw.substr(1, raw.size() - 2));
    }
    return std::string(raw);
}

nlohmann::json SerializeSnapshotEntries(const RegistrySnapshot& snapshot) {
    nlohmann::json entries = nlohmann::json::object();
    for (const auto& [key, value] : snapshot) {
        if (const auto* str = std::get_if<std::string>(&value)) {
            entries[key] = {{"type", "sz"}, {"value", *str}};
        } else if (const auto* num = std::get_if<std::uint32_t>(&value)) {
            entries[key] = {{"type", "dword"}, {"value", *num}};
        }
    }
    return entries;
}

RegistrySnapshot DeserializeSnapshotEntries(const nlohmann::json& entriesObj) {
    RegistrySnapshot snap;
    for (auto it = entriesObj.begin(); it != entriesObj.end(); ++it) {
        const auto& entry = it.value();
        if (!entry.is_object() || !entry.contains("type") || !entry.contains("value")) {
            throw std::invalid_argument("invalid registry backup entry");
        }
        const auto type = entry.at("type").get<std::string>();
        if (type == "sz") {
            snap[it.key()] = entry.at("value").get<std::string>();
        } else if (type == "dword") {
            snap[it.key()] = entry.at("value").get<std::uint32_t>();
        } else {
            throw std::invalid_argument("unsupported registry backup value type");
        }
    }
    return snap;
}

}  // namespace

std::string QualityPresetToString(QualityPreset preset) {
    return preset == QualityPreset::Smooth ? "smooth" : "office";
}

QualityPreset QualityPresetFromString(std::string_view value) {
    if (value == "smooth") return QualityPreset::Smooth;
    return QualityPreset::Office;
}

std::string RefreshPolicyToString(RefreshRatePolicy policy) {
    return policy == RefreshRatePolicy::Lock60 ? "lock_60" : "auto_high";
}

RefreshRatePolicy RefreshPolicyFromString(std::string_view value) {
    if (value == "lock_60") return RefreshRatePolicy::Lock60;
    return RefreshRatePolicy::AutoHighRefresh;
}

MoonlightTargetSettings ComputeMoonlightTargetSettings(
    const MonitorMetrics& monitor,
    const StreamPresetOptions& options,
    const GpuDecodeCapability& gpu,
    bool isLanConnection) {
    return ComputeMoonlightTargetSettings(
        monitor,
        options,
        gpu,
        isLanConnection ? RouteTier::Lan : RouteTier::DirectP2P);
}

MoonlightTargetSettings ComputeMoonlightTargetSettings(
    const MonitorMetrics& monitor,
    const StreamPresetOptions& options,
    const GpuDecodeCapability& gpu,
    RouteTier routeTier) {
    const bool isLanConnection = (routeTier == RouteTier::Lan);
    const bool isDerpRelay = (routeTier == RouteTier::DerpRelay);

    MoonlightTargetSettings out;
    out.window_mode = 1;  // WM_FULLSCREEN_DESKTOP (Borderless Fullscreen)
    out.capture_sys_keys = options.capture_sys_keys_always ? 2 : 1;
    out.abs_mouse_mode = true;
    out.vsync = options.vsync_override;
    out.frame_pacing = options.frame_pacing_override;
    out.width = std::clamp(monitor.width, 640, 7680);
    out.height = std::clamp(monitor.height, 480, 4320);
    out.packet_size = isLanConnection ? 0 : kTunnelPacketSizeBytes;

    const int nativeHz = std::clamp(monitor.refresh_hz, 30, 240);
    if (options.refresh_policy == RefreshRatePolicy::Lock60) {
        out.fps = std::min(nativeHz, 60);
    } else if (nativeHz >= 120 && isLanConnection) {
        out.fps = 120;
    } else if (nativeHz >= 120 || isDerpRelay) {
        // Over WAN/Tailscale/DERP, cap default to 60fps to avoid excessive congestion.
        out.fps = std::min(nativeHz, 60);
    } else {
        out.fps = nativeHz;
    }

    if (isDerpRelay) {
        // Weak-network DERP tier: drop 4:4:4 chroma overhead and cap bitrate conservatively.
        out.yuv444 = false;
        out.yuv444_degraded_to_420 = false;
        out.bitrate_kbps = (options.quality == QualityPreset::Office) ? 8000 : 6000;
    } else if (options.quality == QualityPreset::Office) {
        if (gpu.hevc_444_hw_decode) {
            out.yuv444 = true;
            out.yuv444_degraded_to_420 = false;
            out.bitrate_kbps = isLanConnection ? 50000 : 20000;
        } else {
            // Safe hardware-decode downgrade: keep crisp high bitrate 4:2:0 rather than CPU 4:4:4.
            out.yuv444 = false;
            out.yuv444_degraded_to_420 = true;
            out.bitrate_kbps = isLanConnection ? 40000 : 18000;
        }
    } else {
        out.yuv444 = false;
        out.yuv444_degraded_to_420 = false;
        out.bitrate_kbps = isLanConnection ? 20000 : 10000;
    }

    return out;
}

RegistrySnapshot TargetRegistryValues(const MoonlightTargetSettings& settings) {
    // Qt QSettings stores booleans as REG_SZ ("true"/"false") and ints as REG_DWORD.
    RegistrySnapshot snap;
    snap["windowmode"] = static_cast<std::uint32_t>(settings.window_mode);
    snap["capturesyskeys"] = static_cast<std::uint32_t>(settings.capture_sys_keys);
    snap["mouseacceleration"] = std::string(BoolText(!settings.abs_mouse_mode));
    snap["vsync"] = std::string(BoolText(settings.vsync));
    snap["framepacing"] = std::string(BoolText(settings.frame_pacing));
    snap["fps"] = static_cast<std::uint32_t>(settings.fps);
    snap["width"] = static_cast<std::uint32_t>(settings.width);
    snap["height"] = static_cast<std::uint32_t>(settings.height);
    snap["yuv444"] = std::string(BoolText(settings.yuv444));
    snap["bitrate"] = static_cast<std::uint32_t>(settings.bitrate_kbps);
    snap["packetsize"] = static_cast<std::uint32_t>(settings.packet_size);
    return snap;
}

std::vector<RegistryChange> ComputeRegistryDiff(
    const RegistrySnapshot& existing,
    const RegistrySnapshot& target) {
    std::vector<RegistryChange> changes;
    for (const auto& [key, desiredVal] : target) {
        const auto it = existing.find(key);
        if (it == existing.end()) {
            changes.push_back(RegistryChange{key, std::nullopt, desiredVal});
        } else if (it->second != desiredVal) {
            changes.push_back(RegistryChange{key, it->second, desiredVal});
        }
    }
    return changes;
}

std::string SerializeRegistryBackupJson(const RegistrySnapshot& snapshot) {
    nlohmann::json root = {
        {"version", 1},
        {"entries", SerializeSnapshotEntries(snapshot)}
    };
    return root.dump(2);
}

RegistrySnapshot DeserializeRegistryBackupJson(std::string_view jsonText) {
    return DeserializeRegistryBackupDocument(jsonText).entries;
}

std::string SerializeRegistryBackupDocument(const RegistryBackupDocument& doc) {
    nlohmann::json hostEntries = nlohmann::json::object();
    for (const auto& [subkey, values] : doc.host_entries) {
        const auto safe = FilterSafeHostBackupValues(values);
        hostEntries[subkey] = SerializeSnapshotEntries(safe);
    }
    nlohmann::json root = {
        {"version", 2},
        {"entries", SerializeSnapshotEntries(doc.entries)},
        {"host_entries", std::move(hostEntries)}
    };
    return root.dump(2);
}

RegistryBackupDocument DeserializeRegistryBackupDocument(std::string_view jsonText) {
    const auto root = nlohmann::json::parse(jsonText);
    if (!root.is_object() || !root.contains("entries") || !root.at("entries").is_object()) {
        throw std::invalid_argument("invalid moonlight registry backup JSON");
    }
    RegistryBackupDocument doc;
    doc.entries = DeserializeSnapshotEntries(root.at("entries"));
    if (root.contains("host_entries") && root.at("host_entries").is_object()) {
        for (auto it = root.at("host_entries").begin(); it != root.at("host_entries").end(); ++it) {
            if (!it.value().is_object()) {
                throw std::invalid_argument("invalid host registry backup entry");
            }
            doc.host_entries[it.key()] = FilterSafeHostBackupValues(DeserializeSnapshotEntries(it.value()));
        }
    }
    return doc;
}

std::optional<std::string> ParseSunshineServerInfoUniqueId(std::string_view xml) {
    if (xml.find("<root status_code=\"200\"") == std::string_view::npos ||
        xml.find("</appversion>") == std::string_view::npos) {
        return std::nullopt;
    }
    constexpr std::string_view kOpenTag = "<uniqueid>";
    constexpr std::string_view kCloseTag = "</uniqueid>";
    const auto openPos = xml.find(kOpenTag);
    if (openPos == std::string_view::npos) return std::nullopt;
    const auto valStart = openPos + kOpenTag.size();
    const auto closePos = xml.find(kCloseTag, valStart);
    if (closePos == std::string_view::npos) return std::nullopt;

    auto uid = xml.substr(valStart, closePos - valStart);
    while (!uid.empty() && std::isspace(static_cast<unsigned char>(uid.front()))) uid.remove_prefix(1);
    while (!uid.empty() && std::isspace(static_cast<unsigned char>(uid.back()))) uid.remove_suffix(1);
    if (uid.empty() || uid.size() > 128) return std::nullopt;
    return std::string(uid);
}

std::string NormalizeUuidForMatch(std::string_view uuid) {
    while (!uuid.empty() && std::isspace(static_cast<unsigned char>(uuid.front()))) uuid.remove_prefix(1);
    while (!uuid.empty() && std::isspace(static_cast<unsigned char>(uuid.back()))) uuid.remove_suffix(1);
    std::string out;
    out.reserve(uuid.size());
    for (char ch : uuid) {
        out.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(ch))));
    }
    return out;
}

std::string FormatWinHttpHost(std::string_view host) {
    const auto clean = StripHostBrackets(host);
    if (clean.find(':') != std::string::npos) {
        return "[" + clean + "]";
    }
    return clean;
}

const std::vector<std::string>& AllowedHostRoamingKeys() {
    static const std::vector<std::string> kKeys = {
        "localaddress",
        "localport",
        "manualaddress",
        "manualport",
        "ipv6address",
        "ipv6port"
    };
    return kKeys;
}

RegistrySnapshot FilterSafeHostBackupValues(const RegistrySnapshot& rawValues) {
    RegistrySnapshot safe;
    for (const auto& allowedKey : AllowedHostRoamingKeys()) {
        if (const auto it = rawValues.find(allowedKey); it != rawValues.end()) {
            safe.emplace(it->first, it->second);
        }
    }
    return safe;
}

RegistrySnapshot ComputeHostRoamingPatch(
    const std::string& host,
    bool isLan,
    std::uint16_t port) {
    const auto clean = StripHostBrackets(host);
    if (!IsSafeCliHost(clean)) {
        throw std::invalid_argument("unsafe host for Moonlight registry roaming");
    }
    const auto portVal = static_cast<std::uint32_t>(port);
    RegistrySnapshot patch;
    if (IsIPv6Address(clean)) {
        patch["ipv6address"] = clean;
        patch["ipv6port"] = portVal;
        patch["manualaddress"] = clean;
        patch["manualport"] = portVal;
    } else if (isLan || IsLanIPv4Address(clean)) {
        patch["localaddress"] = clean;
        patch["localport"] = portVal;
        patch["manualaddress"] = clean;
        patch["manualport"] = portVal;
    } else {
        patch["manualaddress"] = clean;
        patch["manualport"] = portVal;
    }
    return patch;
}

std::optional<std::string> FindMatchingHostSubkey(
    const std::map<std::string, RegistrySnapshot>& hostSnapshots,
    std::string_view uniqueId) {
    const auto target = NormalizeUuidForMatch(uniqueId);
    if (target.empty()) return std::nullopt;
    for (const auto& [subkey, values] : hostSnapshots) {
        const auto it = values.find("uuid");
        if (it == values.end()) continue;
        if (const auto* uuidStr = std::get_if<std::string>(&it->second)) {
            if (NormalizeUuidForMatch(*uuidStr) == target) {
                return subkey;
            }
        }
    }
    return std::nullopt;
}

bool IsSafeCliHost(std::string_view host) {
    if (host.empty() || host.size() > 255) return false;
    for (unsigned char c : host) {
        if (c <= 0x20 || c == 0x7F) return false;
        if (c == '"' || c == '\'' || c == '&' || c == '|' || c == ';' ||
            c == '<' || c == '>' || c == '`' || c == '$' || c == '\\') {
            return false;
        }
    }
    return true;
}

bool IsSafeCliAppName(std::string_view appName) {
    if (appName.empty() || appName.size() > 128) return false;
    for (unsigned char c : appName) {
        if (c < 0x20 || c == 0x7F) return false;
        if (c == '"' || c == '`' || c == '$') return false;
    }
    return true;
}

std::vector<std::string> BuildMoonlightStreamArgs(
    const std::string& host,
    const std::string& appName,
    const MoonlightTargetSettings& settings) {
    if (!IsSafeCliHost(host)) {
        throw std::invalid_argument("unsafe host for Moonlight CLI");
    }
    if (!IsSafeCliAppName(appName)) {
        throw std::invalid_argument("unsafe app name for Moonlight CLI");
    }
    return {
        "stream",
        "--display-mode",
        "borderless",
        "--absolute-mouse",
        "--fps",
        std::to_string(std::clamp(settings.fps, 30, 240)),
        "--bitrate",
        std::to_string(std::clamp(settings.bitrate_kbps, 1000, 500000)),
        host,
        appName
    };
}

std::vector<std::string> BuildMoonlightPairArgs(const std::string& host, const std::string& pin) {
    if (!IsSafeCliHost(host)) {
        throw std::invalid_argument("unsafe host for Moonlight pair CLI");
    }
    if (pin.size() != 4 || !std::all_of(pin.begin(), pin.end(), [](char c) { return c >= '0' && c <= '9'; })) {
        throw std::invalid_argument("invalid PIN for Moonlight pair CLI");
    }
    return {"pair", "--pin", pin, host};
}

std::vector<std::string> BuildMoonlightListArgs(const std::string& host) {
    if (!IsSafeCliHost(host)) {
        throw std::invalid_argument("unsafe host for Moonlight list CLI");
    }
    return {"list", host};
}

}  // namespace sundeck::setup
