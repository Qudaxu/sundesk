import Foundation
import CoreGraphics
import CGVirtualDisplayBridge

public struct CreatedVirtualDisplayResult: Sendable {
    public let displayID: CGDirectDisplayID
    public let appliedLogicalWidth: Int
    public let appliedLogicalHeight: Int
    public let hiDPI: Bool
    public let appliedRefreshRate: Int
    public let maxPixelsWide: Int
    public let maxPixelsHigh: Int
    public let applyPlanInPlace: @Sendable (VirtualDisplayPlan, Bool) throws -> AppliedDisplayMode
    public let invalidate: @Sendable () -> Void

    public init(
        displayID: CGDirectDisplayID,
        appliedLogicalWidth: Int,
        appliedLogicalHeight: Int,
        hiDPI: Bool,
        appliedRefreshRate: Int,
        maxPixelsWide: Int = 6144,
        maxPixelsHigh: Int = 3840,
        applyPlanInPlace: @escaping @Sendable (VirtualDisplayPlan, Bool) throws -> AppliedDisplayMode,
        invalidate: @escaping @Sendable () -> Void
    ) {
        self.displayID = displayID
        self.appliedLogicalWidth = appliedLogicalWidth
        self.appliedLogicalHeight = appliedLogicalHeight
        self.hiDPI = hiDPI
        self.appliedRefreshRate = appliedRefreshRate
        self.maxPixelsWide = maxPixelsWide
        self.maxPixelsHigh = maxPixelsHigh
        self.applyPlanInPlace = applyPlanInPlace
        self.invalidate = invalidate
    }
}

public protocol VirtualDisplayDriver: Sendable {
    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool
    func displayHealthState(_ displayID: CGDirectDisplayID) -> DisplayHealthState
    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot?
    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult
    @discardableResult
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool
}

public extension VirtualDisplayDriver {
    func displayHealthState(_ displayID: CGDirectDisplayID) -> DisplayHealthState {
        isDisplayOnline(displayID) ? .healthy : .offline
    }

    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        try createAndActivateDisplay(
            plan: plan,
            backingCanvasSize: nil,
            makeMain: true,
            onSystemTermination: onSystemTermination
        )
    }

    @discardableResult
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?
    ) -> Bool {
        restoreTopologySnapshot(
            snapshot,
            excludingVirtualDisplayID: excludingVirtualDisplayID,
            waitForVirtualDisplayOffline: true
        )
    }
}

public final class LiveVirtualDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    private let topologyManager: DisplayTopologyManager
    private let terminationQueue = DispatchQueue(label: "com.sundeck.virtualdisplay.termination")

    public init(topologyManager: DisplayTopologyManager = DisplayTopologyManager()) {
        self.topologyManager = topologyManager
    }

    public func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool {
        topologyManager.isDisplayHealthy(displayID)
    }

    public func displayHealthState(_ displayID: CGDirectDisplayID) -> DisplayHealthState {
        topologyManager.displayHealthState(displayID)
    }

    public func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? {
        topologyManager.captureSnapshot(excluding: displayID)
    }

    public func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        guard SDVirtualDisplayHandle.isRuntimeSupported() else {
            throw NSError(
                domain: "com.sundeck.virtualdisplay",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay runtime classes are unavailable."]
            )
        }

        let targetCanvasWidth = max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide)
        let targetCanvasHeight = max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh)

        let handle: SDVirtualDisplayHandle
        do {
            handle = try makeHandle(
                plan: plan,
                maxPixelsWide: targetCanvasWidth,
                maxPixelsHigh: targetCanvasHeight,
                onSystemTermination: onSystemTermination
            )
        } catch {
            let fallbackWidth = max(plan.maxPixelsWide, 3840)
            let fallbackHeight = max(plan.maxPixelsHigh, 2880)
            if backingCanvasSize != nil && (targetCanvasWidth != fallbackWidth || targetCanvasHeight != fallbackHeight) {
                handle = try makeHandle(
                    plan: plan,
                    maxPixelsWide: fallbackWidth,
                    maxPixelsHigh: fallbackHeight,
                    onSystemTermination: onSystemTermination
                )
            } else {
                throw error
            }
        }

        do {
            let applied: AppliedDisplayMode
            if makeMain {
                applied = try topologyManager.activateVirtualDisplayAsMain(displayID: handle.displayID, plan: plan)
            } else {
                applied = try topologyManager.applyDisplayModeOnly(displayID: handle.displayID, plan: plan)
            }

            let topology = topologyManager
            return CreatedVirtualDisplayResult(
                displayID: handle.displayID,
                appliedLogicalWidth: applied.logicalWidth,
                appliedLogicalHeight: applied.logicalHeight,
                hiDPI: applied.hiDPI,
                appliedRefreshRate: applied.refreshRate,
                maxPixelsWide: Int(handle.maxPixelsWide),
                maxPixelsHigh: Int(handle.maxPixelsHigh),
                applyPlanInPlace: { newPlan, makeMainOnUpdate in
                    let specs = newPlan.modes.map {
                        SDVirtualDisplayModeSpec(
                            width: UInt32($0.width),
                            height: UInt32($0.height),
                            refreshRate: $0.refreshRate
                        )
                    }
                    try handle.applyModes(specs, hiDPI: newPlan.hiDPI)
                    if makeMainOnUpdate {
                        return try topology.activateVirtualDisplayAsMain(displayID: handle.displayID, plan: newPlan)
                    } else {
                        return try topology.applyDisplayModeOnly(displayID: handle.displayID, plan: newPlan)
                    }
                },
                invalidate: {
                    handle.invalidate()
                }
            )
        } catch {
            handle.invalidate()
            throw error
        }
    }

    @discardableResult
    public func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool {
        topologyManager.restoreSnapshot(
            snapshot,
            excludingVirtualDisplayID: excludingVirtualDisplayID,
            waitForVirtualDisplayOffline: waitForVirtualDisplayOffline
        )
    }

    private func makeHandle(
        plan: VirtualDisplayPlan,
        maxPixelsWide: Int,
        maxPixelsHigh: Int,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> SDVirtualDisplayHandle {
        let config = SDVirtualDisplayConfiguration()
        config.name = "SunDeck Virtual Display"
        config.maxPixelsWide = UInt32(maxPixelsWide)
        config.maxPixelsHigh = UInt32(maxPixelsHigh)
        config.sizeInMillimeters = plan.sizeInMillimeters
        config.vendorID = 0x5344
        config.productID = 0x0001
        config.serialNum = 1
        config.hiDPI = plan.hiDPI
        config.modes = plan.modes.map {
            SDVirtualDisplayModeSpec(width: UInt32($0.width), height: UInt32($0.height), refreshRate: $0.refreshRate)
        }

        return try SDVirtualDisplayHandle(
            configuration: config,
            terminationQueue: terminationQueue,
            terminationHandler: { terminatedID, _ in
                onSystemTermination(terminatedID)
            }
        )
    }
}

public enum SessionOrigin: String, Equatable, Sendable {
    case ipcStream
    case localMenuTest
}

public enum StandbyEnsureResult: Equatable, Sendable {
    case created(generation: UInt64, displayID: Int)
    case alreadyReady(generation: UInt64, displayID: Int)
    case blockedByEntitlement
    case standbyDisabled
    case failed(reason: String)
}

public enum VirtualDisplayLifecycleEventKind: String, Equatable, Sendable {
    case created
    case reconfiguredInPlace
    case stoppedToStandby
    case clearedAfterRevertFailure
    case destroyedForReset
    case destroyedForShutdown
    case terminatedBySystem
    case createFailed
}

public struct VirtualDisplayLifecycleEvent: Equatable, Sendable {
    public let kind: VirtualDisplayLifecycleEventKind
    public let displayGeneration: UInt64
    public let displayID: Int?
    public let displayCreatedAt: Date?
    public let sessionEpoch: UInt64
    /// Reflects local manager session tracking only (including manual test sessions);
    /// never treat `false` alone as proof that Sunshine has no active stream.
    public let isStreamingSession: Bool
    public let sessionOrigin: SessionOrigin?
    public let reason: String
    public let allowAutoSunshineSync: Bool

    public init(
        kind: VirtualDisplayLifecycleEventKind,
        displayGeneration: UInt64,
        displayID: Int?,
        displayCreatedAt: Date?,
        sessionEpoch: UInt64,
        isStreamingSession: Bool,
        sessionOrigin: SessionOrigin?,
        reason: String,
        allowAutoSunshineSync: Bool
    ) {
        self.kind = kind
        self.displayGeneration = displayGeneration
        self.displayID = displayID
        self.displayCreatedAt = displayCreatedAt
        self.sessionEpoch = sessionEpoch
        self.isStreamingSession = isStreamingSession
        self.sessionOrigin = sessionOrigin
        self.reason = reason
        self.allowAutoSunshineSync = allowAutoSunshineSync
    }
}

public struct VirtualDisplayStateSnapshot: Equatable, Sendable {
    public let activeDisplayId: Int?
    public let logicalWidth: Int?
    public let logicalHeight: Int?
    public let physicalWidth: Int?
    public let physicalHeight: Int?
    public let hiDPI: Bool
    public let refreshRate: Int?
    public let appName: String?
    public let powerAssertionActive: Bool
    public let isStandby: Bool
    public let scaleMode: ScaleMode
    public let availableScaleModes: [ScaleMode]
    public let sunshineRestartHint: String?
    public let displayGeneration: UInt64
    public let displayCreatedAt: Date?
    public let sessionEpoch: UInt64
    /// Reflects local manager session tracking only (including manual test sessions);
    /// never treat `false` alone as proof that Sunshine has no active stream.
    public let isStreamingSession: Bool
    public let sessionOrigin: SessionOrigin?

    public init(
        activeDisplayId: Int?,
        logicalWidth: Int?,
        logicalHeight: Int?,
        physicalWidth: Int? = nil,
        physicalHeight: Int? = nil,
        hiDPI: Bool,
        refreshRate: Int?,
        appName: String?,
        powerAssertionActive: Bool,
        isStandby: Bool,
        scaleMode: ScaleMode = .auto,
        availableScaleModes: [ScaleMode] = [],
        sunshineRestartHint: String? = nil,
        displayGeneration: UInt64 = 0,
        displayCreatedAt: Date? = nil,
        sessionEpoch: UInt64 = 0,
        isStreamingSession: Bool = false,
        sessionOrigin: SessionOrigin? = nil
    ) {
        self.activeDisplayId = activeDisplayId
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.hiDPI = hiDPI
        self.refreshRate = refreshRate
        self.appName = appName
        self.powerAssertionActive = powerAssertionActive
        self.isStandby = isStandby
        self.scaleMode = scaleMode
        self.availableScaleModes = availableScaleModes
        self.sunshineRestartHint = sunshineRestartHint
        self.displayGeneration = displayGeneration
        self.displayCreatedAt = displayCreatedAt
        self.sessionEpoch = sessionEpoch
        self.isStreamingSession = isStreamingSession
        self.sessionOrigin = sessionOrigin
    }

    public static let inactive = VirtualDisplayStateSnapshot(
        activeDisplayId: nil,
        logicalWidth: nil,
        logicalHeight: nil,
        physicalWidth: nil,
        physicalHeight: nil,
        hiDPI: false,
        refreshRate: nil,
        appName: nil,
        powerAssertionActive: false,
        isStandby: false,
        scaleMode: .native1x,
        availableScaleModes: [],
        sunshineRestartHint: nil,
        displayGeneration: 0,
        displayCreatedAt: nil,
        sessionEpoch: 0,
        isStreamingSession: false,
        sessionOrigin: nil
    )
}

public final class VirtualDisplayManager: @unchecked Sendable {
    public static let standbyPlan = HiDPICalculator.calculatePlan(
        clientWidth: 1920,
        clientHeight: 1080,
        clientFPS: 60,
        scaleMode: .native1x
    )
    public static let persistentCanvasSize = (width: 6144, height: 3840)

    public let persistentStandby: Bool

    private let driver: VirtualDisplayDriver
    private let watchdog: SunshineWatchdog
    public let powerManager: PowerAssertionManager
    private let virtualDisplayCreationAllowed: @Sendable () -> Bool
    private let dynamicHiDPIAllowed: @Sendable () -> Bool
    private let logger: StructuredLogger
    private let startTime: Date
    private let clock: @Sendable () -> Date
    private let queue = DispatchQueue(label: "com.sundeck.virtualdisplay.manager")
    private let stateLock = NSLock()
    private var cachedSnapshot: VirtualDisplayStateSnapshot = .inactive
    private let observersLock = NSLock()
    private var lifecycleObservers: [UUID: @Sendable (VirtualDisplayLifecycleEvent) -> Void] = [:]

    private var activeDisplay: CreatedVirtualDisplayResult?
    private var activeAppliedMode: AppliedDisplayMode?
    private var activeAppName: String?
    private var activeSessionClientSize: (width: Int, height: Int, fps: Int)?
    private var activeScaleMode: ScaleMode = .native1x
    private var isStreamingSession = false
    private var pendingSessionStarts = 0
    private var activeSessionOrigin: SessionOrigin?
    private var displayGeneration: UInt64 = 0
    private var displayCreatedAt: Date?
    private var sessionEpoch: UInt64 = 0
    private var topologySnapshot: DisplaySnapshot?
    private var sunshineRestartHint: String?

    public var onStateChange: (@Sendable (VirtualDisplayStateSnapshot) -> Void)?

    public init(
        driver: VirtualDisplayDriver? = nil,
        watchdog: SunshineWatchdog? = nil,
        powerManager: PowerAssertionManager? = nil,
        virtualDisplayCreationAllowed: @escaping @Sendable () -> Bool = { true },
        dynamicHiDPIAllowed: @escaping @Sendable () -> Bool = { true },
        logger: StructuredLogger? = nil,
        startTime: Date = Date(),
        clock: @escaping @Sendable () -> Date = { Date() },
        persistentStandby: Bool? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let resolvedLogger = logger ?? StructuredLogger(
            logFileURL: StructuredLogger.defaultLogFileURL(fileName: "companion.log"),
            component: "mac-companion"
        )
        self.logger = resolvedLogger
        self.driver = driver ?? LiveVirtualDisplayDriver(
            topologyManager: DisplayTopologyManager(logger: resolvedLogger)
        )
        self.watchdog = watchdog ?? SunshineWatchdog(logger: resolvedLogger, environment: environment)
        self.powerManager = powerManager ?? PowerAssertionManager(logger: resolvedLogger)
        self.virtualDisplayCreationAllowed = virtualDisplayCreationAllowed
        self.dynamicHiDPIAllowed = dynamicHiDPIAllowed
        self.startTime = startTime
        self.clock = clock
        if let persistentStandby {
            self.persistentStandby = persistentStandby
        } else {
            self.persistentStandby = environment["SUNDECK_PERSISTENT_DISPLAY"] != "0"
        }
    }

    @discardableResult
    public func addLifecycleObserver(
        _ observer: @escaping @Sendable (VirtualDisplayLifecycleEvent) -> Void
    ) -> UUID {
        let id = UUID()
        observersLock.lock()
        lifecycleObservers[id] = observer
        observersLock.unlock()
        return id
    }

    public func removeLifecycleObserver(_ id: UUID) {
        observersLock.lock()
        lifecycleObservers.removeValue(forKey: id)
        observersLock.unlock()
    }

    public func currentState() -> VirtualDisplayStateSnapshot {
        stateLock.lock()
        let snapshot = cachedSnapshot
        stateLock.unlock()
        return snapshot
    }

    public func currentDisplayHealthState() -> DisplayHealthState {
        let activeID = currentState().activeDisplayId
        guard let activeID else {
            return .offline
        }
        return driver.displayHealthState(CGDirectDisplayID(activeID))
    }

    public func isCreationAllowed() -> Bool {
        virtualDisplayCreationAllowed()
    }

    @discardableResult
    public func ensureStandbyDisplay(
        reason: String = "standby_init",
        allowAutoSunshineSync: Bool = true
    ) -> StandbyEnsureResult {
        queue.sync {
            ensureStandbyDisplayLocked(reason: reason, allowAutoSunshineSync: allowAutoSunshineSync)
        }
    }

    @discardableResult
    public func resetAndRecreateStandbyDisplay(
        reason: String = "manual_reset",
        allowAutoSunshineSync: Bool = false
    ) -> StandbyEnsureResult {
        queue.sync {
            guard virtualDisplayCreationAllowed() else {
                logger.warn(
                    "virtual_display.reset_blocked_trial_expired",
                    "Blocked destructive virtual display reset because virtual display creation is paused by entitlement."
                )
                return .blockedByEntitlement
            }
            _ = destroyVirtualDisplayLocked(reason: reason, emitResetKind: true)
            guard persistentStandby else {
                return .standbyDisabled
            }
            return ensureStandbyDisplayLocked(reason: reason, allowAutoSunshineSync: allowAutoSunshineSync)
        }
    }

    @discardableResult
    public func resetAndRecreateStandbyDisplayIfUnhealthy(
        expectedGeneration: UInt64,
        reason: String,
        allowAutoSunshineSync: Bool
    ) -> StandbyEnsureResult {
        queue.sync {
            guard virtualDisplayCreationAllowed() else {
                return .blockedByEntitlement
            }
            guard displayGeneration == expectedGeneration else {
                return activeDisplay.map { .alreadyReady(generation: displayGeneration, displayID: Int($0.displayID)) } ?? .standbyDisabled
            }
            stateLock.lock()
            let hasPendingStart = pendingSessionStarts > 0
            stateLock.unlock()
            guard !isStreamingSession && !hasPendingStart else {
                return activeDisplay.map { .alreadyReady(generation: displayGeneration, displayID: Int($0.displayID)) } ?? .standbyDisabled
            }
            if let existing = activeDisplay, driver.displayHealthState(existing.displayID) == .healthy {
                return .alreadyReady(generation: displayGeneration, displayID: Int(existing.displayID))
            }
            _ = destroyVirtualDisplayLocked(reason: reason, emitResetKind: true)
            guard persistentStandby else {
                return .standbyDisabled
            }
            return ensureStandbyDisplayLocked(reason: reason, allowAutoSunshineSync: allowAutoSunshineSync)
        }
    }

    private func ensureStandbyDisplayLocked(
        reason: String,
        allowAutoSunshineSync: Bool
    ) -> StandbyEnsureResult {
        guard virtualDisplayCreationAllowed() else {
            logger.info(
                "virtual_display.trial_expired_paused",
                "Skipped standby virtual display creation because trial has expired."
            )
            return .blockedByEntitlement
        }
        guard persistentStandby else {
            return .standbyDisabled
        }
        if let existing = activeDisplay {
            return .alreadyReady(generation: displayGeneration, displayID: Int(existing.displayID))
        }

        let existingOtherDisplays = driver.captureTopologySnapshot(excluding: nil)
        let makeMain = (existingOtherDisplays == nil)
        let candidateGeneration = displayGeneration + 1

        do {
            let created = try driver.createAndActivateDisplay(
                plan: Self.standbyPlan,
                backingCanvasSize: Self.persistentCanvasSize,
                makeMain: makeMain
            ) { [weak self] terminatedID in
                self?.handleSystemTermination(displayID: terminatedID, generation: candidateGeneration)
            }

            displayGeneration = candidateGeneration
            displayCreatedAt = clock()
            activeDisplay = created
            activeAppliedMode = AppliedDisplayMode(
                logicalWidth: created.appliedLogicalWidth,
                logicalHeight: created.appliedLogicalHeight,
                pixelWidth: created.appliedLogicalWidth * (created.hiDPI ? 2 : 1),
                pixelHeight: created.appliedLogicalHeight * (created.hiDPI ? 2 : 1),
                hiDPI: created.hiDPI,
                refreshRate: created.appliedRefreshRate
            )
            activeAppName = nil
            activeSessionClientSize = nil
            activeScaleMode = .native1x
            isStreamingSession = false
            activeSessionOrigin = nil
            topologySnapshot = nil
            sunshineRestartHint = nil

            logger.info(
                "virtual_display.standby_ready",
                "Persistent standby virtual display initialized.",
                fields: [
                    "display_id": .int(Int(created.displayID)),
                    "display_generation": .int(Int(displayGeneration)),
                    "logical_width": .int(created.appliedLogicalWidth),
                    "logical_height": .int(created.appliedLogicalHeight),
                    "max_pixels_wide": .int(created.maxPixelsWide),
                    "max_pixels_high": .int(created.maxPixelsHigh),
                    "main_display": .bool(makeMain),
                    "reason": .string(reason)
                ]
            )
            notifyStateLocked()
            emitLifecycleEventLocked(
                kind: .created,
                reason: reason,
                allowAutoSunshineSync: allowAutoSunshineSync
            )
            return .created(generation: displayGeneration, displayID: Int(created.displayID))
        } catch {
            let reasonText = error.localizedDescription
            logger.error(
                "virtual_display.standby_failed",
                "Failed to initialize standby virtual display: \(reasonText)"
            )
            emitLifecycleEventLocked(
                kind: .createFailed,
                reason: reason,
                allowAutoSunshineSync: false
            )
            return .failed(reason: reasonText)
        }
    }

    public func handleIPCRequest(_ request: IPCRequest) -> IPCResponse {
        switch request {
        case .sessionStart(let req):
            return sessionStart(req, enableWatchdog: true)
        case .sessionStop(let req):
            return sessionStop(req)
        case .status(let req):
            return status(req)
        }
    }

    public func sessionStart(
        _ request: SessionStartRequest,
        enableWatchdog: Bool = true,
        origin: SessionOrigin = .ipcStream
    ) -> IPCResponse {
        // Immediately mark an in-flight session start under stateLock BEFORE entering queue.sync
        // so SunshineLifecycleCoordinator Phase A cannot see a stale idle state during mode switch/creation.
        // Do NOT mutate authoritative `sessionEpoch` until entitlement passes inside queue.sync so a
        // trial-expired rejected sessionStart never invalidates an existing active session's watchdog epoch.
        stateLock.lock()
        pendingSessionStarts += 1
        let prev = cachedSnapshot
        cachedSnapshot = VirtualDisplayStateSnapshot(
            activeDisplayId: prev.activeDisplayId,
            logicalWidth: prev.logicalWidth,
            logicalHeight: prev.logicalHeight,
            physicalWidth: prev.physicalWidth,
            physicalHeight: prev.physicalHeight,
            hiDPI: prev.hiDPI,
            refreshRate: prev.refreshRate,
            appName: prev.appName,
            powerAssertionActive: prev.powerAssertionActive,
            isStandby: prev.isStandby,
            scaleMode: prev.scaleMode,
            availableScaleModes: prev.availableScaleModes,
            sunshineRestartHint: prev.sunshineRestartHint,
            displayGeneration: prev.displayGeneration,
            displayCreatedAt: prev.displayCreatedAt,
            sessionEpoch: prev.sessionEpoch,
            isStreamingSession: true,
            sessionOrigin: origin
        )
        stateLock.unlock()

        return queue.sync {
            defer {
                stateLock.lock()
                pendingSessionStarts = max(0, pendingSessionStarts - 1)
                let stillPending = pendingSessionStarts > 0
                let snap = makeStateSnapshotLocked()
                cachedSnapshot = stillPending
                    ? VirtualDisplayStateSnapshot(
                        activeDisplayId: snap.activeDisplayId,
                        logicalWidth: snap.logicalWidth,
                        logicalHeight: snap.logicalHeight,
                        physicalWidth: snap.physicalWidth,
                        physicalHeight: snap.physicalHeight,
                        hiDPI: snap.hiDPI,
                        refreshRate: snap.refreshRate,
                        appName: snap.appName,
                        powerAssertionActive: snap.powerAssertionActive,
                        isStandby: snap.isStandby,
                        scaleMode: snap.scaleMode,
                        availableScaleModes: snap.availableScaleModes,
                        sunshineRestartHint: snap.sunshineRestartHint,
                        displayGeneration: snap.displayGeneration,
                        displayCreatedAt: snap.displayCreatedAt,
                        sessionEpoch: snap.sessionEpoch,
                        isStreamingSession: true,
                        sessionOrigin: snap.sessionOrigin
                    )
                    : snap
                stateLock.unlock()
            }
            guard virtualDisplayCreationAllowed() else {
                logger.warn(
                    "virtual_display.session_start_blocked_trial_expired",
                    "Blocked virtual display creation because 7-day trial has expired."
                )
                return .error(IPCErrorResponse(
                    code: .licenseProRequired,
                    message: SunDeckL10n.t(
                        "Your 7-day trial has ended and virtual display creation is paused. Activate a lifetime license key to resume immediately, or restore your original Sunshine config anytime.",
                        zh: "7 天试用已结束，已暂停创建虚拟屏。导入永久授权码可立即恢复，或随时还原 Sunshine 原配置。"
                    ),
                    retryable: false
                ))
            }
            sessionEpoch &+= 1
            let effectiveMode: ScaleMode
            let effectiveClientSize: (width: Int, height: Int, fps: Int)
            let plan: VirtualDisplayPlan
            if dynamicHiDPIAllowed() {
                effectiveMode = request.scaleMode ?? .auto
                effectiveClientSize = (request.clientWidth, request.clientHeight, request.clientFPS)
                plan = HiDPICalculator.calculatePlan(
                    clientWidth: request.clientWidth,
                    clientHeight: request.clientHeight,
                    clientFPS: request.clientFPS,
                    scaleMode: effectiveMode
                )
            } else {
                // Free strict-gate fallback: fixed 1080p 1x without dynamic HiDPI.
                effectiveMode = .native1x
                effectiveClientSize = (1920, 1080, request.clientFPS)
                plan = HiDPICalculator.calculatePlan(
                    clientWidth: 1920,
                    clientHeight: 1080,
                    clientFPS: request.clientFPS,
                    scaleMode: .native1x
                )
            }

            var replacedDisplayID: CGDirectDisplayID?

            // Fast in-place path: preserve existing displayID & OpenGL display mask for Sunshine stability.
            if let existing = activeDisplay,
               existing.maxPixelsWide >= plan.maxPixelsWide,
               existing.maxPixelsHigh >= plan.maxPixelsHigh {
                if topologySnapshot == nil {
                    topologySnapshot = driver.captureTopologySnapshot(excluding: existing.displayID)
                }

                if !driver.isDisplayOnline(existing.displayID) {
                    logger.warn(
                        "virtual_display.stale_handle_detected",
                        "Existing virtual display handle is offline in WindowServer (possibly disabled externally); recreating immediately.",
                        fields: ["previous_display_id": .int(Int(existing.displayID))]
                    )
                    replacedDisplayID = existing.displayID
                    watchdog.stopMonitoring()
                    existing.invalidate()
                    activeDisplay = nil
                    activeAppliedMode = nil
                    isStreamingSession = false
                } else {
                    do {
                        let applied = try existing.applyPlanInPlace(plan, true)
                        activeAppliedMode = applied
                        activeAppName = request.appName
                        activeSessionClientSize = effectiveClientSize
                        activeScaleMode = effectiveMode
                        isStreamingSession = true
                        activeSessionOrigin = origin

                        let assertionActive = powerManager.acquireSessionAssertions(
                            reason: "SunDeck Remote Streaming Session (\(request.appName))"
                        )
                        configureWatchdogLocked(enabled: enableWatchdog)

                        logger.info(
                            "virtual_display.reconfigured_in_place",
                            "Reconfigured persistent virtual display in place and activated as main display.",
                            fields: [
                                "display_id": .int(Int(existing.displayID)),
                                "display_generation": .int(Int(displayGeneration)),
                                "session_epoch": .int(Int(sessionEpoch)),
                                "logical_width": .int(applied.logicalWidth),
                                "logical_height": .int(applied.logicalHeight),
                                "hidpi": .bool(applied.hiDPI),
                                "refresh_rate": .int(applied.refreshRate),
                                "app_name": .string(request.appName),
                                "watchdog_enabled": .bool(enableWatchdog),
                                "power_assertion_active": .bool(assertionActive)
                            ]
                        )

                        notifyStateLocked()
                        emitLifecycleEventLocked(
                            kind: .reconfiguredInPlace,
                            reason: "session_start",
                            allowAutoSunshineSync: false
                        )

                        return .sessionStart(
                            SessionStartResponse(
                                displayId: Int(existing.displayID),
                                appliedLogicalWidth: applied.logicalWidth,
                                appliedLogicalHeight: applied.logicalHeight,
                                hidpi: applied.hiDPI,
                                appliedRefreshRate: applied.refreshRate,
                                powerAssertionActive: assertionActive,
                                requestId: request.requestId
                            )
                        )
                    } catch {
                        logger.warn(
                            "virtual_display.reconfigure_fallback",
                            "In-place virtual display reconfiguration failed; recreating handle: \(error.localizedDescription)"
                        )
                        replacedDisplayID = existing.displayID
                        watchdog.stopMonitoring()
                        existing.invalidate()
                        activeDisplay = nil
                        activeAppliedMode = nil
                        isStreamingSession = false
                    }
                }
            }

            if topologySnapshot == nil {
                topologySnapshot = driver.captureTopologySnapshot(excluding: activeDisplay?.displayID)
            }
            if let existing = activeDisplay {
                replacedDisplayID = existing.displayID
                watchdog.stopMonitoring()
                existing.invalidate()
                activeDisplay = nil
                activeAppliedMode = nil
                isStreamingSession = false
            }

            let backingCanvas: (width: Int, height: Int)? = persistentStandby
                ? (
                    width: max(Self.persistentCanvasSize.width, plan.maxPixelsWide),
                    height: max(Self.persistentCanvasSize.height, plan.maxPixelsHigh)
                )
                : nil

            let candidateGeneration = displayGeneration + 1
            do {
                let created = try driver.createAndActivateDisplay(
                    plan: plan,
                    backingCanvasSize: backingCanvas,
                    makeMain: true
                ) { [weak self] terminatedID in
                    self?.handleSystemTermination(displayID: terminatedID, generation: candidateGeneration)
                }
                displayGeneration = candidateGeneration
                displayCreatedAt = clock()
                activeDisplay = created
                activeAppliedMode = AppliedDisplayMode(
                    logicalWidth: created.appliedLogicalWidth,
                    logicalHeight: created.appliedLogicalHeight,
                    pixelWidth: created.appliedLogicalWidth * (created.hiDPI ? 2 : 1),
                    pixelHeight: created.appliedLogicalHeight * (created.hiDPI ? 2 : 1),
                    hiDPI: created.hiDPI,
                    refreshRate: created.appliedRefreshRate
                )
                activeAppName = request.appName
                activeSessionClientSize = effectiveClientSize
                activeScaleMode = effectiveMode
                isStreamingSession = true
                activeSessionOrigin = origin

                if persistentStandby, let previousID = replacedDisplayID {
                    let hint = previousID != created.displayID
                        ? "Display ID changed (#\(previousID) → #\(created.displayID)); restart Sunshine if capture or mouse input stalls."
                        : "Virtual display was recreated (#\(created.displayID), gen \(displayGeneration)); restart Sunshine if capture or mouse input stalls."
                    sunshineRestartHint = hint
                    logger.warn(
                        "virtual_display.display_id_changed",
                        hint,
                        fields: [
                            "previous_display_id": .int(Int(previousID)),
                            "new_display_id": .int(Int(created.displayID)),
                            "display_generation": .int(Int(displayGeneration)),
                            "sunshine_restart_recommended": .bool(true)
                        ]
                    )
                }

                let assertionActive = powerManager.acquireSessionAssertions(
                    reason: "SunDeck Remote Streaming Session (\(request.appName))"
                )
                configureWatchdogLocked(enabled: enableWatchdog)

                logger.info(
                    "virtual_display.created",
                    "Virtual display created and activated as main display.",
                    fields: [
                        "display_id": .int(Int(created.displayID)),
                        "display_generation": .int(Int(displayGeneration)),
                        "session_epoch": .int(Int(sessionEpoch)),
                        "logical_width": .int(created.appliedLogicalWidth),
                        "logical_height": .int(created.appliedLogicalHeight),
                        "hidpi": .bool(created.hiDPI),
                        "refresh_rate": .int(created.appliedRefreshRate),
                        "app_name": .string(request.appName),
                        "watchdog_enabled": .bool(enableWatchdog),
                        "power_assertion_active": .bool(assertionActive)
                    ]
                )

                notifyStateLocked()
                emitLifecycleEventLocked(
                    kind: .created,
                    reason: replacedDisplayID != nil ? "session_start_recreated" : "session_start",
                    allowAutoSunshineSync: false
                )

                return .sessionStart(
                    SessionStartResponse(
                        displayId: Int(created.displayID),
                        appliedLogicalWidth: created.appliedLogicalWidth,
                        appliedLogicalHeight: created.appliedLogicalHeight,
                        hidpi: created.hiDPI,
                        appliedRefreshRate: created.appliedRefreshRate,
                        powerAssertionActive: assertionActive,
                        requestId: request.requestId
                    )
                )
            } catch {
                _ = powerManager.releaseSessionAssertions(reason: "create_failed")
                driver.restoreTopologySnapshot(topologySnapshot, excludingVirtualDisplayID: nil)
                topologySnapshot = nil
                activeAppName = nil
                activeSessionClientSize = nil
                activeScaleMode = .native1x
                isStreamingSession = false
                activeSessionOrigin = nil
                notifyStateLocked()
                emitLifecycleEventLocked(
                    kind: .createFailed,
                    reason: "session_start_create_failed",
                    allowAutoSunshineSync: false
                )

                logger.error(
                    "virtual_display.create_failed",
                    "Failed to create virtual display: \(error.localizedDescription)"
                )

                return .error(
                    IPCErrorResponse(
                        code: .ipcDisplayCreateFailed,
                        message: "Failed to create virtual display: \(error.localizedDescription)",
                        retryable: true
                    )
                )
            }
        }
    }

    public func sessionStop(_ request: SessionStopRequest) -> IPCResponse {
        sessionStop(request, expectedSessionEpoch: nil)
    }

    public func sessionStop(_ request: SessionStopRequest, expectedSessionEpoch: UInt64?) -> IPCResponse {
        queue.sync {
            if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
                logger.info(
                    "watchdog.stale_timeout_ignored",
                    "Ignored stale watchdog sessionStop because sessionEpoch changed.",
                    fields: [
                        "expected_session_epoch": .int(Int(expectedSessionEpoch)),
                        "current_session_epoch": .int(Int(sessionEpoch))
                    ]
                )
                return .sessionStop(
                    SessionStopResponse(
                        destroyedDisplayId: nil,
                        powerAssertionReleased: false,
                        requestId: request.requestId
                    )
                )
            }
            watchdog.stopMonitoring()
            let stopReason = request.reason ?? "sunshine_undo"

            if persistentStandby, let existing = activeDisplay {
                let snapshotToRestore = topologySnapshot
                topologySnapshot = nil
                let restoredOtherMain: Bool
                if let snapshotToRestore {
                    restoredOtherMain = driver.restoreTopologySnapshot(
                        snapshotToRestore,
                        excludingVirtualDisplayID: existing.displayID,
                        waitForVirtualDisplayOffline: false
                    )
                } else {
                    restoredOtherMain = false
                }

                let stayMain = !restoredOtherMain
                var standbyReverted = false
                do {
                    let applied = try existing.applyPlanInPlace(Self.standbyPlan, stayMain)
                    activeAppliedMode = applied
                    standbyReverted = true
                } catch {
                    logger.warn(
                        "virtual_display.standby_revert_failed",
                        "Failed switching persistent display back to standby mode; clearing stale handle: \(error.localizedDescription)",
                        fields: ["display_id": .int(Int(existing.displayID))]
                    )
                    existing.invalidate()
                    activeDisplay = nil
                    activeAppliedMode = nil
                }

                activeAppName = nil
                activeSessionClientSize = nil
                activeScaleMode = .native1x
                isStreamingSession = false
                activeSessionOrigin = nil
                sessionEpoch &+= 1
                let released = powerManager.releaseSessionAssertions(reason: stopReason)

                if standbyReverted {
                    logger.info(
                        "virtual_display.returned_to_standby",
                        "Streaming session stopped; persistent virtual display returned to standby.",
                        fields: [
                            "display_id": .int(Int(existing.displayID)),
                            "display_generation": .int(Int(displayGeneration)),
                            "session_epoch": .int(Int(sessionEpoch)),
                            "stay_main": .bool(stayMain),
                            "reason": request.reason.map { .string($0) } ?? .null,
                            "power_assertion_released": .bool(released)
                        ]
                    )
                }

                notifyStateLocked()
                emitLifecycleEventLocked(
                    kind: standbyReverted ? .stoppedToStandby : .clearedAfterRevertFailure,
                    reason: stopReason,
                    allowAutoSunshineSync: false
                )

                return .sessionStop(
                    SessionStopResponse(
                        destroyedDisplayId: standbyReverted ? nil : Int(existing.displayID),
                        powerAssertionReleased: released,
                        requestId: request.requestId
                    )
                )
            }

            sessionEpoch &+= 1
            let released = powerManager.releaseSessionAssertions(reason: stopReason)
            let destroyedID = destroyVirtualDisplayLocked(reason: stopReason, emitResetKind: false)
            emitLifecycleEventLocked(
                kind: .stoppedToStandby,
                reason: stopReason,
                allowAutoSunshineSync: false
            )
            return .sessionStop(
                SessionStopResponse(
                    destroyedDisplayId: destroyedID,
                    powerAssertionReleased: released,
                    requestId: request.requestId
                )
            )
        }
    }

    public func status(_ request: StatusRequest) -> IPCResponse {
        let snap = currentState()
        let uptime = max(0, Int(Date().timeIntervalSince(startTime)))
        return .status(
            StatusResponse(
                activeDisplayId: snap.activeDisplayId,
                powerAssertionActive: powerManager.isAnyAssertionActive,
                companionVersion: SunDeckVersion.current,
                uptimeSeconds: uptime,
                requestId: request.requestId
            )
        )
    }

    public func applyScaleMode(_ mode: ScaleMode) -> Result<VirtualDisplayStateSnapshot, IPCErrorResponse> {
        queue.sync {
            guard isStreamingSession,
                  let existing = activeDisplay,
                  let clientSize = activeSessionClientSize else {
                return .failure(IPCErrorResponse(
                    code: .controlDisplayNotActive,
                    message: "No active streaming virtual display; dynamic scaling requires an active remote session.",
                    retryable: true
                ))
            }

            if !dynamicHiDPIAllowed() && mode != .native1x {
                return .failure(IPCErrorResponse(
                    code: .licenseProRequired,
                    message: "Dynamic HiDPI scaling requires an active SunDeck Pro license when strict licensing is enforced.",
                    retryable: false,
                    details: [
                        "field": .string("display_scale_mode"),
                        "requested_value": .string(mode.rawValue),
                        "required_tier": .string("pro")
                    ]
                ))
            }

            guard driver.isDisplayOnline(existing.displayID) else {
                return .failure(IPCErrorResponse(
                    code: .controlDisplayNotActive,
                    message: "Active virtual display is offline in WindowServer.",
                    retryable: true
                ))
            }

            let plan = HiDPICalculator.calculatePlan(
                clientWidth: clientSize.width,
                clientHeight: clientSize.height,
                clientFPS: clientSize.fps,
                scaleMode: mode
            )

            guard existing.maxPixelsWide >= plan.maxPixelsWide,
                  existing.maxPixelsHigh >= plan.maxPixelsHigh else {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: "Requested scale mode exceeds active virtual display backing canvas.",
                    retryable: false
                ))
            }

            do {
                let applied = try existing.applyPlanInPlace(plan, true)
                activeAppliedMode = applied
                activeScaleMode = mode

                logger.info(
                    "virtual_display.scale_mode_applied",
                    "Applied dynamic display scale mode in place.",
                    fields: [
                        "display_id": .int(Int(existing.displayID)),
                        "scale_mode": .string(mode.rawValue),
                        "logical_width": .int(applied.logicalWidth),
                        "logical_height": .int(applied.logicalHeight),
                        "hidpi": .bool(applied.hiDPI)
                    ]
                )

                notifyStateLocked()
                return .success(makeStateSnapshotLocked())
            } catch {
                logger.warn(
                    "virtual_display.scale_mode_failed",
                    "Failed to apply display scale mode in place: \(error.localizedDescription)",
                    fields: [
                        "display_id": .int(Int(existing.displayID)),
                        "scale_mode": .string(mode.rawValue)
                    ]
                )
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: "Failed to apply display scale mode: \(error.localizedDescription)",
                    retryable: true
                ))
            }
        }
    }

    @discardableResult
    public func destroyVirtualDisplay(reason: String = "manual_destroy") -> Int? {
        queue.sync {
            destroyVirtualDisplayLocked(reason: reason, emitResetKind: reason != "app_shutdown")
        }
    }

    public func shutdown() {
        _ = destroyVirtualDisplay(reason: "app_shutdown")
        powerManager.releaseAll(reason: "app_shutdown")
        logger.flush()
    }

    @discardableResult
    private func destroyVirtualDisplayLocked(reason: String, emitResetKind: Bool) -> Int? {
        watchdog.stopMonitoring()
        _ = powerManager.releaseSessionAssertions(reason: reason)

        let destroyedID = activeDisplay.map { Int($0.displayID) }
        let rawID = activeDisplay?.displayID
        if let current = activeDisplay {
            current.invalidate()
            activeDisplay = nil
        }
        activeAppliedMode = nil
        activeAppName = nil
        activeSessionClientSize = nil
        activeScaleMode = .native1x
        isStreamingSession = false
        activeSessionOrigin = nil
        displayCreatedAt = nil
        sunshineRestartHint = nil

        let snapshotToRestore = topologySnapshot
        topologySnapshot = nil
        driver.restoreTopologySnapshot(
            snapshotToRestore,
            excludingVirtualDisplayID: rawID,
            waitForVirtualDisplayOffline: true
        )

        logger.info(
            "virtual_display.destroyed",
            "Virtual display session stopped.",
            fields: [
                "destroyed_display_id": destroyedID.map { .int($0) } ?? .null,
                "display_generation": .int(Int(displayGeneration)),
                "reason": .string(reason)
            ]
        )

        notifyStateLocked()
        if reason == "app_shutdown" {
            emitLifecycleEventLocked(
                kind: .destroyedForShutdown,
                reason: reason,
                allowAutoSunshineSync: false
            )
        } else if emitResetKind {
            emitLifecycleEventLocked(
                kind: .destroyedForReset,
                reason: reason,
                allowAutoSunshineSync: false
            )
        }
        return destroyedID
    }

    private func configureWatchdogLocked(enabled: Bool) {
        if enabled {
            let capturedEpoch = sessionEpoch
            watchdog.startMonitoring { [weak self] in
                guard let self else { return }
                _ = self.sessionStop(SessionStopRequest(reason: "watchdog_timeout"), expectedSessionEpoch: capturedEpoch)
            }
        } else {
            watchdog.stopMonitoring()
        }
    }

    private func handleSystemTermination(displayID: CGDirectDisplayID, generation: UInt64) {
        queue.async { [weak self] in
            guard let self,
                  self.displayGeneration == generation,
                  let current = self.activeDisplay,
                  current.displayID == displayID else {
                return
            }
            self.watchdog.stopMonitoring()
            _ = self.powerManager.releaseSessionAssertions(reason: "windowserver_termination")
            self.activeDisplay = nil
            self.activeAppliedMode = nil
            self.activeAppName = nil
            self.activeSessionClientSize = nil
            self.activeScaleMode = .native1x
            self.isStreamingSession = false
            self.activeSessionOrigin = nil
            self.displayCreatedAt = nil
            let snapshot = self.topologySnapshot
            self.topologySnapshot = nil
            self.driver.restoreTopologySnapshot(snapshot, excludingVirtualDisplayID: displayID)

            self.logger.warn(
                "virtual_display.terminated_by_system",
                "CGVirtualDisplay terminated unexpectedly by WindowServer.",
                fields: [
                    "display_id": .int(Int(displayID)),
                    "display_generation": .int(Int(generation))
                ]
            )
            self.notifyStateLocked()
            self.emitLifecycleEventLocked(
                kind: .terminatedBySystem,
                reason: "windowserver_termination",
                allowAutoSunshineSync: true
            )
        }
    }

    private func makeStateSnapshotLocked() -> VirtualDisplayStateSnapshot {
        guard let activeDisplay else {
            return VirtualDisplayStateSnapshot(
                activeDisplayId: nil,
                logicalWidth: nil,
                logicalHeight: nil,
                physicalWidth: nil,
                physicalHeight: nil,
                hiDPI: false,
                refreshRate: nil,
                appName: nil,
                powerAssertionActive: powerManager.isAnyAssertionActive,
                isStandby: false,
                scaleMode: .native1x,
                availableScaleModes: [],
                sunshineRestartHint: nil,
                displayGeneration: displayGeneration,
                displayCreatedAt: displayCreatedAt,
                sessionEpoch: sessionEpoch,
                isStreamingSession: false,
                sessionOrigin: nil
            )
        }
        let width = activeAppliedMode?.logicalWidth ?? activeDisplay.appliedLogicalWidth
        let height = activeAppliedMode?.logicalHeight ?? activeDisplay.appliedLogicalHeight
        let hidpi = activeAppliedMode?.hiDPI ?? activeDisplay.hiDPI
        let refresh = activeAppliedMode?.refreshRate ?? activeDisplay.appliedRefreshRate
        let standby = persistentStandby && !isStreamingSession
        let physWidth = activeAppliedMode?.pixelWidth ?? (width * (hidpi ? 2 : 1))
        let physHeight = activeAppliedMode?.pixelHeight ?? (height * (hidpi ? 2 : 1))
        let availableModes: [ScaleMode]
        if standby {
            availableModes = [.native1x]
        } else {
            let clientW = activeSessionClientSize?.width ?? physWidth
            let clientH = activeSessionClientSize?.height ?? physHeight
            availableModes = HiDPICalculator.availableScaleModes(
                clientWidth: clientW,
                clientHeight: clientH,
                dynamicHiDPIAllowed: dynamicHiDPIAllowed()
            )
        }
        return VirtualDisplayStateSnapshot(
            activeDisplayId: Int(activeDisplay.displayID),
            logicalWidth: width,
            logicalHeight: height,
            physicalWidth: physWidth,
            physicalHeight: physHeight,
            hiDPI: hidpi,
            refreshRate: refresh,
            appName: activeAppName,
            powerAssertionActive: powerManager.isAnyAssertionActive,
            isStandby: standby,
            scaleMode: standby ? .native1x : activeScaleMode,
            availableScaleModes: availableModes,
            sunshineRestartHint: sunshineRestartHint,
            displayGeneration: displayGeneration,
            displayCreatedAt: displayCreatedAt,
            sessionEpoch: sessionEpoch,
            isStreamingSession: isStreamingSession,
            sessionOrigin: activeSessionOrigin
        )
    }

    private func notifyStateLocked() {
        let snapshot = makeStateSnapshotLocked()
        stateLock.lock()
        if pendingSessionStarts > 0 {
            cachedSnapshot = VirtualDisplayStateSnapshot(
                activeDisplayId: snapshot.activeDisplayId,
                logicalWidth: snapshot.logicalWidth,
                logicalHeight: snapshot.logicalHeight,
                physicalWidth: snapshot.physicalWidth,
                physicalHeight: snapshot.physicalHeight,
                hiDPI: snapshot.hiDPI,
                refreshRate: snapshot.refreshRate,
                appName: snapshot.appName,
                powerAssertionActive: snapshot.powerAssertionActive,
                isStandby: snapshot.isStandby,
                scaleMode: snapshot.scaleMode,
                availableScaleModes: snapshot.availableScaleModes,
                sunshineRestartHint: snapshot.sunshineRestartHint,
                displayGeneration: snapshot.displayGeneration,
                displayCreatedAt: snapshot.displayCreatedAt,
                sessionEpoch: snapshot.sessionEpoch,
                isStreamingSession: true,
                sessionOrigin: snapshot.sessionOrigin
            )
        } else {
            cachedSnapshot = snapshot
        }
        stateLock.unlock()
        let callback = onStateChange
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }

    private func emitLifecycleEventLocked(
        kind: VirtualDisplayLifecycleEventKind,
        reason: String,
        allowAutoSunshineSync: Bool
    ) {
        let event = VirtualDisplayLifecycleEvent(
            kind: kind,
            displayGeneration: displayGeneration,
            displayID: activeDisplay.map { Int($0.displayID) },
            displayCreatedAt: displayCreatedAt,
            sessionEpoch: sessionEpoch,
            isStreamingSession: isStreamingSession,
            sessionOrigin: activeSessionOrigin,
            reason: reason,
            allowAutoSunshineSync: allowAutoSunshineSync
        )
        observersLock.lock()
        let observers = Array(lifecycleObservers.values)
        observersLock.unlock()
        guard !observers.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            for observer in observers {
                observer(event)
            }
        }
    }
}
