# SunDeck Agent Guidelines

SunDeck is a closed-source commercial companion suite for official Sunshine (macOS host) and Moonlight (Windows/iOS/HarmonyOS clients).

## Context Pointers

- `docs/SunDeck_PRD.md` — Read before planning or implementing any Milestone (product goals, HiDPI algorithm, keymap modes, Milestone DoD).
- `docs/PROTOCOL.md` — Read before modifying Unix Socket IPC, TLS 6-digit PIN pairing, WebSocket clipboard sync, HTTP file upload, or error codes.
- `packages/protocol-schemas/` — Authoritative JSON Schema (Draft 2020-12) definitions; validate all cross-platform wire payloads and keymap/license files against these schemas.

## Open-Source Compliance & Legal Red Lines (Mandatory)

Sunshine and Moonlight are **GPL-3.0**. Keep SunDeck 100% commercially clean by enforcing these boundaries on every change:

1. **Strict GPL-3.0 Source Isolation**: Keep all Sunshine and Moonlight source code, headers, static libraries, and dynamic libraries completely out of this repository. Never download, copy, vendor, link, or compile them.
2. **Official Upstream Distribution Only**: Never bundle or redistribute modified Sunshine or Moonlight binaries in SunDeck installers. Guide users to download official upstream releases directly.
3. **Process-Boundary Integration Only**: Restrict all interaction with Sunshine/Moonlight to loosely coupled OS interfaces:
   - Read/write official public config files (`~/.config/sunshine/sunshine.conf`, `apps.json`).
   - Call official Sunshine Web/REST management interfaces or register official `Prep Commands`.
   - Inspect `Moonlight.exe` process state and foreground window focus via standard OS window/process APIs.
4. **Third-Party License Whitelist**: Every dependency added to this repository MUST use a permissive license from this exact whitelist:
   - `MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `Zlib`, `BSL-1.0` (Boost)
   - Reject any `GPL`, `AGPL`, or static-linked `LGPL` library.
5. **Windows Native Stack Mandate**: Build `apps/win-companion` exclusively with **C++20 + CMake + vcpkg + MSVC + native Win32 API + Edge WebView2** (frontend UI: React + TypeScript + Tailwind CSS v4). Never introduce GPL/LGPL open-source Qt or Go/Wails.
6. **macOS Distribution Path**: Because `apps/mac-companion` uses CoreGraphics private API (`CGVirtualDisplay`), package for website **DMG distribution with Apple Developer ID signing and Notarization** — never target the Mac App Store.

## Execution Iron Laws

1. **License Audit First**: Verify upstream license compatibility against the whitelist above before adding or updating any entry in `vcpkg.json`, `Package.swift`, or `package.json`.
2. **Atomic Backup & Replace for Sunshine Configs**: Before modifying any Sunshine config on macOS, create an atomic backup (`sunshine.conf.bak`), write the new content to a temporary file in the same directory, and commit via atomic `rename(2)` so partial writes never break remote access.
3. **Structured, Redacted File Logging**: Emit structured logs to `~/Library/Logs/SunDeck/` (macOS) and `%LOCALAPPDATA%\SunDeck\logs\` (Windows). Redact Bearer Tokens, pairing PINs, License Keys, and sensitive clipboard text before logging. On Windows, dispatch logs asynchronously — never perform disk/file I/O inside the `WH_KEYBOARD_LL` hook callback (300ms OS timeout risk).
4. **Milestone-Gated Single-Step Verification**: Deliver strictly one Milestone at a time (`M1 → M2 → M3 → M4`); keep cross-milestone code out of earlier commits. Every Milestone must ship with local automated verification:
   - macOS: CLI end-to-end simulation via `sundeck-cli` with `SUNSHINE_CLIENT_*` environment variables when Sunshine is unavailable.
   - Windows: Catch2 v3 unit tests covering the keymap state machine, protocol payloads, and offline license verification.

## Critical Platform Invariants

- **macOS `CGVirtualDisplay` Ownership**: `CGVirtualDisplay` instances terminate immediately when their owning process exits. `apps/mac-companion` MUST own the display handle; `apps/mac-cli` only sends an IPC request over Unix Domain Socket and exits immediately.
- **Windows Low-Level Hook Safety**:
  - Run `WH_KEYBOARD_LL` in a dedicated `std::thread` pumping a Win32 message loop (`GetMessageW` / `DispatchMessageW`); clean up with `PostThreadMessageW(..., WM_QUIT, ...)` + `UnhookWindowsHookEx`.
  - Stamp all synthetic `SendInput` events with `kSunDeckExtraInfo = 0x53554E44` and bypass events carrying that tag at hook entry to prevent infinite recursion.
  - On `Moonlight.exe` focus loss (`EVENT_SYSTEM_FOREGROUND` transition `true → false`), immediately release all tracked pressed virtual keys (`KEYEVENTF_KEYUP`) to prevent stuck modifiers.
