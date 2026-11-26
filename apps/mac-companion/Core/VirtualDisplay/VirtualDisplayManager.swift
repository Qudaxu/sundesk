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
    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot?
    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult
    func restoreTopologySnapshot(_ snapshot: DisplaySnapshot?, excludingVirtualDisplayID: CGDirectDisplayID?)
}

public extension VirtualDisplayDriver {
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
}

public final class LiveVirtualDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    private let topologyManager: DisplayTopologyManager
    private let terminationQueue = DispatchQueue(label: "com.sundeck.virtualdisplay.termination")

    public init(topologyManager: DisplayTopologyManager = DisplayTopologyManager()) {
        self.topologyManager = topologyManager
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

    public func restoreTopologySnapshot(_ snapshot: DisplaySnapshot?, excludingVirtualDisplayID: CGDirectDisplayID?) {
        topologyManager.restoreSnapshot(snapshot, excludingVirtualDisplayID: excludingVirtualDisplayID)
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

public struct VirtualDisplayStateSnapshot: Equatable, Sendable {
    public let activeDisplayId: Int?
    public let logicalWidth: Int?
    public let logicalHeight: Int?
    public let hiDPI: Bool
    public let refreshRate: Int?
    public let appName: String?
    public let powerAssertionActive: Bool
    public let isStandby: Bool

    public static let inactive = VirtualDisplayStateSnapshot(
        activeDisplayId: nil,
        logicalWidth: nil,
        logicalHeight: nil,
        hiDPI: false,
        refreshRate: nil,
        appName: nil,
        powerAssertionActive: false,
        isStandby: false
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
    private let logger: StructuredLogger
    private let startTime: Date
    private let queue = DispatchQueue(label: "com.sundeck.virtualdisplay.manager")

    private var activeDisplay: CreatedVirtualDisplayResult?
    private var activeAppliedMode: AppliedDisplayMode?
    private var activeAppName: String?
    private var isStreamingSession = false
    private var topologySnapshot: DisplaySnapshot?

    public var onStateChange: (@Sendable (VirtualDisplayStateSnapshot) -> Void)?

    public init(
        driver: VirtualDisplayDriver? = nil,
        watchdog: SunshineWatchdog? = nil,
        logger: StructuredLogger? = nil,
        startTime: Date = Date(),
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
        self.startTime = startTime
        if let persistentStandby {
            self.persistentStandby = persistentStandby
        } else {
            self.persistentStandby = environment["SUNDECK_PERSISTENT_DISPLAY"] != "0"
        }
    }

    public func currentState() -> VirtualDisplayStateSnapshot {
        queue.sync {
            makeStateSnapshotLocked()
        }
    }

    public func ensureStandbyDisplay() {
        queue.sync {
            guard persistentStandby, activeDisplay == nil else {
                return
            }

            let existingOtherDisplays = driver.captureTopologySnapshot(excluding: nil)
            let makeMain = (existingOtherDisplays == nil)

            do {
                let created = try driver.createAndActivateDisplay(
                    plan: Self.standbyPlan,
                    backingCanvasSize: Self.persistentCanvasSize,
                    makeMain: makeMain
                ) { [weak self] terminatedID in
                    self?.handleSystemTermination(displayID: terminatedID)
                }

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
                isStreamingSession = false
                topologySnapshot = nil

                logger.info(
                    "virtual_display.standby_ready",
                    "Persistent standby virtual display initialized.",
                    fields: [
                        "display_id": .int(Int(created.displayID)),
                        "logical_width": .int(created.appliedLogicalWidth),
                        "logical_height": .int(created.appliedLogicalHeight),
                        "max_pixels_wide": .int(created.maxPixelsWide),
                        "max_pixels_high": .int(created.maxPixelsHigh),
                        "main_display": .bool(makeMain)
                    ]
                )
                notifyStateLocked()
            } catch {
                logger.error(
                    "virtual_display.standby_failed",
                    "Failed to initialize standby virtual display: \(error.localizedDescription)"
                )
            }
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

    public func sessionStart(_ request: SessionStartRequest, enableWatchdog: Bool = true) -> IPCResponse {
        queue.sync {
            let plan = HiDPICalculator.calculatePlan(
                clientWidth: request.clientWidth,
                clientHeight: request.clientHeight,
                clientFPS: request.clientFPS,
                scaleMode: request.scaleMode
            )

            // Fast in-place path: preserve existing displayID & OpenGL display mask for Sunshine stability.
            if let existing = activeDisplay,
               existing.maxPixelsWide >= plan.maxPixelsWide,
               existing.maxPixelsHigh >= plan.maxPixelsHigh {
                if topologySnapshot == nil {
                    topologySnapshot = driver.captureTopologySnapshot(excluding: existing.displayID)
                }

                do {
                    let applied = try existing.applyPlanInPlace(plan, true)
                    activeAppliedMode = applied
                    activeAppName = request.appName
                    isStreamingSession = true

                    configureWatchdogLocked(enabled: enableWatchdog)

                    logger.info(
                        "virtual_display.reconfigured_in_place",
                        "Reconfigured persistent virtual display in place and activated as main display.",
                        fields: [
                            "display_id": .int(Int(existing.displayID)),
                            "logical_width": .int(applied.logicalWidth),
                            "logical_height": .int(applied.logicalHeight),
                            "hidpi": .bool(applied.hiDPI),
                            "refresh_rate": .int(applied.refreshRate),
                            "app_name": .string(request.appName),
                            "watchdog_enabled": .bool(enableWatchdog)
                        ]
                    )

                    notifyStateLocked()

                    return .sessionStart(
                        SessionStartResponse(
                            displayId: Int(existing.displayID),
                            appliedLogicalWidth: applied.logicalWidth,
                            appliedLogicalHeight: applied.logicalHeight,
                            hidpi: applied.hiDPI,
                            appliedRefreshRate: applied.refreshRate,
                            powerAssertionActive: false,
                            requestId: request.requestId
                        )
                    )
                } catch {
                    logger.warn(
                        "virtual_display.reconfigure_fallback",
                        "In-place virtual display reconfiguration failed; recreating handle: \(error.localizedDescription)"
                    )
                    watchdog.stopMonitoring()
                    existing.invalidate()
                    activeDisplay = nil
                    activeAppliedMode = nil
                    isStreamingSession = false
                }
            }

            if topologySnapshot == nil {
                topologySnapshot = driver.captureTopologySnapshot(excluding: activeDisplay?.displayID)
            }
            if let existing = activeDisplay {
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

            do {
                let created = try driver.createAndActivateDisplay(
                    plan: plan,
                    backingCanvasSize: backingCanvas,
                    makeMain: true
                ) { [weak self] terminatedID in
                    self?.handleSystemTermination(displayID: terminatedID)
                }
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
                isStreamingSession = true

                configureWatchdogLocked(enabled: enableWatchdog)

                logger.info(
                    "virtual_display.created",
                    "Virtual display created and activated as main display.",
                    fields: [
                        "display_id": .int(Int(created.displayID)),
                        "logical_width": .int(created.appliedLogicalWidth),
                        "logical_height": .int(created.appliedLogicalHeight),
                        "hidpi": .bool(created.hiDPI),
                        "refresh_rate": .int(created.appliedRefreshRate),
                        "app_name": .string(request.appName),
                        "watchdog_enabled": .bool(enableWatchdog)
                    ]
                )

                notifyStateLocked()

                return .sessionStart(
                    SessionStartResponse(
                        displayId: Int(created.displayID),
                        appliedLogicalWidth: created.appliedLogicalWidth,
                        appliedLogicalHeight: created.appliedLogicalHeight,
                        hidpi: created.hiDPI,
                        appliedRefreshRate: created.appliedRefreshRate,
                        powerAssertionActive: false,
                        requestId: request.requestId
                    )
                )
            } catch {
                driver.restoreTopologySnapshot(topologySnapshot, excludingVirtualDisplayID: nil)
                topologySnapshot = nil
                activeAppName = nil
                isStreamingSession = false
                notifyStateLocked()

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
        queue.sync {
            watchdog.stopMonitoring()

            if persistentStandby, let existing = activeDisplay {
                let snapshotToRestore = topologySnapshot
                topologySnapshot = nil
                if snapshotToRestore != nil {
                    driver.restoreTopologySnapshot(snapshotToRestore, excludingVirtualDisplayID: existing.displayID)
                }

                let stayMain = (snapshotToRestore == nil)
                do {
                    let applied = try existing.applyPlanInPlace(Self.standbyPlan, stayMain)
                    activeAppliedMode = applied
                } catch {
                    logger.warn(
                        "virtual_display.standby_revert_warning",
                        "Failed switching persistent display back to standby mode: \(error.localizedDescription)"
                    )
                }

                activeAppName = nil
                isStreamingSession = false

                logger.info(
                    "virtual_display.returned_to_standby",
                    "Streaming session stopped; persistent virtual display returned to standby.",
                    fields: [
                        "display_id": .int(Int(existing.displayID)),
                        "reason": request.reason.map { .string($0) } ?? .null
                    ]
                )

                notifyStateLocked()

                return .sessionStop(
                    SessionStopResponse(
                        destroyedDisplayId: nil,
                        powerAssertionReleased: false,
                        requestId: request.requestId
                    )
                )
            }

            let destroyedID = destroyVirtualDisplayLocked(reason: request.reason ?? "sunshine_undo")
            return .sessionStop(
                SessionStopResponse(
                    destroyedDisplayId: destroyedID,
                    powerAssertionReleased: false,
                    requestId: request.requestId
                )
            )
        }
    }

    public func status(_ request: StatusRequest) -> IPCResponse {
        queue.sync {
            let activeID = activeDisplay.map { Int($0.displayID) }
            let uptime = max(0, Int(Date().timeIntervalSince(startTime)))
            return .status(
                StatusResponse(
                    activeDisplayId: activeID,
                    powerAssertionActive: false,
                    companionVersion: SunDeckVersion.current,
                    uptimeSeconds: uptime,
                    requestId: request.requestId
                )
            )
        }
    }

    @discardableResult
    public func destroyVirtualDisplay(reason: String = "manual_destroy") -> Int? {
        queue.sync {
            destroyVirtualDisplayLocked(reason: reason)
        }
    }

    public func shutdown() {
        _ = destroyVirtualDisplay(reason: "app_shutdown")
        logger.flush()
    }

    @discardableResult
    private func destroyVirtualDisplayLocked(reason: String) -> Int? {
        watchdog.stopMonitoring()

        let destroyedID = activeDisplay.map { Int($0.displayID) }
        let rawID = activeDisplay?.displayID
        if let current = activeDisplay {
            current.invalidate()
            activeDisplay = nil
        }
        activeAppliedMode = nil
        activeAppName = nil
        isStreamingSession = false

        let snapshotToRestore = topologySnapshot
        topologySnapshot = nil
        driver.restoreTopologySnapshot(snapshotToRestore, excludingVirtualDisplayID: rawID)

        logger.info(
            "virtual_display.destroyed",
            "Virtual display session stopped.",
            fields: [
                "destroyed_display_id": destroyedID.map { .int($0) } ?? .null,
                "reason": .string(reason)
            ]
        )

        notifyStateLocked()
        return destroyedID
    }

    private func configureWatchdogLocked(enabled: Bool) {
        if enabled {
            watchdog.startMonitoring { [weak self] in
                _ = self?.sessionStop(SessionStopRequest(reason: "watchdog_timeout"))
            }
        } else {
            watchdog.stopMonitoring()
        }
    }

    private func handleSystemTermination(displayID: CGDirectDisplayID) {
        queue.async { [weak self] in
            guard let self, let current = self.activeDisplay, current.displayID == displayID else {
                return
            }
            self.watchdog.stopMonitoring()
            self.activeDisplay = nil
            self.activeAppliedMode = nil
            self.activeAppName = nil
            self.isStreamingSession = false
            let snapshot = self.topologySnapshot
            self.topologySnapshot = nil
            self.driver.restoreTopologySnapshot(snapshot, excludingVirtualDisplayID: displayID)

            self.logger.warn(
                "virtual_display.terminated_by_system",
                "CGVirtualDisplay terminated unexpectedly by WindowServer.",
                fields: ["display_id": .int(Int(displayID))]
            )
            self.notifyStateLocked()
        }
    }

    private func makeStateSnapshotLocked() -> VirtualDisplayStateSnapshot {
        guard let activeDisplay else {
            return .inactive
        }
        let width = activeAppliedMode?.logicalWidth ?? activeDisplay.appliedLogicalWidth
        let height = activeAppliedMode?.logicalHeight ?? activeDisplay.appliedLogicalHeight
        let hidpi = activeAppliedMode?.hiDPI ?? activeDisplay.hiDPI
        let refresh = activeAppliedMode?.refreshRate ?? activeDisplay.appliedRefreshRate
        return VirtualDisplayStateSnapshot(
            activeDisplayId: Int(activeDisplay.displayID),
            logicalWidth: width,
            logicalHeight: height,
            hiDPI: hidpi,
            refreshRate: refresh,
            appName: activeAppName,
            powerAssertionActive: false,
            isStandby: persistentStandby && !isStreamingSession
        )
    }

    private func notifyStateLocked() {
        let snapshot = makeStateSnapshotLocked()
        let callback = onStateChange
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }
}
