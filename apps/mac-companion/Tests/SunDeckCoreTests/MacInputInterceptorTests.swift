import CoreGraphics
import Foundation
import XCTest
@testable import SunDeckCore

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    init(_ initial: Bool) {
        self.flag = initial
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return flag
        }
        set {
            lock.lock()
            flag = newValue
            lock.unlock()
        }
    }
}

private final class AtomicIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ item: String) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class MacInputInterceptorTests: XCTestCase {
    private func makeInterceptor(
        tmpDir: URL,
        trusted: AtomicBoolBox,
        pollInterval: TimeInterval = 0.05
    ) -> MacInputInterceptor {
        let logger = StructuredLogger(
            logFileURL: tmpDir.appendingPathComponent("interceptor-test.log"),
            component: "test"
        )
        let store = MacInputPreferencesStore(
            fileURL: tmpDir.appendingPathComponent("mac_input_config.json")
        )
        return MacInputInterceptor(
            logger: logger,
            store: store,
            accessibilityTrustedProvider: { trusted.value },
            permissionPollInterval: pollInterval
        )
    }

    func testOnlySunshineHotkeyEmitsRemoteFeedback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let interceptor = MacInputInterceptor(
            logger: StructuredLogger(logFileURL: directory.appendingPathComponent("input.log")),
            store: MacInputPreferencesStore(fileURL: directory.appendingPathComponent("input.json")),
            processTracker: SunshineProcessTracker(processNameResolver: { $0 == 123 ? "sunshine" : nil })
        )
        let feedback = EventRecorder()
        interceptor.onRemoteHotkey = { result in
            if case .pauseToggled(let paused) = result {
                feedback.append(paused ? "paused" : "resumed")
            }
        }

        func pauseChord(pid: Int64) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: MacVirtualKey.p, keyDown: true))
            event.flags = [.maskControl, .maskAlternate]
            event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
            return event
        }

        let local = try pauseChord(pid: 456)
        XCTAssertNotNil(interceptor.handleCGEvent(type: .keyDown, event: local))
        let synthetic = try pauseChord(pid: 123)
        synthetic.setIntegerValueField(.eventSourceUserData, value: MacInputInterceptor.sunDeckEventMagic)
        XCTAssertNotNil(interceptor.handleCGEvent(type: .keyDown, event: synthetic))
        XCTAssertTrue(feedback.events.isEmpty)
        let remote = try pauseChord(pid: 123)
        XCTAssertNil(interceptor.handleCGEvent(type: .keyDown, event: remote))
        XCTAssertEqual(feedback.events, ["paused"])
        XCTAssertTrue(interceptor.currentSnapshot().isPaused)
    }

    func testAutoStartsTapWhenAccessibilityPermissionBecomesGranted() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-interceptor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let trusted = AtomicBoolBox(false)
        let interceptor = makeInterceptor(tmpDir: tmpDir, trusted: trusted, pollInterval: 0.05)

        let tapStartedExp = expectation(description: "tap auto-started after Accessibility granted")
        let fulfilled = AtomicBoolBox(false)
        interceptor.onStateChange = { snapshot in
            if snapshot.accessibilityTrusted && snapshot.tapRunning && !fulfilled.value {
                fulfilled.value = true
                tapStartedExp.fulfill()
            }
        }

        interceptor.tapLoopRunnerForTesting = { markRunning, waitForStop in
            markRunning()
            waitForStop()
            return true
        }

        XCTAssertFalse(interceptor.start())
        XCTAssertFalse(interceptor.currentSnapshot().tapRunning)

        trusted.value = true
        wait(for: [tapStartedExp], timeout: 2.0)

        let snapshot = interceptor.currentSnapshot()
        XCTAssertTrue(snapshot.accessibilityTrusted)
        XCTAssertTrue(snapshot.tapRunning)
        XCTAssertTrue(snapshot.cursorGuardEnabled)

        interceptor.stop()
    }

    func testStartIfNeededDoesNotRestartRunningTap() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-interceptor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let trusted = AtomicBoolBox(true)
        let interceptor = makeInterceptor(tmpDir: tmpDir, trusted: trusted, pollInterval: 0.05)
        let launchCount = AtomicIntBox()

        interceptor.tapLoopRunnerForTesting = { markRunning, waitForStop in
            launchCount.increment()
            markRunning()
            waitForStop()
            return true
        }

        XCTAssertTrue(interceptor.start())
        XCTAssertEqual(launchCount.value, 1)

        XCTAssertTrue(interceptor.startIfNeeded())
        XCTAssertTrue(interceptor.startIfNeeded())
        XCTAssertEqual(launchCount.value, 1)

        interceptor.stop()
    }

    func testStopCancelsPermissionWatcher() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-interceptor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let trusted = AtomicBoolBox(false)
        let interceptor = makeInterceptor(tmpDir: tmpDir, trusted: trusted, pollInterval: 0.05)
        let launchCount = AtomicIntBox()

        interceptor.tapLoopRunnerForTesting = { markRunning, waitForStop in
            launchCount.increment()
            markRunning()
            waitForStop()
            return true
        }

        XCTAssertFalse(interceptor.start())
        interceptor.stop()

        trusted.value = true
        Thread.sleep(forTimeInterval: 0.2)

        XCTAssertEqual(launchCount.value, 0)
    }

    func testPerformPermissionRequestAndOpenRunsRequestBeforeOpen() {
        let recorder = EventRecorder()
        let openExp = expectation(description: "open executed after request")

        SystemDiagnostics.performPermissionRequestAndOpen(
            request: {
                recorder.append("request")
            },
            open: {
                recorder.append("open")
                openExp.fulfill()
            },
            openDelaySeconds: 0.02
        )

        wait(for: [openExp], timeout: 1.0)
        XCTAssertEqual(recorder.events, ["request", "open"])
    }

    func testResetAccessibilityPermissionInvokesTccutilWithBundleID() {
        var capturedExecutable: String?
        var capturedArgs: [String]?

        let ok = SystemDiagnostics.resetAccessibilityPermission(
            bundleIdentifier: "com.sundeck.mac-companion",
            runner: { executable, args in
                capturedExecutable = executable
                capturedArgs = args
                return 0
            }
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(capturedExecutable, "/usr/bin/tccutil")
        XCTAssertEqual(capturedArgs, ["reset", "Accessibility", "com.sundeck.mac-companion"])

        let fail = SystemDiagnostics.resetAccessibilityPermission(
            bundleIdentifier: "com.sundeck.mac-companion",
            runner: { _, _ in 1 }
        )
        XCTAssertFalse(fail)

        var invokedOnEmpty = false
        XCTAssertFalse(SystemDiagnostics.resetAccessibilityPermission(bundleIdentifier: "") { _, _ in
            invokedOnEmpty = true
            return 0
        })
        XCTAssertFalse(invokedOnEmpty)

        var invokedOnNil = false
        XCTAssertFalse(SystemDiagnostics.resetAccessibilityPermission(bundleIdentifier: nil) { _, _ in
            invokedOnNil = true
            return 0
        })
        XCTAssertFalse(invokedOnNil)
    }

    func testResetScreenRecordingPermissionInvokesTccutilWithBundleID() {
        var capturedExecutable: String?
        var capturedArgs: [String]?

        let ok = SystemDiagnostics.resetScreenRecordingPermission(
            bundleIdentifier: "com.sundeck.mac-companion",
            runner: { executable, args in
                capturedExecutable = executable
                capturedArgs = args
                return 0
            }
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(capturedExecutable, "/usr/bin/tccutil")
        XCTAssertEqual(capturedArgs, ["reset", "ScreenCapture", "com.sundeck.mac-companion"])

        let fail = SystemDiagnostics.resetScreenRecordingPermission(
            bundleIdentifier: "com.sundeck.mac-companion",
            runner: { _, _ in 1 }
        )
        XCTAssertFalse(fail)

        var invokedOnEmpty = false
        XCTAssertFalse(SystemDiagnostics.resetScreenRecordingPermission(bundleIdentifier: "") { _, _ in
            invokedOnEmpty = true
            return 0
        })
        XCTAssertFalse(invokedOnEmpty)

        var invokedOnNil = false
        XCTAssertFalse(SystemDiagnostics.resetScreenRecordingPermission(bundleIdentifier: nil) { _, _ in
            invokedOnNil = true
            return 0
        })
        XCTAssertFalse(invokedOnNil)
    }
}
