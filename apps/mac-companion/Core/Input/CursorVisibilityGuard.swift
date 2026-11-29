import AppKit
import CoreGraphics
import Darwin
import Foundation

// MARK: - Testable Abstractions

public protocol CursorVisibilityChecking: Sendable {
    func isCursorVisible() -> Bool?
}

public protocol DockBouncePerforming: Sendable {
    func moveCursor(to point: CGPoint)
}

public protocol CursorOverlayControlling: Sendable {
    func show(at point: CGPoint)
    func hide()
}

// MARK: - Live Implementations

public final class LiveCursorVisibilityChecker: CursorVisibilityChecking, @unchecked Sendable {
    private typealias CGCursorIsVisibleFn = @convention(c) () -> Int32

    private let cursorIsVisibleFn: CGCursorIsVisibleFn?

    public init() {
        if let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
           let sym = dlsym(handle, "CGCursorIsVisible") {
            self.cursorIsVisibleFn = unsafeBitCast(sym, to: CGCursorIsVisibleFn.self)
        } else {
            self.cursorIsVisibleFn = nil
        }
    }

    public func isCursorVisible() -> Bool? {
        guard let fn = cursorIsVisibleFn else {
            return nil
        }
        return fn() != 0
    }
}

public final class LiveDockBouncePerformer: DockBouncePerforming, @unchecked Sendable {
    private let eventMagic: Int64

    public init(eventMagic: Int64 = 0x53554E44) {
        self.eventMagic = eventMagic
    }

    public func moveCursor(to point: CGPoint) {
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: eventMagic)
        event.post(tap: .cghidEventTap)
    }
}

public final class LiveCursorOverlayController: CursorOverlayControlling, @unchecked Sendable {
    private var panel: NSPanel?
    private var isVisible = false

    public init() {}

    public func show(at point: CGPoint) {
        DispatchQueue.main.async { [weak self] in
            self?.showOnMain(at: point)
        }
    }

    public func hide() {
        DispatchQueue.main.async { [weak self] in
            self?.hideOnMain()
        }
    }

    private func showOnMain(at cgPoint: CGPoint) {
        let cursor = NSCursor.arrow
        let img = cursor.image
        let hotSpot = cursor.hotSpot
        let size = img.size

        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
        } else {
            let created = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
            created.ignoresMouseEvents = true
            created.hasShadow = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let imageView = NSImageView(frame: NSRect(origin: .zero, size: size))
            imageView.image = img
            created.contentView = imageView
            panel = created
            targetPanel = created
        }

        if let primary = NSScreen.screens.first {
            let flippedY = primary.frame.height - cgPoint.y
            let origin = NSPoint(
                x: cgPoint.x - hotSpot.x,
                y: flippedY - (size.height - hotSpot.y)
            )
            targetPanel.setFrameOrigin(origin)
        }

        if !isVisible {
            targetPanel.orderFrontRegardless()
            isVisible = true
        }
    }

    private func hideOnMain() {
        if isVisible {
            panel?.orderOut(nil)
            isVisible = false
        }
    }
}

// MARK: - Cursor Visibility Guard (E2 Primary + E3 Fallback)

/// Recovers the macOS cursor when AppKit text input / IME candidate selection
/// obscures it and Sunshine's synthetic mouse moves fail to reveal it.
/// Primary (E2): non-blocking async bounce to the Dock edge (~15ms) and back.
/// Fallback (E3): non-activating click-through arrow overlay if E2 stays hidden.
public final class CursorVisibilityGuard: @unchecked Sendable {
    public static func defaultDockBouncePoint() -> CGPoint {
        let orientation = UserDefaults(suiteName: "com.apple.dock")?
            .string(forKey: "orientation") ?? "bottom"
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return dockBouncePoint(orientation: orientation, screenBounds: bounds)
    }

    public static func dockBouncePoint(orientation: String, screenBounds: CGRect) -> CGPoint {
        let margin: CGFloat = 12
        switch orientation.lowercased() {
        case "left":
            return CGPoint(x: screenBounds.minX + margin, y: screenBounds.midY)
        case "right":
            return CGPoint(x: screenBounds.maxX - margin, y: screenBounds.midY)
        default:
            return CGPoint(x: screenBounds.midX, y: screenBounds.maxY - margin)
        }
    }

    private let visibilityChecker: CursorVisibilityChecking
    private let dockBouncePerformer: DockBouncePerforming
    private let overlayController: CursorOverlayControlling
    private let dockPointProvider: @Sendable () -> CGPoint
    private let clock: @Sendable () -> TimeInterval
    private let cooldownSeconds: TimeInterval
    private let bounceDelaySeconds: TimeInterval
    private let bounceQueue = DispatchQueue(label: "com.sundeck.input.cursor-guard", qos: .userInteractive)
    private let scheduler: (@escaping @Sendable () -> Void) -> Void

    private let lock = NSLock()
    private var enabled: Bool
    private var pressedButtons: Set<Int> = []
    private var lastWakeTime: TimeInterval = -Double.greatestFiniteMagnitude
    private var isBounceInFlight = false
    private var latestLocation: CGPoint = .zero
    private var overlayActive = false

    public init(
        enabled: Bool = true,
        visibilityChecker: CursorVisibilityChecking = LiveCursorVisibilityChecker(),
        dockBouncePerformer: DockBouncePerforming = LiveDockBouncePerformer(),
        overlayController: CursorOverlayControlling = LiveCursorOverlayController(),
        dockPointProvider: @escaping @Sendable () -> CGPoint = { CursorVisibilityGuard.defaultDockBouncePoint() },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        cooldownSeconds: TimeInterval = 0.08,
        bounceDelaySeconds: TimeInterval = 0.015,
        scheduler: ((@escaping @Sendable () -> Void) -> Void)? = nil
    ) {
        self.enabled = enabled
        self.visibilityChecker = visibilityChecker
        self.dockBouncePerformer = dockBouncePerformer
        self.overlayController = overlayController
        self.dockPointProvider = dockPointProvider
        self.clock = clock
        self.cooldownSeconds = cooldownSeconds
        self.bounceDelaySeconds = bounceDelaySeconds
        if let scheduler {
            self.scheduler = scheduler
        } else {
            let queue = self.bounceQueue
            self.scheduler = { work in
                queue.async(execute: work)
            }
        }
    }

    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    public func setEnabled(_ value: Bool) {
        var shouldHide = false
        lock.lock()
        enabled = value
        if !value && overlayActive {
            overlayActive = false
            shouldHide = true
        }
        lock.unlock()
        if shouldHide {
            overlayController.hide()
        }
    }

    public func handleKeyDown() {
        var shouldHide = false
        lock.lock()
        if overlayActive {
            overlayActive = false
            shouldHide = true
        }
        lock.unlock()
        if shouldHide {
            overlayController.hide()
        }
    }

    public func handleMouseButton(button: Int, down: Bool) {
        lock.lock()
        if down {
            pressedButtons.insert(button)
        } else {
            pressedButtons.remove(button)
        }
        lock.unlock()
    }

    public func handleMouseMove(location: CGPoint) {
        enum MoveAction {
            case none
            case hideOverlay
            case updateOverlay(CGPoint)
            case startBounce(CGPoint)
        }

        let visible = visibilityChecker.isCursorVisible()
        let now = clock()
        var action: MoveAction = .none

        lock.lock()
        latestLocation = location
        if !enabled {
            if overlayActive {
                overlayActive = false
                action = .hideOverlay
            }
        } else if visible == true {
            if overlayActive {
                overlayActive = false
                action = .hideOverlay
            }
        } else if visible == false && pressedButtons.isEmpty {
            if isBounceInFlight {
                if overlayActive {
                    action = .updateOverlay(location)
                }
            } else if now - lastWakeTime >= cooldownSeconds {
                lastWakeTime = now
                isBounceInFlight = true
                action = .startBounce(dockPointProvider())
            } else if overlayActive {
                action = .updateOverlay(location)
            }
        }
        lock.unlock()

        switch action {
        case .none:
            break
        case .hideOverlay:
            overlayController.hide()
        case .updateOverlay(let point):
            overlayController.show(at: point)
        case .startBounce(let dockPoint):
            scheduler { [weak self] in
                self?.performBounce(to: dockPoint)
            }
        }
    }

    public func shutdown() {
        var shouldHide = false
        lock.lock()
        enabled = false
        pressedButtons.removeAll()
        if overlayActive {
            overlayActive = false
            shouldHide = true
        }
        lock.unlock()
        if shouldHide {
            overlayController.hide()
        }
    }

    private func performBounce(to dockPoint: CGPoint) {
        lock.lock()
        let stillEnabled = enabled
        lock.unlock()
        guard stillEnabled else {
            lock.lock()
            isBounceInFlight = false
            lock.unlock()
            return
        }

        dockBouncePerformer.moveCursor(to: dockPoint)
        if bounceDelaySeconds > 0 {
            Thread.sleep(forTimeInterval: bounceDelaySeconds)
        }

        lock.lock()
        let returnPoint = latestLocation
        let activeAfterSleep = enabled
        lock.unlock()

        if activeAfterSleep {
            dockBouncePerformer.moveCursor(to: returnPoint)
        }

        let visibleAfter = visibilityChecker.isCursorVisible()
        var showFallback = false
        var hideFallback = false

        lock.lock()
        isBounceInFlight = false
        if enabled && visibleAfter == false {
            overlayActive = true
            showFallback = true
        } else if overlayActive {
            overlayActive = false
            hideFallback = true
        }
        lock.unlock()

        if showFallback {
            overlayController.show(at: returnPoint)
        } else if hideFallback {
            overlayController.hide()
        }
    }
}
