import XCTest
@testable import SunDeckCore

private final class MockSunshineStatusProvider: SunshineStatusProviding, @unchecked Sendable {
    var currentState: SunshineActivityState = .idle

    func queryActivityState() -> SunshineActivityState {
        currentState
    }
}

private final class MutableClock: @unchecked Sendable {
    var now: Date = Date(timeIntervalSince1970: 1_700_000_000)

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

private final class StateBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class MockDisplayDriverForWatchdog: VirtualDisplayDriver, @unchecked Sendable {
    var invalidateCount = 0

    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool {
        true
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
        CreatedVirtualDisplayResult(
            displayID: 99,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            maxPixelsWide: max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide),
            maxPixelsHigh: max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh),
            applyPlanInPlace: { newPlan, _ in
                AppliedDisplayMode(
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
        false
    }
}

final class SunshineWatchdogTests: XCTestCase {
    func testAppCatalogAndServiceConfigCannotReportAnIdleStream() {
        let catalog = Data(#"{"status":true,"apps":[{"name":"Desktop"}]}"#.utf8)
        let config = Data(#"{"status":true,"running":false}"#.utf8)
        let invalidCount = Data(#"{"active_sessions":false}"#.utf8)
        let idle = Data(#"{"active_sessions":0}"#.utf8)
        let streaming = Data(#"{"active_sessions":1}"#.utf8)

        XCTAssertNil(DefaultSunshineStatusProvider.activityState(from: catalog))
        XCTAssertNil(DefaultSunshineStatusProvider.activityState(from: config))
        XCTAssertNil(DefaultSunshineStatusProvider.activityState(from: invalidCount))
        XCTAssertEqual(DefaultSunshineStatusProvider.activityState(from: idle), .idle)
        XCTAssertEqual(DefaultSunshineStatusProvider.activityState(from: streaming), .activeStream)
    }

    func testIdleTimeoutTriggersAfter30Seconds() {
        let provider = MockSunshineStatusProvider()
        provider.currentState = .idle
        let clock = MutableClock()

        let watchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 60.0,
            timeoutSeconds: 30.0,
            disabled: false,
            clock: { clock.now }
        )

        let timedOut = StateBox(false)
        watchdog.startMonitoring { timedOut.value = true }
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertFalse(watchdog.evaluateTickNow())
        clock.advance(by: 29.0)
        XCTAssertFalse(watchdog.evaluateTickNow())
        clock.advance(by: 1.0)
        XCTAssertTrue(watchdog.evaluateTickNow())
        XCTAssertTrue(timedOut.value)
    }

    func testActiveStreamResetsInactivityWindow() {
        let provider = MockSunshineStatusProvider()
        provider.currentState = .processDown
        let clock = MutableClock()

        let watchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 60.0,
            timeoutSeconds: 30.0,
            disabled: false,
            clock: { clock.now }
        )

        let timeoutCount = StateBox(0)
        watchdog.startMonitoring { timeoutCount.value += 1 }
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertFalse(watchdog.evaluateTickNow())
        clock.advance(by: 25.0)
        XCTAssertFalse(watchdog.evaluateTickNow())

        // Stream resumes -> resets timer.
        provider.currentState = .activeStream
        clock.advance(by: 1.0)
        XCTAssertFalse(watchdog.evaluateTickNow())

        // Goes idle again -> needs another full 30s.
        provider.currentState = .idle
        clock.advance(by: 1.0)
        XCTAssertFalse(watchdog.evaluateTickNow())
        clock.advance(by: 29.0)
        XCTAssertFalse(watchdog.evaluateTickNow())
        clock.advance(by: 1.0)
        XCTAssertTrue(watchdog.evaluateTickNow())
        XCTAssertEqual(timeoutCount.value, 1)
    }

    func testStopMonitoringAndDisabledModePreventTimeout() {
        let provider = MockSunshineStatusProvider()
        provider.currentState = .processDown
        let clock = MutableClock()

        let watchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 60.0,
            timeoutSeconds: 30.0,
            disabled: false,
            clock: { clock.now }
        )

        let timedOut = StateBox(false)
        watchdog.startMonitoring { timedOut.value = true }
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertFalse(watchdog.evaluateTickNow())
        watchdog.stopMonitoring()
        clock.advance(by: 60.0)
        XCTAssertFalse(watchdog.evaluateTickNow())
        XCTAssertFalse(timedOut.value)

        let disabledWatchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 60.0,
            timeoutSeconds: 1.0,
            disabled: true,
            clock: { clock.now }
        )
        let disabledTriggered = StateBox(false)
        disabledWatchdog.startMonitoring { disabledTriggered.value = true }
        Thread.sleep(forTimeInterval: 0.05)
        clock.advance(by: 100.0)
        XCTAssertFalse(disabledWatchdog.evaluateTickNow())
        XCTAssertFalse(disabledTriggered.value)
    }

    func testVirtualDisplayManagerRespectsEnableWatchdogFlag() {
        let provider = MockSunshineStatusProvider()
        provider.currentState = .processDown
        let driver = MockDisplayDriverForWatchdog()
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-watchdog-mgr-\(UUID().uuidString.prefix(8)).log")
        defer { try? FileManager.default.removeItem(at: logURL) }

        let watchdog = SunshineWatchdog(
            provider: provider,
            pollInterval: 0.05,
            timeoutSeconds: 0.12,
            disabled: false
        )
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: StructuredLogger(logFileURL: logURL),
            persistentStandby: false
        )

        let manualReq = SessionStartRequest(
            clientWidth: 2560,
            clientHeight: 1600,
            clientFPS: 60,
            hdr: false,
            appName: "MenuBarTest"
        )
        _ = manager.sessionStart(manualReq, enableWatchdog: false)
        Thread.sleep(forTimeInterval: 0.30)

        XCTAssertEqual(manager.currentState().activeDisplayId, 99)
        XCTAssertEqual(driver.invalidateCount, 0)

        let ipcReq = SessionStartRequest(
            clientWidth: 2560,
            clientHeight: 1600,
            clientFPS: 60,
            hdr: false,
            appName: "Desktop"
        )
        _ = manager.sessionStart(ipcReq, enableWatchdog: true)
        Thread.sleep(forTimeInterval: 0.35)

        XCTAssertNil(manager.currentState().activeDisplayId)
        XCTAssertEqual(driver.invalidateCount, 1)
    }
}
