#include "setup/MoonlightPresetLogic.hpp"

#include <algorithm>
#include <cctype>
#include <regex>
#include <stdexcept>

#include <nlohmann/json.hpp>

namespace sundeck::setup {
namespace {

const char* BoolText(bool value) {
    return value ? "true" : "false";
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
    MoonlightTargetSettings out;
    out.window_mode = 1;  // WM_FULLSCREEN_DESKTOP (Borderless Fullscreen)
    out.capture_sys_keys = options.capture_sys_keys_always ? 2 : 1;
    out.abs_mouse_mode = true;
    out.vsync = options.vsync_override;
    out.frame_pacing = options.frame_pacing_override;
    out.width = std::clamp(monitor.width, 640, 7680);
    out.height = std::clamp(monitor.height, 480, 4320);

    const int nativeHz = std::clamp(monitor.refresh_hz, 30, 240);
    if (options.refresh_policy == RefreshRatePolicy::Lock60) {
        out.fps = std::min(nativeHz, 60);
    } else if (nativeHz >= 120 && isLanConnection) {
        out.fps = 120;
    } else if (nativeHz >= 120) {
        // Over WAN/Tailscale, cap default to 60fps to avoid excessive congestion unless LAN.
        out.fps = 60;
    } else {
        out.fps = nativeHz;
    }

    if (options.quality == QualityPreset::Office) {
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
    snap["absmousemode"] = std::string(BoolText(settings.abs_mouse_mode));
    snap["vsync"] = std::string(BoolText(settings.vsync));
    snap["framepacing"] = std::string(BoolText(settings.frame_pacing));
    snap["fps"] = static_cast<std::uint32_t>(settings.fps);
    snap["width"] = static_cast<std::uint32_t>(settings.width);
    snap["height"] = static_cast<std::uint32_t>(settings.height);
    snap["yuv444"] = std::string(BoolText(settings.yuv444));
    snap["bitrate"] = static_cast<std::uint32_t>(settings.bitrate_kbps);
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
    nlohmann::json entries = nlohmann::json::object();
    for (const auto& [key, value] : snapshot) {
        if (const auto* str = std::get_if<std::string>(&value)) {
            entries[key] = {{"type", "sz"}, {"value", *str}};
        } else if (const auto* num = std::get_if<std::uint32_t>(&value)) {
            entries[key] = {{"type", "dword"}, {"value", *num}};
        }
    }
    nlohmann::json root = {
        {"version", 1},
        {"entries", std::move(entries)}
    };
    return root.dump(2);
}

RegistrySnapshot DeserializeRegistryBackupJson(std::string_view jsonText) {
    const auto root = nlohmann::json::parse(jsonText);
    if (!root.is_object() || !root.contains("entries") || !root.at("entries").is_object()) {
        throw std::invalid_argument("invalid moonlight registry backup JSON");
    }
    RegistrySnapshot snap;
    for (auto it = root.at("entries").begin(); it != root.at("entries").end(); ++it) {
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
        "--fps",
        std::to_string(std::clamp(settings.fps, 30, 240)),
        "--bitrate",
        std::to_string(std::clamp(settings.bitrate_kbps, 1000, 500000)),
        host,
        appName
    };
}

std::vector<std::string> BuildMoonlightPairArgs(const std::string& host) {
    if (!IsSafeCliHost(host)) {
        throw std::invalid_argument("unsafe host for Moonlight pair CLI");
    }
    return {"pair", host};
}

std::optional<std::string> ExtractMoonlightFourDigitPin(std::string_view output) {
    const std::string text(output);
    static const std::regex pinContextRegex(
        R"((?:pin|PIN)[^\d]{0,24}(\d{4})\b)",
        std::regex_constants::optimize);
    std::smatch match;
    if (std::regex_search(text, match, pinContextRegex) && match.size() >= 2) {
        return match[1].str();
    }
    static const std::regex standaloneRegex(R"(\b(\d{4})\b)", std::regex_constants::optimize);
    if (std::regex_search(text, match, standaloneRegex) && match.size() >= 2) {
        return match[1].str();
    }
    return std::nullopt;
}

}  // namespace sundeck::setup
