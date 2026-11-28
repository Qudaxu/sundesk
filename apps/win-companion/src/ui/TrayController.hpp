// TrayController.hpp — native Win32 system tray icon (Shell_NotifyIconW) with
// dynamic context menu, NIF_INFO balloon tips and TaskbarCreated recovery.

#pragma once

#include <string>
#include <string_view>
#include <vector>

#include <windows.h>
#include <shellapi.h>

#include "ui/AppMessages.hpp"

namespace sundeck::win {

// Data needed to build the dynamic context menu.
struct TrayMenuData {
    std::string activeProfileId;
    bool paused = false;
    struct ProfileEntry {
        std::string id;
        std::wstring name;
    };
    std::vector<ProfileEntry> profiles;
};

class TrayController {
public:
    TrayController() = default;
    ~TrayController();

    TrayController(const TrayController&) = delete;
    TrayController& operator=(const TrayController&) = delete;

    // Adds the icon. iconResId = resource id of the embedded .ico.
    [[nodiscard]] bool Create(HWND owner, HINSTANCE instance, UINT iconResId);
    void Remove();

    void UpdateTooltip(std::wstring text);
    void ShowBalloon(std::wstring title, std::wstring text);

    // Re-adds the icon after an explorer.exe restart (TaskbarCreated message).
    void HandleTaskbarRestart();

    // Shows the context menu (TPM_RETURNCMD) and returns the selected command
    // id, or 0 when dismissed. Uses at most 3 profile entries.
    [[nodiscard]] int ShowContextMenu(const TrayMenuData& data);

private:
    [[nodiscard]] bool AddIcon();

    HWND owner_ = nullptr;
    HINSTANCE instance_ = nullptr;
    UINT iconResId_ = 0;
    NOTIFYICONDATAW nid_{};
    bool added_ = false;
};

}  // namespace sundeck::win
