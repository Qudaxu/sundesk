#include "hook/MoonlightWindowController.hpp"

#include <shellapi.h>
#include <shlobj.h>

#include "hook/FocusMonitor.hpp"

namespace sundeck::win {
namespace {

bool IsStreamWindow(HWND hwnd) {
    wchar_t windowClass[32]{};
    return ::GetClassNameW(hwnd, windowClass, ARRAYSIZE(windowClass)) > 0 &&
           ::lstrcmpW(windowClass, L"SDL_app") == 0;
}

struct EnumContext {
    std::optional<MoonlightWindowInfo> best;
    HWND foreground = nullptr;
};

DockMonitorMetrics MonitorMetricsForWindow(HWND hwnd) {
    DockMonitorMetrics metrics{};
    const HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (monitor != nullptr && ::GetMonitorInfoW(monitor, &mi) != FALSE) {
        metrics.left = mi.rcMonitor.left;
        metrics.top = mi.rcMonitor.top;
        metrics.right = mi.rcMonitor.right;
        metrics.bottom = mi.rcMonitor.bottom;
    } else {
        metrics.right = ::GetSystemMetrics(SM_CXSCREEN);
        metrics.bottom = ::GetSystemMetrics(SM_CYSCREEN);
    }
    const UINT dpi = ::GetDpiForWindow(hwnd);
    metrics.dpi = (dpi >= 96) ? static_cast<int>(dpi) : 96;
    return metrics;
}

BOOL CALLBACK EnumMoonlightProc(HWND hwnd, LPARAM lParam) {
    auto* ctx = reinterpret_cast<EnumContext*>(lParam);
    if (ctx == nullptr) return FALSE;

    const LONG_PTR exStyle = ::GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if ((exStyle & WS_EX_TOOLWINDOW) != 0) {
        return TRUE;
    }
    if (::GetWindow(hwnd, GW_OWNER) != nullptr) {
        return TRUE;
    }

    const bool minimized = ::IsIconic(hwnd) != FALSE;
    const bool visible = ::IsWindowVisible(hwnd) != FALSE;
    if (!visible && !minimized) {
        return TRUE;
    }

    RECT rc{};
    if (!minimized && (::GetWindowRect(hwnd, &rc) == FALSE ||
                       (rc.right - rc.left) < 120 || (rc.bottom - rc.top) < 80)) {
        return TRUE;
    }

    if (!IsMoonlightWindow(hwnd)) {
        return TRUE;
    }

    MoonlightWindowInfo info;
    info.hwnd = hwnd;
    info.visible = visible;
    info.minimized = minimized;
    info.foreground = (hwnd == ctx->foreground);
    info.streaming = IsStreamWindow(hwnd);
    info.monitor = MonitorMetricsForWindow(hwnd);

    if (!ctx->best.has_value() || info.foreground || (ctx->best->minimized && !info.minimized)) {
        ctx->best = info;
    }
    if (info.foreground) {
        return FALSE;
    }
    return TRUE;
}

}  // namespace

bool HasMoonlightStream() {
    BOOL found = FALSE;
    ::EnumWindows([](HWND hwnd, LPARAM target) -> BOOL {
        if ((::IsWindowVisible(hwnd) || ::IsIconic(hwnd)) && IsStreamWindow(hwnd) &&
            IsMoonlightWindow(hwnd)) {
            *reinterpret_cast<BOOL*>(target) = TRUE;
            return FALSE;
        }
        return TRUE;
    }, reinterpret_cast<LPARAM>(&found));
    return found != FALSE;
}

std::optional<MoonlightWindowInfo> FindMoonlightWindow() {
    EnumContext ctx;
    ctx.foreground = ::GetForegroundWindow();
    ::EnumWindows(&EnumMoonlightProc, reinterpret_cast<LPARAM>(&ctx));
    return ctx.best;
}

bool SwitchToWindowsDesktop() {
    const auto info = FindMoonlightWindow();
    if (!info.has_value() || info->hwnd == nullptr) {
        return false;
    }
    if (!info->minimized) {
        ::ShowWindow(info->hwnd, SW_MINIMIZE);
    }
    return true;
}

HWND UniqueStreamWindow(DWORD processId) {
    if (!processId) return nullptr;
    struct Search { DWORD pid; HWND match; } search{processId, nullptr};
    const BOOL complete = ::EnumWindows([](HWND hwnd, LPARAM param) -> BOOL {
        auto& result = *reinterpret_cast<Search*>(param);
        if (!IsStreamWindow(hwnd) || (!::IsWindowVisible(hwnd) && !::IsIconic(hwnd))) return TRUE;
        DWORD pid = 0;
        ::GetWindowThreadProcessId(hwnd, &pid);
        if (pid != result.pid || !IsMoonlightWindow(hwnd)) return TRUE;
        if (result.match) return FALSE;
        result.match = hwnd;
        return TRUE;
    }, reinterpret_cast<LPARAM>(&search));
    return complete ? search.match : nullptr;
}

bool ReturnToMoonlight(HWND stream) {
    if (!stream) return false;
    ::ShowWindow(stream, ::IsIconic(stream) ? SW_RESTORE : SW_SHOW);
    return ::SetForegroundWindow(stream) != FALSE;
}

bool RevealFileInExplorer(const std::filesystem::path& filePath) {
    // Transfers use volume GUID paths. Resolve the saved file to a drive path for the Shell.
    const HANDLE file = ::CreateFileW(filePath.c_str(), FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    BY_HANDLE_FILE_INFORMATION info{};
    wchar_t path[32768]{};
    const bool regular = ::GetFileInformationByHandle(file, &info) &&
        !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT));
    const DWORD length = ::GetFinalPathNameByHandleW(file, path, ARRAYSIZE(path), VOLUME_NAME_DOS);
    ::CloseHandle(file);
    if (!regular || length < 7 || length >= ARRAYSIZE(path) ||
        !std::wstring_view(path).starts_with(L"\\\\?\\") || path[5] != L':') return false;
    PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(path + 4);
    if (!pidl) return false;
    const HRESULT result = ::SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ::ILFree(pidl);
    return SUCCEEDED(result);
}

}  // namespace sundeck::win
