// VirtualKeys.hpp — platform-independent virtual-key vocabulary for SunDeck.
//
// Part of the pure C++20 static library `sundeck_keymap_core` (no <windows.h>).
// Values mirror the Win32 virtual-key codes so the keymap state machine can be
// unit-tested on any platform while remaining wire-compatible with Windows.
//
// Compliance note: constants are re-declared from public Win32 API documentation
// (Microsoft Docs / WinUser.h), which is standard OS interface usage — no
// Sunshine/Moonlight code is involved.

#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string_view>

namespace sundeck::keymap {

// Magic value stamped into every SendInput-injected event (ASCII "SUND").
// The WH_KEYBOARD_LL entry checks this first and lets tagged events pass
// through unconditionally, preventing infinite re-injection loops.
inline constexpr std::uintptr_t kSunDeckExtraInfo = 0x53554E44;

// Unassigned virtual key used as the "menu mask" (same mechanism as
// PowerToys / AutoHotkey #MenuMaskKey). Injecting a bare key-up of this key
// right before VK_LWIN key-up prevents the Windows Start menu from opening
// when LWin was tapped without any other key in between.
inline constexpr std::uint16_t kMenuMaskVk = 0xE8;

// ---- Virtual key codes (Win32-compatible) --------------------------------

enum Vk : std::uint16_t {
    kVkNone = 0x00,
    kVkCancel = 0x03,      // Ctrl+Break (extended)
    kVkBack = 0x08,        // BACKSPACE
    kVkTab = 0x09,
    kVkReturn = 0x0D,
    kVkShift = 0x10,       // generic (either)
    kVkControl = 0x11,     // generic (either)
    kVkMenu = 0x12,        // generic ALT (either)
    kVkCapital = 0x14,
    kVkEscape = 0x1B,
    kVkSnapshot = 0x2C,    // PrintScreen (extended)
    kVkSpace = 0x20,
    kVkPrior = 0x21,       // Page Up
    kVkNext = 0x22,        // Page Down
    kVkEnd = 0x23,
    kVkHome = 0x24,
    kVkLeft = 0x25,
    kVkUp = 0x26,
    kVkRight = 0x27,
    kVkDown = 0x28,
    kVkInsert = 0x2D,
    kVkDelete = 0x2E,
    kVk0 = 0x30, kVk1 = 0x31, kVk2 = 0x32, kVk3 = 0x33, kVk4 = 0x34,
    kVk5 = 0x35, kVk6 = 0x36, kVk7 = 0x37, kVk8 = 0x38, kVk9 = 0x39,
    kVkA = 0x41, kVkB = 0x42, kVkC = 0x43, kVkD = 0x44, kVkE = 0x45,
    kVkF = 0x46, kVkG = 0x47, kVkH = 0x48, kVkI = 0x49, kVkJ = 0x4A,
    kVkK = 0x4B, kVkL = 0x4C, kVkM = 0x4D, kVkN = 0x4E, kVkO = 0x4F,
    kVkP = 0x50, kVkQ = 0x51, kVkR = 0x52, kVkS = 0x53, kVkT = 0x54,
    kVkU = 0x55, kVkV = 0x56, kVkW = 0x57, kVkX = 0x58, kVkY = 0x59,
    kVkZ = 0x5A,
    kVkLwin = 0x5B,
    kVkRwin = 0x5C,
    kVkApps = 0x5D,
    kVkSleep = 0x5F,
    kVkNumpad0 = 0x60, kVkNumpad1 = 0x61, kVkNumpad2 = 0x62, kVkNumpad3 = 0x63,
    kVkNumpad4 = 0x64, kVkNumpad5 = 0x65, kVkNumpad6 = 0x66, kVkNumpad7 = 0x67,
    kVkNumpad8 = 0x68, kVkNumpad9 = 0x69,
    kVkMultiply = 0x6A,
    kVkAdd = 0x6B,
    kVkSeparator = 0x6C,
    kVkSubtract = 0x6D,
    kVkDecimal = 0x6E,
    kVkDivide = 0x6F,
    kVkF1 = 0x70, kVkF2 = 0x71, kVkF3 = 0x72, kVkF4 = 0x73, kVkF5 = 0x74,
    kVkF6 = 0x75, kVkF7 = 0x76, kVkF8 = 0x77, kVkF9 = 0x78, kVkF10 = 0x79,
    kVkF11 = 0x7A, kVkF12 = 0x7B, kVkF13 = 0x7C, kVkF14 = 0x7D, kVkF15 = 0x7E,
    kVkF16 = 0x7F, kVkF17 = 0x80, kVkF18 = 0x81, kVkF19 = 0x82, kVkF20 = 0x83,
    kVkF21 = 0x84, kVkF22 = 0x85, kVkF23 = 0x86, kVkF24 = 0x87,
    kVkNumlock = 0x90,
    kVkScroll = 0x91,
    kVkLshift = 0xA0,
    kVkRshift = 0xA1,
    kVkLcontrol = 0xA2,
    kVkRcontrol = 0xA3,
    kVkLmenu = 0xA4,       // Left ALT
    kVkRmenu = 0xA5,       // Right ALT
};

// ---- Classification helpers ----------------------------------------------

// Modifier keys (used by the focus-loss release ordering: normal keys first,
// modifiers last, and by hotkey matching).
constexpr bool IsModifierKey(std::uint16_t vk) {
    switch (vk) {
        case kVkShift: case kVkControl: case kVkMenu:
        case kVkLshift: case kVkRshift:
        case kVkLcontrol: case kVkRcontrol:
        case kVkLmenu: case kVkRmenu:
        case kVkLwin: case kVkRwin: case kVkApps:
            return true;
        default:
            return false;
    }
}

// Keys whose scan codes carry the E0 prefix on real keyboards; injected events
// for these MUST use KEYEVENTF_EXTENDEDKEY or remote input stacks (Moonlight /
// SDL2) misclassify them — e.g. RAlt/RWin dropped, LWin/RWin mixed up, arrows
// and Delete ignored.
constexpr bool IsExtendedKey(std::uint16_t vk) {
    switch (vk) {
        case kVkRmenu: case kVkRcontrol:
        case kVkLwin: case kVkRwin: case kVkApps:
        case kVkInsert: case kVkDelete:
        case kVkHome: case kVkEnd: case kVkPrior: case kVkNext:
        case kVkLeft: case kVkUp: case kVkRight: case kVkDown:
        case kVkDivide: case kVkNumlock: case kVkCancel: case kVkSnapshot:
            return true;
        default:
            return false;
    }
}

// ---- VirtualKeyToken <-> code mapping (per keymap.schema.json) ------------
//
// Token grammar: ^([A-Z0-9]|Tab|Space|Return|Escape|Backspace|VK_[A-Z0-9_]+)$

struct VkNameEntry {
    std::uint16_t vk;
    std::string_view token;  // "VK_..." form (named entries below also accepted)
};

// Parses a schema-compatible token into a virtual key code.
// Accepts "VK_*" names, single letters/digits and friendly names
// (Tab/Space/Return/Escape/Backspace). Returns nullopt for unknown tokens.
std::optional<std::uint16_t> ParseVkToken(std::string_view token);

// Emits the canonical token for a vk (inverse of ParseVkToken).
// Returns nullopt when the vk has no canonical name (should not happen for any
// vk produced by ParseVkToken, keeping JSON round-trips closed).
std::optional<std::string_view> VkTokenFor(std::uint16_t vk);

}  // namespace sundeck::keymap
