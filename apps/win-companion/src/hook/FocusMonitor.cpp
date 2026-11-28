// FocusMonitor.cpp — Win32 implementation.

#include "hook/FocusMonitor.hpp"

#include <windows.h>
#include <shlwapi.h>

namespace sundeck::win {

namespace {

// Case-insensitive comparison of the process image file name against
// "Moonlight.exe" (official upstream client executable).
bool IsMoonlightImageName(const wchar_t* imagePath) {
    const wchar_t* name = ::PathFindFileNameW(imagePath);
    return ::lstrcmpiW(name, L"Moonlight.exe") == 0;
}

}  // namespace

bool IsMoonlightWindow(void* hwndRaw) {
    const HWND hwnd = static_cast<HWND>(hwndRaw);
    if (hwnd == nullptr) {
        return false;  // secure desktop / lock screen / no foreground window
    }
    DWORD pid = 0;
    if (::GetWindowThreadProcessId(hwnd, &pid) == 0 || pid == 0) {
        return false;
    }
    // PROCESS_QUERY_LIMITED_INFORMATION: minimal rights, works for processes
    // owned by other users, and never pokes the target window.
    const HANDLE process =
        ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (process == nullptr) {
        return false;
    }
    wchar_t image[MAX_PATH] = {};
    DWORD size = MAX_PATH;
    const BOOL ok = ::QueryFullProcessImageNameW(process, 0, image, &size);
    ::CloseHandle(process);
    return ok && IsMoonlightImageName(image);
}

bool IsMoonlightForeground() {
    return IsMoonlightWindow(::GetForegroundWindow());
}

}  // namespace sundeck::win
