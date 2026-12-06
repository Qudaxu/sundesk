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

bool ReturnToMoonlight() {
    const auto info = FindMoonlightWindow();
    if (!info.has_value() || info->hwnd == nullptr) {
        return false;
    }
    if (info->minimized) {
        ::ShowWindow(info->hwnd, SW_RESTORE);
    } else {
        ::ShowWindow(info->hwnd, SW_SHOW);
    }
    ::SetForegroundWindow(info->hwnd);
    return true;
}

bool DisconnectMoonlight() {
    const auto info = FindMoonlightWindow();
    if (!info.has_value() || info->hwnd == nullptr) {
        return false;
    }
    return ::PostMessageW(info->hwnd, WM_CLOSE, 0, 0) != FALSE;
}

void RevealFileInExplorer(const std::filesystem::path& filePath) {
    if (const auto info = FindMoonlightWindow(); info.has_value() && info->foreground) {
        (void)SwitchToWindowsDesktop();
    }
    std::error_code ec;
    if (std::filesystem::exists(filePath, ec)) {
        PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(filePath.c_str());
        if (pidl != nullptr) {
            const HRESULT hr = ::SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
            ::ILFree(pidl);
            if (SUCCEEDED(hr)) {
                return;
            }
        }
    }
    OpenInboxFolderInExplorer(filePath.parent_path());
}

void OpenInboxFolderInExplorer(const std::filesystem::path& directory) {
    if (const auto info = FindMoonlightWindow(); info.has_value() && info->foreground) {
        (void)SwitchToWindowsDesktop();
    }
    std::error_code ec;
    std::filesystem::create_directories(directory, ec);
    ::ShellExecuteW(nullptr, L"open", directory.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

}  // namespace sundeck::win
