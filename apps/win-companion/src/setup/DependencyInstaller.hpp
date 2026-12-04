#pragma once

#include <filesystem>
#include <optional>
#include <string>

#include "setup/TailscaleStatusParser.hpp"

namespace sundeck::setup {

enum class InstallOutcomeKind {
    AlreadyInstalled,
    WingetInstalled,
    InstallerLaunched,
    FallbackBrowser
};

struct DependencyInstallOutcome {
    InstallOutcomeKind kind = InstallOutcomeKind::FallbackBrowser;
    std::string detail;
    std::string fallback_url;
};

class DependencyInstaller {
public:
    static constexpr const char* kMoonlightReleasesWeb =
        "https://github.com/moonlight-stream/moonlight-qt/releases/latest";
    static constexpr const char* kTailscaleDownloadWeb =
        "https://tailscale.com/download/windows";

    [[nodiscard]] static DependencyInstallOutcome InstallMoonlight();
    [[nodiscard]] static std::optional<std::filesystem::path> DetectTailscaleExecutable();
    [[nodiscard]] static TailscaleSnapshot QueryTailscaleStatus();
    [[nodiscard]] static DependencyInstallOutcome InstallOrLaunchTailscale();
    static void OpenExternalUrl(const std::string& url);
};

}  // namespace sundeck::setup
