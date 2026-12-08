import Carbon.HIToolbox
import CoreGraphics
import Foundation

// MARK: - Modes & Configuration

public enum MacKeymapMode: String, Codable, CaseIterable, Sendable {
    case uuOffice = "uu_office"
    case macPhysical = "mac_physical"
    case bypass = "bypass"

    public var displayName: String {
        switch self {
        case .uuOffice:
            return SunDeckL10n.t("Windows Shortcuts (Ctrl ↔ ⌘)", zh: "Windows 办公快捷键 (Ctrl ↔ ⌘)")
        case .macPhysical:
            return SunDeckL10n.t("Mac Physical Layout", zh: "Mac 物理键位对齐")
        case .bypass:
            return SunDeckL10n.t("Direct Passthrough", zh: "直通模式 (Bypass)")
        }
    }

    public func next() -> MacKeymapMode {
        switch self {
        case .uuOffice:
            return .macPhysical
        case .macPhysical:
            return .bypass
        case .bypass:
            return .uuOffice
        }
    }
}

public struct MacKeymapConfig: Codable, Equatable, Sendable {
    public static let defaultTerminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper"
    ]

    public var activeMode: MacKeymapMode
    public var interceptAltTab: Bool
    public var terminalBypassEnabled: Bool
    public var cursorGuardEnabled: Bool
    public var terminalBundleIDs: Set<String>

    public init(
        activeMode: MacKeymapMode = .uuOffice,
        interceptAltTab: Bool = true,
        terminalBypassEnabled: Bool = true,
        cursorGuardEnabled: Bool = true,
        terminalBundleIDs: Set<String> = MacKeymapConfig.defaultTerminalBundleIDs
    ) {
        self.activeMode = activeMode
        self.interceptAltTab = interceptAltTab
        self.terminalBypassEnabled = terminalBypassEnabled
        self.cursorGuardEnabled = cursorGuardEnabled
        self.terminalBundleIDs = terminalBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case activeMode
        case interceptAltTab
        case terminalBypassEnabled
        case cursorGuardEnabled
        case terminalBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.activeMode = try container.decodeIfPresent(MacKeymapMode.self, forKey: .activeMode) ?? .uuOffice
        self.interceptAltTab = try container.decodeIfPresent(Bool.self, forKey: .interceptAltTab) ?? true
        self.terminalBypassEnabled = try container.decodeIfPresent(Bool.self, forKey: .terminalBypassEnabled) ?? true
        self.cursorGuardEnabled = try container.decodeIfPresent(Bool.self, forKey: .cursorGuardEnabled) ?? true
        self.terminalBundleIDs = try container.decodeIfPresent(Set<String>.self, forKey: .terminalBundleIDs)
            ?? Self.defaultTerminalBundleIDs
    }

    public func isTerminalApp(_ bundleIdentifier: String?) -> Bool {
        guard terminalBypassEnabled, let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return false
        }
        return terminalBundleIDs.contains(bundleIdentifier)
    }
}

public final class MacInputPreferencesStore: @unchecked Sendable {
    public let fileURL: URL

    public static func defaultConfigFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["SUNDECK_MAC_INPUT_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: false)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("SunDeck", isDirectory: true)
            .appendingPathComponent("mac_input_config.json", isDirectory: false)
    }

    public init(fileURL: URL = MacInputPreferencesStore.defaultConfigFileURL()) {
        self.fileURL = fileURL
    }

    public func load() -> MacKeymapConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(MacKeymapConfig.self, from: data) else {
            return MacKeymapConfig()
        }
        return decoded
    }

    @discardableResult
    public func save(_ config: MacKeymapConfig) -> Bool {
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = try encoder.encode(config)
            data.append(0x0A)

            let tempURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
            try data.write(to: tempURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)

            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: fileURL)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Virtual Keys & Device-Aware Modifier Flags

public enum MacVirtualKey {
    public static let leftControl: UInt16 = UInt16(kVK_Control)          // 0x3B
    public static let rightControl: UInt16 = UInt16(kVK_RightControl)    // 0x3E
    public static let leftCommand: UInt16 = UInt16(kVK_Command)          // 0x37
    public static let rightCommand: UInt16 = UInt16(kVK_RightCommand)    // 0x36
    public static let leftOption: UInt16 = UInt16(kVK_Option)            // 0x3A
    public static let rightOption: UInt16 = UInt16(kVK_RightOption)      // 0x3D
    public static let leftShift: UInt16 = UInt16(kVK_Shift)              // 0x38
    public static let rightShift: UInt16 = UInt16(kVK_RightShift)        // 0x3C
    public static let capsLock: UInt16 = UInt16(kVK_CapsLock)            // 0x39

    public static let tab: UInt16 = UInt16(kVK_Tab)                      // 0x30
    public static let space: UInt16 = UInt16(kVK_Space)                  // 0x31
    public static let returnKey: UInt16 = UInt16(kVK_Return)             // 0x24
    public static let escape: UInt16 = UInt16(kVK_Escape)                // 0x35
    public static let backspace: UInt16 = UInt16(kVK_Delete)             // 0x33
    public static let forwardDelete: UInt16 = UInt16(kVK_ForwardDelete)  // 0x75

    public static let a: UInt16 = UInt16(kVK_ANSI_A)                     // 0x00
    public static let s: UInt16 = UInt16(kVK_ANSI_S)                     // 0x01
    public static let d: UInt16 = UInt16(kVK_ANSI_D)                     // 0x02
    public static let f: UInt16 = UInt16(kVK_ANSI_F)                     // 0x03
    public static let z: UInt16 = UInt16(kVK_ANSI_Z)                     // 0x06
    public static let x: UInt16 = UInt16(kVK_ANSI_X)                     // 0x07
    public static let c: UInt16 = UInt16(kVK_ANSI_C)                     // 0x08
    public static let v: UInt16 = UInt16(kVK_ANSI_V)                     // 0x09
    public static let w: UInt16 = UInt16(kVK_ANSI_W)                     // 0x0D
    public static let r: UInt16 = UInt16(kVK_ANSI_R)                     // 0x0F
    public static let y: UInt16 = UInt16(kVK_ANSI_Y)                     // 0x10
    public static let t: UInt16 = UInt16(kVK_ANSI_T)                     // 0x11
    public static let p: UInt16 = UInt16(kVK_ANSI_P)                     // 0x23
    public static let k: UInt16 = UInt16(kVK_ANSI_K)                     // 0x28
    public static let n: UInt16 = UInt16(kVK_ANSI_N)                     // 0x2D
    public static let m: UInt16 = UInt16(kVK_ANSI_M)                     // 0x2E

    public static let officeCommandKeys: Set<UInt16> = [
        c, v, x, z, a, s, f, w, t, r, n, p
    ]

    public static func modifierFlag(forKeyCode keyCode: UInt16) -> MacModifierFlags? {
        switch keyCode {
        case leftControl: return .leftControl
        case rightControl: return .rightControl
        case leftShift: return .leftShift
        case rightShift: return .rightShift
        case leftOption: return .leftOption
        case rightOption: return .rightOption
        case leftCommand: return .leftCommand
        case rightCommand: return .rightCommand
        case capsLock: return .capsLock
        default: return nil
        }
    }
}

public struct MacModifierFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let leftControl  = MacModifierFlags(rawValue: 1 << 0)
    public static let rightControl = MacModifierFlags(rawValue: 1 << 1)
    public static let leftShift    = MacModifierFlags(rawValue: 1 << 2)
    public static let rightShift   = MacModifierFlags(rawValue: 1 << 3)
    public static let leftOption   = MacModifierFlags(rawValue: 1 << 4)
    public static let rightOption  = MacModifierFlags(rawValue: 1 << 5)
    public static let leftCommand  = MacModifierFlags(rawValue: 1 << 6)
    public static let rightCommand = MacModifierFlags(rawValue: 1 << 7)
    public static let capsLock     = MacModifierFlags(rawValue: 1 << 8)

    public static let anyControl: MacModifierFlags = [.leftControl, .rightControl]
    public static let anyShift: MacModifierFlags = [.leftShift, .rightShift]
    public static let anyOption: MacModifierFlags = [.leftOption, .rightOption]
    public static let anyCommand: MacModifierFlags = [.leftCommand, .rightCommand]

    // IOKit NX_DEVICEL* / NX_DEVICER* bits observed in CGEventFlags
    private static let devLeftControl: UInt64  = 0x0000_0001
    private static let devLeftShift: UInt64    = 0x0000_0002
    private static let devRightShift: UInt64   = 0x0000_0004
    private static let devLeftCommand: UInt64  = 0x0000_0008
    private static let devRightCommand: UInt64 = 0x0000_0010
    private static let devLeftOption: UInt64   = 0x0000_0020
    private static let devRightOption: UInt64  = 0x0000_0040
    private static let devRightControl: UInt64 = 0x0000_2000

    private static let allManagedCGMask: UInt64 =
        CGEventFlags.maskAlphaShift.rawValue |
        CGEventFlags.maskShift.rawValue |
        CGEventFlags.maskControl.rawValue |
        CGEventFlags.maskAlternate.rawValue |
        CGEventFlags.maskCommand.rawValue |
        devLeftControl | devRightControl |
        devLeftShift | devRightShift |
        devLeftOption | devRightOption |
        devLeftCommand | devRightCommand

    public static func fromCGEventFlags(_ raw: UInt64) -> MacModifierFlags {
        var result: MacModifierFlags = []

        if (raw & CGEventFlags.maskAlphaShift.rawValue) != 0 {
            result.insert(.capsLock)
        }
        if (raw & CGEventFlags.maskControl.rawValue) != 0 {
            let l = (raw & devLeftControl) != 0
            let r = (raw & devRightControl) != 0
            if l { result.insert(.leftControl) }
            if r { result.insert(.rightControl) }
            if !l && !r { result.insert(.leftControl) }
        }
        if (raw & CGEventFlags.maskShift.rawValue) != 0 {
            let l = (raw & devLeftShift) != 0
            let r = (raw & devRightShift) != 0
            if l { result.insert(.leftShift) }
            if r { result.insert(.rightShift) }
            if !l && !r { result.insert(.leftShift) }
        }
        if (raw & CGEventFlags.maskAlternate.rawValue) != 0 {
            let l = (raw & devLeftOption) != 0
            let r = (raw & devRightOption) != 0
            if l { result.insert(.leftOption) }
            if r { result.insert(.rightOption) }
            if !l && !r { result.insert(.leftOption) }
        }
        if (raw & CGEventFlags.maskCommand.rawValue) != 0 {
            let l = (raw & devLeftCommand) != 0
            let r = (raw & devRightCommand) != 0
            if l { result.insert(.leftCommand) }
            if r { result.insert(.rightCommand) }
            if !l && !r { result.insert(.leftCommand) }
        }

        return result
    }

    public func toCGEventFlags(preservingNonModifierBitsFrom raw: UInt64 = 0) -> CGEventFlags {
        var out = raw & ~Self.allManagedCGMask

        if contains(.capsLock) { out |= CGEventFlags.maskAlphaShift.rawValue }

        if contains(.leftControl) { out |= CGEventFlags.maskControl.rawValue | Self.devLeftControl }
        if contains(.rightControl) { out |= CGEventFlags.maskControl.rawValue | Self.devRightControl }

        if contains(.leftShift) { out |= CGEventFlags.maskShift.rawValue | Self.devLeftShift }
        if contains(.rightShift) { out |= CGEventFlags.maskShift.rawValue | Self.devRightShift }

        if contains(.leftOption) { out |= CGEventFlags.maskAlternate.rawValue | Self.devLeftOption }
        if contains(.rightOption) { out |= CGEventFlags.maskAlternate.rawValue | Self.devRightOption }

        if contains(.leftCommand) { out |= CGEventFlags.maskCommand.rawValue | Self.devLeftCommand }
        if contains(.rightCommand) { out |= CGEventFlags.maskCommand.rawValue | Self.devRightCommand }

        return CGEventFlags(rawValue: out)
    }
}

// MARK: - Engine Events & Decisions

public enum MacKeyEventKind: Equatable, Sendable {
    case keyDown
    case keyUp
    case flagsChanged
}

public struct MacKeyEvent: Equatable, Sendable {
    public let kind: MacKeyEventKind
    public let keyCode: UInt16
    public let flags: MacModifierFlags
    public let isAutoRepeat: Bool
    public let frontmostBundleID: String?

    public init(
        kind: MacKeyEventKind,
        keyCode: UInt16,
        flags: MacModifierFlags,
        isAutoRepeat: Bool = false,
        frontmostBundleID: String? = nil
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.isAutoRepeat = isAutoRepeat
        self.frontmostBundleID = frontmostBundleID
    }
}

public struct SyntheticMacKeyEvent: Equatable, Sendable {
    public let kind: MacKeyEventKind
    public let keyCode: UInt16
    public let flags: MacModifierFlags
    public let isAutoRepeat: Bool

    public init(
        kind: MacKeyEventKind,
        keyCode: UInt16,
        flags: MacModifierFlags,
        isAutoRepeat: Bool = false
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.isAutoRepeat = isAutoRepeat
    }
}

public enum MacKeyAction: Equatable, Sendable {
    case passThrough
    case swallow
    case replace([SyntheticMacKeyEvent])
}

public enum MacHotkeyEvent: Equatable, Sendable {
    case none
    case modeSwitched(MacKeymapMode)
    case pauseToggled(Bool)
}

public struct MacKeyDecision: Equatable, Sendable {
    public let action: MacKeyAction
    public let hotkey: MacHotkeyEvent

    public init(action: MacKeyAction, hotkey: MacHotkeyEvent = .none) {
        self.action = action
        self.hotkey = hotkey
    }

    public static let passThrough = MacKeyDecision(action: .passThrough, hotkey: .none)
    public static let swallow = MacKeyDecision(action: .swallow, hotkey: .none)
}

// MARK: - Deterministic State Machine

public final class MacKeymapEngine {
    private struct ActiveComboRewrite: Equatable {
        let triggerKeyCode: UInt16
        let outputKeyCode: UInt16
        let addedShift: Bool
    }

    public private(set) var config: MacKeymapConfig
    public private(set) var isPaused: Bool = false
    public private(set) var uuOfficeAllowed: Bool = true

    private var physicalModifiers: MacModifierFlags = []
    private var activeComboRewrites: [UInt16: ActiveComboRewrite] = [:]
    private var swallowedKeys: Set<UInt16> = []

    // Synthetic modifier states tracked for accurate release on out-of-order / disconnect
    private var syntheticCtrlSuppressed: Bool = false
    private var syntheticAltSuppressed: Bool = false
    private var syntheticCommandDown: Bool = false
    private var syntheticAddedShift: Bool = false
    private var altTabLatched: Bool = false

    // mac_physical swapped modifier state (tracks swapped LAlt / LCmd independently of WindowServer flags)
    private var macPhysicalLeftOptionDown: Bool = false
    private var macPhysicalLeftCommandDown: Bool = false

    // Cross-mode physical hold tracking so Ctrl+Alt+K/P keeps working across mode transitions without releasing Alt
    private var heldPhysicalLeftOption: Bool = false
    private var heldPhysicalLeftCommand: Bool = false

    public init(config: MacKeymapConfig = MacKeymapConfig(), uuOfficeAllowed: Bool = true) {
        var resolved = config
        if !uuOfficeAllowed && resolved.activeMode == .uuOffice {
            resolved.activeMode = .macPhysical
        }
        self.config = resolved
        self.uuOfficeAllowed = uuOfficeAllowed
    }

    public var activeMode: MacKeymapMode {
        config.activeMode
    }

    public func setUUOfficeAllowed(_ allowed: Bool) -> [SyntheticMacKeyEvent] {
        uuOfficeAllowed = allowed
        if !allowed && config.activeMode == .uuOffice {
            let released = releaseAllSyntheticKeys()
            config.activeMode = .macPhysical
            return released
        }
        return []
    }

    public func updateConfig(_ newConfig: MacKeymapConfig) -> [SyntheticMacKeyEvent] {
        let released = releaseAllSyntheticKeys()
        var resolved = newConfig
        if !uuOfficeAllowed && resolved.activeMode == .uuOffice {
            resolved.activeMode = .macPhysical
        }
        config = resolved
        return released
    }

    public func setMode(_ mode: MacKeymapMode) -> [SyntheticMacKeyEvent] {
        let effectiveMode = (!uuOfficeAllowed && mode == .uuOffice) ? .macPhysical : mode
        guard config.activeMode != effectiveMode else {
            return []
        }
        let released = releaseAllSyntheticKeys()
        config.activeMode = effectiveMode
        return released
    }

    public func setPaused(_ paused: Bool) -> [SyntheticMacKeyEvent] {
        guard isPaused != paused else {
            return []
        }
        let released = releaseAllSyntheticKeys()
        isPaused = paused
        return released
    }

    /// Releases every currently active synthetic key/modifier and resets transient rewrite state.
    public func releaseAllSyntheticKeys(preservePhysicalHold: Bool = false) -> [SyntheticMacKeyEvent] {
        var events: [SyntheticMacKeyEvent] = []
        var workingFlags = effectiveRemoteModifiers()

        // 1. Release any active rewritten output keys first (sorted for deterministic test order)
        let sortedRewrites = activeComboRewrites.values.sorted { $0.triggerKeyCode < $1.triggerKeyCode }
        for rewrite in sortedRewrites {
            events.append(SyntheticMacKeyEvent(kind: .keyUp, keyCode: rewrite.outputKeyCode, flags: workingFlags))
            swallowedKeys.insert(rewrite.triggerKeyCode)
        }
        activeComboRewrites.removeAll()

        // 2. Release any temporarily added Shift / Command
        if syntheticAddedShift {
            workingFlags.remove(.leftShift)
            events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: workingFlags))
            syntheticAddedShift = false
        }
        if syntheticCommandDown {
            workingFlags.remove(.leftCommand)
            events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: workingFlags))
            syntheticCommandDown = false
        }

        // 3. Release any swapped mac_physical modifiers
        if macPhysicalLeftOptionDown {
            macPhysicalLeftOptionDown = false
            workingFlags.remove(.leftCommand)
            events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: workingFlags))
        }
        if macPhysicalLeftCommandDown {
            macPhysicalLeftCommandDown = false
            workingFlags.remove(.leftOption)
            events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftOption, flags: workingFlags))
        }

        syntheticCtrlSuppressed = false
        syntheticAltSuppressed = false
        altTabLatched = false
        if !preservePhysicalHold {
            heldPhysicalLeftOption = false
            heldPhysicalLeftCommand = false
        }
        return events
    }

    public func process(_ event: MacKeyEvent) -> MacKeyDecision {
        switch event.kind {
        case .flagsChanged:
            return handleFlagsChanged(event)
        case .keyDown:
            return handleKeyDown(event)
        case .keyUp:
            return handleKeyUp(event)
        }
    }

    // MARK: - Handlers

    private func handleFlagsChanged(_ event: MacKeyEvent) -> MacKeyDecision {
        guard let modFlag = MacVirtualKey.modifierFlag(forKeyCode: event.keyCode) else {
            physicalModifiers = event.flags
            return .passThrough
        }

        let wasDown: Bool
        if config.activeMode == .macPhysical && !isPaused && modFlag == .leftOption {
            wasDown = macPhysicalLeftOptionDown
        } else if config.activeMode == .macPhysical && !isPaused && modFlag == .leftCommand {
            wasDown = macPhysicalLeftCommandDown
        } else {
            wasDown = physicalModifiers.contains(modFlag)
        }
        let isNowDown = event.flags.contains(modFlag)
        if modFlag == .leftOption {
            heldPhysicalLeftOption = isNowDown
        } else if modFlag == .leftCommand {
            heldPhysicalLeftCommand = isNowDown
        }
        physicalModifiers = event.flags

        // Duplicate flagsChanged while key is already held (observed on Windows LAlt hold)
        if wasDown == isNowDown {
            if wasDown && altTabLatched && modFlag == .leftOption {
                return .swallow
            }
            if wasDown && config.activeMode == .macPhysical && !isPaused &&
                (modFlag == .leftOption || modFlag == .leftCommand) {
                return .swallow
            }
            return .passThrough
        }

        // Out-of-order release of LCtrl while uu_office combo is still held
        if modFlag == .leftControl && !isNowDown && syntheticCtrlSuppressed {
            var events: [SyntheticMacKeyEvent] = []
            var workingFlags = effectiveRemoteModifiers()
            let sortedRewrites = activeComboRewrites.values.sorted { $0.triggerKeyCode < $1.triggerKeyCode }
            for rewrite in sortedRewrites {
                events.append(SyntheticMacKeyEvent(kind: .keyUp, keyCode: rewrite.outputKeyCode, flags: workingFlags))
                swallowedKeys.insert(rewrite.triggerKeyCode)
            }
            activeComboRewrites.removeAll()

            if syntheticAddedShift {
                workingFlags.remove(.leftShift)
                events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftShift, flags: workingFlags))
                syntheticAddedShift = false
            }
            if syntheticCommandDown {
                workingFlags.remove(.leftCommand)
                events.append(SyntheticMacKeyEvent(kind: .flagsChanged, keyCode: MacVirtualKey.leftCommand, flags: workingFlags))
                syntheticCommandDown = false
            }
            syntheticCtrlSuppressed = false
            // Physical LCtrl release is absorbed because remote LCtrl was lifted on combo entry.
            return events.isEmpty ? .swallow : MacKeyDecision(action: .replace(events))
        }

        // Release of LAlt after Alt+Tab latch
        if modFlag == .leftOption && !isNowDown && altTabLatched {
            var workingFlags = effectiveRemoteModifiers()
            workingFlags.remove(.leftCommand)
            let cmdUp = SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftCommand,
                flags: workingFlags
            )
            altTabLatched = false
            syntheticAltSuppressed = false
            syntheticCommandDown = false
            return MacKeyDecision(action: .replace([cmdUp]))
        }

        // mac_physical mode: swap LAlt (0x3A) <-> LWin/LCmd (0x37)
        if config.activeMode == .macPhysical && !isPaused &&
            (modFlag == .leftOption || modFlag == .leftCommand) {
            let swappedKeyCode: UInt16 = (modFlag == .leftOption)
                ? MacVirtualKey.leftCommand
                : MacVirtualKey.leftOption
            if modFlag == .leftOption {
                macPhysicalLeftOptionDown = isNowDown
            } else {
                macPhysicalLeftCommandDown = isNowDown
            }
            let outputFlags = macPhysicalOutputFlags(mergingOtherModifiersFrom: event.flags)
            let synthetic = SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: swappedKeyCode,
                flags: outputFlags
            )
            return MacKeyDecision(action: .replace([synthetic]))
        }

        return .passThrough
    }

    private func handleKeyDown(_ event: MacKeyEvent) -> MacKeyDecision {
        // Keep physicalModifiers aligned with the keyDown event's actual flags
        physicalModifiers = event.flags

        // 1. Global mode / pause hotkeys (active even in bypass or while paused)
        let hotkeyMods = physicalModifiersForHotkeyCheck(physicalModifiers)
        let isModeSwitchTrigger =
            (event.keyCode == MacVirtualKey.k && isLaptopGlobalHotkeyModifiers(hotkeyMods)) ||
            (event.keyCode == MacVirtualKey.m && isRightSideGlobalHotkeyModifiers(hotkeyMods))
        let isPauseTrigger =
            (event.keyCode == MacVirtualKey.p &&
                (isLaptopGlobalHotkeyModifiers(hotkeyMods) || isRightSideGlobalHotkeyModifiers(hotkeyMods)))

        if isModeSwitchTrigger || isPauseTrigger {
            if event.isAutoRepeat || swallowedKeys.contains(event.keyCode) {
                return .swallow
            }
            if isModeSwitchTrigger {
                let released = releaseAllSyntheticKeys(preservePhysicalHold: true)
                var nextMode = config.activeMode.next()
                if !uuOfficeAllowed && nextMode == .uuOffice {
                    nextMode = nextMode.next()
                }
                config.activeMode = nextMode
                swallowedKeys.insert(event.keyCode)
                if released.isEmpty {
                    return MacKeyDecision(action: .swallow, hotkey: .modeSwitched(nextMode))
                }
                return MacKeyDecision(action: .replace(released), hotkey: .modeSwitched(nextMode))
            }
            if isPauseTrigger {
                let released = releaseAllSyntheticKeys(preservePhysicalHold: true)
                isPaused.toggle()
                swallowedKeys.insert(event.keyCode)
                if released.isEmpty {
                    return MacKeyDecision(action: .swallow, hotkey: .pauseToggled(isPaused))
                }
                return MacKeyDecision(action: .replace(released), hotkey: .pauseToggled(isPaused))
            }
        }

        if isPaused || config.activeMode == .bypass {
            return .passThrough
        }

        if config.activeMode == .macPhysical {
            if macPhysicalLeftOptionDown || macPhysicalLeftCommandDown {
                let outputFlags = macPhysicalOutputFlags(mergingOtherModifiersFrom: event.flags)
                let swapped = SyntheticMacKeyEvent(
                    kind: .keyDown,
                    keyCode: event.keyCode,
                    flags: outputFlags,
                    isAutoRepeat: event.isAutoRepeat
                )
                return MacKeyDecision(action: .replace([swapped]))
            }
            return .passThrough
        }

        // 2. uu_office mode
        // 2a. Auto-repeat of an already-active combo rewrite
        if event.isAutoRepeat, let active = activeComboRewrites[event.keyCode] {
            let repeatEvent = SyntheticMacKeyEvent(
                kind: .keyDown,
                keyCode: active.outputKeyCode,
                flags: effectiveRemoteModifiers(),
                isAutoRepeat: true
            )
            return MacKeyDecision(action: .replace([repeatEvent]))
        }

        // 2b. LAlt + Tab -> latched Cmd + Tab (allowed even when terminal is frontmost)
        if config.interceptAltTab &&
            event.keyCode == MacVirtualKey.tab &&
            isAltTabTriggerModifiers(physicalModifiers) {
            if altTabLatched {
                let tabDown = SyntheticMacKeyEvent(
                    kind: .keyDown,
                    keyCode: MacVirtualKey.tab,
                    flags: effectiveRemoteModifiers(),
                    isAutoRepeat: event.isAutoRepeat
                )
                return MacKeyDecision(action: .replace([tabDown]))
            }

            var events: [SyntheticMacKeyEvent] = []
            var workingFlags = physicalModifiers
            workingFlags.remove(.leftOption)
            syntheticAltSuppressed = true
            events.append(SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftOption,
                flags: workingFlags
            ))

            workingFlags.insert(.leftCommand)
            syntheticCommandDown = true
            events.append(SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftCommand,
                flags: workingFlags
            ))

            altTabLatched = true
            events.append(SyntheticMacKeyEvent(
                kind: .keyDown,
                keyCode: MacVirtualKey.tab,
                flags: workingFlags,
                isAutoRepeat: event.isAutoRepeat
            ))
            return MacKeyDecision(action: .replace(events))
        }

        // 2c. Terminal auto-bypass for LCtrl combos
        if config.isTerminalApp(event.frontmostBundleID) {
            return .passThrough
        }

        // 2d. LCtrl + Y -> Cmd + Shift + Z (strict: no Shift/Option/Command/RCtrl)
        if event.keyCode == MacVirtualKey.y && isStrictLeftCtrlOnly(physicalModifiers) {
            return beginComboRewrite(
                triggerKeyCode: MacVirtualKey.y,
                outputKeyCode: MacVirtualKey.z,
                forceShift: true,
                isAutoRepeat: event.isAutoRepeat
            )
        }

        // 2e. LCtrl (+ optional Shift) + {C,V,X,Z,A,S,F,W,T,R,N,P} -> Cmd (+ Shift) + key
        if MacVirtualKey.officeCommandKeys.contains(event.keyCode) &&
            isLeftCtrlWithOptionalShiftOnly(physicalModifiers) {
            return beginComboRewrite(
                triggerKeyCode: event.keyCode,
                outputKeyCode: event.keyCode,
                forceShift: false,
                isAutoRepeat: event.isAutoRepeat
            )
        }

        return .passThrough
    }

    private func handleKeyUp(_ event: MacKeyEvent) -> MacKeyDecision {
        physicalModifiers = event.flags

        if swallowedKeys.remove(event.keyCode) != nil {
            return .swallow
        }

        if config.activeMode == .uuOffice && altTabLatched && event.keyCode == MacVirtualKey.tab {
            let tabUp = SyntheticMacKeyEvent(
                kind: .keyUp,
                keyCode: MacVirtualKey.tab,
                flags: effectiveRemoteModifiers()
            )
            return MacKeyDecision(action: .replace([tabUp]))
        }

        if let active = activeComboRewrites.removeValue(forKey: event.keyCode) {
            var events: [SyntheticMacKeyEvent] = []
            var workingFlags = effectiveRemoteModifiers()

            events.append(SyntheticMacKeyEvent(
                kind: .keyUp,
                keyCode: active.outputKeyCode,
                flags: workingFlags
            ))

            if activeComboRewrites.isEmpty {
                if syntheticAddedShift {
                    workingFlags.remove(.leftShift)
                    events.append(SyntheticMacKeyEvent(
                        kind: .flagsChanged,
                        keyCode: MacVirtualKey.leftShift,
                        flags: workingFlags
                    ))
                    syntheticAddedShift = false
                }
                if syntheticCommandDown {
                    workingFlags.remove(.leftCommand)
                    events.append(SyntheticMacKeyEvent(
                        kind: .flagsChanged,
                        keyCode: MacVirtualKey.leftCommand,
                        flags: workingFlags
                    ))
                    syntheticCommandDown = false
                }
                if syntheticCtrlSuppressed {
                    syntheticCtrlSuppressed = false
                    if physicalModifiers.contains(.leftControl) {
                        workingFlags.insert(.leftControl)
                        events.append(SyntheticMacKeyEvent(
                            kind: .flagsChanged,
                            keyCode: MacVirtualKey.leftControl,
                            flags: workingFlags
                        ))
                    }
                }
            }
            return MacKeyDecision(action: .replace(events))
        }

        if config.activeMode == .macPhysical && !isPaused &&
            (macPhysicalLeftOptionDown || macPhysicalLeftCommandDown) {
            let swapped = SyntheticMacKeyEvent(
                kind: .keyUp,
                keyCode: event.keyCode,
                flags: macPhysicalOutputFlags(mergingOtherModifiersFrom: event.flags)
            )
            return MacKeyDecision(action: .replace([swapped]))
        }

        return .passThrough
    }

    // MARK: - Helpers

    private func beginComboRewrite(
        triggerKeyCode: UInt16,
        outputKeyCode: UInt16,
        forceShift: Bool,
        isAutoRepeat: Bool
    ) -> MacKeyDecision {
        var events: [SyntheticMacKeyEvent] = []
        var workingFlags = effectiveRemoteModifiers()

        if !syntheticCtrlSuppressed && workingFlags.contains(.leftControl) {
            workingFlags.remove(.leftControl)
            syntheticCtrlSuppressed = true
            events.append(SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftControl,
                flags: workingFlags
            ))
        }

        if !syntheticCommandDown {
            workingFlags.insert(.leftCommand)
            syntheticCommandDown = true
            events.append(SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftCommand,
                flags: workingFlags
            ))
        }

        var addedShiftThisRewrite = false
        if forceShift && !workingFlags.contains(.leftShift) && !workingFlags.contains(.rightShift) {
            workingFlags.insert(.leftShift)
            syntheticAddedShift = true
            addedShiftThisRewrite = true
            events.append(SyntheticMacKeyEvent(
                kind: .flagsChanged,
                keyCode: MacVirtualKey.leftShift,
                flags: workingFlags
            ))
        }

        activeComboRewrites[triggerKeyCode] = ActiveComboRewrite(
            triggerKeyCode: triggerKeyCode,
            outputKeyCode: outputKeyCode,
            addedShift: addedShiftThisRewrite
        )

        events.append(SyntheticMacKeyEvent(
            kind: .keyDown,
            keyCode: outputKeyCode,
            flags: workingFlags,
            isAutoRepeat: isAutoRepeat
        ))

        return MacKeyDecision(action: .replace(events))
    }

    private func effectiveRemoteModifiers() -> MacModifierFlags {
        var flags = physicalModifiers
        if syntheticCtrlSuppressed {
            flags.remove(.leftControl)
        }
        if syntheticAltSuppressed {
            flags.remove(.leftOption)
        }
        if syntheticCommandDown {
            flags.insert(.leftCommand)
        }
        if syntheticAddedShift {
            flags.insert(.leftShift)
        }
        if config.activeMode == .macPhysical && !isPaused {
            flags = macPhysicalOutputFlags(mergingOtherModifiersFrom: flags)
        }
        return flags
    }

    private func macPhysicalOutputFlags(mergingOtherModifiersFrom raw: MacModifierFlags) -> MacModifierFlags {
        var out = raw.subtracting([.leftOption, .leftCommand])
        if macPhysicalLeftOptionDown { out.insert(.leftCommand) }
        if macPhysicalLeftCommandDown { out.insert(.leftOption) }
        return out
    }

    private func physicalModifiersForHotkeyCheck(_ raw: MacModifierFlags) -> MacModifierFlags {
        if config.activeMode == .macPhysical && !isPaused &&
            (macPhysicalLeftOptionDown || macPhysicalLeftCommandDown) {
            var out = raw.subtracting([.leftOption, .leftCommand])
            if macPhysicalLeftOptionDown || heldPhysicalLeftOption { out.insert(.leftOption) }
            if macPhysicalLeftCommandDown || heldPhysicalLeftCommand { out.insert(.leftCommand) }
            return out
        }
        var out = raw
        if heldPhysicalLeftOption { out.insert(.leftOption) }
        if heldPhysicalLeftCommand { out.insert(.leftCommand) }
        return out
    }

    private func isLaptopGlobalHotkeyModifiers(_ flags: MacModifierFlags) -> Bool {
        !flags.intersection(.anyControl).isEmpty &&
        !flags.intersection(.anyOption).isEmpty &&
        flags.intersection(.anyShift).isEmpty &&
        flags.intersection(.anyCommand).isEmpty
    }

    private func isRightSideGlobalHotkeyModifiers(_ flags: MacModifierFlags) -> Bool {
        flags.contains(.rightControl) &&
        flags.contains(.rightShift) &&
        !flags.contains(.leftControl) &&
        flags.intersection(.anyOption).isEmpty &&
        flags.intersection(.anyCommand).isEmpty
    }

    private func isStrictLeftCtrlOnly(_ flags: MacModifierFlags) -> Bool {
        flags.contains(.leftControl) &&
        !flags.contains(.rightControl) &&
        flags.intersection(.anyShift).isEmpty &&
        flags.intersection(.anyOption).isEmpty &&
        flags.intersection(.anyCommand).isEmpty
    }

    private func isLeftCtrlWithOptionalShiftOnly(_ flags: MacModifierFlags) -> Bool {
        flags.contains(.leftControl) &&
        !flags.contains(.rightControl) &&
        flags.intersection(.anyOption).isEmpty &&
        flags.intersection(.anyCommand).isEmpty
    }

    private func isAltTabTriggerModifiers(_ flags: MacModifierFlags) -> Bool {
        flags.contains(.leftOption) &&
        !flags.contains(.rightOption) &&
        flags.intersection(.anyControl).isEmpty &&
        flags.intersection(.anyCommand).isEmpty
    }
}
