import AppKit
import Foundation

public enum DisplaySyncStatus: Equatable, Sendable {
    case ready(generation: UInt64, displayID: Int, createdAt: Date)
    case pausedByEntitlement
    case standbyDisabled
    case createFailed(reasonCode: String)
    case inactive
}

public enum DisplayAlignmentState: Equatable, Sendable {
    case aligned
    case sunshineOlderThanDisplay
    case sunshineNotRunning
    case notApplicable
    case unknown
}

public enum StreamSafetyState: Equatable, Sendable {
    case confirmedIdle(checkedAt: Date)
    case confirmedStreaming
    case unknown
}

public enum SunshineRestartStrategy: String, Equatable, Sendable {
    case restAPI
    case brewService
    case appBundleRelaunch
    case manualOnly
}

public enum SunshineOperationState: Equatable, Sendable {
    case idle
    case restarting(generation: UInt64, strategy: SunshineRestartStrategy)
    case restartUnverified(generation: UInt64, reasonCode: String)
    case restartFailed(generation: UInt64, reasonCode: String, requiresCredentials: Bool)
}

public struct CoordinationToken: Equatable, Sendable {
    public let displayGeneration: UInt64
    public let sessionEpoch: UInt64
    public let targetPID: Int32
    public let targetStartTime: Date

    public init(displayGeneration: UInt64, sessionEpoch: UInt64, targetPID: Int32, targetStartTime: Date) {
        self.displayGeneration = displayGeneration
        self.sessionEpoch = sessionEpoch
        self.targetPID = targetPID
        self.targetStartTime = targetStartTime
    }
}

public struct SunshineCoordinationSnapshot: Equatable, Sendable {
    public let displayStatus: DisplaySyncStatus
    public let sunshineInstance: SunshineProcessDiscoveryResult
    public let alignment: DisplayAlignmentState
    public let streamSafety: StreamSafetyState
    public let operationState: SunshineOperationState
    public let configOutputNameWarning: String?
    public let isDisabledForTesting: Bool

    public init(
        displayStatus: DisplaySyncStatus,
        sunshineInstance: SunshineProcessDiscoveryResult,
        alignment: DisplayAlignmentState,
        streamSafety: StreamSafetyState,
        operationState: SunshineOperationState,
        configOutputNameWarning: String? = nil,
        isDisabledForTesting: Bool = false
    ) {
        self.displayStatus = displayStatus
        self.sunshineInstance = sunshineInstance
        self.alignment = alignment
        self.streamSafety = streamSafety
        self.operationState = operationState
        self.configOutputNameWarning = configOutputNameWarning
        self.isDisabledForTesting = isDisabledForTesting
    }

    public static let initial = SunshineCoordinationSnapshot(
        displayStatus: .inactive,
        sunshineInstance: .unknown(reasonCode: "not_checked"),
        alignment: .unknown,
        streamSafety: .unknown,
        operationState: .idle,
        configOutputNameWarning: nil,
        isDisabledForTesting: false
    )

    public var needsAttention: Bool {
        if isDisabledForTesting { return false }
        if case .createFailed = displayStatus { return true }
        if case .ambiguous = sunshineInstance { return true }
        if case .unknown = sunshineInstance { return true }
        if case .restarting = operationState { return true }
        if case .restartUnverified = operationState { return true }
        if case .restartFailed = operationState { return true }
        if alignment == .sunshineOlderThanDisplay { return true }
        return false
    }
}

/// Hard-timeout command runner that guarantees return within `timeout` seconds
/// without blocking indefinitely on `waitUntilExit()` or open pipe descriptors.
public enum BoundedCommandRunner {
    public enum Outcome: Equatable, Sendable {
        case exited(code: Int32)
        case timedOut
        case failedToLaunch
    }

    public static func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval = 10.0
    ) async -> Outcome {
        await withCheckedContinuation { continuation in
            final class OnceFlag: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !done else { return false }
                    done = true
                    return true
                }
            }
            let flag = OnceFlag()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice

            let resumeOnce: @Sendable (Outcome) -> Void = { outcome in
                if flag.claim() {
                    continuation.resume(returning: outcome)
                }
            }

            let timeoutItem = DispatchWorkItem {
                guard flag.claim() else { return }
                if process.isRunning {
                    process.terminate()
                }
                continuation.resume(returning: .timedOut)
            }

            process.terminationHandler = { proc in
                timeoutItem.cancel()
                resumeOnce(.exited(code: proc.terminationStatus))
            }

            do {
                try process.run()
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + max(0.2, timeout),
                    execute: timeoutItem
                )
            } catch {
                timeoutItem.cancel()
                resumeOnce(.failedToLaunch)
            }
        }
    }
}

public protocol SunshineLifecycleActions: Sendable {
    func hasSavedCredentials() -> Bool
    func hasBrewLaunchAgent() -> Bool
    func discoverSunshine() -> SunshineProcessDiscoveryResult
    func queryIdleSafety() async -> SunshineActivityState
    func probeAuthState() async -> SunshineAuthProbeState
    func restartViaREST(
        minimumStartTime: Date,
        timeoutSeconds: TimeInterval,
        expectedTarget: (pid: Int32, startTime: Date)?,
        preSendGuard: (@Sendable () -> Bool)?
    ) async -> Result<SunshineRestartOutcome, IPCErrorResponse>
    func restartViaBrewService(timeoutSeconds: TimeInterval) async -> BoundedCommandRunner.Outcome
    func terminateAppBundle(chainPIDs: [Int32], activePID: Int32, timeoutSeconds: TimeInterval) async -> Bool
    func launchAppBundle(bundleURL: URL) async -> Bool
    func launchSunshineViaConfigManager() async -> Bool
    func readConfigOutputName() -> String?
}

public extension SunshineLifecycleActions {
    func restartViaREST(
        minimumStartTime: Date,
        timeoutSeconds: TimeInterval,
        expectedTarget: (pid: Int32, startTime: Date)?
    ) async -> Result<SunshineRestartOutcome, IPCErrorResponse> {
        await restartViaREST(minimumStartTime: minimumStartTime, timeoutSeconds: timeoutSeconds, expectedTarget: expectedTarget, preSendGuard: nil)
    }

    func restartViaREST(
        minimumStartTime: Date,
        timeoutSeconds: TimeInterval
    ) async -> Result<SunshineRestartOutcome, IPCErrorResponse> {
        await restartViaREST(minimumStartTime: minimumStartTime, timeoutSeconds: timeoutSeconds, expectedTarget: nil, preSendGuard: nil)
    }

    func launchSunshineViaConfigManager() async -> Bool {
        await launchAppBundle(bundleURL: URL(fileURLWithPath: "/Applications/Sunshine.app"))
    }
}

public final class DefaultSunshineLifecycleActions: SunshineLifecycleActions, @unchecked Sendable {
    private let apiClient: SunshineAPIClient
    private let configManager: SunshineConfigManager
    private let endpointResolver: SunshineEndpointResolving?
    private let brewLaunchAgentURL: URL

    public init(
        apiClient: SunshineAPIClient,
        configManager: SunshineConfigManager,
        endpointResolver: SunshineEndpointResolving? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.apiClient = apiClient
        self.configManager = configManager
        self.endpointResolver = endpointResolver
        self.brewLaunchAgentURL = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("homebrew.mxcl.sunshine.plist", isDirectory: false)
    }

    public func hasSavedCredentials() -> Bool {
        apiClient.hasSavedCredentials()
    }

    public func hasBrewLaunchAgent() -> Bool {
        FileManager.default.fileExists(atPath: brewLaunchAgentURL.path)
    }

    public func discoverSunshine() -> SunshineProcessDiscoveryResult {
        let port = configManager.auditCurrentConfig().configuredPort
        let expectedWeb: UInt16? = port.flatMap { (1...65534).contains($0) ? UInt16($0 + 1) : nil } ?? DefaultSunshineEndpointResolver.defaultWebPort
        return SystemDiagnostics.discoverSunshineProcesses(expectedWebPort: expectedWeb)
    }

    public func queryIdleSafety() async -> SunshineActivityState {
        await apiClient.queryIdleSafety()
    }

    public func probeAuthState() async -> SunshineAuthProbeState {
        await apiClient.probeAuthState()
    }

    public func restartViaREST(
        minimumStartTime: Date,
        timeoutSeconds: TimeInterval,
        expectedTarget: (pid: Int32, startTime: Date)?,
        preSendGuard: (@Sendable () -> Bool)?
    ) async -> Result<SunshineRestartOutcome, IPCErrorResponse> {
        await apiClient.restartSunshineAndVerify(
            minimumStartTime: minimumStartTime,
            timeoutSeconds: timeoutSeconds,
            expectedTarget: expectedTarget,
            preSendGuard: preSendGuard
        )
    }

    public func restartViaBrewService(timeoutSeconds: TimeInterval) async -> BoundedCommandRunner.Outcome {
        let brewPath = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        guard let brewPath else {
            return .failedToLaunch
        }
        return await BoundedCommandRunner.run(
            executablePath: brewPath,
            arguments: ["services", "restart", "sunshine"],
            timeout: timeoutSeconds
        )
    }

    public func terminateAppBundle(
        chainPIDs: [Int32],
        activePID: Int32,
        timeoutSeconds: TimeInterval
    ) async -> Bool {
        // Terminate active leaf first, then any remaining ancestor PIDs in the same lineage.
        var orderedPIDs = [activePID]
        for pid in chainPIDs.reversed() where pid != activePID {
            orderedPIDs.append(pid)
        }
        for pid in orderedPIDs {
            if let app = NSRunningApplication(processIdentifier: pid) {
                _ = app.terminate()
            } else {
                _ = Darwin.kill(pid, SIGTERM)
            }
        }
        let deadline = Date().addingTimeInterval(max(0.5, timeoutSeconds))
        while Date() < deadline {
            let stillAlive = orderedPIDs.contains { Darwin.kill($0, 0) == 0 }
            if !stillAlive {
                return true
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return !orderedPIDs.contains { Darwin.kill($0, 0) == 0 }
    }

    public func launchAppBundle(bundleURL: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }

    public func launchSunshineViaConfigManager() async -> Bool {
        await configManager.launchSunshineIfNeeded()
    }

    public func readConfigOutputName() -> String? {
        if let resolver = endpointResolver,
           case .verified(_, _, _, let verifiedConfigURL) = resolver.resolveVerifiedEndpoint(),
           case .success(let map) = SunshineConfigManager.parseConfigFile(at: verifiedConfigURL) {
            let trimmed = map["output_name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return configManager.auditCurrentConfig().outputName
    }
}

/// Centralizes macOS virtual-display ↔ Sunshine startup-order detection and safe single-strategy restarts.
/// Strictly complies with GPL-3.0 process-boundary isolation and fail-closed stream safety.
public final class SunshineLifecycleCoordinator: @unchecked Sendable {
    public static let defaultMinimumAutoRestartInterval: TimeInterval = 30.0
    public static let defaultStandbyRetryDelays: [TimeInterval] = [1.0, 2.0, 4.0]
    public static let defaultVerifyTimeoutSeconds: TimeInterval = 10.0

    private let displayManager: VirtualDisplayManager
    private let actions: SunshineLifecycleActions
    private let logger: StructuredLogger
    private let allowAutoRestartWhenUnknownProvider: @Sendable () -> Bool
    private let clock: @Sendable () -> Date
    private let uptimeProvider: @Sendable () -> TimeInterval
    private let sleepSeconds: @Sendable (TimeInterval) async -> Void
    private let minimumAutoRestartInterval: TimeInterval
    private let standbyRetryDelays: [TimeInterval]
    private let verifyTimeoutSeconds: TimeInterval
    private let wakeGraceChecks: Int
    private let wakeGraceInterval: TimeInterval
    private let appBundleURL: URL
    public let isDisabledForTesting: Bool

    private let lock = NSLock()
    private var snapshot: SunshineCoordinationSnapshot = .initial
    private var isOperationInFlight = false
    private var attemptedAutoGenerations = Set<UInt64>()
    private var lastAutoRestartUptime: TimeInterval?
    private var lastConfirmedStreamingAt: Date?
    private var lastConfirmedIdleAt: Date?
    private var lastRestartRequestedAt: Date?
    private var latestObservedDisplayGeneration: UInt64 = 0
    private var phaseBRecoverySemaphore: DispatchSemaphore?
    private var observerToken: UUID?
    private var backgroundPollTimer: DispatchSourceTimer?
    private var standbyRetryTask: Task<Void, Never>?
    private var wakeCheckTask: Task<Void, Never>?
    private var isShuttingDown = false

    public var onSnapshotChange: (@Sendable (SunshineCoordinationSnapshot) -> Void)?

    public init(
        displayManager: VirtualDisplayManager,
        actions: SunshineLifecycleActions,
        logger: StructuredLogger,
        allowAutoRestartWhenUnknownProvider: @escaping @Sendable () -> Bool = {
            SunDeckMacPreferences.allowAutoRestartWhenStreamUnknown()
        },
        clock: @escaping @Sendable () -> Date = { Date() },
        uptimeProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleepSeconds: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            let ns = UInt64(max(0, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
        },
        minimumAutoRestartInterval: TimeInterval = SunshineLifecycleCoordinator.defaultMinimumAutoRestartInterval,
        standbyRetryDelays: [TimeInterval] = SunshineLifecycleCoordinator.defaultStandbyRetryDelays,
        verifyTimeoutSeconds: TimeInterval = SunshineLifecycleCoordinator.defaultVerifyTimeoutSeconds,
        wakeGraceChecks: Int = 3,
        wakeGraceInterval: TimeInterval = 1.0,
        appBundleURL: URL = URL(fileURLWithPath: "/Applications/Sunshine.app"),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.displayManager = displayManager
        self.actions = actions
        self.logger = logger
        self.allowAutoRestartWhenUnknownProvider = allowAutoRestartWhenUnknownProvider
        self.clock = clock
        self.uptimeProvider = uptimeProvider
        self.sleepSeconds = sleepSeconds
        self.minimumAutoRestartInterval = minimumAutoRestartInterval
        self.standbyRetryDelays = standbyRetryDelays
        self.verifyTimeoutSeconds = verifyTimeoutSeconds
        self.wakeGraceChecks = max(1, wakeGraceChecks)
        self.wakeGraceInterval = max(0, wakeGraceInterval)
        self.appBundleURL = appBundleURL
        self.isDisabledForTesting = (environment["SUNDECK_PERSISTENT_DISPLAY"] == "0")
            || (environment["SUNDECK_DISABLE_SUNSHINE_COORDINATION"] == "1")

        if isDisabledForTesting {
            snapshot = SunshineCoordinationSnapshot(
                displayStatus: .standbyDisabled,
                sunshineInstance: .unknown(reasonCode: "disabled_for_testing"),
                alignment: .notApplicable,
                streamSafety: .unknown,
                operationState: .idle,
                configOutputNameWarning: nil,
                isDisabledForTesting: true
            )
            return
        }

        observerToken = displayManager.addLifecycleObserver { [weak self] event in
            self?.handleLifecycleEvent(event)
        }
    }

    deinit {
        stop()
    }

    public func currentSnapshot() -> SunshineCoordinationSnapshot {
        lock.lock()
        let copy = snapshot
        lock.unlock()
        return copy
    }

    public func startPeriodicChecks(intervalSeconds: TimeInterval = 30.0) {
        guard !isDisabledForTesting else { return }
        lock.lock()
        backgroundPollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let clamped = max(1.0, intervalSeconds)
        timer.schedule(deadline: .now() + clamped, repeating: clamped)
        timer.setEventHandler { [weak self] in
            Task { [weak self] in
                await self?.recheckNow(allowAutoRestart: false)
            }
        }
        backgroundPollTimer = timer
        lock.unlock()
        timer.resume()
    }

    public func stop(waitForRecoverySeconds: TimeInterval = 5.0) {
        let pendingSemaphore: DispatchSemaphore? = withLock {
            isShuttingDown = true
            backgroundPollTimer?.cancel()
            backgroundPollTimer = nil
            standbyRetryTask?.cancel()
            standbyRetryTask = nil
            wakeCheckTask?.cancel()
            wakeCheckTask = nil
            let token = observerToken
            observerToken = nil
            if let token {
                displayManager.removeLifecycleObserver(token)
            }
            return phaseBRecoverySemaphore
        }
        if let pendingSemaphore {
            logger.info("sunshine_sync.awaiting_phase_b_recovery", "Waiting for in-flight Phase B Sunshine recovery before exiting.")
            _ = pendingSemaphore.wait(timeout: .now() + max(0.5, waitForRecoverySeconds))
        }
    }

    // MARK: - Strategy Selection (Option A, single strategy, zero automatic fallback chain)

    public static func selectStrategy(
        for instance: SunshineProcessInfo,
        hasCredentials: Bool,
        hasBrewLaunchAgent: Bool
    ) -> SunshineRestartStrategy {
        if hasCredentials {
            return .restAPI
        }
        if instance.installKind == .homebrew && hasBrewLaunchAgent {
            return .brewService
        }
        if instance.installKind == .appBundle {
            return .appBundleRelaunch
        }
        return .manualOnly
    }

    public static func evaluateAlignment(
        displayStatus: DisplaySyncStatus,
        instance: SunshineProcessDiscoveryResult
    ) -> DisplayAlignmentState {
        guard case .ready(_, _, let createdAt) = displayStatus else {
            return .notApplicable
        }
        switch instance {
        case .notRunning:
            return .sunshineNotRunning
        case .ambiguous, .unknown:
            return .unknown
        case .singleActive(let proc):
            return proc.startTime >= createdAt ? .aligned : .sunshineOlderThanDisplay
        }
    }

    // MARK: - Entrypoints

    public func handleAppLaunched() {
        guard !isDisabledForTesting else { return }
        lock.lock()
        standbyRetryTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            await self?.initializeStandbyWithRetry()
        }
        standbyRetryTask = task
        lock.unlock()
    }

    private func initializeStandbyWithRetry() async {
        let initialResult = displayManager.ensureStandbyDisplay(
            reason: "app_launch",
            allowAutoSunshineSync: true
        )
        if handleStandbyEnsureResult(initialResult) {
            return
        }
        for delay in standbyRetryDelays {
            if Task.isCancelled || isShuttingDownNow() {
                return
            }
            await sleepSeconds(delay)
            if Task.isCancelled || isShuttingDownNow() {
                return
            }
            let retryResult = displayManager.ensureStandbyDisplay(
                reason: "standby_retry",
                allowAutoSunshineSync: true
            )
            if handleStandbyEnsureResult(retryResult) {
                return
            }
        }
        updateSnapshot { current in
            SunshineCoordinationSnapshot(
                displayStatus: .createFailed(reasonCode: "standby_timeout"),
                sunshineInstance: current.sunshineInstance,
                alignment: .notApplicable,
                streamSafety: current.streamSafety,
                operationState: current.operationState,
                configOutputNameWarning: readOutputNameWarning(),
                isDisabledForTesting: false
            )
        }
    }

    private func handleStandbyEnsureResult(_ result: StandbyEnsureResult) -> Bool {
        switch result {
        case .created, .alreadyReady:
            return true
        case .blockedByEntitlement:
            updateSnapshot { current in
                SunshineCoordinationSnapshot(
                    displayStatus: .pausedByEntitlement,
                    sunshineInstance: current.sunshineInstance,
                    alignment: .notApplicable,
                    streamSafety: current.streamSafety,
                    operationState: .idle,
                    configOutputNameWarning: readOutputNameWarning(),
                    isDisabledForTesting: false
                )
            }
            return true
        case .standbyDisabled:
            updateSnapshot { current in
                SunshineCoordinationSnapshot(
                    displayStatus: .standbyDisabled,
                    sunshineInstance: current.sunshineInstance,
                    alignment: .notApplicable,
                    streamSafety: current.streamSafety,
                    operationState: .idle,
                    configOutputNameWarning: readOutputNameWarning(),
                    isDisabledForTesting: false
                )
            }
            return true
        case .failed:
            return false
        }
    }

    public func handleSystemWake() {
        guard !isDisabledForTesting else { return }
        lock.lock()
        wakeCheckTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            await self?.runWakeHealthCheck()
        }
        wakeCheckTask = task
        lock.unlock()
    }

    private func runWakeHealthCheck() async {
        // Grace period: never tear down a virtual display that is merely slow returning its mode on wake.
        for attempt in 0..<wakeGraceChecks {
            if Task.isCancelled || isShuttingDownNow() { return }
            let health = displayManager.currentDisplayHealthState()
            if health == .healthy {
                await recheckNow(allowAutoRestart: false)
                return
            }
            logger.info(
                "sunshine_sync.wake_health_pending",
                "Virtual display health not yet ready after wake; waiting before taking action.",
                fields: [
                    "attempt": .int(attempt + 1),
                    "health": .string(String(describing: health))
                ]
            )
            if attempt + 1 < wakeGraceChecks {
                await sleepSeconds(wakeGraceInterval)
            }
        }

        guard !Task.isCancelled && !isShuttingDownNow() else { return }
        let disp = displayManager.currentState()
        guard displayManager.isCreationAllowed() else {
            logger.info("sunshine_sync.wake_skip_entitlement", "Skipped wake display rebuild because virtual display creation is paused.")
            await recheckNow(allowAutoRestart: false)
            return
        }
        guard !disp.isStreamingSession else {
            logger.info("sunshine_sync.wake_skip_streaming", "Skipped automatic wake display rebuild while local session is active.")
            await recheckNow(allowAutoRestart: false)
            return
        }

        logger.warn("sunshine_sync.wake_rebuilding_display", "Virtual display remained unhealthy after wake grace window; rebuilding standby display.")
        let result = displayManager.resetAndRecreateStandbyDisplayIfUnhealthy(
            expectedGeneration: disp.displayGeneration,
            reason: "wake_unhealthy_recovery",
            allowAutoSunshineSync: true
        )
        if case .failed = result {
            updateSnapshot { current in
                SunshineCoordinationSnapshot(
                    displayStatus: .createFailed(reasonCode: "wake_rebuild_failed"),
                    sunshineInstance: current.sunshineInstance,
                    alignment: .notApplicable,
                    streamSafety: current.streamSafety,
                    operationState: current.operationState,
                    configOutputNameWarning: readOutputNameWarning(),
                    isDisabledForTesting: false
                )
            }
        }
    }

    public func handleLifecycleEvent(_ event: VirtualDisplayLifecycleEvent) {
        guard !isDisabledForTesting, !isShuttingDownNow() else { return }
        let isStaleEvent: Bool = withLock {
            if event.kind == .created && event.displayGeneration < latestObservedDisplayGeneration {
                return true
            }
            if event.displayGeneration > latestObservedDisplayGeneration {
                latestObservedDisplayGeneration = event.displayGeneration
            }
            return false
        }
        guard !isStaleEvent else {
            logger.info("sunshine_sync.stale_event_ignored", "Ignored stale virtual display lifecycle event.", fields: [
                "kind": .string(event.kind.rawValue),
                "event_generation": .int(Int(event.displayGeneration))
            ])
            return
        }

        switch event.kind {
        case .created:
            Task { [weak self] in
                guard let self else { return }
                let current = self.displayManager.currentState()
                // Only carry allowAutoSunshineSync forward if both generation AND sessionEpoch still match.
                let stillCurrent = (current.displayGeneration == event.displayGeneration
                    && current.sessionEpoch == event.sessionEpoch
                    && current.activeDisplayId != nil)
                await self.recheckNow(allowAutoRestart: stillCurrent && event.allowAutoSunshineSync)
            }
        case .reconfiguredInPlace:
            Task { [weak self] in
                await self?.recheckNow(allowAutoRestart: false)
            }
        case .stoppedToStandby:
            // Explicitly NEVER auto-restart Sunshine after session_stop (prevents stale Undo cutting new streams).
            Task { [weak self] in
                await self?.recheckNow(allowAutoRestart: false)
            }
        case .clearedAfterRevertFailure:
            // Rebuild standby asynchronously if permitted, with allowAutoSunshineSync = false!
            if displayManager.isCreationAllowed() {
                Task { [weak self] in
                    guard let self, !self.isShuttingDownNow() else { return }
                    _ = self.displayManager.ensureStandbyDisplay(
                        reason: "revert_failure_recovery",
                        allowAutoSunshineSync: false
                    )
                    await self.recheckNow(allowAutoRestart: false)
                }
            } else {
                Task { [weak self] in
                    await self?.recheckNow(allowAutoRestart: false)
                }
            }
        case .terminatedBySystem:
            if displayManager.isCreationAllowed() {
                Task { [weak self] in
                    guard let self, !self.isShuttingDownNow() else { return }
                    _ = self.displayManager.ensureStandbyDisplay(
                        reason: "system_termination_recovery",
                        allowAutoSunshineSync: event.allowAutoSunshineSync
                    )
                }
            } else {
                Task { [weak self] in
                    await self?.recheckNow(allowAutoRestart: false)
                }
            }
        case .destroyedForReset, .destroyedForShutdown:
            Task { [weak self] in
                await self?.recheckNow(allowAutoRestart: false)
            }
        case .createFailed:
            let current = displayManager.currentState()
            if current.activeDisplayId != nil || current.displayGeneration > event.displayGeneration {
                return
            }
            updateSnapshot { snap in
                SunshineCoordinationSnapshot(
                    displayStatus: .createFailed(reasonCode: event.reason),
                    sunshineInstance: snap.sunshineInstance,
                    alignment: .notApplicable,
                    streamSafety: snap.streamSafety,
                    operationState: snap.operationState,
                    configOutputNameWarning: readOutputNameWarning(),
                    isDisabledForTesting: false
                )
            }
        }
    }

    @discardableResult
    public func retryCreateStandbyDisplay() async -> StandbyEnsureResult {
        guard !isDisabledForTesting else { return .standbyDisabled }
        let res = displayManager.ensureStandbyDisplay(reason: "manual_retry", allowAutoSunshineSync: false)
        _ = handleStandbyEnsureResult(res)
        await recheckNow(allowAutoRestart: false)
        return res
    }

    @discardableResult
    public func resetVirtualDisplayAndSyncSunshine() async -> StandbyEnsureResult {
        guard !isDisabledForTesting else { return .standbyDisabled }
        guard displayManager.isCreationAllowed() else {
            return .blockedByEntitlement
        }
        let res = displayManager.resetAndRecreateStandbyDisplay(reason: "manual_reset", allowAutoSunshineSync: false)
        _ = handleStandbyEnsureResult(res)
        switch res {
        case .created, .alreadyReady:
            await requestManualRestart(forceEvenIfAligned: true)
        case .blockedByEntitlement, .standbyDisabled, .failed:
            break
        }
        return res
    }

    public func launchSunshineManually() async -> Bool {
        guard !isDisabledForTesting else { return false }
        let result = actions.discoverSunshine()
        if case .singleActive = result {
            await recheckNow(allowAutoRestart: false)
            return true
        }
        let ok = await actions.launchSunshineViaConfigManager()
        if ok {
            await sleepSeconds(1.0)
            await recheckNow(allowAutoRestart: false)
        }
        return ok
    }

    /// Safe automatic evaluation entrypoint (used by Onboarding automated steps so they respect confirmedIdle and shared cooldown).
    @discardableResult
    public func requestAutoRestartIfSafe(forceEvenIfAligned: Bool = false) async -> (snapshot: SunshineCoordinationSnapshot, didVerifyRestart: Bool) {
        guard !isDisabledForTesting else { return (currentSnapshot(), false) }
        await recheckNow(allowAutoRestart: false)
        let dispState = displayManager.currentState()
        let instance = actions.discoverSunshine()
        let gate: (gen: UInt64, createdAt: Date, epoch: UInt64, proc: SunshineProcessInfo)? = withLock {
            let displayStatus = computeDisplayStatusLocked(from: dispState)
            guard case .idle = snapshot.operationState,
                  !isOperationInFlight,
                  !isShuttingDown,
                  case .ready(let gen, _, let createdAt) = displayStatus,
                  case .singleActive(let proc) = instance else {
                return nil
            }
            let alignment = Self.evaluateAlignment(displayStatus: displayStatus, instance: instance)
            if !forceEvenIfAligned && alignment != .sunshineOlderThanDisplay {
                return nil
            }
            let nowUptime = uptimeProvider()
            let cooldownOK = lastAutoRestartUptime.map { (nowUptime - $0) >= minimumAutoRestartInterval } ?? true
            guard cooldownOK else { return nil }
            if !forceEvenIfAligned && attemptedAutoGenerations.contains(gen) {
                return nil
            }
            return (gen, createdAt, dispState.sessionEpoch, proc)
        }
        guard let target = gate else {
            return (currentSnapshot(), false)
        }
        let verified = await evaluateAndMaybeAutoRestart(
            generation: target.gen,
            createdAt: target.createdAt,
            sessionEpoch: target.epoch,
            process: target.proc,
            ignoreGenerationAttemptCap: forceEvenIfAligned
        )
        return (currentSnapshot(), verified)
    }

    /// Pure kernel-based alignment check by default (NEVER sends HTTP Basic Auth on background polls).
    public func recheckNow(
        allowAutoRestart: Bool = false,
        performAuthProbeOnUnverified: Bool = false
    ) async {
        guard !isDisabledForTesting else { return }

        let initialInstance = actions.discoverSunshine()
        let needsAuthCheckForUnverified: Bool = withLock {
            guard performAuthProbeOnUnverified else { return false }
            if case .restartUnverified = snapshot.operationState,
               case .singleActive(let proc) = initialInstance,
               let reqAt = lastRestartRequestedAt,
               proc.startTime >= reqAt.addingTimeInterval(-0.2) {
                return actions.hasSavedCredentials()
            }
            return false
        }
        let unverifiedAuthOK: Bool
        if needsAuthCheckForUnverified {
            unverifiedAuthOK = (await actions.probeAuthState()) == .authenticated
        } else {
            unverifiedAuthOK = !performAuthProbeOnUnverified
        }

        // Re-sample fresh display & process state AFTER any async await so stale state never overwrites newer state.
        let dispState = displayManager.currentState()
        let instance = actions.discoverSunshine()
        let outputWarning = readOutputNameWarning()

        let (updated, shouldAttemptAuto, autoTarget): (
            SunshineCoordinationSnapshot,
            Bool,
            (generation: UInt64, createdAt: Date, sessionEpoch: UInt64, proc: SunshineProcessInfo)?
        ) = withLock {
            let displayStatus = computeDisplayStatusLocked(from: dispState)
            let alignment = Self.evaluateAlignment(displayStatus: displayStatus, instance: instance)
            let currentOp = snapshot.operationState
            let clearedOp: SunshineOperationState
            switch currentOp {
            case .restartUnverified:
                if alignment == .aligned,
                   case .singleActive(let proc) = instance,
                   let reqAt = lastRestartRequestedAt,
                   proc.startTime >= reqAt.addingTimeInterval(-0.2),
                   (!actions.hasSavedCredentials() || unverifiedAuthOK) {
                    clearedOp = .idle
                } else {
                    clearedOp = currentOp
                }
            case .restartFailed:
                // Clear .restartFailed once a genuinely NEW Sunshine process started after the failure and is aligned.
                if alignment == .aligned,
                   case .singleActive(let proc) = instance,
                   let reqAt = lastRestartRequestedAt,
                   proc.startTime >= reqAt.addingTimeInterval(0.5) {
                    clearedOp = .idle
                } else {
                    clearedOp = currentOp
                }
            case .idle, .restarting:
                clearedOp = currentOp
            }

            // Local short-circuit for streamSafety (strict priority: active local session => .confirmedStreaming).
            let localSafety: StreamSafetyState
            if dispState.isStreamingSession {
                localSafety = .confirmedStreaming
            } else if case .confirmedStreaming = snapshot.streamSafety,
                      let lastStreamingAt = lastConfirmedStreamingAt,
                      clock().timeIntervalSince(lastStreamingAt) <= 5.0 {
                localSafety = .confirmedStreaming
            } else if case .confirmedIdle(let checkedAt) = snapshot.streamSafety,
                      clock().timeIntervalSince(checkedAt) <= 5.0 {
                localSafety = .confirmedIdle(checkedAt: checkedAt)
            } else {
                localSafety = .unknown
            }

            let next = SunshineCoordinationSnapshot(
                displayStatus: displayStatus,
                sunshineInstance: instance,
                alignment: alignment,
                streamSafety: localSafety,
                operationState: clearedOp,
                configOutputNameWarning: outputWarning,
                isDisabledForTesting: false
            )
            snapshot = next

            if allowAutoRestart,
               !isOperationInFlight,
               case .idle = clearedOp,
               case .ready(let gen, _, let createdAt) = displayStatus,
               alignment == .sunshineOlderThanDisplay,
               case .singleActive(let proc) = instance,
               !attemptedAutoGenerations.contains(gen) {
                let nowUptime = uptimeProvider()
                let cooldownOK = lastAutoRestartUptime.map { (nowUptime - $0) >= minimumAutoRestartInterval } ?? true
                if cooldownOK {
                    return (next, true, (gen, createdAt, dispState.sessionEpoch, proc))
                }
            }
            return (next, false, nil)
        }
        emitSnapshot(updated)

        if shouldAttemptAuto, let target = autoTarget {
            await evaluateAndMaybeAutoRestart(
                generation: target.generation,
                createdAt: target.createdAt,
                sessionEpoch: target.sessionEpoch,
                process: target.proc
            )
        }
    }

    @discardableResult
    private func evaluateAndMaybeAutoRestart(
        generation: UInt64,
        createdAt: Date,
        sessionEpoch: UInt64,
        process: SunshineProcessInfo,
        ignoreGenerationAttemptCap: Bool = false
    ) async -> Bool {
        // Strict short-circuit priority for streamSafety:
        // 1) Local active session -> .confirmedStreaming (never overridable)
        if displayManager.currentState().isStreamingSession {
            updateStreamSafety(.confirmedStreaming)
            return false
        }

        // 2) On-demand single safety check when credentials exist & endpoint verified.
        let safety: StreamSafetyState
        if actions.hasSavedCredentials() {
            switch await actions.queryIdleSafety() {
            case .activeStream:
                safety = .confirmedStreaming
            case .idle:
                safety = .confirmedIdle(checkedAt: clock())
            case .processDown, .unknown:
                safety = .unknown
            }
        } else {
            safety = .unknown
        }
        updateStreamSafety(safety)

        let allowUnknown = allowAutoRestartWhenUnknownProvider()
        switch safety {
        case .confirmedStreaming:
            logger.info("sunshine_sync.auto_restart_blocked_streaming", "Blocked automatic Sunshine restart because active streaming evidence exists.")
            return false
        case .unknown:
            guard allowUnknown else {
                logger.info("sunshine_sync.auto_restart_blocked_unknown", "Skipped automatic Sunshine restart because stream idle state cannot be confirmed.")
                return false
            }
        case .confirmedIdle:
            break
        }

        let token = CoordinationToken(
            displayGeneration: generation,
            sessionEpoch: sessionEpoch,
            targetPID: process.pid,
            targetStartTime: process.startTime
        )
        return await executeSingleStrategyRestart(
            token: token,
            displayCreatedAt: createdAt,
            process: process,
            isAutomatic: true,
            ignoreGenerationAttemptCap: ignoreGenerationAttemptCap
        )
    }

    /// Manual user-confirmed restart entrypoint (also shared by Reset).
    public func requestManualRestart(forceEvenIfAligned: Bool = false) async {
        guard !isDisabledForTesting else { return }
        let dispState = displayManager.currentState()
        let (displayStatus, currentOp): (DisplaySyncStatus, SunshineOperationState) = withLock {
            (computeDisplayStatusLocked(from: dispState), snapshot.operationState)
        }
        let instance = actions.discoverSunshine()

        guard case .singleActive(let proc) = instance else {
            await recheckNow(allowAutoRestart: false)
            return
        }
        let hasPendingError: Bool
        switch currentOp {
        case .restartFailed, .restartUnverified:
            hasPendingError = true
        case .idle, .restarting:
            hasPendingError = false
        }
        if !forceEvenIfAligned && !hasPendingError &&
           Self.evaluateAlignment(displayStatus: displayStatus, instance: instance) == .aligned {
            await recheckNow(allowAutoRestart: false)
            return
        }

        let generation = dispState.displayGeneration
        let createdAt = dispState.displayCreatedAt ?? clock()
        let token = CoordinationToken(
            displayGeneration: generation,
            sessionEpoch: dispState.sessionEpoch,
            targetPID: proc.pid,
            targetStartTime: proc.startTime
        )
        await executeSingleStrategyRestart(
            token: token,
            displayCreatedAt: createdAt,
            process: proc,
            isAutomatic: false,
            ignoreGenerationAttemptCap: true
        )
    }

    @discardableResult
    private func executeSingleStrategyRestart(
        token: CoordinationToken,
        displayCreatedAt: Date,
        process: SunshineProcessInfo,
        isAutomatic: Bool,
        ignoreGenerationAttemptCap: Bool
    ) async -> Bool {
        enum PhaseADecision {
            case skip
            case emitAndStop(SunshineCoordinationSnapshot)
            case cancelled
            case blockedStreaming
            case proceed(strategy: SunshineRestartStrategy, latestProc: SunshineProcessInfo, restartingSnap: SunshineCoordinationSnapshot, recoverySem: DispatchSemaphore?)
        }

        let decision: PhaseADecision = withLock {
            guard !isShuttingDown, !isOperationInFlight else {
                return .skip
            }
            if isAutomatic && !ignoreGenerationAttemptCap && attemptedAutoGenerations.contains(token.displayGeneration) {
                return .skip
            }

            let hasCreds = actions.hasSavedCredentials()
            let hasBrewAgent = actions.hasBrewLaunchAgent()
            let strategy = Self.selectStrategy(
                for: process,
                hasCredentials: hasCreds,
                hasBrewLaunchAgent: hasBrewAgent
            )

            if strategy == .manualOnly {
                let next = SunshineCoordinationSnapshot(
                    displayStatus: snapshot.displayStatus,
                    sunshineInstance: .singleActive(process),
                    alignment: Self.evaluateAlignment(displayStatus: snapshot.displayStatus, instance: .singleActive(process)),
                    streamSafety: snapshot.streamSafety,
                    operationState: .restartFailed(
                        generation: token.displayGeneration,
                        reasonCode: "manual_restart_required",
                        requiresCredentials: !hasCreds
                    ),
                    configOutputNameWarning: snapshot.configOutputNameWarning,
                    isDisabledForTesting: false
                )
                snapshot = next
                if isAutomatic {
                    attemptedAutoGenerations.insert(token.displayGeneration)
                }
                lastRestartRequestedAt = clock()
                return .emitAndStop(next)
            }

            // Phase A final token verification (cancellable before issuing destructive exit/restart).
            let latestDisp = displayManager.currentState()
            let latestInstance = actions.discoverSunshine()
            guard displayManager.isCreationAllowed(),
                  latestDisp.activeDisplayId != nil,
                  latestDisp.displayGeneration == token.displayGeneration,
                  latestDisp.sessionEpoch == token.sessionEpoch,
                  case .singleActive(let latestProc) = latestInstance,
                  latestProc.pid == token.targetPID,
                  abs(latestProc.startTime.timeIntervalSince(token.targetStartTime)) <= 0.5 else {
                return .cancelled
            }
            if isAutomatic {
                if latestDisp.isStreamingSession {
                    return .blockedStreaming
                }
                let idleFresh: Bool
                if let idleAt = lastConfirmedIdleAt, clock().timeIntervalSince(idleAt) <= 5.0 {
                    idleFresh = true
                } else {
                    idleFresh = false
                }
                if case .confirmedStreaming = snapshot.streamSafety {
                    return .blockedStreaming
                }
                if !idleFresh && !allowAutoRestartWhenUnknownProvider() {
                    return .cancelled
                }
            }

            isOperationInFlight = true
            attemptedAutoGenerations.insert(token.displayGeneration)
            lastAutoRestartUptime = uptimeProvider()
            lastRestartRequestedAt = clock()
            // Register Phase B recovery semaphore atomically in the SAME lock acquisition as isOperationInFlight = true
            // so stop() can never miss an active .appBundleRelaunch recovery.
            let recoverySem: DispatchSemaphore? = (strategy == .appBundleRelaunch) ? DispatchSemaphore(value: 0) : nil
            if let recoverySem {
                phaseBRecoverySemaphore = recoverySem
            }

            let latestDispStatus = computeDisplayStatusLocked(from: latestDisp)
            let restartingSnap = SunshineCoordinationSnapshot(
                displayStatus: latestDispStatus,
                sunshineInstance: .singleActive(latestProc),
                alignment: Self.evaluateAlignment(
                    displayStatus: latestDispStatus,
                    instance: .singleActive(latestProc)
                ),
                streamSafety: snapshot.streamSafety,
                operationState: .restarting(generation: token.displayGeneration, strategy: strategy),
                configOutputNameWarning: snapshot.configOutputNameWarning,
                isDisabledForTesting: false
            )
            snapshot = restartingSnap
            return .proceed(strategy: strategy, latestProc: latestProc, restartingSnap: restartingSnap, recoverySem: recoverySem)
        }

        let strategy: SunshineRestartStrategy
        let latestProc: SunshineProcessInfo
        let registeredRecoverySem: DispatchSemaphore?
        switch decision {
        case .skip:
            return false
        case .emitAndStop(let next):
            emitSnapshot(next)
            return false
        case .cancelled:
            logger.info("sunshine_sync.phase_a_cancelled", "Cancelled restart in Phase A because display generation, session epoch, or target Sunshine PID changed.")
            await recheckNow(allowAutoRestart: false)
            return false
        case .blockedStreaming:
            updateStreamSafety(.confirmedStreaming)
            return false
        case .proceed(let chosenStrategy, let proc, let restartingSnap, let recoverySem):
            strategy = chosenStrategy
            latestProc = proc
            registeredRecoverySem = recoverySem
            emitSnapshot(restartingSnap)
        }

        defer {
            if let registeredRecoverySem {
                withLock {
                    if phaseBRecoverySemaphore === registeredRecoverySem {
                        phaseBRecoverySemaphore = nil
                    }
                }
                registeredRecoverySem.signal()
            }
        }

        let restartRequestedAt = clock()
        logger.info(
            "sunshine_sync.restart_started",
            "Starting single-strategy Sunshine restart.",
            fields: [
                "strategy": .string(strategy.rawValue),
                "automatic": .bool(isAutomatic),
                "display_generation": .int(Int(token.displayGeneration)),
                "target_pid": .int(Int(latestProc.pid))
            ]
        )

        // Phase B: Single chosen strategy ONLY. NO chained fallback to a second restart strategy!
        var finalOpState: SunshineOperationState
        switch strategy {
        case .restAPI:
            let minStart = max(displayCreatedAt, restartRequestedAt)
            let dm = self.displayManager
            let preSend: @Sendable () -> Bool = {
                let d = dm.currentState()
                guard dm.isCreationAllowed(),
                      d.activeDisplayId != nil,
                      d.displayGeneration == token.displayGeneration,
                      d.sessionEpoch == token.sessionEpoch else {
                    return false
                }
                if isAutomatic && d.isStreamingSession {
                    return false
                }
                return true
            }
            switch await actions.restartViaREST(
                minimumStartTime: minStart,
                timeoutSeconds: verifyTimeoutSeconds,
                expectedTarget: (pid: latestProc.pid, startTime: latestProc.startTime),
                preSendGuard: preSend
            ) {
            case .success(.verified):
                finalOpState = .idle
            case .success(.unverified(let reasonCode)):
                finalOpState = .restartUnverified(generation: token.displayGeneration, reasonCode: reasonCode)
            case .failure(let err):
                finalOpState = .restartFailed(
                    generation: token.displayGeneration,
                    reasonCode: err.error.code.rawValue,
                    requiresCredentials: !err.error.retryable
                )
            }

        case .brewService:
            let cmdOutcome = await actions.restartViaBrewService(timeoutSeconds: verifyTimeoutSeconds)
            switch cmdOutcome {
            case .timedOut:
                finalOpState = .restartUnverified(generation: token.displayGeneration, reasonCode: "brew_restart_timeout")
            case .failedToLaunch:
                finalOpState = .restartFailed(generation: token.displayGeneration, reasonCode: "brew_launch_failed", requiresCredentials: false)
            case .exited(let code):
                if code != 0 {
                    finalOpState = .restartFailed(generation: token.displayGeneration, reasonCode: "brew_exit_nonzero", requiresCredentials: false)
                } else {
                    let verified = await waitForNewProcess(
                        beforePID: latestProc.pid,
                        beforeStartTime: latestProc.startTime,
                        minimumStartTime: max(displayCreatedAt, restartRequestedAt)
                    )
                    finalOpState = verified ? .idle : .restartUnverified(generation: token.displayGeneration, reasonCode: "process_verify_timeout")
                }
            }

        case .appBundleRelaunch:
            // Phase B recovery obligation: derive the EXACT bundle URL of the running instance.
            // Semaphore was already registered atomically in Phase A lock acquisition.
            let targetBundleURL = SystemDiagnostics.appBundleURL(for: latestProc.executablePath) ?? appBundleURL

            let allExited = await actions.terminateAppBundle(
                chainPIDs: latestProc.chainPIDs,
                activePID: latestProc.pid,
                timeoutSeconds: 4.0
            )
            let activeLeafExited = (Darwin.kill(latestProc.pid, 0) != 0)
            let isServiceGone: Bool
            if allExited || activeLeafExited {
                isServiceGone = true
            } else if case .notRunning = actions.discoverSunshine() {
                isServiceGone = true
            } else {
                isServiceGone = false
            }

            if !isServiceGone {
                // Active listener is still alive; avoid double-launching a conflicting instance.
                finalOpState = .restartUnverified(
                    generation: token.displayGeneration,
                    reasonCode: "previous_process_still_alive"
                )
            } else {
                let launched = await actions.launchAppBundle(bundleURL: targetBundleURL)
                if !launched {
                    finalOpState = .restartFailed(
                        generation: token.displayGeneration,
                        reasonCode: "app_relaunch_failed",
                        requiresCredentials: false
                    )
                } else {
                    let verified = await waitForNewProcess(
                        beforePID: latestProc.pid,
                        beforeStartTime: latestProc.startTime,
                        minimumStartTime: max(displayCreatedAt, restartRequestedAt)
                    )
                    finalOpState = verified ? .idle : .restartUnverified(generation: token.displayGeneration, reasonCode: "process_verify_timeout")
                }
            }

        case .manualOnly:
            finalOpState = .restartFailed(generation: token.displayGeneration, reasonCode: "manual_restart_required", requiresCredentials: true)
        }

        let afterDisp = displayManager.currentState()
        let afterInstance = actions.discoverSunshine()
        let outputWarning = readOutputNameWarning()

        let completedSnap: SunshineCoordinationSnapshot = withLock {
            isOperationInFlight = false
            let afterDispStatus = computeDisplayStatusLocked(from: afterDisp)
            let afterAlignment = Self.evaluateAlignment(displayStatus: afterDispStatus, instance: afterInstance)
            let snap = SunshineCoordinationSnapshot(
                displayStatus: afterDispStatus,
                sunshineInstance: afterInstance,
                alignment: afterAlignment,
                streamSafety: snapshot.streamSafety,
                operationState: finalOpState,
                configOutputNameWarning: outputWarning,
                isDisabledForTesting: false
            )
            snapshot = snap
            return snap
        }
        emitSnapshot(completedSnap)
        return finalOpState == .idle
    }

    private func waitForNewProcess(
        beforePID: Int32,
        beforeStartTime: Date,
        minimumStartTime: Date
    ) async -> Bool {
        let deadline = clock().addingTimeInterval(verifyTimeoutSeconds)
        let floor = minimumStartTime.addingTimeInterval(-0.2)
        while clock() < deadline {
            if case .singleActive(let proc) = actions.discoverSunshine() {
                let isNew = proc.pid != beforePID || proc.startTime.timeIntervalSince(beforeStartTime) > 0.5
                if isNew && proc.startTime >= floor {
                    // Brief stability confirmation so a crash-on-launch process doesn't falsely turn green.
                    await sleepSeconds(0.5)
                    if case .singleActive(let stillAlive) = actions.discoverSunshine(),
                       stillAlive.pid == proc.pid {
                        return true
                    }
                }
            }
            await sleepSeconds(0.5)
        }
        return false
    }

    private func computeDisplayStatusLocked(from state: VirtualDisplayStateSnapshot) -> DisplaySyncStatus {
        if !displayManager.persistentStandby {
            return .standbyDisabled
        }
        if !displayManager.isCreationAllowed() && state.activeDisplayId == nil {
            return .pausedByEntitlement
        }
        if let displayID = state.activeDisplayId, let createdAt = state.displayCreatedAt {
            return .ready(generation: state.displayGeneration, displayID: displayID, createdAt: createdAt)
        }
        if case .createFailed(let reason) = snapshot.displayStatus {
            return .createFailed(reasonCode: reason)
        }
        return .inactive
    }

    private func readOutputNameWarning() -> String? {
        guard let outputName = actions.readConfigOutputName(), !outputName.isEmpty else {
            return nil
        }
        return SunDeckL10n.t(
            "Fixed Sunshine output_name=\"\(outputName)\" detected in sunshine.conf; it may prevent capturing the virtual display.",
            zh: "检测到 sunshine.conf 中固定了 output_name=\"\(outputName)\"，可能会导致无法捕获虚拟屏。"
        )
    }

    private func updateStreamSafety(_ newSafety: StreamSafetyState) {
        updateSnapshot { current in
            if case .confirmedStreaming = newSafety {
                lastConfirmedStreamingAt = clock()
                lastConfirmedIdleAt = nil
            } else if case .confirmedIdle(let checkedAt) = newSafety {
                lastConfirmedIdleAt = checkedAt
            }
            return SunshineCoordinationSnapshot(
                displayStatus: current.displayStatus,
                sunshineInstance: current.sunshineInstance,
                alignment: current.alignment,
                streamSafety: newSafety,
                operationState: current.operationState,
                configOutputNameWarning: current.configOutputNameWarning,
                isDisabledForTesting: current.isDisabledForTesting
            )
        }
    }

    private func updateSnapshot(_ transform: (SunshineCoordinationSnapshot) -> SunshineCoordinationSnapshot) {
        lock.lock()
        let next = transform(snapshot)
        let changed = next != snapshot
        snapshot = next
        lock.unlock()
        if changed {
            emitSnapshot(next)
        }
    }

    private func emitSnapshot(_ snap: SunshineCoordinationSnapshot) {
        let cb = onSnapshotChange
        DispatchQueue.main.async {
            cb?(snap)
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isShuttingDownNow() -> Bool {
        lock.lock()
        let val = isShuttingDown
        lock.unlock()
        return val
    }
}
