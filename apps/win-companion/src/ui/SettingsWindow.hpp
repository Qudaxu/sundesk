// Edge WebView2 settings host with a JSON PostMessage bridge to React.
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

namespace sundeck::win {

struct SettingsWindowCallbacks {
    std::function<nlohmann::json()> buildState;
    std::function<void(const nlohmann::json& message,
                       const std::vector<std::wstring>& files)> onCommand;
};

class SettingsWindow {
public:
    enum class Page { Dashboard, FileTransfers };
    explicit SettingsWindow(SettingsWindowCallbacks callbacks, Page page = Page::Dashboard);
    ~SettingsWindow();
    SettingsWindow(const SettingsWindow&) = delete;
    SettingsWindow& operator=(const SettingsWindow&) = delete;

    [[nodiscard]] bool Create(HINSTANCE instance, const std::filesystem::path& userDataDir);
    void Show();
    void ShowTransfer(HWND origin, bool verifiedStream, std::function<bool()> originStillCurrent);
    void HideTransfer();
    [[nodiscard]] bool IsShown() const noexcept { return hwnd_ && ::IsWindowVisible(hwnd_); }
    [[nodiscard]] bool IsVisible() const noexcept { return hwnd_ != nullptr; }
    void PushState(const nlohmann::json& state);
    void Destroy();

private:
    static LRESULT CALLBACK WndProcThunk(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
    LRESULT WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
    void OnEnvironmentReady(HRESULT result, ICoreWebView2Environment* environment);
    void OnControllerReady(HRESULT result, ICoreWebView2Controller* controller);
    void OnWebMessage(ICoreWebView2WebMessageReceivedEventArgs* args);
    void NavigateToBuiltFrontend();
    void ResizeWebView();
    static std::wstring Utf8ToWide(std::string_view utf8);
    static std::string WideToUtf8(const wchar_t* wide);

    SettingsWindowCallbacks callbacks_;
    Page page_;
    HWND transferOrigin_ = nullptr;
    DWORD transferOriginProcess_ = 0;
    DWORD transferOriginThread_ = 0;
    HMONITOR transferMonitor_ = nullptr;
    std::function<bool()> transferOriginStillCurrent_;
    HWND hwnd_ = nullptr;
    wil::com_ptr<ICoreWebView2Environment> environment_;
    wil::com_ptr<ICoreWebView2Controller> controller_;
    wil::com_ptr<ICoreWebView2> webview_;
    EventRegistrationToken messageToken_{};
    bool messageHooked_ = false;
    std::string themePreference_ = "system";
    std::filesystem::path uiDir_;
};

}  // namespace sundeck::win
