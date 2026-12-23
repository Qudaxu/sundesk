import CoreFoundation
import CryptoKit
import Foundation
import Network

public struct SyncDisplayStatusProvider: Sendable {
    public let virtualDisplayActive: @Sendable () -> Bool
    public let activeDisplayId: @Sendable () -> Int?

    public init(
        virtualDisplayActive: @escaping @Sendable () -> Bool = { false },
        activeDisplayId: @escaping @Sendable () -> Int? = { nil }
    ) {
        self.virtualDisplayActive = virtualDisplayActive
        self.activeDisplayId = activeDisplayId
    }
}

public struct RemoteControlApplyFailure: Error, Sendable {
    public let rejectedFields: [RemoteControlField]
    public let error: IPCErrorDetail

    public init(rejectedFields: [RemoteControlField], error: IPCErrorDetail) {
        self.rejectedFields = rejectedFields
        self.error = error
    }
}

public struct SyncRemoteControlBridge: Sendable {
    public let currentState: @Sendable (_ clipboardSyncEnabled: Bool, _ licenseInfo: SyncLicenseInfo) -> RemoteHostState
    public let applyChanges: @Sendable (
        _ changes: RemoteControlChanges,
        _ currentClipboardSyncEnabled: Bool,
        _ licenseInfo: SyncLicenseInfo,
        _ setClipboardSyncEnabled: @escaping @Sendable (Bool) -> Void
    ) -> Result<Void, RemoteControlApplyFailure>

    public let restoreSessionBaseline: @Sendable (SyncLicenseInfo) -> Void
    public let setKeymapPausedForReclaim: @Sendable (Bool) -> Void

    public init(
        currentState: @escaping @Sendable (_ clipboardSyncEnabled: Bool, _ licenseInfo: SyncLicenseInfo) -> RemoteHostState,
        applyChanges: @escaping @Sendable (
            _ changes: RemoteControlChanges,
            _ currentClipboardSyncEnabled: Bool,
            _ licenseInfo: SyncLicenseInfo,
            _ setClipboardSyncEnabled: @escaping @Sendable (Bool) -> Void
        ) -> Result<Void, RemoteControlApplyFailure>,
        restoreSessionBaseline: @escaping @Sendable (SyncLicenseInfo) -> Void = { _ in },
        setKeymapPausedForReclaim: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.currentState = currentState
        self.applyChanges = applyChanges
        self.restoreSessionBaseline = restoreSessionBaseline
        self.setKeymapPausedForReclaim = setKeymapPausedForReclaim
    }

    public static func live(
        displayManager: VirtualDisplayManager,
        inputInterceptor: MacInputInterceptor,
        powerManager: PowerAssertionManager
    ) -> SyncRemoteControlBridge {
        SyncRemoteControlBridge(
            currentState: { clipboardSyncEnabled, licenseInfo in
                let disp = displayManager.currentState()
                let input = inputInterceptor.currentSnapshot()
                let power = powerManager.currentSnapshot()
                let displaySummary = VirtualDisplaySummary(
                    active: disp.activeDisplayId != nil,
                    isStandby: disp.isStandby,
                    displayId: disp.activeDisplayId,
                    logicalWidth: disp.logicalWidth,
                    logicalHeight: disp.logicalHeight,
                    physicalWidth: disp.physicalWidth,
                    physicalHeight: disp.physicalHeight,
                    hidpi: disp.hiDPI,
                    refreshRate: disp.refreshRate,
                    availableScaleModes: disp.availableScaleModes,
                    appName: disp.appName
                )
                return RemoteHostState(
                    keymapMode: input.activeMode,
                    keymapPaused: input.isPaused,
                    cursorGuardEnabled: input.cursorGuardEnabled,
                    terminalBypassEnabled: input.terminalBypassEnabled,
                    inputEngineReady: input.tapRunning,
                    accessibilityGranted: input.accessibilityTrusted,
                    preventSleepEnabled: power.idleKeepAwakeEnabled,
                    sessionPowerAssertionActive: power.sessionAssertionActive,
                    clipboardSyncEnabled: clipboardSyncEnabled,
                    displayScaleMode: disp.scaleMode,
                    virtualDisplay: displaySummary,
                    license: licenseInfo
                )
            },
            applyChanges: { changes, _, licenseInfo, setClipboardSyncEnabled in
                var rejected: [RemoteControlField] = []
                var firstError: IPCErrorDetail?

                if let requestedMode = changes.keymapMode,
                   requestedMode == .uuOffice && !licenseInfo.capabilities.uuOfficeKeymap {
                    rejected.append(.keymapMode)
                    firstError = firstError ?? IPCErrorDetail(
                        code: .licenseProRequired,
                        message: "UU Office keymap mode requires an active SunDeck Pro license when strict licensing is enforced.",
                        retryable: false,
                        details: [
                            "field": .string("keymap_mode"),
                            "requested_value": .string(requestedMode.rawValue),
                            "required_tier": .string("pro")
                        ]
                    )
                }

                if let requestedScale = changes.displayScaleMode {
                    let disp = displayManager.currentState()
                    if disp.activeDisplayId == nil || disp.isStandby {
                        rejected.append(.displayScaleMode)
                        firstError = firstError ?? IPCErrorDetail(
                            code: .controlDisplayNotActive,
                            message: "No active streaming virtual display; dynamic scaling requires an active remote session.",
                            retryable: true,
                            details: [
                                "field": .string("display_scale_mode"),
                                "requested_value": .string(requestedScale.rawValue)
                            ]
                        )
                    } else if requestedScale != .native1x && !licenseInfo.capabilities.dynamicHiDPI {
                        rejected.append(.displayScaleMode)
                        firstError = firstError ?? IPCErrorDetail(
                            code: .licenseProRequired,
                            message: "Dynamic HiDPI scaling requires an active SunDeck Pro license when strict licensing is enforced.",
                            retryable: false,
                            details: [
                                "field": .string("display_scale_mode"),
                                "requested_value": .string(requestedScale.rawValue),
                                "required_tier": .string("pro")
                            ]
                        )
                    }
                }

                if !rejected.isEmpty, let err = firstError {
                    return .failure(RemoteControlApplyFailure(rejectedFields: rejected, error: err))
                }

                // Apply fallible operations first and roll back if a later fallible step fails (All-or-Nothing).
                var previousPreventSleep: Bool?
                if let preventSleep = changes.preventSleepEnabled {
                    let prev = powerManager.currentSnapshot().idleKeepAwakeEnabled
                    guard powerManager.setIdleKeepAwake(preventSleep) else {
                        return .failure(RemoteControlApplyFailure(
                            rejectedFields: [.preventSleepEnabled],
                            error: IPCErrorDetail(
                                code: .controlApplyFailed,
                                message: "Failed to update macOS idle sleep prevention assertion.",
                                retryable: true
                            )
                        ))
                    }
                    previousPreventSleep = prev
                }

                if let requestedScale = changes.displayScaleMode {
                    if case .failure(let errResp) = displayManager.applyScaleMode(requestedScale) {
                        if let previousPreventSleep {
                            _ = powerManager.setIdleKeepAwake(previousPreventSleep)
                        }
                        return .failure(RemoteControlApplyFailure(
                            rejectedFields: [.displayScaleMode],
                            error: errResp.error
                        ))
                    }
                }

                if let mode = changes.keymapMode {
                    inputInterceptor.setMode(mode, persist: false)
                }
                if let paused = changes.keymapPaused {
                    inputInterceptor.setPaused(paused)
                }
                if let cursorGuard = changes.cursorGuardEnabled {
                    inputInterceptor.setCursorGuard(cursorGuard)
                }
                if let terminalBypass = changes.terminalBypassEnabled {
                    inputInterceptor.setTerminalBypass(terminalBypass)
                }
                if let clipEnabled = changes.clipboardSyncEnabled {
                    setClipboardSyncEnabled(clipEnabled)
                }

                return .success(())
            },
            restoreSessionBaseline: { license in
                inputInterceptor.flushSyntheticKeys(reason: "session_ownership_lost")
                inputInterceptor.setMode(license.capabilities.uuOfficeKeymap ? .uuOffice : .bypass, persist: false)
                inputInterceptor.setPaused(false)
                if license.capabilities.dynamicHiDPI {
                    _ = displayManager.applyScaleMode(.auto)
                }
            },
            setKeymapPausedForReclaim: { paused in
                inputInterceptor.flushSyntheticKeys(reason: paused ? "host_reclaim" : "host_resume")
                inputInterceptor.setPaused(paused)
            }
        )
    }
}

public final class SyncServer: @unchecked Sendable {
    public private(set) var config: SyncServerConfig
    public let identityBundle: TLSIdentityBundle
    public let pairingManager: PairingManager
    public let blobStore: BlobStore
    public let clipboardMonitor: ClipboardMonitor

    public typealias SunshinePinSubmitter = @Sendable (
        _ pin: String,
        _ clientName: String,
        _ completion: @escaping @Sendable (Result<Void, IPCErrorResponse>) -> Void
    ) -> Void

    fileprivate let sharedFolder: SharedFolderAccess
    private let configURL: URL
    private let logger: StructuredLogger?
    private let displayStatusProvider: SyncDisplayStatusProvider
    fileprivate let licenseManager: LicenseManager
    private let remoteControlBridge: SyncRemoteControlBridge?
    private let remoteAccessIntentProvider: (@Sendable () -> Bool)?
    fileprivate let sunshinePinSubmitter: SunshinePinSubmitter?
    private let advertiseBonjour: Bool
    private let queue = DispatchQueue(label: "com.sundeck.sync.server", qos: .userInitiated)
    private let lock = NSLock()
    private let queueKey = DispatchSpecificKey<Void>()

    private var listener: NWListener?
    private var actualPort: UInt16
    private var isListening = false
    private var portConflictError: String?
    private var connections: [UUID: SyncConnectionSession] = [:]
    private var activeFileTransfers: [UUID: String] = [:]
    private var localActivity = LocalActivity()
    private var remoteDataPaused = false
    private var remoteDataGeneration: UInt64 = 0
    private var pingTimer: DispatchSourceTimer?
    private var lastBroadcastHostState: RemoteHostState?

    private struct LocalActivity: Equatable {
        var viewingClientId: String?
        var videoStatusUnverified = false
        var clipboardClientId: String?
    }

    private struct SessionResult {
        let connectionId: UUID
        var state: SessionState
        var cursorAuthorityRetired: Bool = false
    }

    // Accessed on the network queue. Keep recent results for reconnect queries.
    private var sessionResults: [SessionResult] = []
    private var clipboardDelivery: (connectionId: UUID, epoch: UUID)?
    // An older confirmed run cannot regain authority after its query result ages out.
    private var previouslyConfirmedSessionIds: Set<String> = []
    private var explicitConfirmedSessionIds: Set<String> = []
    private static let queueKey = DispatchSpecificKey<Bool>()
    // Test fixtures may inject an independent observation before starting the server.
    var sessionOwnershipEvidence: (@Sendable (SessionIntent, UUID) -> Bool)?
    /// Allows a single authenticated companion to claim session control when no other paired
    /// companion is simultaneously active and remote data access is not paused.
    public var allowSingleActiveCompanionControl: Bool = false
    private static let retainedSessionCount = 128

    public var onGenerationMismatch: (@Sendable () -> Void)?
    public var onRemoteClientRevoked: (@Sendable (String) -> Void)?
    public var onSnapshotChange: ((SyncServerSnapshot) -> Void)?
    public var onCursorInboundMessage: (@Sendable (CursorWSInboundMessage, UUID, String) -> Void)?
    public var onCursorChannelDisconnected: (@Sendable (UUID, CursorRevokeReason) -> Void)?
    public var onCursorContextInvalidated: (@Sendable (CursorRevokeReason) -> Void)?
    public var onCursorControlConnectionClosed: (@Sendable (UUID, CursorRevokeReason) -> Void)?

    public enum WebSocketChannelKind: Sendable {
        case control
        case cursor
    }

    public struct ConfirmedControlBinding: Equatable, Sendable {
        public let controlConnectionId: UUID
        public let clientId: String
        public let sessionId: String
        public let usedExplicitEvidence: Bool
    }

    public init(
        config: SyncServerConfig? = nil,
        configURL: URL = SyncServerConfig.defaultConfigFileURL(),
        tlsDirectoryURL: URL = TLSIdentityManager.defaultStorageDirectoryURL(),
        pairingStorageURL: URL = PairingManager.defaultStorageURL(),
        clipboardMonitor: ClipboardMonitor? = nil,
        blobStore: BlobStore = BlobStore(),
        displayStatusProvider: SyncDisplayStatusProvider = SyncDisplayStatusProvider(),
        remoteControlBridge: SyncRemoteControlBridge? = nil,
        logger: StructuredLogger? = nil,
        licenseManager: LicenseManager? = nil,
        remoteAccessIntentProvider: (@Sendable () -> Bool)? = nil,
        sunshinePinSubmitter: SunshinePinSubmitter? = nil,
        advertiseBonjour: Bool = true
    ) throws {
        self.configURL = configURL
        queue.setSpecific(key: Self.queueKey, value: true)
        self.sharedFolder = SharedFolderAccess(
            storage: configURL.deletingLastPathComponent().appendingPathComponent("shared-folder.json"))
        let resolvedConfig = config ?? SyncServerConfigStore.loadOrCreate(at: configURL)
        self.config = resolvedConfig
        self.actualPort = resolvedConfig.listenPort
        self.logger = logger
        self.displayStatusProvider = displayStatusProvider
        self.remoteControlBridge = remoteControlBridge
        let authority = licenseManager ?? LicenseManager(
            storageURL: configURL.deletingLastPathComponent().appendingPathComponent("license.key"), logger: logger)
        self.licenseManager = authority
        self.remoteAccessIntentProvider = remoteAccessIntentProvider
        self.sunshinePinSubmitter = sunshinePinSubmitter
        self.advertiseBonjour = advertiseBonjour
        self.blobStore = blobStore

        let tlsManager = TLSIdentityManager(storageDirectory: tlsDirectoryURL)
        self.identityBundle = try tlsManager.loadOrCreateIdentity()

        self.pairingManager = PairingManager(
            storageURL: pairingStorageURL,
            serverId: resolvedConfig.serverId,
            certSHA256: identityBundle.certSHA256,
            logger: logger,
            licenseInfoProvider: { authority.syncLicenseInfo() },
            remoteAccessIntentProvider: remoteAccessIntentProvider
        )
        self.clipboardMonitor = clipboardMonitor ?? ClipboardMonitor(logger: logger)
        self.clipboardMonitor.configureDelivery(nil)

        queue.setSpecific(key: queueKey, value: ())
        self.pairingManager.onClientRevoked = { [weak self] clientId in
            guard let self else { return }
            if DispatchQueue.getSpecific(key: self.queueKey) != nil {
                self.stopRevokedClient(clientId)
            } else {
                self.queue.async { [weak self] in self?.stopRevokedClient(clientId) }
            }
        }
    }

    deinit {
        stop()
    }

    public func start() throws {
        lock.lock()
        let alreadyListening = isListening
        lock.unlock()
        if alreadyListening {
            return
        }
        try startListener(port: config.listenPort)
        clipboardMonitor.start(pollInterval: 0.3)
        startHeartbeatTimer()
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopOnQueue()
        } else {
            queue.sync(execute: stopOnQueue)
        }
    }

    private func stopOnQueue() {
        clipboardMonitor.stop()
        invalidateConfirmedSession()

        lock.lock()
        let activeListener = listener
        listener = nil
        let activeTimer = pingTimer
        pingTimer = nil
        let activeSessions = Array(connections.values)
        connections.removeAll()
        activeFileTransfers.removeAll()
        localActivity = LocalActivity()
        isListening = false
        lock.unlock()

        activeTimer?.cancel()
        activeListener?.cancel()
        for session in activeSessions {
            session.close(sendWSClose: true, reason: "Server shutting down")
        }
        emitSnapshot()
    }

    public func changePort(_ newPort: UInt16) throws {
        guard newPort > 0 else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Port must be between 1 and 65535.")
        }
        lock.lock()
        let activeListener = listener
        listener = nil
        config.listenPort = newPort
        actualPort = newPort
        portConflictError = nil
        try? SyncServerConfigStore.save(config, to: configURL)
        lock.unlock()

        activeListener?.cancel()
        try startListener(port: newPort)
    }

    public func setClipboardSyncEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.applyClipboardSyncEnabled(enabled)
            self?.broadcastHostState(reason: .hostChanged)
        }
    }

    private func applyClipboardSyncEnabled(_ enabled: Bool) {
        lock.lock()
        config.clipboardSyncEnabled = enabled
        try? SyncServerConfigStore.save(config, to: configURL)
        lock.unlock()

        refreshClipboardDelivery()
        emitSnapshot()
    }

    public func sharedFolderStatus() -> SharedFolderStatus {
        sharedFolder.status(currentRevisions: pairingManager.fileSharingRevisions())
    }

    public func setSharedFolder(_ folder: URL?, allowedClientIds: Set<String>) throws {
        let change = {
            let selected = Set(allowedClientIds.map { $0.lowercased() })
            let grants = self.pairingManager.fileSharingRevisions().filter { selected.contains($0.key) }
            try self.sharedFolder.configure(folder, grants: grants)
            self.cancelSharedFolderRequests()
            self.invalidateFolderViews()
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            try change()
        } else {
            try queue.sync(execute: change)
        }
    }

    public func setSharedFolderGrants(_ allowedClientIds: Set<String>) throws {
        let change = {
            let selected = Set(allowedClientIds.map { $0.lowercased() })
            let current = self.pairingManager.fileSharingRevisions()
            let previous = self.sharedFolder.status(currentRevisions: current).allowedClientIds
            try self.sharedFolder.updateGrants(current.filter { selected.contains($0.key) })
            self.cancelSharedFolderRequests(clientIds: previous.subtracting(selected))
            self.invalidateFolderViews(clientIds: previous.symmetricDifference(selected))
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            try change()
        } else {
            try queue.sync(execute: change)
        }
    }

    private func cancelSharedFolderRequests(clientIds: Set<String>? = nil) {
        lock.lock()
        let matches = connections.values.filter { connection in
            guard connection.isSharedFolderRequest else { return false }
            guard let clientIds else { return true }
            guard let id = connection.authenticatedClientId else { return false }
            return clientIds.contains(id.lowercased())
        }
        lock.unlock()
        for connection in matches {
            connection.close(sendWSClose: false, reason: "Sharing changed on the Mac")
        }
    }

    private func invalidateFolderViews(clientIds: Set<String>? = nil) {
        struct FileAccessChanged: Encodable {
            let type = "file_access_changed"
            let server_id: String
        }
        lock.lock()
        let targets = connections.values.filter { connection in
            guard connection.isControlWebSocketActive, let id = connection.authenticatedClientId else { return false }
            return clientIds?.contains(id.lowercased()) ?? true
        }
        let serverId = config.serverId
        lock.unlock()
        if !targets.isEmpty, let data = try? JSONEncoder().encode(FileAccessChanged(server_id: serverId)) {
            let frame = WebSocketCodec.encodeServerFrame(opcode: .text, payload: data)
            for target in targets { target.sendRaw(frame) }
        }
        emitSnapshot()
    }

    public func reclaimRemoteData() {
        queue.async { [weak self] in self?.pauseRemoteDataOnQueue() }
    }

    private func pauseRemoteDataOnQueue() {
        lock.lock()
        guard !remoteDataPaused else {
            lock.unlock()
            return
        }
        remoteDataPaused = true
        remoteDataGeneration &+= 1
        let currentConnections = Array(connections.values)
        lock.unlock()

        refreshClipboardDelivery()
        for connection in currentConnections where connection.isRemoteDataRequest {
            connection.close(sendWSClose: false, reason: "Mac paused remote data")
        }
        invalidateConfirmedSession()
        remoteControlBridge?.setKeymapPausedForReclaim(true)
        onCursorContextInvalidated?(.hostReclaim)
        closeAllCursorChannels(reason: "Host paused remote data", closeCode: 1000)

        // Keep the authenticated control channel open for truthful feedback and requery.
        for connection in currentConnections where connection.isControlWebSocketActive {
            if let result = sessionResults.last(where: { $0.connectionId == connection.id }) {
                connection.sendSessionState(result.state)
            }
        }
        broadcastHostState(reason: .sessionChanged)
        invalidateFolderViews(clientIds: sharedFolderStatus().allowedClientIds)
    }

    public func resumeRemoteData() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.remoteDataPaused else {
                self.lock.unlock()
                return
            }
            self.remoteDataPaused = false
            self.lock.unlock()
            self.remoteControlBridge?.setKeymapPausedForReclaim(false)
            self.refreshClipboardDelivery()
            self.broadcastHostState(reason: .hostChanged)
            self.invalidateFolderViews(clientIds: self.sharedFolderStatus().allowedClientIds)
        }
    }

    fileprivate func remoteDataTicket() -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return remoteDataPaused ? nil : remoteDataGeneration
    }

    fileprivate func authorizeFileCommit(
        generation: UInt64, grant: SharedFolderAccess.Grant, cancellation: SharedTransferCancellation,
        _ operation: () throws -> SharedTransferReceipt
    ) throws -> SharedTransferReceipt {
        // Commit, local reclaim, and paired-token changes have a single ordering.
        try lock.withLock {
            guard !remoteDataPaused, remoteDataGeneration == generation else { throw SharedFolderAccessError.forbidden }
            return try pairingManager.withCurrentFileGrant(grant) {
                try cancellation.whileActive(operation)
            }
        }
    }

    @discardableResult
    public func refreshPairingPin() -> (pin: String, expiresAt: Date) {
        let pair = pairingManager.generatePin()
        emitSnapshot()
        return pair
    }

    public func revokePairedClient(clientId: String) {
        queue.async { [weak self] in
            _ = self?.pairingManager.revoke(clientId: clientId)
        }
    }

    private func stopRevokedClient(_ clientId: String) {
        disconnectClient(clientId: clientId, reason: "Token revoked", cursorRevokeReason: .revoked)
        onRemoteClientRevoked?(clientId)
        emitSnapshot()
    }

    public func sendCursorMessage(_ message: CursorWSOutboundMessage, to connectionId: UUID) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let target = self.connections[connectionId]
            self.lock.unlock()
            guard let target, target.isCursorWebSocketActive else { return }
            target.sendCursorMessage(message)
        }
    }

    public func closeCursorChannel(connectionId: UUID, reason: String, closeCode: UInt16 = 1000) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let target = self.connections[connectionId]
            self.lock.unlock()
            guard let target, target.isCursorWebSocketActive else { return }
            target.close(sendWSClose: true, reason: reason, closeCode: closeCode)
        }
    }

    private func closeAllCursorChannels(reason: String, closeCode: UInt16 = 1000) {
        lock.lock()
        let targets = connections.values.filter { $0.isCursorWebSocketActive }
        lock.unlock()
        for target in targets {
            target.close(sendWSClose: true, reason: reason, closeCode: closeCode)
        }
    }

    public func retireCursorAuthorityForEndedDisplaySession() {
        let work = {
            for index in self.sessionResults.indices where self.sessionResults[index].state.status == .confirmed {
                self.sessionResults[index].cursorAuthorityRetired = true
            }
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            work()
        } else {
            queue.async(execute: work)
        }
    }

    public func confirmedControlBinding(clientId: String, sessionId: String) -> ConfirmedControlBinding? {
        var result: ConfirmedControlBinding?
        let work = {
            guard self.remoteDataTicket() != nil,
                  self.currentLicenseInfo().tier != "expired",
                  let entry = self.sessionResults.first(where: {
                      $0.state.status == .confirmed &&
                      !$0.cursorAuthorityRetired &&
                      $0.state.identity.clientId.caseInsensitiveCompare(clientId) == .orderedSame &&
                      $0.state.identity.sessionId.caseInsensitiveCompare(sessionId) == .orderedSame
                  }) else {
                return
            }
            self.lock.lock()
            let owner = self.connections[entry.connectionId]
            self.lock.unlock()
            guard let owner, owner.isControlWebSocketActive else { return }
            result = ConfirmedControlBinding(
                controlConnectionId: entry.connectionId,
                clientId: entry.state.identity.clientId,
                sessionId: entry.state.identity.sessionId,
                usedExplicitEvidence: self.explicitConfirmedSessionIds.contains(entry.state.identity.sessionId.lowercased())
            )
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
        return result
    }

    public func isControlConnectionActive(_ connectionId: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return connections[connectionId]?.isControlWebSocketActive == true
    }

    public func currentSnapshot() -> SyncServerSnapshot {
        let pinState = pairingManager.currentPinState()
        let paired = pairingManager.pairedClients()
        let candidates = NetworkAddressDiscovery.discoverCandidates()

        lock.lock()
        let listening = isListening
        let port = actualPort
        let conflict = portConflictError
        let clipEnabled = config.clipboardSyncEnabled
        let dataPaused = remoteDataPaused
        let activeSessions = connections.values.filter { $0.isControlWebSocketActive }
        let wsCount = activeSessions.count
        let connectedIds = Set(activeSessions.compactMap { $0.authenticatedClientId })
        let activity = localActivity
        let fileTransferClientIds = Set(activeFileTransfers.values)
        lock.unlock()

        return SyncServerSnapshot(
            isListening: listening,
            listenPort: port,
            portConflictError: conflict,
            certSHA256: identityBundle.certSHA256,
            clipboardSyncEnabled: clipEnabled,
            remoteDataPaused: dataPaused,
            connectedClientCount: wsCount,
            connectedClientIds: connectedIds,
            viewingClientId: activity.viewingClientId,
            videoStatusUnverified: activity.videoStatusUnverified,
            clipboardClientId: activity.clipboardClientId,
            pairedClients: paired,
            activePin: pinState.pin,
            pinExpiresAt: pinState.expiresAt,
            pairingLockedUntil: pinState.lockedUntil,
            candidateAddresses: candidates,
            fileTransferClientIds: fileTransferClientIds
        )
    }

    public func currentListeningPort() -> UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return actualPort
    }

    // MARK: - Listener Setup

    private func startListener(port: UInt16) throws {
        let params = TLSIdentityManager.makeListenerParameters(identity: identityBundle.nwIdentity)
        let nwListener: NWListener
        if port == 0 {
            nwListener = try NWListener(using: params)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid port \(port).")
            }
            nwListener = try NWListener(using: params, on: nwPort)
            if advertiseBonjour {
                var txt = NWTXTRecord()
                txt["v"] = SyncProtocolConstants.protocolVersion
                txt["sid"] = config.serverId
                txt["fp"] = String(identityBundle.certSHA256.prefix(16))
                let serviceName = Host.current().localizedName ?? "SunDeck-Mac"
                nwListener.service = NWListener.Service(
                    name: serviceName,
                    type: "_sundeck._tcp",
                    domain: nil,
                    txtRecord: txt
                )
            }
        }

        let readySemaphore = DispatchSemaphore(value: 0)
        var startError: Error?

        nwListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let boundPort = nwListener.port?.rawValue ?? port
                self.lock.lock()
                self.actualPort = boundPort
                self.isListening = true
                self.portConflictError = nil
                self.lock.unlock()
                self.logger?.info("sync.server_listening", "SyncServer TLS listener ready.", fields: [
                    "port": .int(Int(boundPort))
                ])
                readySemaphore.signal()
                self.emitSnapshot()

            case .failed(let err):
                let message = Self.describeListenerFailure(err, port: port)
                self.lock.lock()
                self.isListening = false
                self.portConflictError = message
                self.lock.unlock()
                self.logger?.error("sync.server_failed", message)
                startError = err
                readySemaphore.signal()
                self.emitSnapshot()

            case .cancelled:
                self.lock.lock()
                self.isListening = false
                self.lock.unlock()
                readySemaphore.signal()

            default:
                break
            }
        }

        nwListener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }

        lock.lock()
        self.listener = nwListener
        lock.unlock()

        nwListener.start(queue: queue)
        _ = readySemaphore.wait(timeout: .now() + 5.0)
        if let startError {
            throw startError
        }
    }

    private static func describeListenerFailure(_ error: NWError, port: UInt16) -> String {
        if case .posix(let code) = error, code == .EADDRINUSE {
            return "Port \(port) is already in use (EADDRINUSE). Switch to an alternate port."
        }
        return "SyncServer listener failed on port \(port): \(error.localizedDescription)"
    }

    private func acceptConnection(_ connection: NWConnection) {
        let session = SyncConnectionSession(
            connection: connection,
            server: self,
            queue: queue,
            logger: logger
        )
        lock.lock()
        connections[session.id] = session
        lock.unlock()
        session.start()
    }

    fileprivate func markFileTransferStarted(id: UUID, clientId: String) {
        lock.lock()
        activeFileTransfers[id] = clientId
        lock.unlock()
        emitSnapshot()
    }

    fileprivate func removeSession(id: UUID, wasWebSocketActive: Bool, channelKind: WebSocketChannelKind) {
        if channelKind == .cursor {
            if wasWebSocketActive {
                onCursorChannelDisconnected?(id, .clientDisconnected)
            }
            lock.lock()
            connections.removeValue(forKey: id)
            lock.unlock()
            return
        }
        invalidateConfirmedSession(connectionId: id)
        onCursorControlConnectionClosed?(id, .clientDisconnected)
        lock.lock()
        let existed = connections.removeValue(forKey: id)
        let hadFileTransfer = activeFileTransfers.removeValue(forKey: id) != nil
        lock.unlock()
        if existed != nil && wasWebSocketActive {
            updateLocalActivity()
            emitSnapshot()
        } else if hadFileTransfer {
            emitSnapshot()
        }
    }

    fileprivate func markWebSocketActivated(session: SyncConnectionSession) {
        if session.channelKind == .cursor {
            if let id = session.authenticatedClientId {
                disconnectClient(
                    clientId: id,
                    except: session.id,
                    webSocketsOnly: true,
                    channelKind: .cursor,
                    reason: "Cursor WebSocket replaced",
                    closeCode: 1000
                )
            }
            return
        }
        if let id = session.authenticatedClientId {
            disconnectClient(
                clientId: id,
                except: session.id,
                webSocketsOnly: true,
                channelKind: .control,
                reason: "WebSocket replaced",
                closeCode: 1008
            )
        }
        let state = currentHostState()
        lock.lock()
        lastBroadcastHostState = state
        lock.unlock()
        session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
            requestId: nil,
            status: .sync,
            reason: .initialSync,
            state: state
        )))
        emitSnapshot()
    }

    public func currentHostState() -> RemoteHostState {
        lock.lock()
        let dataPaused = remoteDataPaused
        let clipEnabled = config.clipboardSyncEnabled && !dataPaused
        lock.unlock()
        let lic = currentLicenseInfo()
        if let remoteControlBridge {
            var state = remoteControlBridge.currentState(clipEnabled, lic)
            state.serverId = config.serverId
            state.remoteDataPaused = dataPaused ? true : nil
            return state
        }
        let dispActive = displayStatusProvider.virtualDisplayActive()
        let dispId = displayStatusProvider.activeDisplayId()
        var state = RemoteHostState(
            clipboardSyncEnabled: clipEnabled,
            displayScaleMode: dispActive ? .auto : .native1x,
            virtualDisplay: VirtualDisplaySummary(
                active: dispActive,
                isStandby: false,
                displayId: dispId,
                availableScaleModes: dispActive ? (lic.capabilities.dynamicHiDPI ? [.auto, .native1x] : [.native1x]) : []
            ),
            license: lic
        )
        state.serverId = config.serverId
        state.remoteDataPaused = dataPaused ? true : nil
        return state
    }

    public func broadcastHostState(reason: RemoteStateSyncReason) {
        if reason == .licenseChanged {
            if DispatchQueue.getSpecific(key: queueKey) == nil {
                queue.async { [weak self] in self?.broadcastHostState(reason: reason) }
                return
            }
            refreshClipboardDelivery()
        }
        let state = currentHostState()
        lock.lock()
        let unchanged = (lastBroadcastHostState == state)
        if !unchanged {
            lastBroadcastHostState = state
        }
        lock.unlock()
        if unchanged && (reason == .hostChanged || reason == .licenseChanged) {
            return
        }
        broadcast(.remoteStateSync(RemoteStateSync(
            requestId: nil,
            status: .sync,
            reason: reason,
            state: state
        )), excludingClientId: nil)
    }

    fileprivate func disconnectClient(
        clientId: String,
        except connectionId: UUID? = nil,
        webSocketsOnly: Bool = false,
        channelKind: WebSocketChannelKind? = nil,
        reason: String,
        closeCode: UInt16 = 1008,
        cursorRevokeReason: CursorRevokeReason = .replaced
    ) {
        lock.lock()
        let matching = connections.values.filter { conn in
            guard conn.id != connectionId,
                  conn.authenticatedClientId?.caseInsensitiveCompare(clientId) == .orderedSame else {
                return false
            }
            if webSocketsOnly && !conn.isWebSocketActive { return false }
            if let channelKind, conn.channelKind != channelKind { return false }
            return true
        }
        lock.unlock()
        for session in matching {
            if session.channelKind == .control {
                invalidateConfirmedSession(connectionId: session.id)
                onCursorControlConnectionClosed?(session.id, cursorRevokeReason)
                session.close(sendWSClose: true, reason: reason, closeCode: closeCode)
            } else {
                onCursorChannelDisconnected?(session.id, cursorRevokeReason)
                session.close(sendWSClose: true, reason: reason, closeCode: channelKind == .cursor ? 1000 : closeCode)
            }
        }
    }

    // MARK: - Clipboard Exchange

    private func refreshClipboardDelivery() {
        defer { updateLocalActivity() }
        let owner = clipboardAccessError() == nil ? confirmedClipboardOwner() : nil
        guard clipboardDelivery?.connectionId != owner?.id else { return }

        // Blob URLs are content-addressed. Their authorization ends with this clipboard epoch.
        blobStore.removeAll()
        guard let owner else {
            clipboardDelivery = nil
            clipboardMonitor.configureDelivery(nil)
            return
        }

        let epoch = UUID()
        clipboardDelivery = (owner.id, epoch)
        clipboardMonitor.configureDelivery { [weak self] payload in
            self?.queue.async { [weak self] in
                guard let self, self.clipboardDelivery?.epoch == epoch else { return }
                self.handleLocalClipboardChange(payload)
            }
        }
    }

    /// Called on the network queue. Publish only identities that still have an active transport.
    private func updateLocalActivity() {
        lock.lock()
        let activeResults = sessionResults.filter { connections[$0.connectionId]?.isControlWebSocketActive == true }
        let confirmed = activeResults.first { $0.state.status == .confirmed }
        let next = LocalActivity(
            viewingClientId: confirmed?.state.identity.clientId,
            videoStatusUnverified: activeResults.contains { $0.state.status == .unknown },
            clipboardClientId: clipboardDelivery.flatMap { connections[$0.connectionId]?.authenticatedClientId }
        )
        let changed = next != localActivity
        localActivity = next
        lock.unlock()
        if changed { emitSnapshot() }
    }

    private func confirmedClipboardOwner() -> SyncConnectionSession? {
        guard let result = sessionResults.first(where: { $0.state.status == .confirmed }) else { return nil }
        lock.lock()
        let owner = connections[result.connectionId]
        lock.unlock()
        guard let owner, owner.isControlWebSocketActive else { return nil }
        return owner
    }

    private func clipboardAccessError(image: Bool = false) -> IPCErrorResponse? {
        let license = currentLicenseInfo()
        guard license.tier != "expired", image ? license.capabilities.clipboardImage : license.capabilities.clipboardText else {
            return IPCErrorResponse(code: .licenseProRequired, message: "Clipboard requires an active trial or Host Pro.")
        }
        lock.lock()
        let paused = remoteDataPaused
        let enabled = config.clipboardSyncEnabled
        lock.unlock()
        if paused { return Self.remoteDataPausedError }
        if !enabled {
            return IPCErrorResponse(code: .sessionNotOwner, message: "Clipboard sharing is paused on the Mac.")
        }
        return nil
    }

    private func clipboardAccessError(
        for session: SyncConnectionSession, claimedOrigin: String?, image: Bool = false
    ) -> IPCErrorResponse? {
        if let error = clipboardAccessError(image: image) { return error }
        guard let clientId = session.authenticatedClientId,
              claimedOrigin == nil || claimedOrigin?.caseInsensitiveCompare(clientId) == .orderedSame,
              isConfirmedSessionOwner(session) else { return Self.sessionOwnershipError }
        return nil
    }

    fileprivate func authorizeClipboardBlob(clientId: String) -> Result<UUID, IPCErrorResponse> {
        refreshClipboardDelivery()
        if let error = clipboardAccessError(image: true) { return .failure(error) }
        guard let owner = confirmedSessionOwner(clientId: clientId),
              let delivery = clipboardDelivery, delivery.connectionId == owner.id else {
            return .failure(Self.sessionOwnershipError)
        }
        return .success(delivery.epoch)
    }

    private func handleLocalClipboardChange(_ payload: ClipboardLocalPayload) {
        guard clipboardAccessError() == nil, let owner = confirmedClipboardOwner() else {
            refreshClipboardDelivery()
            return
        }
        let timestamp = Int64(Date().timeIntervalSince1970)
        let message: ClipboardWSMessage

        switch payload {
        case .text(let text, let sha256):
            message = .textSync(ClipboardTextSync(
                sha256: sha256,
                payloadUTF8: text,
                timestamp: timestamp,
                originDeviceId: config.serverId
            ))

        case .image(let pngData, let mime, let sha256):
            guard clipboardAccessError(image: true) == nil else { return }
            switch blobStore.store(data: pngData, mime: mime, expectedSHA256: sha256) {
            case .success(let blob):
                message = .imageSync(ClipboardImageRefSync(
                    mime: blob.mime,
                    sha256: blob.sha256,
                    fileURL: blob.fileURL,
                    sizeBytes: blob.sizeBytes,
                    timestamp: timestamp,
                    originDeviceId: config.serverId
                ))
            case .failure(let err):
                logger?.warn("sync.blob_store_failed", err.error.message)
                return
            }
        }

        owner.sendWebSocketMessage(message)
    }

    fileprivate func handleIncomingClientMessage(
        _ message: ClipboardWSMessage,
        from session: SyncConnectionSession
    ) {
        switch message {
        case .textSync(let textMsg):
            if let error = clipboardAccessError(for: session, claimedOrigin: textMsg.originDeviceId) {
                session.sendWebSocketMessage(.ack(ClipboardAck(id: textMsg.id, status: .rejected, error: error.error)))
                return
            }
            guard !ClipboardMonitor.containsClipboardCredential(textMsg.payloadUTF8) else {
                session.sendWebSocketMessage(.ack(ClipboardAck(id: textMsg.id, status: .rejected,
                    error: IPCErrorDetail(code: .protoBadRequest, message: "Clipboard item contains SunDeck credentials.", retryable: false))))
                return
            }
            let status = clipboardMonitor.applyRemoteText(textMsg.payloadUTF8, sha256: textMsg.sha256)
            let ack = ClipboardAck(
                id: textMsg.id,
                status: status,
                error: status == .rejected ? IPCErrorDetail(
                    code: .clipboardHashMismatch,
                    message: "Text clipboard SHA-256 mismatch or pasteboard write failed.",
                    retryable: true
                ) : nil
            )
            session.sendWebSocketMessage(.ack(ack))

        case .imageSync(let imgMsg):
            if let error = clipboardAccessError(for: session, claimedOrigin: imgMsg.originDeviceId, image: true) {
                session.sendWebSocketMessage(.ack(ClipboardAck(id: imgMsg.id, status: .rejected, error: error.error)))
                return
            }
            let sha = imgMsg.sha256.lowercased()
            switch blobStore.fetch(sha256: sha) {
            case .success(let blob):
                let status = clipboardMonitor.applyRemoteImage(blob.data, mime: blob.mime, sha256: sha)
                let ack = ClipboardAck(
                    id: imgMsg.id,
                    status: status,
                    error: status == .rejected ? IPCErrorDetail(
                        code: .clipboardWriteFailed,
                        message: "Failed to write image to macOS pasteboard.",
                        retryable: true
                    ) : nil
                )
                session.sendWebSocketMessage(.ack(ack))

            case .failure(let err):
                session.sendWebSocketMessage(.ack(ClipboardAck(
                    id: imgMsg.id,
                    status: .rejected,
                    error: err.error
                )))
            }

        case .sessionIntent(let intent):
            handleSessionIntent(intent, from: session)

        case .remoteControlRequest(let req):
            handleRemoteControlRequest(req, from: session)

        case .ping(let ping):
            session.sendWebSocketMessage(.pong(WsPongFrame(timestamp: ping.timestamp)))

        case .pong, .ack, .error, .remoteStateSync:
            break
        }
    }

    private func handleSessionIntent(_ intent: SessionIntent, from session: SyncConnectionSession) {
        guard let clientId = session.authenticatedClientId,
              clientId.caseInsensitiveCompare(intent.clientId) == .orderedSame,
              config.serverId.caseInsensitiveCompare(intent.serverId) == .orderedSame else {
            session.sendWebSocketMessage(.error(WsErrorFrame(error: Self.sessionOwnershipError.error)))
            return
        }

        let sessionId = intent.sessionId.lowercased()
        if let result = sessionResults.first(where: { $0.state.identity.sessionId.lowercased() == sessionId }) {
            guard result.state.identity.clientId.caseInsensitiveCompare(clientId) == .orderedSame else {
                session.sendWebSocketMessage(.error(WsErrorFrame(error: Self.sessionOwnershipError.error)))
                return
            }
            // A repeated intent retrieves the result and never starts another session.
            session.sendSessionState(result.state)
            return
        }

        invalidateConfirmedSession(connectionId: session.id)
        var state = SessionState(identity: intent, status: .pending)
        session.sendSessionState(state)

        let hasExplicitEvidence = sessionOwnershipEvidence?(intent, session.id) == true
        let activeClients = Set(connections.values.compactMap {
            $0.isControlWebSocketActive ? $0.authenticatedClientId?.lowercased() : nil
        })
        let singleActiveCompanion = allowSingleActiveCompanionControl &&
            activeClients.count == 1 &&
            activeClients.contains(clientId.lowercased())

        if remoteDataTicket() != nil,
           !previouslyConfirmedSessionIds.contains(sessionId),
           !sessionResults.contains(where: { $0.state.status == .confirmed }),
           (hasExplicitEvidence || singleActiveCompanion) {
            previouslyConfirmedSessionIds.insert(sessionId)
            if hasExplicitEvidence {
                explicitConfirmedSessionIds.insert(sessionId)
            }
            state.status = .confirmed
        } else {
            state.status = .unknown
        }
        if sessionResults.count >= Self.retainedSessionCount,
           let oldestUnknown = sessionResults.firstIndex(where: { $0.state.status == .unknown }) {
            sessionResults.remove(at: oldestUnknown)
        }
        sessionResults.append(SessionResult(connectionId: session.id, state: state))
        refreshClipboardDelivery()
        session.sendSessionState(state)
    }

    private func invalidateConfirmedSession(connectionId: UUID? = nil) {
        guard let index = sessionResults.firstIndex(where: {
            $0.state.status == .confirmed && (connectionId == nil || $0.connectionId == connectionId)
        }) else { return }
        let invalidatedConnId = sessionResults[index].connectionId
        sessionResults[index].state.status = .unknown
        onCursorControlConnectionClosed?(invalidatedConnId, .sessionEnded)
        refreshClipboardDelivery()
        remoteControlBridge?.restoreSessionBaseline(currentLicenseInfo())
    }

    private func isConfirmedSessionOwner(_ session: SyncConnectionSession, sessionId: String? = nil) -> Bool {
        session.isControlWebSocketActive && sessionResults.contains {
            $0.connectionId == session.id && $0.state.status == .confirmed &&
            (sessionId == nil || $0.state.identity.sessionId.lowercased() == sessionId?.lowercased())
        }
    }

    fileprivate func confirmedSessionOwner(clientId: String) -> SyncConnectionSession? {
        lock.lock()
        defer { lock.unlock() }
        return connections.values.first {
            $0.authenticatedClientId?.caseInsensitiveCompare(clientId) == .orderedSame && isConfirmedSessionOwner($0)
        }
    }

    fileprivate func sessionState(sessionId: String, clientId: String) -> SessionState? {
        sessionResults.first {
            $0.state.identity.sessionId.caseInsensitiveCompare(sessionId) == .orderedSame &&
            $0.state.identity.clientId.caseInsensitiveCompare(clientId) == .orderedSame
        }?.state
    }

    fileprivate static let remoteDataPausedError = IPCErrorResponse(code: .sessionNotOwner,
        message: "Remote data is paused. Resume it on the Mac.")

    fileprivate static let sessionOwnershipError = IPCErrorResponse(code: .sessionNotOwner,
        message: "Verify the current session on the Mac.")

    private func handleRemoteControlRequest(_ req: RemoteControlRequest, from session: SyncConnectionSession) {
        switch req.action {
        case .getState:
            let state = currentHostState()
            session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
                requestId: req.requestId,
                status: .sync,
                reason: .query,
                state: state
            )))

        case .update:
            guard let changes = req.changes, !changes.isEmpty else {
                let state = currentHostState()
                session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
                    requestId: req.requestId,
                    status: .rejected,
                    reason: .controlRequest,
                    state: state,
                    rejectedFields: [.keymapMode],
                    error: IPCErrorDetail(
                        code: .protoBadRequest,
                        message: "Missing non-empty 'changes' payload.",
                        retryable: false
                    )
                )))
                return
            }

            let fields: [(RemoteControlField, Bool)] = [
                (.keymapMode, changes.keymapMode != nil),
                (.keymapPaused, changes.keymapPaused != nil),
                (.displayScaleMode, changes.displayScaleMode != nil)
            ]
            let lic = currentLicenseInfo()
            let rejection: IPCErrorDetail?
            if lic.tier == "expired" {
                rejection = IPCErrorDetail(code: .licenseProRequired,
                    message: "Session changes require an active trial or Host Pro.", retryable: false)
            } else if !isConfirmedSessionOwner(session, sessionId: req.sessionId) {
                rejection = Self.sessionOwnershipError.error
            } else {
                rejection = nil
            }
            if let rejection {
                session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
                    requestId: req.requestId, status: .rejected, reason: .controlRequest,
                    state: currentHostState(), rejectedFields: fields.filter { $0.1 }.map { $0.0 },
                    error: rejection
                )))
                return
            }
            lock.lock()
            let clipEnabled = config.clipboardSyncEnabled
            lock.unlock()

            let result: Result<Void, RemoteControlApplyFailure>
            if let remoteControlBridge {
                result = remoteControlBridge.applyChanges(changes, clipEnabled, lic) { [weak self] enabled in
                    self?.applyClipboardSyncEnabled(enabled)
                }
            } else {
                if let clip = changes.clipboardSyncEnabled {
                    applyClipboardSyncEnabled(clip)
                }
                result = .success(())
            }

            switch result {
            case .success:
                let newState = currentHostState()
                lock.lock()
                lastBroadcastHostState = newState
                lock.unlock()
                session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
                    requestId: req.requestId,
                    status: .applied,
                    reason: .controlRequest,
                    state: newState,
                    rejectedFields: [],
                    error: nil
                )))
                broadcast(.remoteStateSync(RemoteStateSync(
                    requestId: nil,
                    status: .sync,
                    reason: .hostChanged,
                    state: newState
                )), excludingClientId: session.authenticatedClientId)

            case .failure(let failure):
                let authoritativeState = currentHostState()
                session.sendWebSocketMessage(.remoteStateSync(RemoteStateSync(
                    requestId: req.requestId,
                    status: .rejected,
                    reason: .controlRequest,
                    state: authoritativeState,
                    rejectedFields: failure.rejectedFields,
                    error: IPCErrorDetail(code: failure.error.code, message: failure.error.message,
                        retryable: failure.error.retryable)
                )))
            }
        }
    }

    private func broadcast(_ message: ClipboardWSMessage, excludingClientId: String?) {
        guard let jsonData = try? message.encode() else { return }
        let frame = WebSocketCodec.encodeServerFrame(opcode: .text, payload: jsonData)

        lock.lock()
        let targets = connections.values.filter { session in
            guard session.isControlWebSocketActive else { return false }
            if let excluded = excludingClientId,
               let cid = session.authenticatedClientId,
               cid.caseInsensitiveCompare(excluded) == .orderedSame {
                return false
            }
            return true
        }
        lock.unlock()

        for target in targets {
            target.sendRaw(frame)
        }
    }

    // MARK: - Heartbeat

    private func startHeartbeatTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + SyncProtocolConstants.wsPingIntervalSeconds,
            repeating: SyncProtocolConstants.wsPingIntervalSeconds
        )
        timer.setEventHandler { [weak self] in
            self?.sweepAndPingWebSockets()
        }
        lock.lock()
        pingTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func sweepAndPingWebSockets() {
        let now = Date()
        lock.lock()
        let wsSessions = connections.values.filter { $0.isControlWebSocketActive || $0.isCursorWebSocketActive }
        lock.unlock()

        for session in wsSessions {
            if now.timeIntervalSince(session.lastPongAt) > SyncProtocolConstants.wsPongTimeoutSeconds {
                logger?.warn("sync.ws_pong_timeout", "Closing unresponsive WebSocket client.", fields: [
                    "client_id": .string(session.authenticatedClientId ?? "unknown")
                ])
                session.close(sendWSClose: true, reason: "Heartbeat timeout")
            } else {
                session.sendPing()
            }
        }
    }

    fileprivate func currentLicenseInfo() -> SyncLicenseInfo {
        licenseManager.syncLicenseInfo()
    }

    fileprivate func buildStatusResponse() -> ServerStatusResponse {
        let info = currentLicenseInfo()
        return ServerStatusResponse(
            serverId: config.serverId,
            serverName: Host.current().localizedName ?? "SunDeck-Mac",
            virtualDisplayActive: displayStatusProvider.virtualDisplayActive(),
            activeDisplayId: displayStatusProvider.activeDisplayId(),
            license: info,
            networkProfile: NetworkAddressDiscovery.buildNetworkProfile(
                remoteAccessIntent: remoteAccessIntentProvider?()
            )
        )
    }

    fileprivate func emitSnapshot() {
        let snapshot = currentSnapshot()
        onSnapshotChange?(snapshot)
    }
}

// MARK: - Per-Connection State Machine

private final class SyncConnectionSession: @unchecked Sendable {
    private enum Mode {
        case readingHead
        case readingBufferedBody(head: HTTPRequestHead, expectedLength: Int, buffer: Data)
        case readingChunkedBody(head: HTTPRequestHead, decoder: ChunkedBodyDecoder, buffer: Data)
        case sharedUpload(SharedUpload)
        case sharedDownload(SharedDownload)
        case webSocket
        case closing
        case closed
    }

    let id = UUID()
    private let connection: NWConnection
    private weak var server: SyncServer?
    private let queue: DispatchQueue
    private let logger: StructuredLogger?
    private let sharedTransferCancellation = SharedTransferCancellation()
    private let sharedFileIO = DispatchQueue(label: "com.sundeck.shared-file")
    private let remoteDataGeneration: UInt64?

    private var mode: Mode = .readingHead
    private var headBuffer = Data()
    private var wsCodec = WebSocketCodec()

    private(set) var channelKind: SyncServer.WebSocketChannelKind = .control
    private(set) var isWebSocketActive = false
    var isControlWebSocketActive: Bool { isWebSocketActive && channelKind == .control }
    var isCursorWebSocketActive: Bool { isWebSocketActive && channelKind == .cursor }
    private(set) var isRemoteDataRequest = false
    private(set) var isSharedFolderRequest = false
    private var clipboardBlobEpoch: UUID?
    private(set) var authenticatedClientId: String?
    private(set) var lastPongAt = Date()

    init(
        connection: NWConnection,
        server: SyncServer,
        queue: DispatchQueue,
        logger: StructuredLogger?
    ) {
        self.connection = connection
        self.server = server
        self.queue = queue
        self.logger = logger
        self.remoteDataGeneration = server.remoteDataTicket()
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.cleanup()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNext()
    }

    func sendRaw(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed({ [weak self] err in
            if err != nil {
                self?.cleanup()
            }
        }))
    }

    func sendWebSocketMessage(_ message: ClipboardWSMessage) {
        guard isWebSocketActive, let data = try? message.encode() else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .text, payload: data))
    }

    func sendSessionState(_ state: SessionState) {
        guard isWebSocketActive, let data = try? JSONEncoder().encode(state) else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .text, payload: data))
    }

    func sendCursorMessage(_ message: CursorWSOutboundMessage) {
        guard isCursorWebSocketActive, let data = try? message.encode() else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .text, payload: data))
    }

    func sendPing() {
        guard isWebSocketActive else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .ping))
    }

    func close(sendWSClose: Bool, reason: String, closeCode: UInt16 = 1008) {
        let wasWS = isWebSocketActive
        isWebSocketActive = false
        if sendWSClose && wasWS {
            mode = .closing
            var payload = Data([UInt8((closeCode >> 8) & 0xFF), UInt8(closeCode & 0xFF)])
            payload.append(contentsOf: reason.utf8.prefix(120))
            let closeFrame = WebSocketCodec.encodeServerFrame(opcode: .close, payload: payload)
            connection.send(content: closeFrame, completion: .contentProcessed({ [weak self] _ in
                self?.cleanup(previousWebSocketActive: true)
            }))
            return
        }
        cleanup(previousWebSocketActive: wasWS)
    }

    private func cleanup(previousWebSocketActive: Bool = false) {
        sharedTransferCancellation.cancel()
        let wasWS = isWebSocketActive || previousWebSocketActive
        if case .sharedUpload(let operation) = mode {
            sharedFileIO.async { operation.discardTemporaryFile() }
        }
        if case .closed = mode {
            return
        }
        mode = .closed
        isWebSocketActive = false
        connection.cancel()
        server?.removeSession(id: id, wasWebSocketActive: wasWS, channelKind: channelKind)
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let content, !content.isEmpty {
                self.handleIncomingBytes(content)
            }
            if error != nil {
                self.cleanup()
                return
            }
            if isComplete {
                switch self.mode {
                case .sharedDownload, .closing, .closed:
                    return
                default:
                    self.cleanup()
                    return
                }
            }
            if case .closed = self.mode {
                return
            }
            if case .closing = self.mode {
                return
            }
            switch self.mode {
            case .sharedUpload, .sharedDownload: return
            default: self.receiveNext()
            }
        }
    }

    private func handleIncomingBytes(_ data: Data) {
        switch mode {
        case .readingHead:
            headBuffer.append(data)
            switch HTTPRequestHead.parse(from: headBuffer) {
            case .failure(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .success(nil):
                break
            case .success(let parsed?):
                headBuffer.removeAll(keepingCapacity: false)
                handleRequestHead(parsed.head, initialBody: parsed.remainder)
            }

        case .readingBufferedBody(let head, let expectedLength, var body):
            body.append(data)
            if body.count >= expectedLength {
                let exactBody = body.subdata(in: body.startIndex..<(body.startIndex + expectedLength))
                dispatchBufferedHTTPRequest(head: head, body: exactBody)
            } else {
                mode = .readingBufferedBody(head: head, expectedLength: expectedLength, buffer: body)
            }

        case .readingChunkedBody(let head, let decoder, var body):
            switch decoder.feed(data) {
            case .failure(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .success(let chunks):
                for c in chunks {
                    body.append(c)
                }
                if decoder.isFinished {
                    dispatchBufferedHTTPRequest(head: head, body: body)
                } else {
                    mode = .readingChunkedBody(head: head, decoder: decoder, buffer: body)
                }
            }

        case .sharedUpload(let operation):
            acceptSharedUploadChunk(data, operation: operation)

        case .sharedDownload:
            break

        case .webSocket:
            switch wsCodec.feed(data, requireMasking: true) {
            case .failure(let err):
                sendWebSocketMessage(.error(WsErrorFrame(error: err.error)))
                close(sendWSClose: true, reason: err.error.message)
            case .success(let frames):
                for frame in frames {
                    handleWebSocketFrame(frame)
                }
            }

        case .closing, .closed:
            break
        }
    }

    private func handleRequestHead(_ head: HTTPRequestHead, initialBody: Data) {
        guard let server else {
            cleanup()
            return
        }

        if head.method == "GET", head.path == "/api/v1/protocol" {
            guard head.headers["authorization"] == nil,
                  head.headers["transfer-encoding"] == nil,
                  (head.headers["content-length"] ?? "0") == "0", initialBody.isEmpty else {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .protoBadRequest, message: "Probe must be anonymous and empty.")))
                return
            }
            struct Probe: Encodable {
                let protocol_version = "v1"
                let generation = 2
                let features = ["host_license", "session_owner", "fs"]
            }
            sendHTTPAndClose(HTTPResponseBuilder.json(Probe(), statusCode: 200))
            return
        }
        guard head.headers["x-sundeck-generation"] == "2" else {
            server.onGenerationMismatch?()
            sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                code: .protoUnsupportedVersion, message: "Update the Windows companion.", retryable: false)))
            return
        }

        if head.method == "GET" && head.path == "/api/v1/ws" {
            handleWebSocketUpgrade(head: head, trailingBytes: initialBody, kind: .control)
            return
        }
        if head.method == "GET" && head.path == "/api/v1/cursor/ws" {
            handleWebSocketUpgrade(head: head, trailingBytes: initialBody, kind: .cursor)
            return
        }

        // Reject retired file routes at the header boundary, before consuming their bodies.
        if head.path == "/api/v1/files" || head.path.hasPrefix("/api/v1/files/") {
            sendHTTPAndClose(HTTPResponseBuilder.error(
                .init(code: .protoBadRequest, message: "Unsupported endpoint."), statusCode: 404))
            return
        }

        isSharedFolderRequest = head.path.hasPrefix("/api/v1/fs/")
        isRemoteDataRequest = head.path == "/api/v1/blobs" || head.path.hasPrefix("/api/v1/blobs/") ||
            isSharedFolderRequest
        if isRemoteDataRequest, remoteDataGeneration == nil || server.remoteDataTicket() != remoteDataGeneration {
            let error: IPCErrorResponse
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let authError): error = authError
            case .authorized: error = SyncServer.remoteDataPausedError
            }
            sendHTTPAndClose(HTTPResponseBuilder.error(error))
            return
        }

        if (head.method == "POST" && head.path == "/api/v1/blobs") ||
            (head.method == "GET" && head.path.hasPrefix("/api/v1/blobs/")) {
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let error):
                sendHTTPAndClose(HTTPResponseBuilder.error(error))
                return
            case .authorized(let client):
                authenticatedClientId = client.id
                switch server.authorizeClipboardBlob(clientId: client.id) {
                case .failure(let error):
                    sendHTTPAndClose(HTTPResponseBuilder.error(error))
                    return
                case .success(let epoch):
                    clipboardBlobEpoch = epoch
                }
            }
        }

        if head.method == "POST", head.path == "/api/v1/fs/upload" {
            startSharedUpload(head: head, initialBody: initialBody, server: server)
            return
        }

        // Standard buffered endpoints (/pair, /status, /blobs)
        if head.isChunked {
            let decoder = ChunkedBodyDecoder()
            switch decoder.feed(initialBody) {
            case .failure(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .success(let chunks):
                var body = Data()
                for c in chunks { body.append(c) }
                if body.count > SyncProtocolConstants.maxImageBlobBytes + 4096 {
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .clipboardPayloadTooLarge,
                        message: "Request body exceeds maximum allowed size."
                    )))
                    return
                }
                if decoder.isFinished {
                    dispatchBufferedHTTPRequest(head: head, body: body)
                } else {
                    mode = .readingChunkedBody(head: head, decoder: decoder, buffer: body)
                }
            }
        } else {
            let contentLength = head.contentLength ?? 0
            guard contentLength >= 0 && contentLength <= SyncProtocolConstants.maxImageBlobBytes + 4096 else {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .clipboardPayloadTooLarge,
                    message: "Request Content-Length exceeds maximum allowed size."
                )))
                return
            }
            if initialBody.count >= contentLength {
                let exact = initialBody.subdata(in: initialBody.startIndex..<(initialBody.startIndex + contentLength))
                dispatchBufferedHTTPRequest(head: head, body: exact)
            } else {
                mode = .readingBufferedBody(head: head, expectedLength: contentLength, buffer: initialBody)
            }
        }
    }

    private func dispatchBufferedHTTPRequest(head: HTTPRequestHead, body: Data) {
        guard let server else {
            cleanup()
            return
        }

        if head.path.hasPrefix("/api/v1/fs/") {
            handleSharedFolderRequest(head: head, body: body, server: server)
            return
        }

        switch (head.method, head.path) {
        case ("POST", "/api/v1/pair"):
            let pairReq: PairRequest
            do {
                pairReq = try PairRequest.decodeStrict(from: body)
            } catch let err as SyncProtocolError {
                sendHTTPAndClose(HTTPResponseBuilder.error(err.response))
                return
            } catch {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .protoBadRequest,
                    message: "Invalid PairRequest payload."
                )))
                return
            }

            switch server.pairingManager.pair(request: pairReq, remoteIP: remoteIPString()) {
            case .success(let resp):
                server.disconnectClient(clientId: pairReq.clientId, except: id, reason: "Pairing replaced")
                server.emitSnapshot()
                sendHTTPAndClose(HTTPResponseBuilder.json(resp, statusCode: 200))
            case .failure(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            }

        case ("DELETE", "/api/v1/pair"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized:
                _ = server.pairingManager.revokeByAuthorizationHeader(head.headers["authorization"])
                sendHTTPAndClose(HTTPResponseBuilder.json(SimpleOKResponse(), statusCode: 200))
            }

        case ("POST", "/api/v1/license/activate"):
            if case .error(let error) = server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
                sendHTTPAndClose(HTTPResponseBuilder.error(error))
                return
            }
            guard let fields = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  fields.count == 2, let target = fields["server_id"], SyncValidation.isValidUUID(target),
                  let key = fields["license_key"] else {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .protoBadRequest, message: "Invalid activation request.")))
                return
            }
            guard target.caseInsensitiveCompare(server.config.serverId) == .orderedSame else {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .licenseTargetMismatch, message: "Verify the selected Mac.")))
                return
            }
            guard key.utf8.count <= 8192, Ed25519LicenseVerifier.isValidLicenseKeySyntax(key) else {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .licenseKeyInvalid, message: "Invalid Host Pro key.")))
                return
            }
            switch server.licenseManager.importKey(key) {
            case .activated:
                server.broadcastHostState(reason: .licenseChanged)
                sendHTTPAndClose(HTTPResponseBuilder.json(server.buildStatusResponse(), statusCode: 200))
            case .storageFailed:
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .licenseStorageFailed, message: "Check storage on the Mac and retry.", retryable: true)))
            case .rejected:
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .licenseKeyInvalid, message: "Invalid Host Pro key.")))
            }

        case ("GET", let path) where path.hasPrefix("/api/v1/session/"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized(let client):
                let sessionId = String(path.dropFirst("/api/v1/session/".count))
                guard body.isEmpty, !head.isChunked, SyncValidation.isValidUUID(sessionId) else {
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .protoBadRequest, message: "Provide a session UUID and an empty request.")))
                    return
                }
                guard let state = server.sessionState(sessionId: sessionId, clientId: client.id) else {
                    sendHTTPAndClose(HTTPResponseBuilder.error(SyncServer.sessionOwnershipError))
                    return
                }
                sendHTTPAndClose(HTTPResponseBuilder.json(state, statusCode: 200))
            }

        case ("GET", "/api/v1/status"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized:
                sendHTTPAndClose(HTTPResponseBuilder.json(server.buildStatusResponse(), statusCode: 200))
            }

        case ("POST", "/api/v1/sunshine/pair"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized(let client):
                authenticatedClientId = client.id
                guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      Set(obj.keys).isSubset(of: ["pin", "client_name"]),
                      let pin = obj["pin"] as? String,
                      pin.count == 4,
                      pin.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                      let clientName = obj["client_name"] as? String,
                      (1...128).contains(clientName.count) else {
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .protoBadRequest,
                        message: "Sunshine pair payload requires a 4-digit 'pin' and 1..128 char 'client_name'."
                    )))
                    return
                }
                guard let submitter = server.sunshinePinSubmitter else {
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .controlApplyFailed,
                        message: "Sunshine PIN proxy is not configured on this Mac."
                    ), statusCode: 503))
                    return
                }
                mode = .closing
                submitter(pin, clientName) { [weak self] result in
                    guard let self else { return }
                    self.queue.async {
                        switch result {
                        case .success:
                            self.sendHTTPAndClose(HTTPResponseBuilder.json(SunshinePairResponse(ok: true), statusCode: 200))
                        case .failure(let err):
                            let status = err.error.code == .protoBadRequest ? 400 : 502
                            self.sendHTTPAndClose(HTTPResponseBuilder.error(err, statusCode: status))
                        }
                    }
                }
            }

        case ("POST", "/api/v1/blobs"):
            guard validateClipboardBlobEpoch(server: server) else { return }
            let mime = head.headers["content-type"] ?? ""
            let expectedSHA = head.headers["x-content-sha256"]
            switch server.blobStore.store(data: body, mime: mime, expectedSHA256: expectedSHA) {
            case .success(let resp):
                sendHTTPAndClose(HTTPResponseBuilder.json(resp, statusCode: 201))
            case .failure(let error):
                sendHTTPAndClose(HTTPResponseBuilder.error(error))
            }

        case ("GET", let path) where path.hasPrefix("/api/v1/blobs/"):
            guard validateClipboardBlobEpoch(server: server) else { return }
            let sha = String(path.dropFirst("/api/v1/blobs/".count))
            switch server.blobStore.fetch(sha256: sha) {
            case .success(let blob):
                sendHTTPAndClose(HTTPResponseBuilder.build(statusCode: 200, contentType: blob.mime, body: blob.data))
            case .failure(let error):
                sendHTTPAndClose(HTTPResponseBuilder.error(error))
            }

        default:
            sendHTTPAndClose(HTTPResponseBuilder.error(
                IPCErrorResponse(code: .protoBadRequest, message: "Unsupported endpoint \(head.method) \(head.path)."),
                statusCode: 404
            ))
        }
    }

    private func handleSharedFolderRequest(head: HTTPRequestHead, body: Data, server: SyncServer) {
        let client: PairedClientSummary
        switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
        case .error(let error):
            sendHTTPAndClose(HTTPResponseBuilder.error(error))
            return
        case .authorized(let paired):
            client = paired
            authenticatedClientId = client.id
        }
        guard let generation = remoteDataGeneration, server.remoteDataTicket() == generation else {
            sendHTTPAndClose(HTTPResponseBuilder.error(SyncServer.remoteDataPausedError))
            return
        }
        guard let revision = PairingManager.fileSharingRevision(authorizationHeader: head.headers["authorization"]) else {
            sendHTTPAndClose(HTTPResponseBuilder.error(SharedFolderAccessError.forbidden.response))
            return
        }
        let grant = SharedFolderAccess.Grant(clientId: client.id, pairingRevision: revision)
        let caps = server.currentLicenseInfo().capabilities
        guard caps.fileDownload || caps.fileUpload else {
            sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(code: .licenseProRequired,
                message: "Shared folders require an active trial or Host Pro.")))
            return
        }

        do {
            if head.method == "GET", head.path == "/api/v1/fs/roots", body.isEmpty {
                let roots = try server.sharedFolder.roots(for: grant)
                sendHTTPAndClose(HTTPResponseBuilder.json(roots, statusCode: 200))
                return
            }
            guard head.method == "POST", body.count <= 1024 * 1024,
                  let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let root = fields["root_id"] as? String, SyncValidation.isValidUUID(root) else {
                throw SharedFolderAccessError.invalid
            }
            switch head.path {
            case "/api/v1/fs/download":
                guard caps.fileDownload else {
                    throw SharedFolderAccessError(.licenseProRequired, "File downloads require an active trial or Host Pro.")
                }
                guard fields.count == 3, let path = fields["path"] as? String,
                      let revision = fields["revision"] as? String, (1...128).contains(revision.utf8.count) else {
                    throw SharedFolderAccessError.invalid
                }
                let scope = sharedScope(server: server, root: root, grant: grant, path: path, generation: generation)
                let operation = try SharedDownload(scope: scope, revision: revision,
                    capacity: min(caps.maxDownloadFileBytes, SyncProtocolConstants.maxDownloadFileBytes))
                startSharedDownload(operation, clientId: client.id)
            case "/api/v1/fs/list":
                guard fields.count == 3, let path = fields["path"] as? String,
                      let hidden = fields["show_hidden"] as? NSNumber,
                      CFGetTypeID(hidden) == CFBooleanGetTypeID() else { throw SharedFolderAccessError.invalid }
                let entries = try server.sharedFolder.list(rootId: root, grant: grant,
                                                           path: path, showHidden: hidden.boolValue)
                sendHTTPAndClose(HTTPResponseBuilder.json(entries, statusCode: 200))
            case "/api/v1/fs/stat-batch":
                guard fields.count == 2, let paths = fields["paths"] as? [String] else {
                    throw SharedFolderAccessError.invalid
                }
                let entries = try server.sharedFolder.stat(rootId: root, grant: grant, paths: paths)
                sendHTTPAndClose(HTTPResponseBuilder.json(entries, statusCode: 200))
            case "/api/v1/fs/mkdir":
                guard caps.fileUpload else {
                    throw SharedFolderAccessError(.licenseProRequired, "Folder creation requires an active trial or Host Pro.")
                }
                guard fields.count == 2, let path = fields["path"] as? String else {
                    throw SharedFolderAccessError.invalid
                }
                let entry = try server.sharedFolder.mkdir(rootId: root, grant: grant, path: path)
                sendHTTPAndClose(HTTPResponseBuilder.json(entry, statusCode: 201))
            default:
                sendHTTPAndClose(HTTPResponseBuilder.error(
                    .init(code: .protoBadRequest, message: "Unknown shared folder endpoint."), statusCode: 404))
            }
        } catch let error as SharedFolderAccessError {
            sendHTTPAndClose(HTTPResponseBuilder.error(error.response))
        } catch {
            sendHTTPAndClose(HTTPResponseBuilder.error(
                .init(code: .fileIOError, message: "Could not access the shared folder.")))
        }
    }

    private func sharedScope(server: SyncServer, root: String, grant: SharedFolderAccess.Grant,
                             path: String, generation: UInt64) -> SharedTransferScope {
        SharedTransferScope(folder: server.sharedFolder, rootId: root, grant: grant, path: path,
            stillAuthorized: { [weak server, cancellation = sharedTransferCancellation] in
                guard let server, cancellation.isActive() else { return false }
                return server.remoteDataTicket() == generation &&
                    server.pairingManager.fileSharingRevisions()[grant.clientId.lowercased()] == grant.pairingRevision
            }, authorizeCommit: { [weak server, cancellation = sharedTransferCancellation] operation in
                guard let server else { throw SharedFolderAccessError.forbidden }
                return try server.authorizeFileCommit(generation: generation, grant: grant,
                                                      cancellation: cancellation, operation)
            })
    }

    private func startSharedUpload(head: HTTPRequestHead, initialBody: Data, server: SyncServer) {
        let authorization = head.headers["authorization"]
        let paired: PairedClientSummary
        switch server.pairingManager.authenticate(authorizationHeader: authorization) {
        case .error(let error):
            sendHTTPAndClose(HTTPResponseBuilder.error(error))
            return
        case .authorized(let client):
            paired = client
            authenticatedClientId = client.id
        }

        do {
            let capabilities = server.currentLicenseInfo().capabilities
            guard capabilities.fileUpload else {
                throw SharedFolderAccessError(.licenseProRequired, "File uploads require an active trial or Host Pro.")
            }
            let metadata = try SharedUploadMetadata.parse(head.headers["x-sundeck-metadata"])
            guard head.headers["transfer-encoding"] == nil, let length = head.contentLength, length >= 0,
                  UInt64(length) == metadata.size_bytes, initialBody.count <= length else {
                throw SharedFolderAccessError.invalid
            }
            guard let generation = remoteDataGeneration, server.remoteDataTicket() == generation,
                  let revision = PairingManager.fileSharingRevision(authorizationHeader: authorization) else {
                throw SharedFolderAccessError.forbidden
            }
            let grant = SharedFolderAccess.Grant(clientId: paired.id, pairingRevision: revision)
            let scope = sharedScope(server: server, root: metadata.root_id, grant: grant,
                                    path: metadata.path, generation: generation)
            let requireAbsent = head.headers["x-sundeck-require-absent"]
            guard requireAbsent == nil || requireAbsent == "1" else { throw SharedFolderAccessError.invalid }
            let operation = try SharedUpload(scope: scope, metadata: metadata,
                capacity: min(capabilities.maxUploadFileBytes, SyncProtocolConstants.maxUploadFileBytes),
                requireAbsent: requireAbsent != nil)
            mode = .sharedUpload(operation)
            server.markFileTransferStarted(id: id, clientId: paired.id)
            acceptSharedUploadChunk(initialBody, operation: operation)
        } catch {
            sendHTTPAndClose(HTTPResponseBuilder.error(sharedFileError(error)))
        }
    }

    private func acceptSharedUploadChunk(_ bytes: Data, operation: SharedUpload) {
        sharedFileIO.async { [weak self] in
            guard let self else { return }
            let result: Result<SharedTransferReceipt?, Error>
            do {
                result = .success(try operation.append(bytes) {
                    self.server?.currentLicenseInfo().capabilities.fileUpload ?? false
                })
            } catch {
                operation.discardTemporaryFile()
                result = .failure(error)
            }
            self.queue.async { [weak self] in
                guard let self, case .sharedUpload = self.mode else { return }
                switch result {
                case .success(nil): self.receiveNext()
                case .success(let receipt?): self.sendHTTPAndClose(HTTPResponseBuilder.json(receipt, statusCode: 201))
                case .failure(let error): self.sendHTTPAndClose(HTTPResponseBuilder.error(self.sharedFileError(error)))
                }
            }
        }
    }

    private func startSharedDownload(_ operation: SharedDownload, clientId: String) {
        let headers = HTTPResponseBuilder.streamHeaders(statusCode: 200,
            contentType: "application/octet-stream", contentLength: operation.size,
            extraHeaders: ["Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"])
        mode = .sharedDownload(operation)
        server?.markFileTransferStarted(id: id, clientId: clientId)
        if operation.size == 0 {
            sendHTTPAndClose(headers)
            return
        }
        connection.send(content: headers, completion: .contentProcessed({ [weak self] error in
            guard let self else { return }
            if error != nil { self.cleanup() }
            else { self.sendSharedDownloadChunk(operation) }
        }))
    }

    private func sendSharedDownloadChunk(_ operation: SharedDownload) {
        guard case .sharedDownload = mode else { return }
        sharedFileIO.async { [weak self] in
            let result = Result { try operation.nextChunk() }
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, case .sharedDownload = self.mode else { return }
                guard case .success(let part) = result else {
                    self.cleanup()
                    return
                }
                if part.complete {
                    self.sendHTTPAndClose(part.0)
                    return
                }
                self.connection.send(content: part.0, completion: .contentProcessed({ [weak self] error in
                    if error != nil { self?.cleanup() }
                    else { self?.sendSharedDownloadChunk(operation) }
                }))
            }
        }
    }

    private func sharedFileError(_ error: Error) -> IPCErrorResponse {
        if let failure = error as? SharedFolderAccessError { return failure.response }
        let cocoa = error as NSError
        if cocoa.domain == NSCocoaErrorDomain, cocoa.code == NSFileWriteOutOfSpaceError {
            return SharedFolderAccessError.operationFailed(ENOSPC).response
        }
        if cocoa.domain == NSCocoaErrorDomain, [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(cocoa.code) {
            return SharedFolderAccessError.operationFailed(EACCES).response
        }
        return IPCErrorResponse(code: .fileIOError, message: "Could not complete the shared file operation.")
    }

    private func validateClipboardBlobEpoch(server: SyncServer) -> Bool {
        if let clientId = authenticatedClientId {
            switch server.authorizeClipboardBlob(clientId: clientId) {
            case .success(let epoch) where epoch == clipboardBlobEpoch:
                return true
            case .failure(let error):
                sendHTTPAndClose(HTTPResponseBuilder.error(error))
                return false
            case .success:
                break
            }
        }
        sendHTTPAndClose(HTTPResponseBuilder.error(SyncServer.sessionOwnershipError))
        return false
    }

    private func handleWebSocketUpgrade(
        head: HTTPRequestHead,
        trailingBytes: Data,
        kind: SyncServer.WebSocketChannelKind
    ) {
        guard let server else {
            cleanup()
            return
        }

        switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
        case .error(let err):
            sendHTTPAndClose(HTTPResponseBuilder.error(err))
            return
        case .authorized(let client):
            if let claimedId = head.headers["x-client-id"],
               claimedId.caseInsensitiveCompare(client.id) != .orderedSame {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .sessionNotOwner, message: "Client identity must match the bearer token.")))
                return
            }
            authenticatedClientId = client.id
        }

        guard head.isWebSocketUpgrade,
              let key = head.headers["sec-websocket-key"],
              !key.isEmpty else {
            sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                code: .protoBadRequest,
                message: "Invalid WebSocket upgrade headers."
            )))
            return
        }

        channelKind = kind
        if kind == .cursor {
            wsCodec = WebSocketCodec(maxFrameBytes: CursorProtocolConstants.maxCursorWebSocketFrameBytes)
        }
        let accept = WebSocketCodec.acceptKey(for: key)
        mode = .webSocket
        isWebSocketActive = true
        lastPongAt = Date()

        sendRaw(HTTPResponseBuilder.websocketUpgrade(acceptKey: accept))
        server.markWebSocketActivated(session: self)

        if !trailingBytes.isEmpty {
            handleIncomingBytes(trailingBytes)
        }
    }

    private func handleWebSocketFrame(_ frame: WebSocketFrame) {
        lastPongAt = Date()
        switch frame.opcode {
        case .ping:
            sendRaw(WebSocketCodec.encodeServerFrame(opcode: .pong, payload: frame.payload))
        case .pong:
            break
        case .close:
            close(sendWSClose: false, reason: "Peer closed")
        case .text:
            if channelKind == .cursor {
                guard let clientId = authenticatedClientId else {
                    close(sendWSClose: true, reason: "Unauthorized cursor channel", closeCode: 1000)
                    return
                }
                do {
                    let message = try CursorWSInboundMessage.decodeStrict(from: frame.payload)
                    server?.onCursorInboundMessage?(message, id, clientId)
                } catch let err as SyncProtocolError {
                    close(sendWSClose: true, reason: err.response.error.message, closeCode: 1003)
                } catch {
                    close(sendWSClose: true, reason: "Invalid cursor WebSocket message.", closeCode: 1003)
                }
                return
            }
            do {
                let message = try ClipboardWSMessage.decodeStrict(from: frame.payload)
                server?.handleIncomingClientMessage(message, from: self)
            } catch let err as SyncProtocolError {
                sendWebSocketMessage(.error(WsErrorFrame(error: err.response.error)))
            } catch {
                sendWebSocketMessage(.error(WsErrorFrame(error: IPCErrorDetail(
                    code: .protoBadRequest,
                    message: "Invalid WebSocket message.",
                    retryable: false
                ))))
            }
        case .binary, .continuation:
            if channelKind == .cursor {
                close(sendWSClose: true, reason: "Binary frames are not supported on cursor channel.", closeCode: 1003)
                return
            }
            sendWebSocketMessage(.error(WsErrorFrame(error: IPCErrorDetail(
                code: .protoBadRequest,
                message: "Binary WebSocket frames are not supported; use HTTP Blob endpoints.",
                retryable: false
            ))))
        }
    }

    private func sendHTTPAndClose(_ responseData: Data) {
        mode = .closing
        connection.send(
            content: responseData,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed({ [weak self] err in
                guard let self else { return }
                if err != nil {
                    self.cleanup()
                    return
                }
                self.queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.cleanup()
                }
            })
        )
    }

    private func remoteIPString() -> String {
        if case .hostPort(let host, _) = connection.endpoint {
            var raw = "\(host)"
            if let pct = raw.firstIndex(of: "%") {
                raw = String(raw[..<pct])
            }
            if raw.hasPrefix("::ffff:") {
                return String(raw.dropFirst("::ffff:".count))
            }
            return raw
        }
        return "unknown"
    }
}
