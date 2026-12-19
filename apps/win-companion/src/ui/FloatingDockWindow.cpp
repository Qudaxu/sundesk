#include "ui/FloatingDockWindow.hpp"
#include "ui/WebViewNavigation.hpp"

#include <dwmapi.h>
#include <windowsx.h>

#include <algorithm>
#include <atomic>
#include <cmath>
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

bool MenuOpen(DockMode mode) {
    return mode == DockMode::ExpandedBar || mode == DockMode::PanelOpen;
}

// The dock does not activate on click, so the stream may retain focus throughout.
// Observe mouse presses only while open, without capturing or suppressing input.
void WatchOutsidePress(HWND hwnd, bool watch) {
    RAWINPUTDEVICE mouse{0x01, 0x02, watch ? DWORD(RIDEV_INPUTSINK) : DWORD(RIDEV_REMOVE),
                         watch ? hwnd : nullptr};
    if (!::RegisterRawInputDevices(&mouse, 1, sizeof(mouse))) {
        sundeck::log::Log()->warn("Dock mouse registration failed: {}", ::GetLastError());
    }
}

bool OutsideMousePress(HWND hwnd, LPARAM lParam) {
    RAWINPUT input{};
    UINT size = sizeof(input);
    if (::GetRawInputData(reinterpret_cast<HRAWINPUT>(lParam), RID_INPUT, &input, &size,
                          sizeof(RAWINPUTHEADER)) == UINT(-1) || input.header.dwType != RIM_TYPEMOUSE) {
        return false;
    }
    constexpr USHORT buttons = RI_MOUSE_LEFT_BUTTON_DOWN | RI_MOUSE_RIGHT_BUTTON_DOWN |
                               RI_MOUSE_MIDDLE_BUTTON_DOWN | RI_MOUSE_BUTTON_4_DOWN | RI_MOUSE_BUTTON_5_DOWN;
    if (!(input.data.mouse.usButtonFlags & buttons)) return false;
    const DWORD pos = ::GetMessagePos();
    const HWND target = ::WindowFromPoint({GET_X_LPARAM(pos), GET_Y_LPARAM(pos)});
    return target != hwnd && !::IsChild(hwnd, target);
}

DockMode ParseDockMode(std::string_view value) {
    if (value == "collapsed") return DockMode::Collapsed;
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

bool FloatingDockWindow::Create(HINSTANCE instance, const std::filesystem::path& userDataDir) {
    static bool classRegistered = false;
    if (!classRegistered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.style = 0;
        wc.lpfnWndProc = &FloatingDockWindow::WndProcThunk;
        wc.hInstance = instance;
        wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
        wc.hbrBackground = nullptr;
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
        nullptr, userDataDir.c_str(), nullptr,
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

    LimitWebViewNavigation(controller_.get(), webview_.get());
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
    if (monitor_ == monitor && topOffsetLogical_ == topOffsetLogical) return;
    monitor_ = monitor;
    const int monitorLogicalH = static_cast<int>(
        (monitor_.bottom - monitor_.top) / (std::max(96, monitor_.dpi) / 96.0));
    topOffsetLogical_ = ClampDockTopOffset(topOffsetLogical, monitorLogicalH);
    if (mode_ != DockMode::Hidden) {
        ApplyWindowGeometry();
    }
}

void FloatingDockWindow::SetVisibleMode(DockMode mode, int logicalWidth, int logicalHeight) {
    if (hwnd_ && MenuOpen(mode_) != MenuOpen(mode)) WatchOutsidePress(hwnd_, MenuOpen(mode));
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
    const RECT bounds{rect.x, rect.y, rect.x + rect.width, rect.y + rect.height};
    RECT current{};
    if (!::IsWindowVisible(hwnd_) || !::GetWindowRect(hwnd_, &current) || !::EqualRect(&bounds, &current)) {
        ::SetWindowPos(hwnd_, HWND_TOPMOST, rect.x, rect.y, rect.width, rect.height,
                       SWP_NOACTIVATE | SWP_SHOWWINDOW);
    }
    if (controller_) {
        const RECT client{0, 0, rect.width, rect.height};
        if (FAILED(controller_->get_Bounds(&current)) || !::EqualRect(&client, &current)) {
            (void)controller_->put_Bounds(client);
        }
        BOOL visible = FALSE;
        if (FAILED(controller_->get_IsVisible(&visible)) || !visible) {
            (void)controller_->put_IsVisible(TRUE);
        }
    }
    ApplyHitRegion(rect.width, rect.height);
}

void FloatingDockWindow::ApplyHitRegion(int width, int height) {
    if (hitAreas_.empty()) {
        HRGN existing = ::CreateRectRgn(0, 0, 0, 0);
        const bool hadRegion = existing != nullptr && ::GetWindowRgn(hwnd_, existing) != ERROR;
        if (existing) ::DeleteObject(existing);
        if (hadRegion) {
            (void)::SetWindowRgn(hwnd_, nullptr, TRUE);
        }
        return;
    }
    const double scale = std::max(96, monitor_.dpi) / 96.0;
    const int shadowPad = static_cast<int>(std::lround(10 * scale));
    const int corner = static_cast<int>(std::lround(32 * scale));
    const HRGN region = ::CreateRectRgn(0, 0, 0, 0);
    if (!region) return;
    for (const auto& area : hitAreas_) {
        const int pad = area.width < 16 ? 0 : shadowPad;
        const auto right = std::clamp(width - static_cast<int>(std::floor((area.right - pad) * scale)), 0, width);
        const auto left = std::clamp(width - static_cast<int>(std::ceil((area.right + area.width + pad) * scale)), 0, width);
        const auto top = std::clamp(static_cast<int>(std::floor((area.top - pad) * scale)), 0, height);
        const auto bottom = std::clamp(static_cast<int>(std::ceil((area.top + area.height + pad) * scale)), 0, height);
        const HRGN part = area.width < 16
            ? ::CreateRectRgn(left, top, right, bottom)
            : ::CreateRoundRectRgn(left, top, right + 1, bottom + 1, corner, corner);
        if (part) {
            ::CombineRgn(region, region, part, RGN_OR);
            ::DeleteObject(part);
        }
    }
    HRGN existing = ::CreateRectRgn(0, 0, 0, 0);
    if (existing != nullptr && ::GetWindowRgn(hwnd_, existing) != ERROR && ::EqualRgn(existing, region) != FALSE) {
        ::DeleteObject(existing);
        ::DeleteObject(region);
        return;
    }
    if (existing) ::DeleteObject(existing);
    if (!::SetWindowRgn(hwnd_, region, TRUE)) ::DeleteObject(region);
}

void FloatingDockWindow::PushState(const nlohmann::json& state) {
    if (!webview_) return;
    nlohmann::json envelope;
    envelope["type"] = "state";
    envelope["payload"] = state;
    webview_->PostWebMessageAsJson(Utf8ToWide(envelope.dump()).c_str());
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
        hitAreas_.clear();
        if (const auto areas = msg.find("areas"); areas != msg.end() && areas->is_array()) {
            for (const auto& area : *areas) {
                if (!area.is_object() || hitAreas_.size() >= 8) break;
                const auto r = area.value("right", 0.0);
                const auto t = area.value("top", 0.0);
                const auto aw = area.value("width", 0.0);
                const auto ah = area.value("height", 0.0);
                if (r >= 0 && t >= 0 && aw > 0 && ah > 0 &&
                    r + aw <= 2048 && t + ah <= 2048) hitAreas_.push_back({r, t, aw, ah});
            }
        }
        if (nextMode != DockMode::Hidden) SetVisibleMode(nextMode, std::clamp(w, 1, 2048),
                                                       std::clamp(h, 1, 2048));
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
        if (callbacks_.onTopOffsetChanged) callbacks_.onTopOffsetChanged(topOffsetLogical_, msg.value("persist", true));
        return;
    }

    if (callbacks_.onCommand) callbacks_.onCommand(msg);
}

void FloatingDockWindow::FocusForInput() {
    if (!hwnd_ || !controller_ || mode_ == DockMode::Hidden) return;
    if (::SetForegroundWindow(hwnd_)) {
        (void)controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    }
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
        case WM_INPUT:
            if (MenuOpen(mode_) && webview_ && OutsideMousePress(hwnd, lParam)) {
                (void)webview_->PostWebMessageAsJson(LR"({"type":"dock_dismiss"})");
            }
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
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
            if (MenuOpen(mode_)) WatchOutsidePress(hwnd, false);
            hwnd_ = nullptr;
            return 0;
        default:
            return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

}  // namespace sundeck::win
