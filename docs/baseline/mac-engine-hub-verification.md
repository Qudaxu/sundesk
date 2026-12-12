# Mac Engine Hub verification

## Local checks

Test environment on 2026-12-13 was macOS 27.2.1 (26B131), arm64, with Apple Swift 6.4.2. The implementation follows the native split layout of the approved SunDeck V2 prototype at commit `657d87b047101cbe6a6082adc1d9c98b26592ceb`. Tests used temporary logs and isolated server storage. The running Sunshine configuration and display topology were left alone.

```sh
SUNDECK_LOG_DIR="$(mktemp -d)" swift test --package-path apps/mac-companion
SUNDECK_LOG_DIR="$(mktemp -d)" swift test --package-path apps/mac-cli
```

- Mac companion build and 121 tests passed. The CoreGraphics event-handler regression supplies synthetic test events for local, tagged and Sunshine sources. Only the qualifying Sunshine chord emits hotkey feedback. This exercises the event-handler entry point without starting an event tap or posting keys.
- TLS/WSS regressions cover standby, ambiguous viewer, a confirmed viewer alongside a same-name controller, and local reclaim. The hub sees the authenticated viewing and clipboard identities only while the corresponding authorities exist. Reclaim clears those identities immediately and preserves pairing. The confirmed path uses injected evidence.
- CLI build and three tests passed. They exercise the existing environment parser and Unix socket client. The live display start/stop limitation in the baseline still applies. [Display and stream baseline](stream-matrix.md)

## Hardware checks still required

| Scenario | Evidence to capture |
|---|---|
| Windows controller, iPad and MacBook setup | Approve each code using the matching path. Resume after quitting setup and after an unsuccessful picture check. On the device, verify a readable, responsive picture. Use a hotspot to verify off-network reachability separately. For MacBook, check Apple Screen Sharing on the LAN and Moonlight on a private network. |
| iPad input | Record Moonlight and iPadOS versions. Test Trackpad and Touchscreen modes, software keyboard, disconnect gesture, and a connected external keyboard. In-app guidance follows upstream documentation. A live pairing and input run remains pending. [Moonlight input guide](https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide#keyboardmousegamepad-input-options) · [Apple Screen Sharing guide](https://support.apple.com/guide/mac-help/mh14066/mac) |
| Remote hotkey HUD | Check Ctrl+Alt+K and Ctrl+Alt+P in Moonlight on the SunDeck-managed virtual display alongside another monitor. Record the target display, 1.5-second dismissal, frontmost app before and after, click-through behavior and whether the client saw the overlay. Local keys and synthetic events should produce no overlay. A publication capture of the HUD is pending. |
| Hub and menu | At a 680×500-point content size, check all four tabs and the four-action menu in light and dark mode with long English and Chinese device names. Check full keyboard access, visible focus, VoiceOver labels and ordinary-text contrast. |
| Permissions and recovery | Confirm permission repair from the corresponding engine, manual picture check after reclaim, same-name device removal by ID, expired-trial activation entry, and collapsed diagnostics. Test the restore warning and display reset on an isolated machine with local access. |
| Release links and shared files | Product site links serve as purchase and feedback entry points. Confirm checkout and feedback routing with release infrastructure. Shared folder controls and identity-aware file activity depend on the file gateway work. |

Automatic last-stream locking remains unavailable until reliable last-stream and normal-end evidence is verified. The Mac can report observed companion and data status even when it cannot confirm the live picture. The HUD targets an active SunDeck-managed virtual display.
