import CoreGraphics
import Foundation
import XCTest
@testable import SunDeckCore

final class MacKeymapEngineTests: XCTestCase {
    func testAll12OfficeCommandCombosAndNormalRelease() {
        let engine = MacKeymapEngine()
        let officeKeys: [UInt16] = [
            MacVirtualKey.c, MacVirtualKey.v, MacVirtualKey.x, MacVirtualKey.z,
            MacVirtualKey.a, MacVirtualKey.s, MacVirtualKey.f, MacVirtualKey.w,
            MacVirtualKey.t, MacVirtualKey.r, MacVirtualKey.n, MacVirtualKey.p
        ]

        // Press LCtrl
        let ctrlDown = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftControl,
            flags: [.leftControl]
        ))
        XCTAssertEqual(ctrlDown, .passThrough)

        for key in officeKeys {
            let downDecision = engine.process(MacKeyEvent(
                kind: .keyDown,
                keyCode: key,
                flags: [.leftControl],
                frontmostBundleID: "com.apple.Notes"
            ))
            XCTAssertEqual(downDecision, MacKeyDecision(action: .replace([
                SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: []),
                SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand]),
                SyntheticMacKeyEvent(kind: .keyDown, keyCode: key, flags: [.leftCommand])
            ])))

            let upDecision = engine.process(MacKeyEvent(
                kind: .keyUp,
                keyCode: key,
                flags: [.leftControl],
                frontmostBundleID: "com.apple.Notes"
            ))
            XCTAssertEqual(upDecision, MacKeyDecision(action: .replace([
                SyntheticMacKeyEvent(kind: .keyUp, keyCode: key, flags: [.leftCommand]),
                SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: []),
                SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl])
            ])))
        }
    }

    func testOfficeShiftCombosPreserveShift() {
        let engine = MacKeymapEngine()
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: [.leftControl, .leftShift]))

        let down = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.p,
            flags: [.leftControl, .leftShift],
            frontmostBundleID: "com.microsoft.VSCode"
        ))
        XCTAssertEqual(down, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftShift]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftShift, .leftCommand]),
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.p, flags: [.leftShift, .leftCommand])
        ])))

        let up = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.p,
            flags: [.leftControl, .leftShift],
            frontmostBundleID: "com.microsoft.VSCode"
        ))
        XCTAssertEqual(up, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.p, flags: [.leftShift, .leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftShift]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl, .leftShift])
        ])))
    }

    func testOfficeRedoLCtrlYMapsToCmdShiftZ() {
        let engine = MacKeymapEngine()
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))

        let down = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.y,
            flags: [.leftControl],
            frontmostBundleID: "com.apple.Notes"
        ))
        XCTAssertEqual(down, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: []),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: [.leftCommand, .leftShift]),
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.z, flags: [.leftCommand, .leftShift])
        ])))

        let up = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.y,
            flags: [.leftControl],
            frontmostBundleID: "com.apple.Notes"
        ))
        XCTAssertEqual(up, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.z, flags: [.leftCommand, .leftShift]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: []),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl])
        ])))
    }

    func testOutOfOrderReleaseLCtrlBeforeKeyDoesNotStick() {
        let engine = MacKeymapEngine()
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftControl]))

        // Release LCtrl BEFORE releasing C
        let ctrlUp = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftControl,
            flags: []
        ))
        XCTAssertEqual(ctrlUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.c, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [])
        ])))

        // Subsequent physical C keyUp is swallowed
        let cUp = engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.c, flags: []))
        XCTAssertEqual(cUp, .swallow)
    }

    func testAutoRepeatDoesNotResendModifiers() {
        let engine = MacKeymapEngine()
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.z, flags: [.leftControl]))

        let repeatDown = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.z,
            flags: [.leftControl],
            isAutoRepeat: true
        ))
        XCTAssertEqual(repeatDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.z, flags: [.leftCommand], isAutoRepeat: true)
        ])))
    }

    func testAltTabLatchAndDuplicateAltFlagsSwallowed() {
        let engine = MacKeymapEngine()

        // Press LAlt -> pass through until Tab is pressed
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption])),
            .passThrough
        )

        // First Tab -> lifts LAlt, latches LCmd, presses Tab
        let firstTab = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.tab,
            flags: [.leftOption]
        ))
        XCTAssertEqual(firstTab, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: []),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftCommand])
        ])))

        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.tab, flags: [.leftOption])),
            MacKeyDecision(action: .replace([
                SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.tab, flags: [.leftCommand])
            ]))
        )

        // Duplicate LAlt flagsChanged from Windows while LAlt is held must be swallowed
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption])),
            .swallow
        )

        // Second Tab keeps LCmd latched
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftOption])),
            MacKeyDecision(action: .replace([
                SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftCommand])
            ]))
        )

        // Releasing LAlt releases latched LCmd
        let altUp = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: []))
        XCTAssertEqual(altUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [])
        ])))
    }

    func testPreservedKeysHaveZeroConflict() {
        let engine = MacKeymapEngine()

        // RCtrl + C passes through untouched
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.rightControl, flags: [.rightControl]))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.rightControl])),
            .passThrough
        )
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.rightControl, flags: []))

        // LCtrl + Tab passes through (browser tab switch)
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftControl])),
            .passThrough
        )

        // LCtrl + Space passes through (input source switch)
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.space, flags: [.leftControl])),
            .passThrough
        )

        // LCtrl + Cmd + F (fullscreen) and LCtrl + Option + C do NOT trigger office rewrite
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.f, flags: [.leftControl, .leftCommand])),
            .passThrough
        )
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftControl, .leftOption])),
            .passThrough
        )

        // LCmd + Space, Delete, Backspace, IME number keys pass through
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.space, flags: [.leftCommand])),
            .passThrough
        )
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.backspace, flags: [])),
            .passThrough
        )
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.forwardDelete, flags: [])),
            .passThrough
        )
    }

    func testTerminalAutoBypassAndMidHoldFocusChange() {
        let engine = MacKeymapEngine()
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))

        // Inside Terminal, LCtrl+C passes through as native Ctrl+C (SIGINT)
        XCTAssertEqual(
            engine.process(MacKeyEvent(
                kind: .keyDown,
                keyCode: MacVirtualKey.c,
                flags: [.leftControl],
                frontmostBundleID: "com.apple.Terminal"
            )),
            .passThrough
        )

        // Inside Terminal, LAlt+Tab still switches apps
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: []))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption]))
        let altTab = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.tab,
            flags: [.leftOption],
            frontmostBundleID: "com.apple.Terminal"
        ))
        XCTAssertEqual(altTab.action, .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: []),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftCommand])
        ]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: []))

        // Starting combo in Notes and releasing while frontmost changed to Terminal still cleans up
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.c,
            flags: [.leftControl],
            frontmostBundleID: "com.apple.Notes"
        ))
        let releaseInTerminal = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.c,
            flags: [.leftControl],
            frontmostBundleID: "com.apple.Terminal"
        ))
        XCTAssertEqual(releaseInTerminal, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.c, flags: [.leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: []),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl])
        ])))
    }

    func testMacPhysicalModeSwapsLeftOptionAndLeftCommand() {
        let engine = MacKeymapEngine(config: MacKeymapConfig(activeMode: .macPhysical))

        let optDown = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftOption,
            flags: [.leftOption]
        ))
        XCTAssertEqual(optDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand])
        ])))

        let cDown = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.c,
            flags: [.leftOption]
        ))
        XCTAssertEqual(cDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftCommand])
        ])))

        let optUp = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftOption,
            flags: []
        ))
        XCTAssertEqual(optUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [])
        ])))

        // LCtrl+C is NOT rewritten in mac_physical mode
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftControl])),
            .passThrough
        )
    }

    func testMacPhysicalModeDoesNotDoubleSwapWhenWindowServerUpdatesEventFlags() {
        let engine = MacKeymapEngine(config: MacKeymapConfig(activeMode: .macPhysical))

        // 1. Press physical LAlt -> emits synthetic LCmd down
        let optDown = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftOption,
            flags: [.leftOption]
        ))
        XCTAssertEqual(optDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftCommand])
        ])))

        // 2. macOS WindowServer already reflects synthetic LCmd in keyDown/keyUp event.flags!
        //    Engine must NOT double-swap LCmd back into LOption.
        let cDown = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.c,
            flags: [.leftCommand, .leftShift]
        ))
        XCTAssertEqual(cDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftCommand, .leftShift])
        ])))

        let cUp = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.c,
            flags: [.leftCommand, .leftShift]
        ))
        XCTAssertEqual(cUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.c, flags: [.leftCommand, .leftShift])
        ])))

        // 3. Releasing physical LAlt arrives with WindowServer's synthetic [.leftCommand] flag (no .leftOption)
        let optUp = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftOption,
            flags: [.leftCommand]
        ))
        XCTAssertEqual(optUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [])
        ])))

        // 4. Physical LWin -> LOption even when WindowServer reports [.leftOption]
        let winDown = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftCommand,
            flags: [.leftCommand]
        ))
        XCTAssertEqual(winDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption])
        ])))
        let spaceDown = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.space,
            flags: [.leftOption]
        ))
        XCTAssertEqual(spaceDown, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.space, flags: [.leftOption])
        ])))
        let winUp = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftCommand,
            flags: [.leftOption]
        ))
        XCTAssertEqual(winUp, MacKeyDecision(action: .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [])
        ])))

        // 5. releaseAllSyntheticKeys cleans up held swapped LAlt cleanly
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption]))
        let flushed = engine.releaseAllSyntheticKeys()
        XCTAssertEqual(flushed, [
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [])
        ])
    }

    func testGlobalHotkeysIgnoreHeldRepeatEvenWhenAutoRepeatFlagIsFalse() {
        let engine = MacKeymapEngine()

        // First RCtrl+RShift+M switches uuOffice -> macPhysical
        let first = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift],
            isAutoRepeat: false
        ))
        XCTAssertEqual(first, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.macPhysical)))

        // Sunshine may inject held key repeats with isAutoRepeat == false; must be swallowed without switching again
        let repeated = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift],
            isAutoRepeat: false
        ))
        XCTAssertEqual(repeated, .swallow)
        XCTAssertEqual(engine.activeMode, .macPhysical)

        // After keyUp, next press switches macPhysical -> bypass
        XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.m, flags: [.rightControl, .rightShift])), .swallow)
        let second = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift],
            isAutoRepeat: false
        ))
        XCTAssertEqual(second, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.bypass)))
    }

    func testLaptopHotkeysCtrlAltKAndPWorkAcrossAllModesIncludingMacPhysical() {
        let engine = MacKeymapEngine()

        // 1. In uu_office, LCtrl+LShift+P still maps to Cmd+Shift+P (must NOT pause)
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: [.leftControl, .leftShift]))
        let cmdShiftP = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.p,
            flags: [.leftControl, .leftShift],
            frontmostBundleID: "com.microsoft.VSCode"
        ))
        XCTAssertEqual(cmdShiftP.hotkey, .none)
        _ = engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.p, flags: [.leftControl, .leftShift]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: []))

        // 2. LCtrl+LAlt+K switches uu_office -> mac_physical
        let k1 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))
        XCTAssertEqual(k1, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.macPhysical)))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption])),
            .swallow
        )

        // 3. In mac_physical, holding physical LAlt causes WindowServer to report [.leftCommand] instead of [.leftOption].
        //    LCtrl+LAlt+K must STILL switch mac_physical -> bypass AND release synthetic LCmd!
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(
            kind: .flagsChanged,
            keyCode: MacVirtualKey.leftOption,
            flags: [.leftControl, .leftOption]
        ))
        let k2 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftCommand]
        ))
        XCTAssertEqual(k2.hotkey, .modeSwitched(.bypass))
        XCTAssertEqual(k2.action, .replace([
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftControl])
        ]))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl])),
            .swallow
        )

        // 4. In bypass, LCtrl+LAlt+K switches bypass -> uu_office
        let k3 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))
        XCTAssertEqual(k3, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.uuOffice)))
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption])),
            .swallow
        )

        // 5. LCtrl+LAlt+P toggles pause and ignores held repeat
        let p1 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.p,
            flags: [.leftControl, .leftOption]
        ))
        XCTAssertEqual(p1, MacKeyDecision(action: .swallow, hotkey: .pauseToggled(true)))
        XCTAssertEqual(
            engine.process(MacKeyEvent(
                kind: .keyDown,
                keyCode: MacVirtualKey.p,
                flags: [.leftControl, .leftOption]
            )),
            .swallow
        )
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.p, flags: [.leftControl, .leftOption])),
            .swallow
        )
    }

    func testHoldingCtrlAltAndRepeatedlyTappingKCyclesContinuouslyAcrossAllModes() {
        // Scenario A: Start in uu_office, hold LCtrl+LAlt without releasing, tap K 3 times
        do {
            let engine = MacKeymapEngine()
            _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
            _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftControl, .leftOption]))

            let k1 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption]))
            XCTAssertEqual(k1, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.macPhysical)))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption])), .swallow)

            // Still holding LCtrl+LAlt (never entered mac_physical swap), 2nd tap must switch mac_physical -> bypass
            let k2 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption]))
            XCTAssertEqual(k2, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.bypass)))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption])), .swallow)

            // 3rd tap must switch bypass -> uu_office
            let k3 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption]))
            XCTAssertEqual(k3, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.uuOffice)))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftOption])), .swallow)

            XCTAssertEqual(
                engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftControl])),
                .passThrough
            )
            XCTAssertEqual(
                engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [])),
                .passThrough
            )
        }

        // Scenario B: Start in mac_physical, hold LCtrl+LAlt (swapped to LCmd, then LCmd released on 1st switch),
        // WindowServer now only reports [.leftControl], yet 2nd and 3rd taps of K still cycle cleanly!
        do {
            let engine = MacKeymapEngine(config: MacKeymapConfig(activeMode: .macPhysical))
            _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
            _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftControl, .leftOption]))

            let k1 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl, .leftCommand]))
            XCTAssertEqual(k1.hotkey, .modeSwitched(.bypass))
            XCTAssertEqual(k1.action, .replace([
                SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.leftControl])
            ]))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl])), .swallow)

            // WindowServer no longer has .leftOption or .leftCommand set, only [.leftControl]
            let k2 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl]))
            XCTAssertEqual(k2, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.uuOffice)))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl])), .swallow)

            let k3 = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.k, flags: [.leftControl]))
            XCTAssertEqual(k3, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.macPhysical)))
            XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.k, flags: [.leftControl])), .swallow)
        }
    }

    func testModeSwitchAndPauseHotkeysFlushHeldSyntheticKeys() {
        let engine = MacKeymapEngine()

        // Latch Alt+Tab first
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: [.leftOption]))
        _ = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.tab, flags: [.leftOption]))
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: []))

        // Now hold LCtrl+C and trigger pause hotkey RCtrl+RShift+P -> releases held C + LCmd
        _ = engine.process(MacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftControl, flags: [.leftControl]))
        _ = engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftControl]))

        let pauseOn = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.p,
            flags: [.rightControl, .rightShift]
        ))
        XCTAssertEqual(pauseOn.hotkey, .pauseToggled(true))
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(pauseOn.action, .replace([
            SyntheticMacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.c, flags: [.rightControl, .rightShift, .leftCommand]),
            SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: [.rightControl, .rightShift])
        ]))
        XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.p, flags: [.rightControl, .rightShift])), .swallow)

        // While paused, LCtrl+C passes through
        XCTAssertEqual(
            engine.process(MacKeyEvent(kind: .keyDown, keyCode: MacVirtualKey.c, flags: [.leftControl])),
            .passThrough
        )

        // Mode switch hotkey RCtrl+RShift+M works even while paused
        let switch1 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift]
        ))
        XCTAssertEqual(switch1, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.macPhysical)))
        XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.m, flags: [.rightControl, .rightShift])), .swallow)

        let switch2 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift]
        ))
        XCTAssertEqual(switch2, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.bypass)))
        XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.m, flags: [.rightControl, .rightShift])), .swallow)

        let switch3 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.m,
            flags: [.rightControl, .rightShift]
        ))
        XCTAssertEqual(switch3, MacKeyDecision(action: .swallow, hotkey: .modeSwitched(.uuOffice)))
        XCTAssertEqual(engine.process(MacKeyEvent(kind: .keyUp, keyCode: MacVirtualKey.m, flags: [.rightControl, .rightShift])), .swallow)
    }

    func testCGEventFlagsDeviceLeftRightRoundTrip() {
        let lctrlFlags: MacModifierFlags = [.leftControl, .leftShift]
        let rawL = lctrlFlags.toCGEventFlags(preservingNonModifierBitsFrom: 0x2000_0000).rawValue
        XCTAssertEqual(rawL & 0x0000_0001, 0x0000_0001)
        XCTAssertEqual(rawL & 0x0000_2000, 0)
        XCTAssertEqual(MacModifierFlags.fromCGEventFlags(rawL), lctrlFlags)

        let rctrlFlags: MacModifierFlags = [.rightControl]
        let rawR = rctrlFlags.toCGEventFlags().rawValue
        XCTAssertEqual(rawR & 0x0000_2000, 0x0000_2000)
        XCTAssertEqual(rawR & 0x0000_0001, 0)
        XCTAssertEqual(MacModifierFlags.fromCGEventFlags(rawR), rctrlFlags)
    }

    func testPreferencesStoreAtomicSaveLoadAndFallback() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-input-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let configURL = tmpDir.appendingPathComponent("mac_input_config.json", isDirectory: false)
        let store = MacInputPreferencesStore(fileURL: configURL)

        // Missing file -> defaults
        XCTAssertEqual(store.load(), MacKeymapConfig())

        var custom = MacKeymapConfig(
            activeMode: .macPhysical,
            interceptAltTab: false,
            terminalBypassEnabled: false,
            cursorGuardEnabled: false
        )
        custom.terminalBundleIDs.insert("com.example.CustomTerm")
        XCTAssertTrue(store.save(custom))
        XCTAssertEqual(store.load(), custom)

        let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let perms = attrs[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o600)

        // Corrupted file -> defaults
        try Data("{invalid json".utf8).write(to: configURL)
        XCTAssertEqual(store.load(), MacKeymapConfig())
    }

    func testStrictLicenseGateBlocksUUOfficeOnStartupMenuAndHotkeyCycle() {
        // 1) Startup default .uuOffice is downgraded to .macPhysical when uuOfficeAllowed == false.
        let engine = MacKeymapEngine(
            config: MacKeymapConfig(activeMode: .uuOffice),
            uuOfficeAllowed: false
        )
        XCTAssertEqual(engine.activeMode, .macPhysical)

        // 2) Explicit setMode(.uuOffice) is clamped to .macPhysical.
        _ = engine.setMode(.uuOffice)
        XCTAssertEqual(engine.activeMode, .macPhysical)

        // 3) Ctrl+Alt+K cycles only .macPhysical <-> .bypass (skips .uuOffice).
        let cycle1 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))
        XCTAssertEqual(cycle1.hotkey, .modeSwitched(.bypass))
        XCTAssertEqual(engine.activeMode, .bypass)
        _ = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))

        let cycle2 = engine.process(MacKeyEvent(
            kind: .keyDown,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))
        XCTAssertEqual(cycle2.hotkey, .modeSwitched(.macPhysical))
        XCTAssertEqual(engine.activeMode, .macPhysical)
        _ = engine.process(MacKeyEvent(
            kind: .keyUp,
            keyCode: MacVirtualKey.k,
            flags: [.leftControl, .leftOption]
        ))

        // 4) Unlocking Pro re-enables .uuOffice, and revoking Pro downgrades back to .macPhysical.
        _ = engine.setUUOfficeAllowed(true)
        _ = engine.setMode(.uuOffice)
        XCTAssertEqual(engine.activeMode, .uuOffice)

        _ = engine.setUUOfficeAllowed(false)
        XCTAssertEqual(engine.activeMode, .macPhysical)
    }
}
