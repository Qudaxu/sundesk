// AppMessages.hpp — custom Win32 message IDs and command constants shared by
// the hidden main window (tray host), the hook thread and the tray menu.

#pragma once

#include <windows.h>

namespace sundeck::win {

// Tray icon -> hidden window callback (lParam = mouse message, wParam = icon id).
constexpr UINT WM_SUNDECK_TRAY = WM_APP + 1;

// Hook thread -> main window: engine state changed.
// wParam = one of StateChangeCode below.
constexpr UINT WM_SUNDECK_STATE_CHANGED = WM_APP + 2;

// Main thread -> hook thread (PostThreadMessageW): apply pending config.
constexpr UINT WM_SUNDECK_APPLY_CONFIG = WM_APP + 3;

// Main thread -> hook thread (PostThreadMessageW): apply pending pause state.
constexpr UINT WM_SUNDECK_APPLY_PAUSE = WM_APP + 4;

enum class StateChangeCode : WPARAM {
    kModeSwitched = 1,   // hotkey-driven profile cycle committed
    kPauseChanged = 2,   // pause toggled (engine.IsPaused() is the new value)
    kFocusChanged = 3,   // Moonlight focus gained/lost
    kConfigApplied = 4,  // UI-driven config hot reload committed
};

// Menu command IDs from the tray context menu (TrackPopupMenu TPM_RETURNCMD).
constexpr int kTrayCmdProfileBase = 100;  // + profile index
constexpr int kTrayCmdSettings = 110;
constexpr int kTrayCmdPauseToggle = 120;
constexpr int kTrayCmdExit = 130;
constexpr UINT kTrayIconId = 1;  // NOTIFYICONDATA.uID used by TrayController

}  // namespace sundeck::win
