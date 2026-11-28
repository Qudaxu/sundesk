// KeyInjector.cpp — hybrid delivery: posted modifiers + tagged SendInput keys.

#include "hook/KeyInjector.hpp"

#include <windows.h>

#include "hook/FocusMonitor.hpp"
#include "logging/AsyncLogger.hpp"

namespace sundeck::win {

namespace {

// WM_KEYDOWN/WM_KEYUP lParam layout:
//   bits  0-15  repeat count (1)
//   bits 16-23  scan code
//   bit  24     extended-key flag
//   bit  30     previous key state (1 for key-up)
//   bit  31     transition state (1 for key-up)
LPARAM BuildLParam(std::uint16_t vk, bool down) {
    const DWORD scan = ::MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
    LPARAM lp = 1;  // repeat count
    lp |= static_cast<LPARAM>(scan) << 16;
    if (sundeck::keymap::IsExtendedKey(vk)) {
        lp |= static_cast<LPARAM>(1) << 24;
    }
    if (!down) {
        lp |= static_cast<LPARAM>(1) << 30;  // previous state: down
        lp |= static_cast<LPARAM>(1) << 31;  // transition: up
    }
    return lp;
}

bool PostOne(HWND target, const sundeck::keymap::InjectedKeyEvent& ev) {
    const LPARAM lp = BuildLParam(ev.vk, ev.down);
    const UINT msg = ev.down ? WM_KEYDOWN : WM_KEYUP;
    return ::PostMessageW(target, msg, ev.vk, lp) != FALSE;
}

// Tagged SendInput for regular keys ONLY. The system's logical modifier
// state never contains our Win/Ctrl (mods are posted), so the shell cannot
// chord these into hotkeys — they land as plain keystrokes in the focused
// window.
UINT SendPlain(std::span<const sundeck::keymap::InjectedKeyEvent> events) {
    INPUT inputs[64];
    UINT n = 0;
    for (const auto& ev : events) {
        // Modifiers go through PostOne (posting them here as well would leak
        // them back into the system input path and re-arm shell hotkeys).
        if (ev.vk == sundeck::keymap::kMenuMaskVk ||
            sundeck::keymap::IsModifierKey(ev.vk)) {
            continue;
        }
        if (n >= 64) {
            break;
        }
        auto& in = inputs[n];
        in.type = INPUT_KEYBOARD;
        in.ki.wVk = ev.vk;
        in.ki.wScan =
            static_cast<WORD>(::MapVirtualKeyW(ev.vk, MAPVK_VK_TO_VSC));
        in.ki.dwFlags = ev.down ? 0 : KEYEVENTF_KEYUP;
        if (sundeck::keymap::IsExtendedKey(ev.vk)) {
            in.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
        }
        in.ki.time = 0;
        in.ki.dwExtraInfo =
            static_cast<ULONG_PTR>(sundeck::keymap::kSunDeckExtraInfo);
        ++n;
    }
    return n != 0 ? ::SendInput(n, inputs, sizeof(INPUT)) : 0;
}

}  // namespace

std::size_t DeliverKeyBatch(
    std::span<const sundeck::keymap::InjectedKeyEvent> events) {
    if (events.empty()) {
        return 0;
    }
    // Both channels target Moonlight; bail out entirely when focus changed.
    const HWND target = ::GetForegroundWindow();
    if (target == nullptr || !IsMoonlightWindow(target)) {
        return 0;
    }

    std::size_t posted = 0;
    for (const auto& ev : events) {
        if (ev.vk == sundeck::keymap::kMenuMaskVk) {
            continue;  // mask is meaningless: the shell never sees our mods
        }
        if (sundeck::keymap::IsModifierKey(ev.vk) && PostOne(target, ev)) {
            ++posted;
        }
    }
    const UINT sent = SendPlain(events);

    sundeck::log::Log()->info("delivered batch: {} posted + {} sent",
                              posted, sent);
    return posted + sent;
}

}  // namespace sundeck::win
