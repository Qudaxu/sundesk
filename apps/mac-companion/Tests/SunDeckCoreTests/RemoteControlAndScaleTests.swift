import Foundation
import XCTest
@testable import SunDeckCore

private final class RCNoOpPowerDriver: IOPMAssertionDriver, @unchecked Sendable {
    private var nextID: UInt32 = 1
    var failCreate = false
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        if failCreate {
            throw PowerAssertionError.createFailed(kind: kind, code: -1)
        }
        defer { nextID += 1 }
        return nextID
    }
    func releaseAssertion(id: UInt32) -> Bool { true }
}

private final class RCMockDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var nextID: CGDirectDisplayID = 88
    var online = true
    var failInPlace = false
    var inPlaceCount = 0

    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool { online }
    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? { nil }

    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        let id = nextID
        nextID += 1
        let maxW = max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide)
        let maxH = max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh)
        return CreatedVirtualDisplayResult(
            displayID: id,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            maxPixelsWide: maxW,
            maxPixelsHigh: maxH,
            applyPlanInPlace: { [weak self] newPlan, _ in
                guard let self else { throw NSError(domain: "mock", code: 1) }
                if self.failInPlace {
                    throw NSError(domain: "mock", code: 2, userInfo: [NSLocalizedDescriptionKey: "simulated failure"])
                }
                self.inPlaceCount += 1
                return AppliedDisplayMode(
                    logicalWidth: newPlan.targetLogicalWidth,
                    logicalHeight: newPlan.targetLogicalHeight,
                    pixelWidth: newPlan.targetLogicalWidth * (newPlan.hiDPI ? 2 : 1),
                    pixelHeight: newPlan.targetLogicalHeight * (newPlan.hiDPI ? 2 : 1),
                    hiDPI: newPlan.hiDPI,
                    refreshRate: newPlan.refreshRate
                )
            },
            invalidate: {}
        )
    }

    @discardableResult
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool { true }
}

final class RemoteControlAndScaleTests: XCTestCase {
    func testAvailableScaleModesAndInPlaceApplyScaleMode() {
        XCTAssertEqual(
            HiDPICalculator.availableScaleModes(clientWidth: 2560, clientHeight: 1600, dynamicHiDPIAllowed: true),
            [.auto, .hidpi2x, .hidpi1_5x, .hidpi1_25x, .native1x]
        )
        XCTAssertEqual(
            HiDPICalculator.availableScaleModes(clientWidth: 3840, clientHeight: 2160, dynamicHiDPIAllowed: true),
            [.auto, .hidpi3x, .hidpi2x, .hidpi1_5x, .hidpi1_25x, .native1x]
        )
        XCTAssertEqual(
            HiDPICalculator.availableScaleModes(clientWidth: 2560, clientHeight: 1600, dynamicHiDPIAllowed: false),
            [.native1x]
        )

        final class BoolBox: @unchecked Sendable {
            var value = true
        }
        let allowDynamic = BoolBox()
        let driver = RCMockDisplayDriver()
        let mgr = VirtualDisplayManager(
            driver: driver,
            powerManager: PowerAssertionManager(driver: RCNoOpPowerDriver()),
            dynamicHiDPIAllowed: { allowDynamic.value },
            persistentStandby: true
        )

        mgr.ensureStandbyDisplay()
        // Standby cannot apply dynamic scale mode
        if case .failure(let err) = mgr.applyScaleMode(.hidpi2x) {
            XCTAssertEqual(err.error.code, .controlDisplayNotActive)
        } else {
            XCTFail("Expected CONTROL_DISPLAY_NOT_ACTIVE on standby display")
        }

        // Start streaming session -> in-place scale switch keeps displayID identical
        _ = mgr.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .auto),
            enableWatchdog: false
        )
        let startSnap = mgr.currentState()
        XCTAssertEqual(startSnap.logicalWidth, 1280)
        XCTAssertEqual(startSnap.logicalHeight, 800)

        guard case .success(let scaledSnap) = mgr.applyScaleMode(.hidpi1_5x) else {
            return XCTFail("Expected in-place scale switch to succeed")
        }
        XCTAssertEqual(scaledSnap.activeDisplayId, startSnap.activeDisplayId)
        XCTAssertEqual(scaledSnap.logicalWidth, 1706)
        XCTAssertEqual(scaledSnap.logicalHeight, 1066)
        XCTAssertEqual(scaledSnap.scaleMode, .hidpi1_5x)

        // Strict Free blocks non-1x scale mode but permits native1x
        allowDynamic.value = false
        if case .failure(let gateErr) = mgr.applyScaleMode(.hidpi2x) {
            XCTAssertEqual(gateErr.error.code, .licenseProRequired)
        } else {
            XCTFail("Expected LICENSE_PRO_REQUIRED")
        }
        guard case .success(let nativeSnap) = mgr.applyScaleMode(.native1x) else {
            return XCTFail("Expected native1x to remain free")
        }
        XCTAssertEqual(nativeSnap.logicalWidth, 2560)
        XCTAssertFalse(nativeSnap.hiDPI)

        // Driver failure returns CONTROL_APPLY_FAILED
        driver.failInPlace = true
        if case .failure(let failErr) = mgr.applyScaleMode(.native1x) {
            XCTAssertEqual(failErr.error.code, .controlApplyFailed)
        } else {
            XCTFail("Expected CONTROL_APPLY_FAILED")
        }
        mgr.shutdown()
    }

    func testStrictWebSocketMessageDecodeValidation() throws {
        // Empty changes rejected
        let emptyChanges = #"{"type":"remote_control_request","request_id":"550e8400-e29b-41d4-a716-446655440101","action":"update","session_id":"550e8400-e29b-41d4-a716-446655440102","changes":{},"timestamp":1733100000}"#
        XCTAssertThrowsError(try ClipboardWSMessage.decodeStrict(from: Data(emptyChanges.utf8)))

        // Unknown field inside changes -> CONTROL_UNSUPPORTED_FIELD
        let unknownField = #"{"type":"remote_control_request","request_id":"550e8400-e29b-41d4-a716-446655440101","action":"update","session_id":"550e8400-e29b-41d4-a716-446655440102","changes":{"unknown_knob":true},"timestamp":1733100000}"#
        do {
            _ = try ClipboardWSMessage.decodeStrict(from: Data(unknownField.utf8))
            XCTFail("Expected unknown field inside changes to fail")
        } catch let err as SyncProtocolError {
            XCTAssertEqual(err.code, .controlUnsupportedField)
        }

        // External download_url rejected
        let badOffer = #"{"type":"file_offer","transfer_id":"550e8400-e29b-41d4-a716-446655440201","file_name":"a.pdf","size_bytes":100,"sha256":"\#(String(repeating: "a", count: 64))","download_url":"https://evil.example/a.pdf","expires_at":1733100300,"timestamp":1733100000}"#
        XCTAssertThrowsError(try ClipboardWSMessage.decodeStrict(from: Data(badOffer.utf8)))
    }

    func testLiveRemoteControlBridgeCombinedUpdateIsAllOrNothingOnFallibleErrors() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-rc-atomic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let powerDriver = RCNoOpPowerDriver()
        let powerManager = PowerAssertionManager(driver: powerDriver)
        let displayDriver = RCMockDisplayDriver()
        let displayManager = VirtualDisplayManager(
            driver: displayDriver,
            powerManager: powerManager,
            persistentStandby: true
        )
        displayManager.ensureStandbyDisplay()
        _ = displayManager.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .auto),
            enableWatchdog: false
        )
        defer { displayManager.shutdown() }

        let logger = StructuredLogger(logFileURL: tmpRoot.appendingPathComponent("companion.log"))
        let prefsStore = MacInputPreferencesStore(fileURL: tmpRoot.appendingPathComponent("mac_input_config.json"))
        let inputInterceptor = MacInputInterceptor(logger: logger, store: prefsStore)
        inputInterceptor.setMode(.uuOffice)

        let bridge = SyncRemoteControlBridge.live(
            displayManager: displayManager,
            inputInterceptor: inputInterceptor,
            powerManager: powerManager
        )

        final class BoolBox: @unchecked Sendable {
            var value = true
            var changed = false
        }
        let clipBox = BoolBox()
        let license = SyncLicenseInfo(
            tier: "pro",
            capabilities: SyncCapabilities(),
            strictGateEnforced: true
        )
        let combined = RemoteControlChanges(
            keymapMode: .bypass,
            keymapPaused: true,
            preventSleepEnabled: true,
            displayScaleMode: .hidpi1_5x,
            clipboardSyncEnabled: false
        )

        // Case A: prevent_sleep_enabled fails -> display, keymap, power, clipboard remain untouched
        powerDriver.failCreate = true
        let resA = bridge.applyChanges(combined, clipBox.value, license) { enabled in
            clipBox.value = enabled
            clipBox.changed = true
        }
        guard case .failure(let failA) = resA else {
            return XCTFail("Expected combined update to fail when idle keep-awake fails")
        }
        XCTAssertEqual(failA.rejectedFields, [.preventSleepEnabled])
        XCTAssertEqual(failA.error.code, .controlApplyFailed)
        XCTAssertEqual(displayManager.currentState().scaleMode, .auto)
        XCTAssertEqual(inputInterceptor.currentSnapshot().activeMode, .uuOffice)
        XCTAssertFalse(inputInterceptor.currentSnapshot().isPaused)
        XCTAssertFalse(powerManager.currentSnapshot().idleKeepAwakeEnabled)
        XCTAssertFalse(clipBox.changed)

        // Case B: prevent_sleep_enabled succeeds then display_scale_mode fails -> prevent_sleep rolls back
        powerDriver.failCreate = false
        displayDriver.failInPlace = true
        let resB = bridge.applyChanges(combined, clipBox.value, license) { enabled in
            clipBox.value = enabled
            clipBox.changed = true
        }
        guard case .failure(let failB) = resB else {
            return XCTFail("Expected combined update to fail when display scaling fails")
        }
        XCTAssertEqual(failB.rejectedFields, [.displayScaleMode])
        XCTAssertEqual(failB.error.code, .controlApplyFailed)
        XCTAssertFalse(powerManager.currentSnapshot().idleKeepAwakeEnabled)
        XCTAssertEqual(displayManager.currentState().scaleMode, .auto)
        XCTAssertEqual(inputInterceptor.currentSnapshot().activeMode, .uuOffice)
        XCTAssertFalse(inputInterceptor.currentSnapshot().isPaused)
        XCTAssertFalse(clipBox.changed)
    }
}
