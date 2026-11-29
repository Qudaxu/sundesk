#include <windows.h>
#include <shellapi.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

#include "clipboard/ClipboardService.hpp"
#include "hook/FocusMonitor.hpp"
#include "hook/MoonlightDetector.hpp"
#include "logging/AsyncLogger.hpp"
#include "sync/SyncClientService.hpp"
#include "ui/AppMessages.hpp"
#include "ui/DropPillWindow.hpp"
#include "ui/ExplorerSelection.hpp"
#include "ui/SettingsWindow.hpp"
#include "ui/TrayController.hpp"

namespace {

constexpr wchar_t kHiddenWindowClass[] = L"SunDeckMainWindow";
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\SunDeckWinCompanion.SingleInstance";
constexpr UINT kFocusTimer = 1;

struct HotkeySettings {
    bool enabled = false;
    bool ctrl = true;
    bool alt = true;
    bool shift = false;
    bool win = false;
    int virtualKey = 'U';
};

struct RemoteTextPayload {
    std::string text;
    std::string sha256;
};

struct RemoteImagePayload {
    std::vector<std::byte> bytes;
    std::string mime;
    std::string sha256;
};

struct AppContext {
    HINSTANCE instance = nullptr;
    HWND window = nullptr;
    UINT taskbarCreatedMsg = 0;
    sundeck::win::TrayController tray;
    std::unique_ptr<sundeck::win::SettingsWindow> settings;
    std::unique_ptr<sundeck::win::DropPillWindow> dropPill;
    std::unique_ptr<sundeck::sync::SyncClientService> sync;
    sundeck::clipboard::ClipboardService clipboard;
    std::filesystem::path settingsPath;
    std::filesystem::path moonlightPath;
    HotkeySettings hotkey;
    bool moonlightFocused = false;
    bool moonlightOptimized = false;
    bool clipboardPaused = false;
    bool dropPillEnabled = false;
    bool paired = false;
    std::string syncState = "disconnected";
    std::string serverName;
    std::string host;
    std::uint16_t port = 48100;
    std::string certSha256;
    std::string clientId;
    std::string lastError;
    std::string lastErrorCode;
    nlohmann::json lastClipboard = nullptr;
    nlohmann::json uploads = nlohmann::json::array();
    nlohmann::json license = {
        {"status", "unlicensed"},
        {"tier", "free"},
        {"perpetual", false},
        {"expires_at", nullptr},
        {"license_id", nullptr},
        {"source", "none"},
        {"strict_gate_enforced", false},
        {"message", ""},
        {"capabilities", {
            {"dynamic_hidpi", true},
            {"uu_office_keymap", true},
            {"clipboard_image", true},
            {"file_upload", true}
        }}
    };
    nlohmann::json licenseFeedback = nullptr;

    [[nodiscard]] nlohmann::json BuildStateJson() const;
};

AppContext* g_ctx = nullptr;

std::filesystem::path LocalAppDataSunDeck() {
    wchar_t base[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH) == 0) {
        return std::filesystem::path(L"C:\\SunDeck");
    }
    return std::filesystem::path(base) / L"SunDeck";
}

std::wstring Utf8ToWide(std::string_view utf8) {
    const int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                                             nullptr, 0);
    std::wstring result(static_cast<std::size_t>(length > 0 ? length : 0), L'\0');
    if (length > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                              result.data(), length);
    }
    return result;
}

std::string PathToUtf8(const std::filesystem::path& path) {
    const auto value = path.u8string();
    return std::string(value.begin(), value.end());
}

std::string KeyName(int virtualKey) {
    if ((virtualKey >= 'A' && virtualKey <= 'Z') || (virtualKey >= '0' && virtualKey <= '9')) {
        return std::string(1, static_cast<char>(virtualKey));
    }
    if (virtualKey >= VK_F1 && virtualKey <= VK_F24) return "F" + std::to_string(virtualKey - VK_F1 + 1);
    switch (virtualKey) {
        case VK_SPACE: return "Space";
        case VK_TAB: return "Tab";
        case VK_RETURN: return "Enter";
        case VK_DELETE: return "Delete";
        case VK_INSERT: return "Insert";
        case VK_HOME: return "Home";
        case VK_END: return "End";
        case VK_PRIOR: return "PageUp";
        case VK_NEXT: return "PageDown";
        default: return {};
    }
}

int VirtualKeyFromName(std::string key) {
    if (key.size() == 1) {
        const char c = key[0];
        if (c >= 'a' && c <= 'z') return c - 'a' + 'A';
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return c;
    }
    if (key.size() >= 2 && key.size() <= 3 && key[0] == 'F') {
        const int number = std::atoi(key.c_str() + 1);
        if (number >= 1 && number <= 24) return VK_F1 + number - 1;
    }
    if (key == "Space") return VK_SPACE;
    if (key == "Tab") return VK_TAB;
    if (key == "Enter") return VK_RETURN;
    if (key == "Delete") return VK_DELETE;
    if (key == "Insert") return VK_INSERT;
    if (key == "Home") return VK_HOME;
    if (key == "End") return VK_END;
    if (key == "PageUp") return VK_PRIOR;
    if (key == "PageDown") return VK_NEXT;
    return 0;
}

std::string HotkeyLabel(const HotkeySettings& hotkey) {
    std::string label;
    if (hotkey.ctrl) label += "Ctrl+";
    if (hotkey.alt) label += "Alt+";
    if (hotkey.shift) label += "Shift+";
    if (hotkey.win) label += "Win+";
    label += KeyName(hotkey.virtualKey);
    return label;
}

nlohmann::json AppContext::BuildStateJson() const {
    return {{"paired", paired}, {"server_name", serverName}, {"host", host}, {"port", port},
            {"cert_sha256", certSha256}, {"client_id", clientId}, {"sync_state", syncState},
            {"last_error", lastError}, {"last_error_code", lastErrorCode},
            {"moonlight_focused", moonlightFocused},
            {"moonlight_installed", !moonlightPath.empty()},
            {"moonlight_path", PathToUtf8(moonlightPath)},
            {"moonlight_optimized", moonlightOptimized},
            {"clipboard_paused", clipboardPaused},
            {"last_clipboard", lastClipboard}, {"uploads", uploads},
            {"drop_pill_visible", dropPillEnabled},
            {"license", license},
            {"license_feedback", licenseFeedback},
            {"hotkey", {{"enabled", hotkey.enabled}, {"ctrl", hotkey.ctrl}, {"alt", hotkey.alt},
                         {"shift", hotkey.shift}, {"win", hotkey.win},
                         {"key", KeyName(hotkey.virtualKey)}, {"label", HotkeyLabel(hotkey)}}}};
}

void SaveSettings(const AppContext& ctx) {
    const nlohmann::json value = {{"clipboard_paused", ctx.clipboardPaused},
                                  {"drop_pill_visible", ctx.dropPillEnabled},
                                  {"moonlight_path", PathToUtf8(ctx.moonlightPath)},
                                  {"moonlight_optimized", ctx.moonlightOptimized},
                                  {"hotkey", {{"enabled", ctx.hotkey.enabled}, {"ctrl", ctx.hotkey.ctrl},
                                               {"alt", ctx.hotkey.alt}, {"shift", ctx.hotkey.shift},
                                               {"win", ctx.hotkey.win}, {"virtual_key", ctx.hotkey.virtualKey}}}};
    auto temporary = ctx.settingsPath;
    temporary += L".tmp";
    {
        std::ofstream output(temporary, std::ios::trunc);
        output << value.dump(2);
        output.flush();
        if (!output) return;
    }
    ::MoveFileExW(temporary.c_str(), ctx.settingsPath.c_str(),
                  MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
}

void LoadSettings(AppContext& ctx) {
    std::ifstream input(ctx.settingsPath);
    if (!input) return;
    try {
        const auto value = nlohmann::json::parse(input);
        ctx.clipboardPaused = value.value("clipboard_paused", false);
        ctx.dropPillEnabled = value.value("drop_pill_visible", false);
        ctx.moonlightOptimized = value.value("moonlight_optimized", false);
        if (value.contains("moonlight_path") && value.at("moonlight_path").is_string()) {
            ctx.moonlightPath = Utf8ToWide(value.at("moonlight_path").get<std::string>());
        }
        if (value.contains("hotkey")) {
            const auto& hotkey = value.at("hotkey");
            ctx.hotkey.enabled = hotkey.value("enabled", false);
            ctx.hotkey.ctrl = hotkey.value("ctrl", true);
            ctx.hotkey.alt = hotkey.value("alt", true);
            ctx.hotkey.shift = hotkey.value("shift", false);
            ctx.hotkey.win = hotkey.value("win", false);
            const int key = hotkey.value("virtual_key", static_cast<int>('U'));
            ctx.hotkey.virtualKey = KeyName(key).empty() ? 'U' : key;
        }
    } catch (const std::exception& error) {
        sundeck::log::Log()->warn("settings load failed, using defaults: {}", error.what());
        ctx.hotkey = {};
        ctx.dropPillEnabled = false;
        ctx.clipboardPaused = false;
        ctx.moonlightPath.clear();
        ctx.moonlightOptimized = false;
    }
}

void RefreshUi(AppContext& ctx) {
    ctx.tray.UpdateTooltip(Utf8ToWide("SunDeck — " +
        (ctx.syncState == "connected" ? "已连接 " + ctx.serverName : "未连接 Mac")));
    if (ctx.settings) ctx.settings->PushState(ctx.BuildStateJson());
}

void UpdateDropStatus(AppContext& ctx) {
    if (!ctx.dropPill) return;
    for (auto it = ctx.uploads.rbegin(); it != ctx.uploads.rend(); ++it) {
        if (it->value("state", "") == "uploading" || it->value("state", "") == "queued") {
            const auto total = it->value("total_bytes", 1ULL);
            const auto sent = it->value("sent_bytes", 0ULL);
            const auto percent = total == 0 ? 100 : std::min<std::uint64_t>(100, sent * 100 / total);
            ctx.dropPill->SetStatus(Utf8ToWide(it->value("name", "上传中")) + L" " +
                                    std::to_wstring(percent) + L"%");
            return;
        }
    }
    ctx.dropPill->SetStatus(L"拖放文件到 Mac");
}

void SetClipboardPaused(AppContext& ctx, bool paused) {
    ctx.clipboardPaused = paused;
    ctx.clipboard.SetPaused(paused);
    if (ctx.sync) ctx.sync->SetClipboardPaused(paused);
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void SetDropPillVisible(AppContext& ctx, bool visible) {
    ctx.dropPillEnabled = visible;
    if (ctx.dropPill) ctx.dropPill->Show(visible);
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void SetMoonlightOptimized(AppContext& ctx, bool confirmed) {
    ctx.moonlightOptimized = confirmed;
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void ChooseMoonlightPath(AppContext& ctx) {
    auto selected = sundeck::win::ChooseMoonlightExecutableWithDialog(ctx.window);
    if (selected.empty()) return;
    ctx.moonlightPath = std::filesystem::path(std::move(selected));
    ctx.lastError.clear();
    ctx.lastErrorCode.clear();
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void EnqueueFiles(AppContext& ctx, const std::vector<std::wstring>& files) {
    std::vector<std::filesystem::path> paths;
    for (const auto& file : files) paths.emplace_back(file);
    if (ctx.sync && !paths.empty()) ctx.sync->EnqueueFiles(std::move(paths));
}

void SendFilesWithDialog(AppContext& ctx) {
    EnqueueFiles(ctx, sundeck::win::ChooseFilesWithDialog(ctx.window));
}

bool ApplyHotkey(AppContext& ctx, HotkeySettings candidate) {
    if (candidate.virtualKey == 0 || (!candidate.ctrl && !candidate.alt && !candidate.shift && !candidate.win)) {
        return false;
    }
    ::UnregisterHotKey(ctx.window, sundeck::win::kFileHotkeyId);
    const auto previous = ctx.hotkey;
    if (candidate.enabled) {
        UINT modifiers = MOD_NOREPEAT;
        if (candidate.ctrl) modifiers |= MOD_CONTROL;
        if (candidate.alt) modifiers |= MOD_ALT;
        if (candidate.shift) modifiers |= MOD_SHIFT;
        if (candidate.win) modifiers |= MOD_WIN;
        if (!::RegisterHotKey(ctx.window, sundeck::win::kFileHotkeyId, modifiers, candidate.virtualKey)) {
            if (previous.enabled) {
                UINT oldModifiers = MOD_NOREPEAT;
                if (previous.ctrl) oldModifiers |= MOD_CONTROL;
                if (previous.alt) oldModifiers |= MOD_ALT;
                if (previous.shift) oldModifiers |= MOD_SHIFT;
                if (previous.win) oldModifiers |= MOD_WIN;
                ::RegisterHotKey(ctx.window, sundeck::win::kFileHotkeyId, oldModifiers, previous.virtualKey);
            }
            ctx.lastErrorCode = "HOTKEY_REGISTER_FAILED";
            ctx.lastError = "快捷键已被其他应用占用，请更换组合。";
            RefreshUi(ctx);
            return false;
        }
    }
    ctx.hotkey = candidate;
    ctx.lastError.clear();
    ctx.lastErrorCode.clear();
    SaveSettings(ctx);
    RefreshUi(ctx);
    return true;
}

void HandleUiCommand(AppContext& ctx, const nlohmann::json& message,
                     const std::vector<std::wstring>& files) {
    try {
        const auto type = message.at("type").get<std::string>();
        if (type == "pair_uri") {
            ctx.sync->PairWithUri(message.at("uri").get<std::string>());
        } else if (type == "pair_manual") {
            ctx.sync->PairManual(message.at("host").get<std::string>(),
                                 message.value("port", static_cast<std::uint16_t>(48100)),
                                 message.at("pin").get<std::string>());
        } else if (type == "unpair") {
            ctx.sync->Unpair();
        } else if (type == "set_clipboard_paused") {
            SetClipboardPaused(ctx, message.at("paused").get<bool>());
        } else if (type == "upload_files") {
            EnqueueFiles(ctx, files);
        } else if (type == "choose_files") {
            SendFilesWithDialog(ctx);
        } else if (type == "set_drop_pill") {
            SetDropPillVisible(ctx, message.at("visible").get<bool>());
        } else if (type == "choose_moonlight") {
            ChooseMoonlightPath(ctx);
        } else if (type == "set_moonlight_optimized") {
            SetMoonlightOptimized(ctx, message.at("confirmed").get<bool>());
        } else if (type == "set_hotkey") {
            HotkeySettings candidate{message.value("enabled", false), message.value("ctrl", true),
                                     message.value("alt", true), message.value("shift", false),
                                     message.value("win", false), 0};
            candidate.virtualKey = VirtualKeyFromName(message.at("key").get<std::string>());
            (void)ApplyHotkey(ctx, candidate);
        } else if (type == "import_license") {
            ctx.sync->ImportManualLicense(message.at("key").get<std::string>());
        } else if (type == "clear_license") {
            ctx.sync->ClearLocalLicense();
        } else if (type == "refresh_status") {
            ctx.sync->RefreshServerStatus();
        }
    } catch (const std::exception& error) {
        ctx.lastErrorCode = "PROTO_BAD_REQUEST";
        ctx.lastError = error.what();
        RefreshUi(ctx);
    }
}

void OpenSettingsNow(AppContext& ctx) {
    if (ctx.settings) {
        ctx.settings->Show();
        return;
    }
    sundeck::win::SettingsWindowCallbacks callbacks;
    callbacks.buildState = [&ctx] { return ctx.BuildStateJson(); };
    callbacks.onCommand = [&ctx](const nlohmann::json& message,
                                 const std::vector<std::wstring>& files) {
        HandleUiCommand(ctx, message, files);
    };
    ctx.settings = std::make_unique<sundeck::win::SettingsWindow>(std::move(callbacks));
    if (!ctx.settings->Create(ctx.instance)) {
        ctx.settings.reset();
        ctx.tray.ShowBalloon(L"设置页打开失败", L"WebView2 Runtime 或 ui 资源缺失，详见日志");
    }
}

nlohmann::json* FindUpload(AppContext& ctx, const std::string& id) {
    for (auto& upload : ctx.uploads) {
        if (upload.value("id", "") == id) return &upload;
    }
    return nullptr;
}

void HandleSyncEvent(AppContext& ctx, const nlohmann::json& event) {
    const auto type = event.value("type", "");
    if (type == "credentials") {
        ctx.paired = event.value("paired", false);
        if (ctx.paired) {
            ctx.serverName = event.value("server_name", "");
            ctx.host = event.value("host", "");
            ctx.port = event.value("port", static_cast<std::uint16_t>(48100));
            ctx.certSha256 = event.value("cert_sha256", "");
            ctx.clientId = event.value("client_id", "");
            ctx.lastError.clear();
            ctx.lastErrorCode.clear();
        } else {
            ctx.serverName.clear();
            ctx.host.clear();
            ctx.certSha256.clear();
            ctx.clientId.clear();
        }
    } else if (type == "sync_state") {
        ctx.syncState = event.value("state", "disconnected");
        if (event.contains("code") && !event.at("code").get<std::string>().empty()) {
            ctx.lastErrorCode = event.at("code").get<std::string>();
        }
    } else if (type == "error") {
        ctx.lastErrorCode = event.value("code", "PROTO_INTERNAL_ERROR");
        ctx.lastError = event.value("message", "Unknown error");
        ctx.tray.ShowBalloon(L"SunDeck 同步提示", Utf8ToWide(ctx.lastError));
    } else if (type == "clipboard") {
        ctx.lastClipboard = event;
    } else if (type == "license") {
        nlohmann::json clean = event;
        clean.erase("type");
        ctx.license = std::move(clean);
    } else if (type == "license_feedback") {
        nlohmann::json clean = event;
        clean.erase("type");
        ctx.licenseFeedback = std::move(clean);
    } else if (type.starts_with("upload_")) {
        const auto id = event.value("id", "");
        auto* upload = FindUpload(ctx, id);
        if (type == "upload_queued") {
            if (upload == nullptr) {
                ctx.uploads.push_back({{"id", id}, {"name", event.value("name", "")},
                                       {"state", "queued"}, {"sent_bytes", 0},
                                       {"total_bytes", event.value("size_bytes", 0)},
                                       {"sha256", nullptr}});
                upload = &ctx.uploads.back();
            }
        }
        if (upload != nullptr) {
            if (type == "upload_progress") {
                (*upload)["state"] = "uploading";
                (*upload)["sent_bytes"] = event.value("sent_bytes", 0ULL);
                (*upload)["total_bytes"] = event.value("total_bytes", 0ULL);
            } else if (type == "upload_complete") {
                (*upload)["state"] = "complete";
                (*upload)["saved_name"] = event.value("saved_name", "");
                (*upload)["sha256"] = event.value("sha256", "");
                (*upload)["sent_bytes"] = event.value("size_bytes", 0ULL);
                (*upload)["total_bytes"] = event.value("size_bytes", 0ULL);
            } else if (type == "upload_error") {
                (*upload)["state"] = "error";
                (*upload)["error"] = event.value("message", "Upload failed");
            }
        }
        if (ctx.uploads.size() > 20) ctx.uploads.erase(ctx.uploads.begin());
        UpdateDropStatus(ctx);
    }
    RefreshUi(ctx);
}

LRESULT CALLBACK HiddenWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto* ctx = g_ctx;
    if (ctx == nullptr) return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    if (msg == ctx->taskbarCreatedMsg && ctx->taskbarCreatedMsg != 0) {
        ctx->tray.HandleTaskbarRestart();
        return 0;
    }
    switch (msg) {
        case sundeck::win::WM_SUNDECK_TRAY:
            if (lParam == WM_LBUTTONDBLCLK) {
                OpenSettingsNow(*ctx);
            } else if (lParam == WM_RBUTTONUP || lParam == WM_CONTEXTMENU) {
                const int command = ctx->tray.ShowContextMenu(
                    {ctx->syncState == "connected", ctx->clipboardPaused, ctx->dropPillEnabled});
                if (command == sundeck::win::kTrayCmdSettings) OpenSettingsNow(*ctx);
                if (command == sundeck::win::kTrayCmdSendFiles) SendFilesWithDialog(*ctx);
                if (command == sundeck::win::kTrayCmdDropPill) SetDropPillVisible(*ctx, !ctx->dropPillEnabled);
                if (command == sundeck::win::kTrayCmdClipboardPause) SetClipboardPaused(*ctx, !ctx->clipboardPaused);
                if (command == sundeck::win::kTrayCmdExit) ::DestroyWindow(hwnd);
            }
            return 0;
        case sundeck::win::WM_SUNDECK_SYNC_EVENT: {
            std::unique_ptr<nlohmann::json> event(reinterpret_cast<nlohmann::json*>(lParam));
            HandleSyncEvent(*ctx, *event);
            return 0;
        }
        case sundeck::win::WM_SUNDECK_REMOTE_TEXT: {
            std::unique_ptr<RemoteTextPayload> payload(reinterpret_cast<RemoteTextPayload*>(lParam));
            try {
                ctx->clipboard.ApplyRemoteText(payload->text, payload->sha256);
                return 0;
            } catch (const std::exception&) {
                return 1;
            }
        }
        case sundeck::win::WM_SUNDECK_REMOTE_IMAGE: {
            std::unique_ptr<RemoteImagePayload> payload(reinterpret_cast<RemoteImagePayload*>(lParam));
            try {
                ctx->clipboard.ApplyRemoteImage(payload->bytes, payload->mime, payload->sha256);
                return 0;
            } catch (const std::exception&) {
                return 1;
            }
        }
        case WM_CLIPBOARDUPDATE:
            ctx->clipboard.HandleClipboardUpdate();
            return 0;
        case WM_HOTKEY:
            if (wParam == sundeck::win::kFileHotkeyId) {
                EnqueueFiles(*ctx, sundeck::win::ExplorerSelectionOrDialog(hwnd));
            }
            return 0;
        case WM_TIMER:
            if (wParam == kFocusTimer) {
                const bool focused = sundeck::win::IsMoonlightForeground();
                if (focused && ctx->moonlightPath.empty()) {
                    if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
                        ctx->moonlightPath = *detected;
                        SaveSettings(*ctx);
                    }
                }
                if (focused != ctx->moonlightFocused) {
                    ctx->moonlightFocused = focused;
                    RefreshUi(*ctx);
                }
            }
            return 0;
        case WM_ENDSESSION:
            if (wParam != 0) ::DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            ::PostQuitMessage(0);
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

int RunSundeck(HINSTANCE instance, PWSTR cmdLine) {
    const HANDLE mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
    if (mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
        ::CloseHandle(mutex);
        ::MessageBoxW(nullptr, L"SunDeck 已在运行中（请检查系统托盘图标）。", L"SunDeck",
                      MB_OK | MB_ICONINFORMATION);
        return 0;
    }
    const HRESULT comInit = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    AppContext ctx;
    ctx.instance = instance;
    g_ctx = &ctx;
    ctx.taskbarCreatedMsg = ::RegisterWindowMessageW(L"TaskbarCreated");
    ctx.settingsPath = LocalAppDataSunDeck() / L"sync_settings.json";
    std::filesystem::create_directories(ctx.settingsPath.parent_path());

    if (!sundeck::log::Initialize((LocalAppDataSunDeck() / L"logs").wstring())) {
        sundeck::log::Log()->error("failed to open rotating log file");
    }
    sundeck::log::Log()->info("SunDeck Win Companion starting (Milestone 4)");
    LoadSettings(ctx);
    std::error_code moonlightPathError;
    if (!ctx.moonlightPath.empty() &&
        (!sundeck::win::IsMoonlightExecutablePath(ctx.moonlightPath) ||
         !std::filesystem::is_regular_file(ctx.moonlightPath, moonlightPathError) || moonlightPathError)) {
        ctx.moonlightPath.clear();
    }
    if (ctx.moonlightPath.empty()) {
        if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
            ctx.moonlightPath = *detected;
        }
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &HiddenWndProc;
    wc.hInstance = instance;
    wc.lpszClassName = kHiddenWindowClass;
    if (::RegisterClassExW(&wc) == 0) return 1;
    ctx.window = ::CreateWindowExW(WS_EX_TOOLWINDOW, kHiddenWindowClass, L"SunDeck", WS_OVERLAPPED,
                                   0, 0, 0, 0, nullptr, nullptr, instance, nullptr);
    if (ctx.window == nullptr) return 1;
    if (!ctx.tray.Create(ctx.window, instance, 1)) sundeck::log::Log()->error("tray creation failed");

    sundeck::sync::SyncClientService::Callbacks callbacks;
    callbacks.onEvent = [&ctx](const nlohmann::json& event) {
        auto* copy = new nlohmann::json(event);
        if (!::PostMessageW(ctx.window, sundeck::win::WM_SUNDECK_SYNC_EVENT, 0,
                            reinterpret_cast<LPARAM>(copy))) {
            delete copy;
        }
    };
    callbacks.onRemoteText = [&ctx](const std::string& text, const std::string& sha256) {
        auto* payload = new RemoteTextPayload{text, sha256};
        if (!::IsWindow(ctx.window)) {
            delete payload;
            throw std::runtime_error("main window is unavailable");
        }
        if (::SendMessageW(ctx.window, sundeck::win::WM_SUNDECK_REMOTE_TEXT, 0,
                           reinterpret_cast<LPARAM>(payload)) != 0) {
            throw std::runtime_error("Windows rejected remote text clipboard");
        }
    };
    callbacks.onRemoteImage = [&ctx](const std::vector<std::byte>& bytes,
                                     const std::string& mime, const std::string& sha256) {
        auto* payload = new RemoteImagePayload{bytes, mime, sha256};
        if (!::IsWindow(ctx.window)) {
            delete payload;
            throw std::runtime_error("main window is unavailable");
        }
        if (::SendMessageW(ctx.window, sundeck::win::WM_SUNDECK_REMOTE_IMAGE, 0,
                           reinterpret_cast<LPARAM>(payload)) != 0) {
            throw std::runtime_error("Windows rejected remote image clipboard");
        }
    };
    ctx.sync = std::make_unique<sundeck::sync::SyncClientService>(
        sundeck::sync::CredentialStore::Default(), std::move(callbacks));
    ctx.clipboard.SetPaused(ctx.clipboardPaused);
    ctx.sync->SetClipboardPaused(ctx.clipboardPaused);
    if (!ctx.clipboard.Start(ctx.window,
            [&ctx](std::string text, std::string sha256) { ctx.sync->SendLocalText(std::move(text), std::move(sha256)); },
            [&ctx](std::vector<std::byte> png, std::string sha256) { ctx.sync->SendLocalImage(std::move(png), std::move(sha256)); })) {
        sundeck::log::Log()->error("AddClipboardFormatListener failed");
    }
    ctx.dropPill = std::make_unique<sundeck::win::DropPillWindow>(
        [&ctx](std::vector<std::wstring> files) { EnqueueFiles(ctx, files); });
    if (!ctx.dropPill->Create(instance)) sundeck::log::Log()->error("drop pill creation failed");
    ctx.dropPill->Show(ctx.dropPillEnabled);
    (void)ApplyHotkey(ctx, ctx.hotkey);
    ctx.sync->Start();
    ctx.moonlightFocused = sundeck::win::IsMoonlightForeground();
    ::SetTimer(ctx.window, kFocusTimer, 500, nullptr);
    if (cmdLine != nullptr && ::wcsstr(cmdLine, L"--settings") != nullptr) OpenSettingsNow(ctx);

    MSG msg;
    while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
        ::TranslateMessage(&msg);
        ::DispatchMessageW(&msg);
    }

    ::KillTimer(ctx.window, kFocusTimer);
    ::UnregisterHotKey(ctx.window, sundeck::win::kFileHotkeyId);
    ctx.settings.reset();
    ctx.sync.reset();
    ctx.clipboard.Stop();
    ctx.dropPill.reset();
    ctx.tray.Remove();
    g_ctx = nullptr;
    sundeck::log::Shutdown();
    if (SUCCEEDED(comInit)) ::CoUninitialize();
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
