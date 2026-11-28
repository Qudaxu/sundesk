// KeymapEngine.cpp — see KeymapEngine.hpp for the design contract.
//
// Threading/lifetime note: all methods run on the single hook thread
// (WH_KEYBOARD_LL + SetWinEventHook callbacks share one message loop, per
// MILESTONE_2_PLAN §2.2), so no internal synchronization is needed or allowed.

#include "keymap/KeymapEngine.hpp"

#include <algorithm>
#include <map>

namespace sundeck::keymap {

namespace {

// The Mac app-switcher rewrite (LAlt+Tab -> LWin+Tab) is the one rule that
// needs latch semantics: the output modifier must stay latched while the
// source modifier (LAlt) is held, so repeated Tab taps cycle the remote
// app switcher; the latch ends when LAlt is physically released.
bool IsMacAppSwitcherLatchRule(const ComboRewriteRule& rule) {
    if (rule.triggerModifiers.size() != 1 ||
        rule.triggerModifiers[0] != kVkLmenu) {
        return false;
    }
    if (!rule.outputKey.has_value() || *rule.outputKey != kVkTab) {
        return false;
    }
    return std::find(rule.outputModifiers.begin(), rule.outputModifiers.end(),
                     kVkLwin) != rule.outputModifiers.end();
}

}  // namespace

KeymapEngine::KeymapEngine(KeymapConfig config)
    : config_(std::move(config)) {
    // Honor the config's declared active profile; SelectActiveProfile only
    // repairs the fallback when the id is missing from the profile list.
    activeProfileId_ = config_.activeProfile;
    SelectActiveProfile();
}

void KeymapEngine::SelectActiveProfile() {
    const KeymapProfile* p = config_.FindProfile(activeProfileId_);
    if (p == nullptr) {
        p = config_.profiles.empty() ? nullptr : &config_.profiles.front();
        activeProfileId_ = p != nullptr ? p->id : std::string();
    }
    active_ = p;
}

bool KeymapEngine::SetFocus(bool focused) {
    const bool prev = focused_;
    if (focused_ == focused) {
        return prev;
    }
    focused_ = focused;
    if (focused) {
        // Fresh start: any combo/latch from the previous session is void.
        combo_.Reset();
        latch_.Reset();
        pendingSwallowUp_.fill(false);
        winTapCandidate_ = false;
    }
    return prev;
}

void KeymapEngine::EmitHot(ProcessResult& r, std::uint16_t vk, bool down) {
    if (r.eventCount >= kMaxKeyBatch) {
        return;  // defensive clamp; no designed path reaches this
    }
    r.events[r.eventCount++] = InjectedKeyEvent{vk, down};
}

bool KeymapEngine::MatchHotkey(const std::vector<std::uint16_t>& hotkey,
                               std::uint16_t vk, bool down) const {
    if (!down || hotkey.size() < 2) {
        return false;
    }
    if (vk != hotkey.back()) {
        return false;
    }
    for (std::size_t i = 0; i + 1 < hotkey.size(); ++i) {
        if (!physicalDown_[hotkey[i]]) {
            return false;
        }
    }
    return true;
}

ProcessResult KeymapEngine::ProcessKey(std::uint16_t vk, bool down) {
    ProcessResult r;

    // Zero interference whenever Moonlight is not focused: notepad/desktop
    // keep 100% native Win / Ctrl+C / Ctrl+V behavior (PRD DoD #1).
    if (!focused_) {
        return r;
    }

    // A fresh physical key-down cancels any pending stray key-up swallow.
    if (down && pendingSwallowUp_[vk]) {
        pendingSwallowUp_[vk] = false;
    }

    // Global hotkeys (RCtrl+RShift+M / RCtrl+RShift+P) stay live in every
    // mode and while paused so the engine can always be reached from the
    // keyboard inside Moonlight. The caller commits the transition via the
    // Apply* APIs (which release injected keys first).
    if (config_.switchHotkey.has_value() &&
        MatchHotkey(*config_.switchHotkey, vk, down)) {
        r.swallow = true;
        r.event = EngineEventId::kModeSwitchHotkey;
        pendingSwallowUp_[vk] = true;  // swallow the matching key-up too
        return r;
    }
    if (config_.pauseHotkey.has_value() &&
        MatchHotkey(*config_.pauseHotkey, vk, down)) {
        r.swallow = true;
        r.event = EngineEventId::kPauseHotkey;
        pendingSwallowUp_[vk] = true;
        return r;
    }

    // Track physical state for every event while focused (hotkey detection
    // and combo matching depend on it, also while paused).
    physicalDown_[vk] = down;

    // Any other physical key-down breaks the "LWin tapped alone" candidacy.
    if (down && winTapCandidate_ && vk != winTapSourceVk_) {
        winTapCandidate_ = false;
    }

    // Swallow a pending stray key-up (out-of-order combo completion already
    // released the trigger remotely; the orphan key-up must not leak through).
    // This bookkeeping runs BEFORE the pause/mode gates so no stray key-up
    // can ever leak regardless of engine state.
    if (!down && pendingSwallowUp_[vk]) {
        pendingSwallowUp_[vk] = false;
        r.swallow = true;
        return r;
    }

    // Paused: everything except the hotkeys above passes through untouched.
    if (paused_) {
        return r;
    }

    // Single-key map lookup (nullptr-safe: a config without profiles treats
    // everything as passthrough).
    static const std::map<std::uint16_t, std::uint16_t> kEmptyMap;
    const auto& singleMap = active_ != nullptr ? active_->singleKeyMap : kEmptyMap;
    const auto single = singleMap.find(vk);
    if (single != singleMap.end()) {
        if (down) {
            HandleSingleMapDown(vk, r);
        } else {
            HandleSingleMapUp(vk, r);
        }
        return r;
    }

    if (down) {
        HandleNonMappedDown(vk, r);
    } else {
        HandleNonMappedUp(vk, r);
    }
    return r;
}

// ---- Single-key map (intercepted & re-injected managed keys) ----------------

void KeymapEngine::HandleSingleMapDown(std::uint16_t vk, ProcessResult& r) {
    // Repeats of a trigger modifier we already lifted for an active combo
    // must not re-press it remotely (would corrupt Cmd+<key> into
    // Ctrl+Cmd+<key>).
    if (combo_.active) {
        for (std::size_t i = 0; i < combo_.liftedCount; ++i) {
            if (combo_.liftedMods[i] == vk) {
                r.swallow = true;
                return;
            }
        }
    }
    // Same for the latch source (LAlt) while the Win latch is held.
    if (latch_.active && latch_.sourceMod == vk) {
        r.swallow = true;
        return;
    }

    const std::uint16_t mapped = active_->singleKeyMap.at(vk);
    r.swallow = true;
    EmitHot(r, mapped, true);
    injected_[mapped] = true;
    if (mapped == kVkLwin) {
        // Track "LWin tapped alone" candidacy for the Start-menu mask.
        winTapCandidate_ = true;
        winTapSourceVk_ = vk;
    }
}

void KeymapEngine::HandleSingleMapUp(std::uint16_t vk, ProcessResult& r) {
    // LAlt release ends the Alt+Tab latch: release Tab (if still held) and
    // the latched LWin. No Alt restore — it is physically released.
    if (latch_.active && latch_.sourceMod == vk) {
        CompleteLatch(r);
        return;
    }
    // Releasing a combo's trigger modifier out of order (before the trigger
    // key, e.g. Ctrl released while C is still held) completes the combo now;
    // the later stray C key-up is swallowed via pendingSwallowUp_.
    if (combo_.active) {
        for (std::size_t i = 0; i < combo_.liftedCount; ++i) {
            if (combo_.liftedMods[i] == vk) {
                CompleteCombo(r, /*triggerStillPhysicallyDown=*/true);
                return;
            }
        }
    }

    const std::uint16_t mapped = active_->singleKeyMap.at(vk);
    r.swallow = true;
    if (mapped == kVkLwin && winTapCandidate_ && winTapSourceVk_ == vk) {
        // Single-tap LWin: inject the 0xE8 mask key-up right before the
        // LWin key-up so the Windows Start menu does not pop (PowerToys /
        // AHK #MenuMaskKey mechanism) while Moonlight keeps full Command.
        EmitHot(r, kMenuMaskVk, false);
        winTapCandidate_ = false;
    }
    EmitHot(r, mapped, false);
    injected_[mapped] = false;
}

// ---- Combo engine -------------------------------------------------------------

void KeymapEngine::HandleNonMappedDown(std::uint16_t vk, ProcessResult& r) {
    // Auto-repeat of the active combo trigger: re-inject the output key so
    // long-press repeat keeps working in the remote session.
    if (combo_.active) {
        if (vk == combo_.triggerVk) {
            r.swallow = true;
            EmitHot(r, combo_.outKey, true);
            combo_.outKeyDown = true;
        }
        // Any other key during a combo passes through: the OS already holds
        // the latched output modifiers, so e.g. pressing V while Ctrl+C is
        // rewritten naturally reaches the remote as Cmd+V. Deliberate,
        // deterministic behavior for multi-key presses.
        return;
    }
    // Tab taps inside an active latch cycle the remote app switcher.
    if (latch_.active) {
        if (vk == latch_.outKey) {
            r.swallow = true;
            EmitHot(r, latch_.outKey, true);
            injected_[latch_.outKey] = true;
            latch_.outKeyDown = true;
        }
        return;
    }

    if (active_ == nullptr) {
        return;
    }
    for (const auto& rule : active_->comboRewrites) {
        const bool isLatch = IsMacAppSwitcherLatchRule(rule);
        if (isLatch && !active_->interceptSystemKeys) {
            continue;  // Alt+Tab rewrite only when system keys are intercepted
        }
        if (std::find(rule.triggerKeys.begin(), rule.triggerKeys.end(), vk) ==
            rule.triggerKeys.end()) {
            continue;
        }
        bool modsHeld = true;
        for (const auto m : rule.triggerModifiers) {
            if (!physicalDown_[m]) {
                modsHeld = false;
                break;
            }
        }
        if (!modsHeld) {
            continue;
        }
        if (isLatch) {
            BeginLatch(rule, vk, r);
        } else {
            BeginCombo(rule, vk, r);
        }
        return;
    }
    // No rule matched: passthrough (r.swallow stays false).
}

void KeymapEngine::HandleNonMappedUp(std::uint16_t vk, ProcessResult& r) {
    if (combo_.active && vk == combo_.triggerVk) {
        CompleteCombo(r, /*triggerStillPhysicallyDown=*/false);
        return;
    }
    if (latch_.active && vk == latch_.outKey) {
        r.swallow = true;
        EmitHot(r, latch_.outKey, false);
        injected_[latch_.outKey] = false;
        latch_.outKeyDown = false;
        return;
    }
    // Anything else passes through untouched.
}

void KeymapEngine::BeginCombo(const ComboRewriteRule& rule, std::uint16_t vk,
                              ProcessResult& r) {
    r.swallow = true;
    combo_.Reset();
    combo_.active = true;
    combo_.rule = &rule;
    combo_.triggerVk = vk;
    combo_.outKey = rule.outputKey.has_value() ? *rule.outputKey : vk;

    // 1) Temporarily lift the trigger modifiers (e.g. remote Ctrl).
    for (const auto m : rule.triggerModifiers) {
        EmitHot(r, m, false);
        injected_[m] = false;
        if (combo_.liftedCount < combo_.liftedMods.size()) {
            combo_.liftedMods[combo_.liftedCount++] = m;
        }
    }
    // 2) Press the output modifiers, skipping ones already physically held
    //    (Shift piggybacks: Ctrl+Shift+C -> Win+Shift+C without double press).
    for (const auto om : rule.outputModifiers) {
        if (physicalDown_[om]) {
            continue;
        }
        EmitHot(r, om, true);
        injected_[om] = true;
        if (combo_.outModCount < combo_.injectedOutMods.size()) {
            combo_.injectedOutMods[combo_.outModCount++] = om;
        }
    }
    // 3) Press the output key (trigger key itself when no output_key given).
    EmitHot(r, combo_.outKey, true);
    injected_[combo_.outKey] = true;
    combo_.outKeyDown = true;
}

void KeymapEngine::BeginLatch(const ComboRewriteRule& rule, std::uint16_t vk,
                              ProcessResult& r) {
    r.swallow = true;
    latch_.Reset();
    latch_.active = true;
    latch_.rule = &rule;
    latch_.sourceMod = rule.triggerModifiers.front();
    latch_.outKey = rule.outputKey.has_value() ? *rule.outputKey : vk;

    // Lift LAlt so the remote never sees Alt while the switcher is up.
    EmitHot(r, latch_.sourceMod, false);
    injected_[latch_.sourceMod] = false;
    // Latch LWin down.
    for (const auto om : rule.outputModifiers) {
        if (physicalDown_[om]) {
            continue;
        }
        EmitHot(r, om, true);
        injected_[om] = true;
        if (latch_.outModCount < latch_.injectedOutMods.size()) {
            latch_.injectedOutMods[latch_.outModCount++] = om;
        }
    }
    // Press Tab.
    EmitHot(r, latch_.outKey, true);
    injected_[latch_.outKey] = true;
    latch_.outKeyDown = true;
}

void KeymapEngine::CompleteCombo(ProcessResult& r,
                                 bool triggerStillPhysicallyDown) {
    r.swallow = true;
    if (combo_.outKeyDown) {
        EmitHot(r, combo_.outKey, false);
        injected_[combo_.outKey] = false;
        combo_.outKeyDown = false;
    }
    // Release output modifiers in reverse press order (only those still
    // tracked as injected — pathological single-map interleavings may have
    // released one already).
    for (std::size_t i = combo_.outModCount; i-- > 0;) {
        const auto om = combo_.injectedOutMods[i];
        if (!injected_[om]) {
            continue;
        }
        EmitHot(r, om, false);
        injected_[om] = false;
    }
    if (triggerStillPhysicallyDown) {
        // Out-of-order release: the trigger key is still physically held and
        // its eventual key-up must be swallowed silently.
        pendingSwallowUp_[combo_.triggerVk] = true;
    }
    // Restore lifted trigger modifiers that are still physically held.
    for (std::size_t i = combo_.liftedCount; i-- > 0;) {
        const auto m = combo_.liftedMods[i];
        if (physicalDown_[m]) {
            EmitHot(r, m, true);
            injected_[m] = true;
        }
    }
    combo_.Reset();
}

void KeymapEngine::CompleteLatch(ProcessResult& r) {
    r.swallow = true;
    if (latch_.outKeyDown) {
        EmitHot(r, latch_.outKey, false);
        injected_[latch_.outKey] = false;
        latch_.outKeyDown = false;
        // Tab is still physically held (if it is); swallow its stray key-up.
        pendingSwallowUp_[latch_.outKey] = true;
    }
    for (std::size_t i = latch_.outModCount; i-- > 0;) {
        const auto om = latch_.injectedOutMods[i];
        if (!injected_[om]) {
            continue;
        }
        EmitHot(r, om, false);
        injected_[om] = false;
    }
    // The mask is not needed here: Tab was pressed while LWin was latched,
    // so the Start menu would not trigger anyway.
    latch_.Reset();
}

// ---- Committing operations -----------------------------------------------------

std::size_t KeymapEngine::ReleaseAll(std::span<InjectedKeyEvent> out,
                                     bool clearPhysical) {
    std::size_t n = 0;
    // Normal keys first, so an app receiving the release burst does not see
    // modifier-less dangling presses.
    for (std::uint16_t vk = 0; vk < kVkCount; ++vk) {
        if (injected_[vk] && !IsModifierKey(vk)) {
            if (n < out.size()) {
                out[n++] = InjectedKeyEvent{vk, false};
            }
            injected_[vk] = false;
        }
    }
    // Modifiers last; VK_LWIN gets a mask key-up right before its release to
    // keep the Start menu closed even mid-combination.
    for (std::uint16_t vk = 0; vk < kVkCount; ++vk) {
        if (!injected_[vk] || !IsModifierKey(vk)) {
            continue;
        }
        if (vk == kVkLwin && n < out.size()) {
            out[n++] = InjectedKeyEvent{kMenuMaskVk, false};
        }
        if (n < out.size()) {
            out[n++] = InjectedKeyEvent{vk, false};
        }
        injected_[vk] = false;
    }
    combo_.Reset();
    latch_.Reset();
    winTapCandidate_ = false;
    if (clearPhysical) {
        // Full reset (focus loss / shutdown): physical state is void, so any
        // pending out-of-order swallows are meaningless too. Mode switches,
        // pause toggles and config reloads keep both — the user's physical
        // keys are still held and their key-ups must keep being swallowed.
        physicalDown_.fill(false);
        pendingSwallowUp_.fill(false);
    }
    return n;
}

std::size_t KeymapEngine::ApplyModeSwitchHotkey(std::span<InjectedKeyEvent> out) {
    const std::size_t n = ReleaseAll(out, /*clearPhysical=*/false);
    if (config_.profiles.empty()) {
        return n;
    }
    std::size_t index = 0;
    for (std::size_t i = 0; i < config_.profiles.size(); ++i) {
        if (config_.profiles[i].id == activeProfileId_) {
            index = i;
            break;
        }
    }
    const std::size_t next = (index + 1) % config_.profiles.size();
    activeProfileId_ = config_.profiles[next].id;
    SelectActiveProfile();
    return n;
}

std::size_t KeymapEngine::ApplyPauseToggle(std::span<InjectedKeyEvent> out) {
    const std::size_t n = ReleaseAll(out, /*clearPhysical=*/false);
    paused_ = !paused_;
    return n;
}

std::size_t KeymapEngine::ApplyPauseSet(bool paused, std::span<InjectedKeyEvent> out) {
    if (paused_ == paused) {
        return 0;
    }
    const std::size_t n = ReleaseAll(out, /*clearPhysical=*/false);
    paused_ = paused;
    return n;
}

std::size_t KeymapEngine::ApplyConfig(const KeymapConfig& config,
                                      std::span<InjectedKeyEvent> out) {
    const std::size_t n = ReleaseAll(out, /*clearPhysical=*/false);
    config_ = config;
    activeProfileId_ = config_.activeProfile;
    SelectActiveProfile();
    return n;
}

std::size_t KeymapEngine::OnFocusLost(std::span<InjectedKeyEvent> out) {
    return ReleaseAll(out, /*clearPhysical=*/true);
}

std::size_t KeymapEngine::PrepareShutdown(std::span<InjectedKeyEvent> out) {
    return ReleaseAll(out, /*clearPhysical=*/true);
}

}  // namespace sundeck::keymap
