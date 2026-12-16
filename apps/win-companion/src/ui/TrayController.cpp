#include "ui/TrayController.hpp"

#include "logging/AsyncLogger.hpp"
#include "ui/WinI18n.hpp"

namespace sundeck::win {

TrayController::~TrayController() { Remove(); }

bool TrayController::Create(HWND owner, HINSTANCE instance, UINT iconResId) {
    owner_ = owner;
    instance_ = instance;
    iconResId_ = iconResId;
    return AddIcon();
}

bool TrayController::AddIcon() {
    if (owner_ == nullptr) return false;
    ZeroMemory(&nid_, sizeof(nid_));
    nid_.cbSize = sizeof(nid_);
    nid_.hWnd = owner_;
    nid_.uID = kTrayIconId;
    nid_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    nid_.uCallbackMessage = WM_SUNDECK_TRAY;
    nid_.hIcon = static_cast<HICON>(::LoadImageW(instance_, MAKEINTRESOURCEW(iconResId_), IMAGE_ICON,
                                                  0, 0, LR_DEFAULTSIZE | LR_SHARED));
    if (nid_.hIcon == nullptr) nid_.hIcon = ::LoadIconW(nullptr, IDI_APPLICATION);
    wcscpy_s(nid_.szTip, L"SunDeck");
    added_ = ::Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE;
    if (!added_) {
        ::Sleep(1000);
        added_ = ::Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE;
    }
    if (!added_) sundeck::log::Log()->error("Shell_NotifyIconW(NIM_ADD) failed");
    return added_;
}

void TrayController::Remove() {
    if (added_) {
        (void)::Shell_NotifyIconW(NIM_DELETE, &nid_);
        added_ = false;
    }
}

void TrayController::UpdateTooltip(std::wstring text) {
    if (!added_) return;
    if (text.size() >= 128) text.resize(127);
    wcscpy_s(nid_.szTip, text.c_str());
    (void)::Shell_NotifyIconW(NIM_MODIFY, &nid_);
}

bool TrayController::ShowBalloon(std::wstring title, std::wstring text) {
    if (!added_) return false;
    NOTIFYICONDATAW balloon = nid_;
    balloon.uFlags = NIF_INFO;
    balloon.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
    if (title.size() >= 64) title.resize(63);
    if (text.size() >= 256) text.resize(255);
    wcscpy_s(balloon.szInfoTitle, title.c_str());
    wcscpy_s(balloon.szInfo, text.c_str());
    return ::Shell_NotifyIconW(NIM_MODIFY, &balloon) == TRUE;
}

void TrayController::HandleTaskbarRestart() {
    if (added_) {
        (void)::Shell_NotifyIconW(NIM_DELETE, &nid_);
        added_ = false;
    }
    (void)AddIcon();
}

int TrayController::ShowContextMenu(const TrayMenuData& data) {
    if (owner_ == nullptr) return 0;
    const HMENU menu = ::CreatePopupMenu();
    if (menu == nullptr) return 0;
    ::AppendMenuW(menu, MF_STRING | MF_GRAYED, 0,
                  data.connected ? i18n::W(L"Connected to Mac Sync Service", L"已连接 Mac 同步服务")
                                 : i18n::W(L"Mac Sync Service Disconnected", L"Mac 同步服务未连接"));
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    ::AppendMenuW(menu, MF_STRING | (data.moonlightRunning ? MF_ENABLED : MF_GRAYED),
                  kTrayCmdReturnToRemote,
                  data.dataPaused
                      ? i18n::W(L"Check Moonlight Picture (&R)", L"核对 Moonlight 画面(&R)")
                      : i18n::W(L"Return to Remote Stream (&R)", L"返回远程画面(&R)"));
    ::AppendMenuW(menu, MF_STRING, kTrayCmdSettings, i18n::W(L"Open Dashboard (&S)...", L"打开主控台(&S)..."));
    if (data.fileTransfersReady)
        ::AppendMenuW(menu, MF_STRING, kTrayCmdFileTransfers, i18n::W(L"File Transfers (&F)...", L"文件传输(&F)..."));
    ::AppendMenuW(menu, MF_STRING | (data.dockEnabled ? MF_CHECKED : MF_UNCHECKED),
                  kTrayCmdToggleDock, i18n::W(L"Show Floating Dock (&D)", L"显示悬浮控制坞(&D)"));
    ::AppendMenuW(menu, MF_STRING | (data.clipboardPaused ? MF_CHECKED : MF_UNCHECKED),
                  kTrayCmdClipboardPause, i18n::W(L"Pause Clipboard Sync (&P)", L"暂停双向剪贴板(&P)"));
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    ::AppendMenuW(menu, MF_STRING, kTrayCmdExit, i18n::W(L"Quit SunDeck (&X)", L"退出 SunDeck(&X)"));
    (void)::SetForegroundWindow(owner_);
    POINT cursor{};
    (void)::GetCursorPos(&cursor);
    const int command = static_cast<int>(::TrackPopupMenu(
        menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, cursor.x, cursor.y, 0, owner_, nullptr));
    (void)::PostMessageW(owner_, WM_NULL, 0, 0);
    ::DestroyMenu(menu);
    return command;
}

}  // namespace sundeck::win
