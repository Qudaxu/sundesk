// KeymapEngine.hpp — deterministic, zero-heap hot-path key remapping state
// machine for SunDeck Windows Companion (Milestone 2).
//
// Design contract (docs/MILESTONE_2_PLAN.md §2.2–§2.5):
//  * Pure C++20, no <windows.h> — fully unit-testable on any platform.
//  * ProcessKey() is the WH_KEYBOARD_LL hot path: it only touches flat
//    std::array state on the stack/object (no allocation, no I/O, no locks)
//    and returns a small fixed-capacity batch of events for the caller to
//    SendInput in one shot.
//  * Large release batches (focus loss / mode switch / shutdown) go through
//    the span-based APIs so the caller can pass a 256-slot stack buffer.
//  * Three modes: uu_office, mac_physical, bypass — plus generic "custom"
//    profiles driven entirely by the schema-validated KeymapConfig.
//
// Key safety behaviors implemented here:
//  * Anti-recursion: the hook layer stamps every synthetic event with
//    kSunDeckExtraInfo and bypasses the engine for tagged events; the engine
//    never sees its own injections.
//  * Start-menu masking: a single tap of a key whose single-key mapping
//    outputs VK_LWIN is followed (on key-up) by a bare key-up of the
//    unassigned 0xE8 mask key, mirroring PowerToys/AHK #MenuMaskKey, so
//    explorer.exe does not pop the Start menu while Moonlight still receives
//    the full Command semantics.
//  * Out-of-order key release: LCtrl may be released before the trigger key;
//    the stray trigger key-up is swallowed via a pending-swallow bitmap.
//  * Auto-repeat: physical key repeats of an active combo trigger re-inject
//    the output key so long-press repeat keeps working remotely.
//  * Focus-loss protection: OnFocusLost() releases every tracked injected
//    key (normal keys first, modifiers last, mask before VK_LWIN).

#pragma once

#include <array>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>

#include "keymap/KeymapConfig.hpp"
#include "keymap/VirtualKeys.hpp"

namespace sundeck::keymap {

// Maximum number of injection events a single ProcessKey() can produce.
inline constexpr std::size_t kMaxKeyBatch = 8;
// Maximum injected keys tracked (covers the whole virtual-key space).
inline constexpr std::size_t kVkCount = 256;

struct InjectedKeyEvent {
    std::uint16_t vk;
    bool down;  // true = key-down, false = key-up

    // Catch2 decomposes REQUIRE(a == b) expressions; defaulted equality keeps
    // the test assertions exact without hand-written comparators.
    bool operator==(const InjectedKeyEvent&) const = default;
};

enum class EngineEventId : std::uint8_t {
    kNone = 0,
    // RCtrl+RShift+M cycle hotkey matched; caller must invoke
    // ApplyModeSwitchHotkey() to commit the transition.
    kModeSwitchHotkey,
    // RCtrl+RShift+P pause toggle matched; caller must invoke
    // ApplyPauseToggle() to commit the transition.
    kPauseHotkey,
};

struct ProcessResult {
    bool swallow = false;      // true => hook returns 1 (event consumed)
    EngineEventId event = EngineEventId::kNone;
    std::uint32_t eventCount = 0;
    std::array<InjectedKeyEvent, kMaxKeyBatch> events{};
};

class KeymapEngine {
public:
    explicit KeymapEngine(KeymapConfig config);

    // Focus is owned by the caller (SetWinEventHook). Returns the previous
    // value so the caller can detect true->false transitions and request
    // OnFocusLost() releases.
    bool SetFocus(bool focused);
    [[nodiscard]] bool IsFocused() const noexcept { return focused_; }

    // ---- Hot path (WH_KEYBOARD_LL callback) --------------------------------
    // vk: physical virtual key code; down: true for WM_KEYDOWN/WM_SYSKEYDOWN.
    [[nodiscard]] ProcessResult ProcessKey(std::uint16_t vk, bool down);

    // ---- Committing operations (called by the hook thread OUTSIDE the LL
    // callback; return release batches to inject via SendInput) -------------
    // Releases all injected keys (keeping physical state), then cycles the
    // active profile uu_office -> mac_physical -> bypass -> ... (order of
    // config profiles). Returns number of release events written.
    std::size_t ApplyModeSwitchHotkey(std::span<InjectedKeyEvent> out);
    // Releases all injected keys, then flips paused_.
    std::size_t ApplyPauseToggle(std::span<InjectedKeyEvent> out);
    // Sets pause to an explicit value requested from the settings UI.
    std::size_t ApplyPauseSet(bool paused, std::span<InjectedKeyEvent> out);
    // Hot config reload from the UI. Releases injected keys first, then swaps
    // the whole config (active profile must exist, else falls back to the
    // first profile).
    std::size_t ApplyConfig(const KeymapConfig& config,
                            std::span<InjectedKeyEvent> out);
    // Focus lost: releases every injected key (normal keys first, modifiers
    // last, mask before LWin) and clears all physical/combo/latch state.
    std::size_t OnFocusLost(std::span<InjectedKeyEvent> out);
    // Final cleanup at hook shutdown: same as OnFocusLost.
    std::size_t PrepareShutdown(std::span<InjectedKeyEvent> out);

    // ---- Introspection (tests / UI snapshot) --------------------------------
    [[nodiscard]] bool IsPaused() const noexcept { return paused_; }
    [[nodiscard]] std::string_view ActiveProfileId() const noexcept {
        return activeProfileId_;
    }
    [[nodiscard]] std::string_view ActiveProfileName() const noexcept {
        return active_ != nullptr ? std::string_view(active_->name)
                                  : std::string_view();
    }
    [[nodiscard]] KeymapMode ActiveProfileMode() const noexcept {
        return active_ != nullptr ? active_->mode : KeymapMode::kBypass;
    }
    [[nodiscard]] const KeymapConfig& config() const noexcept { return config_; }
    [[nodiscard]] bool IsInjected(std::uint16_t vk) const noexcept {
        return injected_[vk];
    }
    [[nodiscard]] std::size_t InjectedCount() const noexcept {
        std::size_t n = 0;
        for (const bool b : injected_) {
            n += b ? 1 : 0;
        }
        return n;
    }
    [[nodiscard]] bool HasActiveCombo() const noexcept { return combo_.active; }
    [[nodiscard]] bool HasActiveLatch() const noexcept { return latch_.active; }

private:
    struct ActiveCombo {
        bool active = false;
        std::uint16_t triggerVk = 0;          // physical key that started it
        std::uint16_t outKey = 0;             // injected trigger replacement
        bool outKeyDown = false;
        const ComboRewriteRule* rule = nullptr;  // points into config_.profiles
        std::array<std::uint16_t, 4> liftedMods{};  // trigger modifiers we lifted
        std::size_t liftedCount = 0;
        std::array<std::uint16_t, 4> injectedOutMods{};  // out mods we actually injected
        std::size_t outModCount = 0;
        void Reset() { *this = ActiveCombo{}; }
    };

    struct ActiveLatch {
        bool active = false;
        std::uint16_t sourceMod = 0;   // physical LAlt (released => latch ends)
        std::uint16_t outKey = 0;      // Tab
        bool outKeyDown = false;
        const ComboRewriteRule* rule = nullptr;
        std::array<std::uint16_t, 4> injectedOutMods{};
        std::size_t outModCount = 0;
        void Reset() { *this = ActiveLatch{}; }
    };

    // Emits into the fixed hot-path batch (clamped defensively; by design no
    // path produces more than kMaxKeyBatch events).
    void EmitHot(ProcessResult& r, std::uint16_t vk, bool down);

    // Common release-all core. Returns events written to `out`.
    std::size_t ReleaseAll(std::span<InjectedKeyEvent> out, bool clearPhysical);

    // Hot path helpers.
    [[nodiscard]] bool MatchHotkey(const std::vector<std::uint16_t>& hotkey,
                                   std::uint16_t vk, bool down) const;
    void HandleSingleMapDown(std::uint16_t vk, ProcessResult& r);
    void HandleSingleMapUp(std::uint16_t vk, ProcessResult& r);
    void HandleNonMappedDown(std::uint16_t vk, ProcessResult& r);
    void HandleNonMappedUp(std::uint16_t vk, ProcessResult& r);
    void BeginCombo(const ComboRewriteRule& rule, std::uint16_t vk, ProcessResult& r);
    void BeginLatch(const ComboRewriteRule& rule, std::uint16_t vk, ProcessResult& r);
    void CompleteCombo(ProcessResult& r, bool triggerStillPhysicallyDown);
    void CompleteLatch(ProcessResult& r);

    void SelectActiveProfile();

    KeymapConfig config_;
    std::string activeProfileId_;
    const KeymapProfile* active_ = nullptr;

    bool focused_ = false;
    bool paused_ = false;

    std::array<bool, kVkCount> physicalDown_{};
    std::array<bool, kVkCount> injected_{};
    std::array<bool, kVkCount> pendingSwallowUp_{};

    bool winTapCandidate_ = false;   // mapped-LWin single-tap candidate
    std::uint16_t winTapSourceVk_ = 0;

    ActiveCombo combo_;
    ActiveLatch latch_;
};

}  // namespace sundeck::keymap
