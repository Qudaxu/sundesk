// Read-only Moonlight window locator and standard Win32 window state
// controller. Strictly no hooks, no SendInput, and no window subclassing.
#pragma once

#include <filesystem>
#include <optional>

#include <windows.h>

#include "ui/FloatingDockLayout.hpp"

namespace sundeck::win {

struct MoonlightWindowInfo {
    HWND hwnd = nullptr;
    bool visible = false;
    bool minimized = false;
    bool foreground = false;
    bool streaming = false;
    DockMonitorMetrics monitor{};
};

[[nodiscard]] std::optional<MoonlightWindowInfo> FindMoonlightWindow();
[[nodiscard]] bool HasMoonlightStream();
bool SwitchToWindowsDesktop();
bool ReturnToMoonlight();
bool DisconnectMoonlight();

void RevealFileInExplorer(const std::filesystem::path& filePath);
void OpenInboxFolderInExplorer(const std::filesystem::path& directory);

}  // namespace sundeck::win
