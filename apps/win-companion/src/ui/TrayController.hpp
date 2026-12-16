#pragma once

#include <string>

#include <windows.h>
#include <shellapi.h>

#include "ui/AppMessages.hpp"

namespace sundeck::win {

struct TrayMenuData {
    bool connected = false;
    bool clipboardPaused = false;
    bool dockEnabled = true;
    bool moonlightRunning = false;
    bool fileTransfersReady = false;
    bool dataPaused = false;
};

class TrayController {
public:
    TrayController() = default;
    ~TrayController();
    TrayController(const TrayController&) = delete;
    TrayController& operator=(const TrayController&) = delete;

    [[nodiscard]] bool Create(HWND owner, HINSTANCE instance, UINT iconResId);
    void Remove();
    void UpdateTooltip(std::wstring text);
    [[nodiscard]] bool ShowBalloon(std::wstring title, std::wstring text);
    void HandleTaskbarRestart();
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
