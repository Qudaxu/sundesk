// KeyboardHookService.hpp — owns the dedicated high-priority hook thread.
//
// MILESTONE_2_PLAN §2.2 architecture (all constraints mandatory):
//  * WH_KEYBOARD_LL + SetWinEventHook(EVENT_SYSTEM_FOREGROUND) live on ONE
//    dedicated std::thread (THREAD_PRIORITY_HIGHEST) pumping a GetMessageW /
//    DispatchMessageW loop. LowLevelKeyboardProc and WinEventProc are thereby
//    strictly serialized with every engine API — no locks on the hot path.
//  * LowLevelKeyboardProc: first line checks dwExtraInfo == kSunDeckExtraInfo
//    (bypass own injections), then a relaxed atomic focus check; both paths
//    return CallNextHookEx in microseconds with zero side effects.
//  * Focus true->false: KeymapEngine::OnFocusLost() batch-releases every
//    tracked injected key (normal keys first, modifiers last, 0xE8 mask before
//    VK_LWIN) to prevent stuck keys.
//  * Config hot updates from the UI: write to a mutex-guarded pending slot,
//    then PostThreadMessageW(WM_SUNDECK_APPLY_CONFIG) so the hook thread
//    applies it between messages — never inside the LL callback.
//  * Stop(): PostThreadMessageW(WM_QUIT) -> hook thread releases residual
//    injected keys -> UnhookWinEvent -> UnhookWindowsHookEx -> join().

#pragma once

#include <atomic>
#include <cstdint>
#include <future>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include <windows.h>

#include "keymap/KeymapConfig.hpp"
#include "keymap/KeymapEngine.hpp"
#include "ui/AppMessages.hpp"

namespace sundeck::win {

// UI-facing immutable snapshot of engine state (copied under a mutex that is
// only taken on rare state transitions, never per keystroke).
struct EngineStateSnapshot {
    std::string activeProfileId;
    std::string activeProfileName;
    bool paused = false;
    bool moonlightFocused = false;
    bool hookRunning = false;
};

class KeyboardHookService {
public:
    KeyboardHookService() = default;
    ~KeyboardHookService();

    KeyboardHookService(const KeyboardHookService&) = delete;
    KeyboardHookService& operator=(const KeyboardHookService&) = delete;

    // Spawns the hook thread. `owner` receives WM_SUNDECK_STATE_CHANGED posts.
    // Returns false when SetWindowsHookExW fails (details in the log).
    [[nodiscard]] bool Start(const sundeck::keymap::KeymapConfig& config, HWND owner);

    // Graceful shutdown (idempotent; safe to call if Start failed).
    void Stop();

    // ---- Main-thread requests (asynchronous, applied on the hook thread) ---
    // Replaces the whole keymap config (e.g. profile switch from settings UI).
    void RequestConfig(const sundeck::keymap::KeymapConfig& config);
    // Sets the pause flag from the settings UI.
    void RequestPauseSet(bool paused);

    // ---- Introspection (main thread) ----------------------------------------
    [[nodiscard]] bool IsMoonlightFocused() const {
        return moonlightFocused_.load(std::memory_order_acquire);
    }
    [[nodiscard]] EngineStateSnapshot Snapshot() const;
    [[nodiscard]] bool IsRunning() const noexcept { return running_.load(std::memory_order_acquire); }

private:
    void HookThreadMain(std::promise<bool>& started);
    void HandleApplyConfig();
    void HandleApplyPause();
    void PublishStateAndNotify(StateChangeCode code);
    void PublishSnapshotLocked();

    static LRESULT CALLBACK LowLevelKeyboardProc(int nCode, WPARAM wParam, LPARAM lParam);
    static VOID CALLBACK ForegroundWinEventProc(HWINEVENTHOOK hook, DWORD event,
                                                HWND hwnd, LONG idObject,
                                                LONG idChild, DWORD idEventThread,
                                                DWORD dwmsEventTime);

    // Engine + hook state are ONLY touched on the hook thread.
    std::optional<sundeck::keymap::KeymapEngine> engine_;

    // Pending config/pause requests (written by main thread, consumed by the
    // hook thread in its message loop; brief mutex, never inside LL callback).
    std::mutex pendingMutex_;
    std::optional<sundeck::keymap::KeymapConfig> pendingConfig_;
    std::optional<bool> pendingPause_;

    // Snapshot copy for the UI (written by hook thread, read by main thread).
    mutable std::mutex snapshotMutex_;
    EngineStateSnapshot snapshot_;

    std::thread hookThread_;
    DWORD hookThreadId_ = 0;
    HWND owner_ = nullptr;  // hidden main window (message target)

    HHOOK keyboardHook_ = nullptr;
    HWINEVENTHOOK foregroundHook_ = nullptr;

    std::atomic<bool> running_{false};
    // Hot-path flag: relaxed loads inside the LL callback, release stores
    // from the WinEvent callback on the same thread.
    std::atomic<bool> moonlightFocused_{false};

    static KeyboardHookService* active_;  // single instance (set inside Start..Stop)
};

}  // namespace sundeck::win
