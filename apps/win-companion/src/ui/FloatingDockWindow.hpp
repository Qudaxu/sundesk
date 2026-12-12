// Topmost non-activating transparent WebView2 host for the right-edge
// Floating Dock (?view=dock). Strictly zero keyboard hooks or target subclassing.
#pragma once

#include <filesystem>
#include <functional>
#include <string>
#include <string_view>
#include <vector>

#include <nlohmann/json.hpp>
#include <wil/com.h>
#include <WebView2.h>
#include <windows.h>

#include "ui/FloatingDockLayout.hpp"

namespace sundeck::win {

struct FloatingDockCallbacks {
    std::function<nlohmann::json()> buildState;
    std::function<void(const nlohmann::json& message,
                       const std::vector<std::wstring>& files)> onCommand;
    std::function<void(int newTopOffsetLogical, bool persist)> onTopOffsetChanged;
};

class FloatingDockWindow {
public:
    explicit FloatingDockWindow(FloatingDockCallbacks callbacks);
    ~FloatingDockWindow();
    FloatingDockWindow(const FloatingDockWindow&) = delete;
    FloatingDockWindow& operator=(const FloatingDockWindow&) = delete;

    [[nodiscard]] bool Create(HINSTANCE instance, const std::filesystem::path& userDataDir);
    void SetMonitorAndTopOffset(const DockMonitorMetrics& monitor, int topOffsetLogical);
    void SetVisibleMode(DockMode mode, int logicalWidth = kDockCollapsedWidth,
                        int logicalHeight = kDockCollapsedHeight);
    void PushState(const nlohmann::json& state);
    void PostDockEvent(const nlohmann::json& event);
    void Destroy();
    void FocusForInput();

    [[nodiscard]] DockMode mode() const noexcept { return mode_; }
    [[nodiscard]] HWND hwnd() const noexcept { return hwnd_; }

private:
    static LRESULT CALLBACK WndProcThunk(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
    LRESULT WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
    void OnEnvironmentReady(HRESULT result, ICoreWebView2Environment* environment);
    void OnControllerReady(HRESULT result, ICoreWebView2Controller* controller);
    void OnWebMessage(ICoreWebView2WebMessageReceivedEventArgs* args);
    void NavigateToDockFrontend();
    void ApplyWindowGeometry();
    void ApplyHitRegion(int width, int height);
    static std::wstring Utf8ToWide(std::string_view utf8);
    static std::string WideToUtf8(const wchar_t* wide);

    FloatingDockCallbacks callbacks_;
    HWND hwnd_ = nullptr;
    DockMonitorMetrics monitor_{};
    DockMode mode_ = DockMode::Hidden;
    int topOffsetLogical_ = kDockDefaultTopOffset;
    int logicalWidth_ = kDockCollapsedWidth;
    int logicalHeight_ = kDockCollapsedHeight;
    struct HitArea {
        double right;
        double top;
        double width;
        double height;
    };
    std::vector<HitArea> hitAreas_;

    wil::com_ptr<ICoreWebView2Environment> environment_;
    wil::com_ptr<ICoreWebView2Controller> controller_;
    wil::com_ptr<ICoreWebView2> webview_;
    EventRegistrationToken messageToken_{};
    bool messageHooked_ = false;
    std::filesystem::path uiDir_;
};

}  // namespace sundeck::win
