#pragma once

#include <filesystem>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "setup/MoonlightPresetLogic.hpp"

namespace sundeck::setup {

inline constexpr wchar_t kDefaultMoonlightRegistrySubkey[] =
    L"Software\\Moonlight Game Streaming Project\\Moonlight";

class IRegistryStore {
public:
    virtual ~IRegistryStore() = default;
    [[nodiscard]] virtual RegistrySnapshot ReadAll() const = 0;
    virtual void WriteAll(const RegistrySnapshot& values) = 0;
    virtual void DeleteKeys(const std::vector<std::string>& keys) = 0;
    [[nodiscard]] virtual std::vector<std::string> ListSubkeys(
        const std::string& relativeSubkey) const = 0;
    [[nodiscard]] virtual RegistrySnapshot ReadSubkeyValues(
        const std::string& relativeSubkey,
        const std::vector<std::string>& valueNames) const = 0;
    virtual void WriteSubkeyValues(
        const std::string& relativeSubkey,
        const RegistrySnapshot& values) = 0;
    virtual void DeleteSubkeyValues(
        const std::string& relativeSubkey,
        const std::vector<std::string>& valueNames) = 0;
};

class Win32HkcuRegistryStore final : public IRegistryStore {
public:
    explicit Win32HkcuRegistryStore(std::wstring subkey = kDefaultMoonlightRegistrySubkey);

    [[nodiscard]] RegistrySnapshot ReadAll() const override;
    void WriteAll(const RegistrySnapshot& values) override;
    void DeleteKeys(const std::vector<std::string>& keys) override;
    [[nodiscard]] std::vector<std::string> ListSubkeys(
        const std::string& relativeSubkey) const override;
    [[nodiscard]] RegistrySnapshot ReadSubkeyValues(
        const std::string& relativeSubkey,
        const std::vector<std::string>& valueNames) const override;
    void WriteSubkeyValues(
        const std::string& relativeSubkey,
        const RegistrySnapshot& values) override;
    void DeleteSubkeyValues(
        const std::string& relativeSubkey,
        const std::vector<std::string>& valueNames) override;

private:
    std::wstring subkey_;
};

struct SunshineProbeResult {
    bool reachable = false;
    std::string unique_id;
};

struct HostRoamingUpdateResult {
    bool matched = false;
    bool updated = false;
    bool backup_updated = false;
    std::string matched_subkey;
    std::size_t changed_count = 0;
};

struct ApplyPresetResult {
    bool backup_created = false;
    std::size_t changed_count = 0;
    MoonlightTargetSettings settings;
};

struct MoonlightPairOutcome {
    bool ok = false;
    bool already_paired = false;
    std::string message;
};

class MoonlightConfigurator {
public:
    MoonlightConfigurator(std::unique_ptr<IRegistryStore> registryStore,
                          std::filesystem::path backupFilePath);

    [[nodiscard]] static MoonlightConfigurator Default();
    [[nodiscard]] static MonitorMetrics ReadPrimaryMonitorMetrics();

    [[nodiscard]] bool HasBackup() const;
    bool EnsureBackupExists();
    ApplyPresetResult ApplyPreset(const MonitorMetrics& monitor,
                                  const StreamPresetOptions& options,
                                  const GpuDecodeCapability& gpu,
                                  bool isLanConnection);
    ApplyPresetResult ApplyPreset(const MonitorMetrics& monitor,
                                  const StreamPresetOptions& options,
                                  const GpuDecodeCapability& gpu,
                                  RouteTier routeTier);
    HostRoamingUpdateResult UpdateHostAddressByUuid(
        const std::string& uniqueId,
        const std::string& host,
        bool isLan,
        std::uint16_t port = kDefaultSunshineHttpPort);
    bool RestoreBackup();

    [[nodiscard]] static SunshineProbeResult ProbeSunshineServerInfo(
        const std::string& host,
        int timeoutMs);
    [[nodiscard]] static bool ProbeSunshine(const std::string& host, int timeoutMs);
    [[nodiscard]] static bool LaunchMoonlightStream(
        const std::filesystem::path& moonlightExe,
        const std::string& host,
        const std::string& appName,
        const MoonlightTargetSettings& settings,
        std::string* errorMessage = nullptr, unsigned long* processId = nullptr);

    [[nodiscard]] static MoonlightPairOutcome PairMoonlightWithSunshine(
        const std::filesystem::path& moonlightExe,
        const std::string& host,
        bool isLanConnection,
        const std::function<bool(const std::string& pin, std::string& errOut)>& submitPin);

    [[nodiscard]] static bool ReconnectMoonlight(
        const std::filesystem::path& moonlightExe,
        const std::string& host,
        const std::string& appName,
        const MoonlightTargetSettings& settings,
        const std::function<void()>& disconnectFn,
        const std::function<bool()>& isWindowOpenFn,
        std::string* errorMessage = nullptr);

private:
    std::unique_ptr<IRegistryStore> registryStore_;
    std::filesystem::path backupFilePath_;
};

}  // namespace sundeck::setup
