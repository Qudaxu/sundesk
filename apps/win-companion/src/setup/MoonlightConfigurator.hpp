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
};

class Win32HkcuRegistryStore final : public IRegistryStore {
public:
    explicit Win32HkcuRegistryStore(std::wstring subkey = kDefaultMoonlightRegistrySubkey);

    [[nodiscard]] RegistrySnapshot ReadAll() const override;
    void WriteAll(const RegistrySnapshot& values) override;
    void DeleteKeys(const std::vector<std::string>& keys) override;

private:
    std::wstring subkey_;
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
    bool RestoreBackup();

    [[nodiscard]] static bool ProbeSunshine(const std::string& host, int timeoutMs);
    [[nodiscard]] static bool LaunchMoonlightStream(
        const std::filesystem::path& moonlightExe,
        const std::string& host,
        const std::string& appName,
        const MoonlightTargetSettings& settings,
        std::string* errorMessage = nullptr);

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
