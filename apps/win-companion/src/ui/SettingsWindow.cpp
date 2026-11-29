// WebView2 host implementation. All COM objects and callbacks live on the
// main STA thread; handlers are minimal ref-counted implementations.

#include "ui/SettingsWindow.hpp"

#include <atomic>
#include <functional>
#include <utility>

#include "logging/AsyncLogger.hpp"

namespace sundeck::win {

namespace {

constexpr wchar_t kWindowClassName[] = L"SunDeckSettingsWindow";
constexpr wchar_t kWindowTitle[] = L"SunDeck 设置";
constexpr int kWindowWidth = 980;
constexpr int kWindowHeight = 780;
constexpr wchar_t kVirtualHost[] = L"app.sundeck.local";

// Fallback page shown when frontend/dist has not been copied to ui\ yet.
const wchar_t* kFallbackPage =
    LR"html(<html><head><meta charset="utf-8"><title>SunDeck</title>
<style>body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
background:#0f172a;color:#e2e8f0;font-family:"Segoe UI",system-ui,sans-serif}
.card{max-width:560px;padding:40px;border-radius:16px;background:#1e293b;box-shadow:0 8px 32px rgba(0,0,0,.4)}
h1{font-size:20px;margin:0 0 12px}p{line-height:1.6;color:#94a3b8;margin:8px 0}
code{background:#0f172a;padding:2px 6px;border-radius:6px;color:#7dd3fc;font-size:13px}</style></head>
<body><div class="card"><h1>SunDeck 设置页资源未就绪</h1>
<p>设置页前端（React）尚未构建或未复制到程序目录的 <code>ui\</code> 文件夹。</p>
<p>请在仓库的 <code>apps\win-companion\frontend</code> 目录执行：</p>
<p><code>npm install</code><br><code>npm run build</code></p>
<p>随后重新构建或运行 <code>scripts\build-win.ps1</code>，再重新打开本窗口。</p>
<p>同步服务不受影响，仍在后台运行。</p></div></body></html>)html";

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

SettingsWindow::SettingsWindow(SettingsWindowCallbacks callbacks)
    : callbacks_(std::move(callbacks)) {}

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

bool SettingsWindow::Create(HINSTANCE instance) {
    static bool classRegistered = false;
    if (!classRegistered) {
        // Theme-colored backdrop (#0b1220) so the pre-WebView2 flash matches
        // the React page instead of a pure-black flash. Class brushes live as
        // long as the class, so the brush intentionally leaks for the process
        // lifetime.
        static const HBRUSH kBackdrop = ::CreateSolidBrush(RGB(11, 18, 32));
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

    const int x = (::GetSystemMetrics(SM_CXSCREEN) - kWindowWidth) / 2;
    const int y = (::GetSystemMetrics(SM_CYSCREEN) - kWindowHeight) / 2;
    hwnd_ = ::CreateWindowExW(
        0, kWindowClassName, kWindowTitle,
        WS_OVERLAPPEDWINDOW & ~(WS_MAXIMIZEBOX | WS_THICKFRAME),
        x > 0 ? x : 64, y > 0 ? y : 64, kWindowWidth, kWindowHeight, nullptr,
        nullptr, instance, this);
    if (hwnd_ == nullptr) {
        return false;
    }

    uiDir_ = ModuleDirectory() / L"ui";

    const auto create = ResolveLoader();
    if (create == nullptr) {
        sundeck::log::Log()->error("WebView2Loader.dll not found next to exe");
        ::DestroyWindow(hwnd_);
        return false;
    }
    const HRESULT hr = create(
        nullptr, nullptr, nullptr,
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
        webview_->NavigateToString(kFallbackPage);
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
    webview_->Navigate((std::wstring(L"https://") + kVirtualHost +
                        L"/index.html")
                           .c_str());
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

void SettingsWindow::PushState(const nlohmann::json& state) {
    if (!webview_) {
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
    if (type == "get_state") {
        PushState(callbacks_.buildState());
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
        case WM_GETMINMAXINFO: {
            auto* mmi = reinterpret_cast<MINMAXINFO*>(lParam);
            mmi->ptMinTrackSize.x = 640;
            mmi->ptMinTrackSize.y = 480;
            return 0;
        }
        case WM_CLOSE:
            // Tray-app behavior: hide instead of destroying.
            ::ShowWindow(hwnd, SW_HIDE);
            return 0;
        case WM_DESTROY:
            hwnd_ = nullptr;
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

}  // namespace sundeck::win
