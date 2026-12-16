import XCTest
import Darwin
@testable import SunDeckCore

private final class TestNoOpPowerDriver: IOPMAssertionDriver, @unchecked Sendable {
    private var nextID: UInt32 = 1
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }
    func releaseAssertion(id: UInt32) -> Bool { true }
}

private final class MockVirtualDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var nextDisplayID: CGDirectDisplayID = 77
    var createCount = 0
    var inPlaceUpdateCount = 0
    var invalidateCount = 0
    var restoreCount = 0
    var activeBackingCanvas: (width: Int, height: Int)?
    var onlineDisplayIDs: Set<CGDirectDisplayID> = []
    var simulateAllOnline = true
    var restoreReturnValue = true
    var lastWaitForVirtualDisplayOffline: Bool?
    var inPlaceMakeMainHistory: [Bool] = []
    var failNextInPlaceUpdate = false

    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool {
        simulateAllOnline || onlineDisplayIDs.contains(displayID)
    }

    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? {
        DisplaySnapshot(
            mainDisplayUUID: "MOCK-UUID",
            mainDisplayID: 1,
            displays: [
                DisplaySnapshotEntry(
                    displayID: 1,
                    uuidString: "MOCK-UUID",
                    vendorNumber: 1,
                    modelNumber: 1,
                    serialNumber: 1,
                    origin: .zero,
                    isMain: true
                )
            ]
        )
    }

    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        createCount += 1
        activeBackingCanvas = backingCanvasSize
        let assigned = nextDisplayID
        nextDisplayID += 1
        onlineDisplayIDs.insert(assigned)
        let maxW = max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide)
        let maxH = max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh)

        return CreatedVirtualDisplayResult(
            displayID: assigned,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            maxPixelsWide: maxW,
            maxPixelsHigh: maxH,
            applyPlanInPlace: { [weak self] newPlan, makeMainOnUpdate in
                guard let self else {
                    throw NSError(domain: "mock", code: 1)
                }
                if self.failNextInPlaceUpdate {
                    self.failNextInPlaceUpdate = false
                    throw DisplayTopologyError.displayNotOnline(assigned)
                }
                self.inPlaceUpdateCount += 1
                self.inPlaceMakeMainHistory.append(makeMainOnUpdate)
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
                self?.onlineDisplayIDs.remove(assigned)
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
        restoreCount += 1
        lastWaitForVirtualDisplayOffline = waitForVirtualDisplayOffline
        return restoreReturnValue
    }
}

final class IPCServerTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sd-test-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sendNDJSON(_ line: String, to socketPath: String) throws -> [String: Any] {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(rc, 0, "connect failed with errno \(errno)")

        let data = Array((line + "\n").utf8)
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, data.count) }
        XCTAssertEqual(written, data.count)

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            if let nl = chunk[0..<n].firstIndex(of: 0x0A) {
                responseData.append(contentsOf: chunk[0..<nl])
                break
            }
            responseData.append(contentsOf: chunk[0..<n])
        }

        let obj = try JSONSerialization.jsonObject(with: responseData)
        return try XCTUnwrap(obj as? [String: Any])
    }

    func testSocketPermissionsAndFullSessionLifecycle() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketDir = tempDir.appendingPathComponent("sockdir")
        let socketPath = "/tmp/sd-ipc-\(UUID().uuidString.prefix(8)).sock"
        defer { Darwin.unlink(socketPath) }

        let logURL = tempDir.appendingPathComponent("companion.log")
        let logger = StructuredLogger(logFileURL: logURL)
        let driver = MockVirtualDisplayDriver()
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            powerManager: PowerAssertionManager(driver: TestNoOpPowerDriver(), logger: logger),
            logger: logger,
            persistentStandby: false
        )

        let dirSocketPath = socketDir.appendingPathComponent("s.sock").path
        let dirServer = IPCServer(socketPath: dirSocketPath, logger: logger) { manager.handleIPCRequest($0) }
        try dirServer.start()
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: socketDir.path)
        let sockAttrs = try FileManager.default.attributesOfItem(atPath: dirSocketPath)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((sockAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        dirServer.stop()

        let server = IPCServer(socketPath: socketPath, logger: logger) { manager.handleIPCRequest($0) }
        try server.start()
        defer { server.stop() }

        // 1. Status when inactive must serialize active_display_id as explicit JSON null
        let statusEmpty = try sendNDJSON(#"{"action":"status"}"#, to: socketPath)
        XCTAssertEqual(statusEmpty["ok"] as? Bool, true)
        XCTAssertTrue(statusEmpty.keys.contains("active_display_id"))
        XCTAssertTrue(statusEmpty["active_display_id"] is NSNull)
        XCTAssertEqual(statusEmpty["power_assertion_active"] as? Bool, false)
        XCTAssertEqual(statusEmpty["companion_version"] as? String, SunDeckVersion.current)

        // 2. session_stop when inactive must serialize destroyed_display_id as explicit JSON null
        let stopEmpty = try sendNDJSON(#"{"action":"session_stop"}"#, to: socketPath)
        XCTAssertEqual(stopEmpty["ok"] as? Bool, true)
        XCTAssertTrue(stopEmpty.keys.contains("destroyed_display_id"))
        XCTAssertTrue(stopEmpty["destroyed_display_id"] is NSNull)
        XCTAssertEqual(stopEmpty["power_assertion_released"] as? Bool, false)

        // 3. session_start
        let startRes = try sendNDJSON(
            #"{"action":"session_start","client_width":2560,"client_height":1600,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#,
            to: socketPath
        )
        XCTAssertEqual(startRes["ok"] as? Bool, true)
        XCTAssertEqual(startRes["display_id"] as? Int, 77)
        XCTAssertEqual(startRes["applied_logical_width"] as? Int, 1280)
        XCTAssertEqual(startRes["applied_logical_height"] as? Int, 800)
        XCTAssertEqual(startRes["hidpi"] as? Bool, true)
        XCTAssertEqual(startRes["power_assertion_active"] as? Bool, true)

        // 4. Larger resolution (3840x2160 > 2560x1600) in ephemeral mode replaces display cleanly
        let replaceRes = try sendNDJSON(
            #"{"action":"session_start","client_width":3840,"client_height":2160,"client_fps":120,"hdr":true,"app_name":"Xcode"}"#,
            to: socketPath
        )
        XCTAssertEqual(replaceRes["ok"] as? Bool, true)
        XCTAssertEqual(replaceRes["display_id"] as? Int, 78)
        XCTAssertEqual(driver.invalidateCount, 1)

        // 5. session_stop destroys active display in ephemeral mode and releases power assertion
        let stopRes = try sendNDJSON(#"{"action":"session_stop","reason":"sunshine_undo"}"#, to: socketPath)
        XCTAssertEqual(stopRes["ok"] as? Bool, true)
        XCTAssertEqual(stopRes["destroyed_display_id"] as? Int, 78)
        XCTAssertEqual(stopRes["power_assertion_released"] as? Bool, true)
        XCTAssertEqual(driver.invalidateCount, 2)
    }

    func testCLIWithSimulatedDisplayAndRepeatedUndo() throws {
        guard let cli = ProcessInfo.processInfo.environment["SUNDECK_TEST_CLI"] else {
            throw XCTSkip("Set SUNDECK_TEST_CLI to the built sundeck-cli executable")
        }
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let socket = tempDir.appendingPathComponent("cli.sock").path
        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("host.log"))
        let driver = MockVirtualDisplayDriver()
        let manager = VirtualDisplayManager(
            driver: driver, watchdog: SunshineWatchdog(disabled: true, logger: logger),
            powerManager: PowerAssertionManager(driver: TestNoOpPowerDriver(), logger: logger),
            logger: logger, persistentStandby: false
        )
        let server = IPCServer(socketPath: socket, logger: logger) { manager.handleIPCRequest($0) }
        try server.start()
        defer { server.stop() }

        func run(_ args: String...) throws -> [String: Any] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args + ["--strict"]
            process.environment = [
                "SUNDECK_SOCKET_PATH": socket, "SUNDECK_LOG_DIR": tempDir.path,
                "SUNSHINE_CLIENT_WIDTH": "2560", "SUNSHINE_CLIENT_HEIGHT": "1600",
                "SUNSHINE_CLIENT_FPS": "60", "SUNSHINE_APP_NAME": "Desktop"
            ]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(reply["ok"] as? Bool, true)
            return reply
        }

        let start = try run("session", "start")
        XCTAssertEqual(start["applied_logical_width"] as? Int, 1280)
        XCTAssertEqual(start["applied_logical_height"] as? Int, 800)
        let display = try XCTUnwrap(start["display_id"] as? Int)
        XCTAssertEqual(try run("status")["active_display_id"] as? Int, display)
        XCTAssertEqual(try run("session", "stop")["destroyed_display_id"] as? Int, display)
        XCTAssertTrue(try run("session", "stop")["destroyed_display_id"] is NSNull)
        XCTAssertTrue(try run("status")["active_display_id"] is NSNull)
        XCTAssertEqual(driver.invalidateCount, 1)
    }

    func testPersistentStandbyReusesDisplayIDInPlace() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = "/tmp/sd-pers-\(UUID().uuidString.prefix(8)).sock"
        defer { Darwin.unlink(socketPath) }

        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("companion.log"))
        let driver = MockVirtualDisplayDriver()
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: logger,
            persistentStandby: true
        )

        manager.ensureStandbyDisplay()
        XCTAssertEqual(driver.createCount, 1)
        XCTAssertEqual(manager.currentState().activeDisplayId, 77)
        XCTAssertTrue(manager.currentState().isStandby)

        let server = IPCServer(socketPath: socketPath, logger: logger) { manager.handleIPCRequest($0) }
        try server.start()
        defer { server.stop() }

        let payloads = [
            #"{"action":"session_start","client_width":3120,"client_height":2080,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#,
            #"{"action":"session_start","client_width":2560,"client_height":1600,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#,
            #"{"action":"session_start","client_width":1179,"client_height":2556,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#
        ]

        for payload in payloads {
            let res = try sendNDJSON(payload, to: socketPath)
            XCTAssertEqual(res["ok"] as? Bool, true)
            XCTAssertEqual(res["display_id"] as? Int, 77)
        }
        XCTAssertEqual(driver.createCount, 1)
        XCTAssertEqual(driver.inPlaceUpdateCount, 3)
        XCTAssertEqual(driver.invalidateCount, 0)
        XCTAssertFalse(manager.currentState().isStandby)

        let stopRes = try sendNDJSON(#"{"action":"session_stop","reason":"sunshine_undo"}"#, to: socketPath)
        XCTAssertEqual(stopRes["ok"] as? Bool, true)
        XCTAssertTrue(stopRes["destroyed_display_id"] is NSNull)
        XCTAssertEqual(driver.invalidateCount, 0)
        XCTAssertEqual(driver.inPlaceUpdateCount, 4)
        XCTAssertTrue(manager.currentState().isStandby)
        XCTAssertEqual(manager.currentState().activeDisplayId, 77)

        manager.shutdown()
        XCTAssertEqual(driver.invalidateCount, 1)
        XCTAssertNil(manager.currentState().activeDisplayId)
    }

    func testPersistentSessionStopSkipsOfflineWaitAndStaysMainWhenRestoreFails() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("companion.log"))
        let driver = MockVirtualDisplayDriver()
        driver.restoreReturnValue = false  // Simulate prior display vanished (headless)
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: logger,
            persistentStandby: true
        )

        manager.ensureStandbyDisplay()
        _ = manager.sessionStart(SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60), enableWatchdog: false)
        driver.inPlaceMakeMainHistory.removeAll()

        let stopResponse = manager.sessionStop(SessionStopRequest(reason: "sunshine_undo"))
        guard case .sessionStop(let res) = stopResponse else {
            return XCTFail("Expected sessionStop response")
        }
        XCTAssertNil(res.destroyedDisplayId)
        XCTAssertEqual(driver.lastWaitForVirtualDisplayOffline, false)
        XCTAssertEqual(driver.inPlaceMakeMainHistory, [true])
        XCTAssertTrue(manager.currentState().isStandby)
    }

    func testPersistentSessionStopYieldsMainWhenRestoreSucceeds() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("companion.log"))
        let driver = MockVirtualDisplayDriver()
        driver.restoreReturnValue = true
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: logger,
            persistentStandby: true
        )

        manager.ensureStandbyDisplay()
        _ = manager.sessionStart(SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60), enableWatchdog: false)
        driver.inPlaceMakeMainHistory.removeAll()

        _ = manager.sessionStop(SessionStopRequest(reason: "sunshine_undo"))
        XCTAssertEqual(driver.lastWaitForVirtualDisplayOffline, false)
        XCTAssertEqual(driver.inPlaceMakeMainHistory, [false])
        XCTAssertTrue(manager.currentState().isStandby)
    }

    func testSessionStartDetectsStaleOfflineHandleAndSetsSunshineRestartHint() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("companion.log")
        let logger = StructuredLogger(logFileURL: logURL)
        let driver = MockVirtualDisplayDriver()
        driver.simulateAllOnline = false
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: logger,
            persistentStandby: true
        )

        manager.ensureStandbyDisplay()
        XCTAssertEqual(manager.currentState().activeDisplayId, 77)
        XCTAssertNil(manager.currentState().sunshineRestartHint)

        // Simulate external tool (e.g. UUDisplay) disabling display #77 in WindowServer
        driver.onlineDisplayIDs.remove(77)

        let response = manager.sessionStart(
            SessionStartRequest(clientWidth: 3120, clientHeight: 2080, clientFPS: 60),
            enableWatchdog: false
        )
        guard case .sessionStart(let res) = response else {
            return XCTFail("Expected sessionStart response")
        }

        XCTAssertEqual(res.displayId, 78)
        XCTAssertEqual(driver.inPlaceUpdateCount, 0)
        XCTAssertEqual(driver.invalidateCount, 1)
        XCTAssertEqual(driver.createCount, 2)
        let hint = try XCTUnwrap(manager.currentState().sunshineRestartHint)
        XCTAssertTrue(hint.contains("#77"))
        XCTAssertTrue(hint.contains("#78"))

        logger.flush()
        let logContent = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(logContent.contains("virtual_display.stale_handle_detected"))
        XCTAssertTrue(logContent.contains("virtual_display.display_id_changed"))
    }

    func testPersistentSessionStopClearsZombieHandleWhenStandbyRevertFails() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("companion.log"))
        let driver = MockVirtualDisplayDriver()
        let watchdog = SunshineWatchdog(disabled: true, logger: logger)
        let manager = VirtualDisplayManager(
            driver: driver,
            watchdog: watchdog,
            logger: logger,
            persistentStandby: true
        )

        manager.ensureStandbyDisplay()
        _ = manager.sessionStart(SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 60), enableWatchdog: false)

        driver.failNextInPlaceUpdate = true
        let stopResponse = manager.sessionStop(SessionStopRequest(reason: "sunshine_undo"))
        guard case .sessionStop(let res) = stopResponse else {
            return XCTFail("Expected sessionStop response")
        }

        XCTAssertEqual(res.destroyedDisplayId, 77)
        XCTAssertEqual(driver.invalidateCount, 1)
        XCTAssertNil(manager.currentState().activeDisplayId)
    }

    func testInvalidRequestsReturnStructuredError() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = "/tmp/sd-err-\(UUID().uuidString.prefix(8)).sock"
        defer { Darwin.unlink(socketPath) }

        let logger = StructuredLogger(logFileURL: tempDir.appendingPathComponent("companion.log"))
        let server = IPCServer(socketPath: socketPath, logger: logger) { _ in
            XCTFail("Handler should not be invoked for invalid requests")
            return .status(StatusResponse(activeDisplayId: nil))
        }
        try server.start()
        defer { server.stop() }

        let invalidCases = [
            "not-json",
            #"{"action":"status","extra":123}"#,
            #"{"action":"session_start","client_width":100,"client_height":800,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#,
            #"{"action":"session_start","client_width":true,"client_height":800,"client_fps":60,"hdr":false,"app_name":"Desktop"}"#,
            #"{"action":"session_start","client_width":2560,"client_height":1600,"client_fps":60,"hdr":1,"app_name":"Desktop"}"#
        ]

        for payload in invalidCases {
            let res = try sendNDJSON(payload, to: socketPath)
            XCTAssertEqual(res["ok"] as? Bool, false)
            let err = try XCTUnwrap(res["error"] as? [String: Any])
            XCTAssertEqual(err["code"] as? String, "IPC_INVALID_REQUEST")
            XCTAssertEqual(err["retryable"] as? Bool, false)
        }
    }

    func testStructuredLoggerRedactsSensitiveData() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("redacted.log")
        let logger = StructuredLogger(logFileURL: logURL)
        logger.info(
            "auth.test",
            "Received Authorization: Bearer secretToken123 and license SUNDECK1.abc123.sig456 pin=482910",
            fields: [
                "token": .string("raw-secret-token"),
                "clipboard_text": .string("top secret"),
                "safe_field": .string("ok")
            ]
        )
        logger.flush()

        let content = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(content.contains("secretToken123"))
        XCTAssertFalse(content.contains("abc123"))
        XCTAssertFalse(content.contains("482910"))
        XCTAssertFalse(content.contains("raw-secret-token"))
        XCTAssertFalse(content.contains("top secret"))
        XCTAssertTrue(content.contains("[REDACTED]"))
        XCTAssertTrue(content.contains("safe_field"))
    }
}
