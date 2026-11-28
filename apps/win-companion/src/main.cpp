// main.cpp — SunDeck Windows Companion entry point (Milestone 2).
//
// Assembly: single-instance guard -> COM STA -> async redacted logger ->
// keymap config (fail-open) -> hidden message window + native tray icon ->
// keyboard hook service -> optional --settings auto-open -> Win32 message
// loop -> graceful teardown (tray icon removal, PostThreadMessageW(WM_QUIT)
// hook shutdown, WebView2 close, logger flush).

#include <windows.h>
#include <shellapi.h>

#include <filesystem>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

#include "hook/KeyboardHookService.hpp"
#include "keymap/KeymapConfig.hpp"
#include "keymap/VirtualKeys.hpp"
#include "logging/AsyncLogger.hpp"
#include "ui/AppMessages.hpp"
#include "ui/SettingsWindow.hpp"
#include "ui/TrayController.hpp"

namespace {

constexpr wchar_t kHiddenWindowClass[] = L"SunDeckMainWindow";
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\SunDeckWinCompanion.SingleInstance";
constexpr wchar_t kAppDirName[] = L"SunDeck";
constexpr UINT kAppIconResId = 1;  // first icon in app.rc

struct AppContext {
    HINSTANCE instance = nullptr;
    HWND window = nullptr;
    UINT taskbarCreatedMsg = 0;
    sundeck::keymap::KeymapConfig config;
    std::filesystem::path configPath;
    std::filesystem::path logDir;
    sundeck::win::TrayController tray;
    sundeck::win::KeyboardHookService hook;
    std::unique_ptr<sundeck::win::SettingsWindow> settings;
    bool exiting = false;

    [[nodiscard]] nlohmann::json BuildStateJson() const;
    void ApplyProfileFromUi(const std::string& profileId);
    void RefreshUi(sundeck::win::StateChangeCode code);
};

AppContext* g_ctx = nullptr;

std::filesystem::path LocalAppDataSunDeck() {
    wchar_t base[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH) == 0) {
        return std::filesystem::path(L"C:\\SunDeck");  // very unlikely fallback
    }
    return std::filesystem::path(base) / kAppDirName;
}

std::wstring Utf8ToWide(const std::string& utf8) {
    const int len = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                          static_cast<int>(utf8.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                              out.data(), len);
    }
    return out;
}

nlohmann::json AppContext::BuildStateJson() const {
    const auto snap = hook.Snapshot();
    nlohmann::json state;
    state["active_profile_id"] = snap.activeProfileId;
    state["active_profile_name"] = snap.activeProfileName;
    state["paused"] = snap.paused;
    state["moonlight_focused"] = snap.moonlightFocused;
    state["hook_running"] = snap.hookRunning;
    nlohmann::json profiles = nlohmann::json::array();
    for (const auto& p : config.profiles) {
        profiles.push_back({{"id", p.id},
                            {"name", p.name},
                            {"mode", std::string(sundeck::keymap::ModeToToken(p.mode))}});
    }
    state["profiles"] = std::move(profiles);
    auto hotkeyToJson = [](const std::optional<std::vector<std::uint16_t>>& hk) {
        nlohmann::json arr = nlohmann::json::array();
        if (hk.has_value()) {
            for (const auto vk : *hk) {
                arr.push_back(std::string(sundeck::keymap::VkTokenFor(vk).value_or("VK_?")));
            }
        }
        return arr;
    };
    state["switch_hotkey"] = hotkeyToJson(config.switchHotkey);
    state["pause_hotkey"] = hotkeyToJson(config.pauseHotkey);
    return state;
}

void AppContext::ApplyProfileFromUi(const std::string& profileId) {
    if (config.FindProfile(profileId) == nullptr) {
        return;
    }
    config.activeProfile = profileId;
    try {
        sundeck::keymap::SaveConfigTo(configPath, config);
    } catch (const std::exception& e) {
        sundeck::log::Log()->error("persisting keymap config failed: {}", e.what());
    }
    hook.RequestConfig(config);
    sundeck::log::Log()->info("settings UI switched profile to '{}'", profileId);
}

void AppContext::RefreshUi(sundeck::win::StateChangeCode code) {
    const auto snap = hook.Snapshot();
    // Hotkey-driven mode cycling must be persisted so it survives restarts.
    if (code == sundeck::win::StateChangeCode::kModeSwitched &&
        snap.activeProfileId != config.activeProfile) {
        config.activeProfile = snap.activeProfileId;
        try {
            sundeck::keymap::SaveConfigTo(configPath, config);
        } catch (const std::exception& e) {
            sundeck::log::Log()->error("persisting keymap config failed: {}", e.what());
        }
    }

    tray.UpdateTooltip(Utf8ToWide("SunDeck — " + snap.activeProfileName +
                                  (snap.paused ? "（已暂停）" : "")));
    switch (code) {
        case sundeck::win::StateChangeCode::kModeSwitched:
            tray.ShowBalloon(L"SunDeck 键位模式已切换",
                             Utf8ToWide("当前模式：" + snap.activeProfileName));
            break;
        case sundeck::win::StateChangeCode::kPauseChanged:
            tray.ShowBalloon(snap.paused ? L"键位引擎已暂停" : L"键位引擎已恢复",
                             snap.paused
                                 ? L"快捷键与改写全部放行（RCtrl+RShift+P 恢复）"
                                 : L"键位改写继续生效");
            break;
        default:
            break;
    }
    if (settings != nullptr) {
        settings->PushState(BuildStateJson());
    }
}

sundeck::win::TrayMenuData BuildTrayMenuData(const AppContext& ctx) {
    const auto snap = ctx.hook.Snapshot();
    sundeck::win::TrayMenuData data;
    data.activeProfileId = snap.activeProfileId;
    data.paused = snap.paused;
    for (std::size_t i = 0; i < ctx.config.profiles.size() && i < 3; ++i) {
        data.profiles.push_back({ctx.config.profiles[i].id,
                                  Utf8ToWide(ctx.config.profiles[i].name)});
    }
    return data;
}

void OpenSettingsNow(AppContext& ctx) {
    if (ctx.settings != nullptr) {
        ctx.settings->Show();
        return;
    }
    sundeck::win::SettingsWindowCallbacks callbacks;
    callbacks.buildState = [&ctx]() { return ctx.BuildStateJson(); };
    callbacks.onSetProfile = [&ctx](const std::string& id) {
        ctx.ApplyProfileFromUi(id);
    };
    callbacks.onSetPaused = [&ctx](bool paused) { ctx.hook.RequestPauseSet(paused); };
    ctx.settings = std::make_unique<sundeck::win::SettingsWindow>(std::move(callbacks));
    if (!ctx.settings->Create(ctx.instance)) {
        ctx.settings.reset();
        ctx.tray.ShowBalloon(L"设置页打开失败",
                             L"WebView2 Runtime 或 ui 资源缺失，详见日志");
    }
}

LRESULT CALLBACK HiddenWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto* ctx = g_ctx;
    if (ctx == nullptr) {
        return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
    if (msg == ctx->taskbarCreatedMsg && ctx->taskbarCreatedMsg != 0) {
        ctx->tray.HandleTaskbarRestart();
        return 0;
    }
    switch (msg) {
        case sundeck::win::WM_SUNDECK_TRAY: {
            const auto mouse = static_cast<UINT>(lParam);
            if (mouse == WM_LBUTTONDBLCLK) {
                OpenSettingsNow(*ctx);
                return 0;
            }
            if (mouse == WM_RBUTTONUP || mouse == WM_CONTEXTMENU) {
                const int cmd = ctx->tray.ShowContextMenu(BuildTrayMenuData(*ctx));
                if (cmd >= sundeck::win::kTrayCmdProfileBase &&
                    cmd < sundeck::win::kTrayCmdProfileBase + 3) {
                    const auto index =
                        static_cast<std::size_t>(cmd - sundeck::win::kTrayCmdProfileBase);
                    if (index < ctx->config.profiles.size()) {
                        ctx->ApplyProfileFromUi(ctx->config.profiles[index].id);
                    }
                } else if (cmd == sundeck::win::kTrayCmdSettings) {
                    OpenSettingsNow(*ctx);
                } else if (cmd == sundeck::win::kTrayCmdPauseToggle) {
                    ctx->hook.RequestPauseSet(!ctx->hook.Snapshot().paused);
                } else if (cmd == sundeck::win::kTrayCmdExit) {
                    ::DestroyWindow(hwnd);
                }
            }
            return 0;
        }
        case sundeck::win::WM_SUNDECK_STATE_CHANGED:
            ctx->RefreshUi(static_cast<sundeck::win::StateChangeCode>(wParam));
            return 0;
        case WM_ENDSESSION:
            if (wParam != 0) {
                ::DestroyWindow(hwnd);
            }
            return 0;
        case WM_DESTROY:
            ctx->exiting = true;
            ::PostQuitMessage(0);
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

int RunSundeck(HINSTANCE instance, PWSTR cmdLine) {
    // ---- Single-instance guard --------------------------------------------
    const HANDLE mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
    if (mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
        ::CloseHandle(mutex);
        ::MessageBoxW(nullptr, L"SunDeck 已在运行中（请检查系统托盘图标）。",
                      L"SunDeck", MB_OK | MB_ICONINFORMATION);
        return 0;
    }

    const HRESULT comInit = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    AppContext ctx;
    ctx.instance = instance;
    g_ctx = &ctx;
    ctx.taskbarCreatedMsg = ::RegisterWindowMessageW(L"TaskbarCreated");

    // ---- Paths & logger ----------------------------------------------------
    const std::filesystem::path appData = LocalAppDataSunDeck();
    ctx.logDir = appData / L"logs";
    ctx.configPath = appData / L"keymap_profiles.json";
    if (!sundeck::log::Initialize(ctx.logDir.wstring())) {
        // spdlog's default (stderr) logger still works before initialization.
        sundeck::log::Log()->error("failed to open rotating log file under {}",
                                    ctx.logDir.string());
    }
    sundeck::log::Log()->info("SunDeck Win Companion starting (Milestone 2)");

    // ---- Config (fail-open to built-in defaults) ----------------------------
    std::string fallbackReason;
    ctx.config = sundeck::keymap::LoadConfigFrom(ctx.configPath, &fallbackReason);
    if (!fallbackReason.empty()) {
        sundeck::log::Log()->info("keymap config fallback to defaults: {}",
                                   fallbackReason);
        try {
            sundeck::keymap::SaveConfigTo(ctx.configPath, ctx.config);
        } catch (const std::exception& e) {
            sundeck::log::Log()->error("persisting default config failed: {}",
                                       e.what());
        }
    } else {
        sundeck::log::Log()->info("keymap config loaded (active_profile={})",
                                   ctx.config.activeProfile);
    }

    // ---- Hidden message window + tray ---------------------------------------
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &HiddenWndProc;
    wc.hInstance = instance;
    wc.lpszClassName = kHiddenWindowClass;
    if (::RegisterClassExW(&wc) == 0) {
        sundeck::log::Log()->error("RegisterClassExW failed");
        return 1;
    }
    ctx.window = ::CreateWindowExW(WS_EX_TOOLWINDOW, kHiddenWindowClass,
                                   L"SunDeck", WS_OVERLAPPED, 0, 0, 0, 0, nullptr,
                                   nullptr, instance, nullptr);
    if (ctx.window == nullptr) {
        sundeck::log::Log()->error("hidden window creation failed");
        return 1;
    }

    if (!ctx.tray.Create(ctx.window, instance, kAppIconResId)) {
        sundeck::log::Log()->error("tray icon creation failed");
    }

    // ---- Hook service --------------------------------------------------------
    if (!ctx.hook.Start(ctx.config, ctx.window)) {
        sundeck::log::Log()->error("keyboard hook failed to start; aborting");
        ctx.tray.Remove();
        if (SUCCEEDED(comInit)) {
            ::CoUninitialize();
        }
        if (mutex != nullptr) {
            ::ReleaseMutex(mutex);
            ::CloseHandle(mutex);
        }
        return 1;
    }
    ctx.RefreshUi(sundeck::win::StateChangeCode::kFocusChanged);

    if (cmdLine != nullptr && ::wcsstr(cmdLine, L"--settings") != nullptr) {
        OpenSettingsNow(ctx);
    }

    // ---- Message loop ---------------------------------------------------------
    MSG msg;
    while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
        ::TranslateMessage(&msg);
        ::DispatchMessageW(&msg);
    }

    // ---- Graceful teardown ----------------------------------------------------
    sundeck::log::Log()->info("main loop exited, shutting down");
    ctx.settings.reset();
    ctx.hook.Stop();  // WM_QUIT -> release residual keys -> unhook -> join
    ctx.tray.Remove();
    g_ctx = nullptr;
    sundeck::log::Shutdown();
    if (SUCCEEDED(comInit)) {
        ::CoUninitialize();
    }
    if (mutex != nullptr) {
        ::ReleaseMutex(mutex);
        ::CloseHandle(mutex);
    }
    return 0;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR cmdLine, int) {
    return RunSundeck(instance, cmdLine);
}
