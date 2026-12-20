import Foundation
import XCTest
@testable import SunDeckCore

private final class SyncMockDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var fixedDisplayID: CGDirectDisplayID = 77
    var healthState: DisplayHealthState = .healthy
    var failCreateCount = 0
    var failInPlace = false
    var createCount = 0
    var invalidateCount = 0
    var onCreate: (() -> Void)?

    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool {
        healthState == .healthy
    }

    func displayHealthState(_ displayID: CGDirectDisplayID) -> DisplayHealthState {
        healthState
    }

    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? {
        nil
    }

    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        onCreate?()
        if failCreateCount > 0 {
            failCreateCount -= 1
            throw NSError(domain: "mock", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated create timeout"])
        }
        createCount += 1
        let id = fixedDisplayID
        return CreatedVirtualDisplayResult(
            displayID: id,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            maxPixelsWide: max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide),
            maxPixelsHigh: max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh),
            applyPlanInPlace: { [weak self] newPlan, _ in
                if self?.failInPlace == true {
                    throw NSError(domain: "mock", code: 2, userInfo: [NSLocalizedDescriptionKey: "in-place failed"])
                }
                return AppliedDisplayMode(
                    logicalWidth: newPlan.targetLogicalWidth,
                    logicalHeight: newPlan.targetLogicalHeight,
                    pixelWidth: newPlan.targetLogicalWidth * (newPlan.hiDPI ? 2 : 1),
                    pixelHeight: newPlan.targetLogicalHeight * (newPlan.hiDPI ? 2 : 1),
                    hiDPI: newPlan.hiDPI,
                    refreshRate: newPlan.refreshRate
                )
            },
            invalidate: { [weak self] in
                self?.invalidateCount += 1
            }
        )
    }

    @discardableResult
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool {
        true
    }
}

private final class SyncMockActions: SunshineLifecycleActions, @unchecked Sendable {
    var savedCreds = true
    var brewAgent = false
    var discovery: SunshineProcessDiscoveryResult = .notRunning
    var idleState: SunshineActivityState = .idle
    var authState: SunshineAuthProbeState = .authenticated
    var restResult: Result<SunshineRestartOutcome, IPCErrorResponse> = .success(.verified(newPID: 200, startTime: Date()))
    var brewOutcome: BoundedCommandRunner.Outcome = .exited(code: 0)
    var terminateResult = true
    var launchResult = true
    var outputName: String?

    var queryIdleCallCount = 0
    var restRestartCount = 0
    var brewRestartCount = 0
    var appTerminateCount = 0
    var appLaunchCount = 0

    var onBeforeTerminate: (() -> Void)?
    var onAfterREST: (() -> Void)?
    var onAfterLaunch: (() -> Void)?

    func hasSavedCredentials() -> Bool { savedCreds }
    func hasBrewLaunchAgent() -> Bool { brewAgent }
    func discoverSunshine() -> SunshineProcessDiscoveryResult { discovery }

    func queryIdleSafety() async -> SunshineActivityState {
        queryIdleCallCount += 1
        return idleState
    }

    func probeAuthState() async -> SunshineAuthProbeState { authState }

    func restartViaREST(
        minimumStartTime: Date,
        timeoutSeconds: TimeInterval,
        expectedTarget: (pid: Int32, startTime: Date)?,
        preSendGuard: (@Sendable () -> Bool)?
    ) async -> Result<SunshineRestartOutcome, IPCErrorResponse> {
        if let preSendGuard, !preSendGuard() {
            return .failure(IPCErrorResponse(code: .controlApplyFailed, message: "preSendGuard rejected", retryable: true))
        }
        restRestartCount += 1
        onAfterREST?()
        return restResult
    }

    func restartViaBrewService(timeoutSeconds: TimeInterval) async -> BoundedCommandRunner.Outcome {
        brewRestartCount += 1
        return brewOutcome
    }

    func terminateAppBundle(chainPIDs: [Int32], activePID: Int32, timeoutSeconds: TimeInterval) async -> Bool {
        appTerminateCount += 1
        onBeforeTerminate?()
        return terminateResult
    }

    func launchAppBundle(bundleURL: URL) async -> Bool {
        appLaunchCount += 1
        onAfterLaunch?()
        return launchResult
    }

    func readConfigOutputName() -> String? { outputName }
}

private final class SyncNoOpPowerDriver: IOPMAssertionDriver, @unchecked Sendable {
    private var nextID: UInt32 = 1
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }
    func releaseAssertion(id: UInt32) -> Bool { true }
}

private final class SyncStubTransport: SunshineRESTTransport, @unchecked Sendable {
    var callCount = 0
    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        callCount += 1
        return (Data("{}".utf8), 200)
    }
}

private final class SyncInMemoryCredStore: SunshineCredentialStoring, @unchecked Sendable {
    var creds: SunshineCredentials? = SunshineCredentials(username: "u", password: "p")
    func loadCredentials() -> SunshineCredentials? { creds }
    func saveCredentials(_ credentials: SunshineCredentials) throws { creds = credentials }
    func deleteCredentials() throws { creds = nil }
}

private struct SyncStubResolver: SunshineEndpointResolving {
    let resolution: SunshineEndpointResolution
    func resolveVerifiedEndpoint() -> SunshineEndpointResolution { resolution }
}

private final class MutableDateClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

private final class MutableUptime: @unchecked Sendable {
    var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func advance(_ seconds: TimeInterval) { value += seconds }
}

final class SunshineLifecycleCoordinatorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Process Discovery

    func testProcessDiscoveryFiltersUIDShortLivedCLIAndPicksLeafInLineage() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let uid: uid_t = 501
        let candidates: [RawSunshineProcessCandidate] = [
            // Another user's process must be ignored.
            RawSunshineProcessCandidate(pid: 10, ppid: 1, ruid: 502, startTime: t0.addingTimeInterval(500), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine"),
            // Short-lived --creds CLI command must be ignored.
            RawSunshineProcessCandidate(pid: 20, ppid: 1, ruid: uid, startTime: t0.addingTimeInterval(600), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", arguments: ["Sunshine", "--creds", "u", "p"]),
            // Nested Sunshine.app restart chain (like real v2026.914).
            RawSunshineProcessCandidate(pid: 100, ppid: 1, ruid: uid, startTime: t0, executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", arguments: ["Sunshine"]),
            RawSunshineProcessCandidate(pid: 101, ppid: 100, ruid: uid, startTime: t0.addingTimeInterval(100), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", arguments: ["Sunshine"]),
            RawSunshineProcessCandidate(pid: 102, ppid: 101, ruid: uid, startTime: t0.addingTimeInterval(200), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", arguments: ["Sunshine"], listeningTCPPorts: [47984, 47989, 47990, 48010])
        ]

        let result = SystemDiagnostics.resolveSunshineProcesses(
            candidates: candidates,
            sysctlSucceeded: true,
            currentUID: uid,
            expectedWebPort: 47990,
            consoleUserUID: uid
        )
        guard case .singleActive(let proc) = result else {
            return XCTFail("Expected singleActive leaf process, got \(result)")
        }
        XCTAssertEqual(proc.pid, 102)
        XCTAssertEqual(proc.chainPIDs, [100, 101, 102])
        XCTAssertEqual(proc.installKind, .appBundle)
        XCTAssertEqual(proc.isConsoleUserMatch, true)
    }

    func testProcessDiscoveryReturnsAmbiguousForMultipleIndependentRootsAndUnknownOnSysctlFailure() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let uid: uid_t = 501
        let sysctlFail = SystemDiagnostics.resolveSunshineProcesses(candidates: [], sysctlSucceeded: false, currentUID: uid)
        XCTAssertEqual(sysctlFail, .unknown(reasonCode: "sysctl_failed"))

        let twoRoots = [
            RawSunshineProcessCandidate(pid: 100, ppid: 1, ruid: uid, startTime: t0, executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine"),
            RawSunshineProcessCandidate(pid: 200, ppid: 1, ruid: uid, startTime: t0.addingTimeInterval(10), executablePath: "/opt/homebrew/bin/sunshine")
        ]
        guard case .ambiguous(let count, let pids) = SystemDiagnostics.resolveSunshineProcesses(candidates: twoRoots, sysctlSucceeded: true, currentUID: uid) else {
            return XCTFail("Expected ambiguous for two independent roots")
        }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(pids, [100, 200])

        // Single lineage with two leaves disambiguated by expectedWebPort.
        let forked = [
            RawSunshineProcessCandidate(pid: 300, ppid: 1, ruid: uid, startTime: t0, executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine"),
            RawSunshineProcessCandidate(pid: 301, ppid: 300, ruid: uid, startTime: t0.addingTimeInterval(5), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", listeningTCPPorts: [47990]),
            RawSunshineProcessCandidate(pid: 302, ppid: 300, ruid: uid, startTime: t0.addingTimeInterval(20), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", listeningTCPPorts: [])
        ]
        guard case .singleActive(let chosen) = SystemDiagnostics.resolveSunshineProcesses(candidates: forked, sysctlSucceeded: true, currentUID: uid, expectedWebPort: 47990) else {
            return XCTFail("Expected listener leaf disambiguation")
        }
        XCTAssertEqual(chosen.pid, 301)
    }

    // MARK: - Endpoint Resolver & Credential Safety

    func testEndpointResolverGuardsPortConflictUnreadableConfigAndOwnership() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let confURL = dir.appendingPathComponent("sunshine.conf")
        try "port = 48099\noutput_name = 1\n".write(to: confURL, atomically: true, encoding: .utf8)

        let extra = SunshineConfigManager.parsePortAndOutputName(from: "port = 48099\noutput_name = 1\n")
        XCTAssertEqual(extra.port, 48099)
        XCTAssertEqual(extra.outputName, "1")

        let proc = SunshineProcessInfo(
            pid: 500, ppid: 1, startTime: Date(),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [48100]
        )

        // Conflicts with SyncServer default port 48100 => unverified!
        let conflictResolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: confURL,
            syncServerPortProvider: { 48100 },
            processDiscovery: { _ in .singleActive(proc) }
        )
        XCTAssertEqual(conflictResolver.resolveVerifiedEndpoint(), .unverified(reasonCode: "port_conflicts_sync_server"))

        // Listener does not own configured port => unverified!
        let mismatchProc = SunshineProcessInfo(
            pid: 501, ppid: 1, startTime: Date(),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        )
        let mismatchResolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: confURL,
            syncServerPortProvider: { 48101 },
            processDiscovery: { _ in .singleActive(mismatchProc) }
        )
        XCTAssertEqual(mismatchResolver.resolveVerifiedEndpoint(), .unverified(reasonCode: "port_not_owned_by_sunshine"))

        // Unreadable config => unverified (never fall back silently to 47990).
        let unreadableResolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: confURL,
            syncServerPortProvider: { 48101 },
            processDiscovery: { _ in .singleActive(proc) },
            configReader: { _ in .failure(CocoaError(.fileReadNoPermission)) }
        )
        XCTAssertEqual(unreadableResolver.resolveVerifiedEndpoint(), .unverified(reasonCode: "config_unreadable"))

        // APIClient refuses to send Basic Auth when resolver returns unverified.
        let transport = SyncStubTransport()
        let api = SunshineAPIClient(
            credentialStore: SyncInMemoryCredStore(),
            transport: transport,
            endpointResolver: SyncStubResolver(resolution: .unverified(reasonCode: "port_not_owned_by_sunshine"))
        )
        let exp = expectation(description: "refused")
        Task {
            let res = await api.listPairedClients()
            if case .success = res { XCTFail("Expected failure on unverified endpoint") }
            XCTAssertEqual(transport.callCount, 0)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
    }

    // MARK: - Topology Mode Strictness & Display Generation

    func testTopologyModeMatchingChecksHiDPIAndRefreshRate() {
        let plan = HiDPICalculator.calculatePlan(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .hidpi2x)
        let good = DisplayTopologyManager.ModeDescriptor(width: 1280, height: 800, pixelWidth: 2560, pixelHeight: 1600, refreshRate: 120)
        let wrongHiDPI = DisplayTopologyManager.ModeDescriptor(width: 1280, height: 800, pixelWidth: 1280, pixelHeight: 800, refreshRate: 120)
        let wrongRate = DisplayTopologyManager.ModeDescriptor(width: 1280, height: 800, pixelWidth: 2560, pixelHeight: 1600, refreshRate: 60)

        XCTAssertTrue(DisplayTopologyManager.modeMatchesPlan(good, plan: plan))
        XCTAssertFalse(DisplayTopologyManager.modeMatchesPlan(wrongHiDPI, plan: plan))
        XCTAssertFalse(DisplayTopologyManager.modeMatchesPlan(wrongRate, plan: plan))
    }

    func testVirtualDisplayGenerationAndSessionEpochTrackRecreateVsInPlace() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let driver = SyncMockDisplayDriver()
        driver.fixedDisplayID = 77 // Always reuse same CGDirectDisplayID
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            logger: logger,
            persistentStandby: true
        )

        final class EventBox: @unchecked Sendable {
            private let lock = NSLock()
            var events: [VirtualDisplayLifecycleEvent] = []
            func append(_ ev: VirtualDisplayLifecycleEvent) {
                lock.lock(); events.append(ev); lock.unlock()
            }
            func first(_ match: (VirtualDisplayLifecycleEvent) -> Bool) -> VirtualDisplayLifecycleEvent? {
                lock.lock(); defer { lock.unlock() }
                return events.first(where: match)
            }
        }
        let eventBox = EventBox()
        _ = manager.addLifecycleObserver { ev in
            eventBox.append(ev)
        }

        _ = manager.ensureStandbyDisplay()
        let s1 = manager.currentState()
        XCTAssertEqual(s1.displayGeneration, 1)
        XCTAssertEqual(s1.sessionEpoch, 0)

        // In-place sessionStart keeps generation 1, increments sessionEpoch.
        _ = manager.sessionStart(SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60), enableWatchdog: false)
        let s2 = manager.currentState()
        XCTAssertEqual(s2.displayGeneration, 1)
        XCTAssertEqual(s2.sessionEpoch, 1)
        XCTAssertTrue(s2.isStreamingSession)

        // Reset recreates with SAME displayID 77 but increments displayGeneration to 2.
        _ = manager.resetAndRecreateStandbyDisplay(reason: "manual_reset")
        let s3 = manager.currentState()
        XCTAssertEqual(s3.activeDisplayId, 77)
        XCTAssertEqual(s3.displayGeneration, 2)
        XCTAssertFalse(s3.isStreamingSession)

        // Revert failure on stop preserves cleared handle and emits allowAutoSunshineSync == false.
        _ = manager.sessionStart(SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60), enableWatchdog: false)
        driver.failInPlace = true
        _ = manager.sessionStop(SessionStopRequest(reason: "sunshine_undo"))
        XCTAssertNil(manager.currentState().activeDisplayId)

        Thread.sleep(forTimeInterval: 0.1)
        let revertEvt = eventBox.first { $0.kind == .clearedAfterRevertFailure }
        XCTAssertNotNil(revertEvt)
        XCTAssertEqual(revertEvt?.allowAutoSunshineSync, false)
    }

    // MARK: - Strategy Selection & Coordinator Gates

    func testStrategySelectionOptionA() {
        let appProc = SunshineProcessInfo(pid: 1, ppid: 0, startTime: Date(), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", installKind: .appBundle)
        let brewProc = SunshineProcessInfo(pid: 2, ppid: 0, startTime: Date(), executablePath: "/opt/homebrew/bin/sunshine", installKind: .homebrew)
        let otherProc = SunshineProcessInfo(pid: 3, ppid: 0, startTime: Date(), executablePath: "/usr/local/custom/sunshine", installKind: .other)

        XCTAssertEqual(SunshineLifecycleCoordinator.selectStrategy(for: appProc, hasCredentials: true, hasBrewLaunchAgent: true), .restAPI)
        XCTAssertEqual(SunshineLifecycleCoordinator.selectStrategy(for: brewProc, hasCredentials: false, hasBrewLaunchAgent: true), .brewService)
        XCTAssertEqual(SunshineLifecycleCoordinator.selectStrategy(for: brewProc, hasCredentials: false, hasBrewLaunchAgent: false), .manualOnly)
        XCTAssertEqual(SunshineLifecycleCoordinator.selectStrategy(for: appProc, hasCredentials: false, hasBrewLaunchAgent: false), .appBundleRelaunch)
        XCTAssertEqual(SunshineLifecycleCoordinator.selectStrategy(for: otherProc, hasCredentials: false, hasBrewLaunchAgent: false), .manualOnly)
    }

    func testCoordinatorAutoRestartsOnlyWhenConfirmedIdleAndNeverOverridesStreaming() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let clock = MutableDateClock(Date(timeIntervalSince1970: 2000))
        let uptime = MutableUptime(100)
        let driver = SyncMockDisplayDriver()
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            logger: logger,
            clock: { clock.now },
            persistentStandby: true
        )
        let actions = SyncMockActions()
        // Sunshine started 500s BEFORE virtual display.
        let olderProc = SunshineProcessInfo(
            pid: 50, ppid: 1, startTime: Date(timeIntervalSince1970: 1500),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        )
        actions.discovery = .singleActive(olderProc)
        actions.idleState = .activeStream

        // Even with allowAutoRestartWhenUnknown = true, active stream evidence MUST block auto restart!
        let coordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            allowAutoRestartWhenUnknownProvider: { true },
            clock: { clock.now },
            uptimeProvider: { uptime.value },
            sleepSeconds: { _ in },
            environment: [:]
        )

        _ = manager.ensureStandbyDisplay(reason: "app_launch", allowAutoSunshineSync: false)
        await coordinator.recheckNow(allowAutoRestart: true)
        XCTAssertEqual(actions.restRestartCount, 0)
        XCTAssertEqual(coordinator.currentSnapshot().streamSafety, .confirmedStreaming)
        coordinator.stop()

        // When REST returns unknown and allowUnknown is FALSE => blocked.
        actions.idleState = .unknown
        let strictCoordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            allowAutoRestartWhenUnknownProvider: { false },
            clock: { clock.now },
            uptimeProvider: { uptime.value },
            sleepSeconds: { _ in },
            environment: [:]
        )
        await strictCoordinator.recheckNow(allowAutoRestart: true)
        XCTAssertEqual(actions.restRestartCount, 0)
        XCTAssertEqual(strictCoordinator.currentSnapshot().streamSafety, .unknown)

        // When confirmedIdle => performs single REST restart (NO fallback to appBundleRelaunch even if unverified!).
        actions.idleState = .idle
        actions.restResult = .success(.unverified(reasonCode: "restart_verify_timeout"))
        await strictCoordinator.recheckNow(allowAutoRestart: true)
        XCTAssertEqual(actions.restRestartCount, 1)
        XCTAssertEqual(actions.appTerminateCount, 0)
        guard case .restartUnverified = strictCoordinator.currentSnapshot().operationState else {
            return XCTFail("Expected restartUnverified without chained fallback")
        }

        // Same generation must NOT auto-restart again!
        uptime.advance(60)
        await strictCoordinator.recheckNow(allowAutoRestart: true)
        XCTAssertEqual(actions.restRestartCount, 1)

        // Once external restart makes Sunshine newer than display, recheck clears restartUnverified -> idle + aligned!
        let newerProc = SunshineProcessInfo(
            pid: 99, ppid: 1, startTime: clock.now.addingTimeInterval(10),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        )
        actions.discovery = .singleActive(newerProc)
        await strictCoordinator.recheckNow(allowAutoRestart: false)
        XCTAssertEqual(strictCoordinator.currentSnapshot().alignment, .aligned)
        XCTAssertEqual(strictCoordinator.currentSnapshot().operationState, .idle)
    }

    func testPhaseBAppRelaunchCompletesRecoveryEvenIfDisplayChangesDuringShutdown() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let clock = MutableDateClock(Date(timeIntervalSince1970: 3000))
        let driver = SyncMockDisplayDriver()
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            logger: logger,
            clock: { clock.now },
            persistentStandby: true
        )
        let actions = SyncMockActions()
        actions.savedCreds = false
        let olderProc = SunshineProcessInfo(
            pid: 400, ppid: 1, startTime: Date(timeIntervalSince1970: 2000),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        )
        actions.discovery = .singleActive(olderProc)
        actions.onBeforeTerminate = {
            // Simulate virtual display recreating during Sunshine exit wait!
            _ = manager.resetAndRecreateStandbyDisplay(reason: "mid_exit_recreate")
        }
        actions.onAfterLaunch = {
            actions.discovery = .singleActive(SunshineProcessInfo(
                pid: 401, ppid: 1, startTime: clock.now.addingTimeInterval(2),
                executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
                installKind: .appBundle,
                listeningTCPPorts: [47990]
            ))
        }

        let coordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            clock: { clock.now },
            sleepSeconds: { _ in },
            environment: [:]
        )

        _ = manager.ensureStandbyDisplay(reason: "app_launch", allowAutoSunshineSync: false)
        await coordinator.requestManualRestart(forceEvenIfAligned: false)
        XCTAssertEqual(actions.appTerminateCount, 1)
        XCTAssertEqual(actions.appLaunchCount, 1, "Phase B must complete Sunshine.app relaunch even if display generation changed!")
    }

    func testCoordinatorDisabledByTestEnvAndBoundedCommandTimeout() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let manager = VirtualDisplayManager(
            driver: SyncMockDisplayDriver(),
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            logger: logger,
            persistentStandby: true
        )
        let actions = SyncMockActions()
        let disabledCoord = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            environment: ["SUNDECK_DISABLE_SUNSHINE_COORDINATION": "1"]
        )
        XCTAssertTrue(disabledCoord.isDisabledForTesting)
        await disabledCoord.requestManualRestart(forceEvenIfAligned: true)
        XCTAssertEqual(actions.restRestartCount, 0)

        let outcome = await BoundedCommandRunner.run(executablePath: "/bin/sleep", arguments: ["5"], timeout: 0.3)
        XCTAssertEqual(outcome, .timedOut)
    }

    func testWakeGraceWindowDoesNotTearDownTransientModeUnavailableDisplay() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let driver = SyncMockDisplayDriver()
        driver.healthState = .onlineModeUnavailable
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            logger: logger,
            persistentStandby: true
        )
        _ = manager.ensureStandbyDisplay(reason: "app_launch", allowAutoSunshineSync: false)

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let actions = SyncMockActions()
        let checkBox = CounterBox()
        let coordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            sleepSeconds: { _ in
                checkBox.inc()
                // Recovers on 2nd grace check!
                driver.healthState = .healthy
            },
            wakeGraceChecks: 3,
            wakeGraceInterval: 0.01,
            environment: [:]
        )
        coordinator.handleSystemWake()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertGreaterThanOrEqual(checkBox.get(), 1)
        XCTAssertEqual(driver.invalidateCount, 0, "Transient onlineModeUnavailable must not destroy recovering display")
        XCTAssertEqual(driver.createCount, 1)
    }

    func testTrialExpiredBlocksDestructiveReset() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        final class BoolFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var val = true
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return val }
            func set(_ v: Bool) { lock.lock(); val = v; lock.unlock() }
        }
        let allowCreate = BoolFlag()
        let driver = SyncMockDisplayDriver()
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            virtualDisplayCreationAllowed: { allowCreate.get() },
            logger: logger,
            persistentStandby: true
        )
        _ = manager.ensureStandbyDisplay(reason: "app_launch", allowAutoSunshineSync: false)
        allowCreate.set(false)

        let res = manager.resetAndRecreateStandbyDisplay(reason: "manual_reset")
        XCTAssertEqual(res, .blockedByEntitlement)
        XCTAssertEqual(driver.invalidateCount, 0)
        XCTAssertNotNil(manager.currentState().activeDisplayId)
    }

    // MARK: - Codex PR #28 Review Regression Tests

    func testActivityStatePrefersActiveCurrentAppOverZeroActiveSessions() {
        let conflict = Data(#"{"active_sessions":0,"current_app":"Desktop"}"#.utf8)
        XCTAssertEqual(DefaultSunshineStatusProvider.activityState(from: conflict), .activeStream)

        let whitespaceOnly = Data(#"{"active_sessions":0,"current_app":"   "}"#.utf8)
        XCTAssertEqual(DefaultSunshineStatusProvider.activityState(from: whitespaceOnly), .idle)
    }

    func testAncestorChainExcludesSiblingLeafInForkedLineage() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let uid: uid_t = 501
        let forked = [
            RawSunshineProcessCandidate(pid: 300, ppid: 1, ruid: uid, startTime: t0, executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine"),
            RawSunshineProcessCandidate(pid: 301, ppid: 300, ruid: uid, startTime: t0.addingTimeInterval(5), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", listeningTCPPorts: [47990], listeningLoopbackTCPPorts: [47990]),
            RawSunshineProcessCandidate(pid: 302, ppid: 300, ruid: uid, startTime: t0.addingTimeInterval(20), executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine", listeningTCPPorts: [], listeningLoopbackTCPPorts: [])
        ]
        guard case .singleActive(let chosen) = SystemDiagnostics.resolveSunshineProcesses(candidates: forked, sysctlSucceeded: true, currentUID: uid, expectedWebPort: 47990) else {
            return XCTFail("Expected singleActive leaf 301")
        }
        XCTAssertEqual(chosen.pid, 301)
        XCTAssertEqual(chosen.chainPIDs, [300, 301], "Sibling leaf 302 must NOT be in chainPIDs")
    }

    func testEndpointResolverRejectsUntrustedBinaryAndRelativeConfigPath() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let confURL = dir.appendingPathComponent("sunshine.conf")
        try "".write(to: confURL, atomically: true, encoding: .utf8)

        let untrusted = SunshineProcessInfo(
            pid: 600, ppid: 1, startTime: Date(),
            executablePath: "/tmp/evil/sunshine",
            installKind: .other,
            listeningTCPPorts: [47990],
            listeningLoopbackTCPPorts: [47990]
        )
        let untrustedResolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: confURL,
            syncServerPortProvider: { 48100 },
            processDiscovery: { _ in .singleActive(untrusted) }
        )
        XCTAssertEqual(untrustedResolver.resolveVerifiedEndpoint(), .unverified(reasonCode: "untrusted_executable_path"))

        let relativeConf = SunshineProcessInfo(
            pid: 601, ppid: 1, startTime: Date(),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990],
            listeningLoopbackTCPPorts: [47990],
            configPathArgument: "custom.conf"
        )
        let relResolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: confURL,
            syncServerPortProvider: { 48100 },
            processDiscovery: { _ in .singleActive(relativeConf) }
        )
        XCTAssertEqual(relResolver.resolveVerifiedEndpoint(), .unverified(reasonCode: "relative_config_path_unsupported"))
    }

    func testManualRestartSharesCooldownAndBlockedResetSkipsRestart() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("companion.log"))
        let clock = MutableDateClock(Date(timeIntervalSince1970: 5000))
        let uptime = MutableUptime(100)
        final class BoolFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var val = true
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return val }
            func set(_ v: Bool) { lock.lock(); val = v; lock.unlock() }
        }
        let allowCreate = BoolFlag()
        let driver = SyncMockDisplayDriver()
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: SyncNoOpPowerDriver(), logger: logger),
            virtualDisplayCreationAllowed: { allowCreate.get() },
            logger: logger,
            clock: { clock.now },
            persistentStandby: true
        )
        let actions = SyncMockActions()
        actions.discovery = .singleActive(SunshineProcessInfo(
            pid: 700, ppid: 1, startTime: Date(timeIntervalSince1970: 4000),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        ))
        actions.idleState = .idle
        let coordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: actions,
            logger: logger,
            clock: { clock.now },
            uptimeProvider: { uptime.value },
            sleepSeconds: { _ in },
            minimumAutoRestartInterval: 30.0,
            environment: [:]
        )

        _ = manager.ensureStandbyDisplay(reason: "app_launch", allowAutoSunshineSync: false)
        await coordinator.requestManualRestart(forceEvenIfAligned: false)
        XCTAssertEqual(actions.restRestartCount, 1)

        // Recreate display (new generation) only 5s later: shared global cooldown must block auto-restart!
        uptime.advance(5)
        _ = manager.resetAndRecreateStandbyDisplay(reason: "test_new_gen", allowAutoSunshineSync: false)
        await coordinator.recheckNow(allowAutoRestart: true)
        XCTAssertEqual(actions.restRestartCount, 1, "Manual restart must share global cooldown with automatic restart")

        // When entitlement blocks reset, resetVirtualDisplayAndSyncSunshine must NOT restart Sunshine!
        allowCreate.set(false)
        let blocked = await coordinator.resetVirtualDisplayAndSyncSunshine()
        XCTAssertEqual(blocked, .blockedByEntitlement)
        XCTAssertEqual(actions.restRestartCount, 1)
    }

    func testRestartAPIRefusesWhenExpectedTargetChangedBeforePost() async {
        let proc = SunshineProcessInfo(
            pid: 801, ppid: 1, startTime: Date(timeIntervalSince1970: 9000),
            executablePath: "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            installKind: .appBundle,
            listeningTCPPorts: [47990]
        )
        let resolver = SyncStubResolver(resolution: .verified(
            baseURL: URL(string: "https://127.0.0.1:47990")!,
            webPort: 47990,
            process: proc,
            configURL: URL(fileURLWithPath: "/tmp/sunshine.conf")
        ))
        let transport = SyncStubTransport()
        let api = SunshineAPIClient(
            credentialStore: SyncInMemoryCredStore(),
            transport: transport,
            endpointResolver: resolver
        )
        let res = await api.restartSunshineAndVerify(
            minimumStartTime: Date(timeIntervalSince1970: 9000),
            timeoutSeconds: 1.0,
            expectedTarget: (pid: 800, startTime: Date(timeIntervalSince1970: 8000))
        )
        if case .success = res {
            XCTFail("Expected target mismatch refusal before sending POST /api/restart")
        }
        XCTAssertEqual(transport.callCount, 0)
    }
}
