#pragma once

#include <windows.h>

namespace sundeck::win {

constexpr UINT WM_SUNDECK_TRAY = WM_APP + 1;
constexpr UINT WM_SUNDECK_STATE_CHANGED = WM_APP + 2;
constexpr UINT WM_SUNDECK_SYNC_EVENT = WM_APP + 3;
constexpr UINT WM_SUNDECK_REMOTE_TEXT = WM_APP + 4;
constexpr UINT WM_SUNDECK_REMOTE_IMAGE = WM_APP + 5;
constexpr UINT WM_SUNDECK_ASYNC_TASK = WM_APP + 6;

constexpr int kTrayCmdSettings = 110;
constexpr int kTrayCmdFileTransfers = 111;
constexpr int kTrayCmdToggleDock = 112;
constexpr int kTrayCmdClipboardPause = 113;
constexpr int kTrayCmdReturnToRemote = 114;
constexpr int kTrayCmdExit = 130;
constexpr UINT kTrayIconId = 1;
constexpr int kFileHotkeyId = 0x5344;

}  // namespace sundeck::win
