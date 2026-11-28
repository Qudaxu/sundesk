// KeymapEngineTests.cpp — exhaustive state-machine coverage for the SunDeck
// keymap engine (Catch2 v3). All tests feed synthetic physical key events and
// assert on the emitted decision batches; the engine is fully deterministic
// and platform independent (no Win32 required).

#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <array>
#include <initializer_list>
#include <utility>
#include <vector>

#include "keymap/KeymapEngine.hpp"
#include "keymap/VirtualKeys.hpp"

namespace km = sundeck::keymap;

namespace {

using Batch = std::vector<km::InjectedKeyEvent>;

Batch BatchOf(const km::ProcessResult& r) {
    return Batch(r.events.begin(), r.events.begin() + r.eventCount);
}

bool Contains(const Batch& b, std::uint16_t vk, bool down) {
    for (const auto& e : b) {
        if (e.vk == vk && e.down == down) {
            return true;
        }
    }
    return false;
}

bool ContainsKey(const Batch& b, std::uint16_t vk) {
    return std::any_of(b.begin(), b.end(),
                       [vk](const auto& e) { return e.vk == vk; });
}

// Feeds (vk, down) through the engine and collects the emitted batch.
km::ProcessResult Press(km::KeymapEngine& e, std::uint16_t vk, bool down) {
    return e.ProcessKey(vk, down);
}
km::ProcessResult Down(km::KeymapEngine& e, std::uint16_t vk) {
    return Press(e, vk, true);
}
km::ProcessResult Up(km::KeymapEngine& e, std::uint16_t vk) {
    return Press(e, vk, false);
}

// Releases events to a scratch buffer via a big-buffer API.
Batch Drain(std::size_t (km::KeymapEngine::*fn)(std::span<km::InjectedKeyEvent>),
            km::KeymapEngine& e) {
    std::array<km::InjectedKeyEvent, 256> buf{};
    const std::size_t n = (e.*fn)(buf);
    return Batch(buf.begin(), buf.begin() + n);
}

}  // namespace

// ---------------------------------------------------------------------------
// Focus gating — PRD §7 Milestone 2 DoD #1 (zero interference)
// ---------------------------------------------------------------------------

TEST_CASE("unfocused: all keys pass through with zero events") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(false);
    REQUIRE_FALSE(engine.IsFocused());

    for (const auto [vk, down] :
         std::initializer_list<std::pair<std::uint16_t, bool>>{
             {km::kVkLwin, true}, {km::kVkLwin, false}, {km::kVkC, true},
             {km::kVkLcontrol, true}, {km::kVkC, false}, {km::kVkM, true}}) {
        const auto r = Press(engine, vk, down);
        REQUIRE_FALSE(r.swallow);
        REQUIRE(r.eventCount == 0);
        REQUIRE(r.event == km::EngineEventId::kNone);
    }
}

// ---------------------------------------------------------------------------
// Bypass mode — DoD / plan §2.5 mode 3
// ---------------------------------------------------------------------------

TEST_CASE("bypass mode passes everything through") {
    auto config = km::BuildDefaultConfig();
    config.activeProfile = "bypass";
    km::KeymapEngine engine(config);
    engine.SetFocus(true);

    for (const auto& [vk, down] :
         std::initializer_list<std::pair<std::uint16_t, bool>>{
             {km::kVkLwin, true}, {km::kVkSpace, true}, {km::kVkSpace, false},
             {km::kVkLwin, false}, {km::kVkLcontrol, true}, {km::kVkC, true},
             {km::kVkC, false}, {km::kVkLcontrol, false}}) {
        const auto r = Press(engine, vk, down);
        REQUIRE_FALSE(r.swallow);
        REQUIRE(r.eventCount == 0);
    }
    REQUIRE(engine.InjectedCount() == 0);
}

// ---------------------------------------------------------------------------
// uu_office — single-key map: LWin / LAlt / LCtrl / Delete / Backspace
// ---------------------------------------------------------------------------

TEST_CASE("uu_office: single LWin tap is re-injected with Start-menu mask") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    const auto down = Down(engine, km::kVkLwin);
    REQUIRE(down.swallow);
    REQUIRE(BatchOf(down) == Batch{{km::kVkLwin, true}});
    REQUIRE(engine.IsInjected(km::kVkLwin));

    const auto up = Up(engine, km::kVkLwin);
    REQUIRE(up.swallow);
    // Mask key-up (0xE8) immediately before the LWin key-up.
    REQUIRE(BatchOf(up) == Batch{{km::kMenuMaskVk, false}, {km::kVkLwin, false}});
    REQUIRE_FALSE(engine.IsInjected(km::kVkLwin));
}

TEST_CASE("uu_office: LWin+Space keeps Command semantics without mask") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    REQUIRE(Down(engine, km::kVkLwin).swallow);
    const auto space = Down(engine, km::kVkSpace);
    REQUIRE_FALSE(space.swallow);      // Space passes through untouched
    REQUIRE(space.eventCount == 0);
    const auto spaceUp = Up(engine, km::kVkSpace);
    REQUIRE_FALSE(spaceUp.swallow);

    const auto up = Up(engine, km::kVkLwin);
    REQUIRE(up.swallow);
    // No 0xE8 mask: another key (Space) was pressed while Win was down, so
    // Windows would not open the Start menu anyway.
    REQUIRE(BatchOf(up) == Batch{{km::kVkLwin, false}});
}

TEST_CASE("uu_office: LWin auto-repeat keeps injecting key-downs") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    REQUIRE(BatchOf(Down(engine, km::kVkLwin)) == Batch{{km::kVkLwin, true}});
    REQUIRE(BatchOf(Down(engine, km::kVkLwin)) == Batch{{km::kVkLwin, true}});
    REQUIRE(BatchOf(Up(engine, km::kVkLwin)) ==
            Batch{{km::kMenuMaskVk, false}, {km::kVkLwin, false}});
}

TEST_CASE("uu_office: identity-mapped LCtrl/Alt/Delete/Backspace reinject") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    for (const auto vk : {km::kVkLcontrol, km::kVkLmenu, km::kVkDelete, km::kVkBack}) {
        const auto d = Down(engine, vk);
        REQUIRE(d.swallow);
        REQUIRE(BatchOf(d) == Batch{{vk, true}});
        const auto u = Up(engine, vk);
        REQUIRE(u.swallow);
        REQUIRE(BatchOf(u) == Batch{{vk, false}});
        REQUIRE_FALSE(engine.IsInjected(vk));
    }
}

// ---------------------------------------------------------------------------
// uu_office — 12 office combo rewrites + Shift piggyback
// ---------------------------------------------------------------------------

TEST_CASE("uu_office: all 12 office keys rewrite LCtrl+K -> LWin+K") {
    const std::uint16_t officeKeys[] = {
        km::kVkC, km::kVkV, km::kVkX, km::kVkZ, km::kVkA, km::kVkS,
        km::kVkF, km::kVkW, km::kVkT, km::kVkR, km::kVkN, km::kVkP,
    };
    for (const auto key : officeKeys) {
        km::KeymapEngine engine(km::BuildDefaultConfig());
        engine.SetFocus(true);

        REQUIRE(BatchOf(Down(engine, km::kVkLcontrol)) ==
                Batch{{km::kVkLcontrol, true}});
        // Press target key: lift Ctrl, press Win, press target.
        const auto press = Down(engine, key);
        REQUIRE(press.swallow);
        REQUIRE(BatchOf(press) ==
                Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true}, {key, true}});
        REQUIRE(engine.IsInjected(km::kVkLwin));
        REQUIRE(engine.IsInjected(key));

        // Release target key: release it + Win, restore Ctrl (still held).
        const auto release = Up(engine, key);
        REQUIRE(release.swallow);
        REQUIRE(BatchOf(release) ==
                Batch{{key, false}, {km::kVkLwin, false}, {km::kVkLcontrol, true}});
        REQUIRE(engine.IsInjected(km::kVkLcontrol));
        REQUIRE_FALSE(engine.IsInjected(km::kVkLwin));

        REQUIRE(BatchOf(Up(engine, km::kVkLcontrol)) ==
                Batch{{km::kVkLcontrol, false}});
        REQUIRE(engine.InjectedCount() == 0);
    }
}

TEST_CASE("uu_office: Ctrl+Shift+P piggybacks physical Shift (no double press)") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    REQUIRE(BatchOf(Down(engine, km::kVkLcontrol)) == Batch{{km::kVkLcontrol, true}});
    const auto shift = Down(engine, km::kVkLshift);
    REQUIRE_FALSE(shift.swallow);  // Shift is not intercepted — passes through
    REQUIRE(shift.eventCount == 0);

    const auto press = Down(engine, km::kVkP);
    REQUIRE(press.swallow);
    // Shift is NOT in the injection batch: the OS already holds it physically.
    REQUIRE(BatchOf(press) ==
            Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true}, {km::kVkP, true}});

    const auto release = Up(engine, km::kVkP);
    REQUIRE(BatchOf(release) ==
            Batch{{km::kVkP, false}, {km::kVkLwin, false}, {km::kVkLcontrol, true}});
    REQUIRE_FALSE(Up(engine, km::kVkLshift).swallow);
    REQUIRE(BatchOf(Up(engine, km::kVkLcontrol)) == Batch{{km::kVkLcontrol, false}});
}

TEST_CASE("uu_office: LCtrl+Y rewrites to LWin+LShift+Z (redo)") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    REQUIRE(BatchOf(Down(engine, km::kVkLcontrol)) == Batch{{km::kVkLcontrol, true}});

    const auto press = Down(engine, km::kVkY);
    REQUIRE(press.swallow);
    REQUIRE(BatchOf(press) ==
            Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true},
                  {km::kVkLshift, true}, {km::kVkZ, true}});

    const auto release = Up(engine, km::kVkY);
    REQUIRE(release.swallow);
    REQUIRE(BatchOf(release) ==
            Batch{{km::kVkZ, false}, {km::kVkLshift, false},
                  {km::kVkLwin, false}, {km::kVkLcontrol, true}});
    REQUIRE(BatchOf(Up(engine, km::kVkLcontrol)) == Batch{{km::kVkLcontrol, false}});
}

TEST_CASE("uu_office: LCtrl+Shift+Y skips the extra Shift injection") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLcontrol);
    REQUIRE_FALSE(Down(engine, km::kVkLshift).swallow);
    const auto press = Down(engine, km::kVkY);
    REQUIRE(BatchOf(press) ==
            Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true}, {km::kVkZ, true}});
}

TEST_CASE("uu_office: out-of-order release (Ctrl before C) cleans up fully") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLcontrol);
    const auto press = Down(engine, km::kVkC);
    REQUIRE(BatchOf(press) ==
            Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true}, {km::kVkC, true}});

    // Release LCtrl while C is still physically held: combo completes now and
    // must NOT restore Ctrl (it is physically up).
    const auto ctrlUp = Up(engine, km::kVkLcontrol);
    REQUIRE(ctrlUp.swallow);
    REQUIRE(BatchOf(ctrlUp) ==
            Batch{{km::kVkC, false}, {km::kVkLwin, false}});
    REQUIRE(engine.InjectedCount() == 0);

    // The stray C key-up arrives afterwards and is swallowed silently.
    const auto lateUp = Up(engine, km::kVkC);
    REQUIRE(lateUp.swallow);
    REQUIRE(lateUp.eventCount == 0);
    REQUIRE(engine.InjectedCount() == 0);
}

TEST_CASE("uu_office: auto-repeat of combo trigger re-injects output key") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLcontrol);
    REQUIRE(BatchOf(Down(engine, km::kVkC)) ==
            Batch{{km::kVkLcontrol, false}, {km::kVkLwin, true}, {km::kVkC, true}});

    // Two physical repeats (auto-repeat while held).
    REQUIRE(BatchOf(Down(engine, km::kVkC)) == Batch{{km::kVkC, true}});
    REQUIRE(BatchOf(Down(engine, km::kVkC)) == Batch{{km::kVkC, true}});

    // LCtrl repeats must NOT re-press remote Ctrl while the combo is live.
    REQUIRE(BatchOf(Down(engine, km::kVkLcontrol)).empty());

    const auto release = Up(engine, km::kVkC);
    REQUIRE(BatchOf(release) ==
            Batch{{km::kVkC, false}, {km::kVkLwin, false}, {km::kVkLcontrol, true}});
    Up(engine, km::kVkLcontrol);
    REQUIRE(engine.InjectedCount() == 0);
}

TEST_CASE("uu_office: second trigger key during active combo passes through") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLcontrol);
    Down(engine, km::kVkC);
    // V pressed while Ctrl+C combo is live: passes through raw; the OS holds
    // Win from the combo, so Moonlight receives Cmd+V.
    const auto second = Down(engine, km::kVkV);
    REQUIRE_FALSE(second.swallow);
    REQUIRE(second.eventCount == 0);
}

TEST_CASE("uu_office: LCtrl+Tab and RCtrl+C stay native") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    SECTION("LCtrl+Tab is preserved as Control+Tab") {
        Down(engine, km::kVkLcontrol);
        const auto tab = Down(engine, km::kVkTab);
        REQUIRE_FALSE(tab.swallow);   // not in single map, no rule matches
        REQUIRE(tab.eventCount == 0);
        const auto tabUp = Up(engine, km::kVkTab);
        REQUIRE_FALSE(tabUp.swallow);
        REQUIRE(BatchOf(Up(engine, km::kVkLcontrol)) == Batch{{km::kVkLcontrol, false}});
    }

    SECTION("RCtrl+C is preserved as native Control+C") {
        const auto rc = Down(engine, km::kVkRcontrol);
        REQUIRE_FALSE(rc.swallow);
        const auto c = Down(engine, km::kVkC);
        REQUIRE_FALSE(c.swallow);
        REQUIRE(c.eventCount == 0);
    }
}

// ---------------------------------------------------------------------------
// uu_office — LAlt+Tab latch (Mac app switcher)
// ---------------------------------------------------------------------------

TEST_CASE("uu_office: LAlt+Tab latches LWin and supports repeated taps") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    REQUIRE(BatchOf(Down(engine, km::kVkLmenu)) == Batch{{km::kVkLmenu, true}});

    // First Tab: lift Alt, latch Win, press Tab.
    const auto t1 = Down(engine, km::kVkTab);
    REQUIRE(t1.swallow);
    REQUIRE(BatchOf(t1) ==
            Batch{{km::kVkLmenu, false}, {km::kVkLwin, true}, {km::kVkTab, true}});
    REQUIRE(engine.IsInjected(km::kVkLwin));
    REQUIRE_FALSE(engine.IsInjected(km::kVkLmenu));

    const auto t1Up = Up(engine, km::kVkTab);
    REQUIRE(t1Up.swallow);
    REQUIRE(BatchOf(t1Up) == Batch{{km::kVkTab, false}});
    REQUIRE(engine.IsInjected(km::kVkLwin));  // latch keeps Win held

    // Second Tab tap cycles further.
    REQUIRE(BatchOf(Down(engine, km::kVkTab)) == Batch{{km::kVkTab, true}});
    REQUIRE(BatchOf(Up(engine, km::kVkTab)) == Batch{{km::kVkTab, false}});

    // Releasing LAlt ends the latch: Win up, no Alt restore.
    const auto altUp = Up(engine, km::kVkLmenu);
    REQUIRE(altUp.swallow);
    REQUIRE(BatchOf(altUp) == Batch{{km::kVkLwin, false}});
    REQUIRE(engine.InjectedCount() == 0);
    REQUIRE_FALSE(engine.HasActiveLatch());
}

TEST_CASE("uu_office: holding Tab across LAlt release releases Tab cleanly") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLmenu);
    Down(engine, km::kVkTab);
    REQUIRE(engine.IsInjected(km::kVkTab));

    // Alt released while Tab is still physically held.
    const auto altUp = Up(engine, km::kVkLmenu);
    REQUIRE(BatchOf(altUp) ==
            Batch{{km::kVkTab, false}, {km::kVkLwin, false}});
    // The stray Tab key-up is swallowed.
    const auto lateTab = Up(engine, km::kVkTab);
    REQUIRE(lateTab.swallow);
    REQUIRE(lateTab.eventCount == 0);
    REQUIRE(engine.InjectedCount() == 0);
}

TEST_CASE("uu_office: LAlt+Tab without system-key interception passes through") {
    auto config = km::BuildDefaultConfig();
    for (auto& p : config.profiles) {
        if (p.id == "uu_office") {
            p.interceptSystemKeys = false;
        }
    }
    km::KeymapEngine engine(config);
    engine.SetFocus(true);

    Down(engine, km::kVkLmenu);
    const auto tab = Down(engine, km::kVkTab);
    REQUIRE_FALSE(tab.swallow);
    REQUIRE(tab.eventCount == 0);
    Up(engine, km::kVkTab);
    REQUIRE(BatchOf(Up(engine, km::kVkLmenu)) == Batch{{km::kVkLmenu, false}});
}

// ---------------------------------------------------------------------------
// mac_physical — LAlt <-> LWin physical alignment
// ---------------------------------------------------------------------------

TEST_CASE("mac_physical: LAlt acts as Command with single-tap mask") {
    auto config = km::BuildDefaultConfig();
    config.activeProfile = "mac_physical";
    km::KeymapEngine engine(config);
    engine.SetFocus(true);

    const auto d = Down(engine, km::kVkLmenu);
    REQUIRE(d.swallow);
    REQUIRE(BatchOf(d) == Batch{{km::kVkLwin, true}});   // LAlt -> Command

    const auto u = Up(engine, km::kVkLmenu);
    REQUIRE(BatchOf(u) == Batch{{km::kMenuMaskVk, false}, {km::kVkLwin, false}});
}

TEST_CASE("mac_physical: LWin becomes Option, LCtrl combos untouched") {
    auto config = km::BuildDefaultConfig();
    config.activeProfile = "mac_physical";
    km::KeymapEngine engine(config);
    engine.SetFocus(true);

    REQUIRE(BatchOf(Down(engine, km::kVkLwin)) == Batch{{km::kVkLmenu, true}});
    REQUIRE(BatchOf(Up(engine, km::kVkLwin)) == Batch{{km::kVkLmenu, false}});

    // LCtrl is not in the single map and no combos exist -> full passthrough.
    REQUIRE_FALSE(Down(engine, km::kVkLcontrol).swallow);
    const auto c = Down(engine, km::kVkC);
    REQUIRE_FALSE(c.swallow);
    REQUIRE(c.eventCount == 0);
    REQUIRE_FALSE(Up(engine, km::kVkC).swallow);
    REQUIRE_FALSE(Up(engine, km::kVkLcontrol).swallow);
}

// ---------------------------------------------------------------------------
// Hotkeys: RCtrl+RShift+M cycle & RCtrl+RShift+P pause
// ---------------------------------------------------------------------------

TEST_CASE("RCtrl+RShift+M cycles uu_office -> mac_physical -> bypass") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    // Full chord: RCtrl + RShift physically held, then M.
    REQUIRE_FALSE(Down(engine, km::kVkRcontrol).swallow);
    REQUIRE_FALSE(Down(engine, km::kVkRshift).swallow);
    const auto hotkey = Down(engine, km::kVkM);
    REQUIRE(hotkey.swallow);
    REQUIRE(hotkey.event == km::EngineEventId::kModeSwitchHotkey);
    REQUIRE(hotkey.eventCount == 0);

    std::array<km::InjectedKeyEvent, 256> buf{};
    REQUIRE(engine.ApplyModeSwitchHotkey(buf) == 0);
    REQUIRE(engine.ActiveProfileId() == "mac_physical");

    // mac_physical: LAlt behaves as Command now.
    REQUIRE(BatchOf(Down(engine, km::kVkLmenu)) == Batch{{km::kVkLwin, true}});
    Up(engine, km::kVkLmenu);

    // The hotkey's own key-up is swallowed.
    const auto up = Up(engine, km::kVkM);
    REQUIRE(up.swallow);
    REQUIRE(up.eventCount == 0);

    // Cycle again -> bypass.
    Down(engine, km::kVkM);
    engine.ApplyModeSwitchHotkey(buf);
    REQUIRE(engine.ActiveProfileId() == "bypass");
    // Hotkeys keep working inside bypass (so you can always cycle back).
    const auto inBypass = Down(engine, km::kVkM);
    REQUIRE(inBypass.swallow);
    REQUIRE(inBypass.event == km::EngineEventId::kModeSwitchHotkey);
    engine.ApplyModeSwitchHotkey(buf);
    REQUIRE(engine.ActiveProfileId() == "uu_office");
}

TEST_CASE("hotkeys require the full modifier chord") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    // Only RCtrl (no RShift): plain M must pass through.
    Down(engine, km::kVkRcontrol);
    const auto plainM = Down(engine, km::kVkM);
    REQUIRE_FALSE(plainM.swallow);
    REQUIRE(plainM.event == km::EngineEventId::kNone);
    Up(engine, km::kVkM);
    Up(engine, km::kVkRcontrol);
}

TEST_CASE("RCtrl+RShift+P pauses and resumes; hotkeys stay alive while paused") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    Down(engine, km::kVkRcontrol);
    Down(engine, km::kVkRshift);
    const auto pause = Down(engine, km::kVkP);
    REQUIRE(pause.swallow);
    REQUIRE(pause.event == km::EngineEventId::kPauseHotkey);

    std::array<km::InjectedKeyEvent, 256> buf{};
    engine.ApplyPauseToggle(buf);
    REQUIRE(engine.IsPaused());

    // While paused, everything except hotkeys passes through untouched.
    const auto lwin = Down(engine, km::kVkLwin);
    REQUIRE_FALSE(lwin.swallow);
    REQUIRE(lwin.eventCount == 0);
    const auto combo = Down(engine, km::kVkC);
    REQUIRE_FALSE(combo.swallow);

    // Pause hotkey still works while paused (resume path).
    const auto resume = Down(engine, km::kVkP);
    REQUIRE(resume.swallow);
    REQUIRE(resume.event == km::EngineEventId::kPauseHotkey);
    engine.ApplyPauseToggle(buf);
    REQUIRE_FALSE(engine.IsPaused());

    // Engine restored: LWin is intercepted again.
    REQUIRE(BatchOf(Down(engine, km::kVkLwin)) == Batch{{km::kVkLwin, true}});
}

TEST_CASE("mode switch releases injected keys first (no stuck keys)") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLwin);
    Down(engine, km::kVkLcontrol);
    Down(engine, km::kVkC);  // combo: Win+C injected
    REQUIRE(engine.InjectedCount() == 2);  // Win + C (Ctrl was lifted)

    Down(engine, km::kVkRcontrol);
    Down(engine, km::kVkRshift);
    const auto hotkey = Down(engine, km::kVkM);
    REQUIRE(hotkey.event == km::EngineEventId::kModeSwitchHotkey);

    const auto released = Drain(&km::KeymapEngine::ApplyModeSwitchHotkey, engine);
    // Win+C released; the mask precedes the LWin key-up; C (normal key) first.
    REQUIRE(released.size() == 3);
    REQUIRE(released[0] == km::InjectedKeyEvent{km::kVkC, false});
    REQUIRE(released[1] == km::InjectedKeyEvent{km::kMenuMaskVk, false});
    REQUIRE(released[2] == km::InjectedKeyEvent{km::kVkLwin, false});
    REQUIRE(engine.InjectedCount() == 0);
    REQUIRE(engine.ActiveProfileId() == "mac_physical");
}

TEST_CASE("pause toggle releases injected keys first") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLwin);
    REQUIRE(engine.InjectedCount() == 1);

    Down(engine, km::kVkRcontrol);
    Down(engine, km::kVkRshift);
    Down(engine, km::kVkP);
    const auto released = Drain(&km::KeymapEngine::ApplyPauseToggle, engine);
    REQUIRE(released.size() == 2);
    REQUIRE(released[0].vk == km::kMenuMaskVk);
    REQUIRE(released[1] == km::InjectedKeyEvent{km::kVkLwin, false});
    REQUIRE(engine.InjectedCount() == 0);
    REQUIRE(engine.IsPaused());
}

// ---------------------------------------------------------------------------
// Focus loss: batch release of every injected key (DoD #4, plan §2.4)
// ---------------------------------------------------------------------------

TEST_CASE("focus loss batch-releases all injected keys with zero residue") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);

    // Build up a messy state: LWin held, LAlt held, Ctrl+C combo live.
    Down(engine, km::kVkLwin);
    Down(engine, km::kVkLmenu);
    Down(engine, km::kVkLcontrol);
    Down(engine, km::kVkC);
    // Injected: LWin, LMenu, C (Ctrl lifted at combo start).
    REQUIRE(engine.InjectedCount() == 3);

    engine.SetFocus(false);
    const auto released = Drain(&km::KeymapEngine::OnFocusLost, engine);

    REQUIRE(released.size() == 4);  // C + mask + LWin + LMenu
    // Normal key first.
    REQUIRE(released[0] == km::InjectedKeyEvent{km::kVkC, false});
    // Mask key-up right before LWin.
    REQUIRE(released[1] == km::InjectedKeyEvent{km::kMenuMaskVk, false});
    REQUIRE(released[2] == km::InjectedKeyEvent{km::kVkLwin, false});
    REQUIRE(released[3] == km::InjectedKeyEvent{km::kVkLmenu, false});

    // Zero residue across the whole 256-key table.
    REQUIRE(engine.InjectedCount() == 0);
    REQUIRE_FALSE(engine.HasActiveCombo());

    // All physical state cleared too: subsequent events cannot corrupt state.
    const auto after = Up(engine, km::kVkLcontrol);
    REQUIRE_FALSE(after.swallow);  // unfocused: pass-through
}

TEST_CASE("focus regain starts from a clean slate and works again") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLwin);
    std::array<km::InjectedKeyEvent, 256> buf{};
    engine.SetFocus(false);
    REQUIRE(engine.OnFocusLost(buf) == 2);  // mask + LWin up

    engine.SetFocus(true);
    REQUIRE(BatchOf(Down(engine, km::kVkLwin)) == Batch{{km::kVkLwin, true}});
    REQUIRE(BatchOf(Up(engine, km::kVkLwin)) ==
            Batch{{km::kMenuMaskVk, false}, {km::kVkLwin, false}});
}

TEST_CASE("focus loss during an Alt+Tab latch releases Tab and Win") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLmenu);
    Down(engine, km::kVkTab);
    REQUIRE(engine.IsInjected(km::kVkLwin));
    REQUIRE(engine.IsInjected(km::kVkTab));

    engine.SetFocus(false);
    const auto released = Drain(&km::KeymapEngine::OnFocusLost, engine);
    REQUIRE(released.size() == 3);  // Tab, mask, LWin
    REQUIRE(released[0] == km::InjectedKeyEvent{km::kVkTab, false});
    REQUIRE(released[1] == km::InjectedKeyEvent{km::kMenuMaskVk, false});
    REQUIRE(released[2] == km::InjectedKeyEvent{km::kVkLwin, false});
    REQUIRE_FALSE(engine.HasActiveLatch());
    REQUIRE(engine.InjectedCount() == 0);
}

TEST_CASE("focus loss while only a combo is live releases outKey and Win") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLcontrol);
    Down(engine, km::kVkC);
    engine.SetFocus(false);
    const auto released = Drain(&km::KeymapEngine::OnFocusLost, engine);
    REQUIRE(released.size() == 3);  // C, mask, LWin
    REQUIRE(released[0] == km::InjectedKeyEvent{km::kVkC, false});
    REQUIRE(engine.InjectedCount() == 0);
}

// ---------------------------------------------------------------------------
// Config hot reload
// ---------------------------------------------------------------------------

TEST_CASE("ApplyConfig hot-swaps profiles and releases injected keys") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLwin);
    REQUIRE(engine.InjectedCount() == 1);

    auto config = km::BuildDefaultConfig();
    config.activeProfile = "bypass";
    const auto released = [&]() {
        std::array<km::InjectedKeyEvent, 256> buf{};
        const auto n = engine.ApplyConfig(config, buf);
        return Batch(buf.begin(), buf.begin() + n);
    }();
    REQUIRE(released.size() == 2);  // mask + LWin
    REQUIRE(engine.ActiveProfileId() == "bypass");

    // New mode behavior applies immediately.
    REQUIRE_FALSE(Down(engine, km::kVkLwin).swallow);
}

// ---------------------------------------------------------------------------
// Shutdown
// ---------------------------------------------------------------------------

TEST_CASE("PrepareShutdown releases everything and clears physical state") {
    km::KeymapEngine engine(km::BuildDefaultConfig());
    engine.SetFocus(true);
    Down(engine, km::kVkLwin);
    Down(engine, km::kVkLcontrol);
    const auto released = Drain(&km::KeymapEngine::PrepareShutdown, engine);
    REQUIRE(released.size() == 3);  // Ctrl? no: injected are LWin+Lctrl
    // LCtrl was pressed via single map => injected. LWin too. Both modifiers.
    REQUIRE(ContainsKey(released, km::kMenuMaskVk));
    REQUIRE(Contains(released, km::kVkLwin, false));
    REQUIRE(Contains(released, km::kVkLcontrol, false));
    REQUIRE(engine.InjectedCount() == 0);
}
