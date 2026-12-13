import CoreFoundation
import CryptoKit
import Foundation
import Network
import UserNotifications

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

    public init(
        currentState: @escaping @Sendable (_ clipboardSyncEnabled: Bool, _ licenseInfo: SyncLicenseInfo) -> RemoteHostState,
        applyChanges: @escaping @Sendable (
            _ changes: RemoteControlChanges,
            _ currentClipboardSyncEnabled: Bool,
            _ licenseInfo: SyncLicenseInfo,
            _ setClipboardSyncEnabled: @escaping @Sendable (Bool) -> Void
        ) -> Result<Void, RemoteControlApplyFailure>,
        restoreSessionBaseline: @escaping @Sendable (SyncLicenseInfo) -> Void = { _ in }
    ) {
        self.currentState = currentState
        self.applyChanges = applyChanges
        self.restoreSessionBaseline = restoreSessionBaseline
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
            }
        )
    }
}

public final class SyncServer: @unchecked Sendable {
    public private(set) var config: SyncServerConfig
    public let identityBundle: TLSIdentityBundle
    public let pairingManager: PairingManager
    public let blobStore: BlobStore
    public let fileReceiver: FileUploadReceiver
    public let fileDownloadSender: FileDownloadSender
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
    private var recentFiles: [ReceivedFileRecord] = []
    private var localActivity = LocalActivity()
    private var remoteDataPaused = false
    private var remoteDataGeneration: UInt64 = 0
    private var pingTimer: DispatchSourceTimer?
    private var lastSweepAt = Date()
    private var lastBroadcastHostState: RemoteHostState?

    private struct LocalActivity: Equatable {
        var viewingClientId: String?
        var videoStatusUnverified = false
        var clipboardClientId: String?
    }

    private struct SessionResult {
        let connectionId: UUID
        var state: SessionState
    }

    // Accessed on the network queue. Keep recent results for reconnect queries.
    private var sessionResults: [SessionResult] = []
    private var clipboardDelivery: (connectionId: UUID, epoch: UUID)?
    // An older confirmed run cannot regain authority after its query result ages out.
    private var previouslyConfirmedSessionIds: Set<String> = []
    // Test fixtures may inject an independent observation before starting the server.
    var sessionOwnershipEvidence: (@Sendable (SessionIntent, UUID) -> Bool)?
    private static let retainedSessionCount = 128

    public var onGenerationMismatch: (@Sendable () -> Void)?
    public var onRemoteClientRevoked: (@Sendable (String) -> Void)?
    public var onSnapshotChange: ((SyncServerSnapshot) -> Void)?

    public init(
        config: SyncServerConfig? = nil,
        configURL: URL = SyncServerConfig.defaultConfigFileURL(),
        tlsDirectoryURL: URL = TLSIdentityManager.defaultStorageDirectoryURL(),
        pairingStorageURL: URL = PairingManager.defaultStorageURL(),
        clipboardMonitor: ClipboardMonitor? = nil,
        blobStore: BlobStore = BlobStore(),
        fileDownloadSender: FileDownloadSender? = nil,
        displayStatusProvider: SyncDisplayStatusProvider = SyncDisplayStatusProvider(),
        remoteControlBridge: SyncRemoteControlBridge? = nil,
        logger: StructuredLogger? = nil,
        licenseManager: LicenseManager? = nil,
        remoteAccessIntentProvider: (@Sendable () -> Bool)? = nil,
        sunshinePinSubmitter: SunshinePinSubmitter? = nil,
        advertiseBonjour: Bool = true
    ) throws {
        self.configURL = configURL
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
        self.fileDownloadSender = fileDownloadSender ?? FileDownloadSender(logger: logger)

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
        self.fileReceiver = FileUploadReceiver(
            inboxDirectory: URL(fileURLWithPath: resolvedConfig.inboxPath, isDirectory: true)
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
            guard connection.isWebSocketActive, let id = connection.authenticatedClientId else { return false }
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
        let cancelledOffers = fileDownloadSender.cancelAllActiveOffers()
        for connection in currentConnections where connection.isRemoteDataRequest {
            connection.close(sendWSClose: false, reason: "Mac paused remote data")
        }
        invalidateConfirmedSession()

        // Keep the authenticated control channel open for truthful feedback and requery.
        for connection in currentConnections where connection.isWebSocketActive {
            if let result = sessionResults.last(where: { $0.connectionId == connection.id }) {
                connection.sendSessionState(result.state)
            }
        }
        for transferId in cancelledOffers {
            broadcast(.fileTransferAck(FileTransferAck(transferId: transferId, status: .cancelled)),
                excludingClientId: nil)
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
        disconnectClient(clientId: clientId, reason: "Token revoked")
        onRemoteClientRevoked?(clientId)
        emitSnapshot()
    }

    public func currentSnapshot() -> SyncServerSnapshot {
        let pinState = pairingManager.currentPinState()
        let paired = pairingManager.pairedClients()
        let candidates = NetworkAddressDiscovery.discoverCandidates()
        let outgoing = fileDownloadSender.currentRecords()

        lock.lock()
        let listening = isListening
        let port = actualPort
        let conflict = portConflictError
        let clipEnabled = config.clipboardSyncEnabled
        let dataPaused = remoteDataPaused
        let activeSessions = connections.values.filter { $0.isWebSocketActive }
        let wsCount = activeSessions.count
        let connectedIds = Set(activeSessions.compactMap { $0.authenticatedClientId })
        let activity = localActivity
        let files = recentFiles
        let inbox = config.inboxPath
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
            recentFiles: files,
            outgoingFiles: outgoing,
            inboxPath: inbox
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

    fileprivate func removeSession(id: UUID, wasWebSocketActive: Bool) {
        invalidateConfirmedSession(connectionId: id)
        lock.lock()
        let existed = connections.removeValue(forKey: id)
        lock.unlock()
        if existed != nil && wasWebSocketActive {
            updateLocalActivity()
            emitSnapshot()
        }
    }

    fileprivate func markWebSocketActivated(session: SyncConnectionSession) {
        if let id = session.authenticatedClientId {
            disconnectClient(clientId: id, except: session.id, webSocketsOnly: true, reason: "WebSocket replaced")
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
        let clipEnabled = config.clipboardSyncEnabled && !remoteDataPaused
        lock.unlock()
        let lic = currentLicenseInfo()
        if let remoteControlBridge {
            var state = remoteControlBridge.currentState(clipEnabled, lic)
            state.serverId = config.serverId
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

    public func offerFileToConnectedClients(
        fileURL: URL,
        completion: (@Sendable (Result<FileOffer, IPCErrorResponse>) -> Void)? = nil
    ) {
        guard let dataGeneration = remoteDataTicket() else {
            completion?(.failure(Self.remoteDataPausedError))
            return
        }
        let lic = currentLicenseInfo()
        guard lic.capabilities.fileDownload else {
            let err = IPCErrorResponse(
                code: .licenseProRequired,
                message: SunDeckL10n.t(
                    "Sending files from Mac to Windows requires an active trial or SunDeck license.",
                    zh: "Mac → Windows 文件发送需要有效试用或 SunDeck 授权。"
                )
            )
            completion?(.failure(err))
            return
        }

        lock.lock()
        let hasActiveWS = connections.values.contains { $0.isWebSocketActive }
        lock.unlock()
        guard hasActiveWS else {
            let err = IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "No Windows companion is currently connected.",
                    zh: "当前没有已连接的 Windows 客户端。"
                )
            )
            completion?(.failure(err))
            return
        }

        let sender = self.fileDownloadSender
        let serverId = self.config.serverId
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let res = sender.prepareOffer(fileURL: fileURL, originDeviceId: serverId)
            guard let self else {
                completion?(res)
                return
            }
            self.queue.async {
                guard self.remoteDataTicket() == dataGeneration else {
                    if case .success(let offer) = res {
                        self.cancelOutgoingTransfer(transferId: offer.transferId)
                    }
                    completion?(.failure(Self.remoteDataPausedError))
                    return
                }
                if case .success(let offer) = res {
                    self.broadcast(.fileOffer(offer), excludingClientId: nil)
                }
                self.emitSnapshot()
                completion?(res)
            }
        }
    }

    public func cancelOutgoingTransfer(transferId: String) {
        if fileDownloadSender.cancel(transferId: transferId) {
            broadcast(.fileTransferAck(FileTransferAck(
                transferId: transferId,
                status: .cancelled
            )), excludingClientId: nil)
            emitSnapshot()
        }
    }

    fileprivate func disconnectClient(
        clientId: String, except connectionId: UUID? = nil, webSocketsOnly: Bool = false, reason: String
    ) {
        lock.lock()
        let matching = connections.values.filter {
            $0.id != connectionId && (!webSocketsOnly || $0.isWebSocketActive) &&
                $0.authenticatedClientId?.caseInsensitiveCompare(clientId) == .orderedSame
        }
        lock.unlock()
        for session in matching {
            invalidateConfirmedSession(connectionId: session.id)
            session.close(sendWSClose: true, reason: reason)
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
        let activeResults = sessionResults.filter { connections[$0.connectionId]?.isWebSocketActive == true }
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
        guard let owner, owner.isWebSocketActive else { return nil }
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

        case .fileTransferAck(let ack):
            guard remoteDataTicket() != nil else { return }
            fileDownloadSender.handleClientAck(ack)
            emitSnapshot()

        case .ping(let ping):
            session.sendWebSocketMessage(.pong(WsPongFrame(timestamp: ping.timestamp)))

        case .pong, .ack, .error, .remoteStateSync, .fileOffer:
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

        // Production has no independent evidence that can confirm the viewing device.
        if remoteDataTicket() != nil,
           !previouslyConfirmedSessionIds.contains(sessionId),
           !sessionResults.contains(where: { $0.state.status == .confirmed }),
           sessionOwnershipEvidence?(intent, session.id) == true {
            previouslyConfirmedSessionIds.insert(sessionId)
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
        sessionResults[index].state.status = .unknown
        refreshClipboardDelivery()
        remoteControlBridge?.restoreSessionBaseline(currentLicenseInfo())
    }

    private func isConfirmedSessionOwner(_ session: SyncConnectionSession, sessionId: String? = nil) -> Bool {
        session.isWebSocketActive && sessionResults.contains {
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
            guard session.isWebSocketActive else { return false }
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

    // MARK: - Heartbeat & Received Files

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
        let wsSessions = connections.values.filter { $0.isWebSocketActive }
        let shouldSweepFiles = now.timeIntervalSince(lastSweepAt) >= SyncProtocolConstants.fileOfferSweepIntervalSeconds
        if shouldSweepFiles {
            lastSweepAt = now
        }
        lock.unlock()

        if shouldSweepFiles {
            let removed = fileDownloadSender.sweepExpired()
            if removed > 0 {
                emitSnapshot()
            }
        }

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

    fileprivate func recordReceivedFile(_ response: FileUploadResponse) {
        let record = ReceivedFileRecord(
            id: response.fileId,
            savedName: response.savedName,
            savedPath: response.savedPath,
            sizeBytes: response.sizeBytes,
            sha256: response.sha256
        )
        lock.lock()
        recentFiles.insert(record, at: 0)
        if recentFiles.count > 10 {
            recentFiles.removeLast(recentFiles.count - 10)
        }
        let shouldNotify = config.notifyOnFileReceived
        lock.unlock()

        logger?.info("sync.file_received", "Saved uploaded file to SunDeckInbox.", fields: [
            "file_id": .string(response.fileId),
            "size_bytes": .int(Int(min(response.sizeBytes, UInt64(Int.max)))),
            "sha256": .string(response.sha256)
        ])

        if shouldNotify {
            postFileReceivedNotification(record)
        }
        emitSnapshot()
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

    private func postFileReceivedNotification(_ record: ReceivedFileRecord) {
        // Avoid calling UNUserNotificationCenter inside headless `swift test` bundles without Bundle ID.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = SunDeckL10n.t("SunDeck Received a File", zh: "SunDeck 已接收文件")
        content.body = record.savedName
        let request = UNNotificationRequest(
            identifier: "sundeck-file-\(record.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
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
        case streamingUpload(head: HTTPRequestHead, expectedRemaining: Int?, chunked: ChunkedBodyDecoder?, session: StreamingMultipartUploadSession)
        case streamingDownload(transferId: String, handle: FileHandle, bytesRemaining: UInt64, completed: Bool)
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
    private let wsCodec = WebSocketCodec()

    private(set) var isWebSocketActive = false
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

    func sendPing() {
        guard isWebSocketActive else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .ping))
    }

    func close(sendWSClose: Bool, reason: String) {
        let wasWS = isWebSocketActive
        isWebSocketActive = false
        if sendWSClose && wasWS {
            mode = .closing
            var payload = Data([0x03, 0xF0]) // 1008 Policy Violation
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
        if case .streamingUpload(_, _, _, let uploadSession) = mode {
            uploadSession.cancel()
        }
        if case .streamingDownload(let transferId, let handle, _, let completed) = mode {
            try? handle.close()
            if !completed {
                server?.fileDownloadSender.finishDownload(transferId: transferId, succeeded: false)
                server?.emitSnapshot()
            }
        }
        if case .closed = mode {
            return
        }
        mode = .closed
        isWebSocketActive = false
        connection.cancel()
        server?.removeSession(id: id, wasWebSocketActive: wasWS)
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
                case .streamingDownload, .sharedDownload, .closing, .closed:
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
            case .streamingDownload, .sharedUpload, .sharedDownload: return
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

        case .streamingUpload(let head, let expectedRemaining, let chunked, let uploadSession):
            feedStreamingUpload(head: head, expectedRemaining: expectedRemaining, chunked: chunked, session: uploadSession, data: data)

        case .sharedUpload(let operation):
            acceptSharedUploadChunk(data, operation: operation)

        case .sharedDownload:
            break

        case .streamingDownload:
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
            handleWebSocketUpgrade(head: head, trailingBytes: initialBody)
            return
        }

        isSharedFolderRequest = head.path.hasPrefix("/api/v1/fs/")
        isRemoteDataRequest = head.path == "/api/v1/blobs" || head.path.hasPrefix("/api/v1/blobs/") ||
            head.path.hasPrefix("/api/v1/files/") || head.path.hasPrefix("/api/v1/fs/")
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

        if head.method == "GET" && head.path.hasPrefix("/api/v1/files/download/") {
            handleStreamingDownload(head: head, server: server)
            return
        }

        if head.method == "POST" && head.path == "/api/v1/files/upload" {
            switch server.pairingManager.authenticate(
                authorizationHeader: head.headers["authorization"]
            ) {
            case .error(let authErr):
                sendHTTPAndClose(HTTPResponseBuilder.error(authErr))
                return
            case .authorized(let client):
                authenticatedClientId = client.id
            }

            if !server.currentLicenseInfo().capabilities.fileUpload {
                sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                    code: .licenseProRequired,
                    message: "File upload requires an active SunDeck Pro license when strict licensing is enforced."
                )))
                return
            }

            switch server.fileReceiver.beginStreamingUpload(
                headers: head.headers,
                contentTypeHeader: head.headers["content-type"]
            ) {
            case .failure(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .success(let uploadSession):
                if head.isChunked {
                    let decoder = ChunkedBodyDecoder()
                    mode = .streamingUpload(head: head, expectedRemaining: nil, chunked: decoder, session: uploadSession)
                    feedStreamingUpload(head: head, expectedRemaining: nil, chunked: decoder, session: uploadSession, data: initialBody)
                } else if let contentLength = head.contentLength, contentLength > 0 {
                    mode = .streamingUpload(head: head, expectedRemaining: contentLength, chunked: nil, session: uploadSession)
                    feedStreamingUpload(head: head, expectedRemaining: contentLength, chunked: nil, session: uploadSession, data: initialBody)
                } else {
                    uploadSession.cancel()
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .protoBadRequest,
                        message: "POST /api/v1/files/upload requires Content-Length or Transfer-Encoding: chunked."
                    )))
                }
            }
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

    private func feedStreamingUpload(
        head: HTTPRequestHead,
        expectedRemaining: Int?,
        chunked: ChunkedBodyDecoder?,
        session uploadSession: StreamingMultipartUploadSession,
        data: Data
    ) {
        if let chunked {
            switch chunked.feed(data) {
            case .failure(let err):
                uploadSession.cancel()
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
                return
            case .success(let chunks):
                for c in chunks {
                    if let err = uploadSession.appendChunk(c) {
                        sendHTTPAndClose(HTTPResponseBuilder.error(err))
                        return
                    }
                }
                if chunked.isFinished {
                    finishStreamingUpload(uploadSession)
                }
            }
        } else if let remaining = expectedRemaining {
            let take = min(remaining, data.count)
            if take > 0 {
                let slice = data.subdata(in: data.startIndex..<(data.startIndex + take))
                if let err = uploadSession.appendChunk(slice) {
                    sendHTTPAndClose(HTTPResponseBuilder.error(err))
                    return
                }
            }
            let nextRemaining = remaining - take
            if nextRemaining <= 0 {
                finishStreamingUpload(uploadSession)
            } else {
                mode = .streamingUpload(head: head, expectedRemaining: nextRemaining, chunked: nil, session: uploadSession)
            }
        }
    }

    private func finishStreamingUpload(_ uploadSession: StreamingMultipartUploadSession) {
        switch uploadSession.finish() {
        case .success(let response):
            server?.recordReceivedFile(response)
            sendHTTPAndClose(HTTPResponseBuilder.json(response, statusCode: 201))
        case .failure(let err):
            sendHTTPAndClose(HTTPResponseBuilder.error(err))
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
                startSharedDownload(operation)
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

    private func startSharedDownload(_ operation: SharedDownload) {
        let headers = HTTPResponseBuilder.streamHeaders(statusCode: 200,
            contentType: "application/octet-stream", contentLength: operation.size,
            extraHeaders: ["Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"])
        mode = .sharedDownload(operation)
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

    private func handleWebSocketUpgrade(head: HTTPRequestHead, trailingBytes: Data) {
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

    private func handleStreamingDownload(head: HTTPRequestHead, server: SyncServer) {
        let clientId: String
        switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
        case .error(let err):
            sendHTTPAndClose(HTTPResponseBuilder.error(err))
            return
        case .authorized(let client):
            authenticatedClientId = client.id
            clientId = client.id
        }

        if !server.currentLicenseInfo().capabilities.fileDownload {
            sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                code: .licenseProRequired,
                message: "File download requires an active SunDeck Pro license when strict licensing is enforced."
            )))
            return
        }

        let transferId = String(head.path.dropFirst("/api/v1/files/download/".count))
        switch server.fileDownloadSender.beginDownload(transferId: transferId, clientId: clientId) {
        case .failure(let err):
            let statusOverride: Int? = (err.error.code == .protoBadRequest && err.error.retryable) ? 409 : nil
            sendHTTPAndClose(HTTPResponseBuilder.error(err, statusCode: statusOverride))
        case .success(let lease):
            let headerData = HTTPResponseBuilder.streamHeaders(
                statusCode: 200,
                contentType: "application/octet-stream",
                contentLength: lease.sizeBytes,
                extraHeaders: lease.responseHeaders()
            )
            mode = .streamingDownload(
                transferId: lease.transferId,
                handle: lease.fileHandle,
                bytesRemaining: lease.sizeBytes,
                completed: false
            )
            connection.send(content: headerData, completion: .contentProcessed({ [weak self] err in
                guard let self else { return }
                if err != nil {
                    self.cleanup()
                    return
                }
                self.pumpNextDownloadChunk()
            }))
        }
    }

    private func pumpNextDownloadChunk() {
        guard case .streamingDownload(let transferId, let handle, let bytesRemaining, _) = mode else {
            return
        }
        if bytesRemaining == 0 {
            try? handle.close()
            mode = .streamingDownload(transferId: transferId, handle: handle, bytesRemaining: 0, completed: true)
            server?.fileDownloadSender.finishDownload(transferId: transferId, succeeded: true)
            server?.emitSnapshot()
            mode = .closing
            connection.send(
                content: Data(),
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed({ [weak self] _ in
                    self?.queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.cleanup()
                    }
                })
            )
            return
        }

        let chunkSize = Int(min(UInt64(SyncProtocolConstants.fileDownloadChunkBytes), bytesRemaining))
        let chunkData: Data
        do {
            chunkData = try handle.read(upToCount: chunkSize) ?? Data()
        } catch {
            cleanup()
            return
        }

        if chunkData.isEmpty {
            // Unexpected EOF before declared Content-Length
            cleanup()
            return
        }

        let nextRemaining = bytesRemaining - UInt64(chunkData.count)
        mode = .streamingDownload(
            transferId: transferId,
            handle: handle,
            bytesRemaining: nextRemaining,
            completed: false
        )

        connection.send(content: chunkData, completion: .contentProcessed({ [weak self] err in
            guard let self else { return }
            if err != nil {
                self.cleanup()
                return
            }
            self.pumpNextDownloadChunk()
        }))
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
