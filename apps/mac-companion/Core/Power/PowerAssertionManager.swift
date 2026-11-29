import Foundation
import IOKit.pwr_mgt

public enum PowerAssertionKind: String, Sendable {
    case preventUserIdleSystemSleep = "PreventUserIdleSystemSleep"
    case preventUserIdleDisplaySleep = "PreventUserIdleDisplaySleep"
}

public enum PowerAssertionError: Error, LocalizedError, Sendable {
    case createFailed(kind: PowerAssertionKind, code: IOReturn)

    public var errorDescription: String? {
        switch self {
        case .createFailed(let kind, let code):
            return "IOPMAssertionCreateWithName(\(kind.rawValue)) failed with IOReturn \(code)."
        }
    }
}

/// Abstracts IOKit power assertion creation/release for deterministic unit testing.
public protocol IOPMAssertionDriver: Sendable {
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32
    func releaseAssertion(id: UInt32) -> Bool
}

public final class LiveIOPMAssertionDriver: IOPMAssertionDriver, @unchecked Sendable {
    public init() {}

    public func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kind.rawValue as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        guard status == kIOReturnSuccess else {
            throw PowerAssertionError.createFailed(kind: kind, code: status)
        }
        return UInt32(assertionID)
    }

    public func releaseAssertion(id: UInt32) -> Bool {
        IOPMAssertionRelease(IOPMAssertionID(id)) == kIOReturnSuccess
    }
}

public struct PowerAssertionSnapshot: Equatable, Sendable {
    public let sessionAssertionActive: Bool
    public let idleKeepAwakeEnabled: Bool
    public let anyAssertionActive: Bool
    public let lastError: String?

    public init(
        sessionAssertionActive: Bool = false,
        idleKeepAwakeEnabled: Bool = false,
        lastError: String? = nil
    ) {
        self.sessionAssertionActive = sessionAssertionActive
        self.idleKeepAwakeEnabled = idleKeepAwakeEnabled
        self.anyAssertionActive = sessionAssertionActive || idleKeepAwakeEnabled
        self.lastError = lastError
    }
}

/// Manages dual-scoped IOKit sleep-prevention assertions:
/// 1) Streaming session assertions (system + display sleep), bound to VirtualDisplayManager.
/// 2) Optional menu-bar idle keep-awake assertion (system sleep only), independent of sessions.
public final class PowerAssertionManager: @unchecked Sendable {
    private let driver: IOPMAssertionDriver
    private let logger: StructuredLogger?
    private let lock = NSLock()

    private var sessionSystemAssertionID: UInt32?
    private var sessionDisplayAssertionID: UInt32?
    private var idleSystemAssertionID: UInt32?
    private var lastError: String?

    public var onStateChange: (@Sendable (PowerAssertionSnapshot) -> Void)?

    public init(
        driver: IOPMAssertionDriver = LiveIOPMAssertionDriver(),
        logger: StructuredLogger? = nil
    ) {
        self.driver = driver
        self.logger = logger
    }

    deinit {
        releaseAll(reason: "deinit")
    }

    public var isSessionAssertionActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionSystemAssertionID != nil || sessionDisplayAssertionID != nil
    }

    public var isIdleKeepAwakeEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return idleSystemAssertionID != nil
    }

    public var isAnyAssertionActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionSystemAssertionID != nil || sessionDisplayAssertionID != nil || idleSystemAssertionID != nil
    }

    public func currentSnapshot() -> PowerAssertionSnapshot {
        lock.lock()
        let snap = makeSnapshotLocked()
        lock.unlock()
        return snap
    }

    /// Acquires both System and Display idle-sleep prevention assertions atomically for an active session.
    @discardableResult
    public func acquireSessionAssertions(
        reason: String = "SunDeck Remote Streaming Session"
    ) -> Bool {
        lock.lock()
        if sessionSystemAssertionID != nil && sessionDisplayAssertionID != nil {
            lastError = nil
            let snap = makeSnapshotLocked()
            lock.unlock()
            notifyStateChange(snap)
            return true
        }

        var newlyCreatedSystemID: UInt32?
        do {
            let sysID: UInt32
            if let existing = sessionSystemAssertionID {
                sysID = existing
            } else {
                sysID = try driver.createAssertion(kind: .preventUserIdleSystemSleep, reason: reason)
                newlyCreatedSystemID = sysID
            }

            let dispID: UInt32
            if let existing = sessionDisplayAssertionID {
                dispID = existing
            } else {
                dispID = try driver.createAssertion(kind: .preventUserIdleDisplaySleep, reason: reason)
            }

            sessionSystemAssertionID = sysID
            sessionDisplayAssertionID = dispID
            lastError = nil
            let snap = makeSnapshotLocked()
            lock.unlock()

            logger?.info("power.session_assertions_acquired", "Acquired IOKit session sleep prevention assertions.", fields: [
                "system_assertion_id": .int(Int(sysID)),
                "display_assertion_id": .int(Int(dispID))
            ])
            notifyStateChange(snap)
            return true
        } catch {
            // Roll back partial acquisition so assertions never leak.
            if let createdSys = newlyCreatedSystemID {
                _ = driver.releaseAssertion(id: createdSys)
            }
            lastError = error.localizedDescription
            let active = (sessionSystemAssertionID != nil || sessionDisplayAssertionID != nil)
            let snap = makeSnapshotLocked()
            lock.unlock()

            logger?.error("power.session_assertions_failed", "Failed to acquire IOKit session assertions: \(error.localizedDescription)")
            notifyStateChange(snap)
            return active
        }
    }

    /// Releases session-scoped assertions. Returns true if any session assertion was active and released.
    @discardableResult
    public func releaseSessionAssertions(reason: String = "session_ended") -> Bool {
        lock.lock()
        let sysID = sessionSystemAssertionID
        let dispID = sessionDisplayAssertionID
        sessionSystemAssertionID = nil
        sessionDisplayAssertionID = nil
        let hadActive = (sysID != nil || dispID != nil)
        let snap = makeSnapshotLocked()
        lock.unlock()

        guard hadActive else {
            return false
        }

        if let dispID {
            _ = driver.releaseAssertion(id: dispID)
        }
        if let sysID {
            _ = driver.releaseAssertion(id: sysID)
        }

        logger?.info("power.session_assertions_released", "Released IOKit session sleep prevention assertions.", fields: [
            "reason": .string(reason)
        ])
        notifyStateChange(snap)
        return true
    }

    /// Enables or disables the optional menu-bar idle system-sleep prevention assertion.
    @discardableResult
    public func setIdleKeepAwake(
        _ enabled: Bool,
        reason: String = "SunDeck Idle Keep-Awake"
    ) -> Bool {
        lock.lock()
        if enabled {
            if idleSystemAssertionID != nil {
                lastError = nil
                let snap = makeSnapshotLocked()
                lock.unlock()
                notifyStateChange(snap)
                return true
            }
            do {
                let id = try driver.createAssertion(kind: .preventUserIdleSystemSleep, reason: reason)
                idleSystemAssertionID = id
                lastError = nil
                let snap = makeSnapshotLocked()
                lock.unlock()

                logger?.info("power.idle_keep_awake_enabled", "Enabled menu-bar idle keep-awake assertion.", fields: [
                    "assertion_id": .int(Int(id))
                ])
                notifyStateChange(snap)
                return true
            } catch {
                lastError = error.localizedDescription
                let snap = makeSnapshotLocked()
                lock.unlock()
                logger?.error("power.idle_keep_awake_failed", "Failed to enable idle keep-awake: \(error.localizedDescription)")
                notifyStateChange(snap)
                return false
            }
        } else {
            let existingID = idleSystemAssertionID
            idleSystemAssertionID = nil
            lastError = nil
            let snap = makeSnapshotLocked()
            lock.unlock()

            if let existingID {
                _ = driver.releaseAssertion(id: existingID)
                logger?.info("power.idle_keep_awake_disabled", "Disabled menu-bar idle keep-awake assertion.")
                notifyStateChange(snap)
            }
            return true
        }
    }

    public func releaseAll(reason: String = "app_shutdown") {
        lock.lock()
        let sysID = sessionSystemAssertionID
        let dispID = sessionDisplayAssertionID
        let idleID = idleSystemAssertionID
        sessionSystemAssertionID = nil
        sessionDisplayAssertionID = nil
        idleSystemAssertionID = nil
        let hadAny = (sysID != nil || dispID != nil || idleID != nil)
        let snap = makeSnapshotLocked()
        lock.unlock()

        guard hadAny else { return }

        if let dispID { _ = driver.releaseAssertion(id: dispID) }
        if let sysID { _ = driver.releaseAssertion(id: sysID) }
        if let idleID { _ = driver.releaseAssertion(id: idleID) }

        logger?.info("power.all_assertions_released", "Released all IOKit power assertions.", fields: [
            "reason": .string(reason)
        ])
        notifyStateChange(snap)
    }

    private func makeSnapshotLocked() -> PowerAssertionSnapshot {
        PowerAssertionSnapshot(
            sessionAssertionActive: sessionSystemAssertionID != nil || sessionDisplayAssertionID != nil,
            idleKeepAwakeEnabled: idleSystemAssertionID != nil,
            lastError: lastError
        )
    }

    private func notifyStateChange(_ snapshot: PowerAssertionSnapshot) {
        let callback = onStateChange
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }
}
