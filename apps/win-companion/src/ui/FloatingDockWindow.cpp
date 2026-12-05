#include "ui/FloatingDockWindow.hpp"

#include <dwmapi.h>

#include <algorithm>
#include <atomic>
#include <utility>

#include "logging/AsyncLogger.hpp"

namespace sundeck::win {
namespace {

constexpr wchar_t kDockClassName[] = L"SunDeckFloatingDockWindow";
constexpr wchar_t kDockVirtualHost[] = L"app.sundeck.local";

std::filesystem::path DockModuleDirectory() {
    wchar_t path[MAX_PATH] = {};
    ::GetModuleFileNameW(nullptr, path, MAX_PATH);
    return std::filesystem::path(path).parent_path();
}

using PFN_CreateCoreWebView2EnvironmentWithOptions = HRESULT(STDMETHODCALLTYPE*)(
    PCWSTR browserExecutableFolder, PCWSTR userDataFolder,
    ICoreWebView2EnvironmentOptions* options,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler* handler);

PFN_CreateCoreWebView2EnvironmentWithOptions ResolveDockLoader() {
    const HMODULE lib = ::LoadLibraryW(L"WebView2Loader.dll");
    if (lib == nullptr) {
        return nullptr;
    }
    return reinterpret_cast<PFN_CreateCoreWebView2EnvironmentWithOptions>(
        ::GetProcAddress(lib, "CreateCoreWebView2EnvironmentWithOptions"));
}

template <typename Interface>
class DockComHandlerBase : public Interface {
public:
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (ppv == nullptr) return E_POINTER;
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
        const ULONG remaining = refCount_.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (remaining == 0) delete this;
        return remaining;
    }

protected:
    DockComHandlerBase() = default;
    virtual ~DockComHandlerBase() = default;

private:
    std::atomic<ULONG> refCount_{1};
};

class DockEnvHandler final
    : public DockComHandlerBase<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler> {
public:
    using Fn = std::function<void(HRESULT, ICoreWebView2Environment*)>;
    explicit DockEnvHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode,
                                     ICoreWebView2Environment* environment) override {
        fn_(errorCode, environment);
        return S_OK;
    }
private:
    Fn fn_;
};

class DockCtrlHandler final
    : public DockComHandlerBase<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler> {
public:
    using Fn = std::function<void(HRESULT, ICoreWebView2Controller*)>;
    explicit DockCtrlHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode,
                                     ICoreWebView2Controller* controller) override {
        fn_(errorCode, controller);
        return S_OK;
    }
private:
    Fn fn_;
};

class DockMsgHandler final
    : public DockComHandlerBase<ICoreWebView2WebMessageReceivedEventHandler> {
public:
    using Fn = std::function<void(ICoreWebView2WebMessageReceivedEventArgs*)>;
    explicit DockMsgHandler(Fn fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*,
                                     ICoreWebView2WebMessageReceivedEventArgs* args) override {
        fn_(args);
        return S_OK;
    }
private:
    Fn fn_;
};

DockMode ParseDockMode(std::string_view value) {
    if (value == "collapsed") return DockMode::Collapsed;
    if (value == "toast") return DockMode::ToastNotify;
    if (value == "expanded") return DockMode::ExpandedBar;
    if (value == "panel") return DockMode::PanelOpen;
    return DockMode::Hidden;
}

}  // namespace

FloatingDockWindow::FloatingDockWindow(FloatingDockCallbacks callbacks)
    : callbacks_(std::move(callbacks)) {}

FloatingDockWindow::~FloatingDockWindow() {
    Destroy();
}

std::wstring FloatingDockWindow::Utf8ToWide(std::string_view utf8) {
    const int len = ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                              static_cast<int>(utf8.size()), out.data(), len);
    }
    return out;
}

std::string FloatingDockWindow::WideToUtf8(const wchar_t* wide) {
    if (wide == nullptr) return {};
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len - 1 : 0), '\0');
    if (len > 1) {
        ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), len, nullptr, nullptr);
    }
    return out;
}

bool FloatingDockWindow::Create(HINSTANCE instance) {
    static bool classRegistered = false;
    if (!classRegistered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.style = CS_HREDRAW | CS_VREDRAW;
        wc.lpfnWndProc = &FloatingDockWindow::WndProcThunk;
        wc.hInstance = instance;
        wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
        wc.hbrBackground = static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH));
        wc.lpszClassName = kDockClassName;
        if (::RegisterClassExW(&wc) == 0) {
            return false;
        }
        classRegistered = true;
    }

    monitor_.right = ::GetSystemMetrics(SM_CXSCREEN);
    monitor_.bottom = ::GetSystemMetrics(SM_CYSCREEN);
    const auto initialRect = ComputeDockWindowRect(
        DockMode::Collapsed, topOffsetLogical_, kDockCollapsedWidth, kDockCollapsedHeight, monitor_);

    hwnd_ = ::CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        kDockClassName,
        L"SunDeck Dock",
        WS_POPUP,
        initialRect.x, initialRect.y, initialRect.width, initialRect.height,
        nullptr, nullptr, instance, this);
    if (hwnd_ == nullptr) {
        return false;
    }

    const MARGINS margins{-1, -1, -1, -1};
    (void)::DwmExtendFrameIntoClientArea(hwnd_, &margins);

    uiDir_ = DockModuleDirectory() / L"ui";

    const auto create = ResolveDockLoader();
    if (create == nullptr) {
        sundeck::log::Log()->error("WebView2Loader.dll not found for FloatingDockWindow");
        ::DestroyWindow(hwnd_);
        hwnd_ = nullptr;
        return false;
    }

    const HRESULT hr = create(
        nullptr, nullptr, nullptr,
        new DockEnvHandler([this](HRESULT result, ICoreWebView2Environment* env) {
            OnEnvironmentReady(result, env);
        }));
    if (FAILED(hr)) {
        sundeck::log::Log()->error("FloatingDockWindow WebView2 env failed hr={:#x}",
                                   static_cast<unsigned>(hr));
        ::DestroyWindow(hwnd_);
        hwnd_ = nullptr;
        return false;
    }
    return true;
}

void FloatingDockWindow::OnEnvironmentReady(HRESULT result, ICoreWebView2Environment* environment) {
    if (FAILED(result) || environment == nullptr || hwnd_ == nullptr) return;
    environment_ = environment;
    (void)environment_->CreateCoreWebView2Controller(
        hwnd_, new DockCtrlHandler([this](HRESULT ctrlRes, ICoreWebView2Controller* controller) {
            OnControllerReady(ctrlRes, controller);
        }));
}

void FloatingDockWindow::OnControllerReady(HRESULT result, ICoreWebView2Controller* controller) {
    if (FAILED(result) || controller == nullptr || hwnd_ == nullptr) return;
    controller_ = controller;
    if (controller_->get_CoreWebView2(&webview_) != S_OK || !webview_) return;

    wil::com_ptr<ICoreWebView2Controller2> controller2;
    if (SUCCEEDED(controller_.try_query_to(controller2.put())) && controller2) {
        const COREWEBVIEW2_COLOR transparent{0, 0, 0, 0};
        (void)controller2->put_DefaultBackgroundColor(transparent);
    }

    const HRESULT hook = webview_->add_WebMessageReceived(
        new DockMsgHandler([this](ICoreWebView2WebMessageReceivedEventArgs* args) {
            OnWebMessage(args);
        }),
        &messageToken_);
    messageHooked_ = SUCCEEDED(hook);

    NavigateToDockFrontend();
    ApplyWindowGeometry();
}

void FloatingDockWindow::NavigateToDockFrontend() {
    if (!webview_) return;
    std::error_code ec;
    const bool hasFrontend = std::filesystem::exists(uiDir_ / L"index.html", ec) && !ec;
    if (!hasFrontend) {
        webview_->NavigateToString(
            L"<html><body style='margin:0;background:transparent;'></body></html>");
        return;
    }
    wil::com_ptr<ICoreWebView2_3> webview3;
    if (SUCCEEDED(webview_.try_query_to(webview3.put())) && webview3) {
        webview3->SetVirtualHostNameToFolderMapping(
            kDockVirtualHost, uiDir_.c_str(),
            COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
    }
    webview_->Navigate((std::wstring(L"https://") + kDockVirtualHost +
                        L"/index.html?view=dock").c_str());
}

void FloatingDockWindow::SetMonitorAndTopOffset(const DockMonitorMetrics& monitor, int topOffsetLogical) {
    monitor_ = monitor;
    const int monitorLogicalH = static_cast<int>(
        (monitor_.bottom - monitor_.top) / (std::max(96, monitor_.dpi) / 96.0));
    topOffsetLogical_ = ClampDockTopOffset(topOffsetLogical, monitorLogicalH);
    if (mode_ != DockMode::Hidden) {
        ApplyWindowGeometry();
    }
}

void FloatingDockWindow::SetVisibleMode(DockMode mode, int logicalWidth, int logicalHeight) {
    mode_ = mode;
    if (mode != DockMode::Hidden) {
        logicalWidth_ = logicalWidth;
        logicalHeight_ = logicalHeight;
    }
    ApplyWindowGeometry();
}

void FloatingDockWindow::ApplyWindowGeometry() {
    if (hwnd_ == nullptr) return;
    if (mode_ == DockMode::Hidden) {
        if (controller_) (void)controller_->put_IsVisible(FALSE);
        ::ShowWindow(hwnd_, SW_HIDE);
        return;
    }

    const auto rect = ComputeDockWindowRect(
        mode_, topOffsetLogical_, logicalWidth_, logicalHeight_, monitor_);
    ::SetWindowPos(
        hwnd_, HWND_TOPMOST,
        rect.x, rect.y, rect.width, rect.height,
        SWP_NOACTIVATE | SWP_SHOWWINDOW);
    if (controller_) {
        (void)controller_->put_Bounds({0, 0, rect.width, rect.height});
        (void)controller_->put_IsVisible(TRUE);
    }
}

void FloatingDockWindow::PushState(const nlohmann::json& state) {
    if (!webview_) return;
    nlohmann::json envelope;
    envelope["type"] = "state";
    envelope["payload"] = state;
    webview_->PostWebMessageAsJson(Utf8ToWide(envelope.dump()).c_str());
}

void FloatingDockWindow::PostDockEvent(const nlohmann::json& event) {
    if (!webview_) return;
    webview_->PostWebMessageAsJson(Utf8ToWide(event.dump()).c_str());
}

void FloatingDockWindow::OnWebMessage(ICoreWebView2WebMessageReceivedEventArgs* args) {
    wil::unique_cotaskmem_string raw;
    if (args->get_WebMessageAsJson(&raw) != S_OK || raw == nullptr) return;
    nlohmann::json msg = nlohmann::json::parse(WideToUtf8(raw.get()), nullptr, false);
    if (msg.is_discarded() || !msg.is_object() || !msg.contains("type") || !msg["type"].is_string()) {
        return;
    }

    const auto type = msg["type"].get<std::string>();
    if (type == "get_state") {
        if (callbacks_.buildState) PushState(callbacks_.buildState());
        return;
    }
    if (type == "dock_resize") {
        if (mode_ == DockMode::Hidden) return;
        const auto nextMode = ParseDockMode(msg.value("mode", "collapsed"));
        const int w = msg.value("width", kDockCollapsedWidth);
        const int h = msg.value("height", kDockCollapsedHeight);
        if (nextMode != DockMode::Hidden) SetVisibleMode(nextMode, w, h);
        return;
    }
    if (type == "dock_set_top_offset") {
        const int monitorLogicalH = static_cast<int>(
            (monitor_.bottom - monitor_.top) / (std::max(96, monitor_.dpi) / 96.0));
        int requested = topOffsetLogical_;
        if (msg.contains("top_offset")) {
            requested = msg.at("top_offset").get<int>();
        } else if (msg.contains("delta_y")) {
            requested = topOffsetLogical_ + msg.at("delta_y").get<int>();
        }
        topOffsetLogical_ = ClampDockTopOffset(requested, monitorLogicalH);
        ApplyWindowGeometry();
        if (callbacks_.onTopOffsetChanged) callbacks_.onTopOffsetChanged(topOffsetLogical_);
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

void FloatingDockWindow::Destroy() {
    if (messageHooked_ && webview_) {
        webview_->remove_WebMessageReceived(messageToken_);
        messageHooked_ = false;
    }
    if (controller_) (void)controller_->Close();
    controller_.reset();
    webview_.reset();
    environment_.reset();
    if (hwnd_ != nullptr) {
        ::DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

LRESULT CALLBACK FloatingDockWindow::WndProcThunk(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    if (msg == WM_NCCREATE) {
        const auto* create = reinterpret_cast<CREATESTRUCTW*>(lParam);
        ::SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* self = reinterpret_cast<FloatingDockWindow*>(::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self != nullptr) {
        return self->WndProc(hwnd, msg, wParam, lParam);
    }
    return ::DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT FloatingDockWindow::WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    switch (msg) {
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
        case WM_ERASEBKGND:
            return 1;
        case WM_SIZE:
            if (controller_) {
                RECT rc{};
                if (::GetClientRect(hwnd, &rc) != FALSE) {
                    (void)controller_->put_Bounds({rc.left, rc.top, rc.right, rc.bottom});
                }
            }
            return 0;
        case WM_DESTROY:
            hwnd_ = nullptr;
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

}  // namespace sundeck::win
