// SettingsWindow.hpp — Edge WebView2 settings window with a JSON PostMessage
// bridge to the React frontend.
//
// MILESTONE_2_PLAN §2.1/§3-Component 5:
//  * WebView2 loads the built frontend via SetVirtualHostNameToFolderMapping
//    ("app.sundeck.local" -> <exe_dir>\ui), served from the local folder —
//    no custom protocol, no bundling.
//  * When the ui\ folder is missing (frontend not built), an embedded
//    fallback page is shown via NavigateToString().
//  * Bridge protocol (JSON, both directions):
//      JS -> C++ : {"type":"get_state"} | {"type":"set_profile","profile_id":..}
//                  | {"type":"set_paused","paused":..}
//      C++ -> JS : {"type":"state","payload":{...}} (full state push)
//  * WebView2Loader.dll is resolved at runtime via LoadLibraryW (no import
//    library dependency), which also matches the dynamic distribution model.
//  * COM completion/event handlers are hand-rolled minimal implementations
//    (recent Windows SDKs no longer ship the deprecated WRL headers).

#pragma once

#include <filesystem>
#include <functional>
#include <string_view>

#include <nlohmann/json.hpp>
#include <wil/com.h>

#include <WebView2.h>

#include <windows.h>

namespace sundeck::win {

struct SettingsWindowCallbacks {
    // Request a full state push (C++ -> JS).
    std::function<nlohmann::json()> buildState;
    // UI requested profile switch.
    std::function<void(const std::string& profileId)> onSetProfile;
    // UI requested pause state change.
    std::function<void(bool paused)> onSetPaused;
};

class SettingsWindow {
public:
    explicit SettingsWindow(SettingsWindowCallbacks callbacks);
    ~SettingsWindow();

    SettingsWindow(const SettingsWindow&) = delete;
    SettingsWindow& operator=(const SettingsWindow&) = delete;

    // Creates the hidden settings window and kicks off async WebView2
    // controller creation. Returns false when the window class/creation fails.
    [[nodiscard]] bool Create(HINSTANCE instance);

    void Show();
    [[nodiscard]] bool IsVisible() const noexcept { return hwnd_ != nullptr; }

    // Pushes the given state object to the page (no-op before the WebView is
    // ready; the page receives the state via the get_state handshake once it
    // boots).
    void PushState(const nlohmann::json& state);

    void Destroy();

private:
    static LRESULT CALLBACK WndProcThunk(HWND hwnd, UINT msg, WPARAM wParam,
                                        LPARAM lParam);
    LRESULT WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);

    void OnEnvironmentReady(HRESULT result, ICoreWebView2Environment* environment);
    void OnControllerReady(HRESULT result, ICoreWebView2Controller* controller);
    void OnWebMessage(ICoreWebView2WebMessageReceivedEventArgs* args);
    void NavigateToBuiltFrontend();
    void ResizeWebView();

    static std::wstring Utf8ToWide(std::string_view utf8);
    static std::string WideToUtf8(const wchar_t* wide);

    SettingsWindowCallbacks callbacks_;
    HWND hwnd_ = nullptr;
    wil::com_ptr<ICoreWebView2Environment> environment_;
    wil::com_ptr<ICoreWebView2Controller> controller_;
    wil::com_ptr<ICoreWebView2> webview_;
    EventRegistrationToken messageToken_{};
    bool messageHooked_ = false;
    std::filesystem::path uiDir_;
};

}  // namespace sundeck::win
