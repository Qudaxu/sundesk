import CoreGraphics
import Foundation
import XCTest
@testable import SunDeckCore

private final class MockVisibilityChecker: CursorVisibilityChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Bool?]

    init(responses: [Bool?]) {
        self.responses = responses
    }

    func setResponses(_ responses: [Bool?]) {
        lock.lock()
        self.responses = responses
        lock.unlock()
    }

    func isCursorVisible() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        if responses.isEmpty {
            return true
        }
        if responses.count == 1 {
            return responses[0]
        }
        return responses.removeFirst()
    }
}

private final class MockDockBouncePerformer: DockBouncePerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedMoves: [CGPoint] = []

    var moves: [CGPoint] {
        lock.lock()
        defer { lock.unlock() }
        return recordedMoves
    }

    func moveCursor(to point: CGPoint) {
        lock.lock()
        recordedMoves.append(point)
        lock.unlock()
    }
}

private final class MockOverlayController: CursorOverlayControlling, @unchecked Sendable {
    enum Event: Equatable {
        case show(CGPoint)
        case hide
    }

    private let lock = NSLock()
    private var recorded: [Event] = []

    var events: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func show(at point: CGPoint) {
        lock.lock()
        recorded.append(.show(point))
        lock.unlock()
    }

    func hide() {
        lock.lock()
        recorded.append(.hide)
        lock.unlock()
    }
}

private final class MockClock: @unchecked Sendable {
    private let lock = NSLock()
    var now: TimeInterval

    init(_ start: TimeInterval = 100.0) {
        self.now = start
    }

    func current() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return now
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        now += delta
        lock.unlock()
    }
}

final class CursorVisibilityGuardTests: XCTestCase {
    func testDockBouncePointAdaptsToOrientation() {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(
            CursorVisibilityGuard.dockBouncePoint(orientation: "bottom", screenBounds: bounds),
            CGPoint(x: 960, y: 1068)
        )
        XCTAssertEqual(
            CursorVisibilityGuard.dockBouncePoint(orientation: "left", screenBounds: bounds),
            CGPoint(x: 12, y: 540)
        )
        XCTAssertEqual(
            CursorVisibilityGuard.dockBouncePoint(orientation: "right", screenBounds: bounds),
            CGPoint(x: 1908, y: 540)
        )
    }

    func testE2BounceSuccessDoesNotActivateE3AndRespectsCooldown() {
        let visibility = MockVisibilityChecker(responses: [false, true])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 0.08,
            bounceDelaySeconds: 0,
            scheduler: { work in work() }
        )

        // 1st move: hidden -> bounces to Dock and back to (400, 300)
        guardObj.handleMouseMove(location: CGPoint(x: 400, y: 300))
        XCTAssertEqual(bouncer.moves, [dockPt, CGPoint(x: 400, y: 300)])
        XCTAssertTrue(overlay.events.isEmpty)

        // Move again within cooldown (< 80ms): should NOT bounce again
        visibility.setResponses([false])
        clock.advance(by: 0.03)
        guardObj.handleMouseMove(location: CGPoint(x: 420, y: 310))
        XCTAssertEqual(bouncer.moves.count, 2)

        // After cooldown (>= 80ms): bounces again
        visibility.setResponses([false, true])
        clock.advance(by: 0.06)
        guardObj.handleMouseMove(location: CGPoint(x: 450, y: 320))
        XCTAssertEqual(bouncer.moves, [
            dockPt, CGPoint(x: 400, y: 300),
            dockPt, CGPoint(x: 450, y: 320)
        ])
        XCTAssertTrue(overlay.events.isEmpty)
    }

    func testMouseButtonDownSuppressesBounceDuringDragSelection() {
        let visibility = MockVisibilityChecker(responses: [false])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 0.08,
            bounceDelaySeconds: 0,
            scheduler: { work in work() }
        )

        guardObj.handleMouseButton(button: 0, down: true)
        guardObj.handleMouseMove(location: CGPoint(x: 500, y: 400))
        XCTAssertTrue(bouncer.moves.isEmpty)

        guardObj.handleMouseButton(button: 0, down: false)
        visibility.setResponses([false, true])
        guardObj.handleMouseMove(location: CGPoint(x: 510, y: 410))
        XCTAssertEqual(bouncer.moves, [dockPt, CGPoint(x: 510, y: 410)])
    }

    func testE2FailureActivatesE3FallbackAndClearsOnKeyDownOrVisible() {
        let visibility = MockVisibilityChecker(responses: [false, false])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 0.08,
            bounceDelaySeconds: 0,
            scheduler: { work in work() }
        )

        // Bounce fails to reveal cursor -> E3 fallback activates
        guardObj.handleMouseMove(location: CGPoint(x: 600, y: 500))
        XCTAssertEqual(overlay.events, [.show(CGPoint(x: 600, y: 500))])

        // Typing immediately hides E3 overlay
        guardObj.handleKeyDown()
        XCTAssertEqual(overlay.events, [.show(CGPoint(x: 600, y: 500)), .hide])

        // Re-trigger fallback, then recover when CGCursorIsVisible becomes true
        clock.advance(by: 0.2)
        visibility.setResponses([false, false])
        guardObj.handleMouseMove(location: CGPoint(x: 610, y: 510))
        XCTAssertEqual(overlay.events, [
            .show(CGPoint(x: 600, y: 500)),
            .hide,
            .show(CGPoint(x: 610, y: 510))
        ])

        visibility.setResponses([true])
        guardObj.handleMouseMove(location: CGPoint(x: 620, y: 520))
        XCTAssertEqual(overlay.events, [
            .show(CGPoint(x: 600, y: 500)),
            .hide,
            .show(CGPoint(x: 610, y: 510)),
            .hide
        ])
    }

    func testDisableMidBounceStillReturnsCursorWithoutActivatingOverlay() {
        let visibility = MockVisibilityChecker(responses: [false, false])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)
        var capturedWork: (@Sendable () -> Void)?

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 0.08,
            bounceDelaySeconds: 0.02,
            scheduler: { work in capturedWork = work }
        )

        guardObj.handleMouseMove(location: CGPoint(x: 400, y: 300))
        let exp = expectation(description: "bounce completes")
        DispatchQueue.global().async {
            capturedWork?()
            exp.fulfill()
        }
        // Disable during the 20ms sleep without physical takeover
        Thread.sleep(forTimeInterval: 0.005)
        guardObj.setEnabled(false)
        wait(for: [exp], timeout: 1.0)

        XCTAssertEqual(bouncer.moves, [dockPt, CGPoint(x: 400, y: 300)])
        XCTAssertTrue(overlay.events.isEmpty)
    }

    func testPhysicalTakeoverMidBounceAbortsReturnAndDropsOverlay() {
        let visibility = MockVisibilityChecker(responses: [false, false])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)
        var capturedWork: (@Sendable () -> Void)?

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 0.08,
            bounceDelaySeconds: 0.03,
            scheduler: { work in capturedWork = work }
        )

        guardObj.handleMouseMove(location: CGPoint(x: 400, y: 300))
        let exp = expectation(description: "bounce completes")
        DispatchQueue.global().async {
            capturedWork?()
            exp.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.005)
        guardObj.notifyPhysicalInput()
        wait(for: [exp], timeout: 1.0)

        // Must NOT warp back to remote (400, 300) once local physical input took over!
        XCTAssertEqual(bouncer.moves, [dockPt])
        XCTAssertTrue(overlay.events.isEmpty)
    }

    func testDisableWhileOverlayActiveNeverResurrectsOverlayOnConcurrentMove() {
        let visibility = MockVisibilityChecker(responses: [false, false])
        let bouncer = MockDockBouncePerformer()
        let overlay = MockOverlayController()
        let clock = MockClock(100.0)
        let dockPt = CGPoint(x: 960, y: 1068)

        let guardObj = CursorVisibilityGuard(
            enabled: true,
            visibilityChecker: visibility,
            dockBouncePerformer: bouncer,
            overlayController: overlay,
            dockPointProvider: { dockPt },
            clock: { clock.current() },
            cooldownSeconds: 10.0,
            bounceDelaySeconds: 0,
            scheduler: { work in work() }
        )

        // Activate E3 overlay via failed E2 bounce.
        guardObj.handleMouseMove(location: CGPoint(x: 500, y: 400))
        XCTAssertEqual(overlay.events, [.show(CGPoint(x: 500, y: 400))])

        // Concurrent disable + moves must end with overlay hidden and no post-disable show.
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            for i in 0..<50 {
                guardObj.handleMouseMove(location: CGPoint(x: 500 + i, y: 400))
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            guardObj.setEnabled(false)
            group.leave()
        }
        group.wait()

        // Any subsequent move while disabled must never show overlay.
        guardObj.handleMouseMove(location: CGPoint(x: 600, y: 450))
        XCTAssertEqual(overlay.events.last, .hide)
    }
}
