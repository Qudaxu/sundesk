// KeyboardHookService.cpp — see header for the threading contract.

#include "hook/KeyboardHookService.hpp"

#include <utility>

#include "hook/FocusMonitor.hpp"
#include "hook/KeyInjector.hpp"
#include "logging/AsyncLogger.hpp"

namespace sundeck::win {

KeyboardHookService* KeyboardHookService::active_ = nullptr;

KeyboardHookService::~KeyboardHookService() {
    Stop();
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

bool KeyboardHookService::Start(const sundeck::keymap::KeymapConfig& config,
                                HWND owner) {
    if (running_.load(std::memory_order_acquire)) {
        return true;
    }
    active_ = this;
    owner_ = owner;
    engine_.emplace(config);

    std::promise<bool> started;
    auto startedFuture = started.get_future();
    hookThread_ = std::thread([this, &started]() {
        try {
            HookThreadMain(started);
        } catch (const std::exception& e) {
            sundeck::log::Log()->error("hook thread crashed: {}", e.what());
            try {
                started.set_value(false);
            } catch (...) {
            }
        } catch (...) {
            try {
                started.set_value(false);
            } catch (...) {
            }
        }
    });
    const bool ok = startedFuture.get();
    if (!ok) {
        if (hookThread_.joinable()) {
            hookThread_.join();
        }
        active_ = nullptr;
        sundeck::log::Log()->error("SetWindowsHookExW(WH_KEYBOARD_LL) failed");
        return false;
    }

    running_.store(true, std::memory_order_release);
    {
        std::lock_guard<std::mutex> lock(pendingMutex_);
        pendingConfig_.reset();
        pendingPause_.reset();
    }
    {
        std::lock_guard<std::mutex> lock(snapshotMutex_);
        snapshot_ = EngineStateSnapshot{
            std::string(engine_->ActiveProfileId()),
            std::string(engine_->ActiveProfileName()),
            engine_->IsPaused(),
            moonlightFocused_.load(std::memory_order_relaxed),
            true,
        };
    }
    sundeck::log::Log()->info("hook service started (thread_id={})",
                              hookThreadId_);
    return true;
}

void KeyboardHookService::Stop() {
    if (!hookThread_.joinable()) {
        running_.store(false, std::memory_order_release);
        if (active_ == this) {
            active_ = nullptr;
        }
        return;
    }
    if (hookThreadId_ != 0) {
        // Wake the GetMessageW loop; the thread then releases residual
        // injected keys, UnhookWinEvent, UnhookWindowsHookEx and exits.
        ::PostThreadMessageW(hookThreadId_, WM_QUIT, 0, 0);
    }
    hookThread_.join();
    running_.store(false, std::memory_order_release);
    if (active_ == this) {
        active_ = nullptr;
    }
    hookThreadId_ = 0;
    keyboardHook_ = nullptr;
    foregroundHook_ = nullptr;
    sundeck::log::Log()->info("hook service stopped cleanly");
}

void KeyboardHookService::RequestConfig(
    const sundeck::keymap::KeymapConfig& config) {
    {
        std::lock_guard<std::mutex> lock(pendingMutex_);
        pendingConfig_ = config;
    }
    if (hookThreadId_ != 0) {
        ::PostThreadMessageW(hookThreadId_, WM_SUNDECK_APPLY_CONFIG, 0, 0);
    }
}

void KeyboardHookService::RequestPauseSet(bool paused) {
    {
        std::lock_guard<std::mutex> lock(pendingMutex_);
        pendingPause_ = paused;
    }
    if (hookThreadId_ != 0) {
        ::PostThreadMessageW(hookThreadId_, WM_SUNDECK_APPLY_PAUSE, 0, 0);
    }
}

EngineStateSnapshot KeyboardHookService::Snapshot() const {
    std::lock_guard<std::mutex> lock(snapshotMutex_);
    return snapshot_;
}

// ---------------------------------------------------------------------------
// Hook thread body
// ---------------------------------------------------------------------------

void KeyboardHookService::HookThreadMain(std::promise<bool>& started) {
    hookThreadId_ = ::GetCurrentThreadId();

    // Force message-queue creation so PostThreadMessageW can reach us.
    MSG warmup;
    ::PeekMessageW(&warmup, nullptr, WM_USER, WM_USER, PM_NOREMOVE);

    keyboardHook_ = ::SetWindowsHookExW(WH_KEYBOARD_LL, LowLevelKeyboardProc,
                                        nullptr, 0);
    if (keyboardHook_ == nullptr) {
        started.set_value(false);
        return;
    }
    foregroundHook_ = ::SetWinEventHook(EVENT_SYSTEM_FOREGROUND,
                                        EVENT_SYSTEM_FOREGROUND, nullptr,
                                        ForegroundWinEventProc, 0, 0,
                                        WINEVENT_OUTOFCONTEXT);
    ::SetThreadPriority(::GetCurrentThread(), THREAD_PRIORITY_HIGHEST);

    // Initial focus sync (we may already be looking at Moonlight at startup).
    const bool focusedNow = IsMoonlightForeground();
    moonlightFocused_.store(focusedNow, std::memory_order_release);
    engine_->SetFocus(focusedNow);

    started.set_value(true);
    sundeck::log::Log()->info("hooks installed (ll_keyboard={:#x}, win_event={:#x})",
                              reinterpret_cast<uintptr_t>(keyboardHook_),
                              reinterpret_cast<uintptr_t>(foregroundHook_));

    MSG msg;
    while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (msg.hwnd == nullptr) {
            // Thread-directed messages.
            if (msg.message == WM_SUNDECK_APPLY_CONFIG) {
                HandleApplyConfig();
                continue;
            }
            if (msg.message == WM_SUNDECK_APPLY_PAUSE) {
                HandleApplyPause();
                continue;
            }
            if (msg.message == WM_QUIT) {
                break;
            }
            continue;
        }
        ::DispatchMessageW(&msg);
    }

    // Graceful teardown: release every still-injected key, then unhook in the
    // documented order.
    sundeck::keymap::InjectedKeyEvent release[256];
    const std::size_t n = engine_->PrepareShutdown(release);
    if (n > 0) {
        (void)DeliverKeyBatch({release, n});
        sundeck::log::Log()->info("shutdown released {} injected key(s)", n);
    }
    if (foregroundHook_ != nullptr) {
        ::UnhookWinEvent(foregroundHook_);
        foregroundHook_ = nullptr;
    }
    ::UnhookWindowsHookEx(keyboardHook_);
    keyboardHook_ = nullptr;
    sundeck::log::Log()->info("hooks removed, hook thread exiting");
}

void KeyboardHookService::HandleApplyConfig() {
    std::optional<sundeck::keymap::KeymapConfig> apply;
    {
        std::lock_guard<std::mutex> lock(pendingMutex_);
        apply = std::move(pendingConfig_);
        pendingConfig_.reset();
    }
    if (!apply.has_value() || !engine_.has_value()) {
        return;
    }
    sundeck::keymap::InjectedKeyEvent release[256];
    const std::size_t n = engine_->ApplyConfig(*apply, release);
    if (n > 0) {
        (void)DeliverKeyBatch({release, n});
    }
    PublishStateAndNotify(StateChangeCode::kConfigApplied);
    sundeck::log::Log()->info("applied config hot reload (active_profile={}, released={})",
                              engine_->ActiveProfileId(), n);
}

void KeyboardHookService::HandleApplyPause() {
    std::optional<bool> apply;
    {
        std::lock_guard<std::mutex> lock(pendingMutex_);
        apply = pendingPause_;
        pendingPause_.reset();
    }
    if (!apply.has_value() || !engine_.has_value()) {
        return;
    }
    sundeck::keymap::InjectedKeyEvent release[256];
    const std::size_t n = engine_->ApplyPauseSet(*apply, release);
    if (n > 0) {
        (void)DeliverKeyBatch({release, n});
    }
    PublishStateAndNotify(StateChangeCode::kPauseChanged);
    // (fmt v12 format strings are consteval — no runtime ternaries.)
    if (*apply) {
        sundeck::log::Log()->info("engine paused (released {} key(s))", n);
    } else {
        sundeck::log::Log()->info("engine resumed");
    }
}

void KeyboardHookService::PublishStateAndNotify(StateChangeCode code) {
    {
        std::lock_guard<std::mutex> lock(snapshotMutex_);
        PublishSnapshotLocked();
    }
    if (owner_ != nullptr) {
        ::PostMessageW(owner_, WM_SUNDECK_STATE_CHANGED,
                       static_cast<WPARAM>(code), 0);
    }
}

void KeyboardHookService::PublishSnapshotLocked() {
    snapshot_.activeProfileId = std::string(engine_->ActiveProfileId());
    snapshot_.activeProfileName = std::string(engine_->ActiveProfileName());
    snapshot_.paused = engine_->IsPaused();
    snapshot_.moonlightFocused =
        moonlightFocused_.load(std::memory_order_relaxed);
    snapshot_.hookRunning = true;
}

// ---------------------------------------------------------------------------
// System callbacks (hook thread only)
// ---------------------------------------------------------------------------

LRESULT CALLBACK KeyboardHookService::LowLevelKeyboardProc(int nCode,
                                                            WPARAM wParam,
                                                            LPARAM lParam) {
    // Fastest exits first: pass-through contract events we did not act on.
    if (nCode != HC_ACTION || lParam == 0) {
        return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
    }
    const auto* kb = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
    // 1) Our own SendInput events: bypass the engine entirely (anti-recursion).
    if (kb->dwExtraInfo ==
        static_cast<ULONG_PTR>(sundeck::keymap::kSunDeckExtraInfo)) {
        return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
    }
    KeyboardHookService* self = active_;
    if (self == nullptr || !self->engine_.has_value()) {
        return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
    }
    // 2) Zero interference whenever Moonlight is not focused (relaxed load:
    // flag is only a fast pre-filter; the engine re-checks its own state).
    if (!self->moonlightFocused_.load(std::memory_order_relaxed)) {
        return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
    }

    const bool down = (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN);
    const auto result =
        self->engine_->ProcessKey(static_cast<std::uint16_t>(kb->vkCode), down);

    if (!result.swallow) {
        return ::CallNextHookEx(nullptr, nCode, wParam, lParam);
    }
    if (result.eventCount > 0) {
        (void)DeliverKeyBatch({result.events.data(), result.eventCount});
    }

    // Commit hotkey transitions right here (still on the hook thread, still
    // inside the callback but these are rare, O(1) operations).
    switch (result.event) {
        case sundeck::keymap::EngineEventId::kModeSwitchHotkey: {
            sundeck::keymap::InjectedKeyEvent release[256];
            const std::size_t n = self->engine_->ApplyModeSwitchHotkey(release);
            if (n > 0) {
                (void)DeliverKeyBatch({release, n});
            }
            self->PublishStateAndNotify(StateChangeCode::kModeSwitched);
            sundeck::log::Log()->info(
                "mode hotkey: switched to profile '{}' (released {} key(s))",
                self->engine_->ActiveProfileId(), n);
            break;
        }
        case sundeck::keymap::EngineEventId::kPauseHotkey: {
            sundeck::keymap::InjectedKeyEvent release[256];
            const std::size_t n = self->engine_->ApplyPauseToggle(release);
            if (n > 0) {
                (void)DeliverKeyBatch({release, n});
            }
            self->PublishStateAndNotify(StateChangeCode::kPauseChanged);
            if (self->engine_->IsPaused()) {
                sundeck::log::Log()->info(
                    "pause hotkey: engine paused (released {} key(s))", n);
            } else {
                sundeck::log::Log()->info("pause hotkey: engine resumed");
            }
            break;
        }
        default:
            break;
    }
    return 1;  // swallow the original physical event
}

VOID CALLBACK KeyboardHookService::ForegroundWinEventProc(
    HWINEVENTHOOK /*hook*/, DWORD event, HWND hwnd, LONG /*idObject*/,
    LONG /*idChild*/, DWORD /*idEventThread*/, DWORD /*dwmsEventTime*/) {
    KeyboardHookService* self = active_;
    if (self == nullptr || event != EVENT_SYSTEM_FOREGROUND ||
        !self->engine_.has_value()) {
        return;
    }
    const bool focused = IsMoonlightWindow(hwnd);
    const bool wasFocused = self->engine_->SetFocus(focused);
    self->moonlightFocused_.store(focused, std::memory_order_release);

    if (wasFocused && !focused) {
        // Critical anti-stuck path: release every tracked injected key in one
        // batch before any other application sees the keyboard.
        sundeck::keymap::InjectedKeyEvent release[256];
        const std::size_t n = self->engine_->OnFocusLost(release);
        if (n > 0) {
            (void)DeliverKeyBatch({release, n});
        }
        sundeck::log::Log()->info(
            "moonlight focus lost: released {} injected key(s)", n);
    } else if (focused && !wasFocused) {
        sundeck::log::Log()->info("moonlight focus gained");
    }
    self->PublishStateAndNotify(StateChangeCode::kFocusChanged);
}

}  // namespace sundeck::win
