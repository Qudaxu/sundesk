#pragma once

#include <functional>
#include <memory>
#include <optional>
#include <string>

#include <windows.h>

#include "sync/CredentialStore.hpp"

namespace sundeck::cursor {

struct LocalCursorUiState {
    bool enabled = false;
    /// One of: "inactive", "connecting", "preparing", "active", "unsupported", "error".
    std::string phase = "inactive";
    bool host_supported = true;
    bool show_hotkey_hint = false;
    bool dock_edge_warning = true;
    std::string last_reason;

    bool operator==(const LocalCursorUiState&) const = default;
};

struct LocalCursorSessionBinding {
    std::optional<sundeck::sync::SyncCredentials> credentials;
    std::string active_route;
    std::string session_id;
    bool session_confirmed = false;
    bool remote_data_paused = false;
    HWND target_hwnd = nullptr;
    HWND dock_hwnd = nullptr;
};

/// Manages the optional dedicated `/api/v1/cursor/ws` WSS channel and the
/// hardened `SunDeckCursorHelper.exe` child process without touching hooks,
/// SendInput, or the main control WebSocket pairing state.
class LocalCursorClientController {
public:
    using StateCallback = std::function<void(const LocalCursorUiState&)>;

    explicit LocalCursorClientController(StateCallback onStateChanged = {});
    ~LocalCursorClientController();

    LocalCursorClientController(const LocalCursorClientController&) = delete;
    LocalCursorClientController& operator=(const LocalCursorClientController&) = delete;

    void Start();
    void Stop();

    void SetEnabled(bool enabled);
    void UpdateBinding(const LocalCursorSessionBinding& binding);

    [[nodiscard]] LocalCursorUiState CurrentState() const;

private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace sundeck::cursor
