# Windows dashboard, first connection and control dock (#21)

The sole design reference is SunDeck V2 at `657d87b047101cbe6a6082adc1d9c98b26592ceb`. The first-connection steps and right-side dock use A. The dashboard uses the task-first B layout.

## Local verification

Run these commands from the Windows frontend directory. The Node tests check bilingual first-connection recovery, target labels, the seven dock actions in order, the shared WebView commands, and preservation of the picture action when companion data reconnects and entitlement becomes unknown.

```sh
npm ci
npm run build
node --test tests/*.mjs
```

The build and all 12 Node tests passed on macOS 27.2.1 (26B131) with Node v20.20.2. The portable CMake/Catch2 run also passed all 64 tests on this host. The C++ service passed a syntax-only check against the local Win32 stub and package headers. Native Win32 and WebView2 execution requires a Windows test machine.

## Windows acceptance to run on hardware

- Install the controller first. Rescan with the Mac absent, paste the companion link and defer pairing. After pairing the companion, verify the Moonlight picture separately. Repeat from a phone hotspot to validate access away from home.
- Pair two Macs, including two with the same display name. Verify that choosing another Mac clears the previous entitlement, route and companion round-trip time. Reconnect companion data while the picture remains open, then verify expiry without a visible picture. Check the local Mac reclaim scenario and manual Moonlight exit instructions.
- During an owned stream, traverse all seven dock items by keyboard, change scaling and keymap, and confirm that quality waits for the next connection. Verify that the tray and dock share the local clipboard switch. Check the dashboard return, manual picture return and manual end independently.
- Repeat in Simplified Chinese and English, light and dark, and at 125%, 150% and 200% scaling. Include multiple monitors, a short work area, and keyboard focus from a full-screen Moonlight picture.
- The shared transfer entry stays disabled until the file window cutover. Verify the shared folder name, task count and routing from each entry during that cutover.

SunDeck displays manual Moonlight return and end instructions because the current evidence does not establish a reliable match between the host session identity and a Windows window.
