import AppKit
import CoreGraphics
import Foundation

public struct MacInputStateSnapshot: Equatable, Sendable {
    public let accessibilityTrusted: Bool
    public let tapRunning: Bool
    public let activeMode: MacKeymapMode
    public let isPaused: Bool
    public let interceptAltTab: Bool
    public let terminalBypassEnabled: Bool
    public let cursorGuardEnabled: Bool
    public let lastError: String?

    public init(
        accessibilityTrusted: Bool = false,
        tapRunning: Bool = false,
        activeMode: MacKeymapMode = .uuOffice,
        isPaused: Bool = false,
        interceptAltTab: Bool = true,
        terminalBypassEnabled: Bool = true,
        cursorGuardEnabled: Bool = true,
        lastError: String? = nil
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.tapRunning = tapRunning
        self.activeMode = activeMode
        self.isPaused = isPaused
        self.interceptAltTab = interceptAltTab
        self.terminalBypassEnabled = terminalBypassEnabled
        self.cursorGuardEnabled = cursorGuardEnabled
        self.lastError = lastError
    }
}

/// Hosts the B2 CGEventTap on a dedicated high-priority RunLoop thread,
/// isolating Sunshine-injected input from physical keyboards and coordinating
/// CursorVisibilityGuard.
public final class MacInputInterceptor: @unchecked Sendable {
    public static let sunDeckEventMagic: Int64 = 0x53554E44  // "SUND"

    public typealias TapLoopRunner = @Sendable (
        _ markRunning: @escaping @Sendable () -> Void,
        _ waitForStop: @escaping @Sendable () -> Void
    ) -> Bool

    private let logger: StructuredLogger
    private let store: MacInputPreferencesStore
    private let processTracker: SunshineProcessTracker
    private let cursorGuard: CursorVisibilityGuard
    private let accessibilityTrustedProvider: @Sendable () -> Bool
    private let permissionPollInterval: TimeInterval
    private let permissionPollQueue = DispatchQueue(label: "com.sundeck.input.permission-poll", qos: .utility)

    internal var tapLoopRunnerForTesting: TapLoopRunner?

    private let stateLock = NSLock()
    private var engine: MacKeymapEngine
    private var frontmostBundleID: String?
    private var tapRunning = false
    private var accessibilityTrusted = false
    private var trialSuspended = false
    private var cursorGuardSuppressedForLocalCursor = false
    private var lastError: String?

    private let lifecycleLock = NSLock()
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var workspaceObserver: NSObjectProtocol?
    private var stopSemaphore: DispatchSemaphore?
    private var testStopSemaphore: DispatchSemaphore?
    private var permissionPollTimer: DispatchSourceTimer?

    private let syntheticEventSource: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = sunDeckEventMagic
        return source
    }()

    public var onRemoteHotkey: (@Sendable (MacHotkeyEvent) -> Void)?
    public var onStateChange: (@Sendable (MacInputStateSnapshot) -> Void)?
    public var onPhysicalInputObserved: (@Sendable () -> Void)?
    public var onSunshineMouseActivity: (@Sendable (CGPoint) -> Void)?
    public var onSunshineKeyActivity: (@Sendable () -> Void)?
    internal var syntheticEventPosterForTesting: (([SyntheticMacKeyEvent], UInt64) -> Void)?

    public init(
        logger: StructuredLogger,
        store: MacInputPreferencesStore = MacInputPreferencesStore(),
        processTracker: SunshineProcessTracker = SunshineProcessTracker(),
        cursorGuard: CursorVisibilityGuard? = nil,
        uuOfficeAllowed: Bool = true,
        accessibilityTrustedProvider: @escaping @Sendable () -> Bool = { SunshineProcessTracker.isAccessibilityTrusted() },
        permissionPollInterval: TimeInterval = 1.5
    ) {
        let loaded = store.load()
        self.logger = logger
        self.store = store
        self.processTracker = processTracker
        self.accessibilityTrustedProvider = accessibilityTrustedProvider
        self.permissionPollInterval = permissionPollInterval
        self.engine = MacKeymapEngine(config: loaded, uuOfficeAllowed: uuOfficeAllowed)
        self.cursorGuard = cursorGuard ?? CursorVisibilityGuard(
            enabled: loaded.cursorGuardEnabled,
            dockBouncePerformer: LiveDockBouncePerformer(eventMagic: Self.sunDeckEventMagic)
        )
    }

    deinit {
        lifecycleLock.lock()
        stopPermissionWatcherLocked()
        lifecycleLock.unlock()
    }

    public func currentSnapshot() -> MacInputStateSnapshot {
        stateLock.lock()
        let snap = makeSnapshotLocked()
        stateLock.unlock()
        return snap
    }

    @discardableResult
    public func start() -> Bool {
        stateLock.lock()
        let isTrialSuspended = trialSuspended
        stateLock.unlock()
        if isTrialSuspended {
            return false
        }
        lifecycleLock.lock()
        if tapThread != nil {
            lifecycleLock.unlock()
            return currentSnapshot().tapRunning
        }

        let trusted = accessibilityTrustedProvider()
        stateLock.lock()
        accessibilityTrusted = trusted
        if !trusted {
            tapRunning = false
            lastError = "Accessibility permission required"
        }
        stateLock.unlock()

        installFrontmostAppObserverLocked()

        guard trusted else {
            startPermissionWatcherLocked()
            lifecycleLock.unlock()
            logger.warn(
                "input.accessibility_missing",
                "Accessibility permission not granted; B2 CGEventTap is waiting for authorization."
            )
            notifyStateChange()
            return false
        }

        stopPermissionWatcherLocked()

        let startSem = DispatchSemaphore(value: 0)
        let doneSem = DispatchSemaphore(value: 0)
        stopSemaphore = doneSem

        let runner = tapLoopRunnerForTesting
        let testSem: DispatchSemaphore? = runner != nil ? DispatchSemaphore(value: 0) : nil
        testStopSemaphore = testSem

        let thread = Thread { [weak self] in
            guard let self else {
                startSem.signal()
                doneSem.signal()
                return
            }
            if let runner {
                let runnerOK = runner(
                    { [weak self] in
                        guard let self else { return }
                        self.stateLock.lock()
                        self.tapRunning = true
                        self.lastError = nil
                        let effectiveGuard = self.engine.config.cursorGuardEnabled && !self.cursorGuardSuppressedForLocalCursor
                        self.stateLock.unlock()
                        self.cursorGuard.setEnabled(effectiveGuard)
                        startSem.signal()
                    },
                    {
                        _ = testSem?.wait(timeout: .now() + 5.0)
                    }
                )
                if !runnerOK {
                    self.stateLock.lock()
                    self.tapRunning = false
                    self.stateLock.unlock()
                    startSem.signal()
                }
            } else {
                _ = self.runEventTapLoop(startSignal: startSem)
            }
            doneSem.signal()
        }
        thread.name = "com.sundeck.input.event-tap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        lifecycleLock.unlock()

        _ = startSem.wait(timeout: .now() + 2.0)
        stateLock.lock()
        let startedOK = tapRunning
        stateLock.unlock()
        if !startedOK {
            lifecycleLock.lock()
            tapThread = nil
            stopSemaphore = nil
            testStopSemaphore = nil
            lifecycleLock.unlock()
        }
        notifyStateChange()
        return startedOK
    }

    @discardableResult
    public func startIfNeeded() -> Bool {
        stateLock.lock()
        let isTrialSuspended = trialSuspended
        stateLock.unlock()
        if isTrialSuspended {
            return false
        }
        lifecycleLock.lock()
        stateLock.lock()
        let alreadyRunning = (tapThread != nil && tapRunning)
        stateLock.unlock()
        lifecycleLock.unlock()

        if alreadyRunning {
            return true
        }
        return start()
    }

    @discardableResult
    public func retryStart() -> Bool {
        stop()
        return start()
    }

    public func stop() {
        flushSyntheticKeys(reason: "stop")

        lifecycleLock.lock()
        stopPermissionWatcherLocked()
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
        let rl = tapRunLoop
        let doneSem = stopSemaphore
        let testSem = testStopSemaphore
        testStopSemaphore = nil
        lifecycleLock.unlock()

        testSem?.signal()
        if let rl {
            CFRunLoopStop(rl)
        }
        if let doneSem {
            _ = doneSem.wait(timeout: .now() + 2.0)
        }

        lifecycleLock.lock()
        tapThread = nil
        tapRunLoop = nil
        eventTap = nil
        stopSemaphore = nil
        lifecycleLock.unlock()

        cursorGuard.shutdown()

        stateLock.lock()
        tapRunning = false
        stateLock.unlock()
        notifyStateChange()
    }

    public func setTrialSuspended(_ suspended: Bool) {
        stateLock.lock()
        let changed = (trialSuspended != suspended)
        trialSuspended = suspended
        stateLock.unlock()

        guard changed || suspended else { return }
        if suspended {
            stop()
            logger.info("input.trial_suspended", "Suspended B2 CGEventTap because 7-day trial expired.")
        } else {
            _ = startIfNeeded()
            logger.info("input.trial_resumed", "Resumed B2 CGEventTap after license activation.")
        }
    }

    public func setUUOfficeAllowed(_ allowed: Bool) {
        stateLock.lock()
        let released = engine.setUUOfficeAllowed(allowed)
        let resultingMode = engine.activeMode
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        logger.info("input.entitlement_updated", "Updated UU Office keymap entitlement.", fields: [
            "uu_office_allowed": .bool(allowed),
            "active_mode": .string(resultingMode.rawValue)
        ])
        notifyStateChange()
    }

    public func setMode(_ mode: MacKeymapMode, persist: Bool = true) {
        var released: [SyntheticMacKeyEvent] = []
        var updatedConfig: MacKeymapConfig?

        stateLock.lock()
        released = engine.setMode(mode)
        updatedConfig = engine.config
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        if persist, let updatedConfig {
            persistConfigAsync(updatedConfig)
        }
        logger.info("input.mode_changed", "Keymap mode switched.", fields: [
            "mode": .string(mode.rawValue),
            "released_keys": .int(released.count)
        ])
        notifyStateChange()
    }

    public func setPaused(_ paused: Bool) {
        stateLock.lock()
        let released = engine.setPaused(paused)
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        logger.info("input.pause_changed", paused ? "Keymap engine paused." : "Keymap engine resumed.", fields: [
            "paused": .bool(paused),
            "released_keys": .int(released.count)
        ])
        notifyStateChange()
    }

    public func setTerminalBypass(_ enabled: Bool) {
        stateLock.lock()
        var cfg = engine.config
        cfg.terminalBypassEnabled = enabled
        let released = engine.updateConfig(cfg)
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        persistConfigAsync(cfg)
        logger.info("input.terminal_bypass_changed", "Terminal auto-bypass updated.", fields: [
            "enabled": .bool(enabled)
        ])
        notifyStateChange()
    }

    public func setCursorGuard(_ enabled: Bool) {
        var released: [SyntheticMacKeyEvent] = []
        var cfg: MacKeymapConfig?
        var effectiveGuard = false

        stateLock.lock()
        var updated = engine.config
        updated.cursorGuardEnabled = enabled
        released = engine.updateConfig(updated)
        cfg = updated
        effectiveGuard = updated.cursorGuardEnabled && !cursorGuardSuppressedForLocalCursor
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        cursorGuard.setEnabled(effectiveGuard)
        if let cfg {
            persistConfigAsync(cfg)
        }
        logger.info("input.cursor_guard_changed", "Remote cursor visibility guard updated.", fields: [
            "enabled": .bool(enabled)
        ])
        notifyStateChange()
    }

    /// Runtime-only suppression used while 0ms local hardware cursor sync owns host hiding.
    /// Never modifies `engine.config.cursorGuardEnabled` and never persists to disk.
    public func setCursorGuardSuppressedForLocalCursor(_ suppressed: Bool) {
        stateLock.lock()
        cursorGuardSuppressedForLocalCursor = suppressed
        let effectiveGuard = engine.config.cursorGuardEnabled && !suppressed
        stateLock.unlock()

        cursorGuard.setEnabled(effectiveGuard)
        logger.info("input.cursor_guard_runtime_suppression", "Updated runtime cursor guard suppression.", fields: [
            "suppressed": .bool(suppressed),
            "effective_enabled": .bool(effectiveGuard)
        ])
    }

    public var isCursorGuardEffectivelyEnabled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return engine.config.cursorGuardEnabled && !cursorGuardSuppressedForLocalCursor
    }

    public func setInterceptAltTab(_ enabled: Bool) {
        stateLock.lock()
        var cfg = engine.config
        cfg.interceptAltTab = enabled
        let released = engine.updateConfig(cfg)
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
        }
        persistConfigAsync(cfg)
        notifyStateChange()
    }

    public func flushSyntheticKeys(reason: String) {
        stateLock.lock()
        let released = engine.releaseAllSyntheticKeys()
        stateLock.unlock()

        if !released.isEmpty {
            postSyntheticEvents(released, preservingNonModifierBitsFrom: 0)
            logger.info("input.synthetic_keys_flushed", "Released held synthetic keys.", fields: [
                "reason": .string(reason),
                "released_keys": .int(released.count)
            ])
        }
    }

    // MARK: - EventTap Thread & Callback

    private func runEventTapLoop(startSignal: DispatchSemaphore) -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let interceptor = Unmanaged<MacInputInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            return interceptor.handleCGEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            stateLock.lock()
            tapRunning = false
            lastError = "Failed to create CGEventTap (.cgSessionEventTap)"
            stateLock.unlock()
            logger.error("input.tap_create_failed", "Failed to create CGEventTap; check Accessibility/Input Monitoring permissions.")
            startSignal.signal()
            return false
        }

        let currentRL = CFRunLoopGetCurrent()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(currentRL, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        lifecycleLock.lock()
        eventTap = tap
        tapRunLoop = currentRL
        lifecycleLock.unlock()

        stateLock.lock()
        tapRunning = true
        lastError = nil
        let effectiveGuard = engine.config.cursorGuardEnabled && !cursorGuardSuppressedForLocalCursor
        stateLock.unlock()
        cursorGuard.setEnabled(effectiveGuard)

        logger.info("input.tap_started", "B2 CGEventTap started on session event stream.", fields: [
            "mode": .string(currentSnapshot().activeMode.rawValue),
            "cursor_guard": .bool(currentSnapshot().cursorGuardEnabled)
        ])

        startSignal.signal()
        CFRunLoopRun()

        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)

        logger.info("input.tap_stopped", "B2 CGEventTap stopped cleanly.")
        return true
    }

    func handleCGEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            flushSyntheticKeys(reason: "tap_disabled_\(type.rawValue)")
            lifecycleLock.lock()
            let tap = eventTap
            lifecycleLock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            logger.warn("input.tap_reenabled", "CGEventTap was disabled by system and re-enabled.", fields: [
                "reason_code": .int(Int(type.rawValue))
            ])
            return Unmanaged.passUnretained(event)
        }

        // First-line anti-recursion guard for our own synthetic events
        if event.getIntegerValueField(.eventSourceUserData) == Self.sunDeckEventMagic {
            return Unmanaged.passUnretained(event)
        }

        // Strict isolation: only intercept events injected by Sunshine.
        // Observe (read-only, pass-through) local physical input (pid == 0) so
        // CursorVisibilityGuard and LocalCursorHostController can yield immediately.
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        guard processTracker.isSunshine(pid: pid) else {
            if pid == 0 {
                cursorGuard.notifyPhysicalInput()
                onPhysicalInputObserved?()
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .leftMouseDown:
            cursorGuard.handleMouseButton(button: 0, down: true)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .leftMouseUp:
            cursorGuard.handleMouseButton(button: 0, down: false)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .rightMouseDown:
            cursorGuard.handleMouseButton(button: 1, down: true)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .rightMouseUp:
            cursorGuard.handleMouseButton(button: 1, down: false)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .otherMouseDown:
            cursorGuard.handleMouseButton(button: 2, down: true)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .otherMouseUp:
            cursorGuard.handleMouseButton(button: 2, down: false)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            cursorGuard.handleMouseMove(location: event.location)
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .scrollWheel:
            onSunshineMouseActivity?(event.location)
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp, .flagsChanged:
            break
        default:
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            cursorGuard.handleKeyDown()
            onSunshineKeyActivity?()
        }

        let kind: MacKeyEventKind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        default: return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let rawFlags = event.flags.rawValue
        let flags = MacModifierFlags.fromCGEventFlags(rawFlags)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        stateLock.lock()
        let bundleID = frontmostBundleID
        let macEvent = MacKeyEvent(
            kind: kind,
            keyCode: keyCode,
            flags: flags,
            isAutoRepeat: isAutoRepeat,
            frontmostBundleID: bundleID
        )
        let decision = engine.process(macEvent)
        let updatedConfig = engine.config
        stateLock.unlock()

        switch decision.hotkey {
        case .none:
            break
        case .modeSwitched(let mode):
            persistConfigAsync(updatedConfig)
            logger.info("input.hotkey_mode_switched", "Switched mode via hotkey.", fields: [
                "mode": .string(mode.rawValue)
            ])
            notifyStateChange()
        case .pauseToggled(let paused):
            logger.info("input.hotkey_pause_toggled", "Toggled pause via hotkey.", fields: [
                "paused": .bool(paused)
            ])
            notifyStateChange()
        }

        if decision.hotkey != .none {
            onRemoteHotkey?(decision.hotkey)
        }

        switch decision.action {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .swallow:
            return nil
        case .replace(let syntheticEvents):
            postSyntheticEvents(syntheticEvents, preservingNonModifierBitsFrom: rawFlags)
            return nil
        }
    }

    private func postSyntheticEvents(
        _ events: [SyntheticMacKeyEvent],
        preservingNonModifierBitsFrom rawFlags: UInt64
    ) {
        if let poster = syntheticEventPosterForTesting {
            poster(events, rawFlags)
            return
        }
        for ev in events {
            let cgEvent: CGEvent?
            switch ev.kind {
            case .keyDown:
                cgEvent = CGEvent(
                    keyboardEventSource: syntheticEventSource,
                    virtualKey: CGKeyCode(ev.keyCode),
                    keyDown: true
                )
            case .keyUp:
                cgEvent = CGEvent(
                    keyboardEventSource: syntheticEventSource,
                    virtualKey: CGKeyCode(ev.keyCode),
                    keyDown: false
                )
            case .flagsChanged:
                let created = CGEvent(
                    keyboardEventSource: syntheticEventSource,
                    virtualKey: CGKeyCode(ev.keyCode),
                    keyDown: true
                )
                created?.type = .flagsChanged
                cgEvent = created
            }

            guard let cgEvent else { continue }
            cgEvent.flags = ev.flags.toCGEventFlags(preservingNonModifierBitsFrom: rawFlags)
            if ev.isAutoRepeat && ev.kind == .keyDown {
                cgEvent.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            }
            cgEvent.setIntegerValueField(.eventSourceUserData, value: Self.sunDeckEventMagic)
            cgEvent.post(tap: .cgSessionEventTap)
        }
    }

    private func startPermissionWatcherLocked() {
        guard permissionPollInterval > 0, permissionPollTimer == nil else {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: permissionPollQueue)
        timer.schedule(deadline: .now() + permissionPollInterval, repeating: permissionPollInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.accessibilityTrustedProvider() else {
                return
            }
            self.lifecycleLock.lock()
            let watcherStillActive = (self.permissionPollTimer != nil)
            self.stopPermissionWatcherLocked()
            let shouldStart = watcherStillActive && (self.tapThread == nil)
            self.lifecycleLock.unlock()

            guard shouldStart else { return }
            self.logger.info(
                "input.accessibility_granted",
                "Accessibility permission granted; starting B2 CGEventTap automatically."
            )
            _ = self.start()
        }
        permissionPollTimer = timer
        timer.resume()
    }

    private func stopPermissionWatcherLocked() {
        permissionPollTimer?.cancel()
        permissionPollTimer = nil
    }

    private func installFrontmostAppObserverLocked() {
        if workspaceObserver != nil {
            return
        }
        let currentBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        stateLock.lock()
        frontmostBundleID = currentBundle
        stateLock.unlock()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundle = app?.bundleIdentifier
            self.stateLock.lock()
            self.frontmostBundleID = bundle
            self.stateLock.unlock()
        }
    }

    private func persistConfigAsync(_ config: MacKeymapConfig) {
        let store = self.store
        DispatchQueue.global(qos: .utility).async {
            _ = store.save(config)
        }
    }

    private func makeSnapshotLocked() -> MacInputStateSnapshot {
        MacInputStateSnapshot(
            accessibilityTrusted: accessibilityTrusted,
            tapRunning: tapRunning,
            activeMode: engine.activeMode,
            isPaused: engine.isPaused,
            interceptAltTab: engine.config.interceptAltTab,
            terminalBypassEnabled: engine.config.terminalBypassEnabled,
            cursorGuardEnabled: engine.config.cursorGuardEnabled,
            lastError: lastError
        )
    }

    private func notifyStateChange() {
        let snapshot = currentSnapshot()
        let callback = onStateChange
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }
}
