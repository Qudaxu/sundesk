#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

#include "setup/EndpointSelector.hpp"

namespace sundeck::setup {

inline constexpr std::uint16_t kDefaultSunshineHttpPort = 47989;
inline constexpr int kTunnelPacketSizeBytes = 1024;

enum class QualityPreset {
    Office,
    Smooth
};

enum class RefreshRatePolicy {
    AutoHighRefresh,
    Lock60
};

struct MonitorMetrics {
    int width = 1920;
    int height = 1080;
    int refresh_hz = 60;
    int max_refresh_hz = 60;
};

struct GpuDecodeCapability {
    bool hevc_hw_decode = false;
    bool hevc_444_hw_decode = false;
    std::string adapter_name;
    std::string detail;
};

struct StreamPresetOptions {
    QualityPreset quality = QualityPreset::Office;
    RefreshRatePolicy refresh_policy = RefreshRatePolicy::AutoHighRefresh;
    bool vsync_override = false;
    bool frame_pacing_override = false;
    bool capture_sys_keys_always = false;
};

struct MoonlightTargetSettings {
    int window_mode = 1;       // 1 = Borderless Fullscreen (WM_FULLSCREEN_DESKTOP)
    int capture_sys_keys = 1;  // 1 = CSK_AUTO (Fullscreen), 2 = CSK_ALWAYS
    bool abs_mouse_mode = true;
    bool vsync = false;
    bool frame_pacing = false;
    int fps = 60;
    int width = 1920;
    int height = 1080;
    bool yuv444 = false;
    int bitrate_kbps = 20000;
    bool yuv444_degraded_to_420 = false;
    int packet_size = 0;
};

using RegistryValue = std::variant<std::string, std::uint32_t>;
using RegistrySnapshot = std::map<std::string, RegistryValue>;

struct RegistryChange {
    std::string key;
    std::optional<RegistryValue> before;
    RegistryValue after;
};

[[nodiscard]] std::string QualityPresetToString(QualityPreset preset);
[[nodiscard]] QualityPreset QualityPresetFromString(std::string_view value);
[[nodiscard]] std::string RefreshPolicyToString(RefreshRatePolicy policy);
[[nodiscard]] RefreshRatePolicy RefreshPolicyFromString(std::string_view value);

[[nodiscard]] MoonlightTargetSettings ComputeMoonlightTargetSettings(
    const MonitorMetrics& monitor,
    const StreamPresetOptions& options,
    const GpuDecodeCapability& gpu,
    bool isLanConnection);

[[nodiscard]] MoonlightTargetSettings ComputeMoonlightTargetSettings(
    const MonitorMetrics& monitor,
    const StreamPresetOptions& options,
    const GpuDecodeCapability& gpu,
    RouteTier routeTier);

[[nodiscard]] RegistrySnapshot TargetRegistryValues(const MoonlightTargetSettings& settings);
[[nodiscard]] std::vector<RegistryChange> ComputeRegistryDiff(
    const RegistrySnapshot& existing,
    const RegistrySnapshot& target);

struct RegistryBackupDocument {
    RegistrySnapshot entries;
    std::map<std::string, RegistrySnapshot> host_entries;
};

[[nodiscard]] std::string SerializeRegistryBackupJson(const RegistrySnapshot& snapshot);
[[nodiscard]] RegistrySnapshot DeserializeRegistryBackupJson(std::string_view jsonText);
[[nodiscard]] std::string SerializeRegistryBackupDocument(const RegistryBackupDocument& doc);
[[nodiscard]] RegistryBackupDocument DeserializeRegistryBackupDocument(std::string_view jsonText);

[[nodiscard]] std::optional<std::string> ParseSunshineServerInfoUniqueId(std::string_view xml);
[[nodiscard]] std::string NormalizeUuidForMatch(std::string_view uuid);
[[nodiscard]] std::string FormatWinHttpHost(std::string_view host);
[[nodiscard]] const std::vector<std::string>& AllowedHostRoamingKeys();
[[nodiscard]] RegistrySnapshot FilterSafeHostBackupValues(const RegistrySnapshot& rawValues);
[[nodiscard]] RegistrySnapshot ComputeHostRoamingPatch(
    const std::string& host,
    bool isLan,
    std::uint16_t port = kDefaultSunshineHttpPort);
[[nodiscard]] std::optional<std::string> FindMatchingHostSubkey(
    const std::map<std::string, RegistrySnapshot>& hostSnapshots,
    std::string_view uniqueId);

[[nodiscard]] bool IsSafeCliHost(std::string_view host);
[[nodiscard]] bool IsSafeCliAppName(std::string_view appName);

[[nodiscard]] std::vector<std::string> BuildMoonlightStreamArgs(
    const std::string& host,
    const std::string& appName,
    const MoonlightTargetSettings& settings);

[[nodiscard]] std::vector<std::string> BuildMoonlightPairArgs(
    const std::string& host, const std::string& pin);
[[nodiscard]] std::vector<std::string> BuildMoonlightListArgs(const std::string& host);

}  // namespace sundeck::setup
