// WebView2 host implementation. All COM objects and callbacks live on the
// main STA thread; handlers are minimal ref-counted implementations.

#include "ui/SettingsWindow.hpp"
#include "ui/FileTransferWindowLayout.hpp"

#include "ui/WinI18n.hpp"
#include "ui/WebViewFileDrop.hpp"

#include <dwmapi.h>

#include <atomic>
#include <functional>
#include <utility>

#include "logging/AsyncLogger.hpp"

namespace sundeck::win {

namespace {

constexpr wchar_t kWindowClassName[] = L"SunDeckSettingsWindow";
constexpr wchar_t kWindowTitle[] = L"SunDeck";
constexpr int kLogicalWindowWidth = 540;
constexpr int kLogicalWindowHeight = 640;
constexpr int kLogicalMinWidth = 540;
constexpr int kLogicalMinHeight = 580;
constexpr wchar_t kVirtualHost[] = L"app.sundeck.local";

bool SystemPrefersDarkTheme() {
    DWORD value = 1;
    DWORD size = sizeof(value);
    const LSTATUS status = ::RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme",
        RRF_RT_REG_DWORD,
        nullptr,
        &value,
        &size);
    return status == ERROR_SUCCESS && value == 0;
}

void ApplyNativeTitleBarTheme(HWND hwnd, std::string_view preference) {
    if (hwnd == nullptr) return;
    const BOOL darkMode = preference == "dark" ||
        (preference == "system" && SystemPrefersDarkTheme());
    // DWMWA_USE_IMMERSIVE_DARK_MODE (20 on Win10 20H1+/Win11, fallback 19).
    if (FAILED(::DwmSetWindowAttribute(hwnd, 20, &darkMode, sizeof(darkMode)))) {
        (void)::DwmSetWindowAttribute(hwnd, 19, &darkMode, sizeof(darkMode));
    }
    (void)::RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_FRAME);
}

int ScaleForDpi(int logicalPx, UINT dpi) {
    return ::MulDiv(logicalPx, static_cast<int>(dpi), 96);
}

// Fallback page shown when frontend/dist has not been copied to ui\ yet.
const wchar_t* FallbackPageHtml() {
    return i18n::W(
        LR"html(<html><head><meta charset="utf-8"><title>SunDeck</title>
<style>:root{color-scheme:light dark}body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
background:#F7F8FA;color:#111318;font-family:"Segoe UI Variable Text","Segoe UI",system-ui,sans-serif}
@media(prefers-color-scheme:dark){body{background:#111214;color:#F2F4F8}.card{background:#181A1E;border-color:rgba(255,255,255,.1)}}
.card{max-width:440px;padding:28px;border-radius:12px;background:#FFFFFF;border:1px solid rgba(15,23,42,.1)}
h1{font-size:16px;margin:0 0 10px}p{line-height:1.6;opacity:.78;margin:8px 0;font-size:13px}
code{padding:2px 6px;border-radius:5px;font-size:12px}</style></head>
<body><div class="card"><h1>SunDeck UI Assets Not Ready</h1>
<p>Frontend assets have not been copied into the <code>ui\</code> folder next to the executable.</p>
<p>Run <code>scripts\build-win.ps1</code> and reopen this window. Background sync is unaffected.</p></div></body></html>)html",
        LR"html(<html><head><meta charset="utf-8"><title>SunDeck</title>
<style>:root{color-scheme:light dark}body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
background:#F7F8FA;color:#111318;font-family:"Segoe UI Variable Text","Segoe UI",system-ui,sans-serif}
@media(prefers-color-scheme:dark){body{background:#111214;color:#F2F4F8}.card{background:#181A1E;border-color:rgba(255,255,255,.1)}}
.card{max-width:440px;padding:28px;border-radius:12px;background:#FFFFFF;border:1px solid rgba(15,23,42,.1)}
h1{font-size:16px;margin:0 0 10px}p{line-height:1.6;opacity:.78;margin:8px 0;font-size:13px}
code{padding:2px 6px;border-radius:5px;font-size:12px}</style></head>
<body><div class="card"><h1>SunDeck 界面资源未就绪</h1>
<p>前端资源尚未复制到程序目录的 <code>ui\</code> 文件夹。</p>
<p>请运行 <code>scripts\build-win.ps1</code> 后重新打开本窗口。后台同步服务不受影响。</p></div></body></html>)html");
}

std::filesystem::path ModuleDirectory() {
    wchar_t path[MAX_PATH] = {};
    ::GetModuleFileNameW(nullptr, path, MAX_PATH);
    return std::filesystem::path(path).parent_path();
}

// Resolves WebView2Loader.dll at runtime (documented export of the WebView2
// SDK loader; no import library needed).
using PFN_CreateCoreWebView2EnvironmentWithOptions = HRESULT(STDMETHODCALLTYPE*)(
    PCWSTR browserExecutableFolder, PCWSTR userDataFolder,
    ICoreWebView2EnvironmentOptions* options,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler* handler);

PFN_CreateCoreWebView2EnvironmentWithOptions ResolveLoader() {
    const HMODULE lib = ::LoadLibraryW(L"WebView2Loader.dll");
    if (lib == nullptr) {
        return nullptr;
    }
    return reinterpret_cast<PFN_CreateCoreWebView2EnvironmentWithOptions>(
        ::GetProcAddress(lib, "CreateCoreWebView2EnvironmentWithOptions"));
}

// ---- Minimal COM callback base (ref-counted, self-deleting) ----------------

template <typename Interface>
class ComHandlerBase : public Interface {
public:
    // IUnknown
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (ppv == nullptr) {
            return E_POINTER;
        }
        if (riid == IID_IUnknown || riid == __uuidof(Interface)) {
            *ppv = static_cast<Interface*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override {
        return refCount_.fetch_add(1, std::memory_order_relaxed) + 1;
    }
    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG remaining =
            refCount_.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (remaining == 0) {
            delete this;
        }
        return remaining;
    }

protected:
    ComHandlerBase() = default;
    virtual ~ComHandlerBase() = default;
    ComHandlerBase(const ComHandlerBase&) = delete;
    ComHandlerBase& operator=(const ComHandlerBase&) = delete;

private:
    std::atomic<ULONG> refCount_{1};
};

class EnvironmentHandler final
    : public ComHandlerBase<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler> {
public:
    using Fn = std::function<void(HRESULT, ICoreWebView2Environment*)>;
    explicit EnvironmentHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode,
                                     ICoreWebView2Environment* environment) override {
        fn_(errorCode, environment);
        return S_OK;
    }
private:
    Fn fn_;
};

class ControllerHandler final
    : public ComHandlerBase<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler> {
public:
    using Fn = std::function<void(HRESULT, ICoreWebView2Controller*)>;
    explicit ControllerHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode,
                                    ICoreWebView2Controller* controller) override {
        fn_(errorCode, controller);
        return S_OK;
    }
private:
    Fn fn_;
};

class WebMessageHandler final
    : public ComHandlerBase<ICoreWebView2WebMessageReceivedEventHandler> {
public:
    using Fn = std::function<void(ICoreWebView2WebMessageReceivedEventArgs*)>;
    explicit WebMessageHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2* /*sender*/,
                                    ICoreWebView2WebMessageReceivedEventArgs* args) override {
        fn_(args);
        return S_OK;
    }
private:
    Fn fn_;
};

}  // namespace

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

SettingsWindow::SettingsWindow(SettingsWindowCallbacks callbacks, Page page)
    : callbacks_(std::move(callbacks)), page_(page) {}

SettingsWindow::~SettingsWindow() {
    Destroy();
}

std::wstring SettingsWindow::Utf8ToWide(std::string_view utf8) {
    const int len = ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                              static_cast<int>(utf8.size()), out.data(), len);
    }
    return out;
}

std::string SettingsWindow::WideToUtf8(const wchar_t* wide) {
    if (wide == nullptr) {
        return {};
    }
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0,
                                          nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len - 1 : 0), '\0');
    if (len > 1) {
        ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), len, nullptr,
                              nullptr);
    }
    return out;
}

bool SettingsWindow::Create(HINSTANCE instance, const std::filesystem::path& userDataDir) {
    static bool classRegistered = false;
    if (!classRegistered) {
        // Theme-colored backdrop (#0b1220) so the pre-WebView2 flash matches
        // the React page instead of a pure-black flash. Class brushes live as
        // long as the class, so the brush intentionally leaks for the process
        // lifetime.
        static const HBRUSH kBackdrop = ::CreateSolidBrush(
            SystemPrefersDarkTheme() ? RGB(17, 18, 20) : RGB(247, 248, 250));
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.style = CS_HREDRAW | CS_VREDRAW;
        wc.lpfnWndProc = &SettingsWindow::WndProcThunk;
        wc.hInstance = instance;
        wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
        wc.hIcon = ::LoadIconW(instance, MAKEINTRESOURCEW(1));
        wc.hbrBackground = kBackdrop;
        wc.lpszClassName = kWindowClassName;
        if (::RegisterClassExW(&wc) == 0) {
            return false;
        }
        classRegistered = true;
    }

    const UINT sysDpi = ::GetDpiForSystem();
    const int winW = ScaleForDpi(page_ == Page::FileTransfers ? 920 : kLogicalWindowWidth, sysDpi);
    const int winH = ScaleForDpi(page_ == Page::FileTransfers ? 620 : kLogicalWindowHeight, sysDpi);
    const int x = (::GetSystemMetrics(SM_CXSCREEN) - winW) / 2;
    const int y = (::GetSystemMetrics(SM_CYSCREEN) - winH) / 2;
    hwnd_ = ::CreateWindowExW(
        0, kWindowClassName, page_ == Page::FileTransfers ? L"SunDeck · File Transfers" : kWindowTitle,
        WS_OVERLAPPEDWINDOW & ~WS_MAXIMIZEBOX,
        x > 0 ? x : 64, y > 0 ? y : 64, winW, winH, nullptr,
        nullptr, instance, this);
    if (hwnd_ == nullptr) {
        return false;
    }
    ApplyNativeTitleBarTheme(hwnd_, themePreference_);

    uiDir_ = ModuleDirectory() / L"ui";

    const auto create = ResolveLoader();
    if (create == nullptr) {
        sundeck::log::Log()->error("WebView2Loader.dll not found next to exe");
        ::DestroyWindow(hwnd_);
        return false;
    }
    const HRESULT hr = create(
        nullptr, userDataDir.c_str(), nullptr,
        new EnvironmentHandler([this](HRESULT result,
                                       ICoreWebView2Environment* environment) {
            OnEnvironmentReady(result, environment);
        }));
    if (FAILED(hr)) {
        sundeck::log::Log()->error(
            "CreateCoreWebView2EnvironmentWithOptions failed hr={:#x}",
            static_cast<unsigned>(hr));
        return false;
    }
    sundeck::log::Log()->info("webview2 environment requested");
    return true;
}

void SettingsWindow::OnEnvironmentReady(HRESULT result,
                                        ICoreWebView2Environment* environment) {
    if (FAILED(result) || environment == nullptr) {
        sundeck::log::Log()->error("webview2 environment failed hr={:#x}",
                                   static_cast<unsigned>(result));
        return;
    }
    environment_ = environment;
    const HRESULT hr = environment_->CreateCoreWebView2Controller(
        hwnd_, new ControllerHandler([this](HRESULT createResult,
                                             ICoreWebView2Controller* controller) {
            OnControllerReady(createResult, controller);
        }));
    if (FAILED(hr)) {
        sundeck::log::Log()->error("CreateCoreWebView2Controller failed hr={:#x}",
                                   static_cast<unsigned>(hr));
    }
}

void SettingsWindow::OnControllerReady(HRESULT result,
                                       ICoreWebView2Controller* controller) {
    if (FAILED(result) || controller == nullptr) {
        sundeck::log::Log()->error("webview2 controller failed hr={:#x}",
                                   static_cast<unsigned>(result));
        return;
    }
    controller_ = controller;
    if (controller_->get_CoreWebView2(&webview_) != S_OK || !webview_) {
        sundeck::log::Log()->error("get_CoreWebView2 failed");
        return;
    }

    // Register the bridge before navigation so no early message is missed.
    const HRESULT hook = webview_->add_WebMessageReceived(
        new WebMessageHandler(
            [this](ICoreWebView2WebMessageReceivedEventArgs* args) {
                OnWebMessage(args);
            }),
        &messageToken_);
    messageHooked_ = SUCCEEDED(hook);

    PreventWebViewFileNavigation(webview_.get());
    NavigateToBuiltFrontend();
    ResizeWebView();
    ::ShowWindow(hwnd_, SW_SHOW);
    ::UpdateWindow(hwnd_);
    // The controller completed while the host window was still hidden, so the
    // WebView2 widget was created invisible; showing the parent does NOT
    // restore it automatically — flip it explicitly (and keep it synced in
    // WM_SHOWWINDOW below).
    if (controller_) {
        (void)controller_->put_IsVisible(TRUE);
    }
    sundeck::log::Log()->info("webview2 ready, settings page loaded");
}

void SettingsWindow::NavigateToBuiltFrontend() {
    std::error_code ec;
    const bool hasFrontend =
        std::filesystem::exists(uiDir_ / L"index.html", ec) && !ec;
    if (!hasFrontend) {
        webview_->NavigateToString(FallbackPageHtml());
        return;
    }
    // Map the virtual host to the local folder and navigate. ICoreWebView2_3
    // introduced SetVirtualHostNameToFolderMapping.
    wil::com_ptr<ICoreWebView2_3> webview3;
    if (SUCCEEDED(webview_.try_query_to(webview3.put())) && webview3) {
        webview3->SetVirtualHostNameToFolderMapping(
            kVirtualHost, uiDir_.c_str(),
            COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
    }
    const auto pagePath = page_ == Page::FileTransfers ? L"/index.html?view=transfer" : L"/index.html";
    webview_->Navigate((std::wstring(L"https://") + kVirtualHost + pagePath).c_str());
}

void SettingsWindow::ResizeWebView() {
    if (!controller_ || hwnd_ == nullptr) {
        return;
    }
    RECT rc{};
    if (::GetClientRect(hwnd_, &rc) == FALSE) {
        return;
    }
    controller_->put_Bounds({rc.left, rc.top, rc.right, rc.bottom});
}

void SettingsWindow::Show() {
    if (hwnd_ == nullptr) {
        return;
    }
    ::ShowWindow(hwnd_, SW_SHOW);
    ::SetForegroundWindow(hwnd_);
    if (controller_) {
        (void)controller_->put_IsVisible(TRUE);
    }
    if (webview_) {
        PushState(callbacks_.buildState());
    }
}

void SettingsWindow::ShowTransfer(HWND origin, bool verifiedStream, std::function<bool()> originStillCurrent) {
    if (!hwnd_ || page_ != Page::FileTransfers) return;
    if (!::IsWindowVisible(hwnd_)) {
        transferOrigin_ = origin == hwnd_ ? nullptr : origin;
        transferOriginProcess_ = 0;
        transferOriginThread_ = transferOrigin_ ? ::GetWindowThreadProcessId(transferOrigin_, &transferOriginProcess_) : 0;
        transferOriginStillCurrent_ = std::move(originStillCurrent);
        const auto monitor = ::MonitorFromWindow(transferOrigin_ ? transferOrigin_ : hwnd_, MONITOR_DEFAULTTONEAREST);
        MONITORINFO info{sizeof(MONITORINFO)};
        if (monitor != transferMonitor_ && ::GetMonitorInfoW(monitor, &info)) {
            const auto dpi = transferOrigin_ ? ::GetDpiForWindow(transferOrigin_) : ::GetDpiForWindow(hwnd_);
            const auto bounds = TransferWindowPlacement(info.rcWork.left, info.rcWork.top, info.rcWork.right,
                                                       info.rcWork.bottom, dpi ? dpi : 96);
            ::SetWindowPos(hwnd_, verifiedStream ? HWND_TOPMOST : HWND_NOTOPMOST,
                           bounds.x, bounds.y, bounds.width, bounds.height, SWP_NOACTIVATE);
            transferMonitor_ = monitor;
        } else {
            ::SetWindowPos(hwnd_, verifiedStream ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
                           SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
    Show();
}

void SettingsWindow::HideTransfer() {
    if (!hwnd_ || page_ != Page::FileTransfers) return;
    DWORD actualProcess = 0;
    const auto actualThread = transferOrigin_ ? ::GetWindowThreadProcessId(transferOrigin_, &actualProcess) : 0;
    const bool sameOrigin = actualThread != 0 && actualThread == transferOriginThread_ &&
        actualProcess == transferOriginProcess_ && ::IsWindowVisible(transferOrigin_) && !::IsIconic(transferOrigin_);
    const bool restore = CanReturnTransferFocus(::GetForegroundWindow() == hwnd_, sameOrigin,
        transferOriginStillCurrent_ && transferOriginStillCurrent_());
    const auto origin = std::exchange(transferOrigin_, nullptr);
    transferOriginStillCurrent_ = {};
    ::SetWindowPos(hwnd_, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    ::ShowWindow(hwnd_, SW_HIDE);
    if (restore) ::SetForegroundWindow(origin);
}

void SettingsWindow::PushState(const nlohmann::json& state) {
    if (!webview_) {
        return;
    }
    if (page_ == Page::FileTransfers) {
        webview_->PostWebMessageAsJson(Utf8ToWide(state.dump()).c_str());
        return;
    }
    nlohmann::json envelope;
    envelope["type"] = "state";
    envelope["payload"] = state;
    webview_->PostWebMessageAsJson(Utf8ToWide(envelope.dump()).c_str());
}

void SettingsWindow::OnWebMessage(
    ICoreWebView2WebMessageReceivedEventArgs* args) {
    wil::unique_cotaskmem_string raw;
    if (args->get_WebMessageAsJson(&raw) != S_OK || raw == nullptr) {
        return;
    }
    nlohmann::json msg = nlohmann::json::parse(WideToUtf8(raw.get()), nullptr,
                                               false);
    if (msg.is_discarded() || !msg.is_object() || !msg.contains("type") ||
        !msg["type"].is_string()) {
        return;
    }
    const auto type = msg["type"].get<std::string>();
    if (page_ == Page::FileTransfers) {
        wil::unique_cotaskmem_string source;
        const auto allowed = std::wstring(L"https://") + kVirtualHost + L"/index.html?view=transfer";
        if (args->get_Source(&source) != S_OK || !source || allowed != source.get()) return;
        if (type == "hide_file_transfers") {
            HideTransfer();
            return;
        }
        if (type != "get_state" && type != "set_native_theme" && !type.starts_with("transfer_")) return;
    }
    if (type == "get_state") {
        PushState(callbacks_.buildState());
        return;
    }
    if (type == "set_native_theme") {
        const auto preference = msg.find("theme");
        if (preference != msg.end() && preference->is_string() &&
            (*preference == "system" || *preference == "light" || *preference == "dark")) {
            themePreference_ = preference->get<std::string>();
            ApplyNativeTitleBarTheme(hwnd_, themePreference_);
            if (callbacks_.onCommand) callbacks_.onCommand(msg, {});
        }
        return;
    }
    std::vector<std::wstring> files;
    if (type == "upload_files") {
        wil::com_ptr<ICoreWebView2WebMessageReceivedEventArgs2> args2;
        wil::com_ptr<ICoreWebView2ObjectCollectionView> objects;
        if (SUCCEEDED(args->QueryInterface(IID_PPV_ARGS(args2.put()))) && args2 &&
            SUCCEEDED(args2->get_AdditionalObjects(objects.put())) && objects) {
            UINT count = 0;
            if (SUCCEEDED(objects->get_Count(&count))) {
                for (UINT i = 0; i < count; ++i) {
                    wil::com_ptr<IUnknown> item;
                    wil::com_ptr<ICoreWebView2File> file;
                    wil::unique_cotaskmem_string path;
                    if (SUCCEEDED(objects->GetValueAtIndex(i, item.put())) && item &&
                        SUCCEEDED(item.try_query_to(file.put())) && file &&
                        SUCCEEDED(file->get_Path(path.put())) && path) {
                        files.emplace_back(path.get());
                    }
                }
            }
        }
    }
    if (callbacks_.onCommand) callbacks_.onCommand(msg, files);
}

void SettingsWindow::Destroy() {
    if (messageHooked_ && webview_) {
        webview_->remove_WebMessageReceived(messageToken_);
        messageHooked_ = false;
    }
    if (controller_) {
        (void)controller_->Close();
    }
    controller_.reset();
    webview_.reset();
    environment_.reset();
    if (hwnd_ != nullptr) {
        ::DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

// ---------------------------------------------------------------------------
// Window procedure
// ---------------------------------------------------------------------------

LRESULT CALLBACK SettingsWindow::WndProcThunk(HWND hwnd, UINT msg,
                                              WPARAM wParam, LPARAM lParam) {
    if (msg == WM_NCCREATE) {
        const auto* create = reinterpret_cast<CREATESTRUCTW*>(lParam);
        ::SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                            reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* self = reinterpret_cast<SettingsWindow*>(
        ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self != nullptr) {
        return self->WndProc(hwnd, msg, wParam, lParam);
    }
    return ::DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT SettingsWindow::WndProc(HWND hwnd, UINT msg, WPARAM wParam,
                               LPARAM lParam) {
    switch (msg) {
        case WM_SIZE:
            ResizeWebView();
            return 0;
        case WM_SHOWWINDOW:
            // Keep the WebView2 widget visibility in sync with the host window
            // (hidden while the tray app hides the window, visible when shown)
            // so the browser pauses work when hidden and paints when shown.
            if (controller_) {
                (void)controller_->put_IsVisible(wParam != FALSE ? TRUE : FALSE);
            }
            return 0;
        case WM_SETTINGCHANGE:
            ApplyNativeTitleBarTheme(hwnd, themePreference_);
            return 0;
        case WM_DPICHANGED:
            if (page_ == Page::FileTransfers) {
                const auto* suggested = reinterpret_cast<const RECT*>(lParam);
                MONITORINFO info{sizeof(MONITORINFO)};
                const auto monitor = ::MonitorFromRect(suggested, MONITOR_DEFAULTTONEAREST);
                if (::GetMonitorInfoW(monitor, &info)) {
                    const int width = std::min(suggested->right - suggested->left, info.rcWork.right - info.rcWork.left);
                    const int height = std::min(suggested->bottom - suggested->top, info.rcWork.bottom - info.rcWork.top);
                    const int x = std::clamp<int>(suggested->left, info.rcWork.left, info.rcWork.right - width);
                    const int y = std::clamp<int>(suggested->top, info.rcWork.top, info.rcWork.bottom - height);
                    ::SetWindowPos(hwnd, nullptr, x, y, width, height, SWP_NOACTIVATE | SWP_NOZORDER);
                    transferMonitor_ = monitor;
                }
                return 0;
            }
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
        case WM_GETMINMAXINFO: {
            auto* mmi = reinterpret_cast<MINMAXINFO*>(lParam);
            const UINT dpi = hwnd != nullptr ? ::GetDpiForWindow(hwnd) : ::GetDpiForSystem();
            if (page_ == Page::FileTransfers) {
                MONITORINFO info{sizeof(MONITORINFO)};
                if (::GetMonitorInfoW(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &info)) {
                    const auto bounds = TransferWindowPlacement(info.rcWork.left, info.rcWork.top, info.rcWork.right,
                                                               info.rcWork.bottom, dpi ? dpi : 96);
                    mmi->ptMinTrackSize.x = bounds.minimumWidth;
                    mmi->ptMinTrackSize.y = bounds.minimumHeight;
                }
                return 0;
            }
            mmi->ptMinTrackSize.x = ScaleForDpi(kLogicalMinWidth, dpi);
            mmi->ptMinTrackSize.y = ScaleForDpi(kLogicalMinHeight, dpi);
            return 0;
        }
        case WM_CLOSE:
            // Windows are hidden so their state and work survive Close.
            if (page_ == Page::FileTransfers) HideTransfer();
            else ::ShowWindow(hwnd, SW_HIDE);
            return 0;
        case WM_DESTROY:
            hwnd_ = nullptr;
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

}  // namespace sundeck::win
