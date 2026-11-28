// TrayController.cpp — Win32 tray implementation.

#include "ui/TrayController.hpp"

#include "logging/AsyncLogger.hpp"

namespace sundeck::win {

// kTrayIconId lives in AppMessages.hpp (pulled in via TrayController.hpp).

TrayController::~TrayController() {
    Remove();
}

bool TrayController::Create(HWND owner, HINSTANCE instance, UINT iconResId) {
    owner_ = owner;
    instance_ = instance;
    iconResId_ = iconResId;
    return AddIcon();
}

bool TrayController::AddIcon() {
    if (owner_ == nullptr) {
        return false;
    }
    ZeroMemory(&nid_, sizeof(nid_));
    nid_.cbSize = sizeof(nid_);
    nid_.hWnd = owner_;
    nid_.uID = kTrayIconId;
    nid_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    nid_.uCallbackMessage = WM_SUNDECK_TRAY;
    nid_.hIcon = static_cast<HICON>(
        ::LoadImageW(instance_, MAKEINTRESOURCEW(iconResId_), IMAGE_ICON, 0, 0,
                     LR_DEFAULTSIZE | LR_SHARED));
    if (nid_.hIcon == nullptr) {
        nid_.hIcon = ::LoadIconW(nullptr, IDI_APPLICATION);
    }
    wcscpy_s(nid_.szTip, L"SunDeck");
    added_ = ::Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE;
    if (!added_) {
        // Retry once: the taskbar may not exist yet during logon.
        ::Sleep(1000);
        added_ = ::Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE;
    }
    if (!added_) {
        sundeck::log::Log()->error("Shell_NotifyIconW(NIM_ADD) failed");
    }
    return added_;
}

void TrayController::Remove() {
    if (added_) {
        (void)::Shell_NotifyIconW(NIM_DELETE, &nid_);
        added_ = false;
    }
}

void TrayController::UpdateTooltip(std::wstring text) {
    if (!added_) {
        return;
    }
    if (text.size() >= 128) {
        text.resize(127);
    }
    wcscpy_s(nid_.szTip, text.c_str());
    (void)::Shell_NotifyIconW(NIM_MODIFY, &nid_);
}

void TrayController::ShowBalloon(std::wstring title, std::wstring text) {
    if (!added_) {
        return;
    }
    NOTIFYICONDATAW balloon = nid_;
    balloon.uFlags = NIF_INFO;
    balloon.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
    if (title.size() >= 64) {
        title.resize(63);
    }
    if (text.size() >= 256) {
        text.resize(255);
    }
    wcscpy_s(balloon.szInfoTitle, title.c_str());
    wcscpy_s(balloon.szInfo, text.c_str());
    (void)::Shell_NotifyIconW(NIM_MODIFY, &balloon);
}

void TrayController::HandleTaskbarRestart() {
    if (added_) {
        // The old icon slot died with explorer; drop it and re-add.
        (void)::Shell_NotifyIconW(NIM_DELETE, &nid_);
        added_ = false;
    }
    (void)AddIcon();
}

int TrayController::ShowContextMenu(const TrayMenuData& data) {
    if (owner_ == nullptr) {
        return 0;
    }
    const HMENU menu = ::CreatePopupMenu();
    if (menu == nullptr) {
        return 0;
    }

    // Profile section (radio-checked).
    for (std::size_t i = 0; i < data.profiles.size() && i < 3; ++i) {
        const auto& p = data.profiles[i];
        UINT flags = MF_STRING | (i == 0 ? MF_ENABLED : MF_ENABLED);
        if (p.id == data.activeProfileId) {
            flags |= MF_CHECKED;
        } else {
            flags |= MF_UNCHECKED;
        }
        ::AppendMenuW(menu, flags, kTrayCmdProfileBase + static_cast<int>(i),
                      p.name.c_str());
    }
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);

    // Pause toggle (checkable).
    ::AppendMenuW(menu,
                  MF_STRING | (data.paused ? MF_CHECKED : MF_UNCHECKED),
                  kTrayCmdPauseToggle,
                  data.paused ? L"已暂停键位引擎(&P)"
                              : L"暂停键位引擎(&P)");
    ::AppendMenuW(menu, MF_STRING, kTrayCmdSettings, L"打开设置页(&S)...");
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    ::AppendMenuW(menu, MF_STRING, kTrayCmdExit, L"退出 SunDeck(&X)");

    // Tray menu quirk: foreground the owner so the menu dismisses on
    // outside clicks.
    (void)::SetForegroundWindow(owner_);
    POINT cursor{};
    (void)::GetCursorPos(&cursor);
    const int cmd = static_cast<int>(::TrackPopupMenu(
        menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, cursor.x, cursor.y,
        0, owner_, nullptr));
    (void)::PostMessageW(owner_, WM_NULL, 0, 0);  // required after TrackPopupMenu
    (void)::DestroyMenu(menu);
    return cmd;
}

}  // namespace sundeck::win
