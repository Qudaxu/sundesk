import XCTest
@testable import SunDeckCore

private final class MockIOPMAssertionDriver: IOPMAssertionDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: UInt32 = 100
    var activeAssertions: [UInt32: (kind: PowerAssertionKind, reason: String)] = [:]
    var createdHistory: [(id: UInt32, kind: PowerAssertionKind, reason: String)] = []
    var releasedIDs: [UInt32] = []
    var failOnKind: PowerAssertionKind?

    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        if failOnKind == kind {
            throw PowerAssertionError.createFailed(kind: kind, code: -536870212)
        }
        let id = nextID
        nextID += 1
        activeAssertions[id] = (kind, reason)
        createdHistory.append((id, kind, reason))
        return id
    }

    func releaseAssertion(id: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        releasedIDs.append(id)
        return activeAssertions.removeValue(forKey: id) != nil
    }

    func activeCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return activeAssertions.count
    }

    func activeKinds() -> Set<PowerAssertionKind> {
        lock.lock()
        defer { lock.unlock() }
        return Set(activeAssertions.values.map(\.kind))
    }
}

private final class StubDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var nextID: CGDirectDisplayID = 55
    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool { true }
    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? { nil }
    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        let id = nextID
        nextID += 1
        return CreatedVirtualDisplayResult(
            displayID: id,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            applyPlanInPlace: { newPlan, _ in
                AppliedDisplayMode(
                    logicalWidth: newPlan.targetLogicalWidth,
                    logicalHeight: newPlan.targetLogicalHeight,
                    pixelWidth: newPlan.targetLogicalWidth,
                    pixelHeight: newPlan.targetLogicalHeight,
                    hiDPI: newPlan.hiDPI,
                    refreshRate: newPlan.refreshRate
                )
            },
            invalidate: {}
        )
    }
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool { true }
}

private final class StubWatchdogProvider: SunshineStatusProviding, @unchecked Sendable {
    var state: SunshineActivityState = .idle
    func queryActivityState() -> SunshineActivityState { state }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ initial: Date) { self.current = initial }
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

final class PowerAssertionManagerTests: XCTestCase {
    func testSessionAssertionsAreIdempotentAtomicAndIndependentFromIdleSwitch() {
        let driver = MockIOPMAssertionDriver()
        let manager = PowerAssertionManager(driver: driver)

        XCTAssertFalse(manager.isSessionAssertionActive)
        XCTAssertFalse(manager.isAnyAssertionActive)

        // Idempotent acquire: acquires System + Display once.
        XCTAssertTrue(manager.acquireSessionAssertions(reason: "Stream 1"))
        XCTAssertTrue(manager.acquireSessionAssertions(reason: "Stream 1 Again"))
        XCTAssertEqual(driver.activeCount(), 2)
        XCTAssertEqual(driver.activeKinds(), [.preventUserIdleSystemSleep, .preventUserIdleDisplaySleep])
        XCTAssertTrue(manager.isSessionAssertionActive)

        // Enable independent idle keep-awake switch.
        XCTAssertTrue(manager.setIdleKeepAwake(true))
        XCTAssertEqual(driver.activeCount(), 3)
        XCTAssertTrue(manager.isIdleKeepAwakeEnabled)

        // Releasing session assertions must keep idle keep-awake active.
        XCTAssertTrue(manager.releaseSessionAssertions(reason: "session_stop"))
        XCTAssertFalse(manager.isSessionAssertionActive)
        XCTAssertTrue(manager.isIdleKeepAwakeEnabled)
        XCTAssertTrue(manager.isAnyAssertionActive)
        XCTAssertEqual(driver.activeCount(), 1)
        XCTAssertEqual(driver.activeKinds(), [.preventUserIdleSystemSleep])

        // Releasing session assertions again returns false (already released).
        XCTAssertFalse(manager.releaseSessionAssertions(reason: "session_stop_repeat"))

        // releaseAll releases idle keep-awake too.
        manager.releaseAll(reason: "shutdown")
        XCTAssertFalse(manager.isAnyAssertionActive)
        XCTAssertEqual(driver.activeCount(), 0)
    }

    func testPartialAcquisitionRollsBackWhenDisplayAssertionFails() {
        let driver = MockIOPMAssertionDriver()
        driver.failOnKind = .preventUserIdleDisplaySleep
        let manager = PowerAssertionManager(driver: driver)

        XCTAssertFalse(manager.acquireSessionAssertions())
        XCTAssertEqual(driver.activeCount(), 0)
        XCTAssertFalse(manager.isSessionAssertionActive)
        XCTAssertNotNil(manager.currentSnapshot().lastError)
    }

    func testVirtualDisplayLifecycleWatchdogAndShutdownReleaseAssertions() {
        let driver = MockIOPMAssertionDriver()
        let powerManager = PowerAssertionManager(driver: driver)
        let provider = StubWatchdogProvider()
        let clock = MutableClock(Date(timeIntervalSince1970: 1_700_000_000))
        let watchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 1.0,
            timeoutSeconds: 30.0,
            disabled: false,
            clock: { clock.now() }
        )
        let vdm = VirtualDisplayManager(
            driver: StubDisplayDriver(),
            watchdog: watchdog,
            powerManager: powerManager,
            persistentStandby: false
        )

        // session_start acquires session assertions.
        let startResp = vdm.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60),
            enableWatchdog: true
        )
        guard case .sessionStart(let started) = startResp else {
            return XCTFail("Expected sessionStart response")
        }
        XCTAssertEqual(started.powerAssertionActive, true)
        XCTAssertEqual(driver.activeCount(), 2)

        // status reports power_assertion_active == true.
        if case .status(let statusRes) = vdm.status(StatusRequest()) {
            XCTAssertTrue(statusRes.powerAssertionActive)
        } else {
            XCTFail("Expected status response")
        }

        // Wait until watchdog timer initializes, then advance clock past 30s timeout.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        _ = watchdog.evaluateTickNow()
        clock.advance(by: 31.0)
        XCTAssertTrue(watchdog.evaluateTickNow())

        // Watchdog timeout triggers sessionStop -> releases both IOKit assertions.
        XCTAssertEqual(driver.activeCount(), 0)
        XCTAssertFalse(powerManager.isSessionAssertionActive)

        // Idle keep-awake survives sessionStop, but shutdown releases everything.
        XCTAssertTrue(powerManager.setIdleKeepAwake(true))
        XCTAssertEqual(driver.activeCount(), 1)
        vdm.shutdown()
        XCTAssertEqual(driver.activeCount(), 0)
    }

    func testLiveIOPMAssertionDriverCreatesAndReleasesKernelAssertions() throws {
        let pm = PowerAssertionManager(driver: LiveIOPMAssertionDriver())
        let marker = "SunDeck XCTest IOKit \(UUID().uuidString.prefix(8))"
        XCTAssertTrue(pm.acquireSessionAssertions(reason: marker))
        defer { _ = pm.releaseSessionAssertions(reason: "test_cleanup") }

        let procDuring = Process()
        procDuring.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        procDuring.arguments = ["-g", "assertions"]
        let pipeDuring = Pipe()
        procDuring.standardOutput = pipeDuring
        try procDuring.run()
        procDuring.waitUntilExit()
        let outDuring = String(data: pipeDuring.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertTrue(outDuring.contains("PreventUserIdleSystemSleep") && outDuring.contains(marker))
        XCTAssertTrue(outDuring.contains("PreventUserIdleDisplaySleep") && outDuring.contains(marker))

        XCTAssertTrue(pm.releaseSessionAssertions(reason: "test_done"))

        let procAfter = Process()
        procAfter.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        procAfter.arguments = ["-g", "assertions"]
        let pipeAfter = Pipe()
        procAfter.standardOutput = pipeAfter
        try procAfter.run()
        procAfter.waitUntilExit()
        let outAfter = String(data: pipeAfter.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertFalse(outAfter.contains(marker))
    }
}
