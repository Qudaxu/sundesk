import Compression
import CoreGraphics
import Foundation
import XCTest
@testable import SunDeckCore

private final class SendableBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ initial: T) { self.storage = initial }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return storage }
    func set(_ value: T) { lock.lock(); storage = value; lock.unlock() }
    func update(_ body: (inout T) -> Void) { lock.lock(); body(&storage); lock.unlock() }
}

private final class MockCursorSystem: MacCursorSystemControlling, @unchecked Sendable {
    private let lock = NSLock()
    var visible: Bool? = true
    var seed: Int32 = 100
    var pointer: CGPoint = CGPoint(x: 400, y: 300)
    var dockRect: CGRect? = CGRect(x: 0, y: 970, width: 1560, height: 70)
    var obscureCalls = 0
    var revealCalls = 0
    var bounceCalls = 0
    var bounceResult = true
    var capturedCursor: CapturedMacCursor?

    init() {
        let pixels = Data(repeating: 0xFF, count: 8 * 8 * 4)
        self.capturedCursor = CapturedMacCursor(
            seed: 100,
            width: 8,
            height: 8,
            hotspotX: 1,
            hotspotY: 1,
            backingScale: 2.0,
            pixels: pixels
        )
    }

    func enableBackgroundCursorControl() -> Bool { true }
    func obscureCursor() -> Bool {
        lock.lock(); obscureCalls += 1; visible = false; lock.unlock()
        return true
    }
    func revealCursor() -> Bool {
        lock.lock(); revealCalls += 1; visible = true; lock.unlock()
        return true
    }
    func isCursorVisible() -> Bool? {
        lock.lock(); defer { lock.unlock() }; return visible
    }
    func currentCursorSeed() -> Int32? {
        lock.lock(); defer { lock.unlock() }; return seed
    }
    func captureGlobalCursor(backingScaleHint: Double) -> CapturedMacCursor? {
        lock.lock(); defer { lock.unlock() }; return capturedCursor
    }
    func currentPointerLocation() -> CGPoint {
        lock.lock(); defer { lock.unlock() }; return pointer
    }
    func dockRectCG() -> CGRect? {
        lock.lock(); defer { lock.unlock() }; return dockRect
    }
    func performDockBounceRecovery() -> Bool {
        lock.lock(); bounceCalls += 1; if bounceResult { visible = true }; let r = bounceResult; lock.unlock()
        return r
    }
}

private final class MockFlagStore: CursorObscureFlagPersisting, @unchecked Sendable {
    private let lock = NSLock()
    var record: CursorObscureFlagRecord?
    var writeCount = 0
    var clearCount = 0

    func write(_ record: CursorObscureFlagRecord) -> Bool {
        lock.lock(); self.record = record; writeCount += 1; lock.unlock()
        return true
    }
    func read() -> CursorObscureFlagRecord? {
        lock.lock(); defer { lock.unlock() }; return record
    }
    func clear() {
        lock.lock(); record = nil; clearCount += 1; lock.unlock()
    }
}

private final class MockWatchdog: CursorCrashWatchdogControlling, @unchecked Sendable {
    private let lock = NSLock()
    var armResult = true
    var armCount = 0
    var disarmCount = 0
    @discardableResult
    func arm(flagURL: URL) -> Bool {
        lock.lock(); armCount += 1; let ok = armResult; lock.unlock(); return ok
    }
    func disarm() { lock.lock(); disarmCount += 1; lock.unlock() }
}

final class LocalCursorHostControllerTests: XCTestCase {
    private let clientId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private let sessionId = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private let controlConnId = UUID()
    private let cursorConnId = UUID()

    private func waitUntil(timeout: TimeInterval = 2.0, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func makeController(
        system: MockCursorSystem,
        flags: MockFlagStore,
        watchdog: MockWatchdog,
        enabled: Bool = true,
        now: @escaping @Sendable () -> TimeInterval = { 100.0 }
    ) -> (LocalCursorHostController, () -> [CursorWSOutboundMessage]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logger = StructuredLogger(logFileURL: dir.appendingPathComponent("cursor.log"))
        let controller = LocalCursorHostController(
            enabled: enabled,
            system: system,
            flagStore: flags,
            watchdog: watchdog,
            logger: logger,
            leaseTTLSeconds: 5.0,
            physicalCooldownSeconds: 3.0,
            clock: now
        )
        let sentBox = SendableBox<[CursorWSOutboundMessage]>([])
        controller.sendMessage = { msg, _ in
            sentBox.update { $0.append(msg) }
        }
        let capturedControlConnId = controlConnId
        controller.contextProvider = { cid, sid in
            LocalCursorHostController.SessionContext(
                hasRealActiveVirtualDisplay: true,
                isTestSession: false,
                sessionEpoch: 7,
                backingScale: 2.0,
                controlBinding: SyncServer.ConfirmedControlBinding(
                    controlConnectionId: capturedControlConnId,
                    clientId: cid,
                    sessionId: sid,
                    usedExplicitEvidence: true
                ),
                inputEngineReady: true,
                accessibilityGranted: true
            )
        }
        return (controller, { sentBox.get() })
    }

    func testTwoPhasePrepareDoesNotObscureUntilReady() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)

        let guardBox = SendableBox<[Bool]>([])
        controller.setCursorGuardSuppressed = { val in guardBox.update { $0.append(val) } }

        let prepare = CursorPrepare(
            type: "cursor_prepare",
            reqSeq: 1,
            sessionId: sessionId,
            winDPI: 192,
            cursorBaseSize: 32,
            maxBitmapDim: 128
        )
        controller.handleInbound(.prepare(prepare), cursorConnectionId: cursorConnId, clientId: clientId)

        XCTAssertEqual(sys.obscureCalls, 0)
        XCTAssertEqual(wd.armCount, 0)
        XCTAssertNil(flags.read())
        XCTAssertEqual(controller.currentSnapshot().phase, .preparing)

        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else {
            return XCTFail("Expected cursor_prepare_ack")
        }
        XCTAssertEqual(ack.sessionEpoch, 7)
        XCTAssertNotNil(ack.initialShape.bitmapDeflateBase64)
        XCTAssertEqual(ack.initialShape.hostCursorVisibility, .unknown)

        // Now send cursor_ready -> host obscures cursor and activates watchdog on worker queue
        let ready = CursorReady(
            type: "cursor_ready",
            reqSeq: 2,
            leaseId: ack.leaseId,
            leaseEpoch: ack.leaseEpoch,
            initialHashSHA256: try XCTUnwrap(ack.initialShape.hashSHA256)
        )
        controller.handleInbound(.ready(ready), cursorConnectionId: cursorConnId, clientId: clientId)
        waitUntil { controller.currentSnapshot().phase == .active }

        XCTAssertEqual(sys.obscureCalls, 1)
        XCTAssertEqual(wd.armCount, 1)
        XCTAssertEqual(flags.read()?.obscured, true)
        XCTAssertEqual(guardBox.get(), [true])
        XCTAssertEqual(controller.currentSnapshot().phase, .active)

        // Non-owner ready must NOT revoke active lease (Codex #1)
        let bogusReady = CursorReady(
            type: "cursor_ready",
            reqSeq: 3,
            leaseId: UUID().uuidString.lowercased(),
            leaseEpoch: 99,
            initialHashSHA256: String(repeating: "b", count: 64)
        )
        controller.handleInbound(.ready(bogusReady), cursorConnectionId: UUID(), clientId: UUID().uuidString.lowercased())
        XCTAssertEqual(controller.currentSnapshot().phase, .active)
        XCTAssertEqual(controller.currentSnapshot().leaseId, ack.leaseId)

        // Dock-band revival skips re-obscure and does NOT clear crash flag
        sys.pointer = CGPoint(x: 500, y: 1000)
        sys.visible = true
        controller.tickActiveLoop()
        XCTAssertEqual(sys.obscureCalls, 1)
        XCTAssertNotNil(flags.read())

        // Leaving Dock immediately re-obscures
        sys.pointer = CGPoint(x: 500, y: 300)
        controller.tickActiveLoop()
        XCTAssertEqual(sys.obscureCalls, 2)

        // Physical input revokes lease immediately, restores visibility asynchronously without Dock bounce
        controller.handlePhysicalInput()
        XCTAssertEqual(controller.currentSnapshot().phase, .inactive)
        waitUntil { sys.revealCalls == 1 && wd.disarmCount == 1 && flags.read() == nil }
        XCTAssertEqual(sys.revealCalls, 1)
        XCTAssertEqual(sys.bounceCalls, 0)
        XCTAssertNil(flags.read())
        XCTAssertEqual(guardBox.get(), [true, false])
        XCTAssertEqual(wd.disarmCount, 1)
    }

    func testWatchdogArmFailureAbortsActivationWithoutObscuring() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        wd.armResult = false
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)

        let p = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else { return XCTFail() }
        let r = CursorReady(type: "cursor_ready", reqSeq: 2, leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, initialHashSHA256: try XCTUnwrap(ack.initialShape.hashSHA256))
        controller.handleInbound(.ready(r), cursorConnectionId: cursorConnId, clientId: clientId)

        waitUntil { controller.currentSnapshot().phase == .inactive }
        XCTAssertEqual(controller.currentSnapshot().phase, .inactive)
        XCTAssertEqual(sys.obscureCalls, 0)
        XCTAssertNil(flags.read())
    }

    func testStartupRecoveryIgnoresHiddenCursorWithoutCrashFlag() {
        let sys = MockCursorSystem()
        sys.visible = false
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let (controller, _) = makeController(system: sys, flags: flags, watchdog: wd)

        XCTAssertFalse(controller.recoverFromCrashFlagIfNeeded())
        XCTAssertEqual(sys.bounceCalls, 0)

        flags.record = CursorObscureFlagRecord(sessionEpoch: 2, leaseId: UUID().uuidString, obscured: true, updatedAtUnix: 1)
        XCTAssertTrue(controller.recoverFromCrashFlagIfNeeded())
        XCTAssertEqual(sys.bounceCalls, 1)
        XCTAssertNil(flags.read())
    }

    func testStaleReleaseDoesNotTerminateNewLease() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)

        let p1 = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p1), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack1) = try XCTUnwrap(sent().last) else { return XCTFail() }

        let p2 = CursorPrepare(type: "cursor_prepare", reqSeq: 2, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p2), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack2) = try XCTUnwrap(sent().last) else { return XCTFail() }
        XCTAssertNotEqual(ack1.leaseId, ack2.leaseId)

        let staleRelease = CursorLeaseRelease(type: "cursor_lease_release", leaseId: ack1.leaseId, leaseEpoch: ack1.leaseEpoch, reason: .clientReleased)
        controller.handleInbound(.release(staleRelease), cursorConnectionId: cursorConnId, clientId: clientId)
        XCTAssertEqual(controller.currentSnapshot().leaseId, ack2.leaseId)
    }

    func testRawDeflateRoundTripAndLeaseExpiry() throws {
        let original = Data((0..<64).map { UInt8($0 * 3) })
        let compressed = try XCTUnwrap(CursorBitmapEncoder.rawDeflate(original))
        var decoded = Data(count: original.count)
        let decodedCount = decoded.withUnsafeMutableBytes { dst in
            compressed.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!,
                    original.count,
                    src.bindMemory(to: UInt8.self).baseAddress!,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        XCTAssertEqual(decodedCount, original.count)
        XCTAssertEqual(decoded, original)

        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let nowBox = SendableBox<TimeInterval>(10.0)
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd, now: {
            nowBox.get()
        })

        let p = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else { return XCTFail() }
        let r = CursorReady(type: "cursor_ready", reqSeq: 2, leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, initialHashSHA256: try XCTUnwrap(ack.initialShape.hashSHA256))
        controller.handleInbound(.ready(r), cursorConnectionId: cursorConnId, clientId: clientId)
        waitUntil { controller.currentSnapshot().phase == .active }
        XCTAssertEqual(controller.currentSnapshot().phase, .active)

        nowBox.set(16.0)
        controller.tickActiveLoop()
        XCTAssertEqual(controller.currentSnapshot().phase, .inactive)
        XCTAssertEqual(controller.currentSnapshot().lastRevokeReason, .leaseTimeout)
    }

    func testSessionEpochRebindRejected() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let epochBox = SendableBox<Int>(7)
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)
        let capturedControlConnId = controlConnId
        controller.contextProvider = { cid, sid in
            LocalCursorHostController.SessionContext(
                hasRealActiveVirtualDisplay: true,
                isTestSession: false,
                sessionEpoch: epochBox.get(),
                backingScale: 2.0,
                controlBinding: SyncServer.ConfirmedControlBinding(
                    controlConnectionId: capturedControlConnId,
                    clientId: cid,
                    sessionId: sid,
                    usedExplicitEvidence: true
                ),
                inputEngineReady: true,
                accessibilityGranted: true
            )
        }

        let p1 = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p1), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack1) = try XCTUnwrap(sent().last) else { return XCTFail() }
        XCTAssertEqual(ack1.sessionEpoch, 7)

        controller.revokeActiveLease(reason: .sessionEnded, synchronous: true)
        epochBox.set(8)

        let p2 = CursorPrepare(type: "cursor_prepare", reqSeq: 2, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p2), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .revoked(let rev) = try XCTUnwrap(sent().last) else {
            return XCTFail("Expected cursor_lease_revoked when reusing session_id on new display epoch")
        }
        XCTAssertEqual(rev.reason, .notOwner)
    }

    func testStaleBitmapRequestConvergesToCurrentShape() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let nowBox = SendableBox<TimeInterval>(10.0)
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd, now: { nowBox.get() })

        let p = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else { return XCTFail() }
        let hashA = try XCTUnwrap(ack.initialShape.hashSHA256)
        let r = CursorReady(type: "cursor_ready", reqSeq: 2, leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, initialHashSHA256: hashA)
        controller.handleInbound(.ready(r), cursorConnectionId: cursorConnId, clientId: clientId)
        waitUntil { controller.currentSnapshot().phase == .active }

        // Advance to shape B.
        let cursorB = CapturedMacCursor(
            seed: 101,
            width: 8,
            height: 8,
            hotspotX: 2,
            hotspotY: 2,
            backingScale: 2.0,
            pixels: Data(repeating: 0x11, count: 8 * 8 * 4)
        )
        let hashB = cursorB.sha256Hex
        XCTAssertNotEqual(hashA, hashB)
        sys.capturedCursor = cursorB
        sys.seed = 101
        nowBox.set(11.0)
        controller.tickActiveLoop()

        // Delayed request for obsolete hash A must NOT emit hash A.
        let beforeCount = sent().count
        let req = CursorBitmapRequest(type: "cursor_bitmap_request", leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, hashSHA256: hashA)
        controller.handleInbound(.bitmapRequest(req), cursorConnectionId: cursorConnId, clientId: clientId)
        XCTAssertGreaterThan(sent().count, beforeCount)
        if case .shapeUpdate(let update) = sent().last {
            XCTAssertEqual(update.hashSHA256, hashB)
            XCTAssertNotNil(update.bitmapDeflateBase64)
        } else {
            XCTFail("Expected shapeUpdate for latest hash B")
        }
    }

    func testNormalReleaseInsideDockClearsCrashFlag() throws {
        let sys = MockCursorSystem()
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)

        let p = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else { return XCTFail() }
        let r = CursorReady(type: "cursor_ready", reqSeq: 2, leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, initialHashSHA256: try XCTUnwrap(ack.initialShape.hashSHA256))
        controller.handleInbound(.ready(r), cursorConnectionId: cursorConnId, clientId: clientId)
        waitUntil { controller.currentSnapshot().phase == .active }

        sys.pointer = CGPoint(x: 500, y: 1000) // inside Dock rect
        controller.revokeActiveLease(reason: .clientReleased, synchronous: true)
        XCTAssertEqual(sys.revealCalls, 1)
        XCTAssertNil(flags.read())
    }

    func testResolveDockRectRejectsFullScreenDockLayerAndRespectsOrientationAndAutohide() {
        let mainBounds = CGRect(x: 0, y: 0, width: 1560, height: 1040)

        // Exact real-world macOS sample: Dock owns a full-screen layer=20 window.
        let fallbackBottom = LiveMacCursorSystemController.resolveDockRect(
            candidates: [mainBounds],
            screenBounds: mainBounds,
            orientation: "bottom",
            autohide: false,
            tileSize: nil
        )
        XCTAssertEqual(fallbackBottom, CGRect(x: 0, y: 952, width: 1560, height: 88))
        XCTAssertFalse(fallbackBottom.contains(CGPoint(x: 500, y: 400)))
        XCTAssertTrue(fallbackBottom.contains(CGPoint(x: 500, y: 1010)))

        // Full-screen Dock backdrop + actual Dock panel: must pick the real Dock panel.
        let realPanel = CGRect(x: 300, y: 968, width: 960, height: 72)
        let resolvedPanel = LiveMacCursorSystemController.resolveDockRect(
            candidates: [mainBounds, realPanel],
            screenBounds: mainBounds,
            orientation: "bottom",
            autohide: false
        )
        XCTAssertEqual(resolvedPanel, CGRect(x: 292, y: 960, width: 976, height: 80))
        XCTAssertFalse(resolvedPanel.contains(CGPoint(x: 500, y: 400)))
        XCTAssertTrue(resolvedPanel.contains(CGPoint(x: 500, y: 1000)))

        // Autohide enabled + only full-screen backdrop -> narrow 24pt trigger strip.
        let autohideBottom = LiveMacCursorSystemController.resolveDockRect(
            candidates: [mainBounds],
            screenBounds: mainBounds,
            orientation: "bottom",
            autohide: true
        )
        XCTAssertEqual(autohideBottom, CGRect(x: 0, y: 1016, width: 1560, height: 24))
        XCTAssertFalse(autohideBottom.contains(CGPoint(x: 500, y: 980)))
        XCTAssertTrue(autohideBottom.contains(CGPoint(x: 500, y: 1030)))

        // Left / right orientations and secondary display coordinates.
        let secondaryBounds = CGRect(x: 1560, y: 0, width: 1920, height: 1080)
        let leftDock = LiveMacCursorSystemController.resolveDockRect(
            candidates: [secondaryBounds],
            screenBounds: secondaryBounds,
            orientation: "left",
            autohide: false,
            tileSize: 48
        )
        XCTAssertEqual(leftDock, CGRect(x: 1560, y: 0, width: 72, height: 1080))
        XCTAssertFalse(leftDock.contains(CGPoint(x: 2000, y: 500)))
        XCTAssertTrue(leftDock.contains(CGPoint(x: 1590, y: 500)))

        let rightDock = LiveMacCursorSystemController.resolveDockRect(
            candidates: [secondaryBounds],
            screenBounds: secondaryBounds,
            orientation: "right",
            autohide: false,
            tileSize: 64
        )
        XCTAssertEqual(rightDock, CGRect(x: 3392, y: 0, width: 88, height: 1080))
        XCTAssertFalse(rightDock.contains(CGPoint(x: 2000, y: 500)))
        XCTAssertTrue(rightDock.contains(CGPoint(x: 3450, y: 500)))
    }

    func testPostDockReobscureRecoversAfterMovingUpFromDockWithFilteredFullScreenCandidate() throws {
        let sys = MockCursorSystem()
        let mainBounds = CGRect(x: 0, y: 0, width: 1560, height: 1040)
        sys.dockRect = LiveMacCursorSystemController.resolveDockRect(
            candidates: [mainBounds],
            screenBounds: mainBounds,
            orientation: "bottom",
            autohide: false
        )
        let flags = MockFlagStore()
        let wd = MockWatchdog()
        let (controller, sent) = makeController(system: sys, flags: flags, watchdog: wd)

        let p = CursorPrepare(type: "cursor_prepare", reqSeq: 1, sessionId: sessionId, winDPI: 192, cursorBaseSize: 32, maxBitmapDim: 128)
        controller.handleInbound(.prepare(p), cursorConnectionId: cursorConnId, clientId: clientId)
        guard case .prepareAck(let ack) = try XCTUnwrap(sent().last) else { return XCTFail() }
        let r = CursorReady(type: "cursor_ready", reqSeq: 2, leaseId: ack.leaseId, leaseEpoch: ack.leaseEpoch, initialHashSHA256: try XCTUnwrap(ack.initialShape.hashSHA256))
        controller.handleInbound(.ready(r), cursorConnectionId: cursorConnId, clientId: clientId)
        waitUntil { controller.currentSnapshot().phase == .active }
        XCTAssertEqual(sys.obscureCalls, 1)

        // User moves into Dock to click an app -> macOS reveals native cursor.
        sys.pointer = CGPoint(x: 780, y: 1015)
        sys.visible = true
        controller.tickActiveLoop()
        XCTAssertEqual(sys.obscureCalls, 1)

        // User moves pointer up from Dock into the app -> host must immediately re-obscure.
        sys.pointer = CGPoint(x: 780, y: 520)
        controller.tickActiveLoop()
        XCTAssertEqual(sys.obscureCalls, 2)
        XCTAssertEqual(sys.visible, false)
    }
}
