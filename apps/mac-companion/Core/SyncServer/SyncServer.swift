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

public final class SyncServer: @unchecked Sendable {
    public private(set) var config: SyncServerConfig
    public let identityBundle: TLSIdentityBundle
    public let pairingManager: PairingManager
    public let blobStore: BlobStore
    public let fileReceiver: FileUploadReceiver
    public let clipboardMonitor: ClipboardMonitor

    private let configURL: URL
    private let logger: StructuredLogger?
    private let displayStatusProvider: SyncDisplayStatusProvider
    private let licenseInfoProvider: (@Sendable () -> SyncLicenseInfo)?
    private let legacyLicenseKeyProvider: (@Sendable () -> String?)?
    private let queue = DispatchQueue(label: "com.sundeck.sync.server", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var actualPort: UInt16
    private var isListening = false
    private var portConflictError: String?
    private var connections: [UUID: SyncConnectionSession] = [:]
    private var recentFiles: [ReceivedFileRecord] = []
    private var pingTimer: DispatchSourceTimer?

    public var onSnapshotChange: ((SyncServerSnapshot) -> Void)?

    public init(
        config: SyncServerConfig? = nil,
        configURL: URL = SyncServerConfig.defaultConfigFileURL(),
        tlsDirectoryURL: URL = TLSIdentityManager.defaultStorageDirectoryURL(),
        pairingStorageURL: URL = PairingManager.defaultStorageURL(),
        clipboardMonitor: ClipboardMonitor? = nil,
        blobStore: BlobStore = BlobStore(),
        displayStatusProvider: SyncDisplayStatusProvider = SyncDisplayStatusProvider(),
        logger: StructuredLogger? = nil,
        licenseKeyProvider: (@Sendable () -> String?)? = nil,
        licenseInfoProvider: (@Sendable () -> SyncLicenseInfo)? = nil
    ) throws {
        self.configURL = configURL
        let resolvedConfig = config ?? SyncServerConfigStore.loadOrCreate(at: configURL)
        self.config = resolvedConfig
        self.actualPort = resolvedConfig.listenPort
        self.logger = logger
        self.displayStatusProvider = displayStatusProvider
        self.legacyLicenseKeyProvider = licenseKeyProvider
        self.licenseInfoProvider = licenseInfoProvider
        self.blobStore = blobStore

        let tlsManager = TLSIdentityManager(storageDirectory: tlsDirectoryURL)
        self.identityBundle = try tlsManager.loadOrCreateIdentity()

        self.pairingManager = PairingManager(
            storageURL: pairingStorageURL,
            serverId: resolvedConfig.serverId,
            certSHA256: identityBundle.certSHA256,
            logger: logger,
            licenseKeyProvider: licenseKeyProvider,
            licenseInfoProvider: licenseInfoProvider
        )
        self.fileReceiver = FileUploadReceiver(
            inboxDirectory: URL(fileURLWithPath: resolvedConfig.inboxPath, isDirectory: true)
        )
        self.clipboardMonitor = clipboardMonitor ?? ClipboardMonitor(logger: logger)
        self.clipboardMonitor.setEnabled(resolvedConfig.clipboardSyncEnabled)

        self.pairingManager.onClientRevoked = { [weak self] clientId in
            self?.disconnectClient(clientId: clientId, reason: "Token revoked")
            self?.emitSnapshot()
        }
        self.clipboardMonitor.onLocalClipboardChanged = { [weak self] payload in
            self?.handleLocalClipboardChange(payload)
        }
    }

    deinit {
        stop()
    }

    public func start() throws {
        try startListener(port: config.listenPort)
        clipboardMonitor.start(pollInterval: 0.3)
        startHeartbeatTimer()
    }

    public func stop() {
        clipboardMonitor.stop()

        lock.lock()
        let activeListener = listener
        listener = nil
        let activeTimer = pingTimer
        pingTimer = nil
        let activeSessions = Array(connections.values)
        connections.removeAll()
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
        lock.lock()
        config.clipboardSyncEnabled = enabled
        try? SyncServerConfigStore.save(config, to: configURL)
        lock.unlock()

        clipboardMonitor.setEnabled(enabled)
        emitSnapshot()
    }

    @discardableResult
    public func refreshPairingPin() -> (pin: String, expiresAt: Date) {
        let pair = pairingManager.generatePin()
        emitSnapshot()
        return pair
    }

    public func revokePairedClient(clientId: String) {
        _ = pairingManager.revoke(clientId: clientId)
        emitSnapshot()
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
        let wsCount = connections.values.filter { $0.isWebSocketActive }.count
        let files = recentFiles
        let inbox = config.inboxPath
        lock.unlock()

        return SyncServerSnapshot(
            isListening: listening,
            listenPort: port,
            portConflictError: conflict,
            certSHA256: identityBundle.certSHA256,
            clipboardSyncEnabled: clipEnabled,
            connectedClientCount: wsCount,
            pairedClients: paired,
            activePin: pinState.pin,
            pinExpiresAt: pinState.expiresAt,
            pairingLockedUntil: pinState.lockedUntil,
            candidateAddresses: candidates,
            recentFiles: files,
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

    fileprivate func removeSession(id: UUID) {
        lock.lock()
        let existed = connections.removeValue(forKey: id)
        lock.unlock()
        if existed?.isWebSocketActive == true {
            emitSnapshot()
        }
    }

    fileprivate func markWebSocketActivated() {
        emitSnapshot()
    }

    private func disconnectClient(clientId: String, reason: String) {
        lock.lock()
        let matching = connections.values.filter { $0.authenticatedClientId == clientId }
        lock.unlock()
        for session in matching {
            session.close(sendWSClose: true, reason: reason)
        }
    }

    // MARK: - Clipboard Broadcast

    private func handleLocalClipboardChange(_ payload: ClipboardLocalPayload) {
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
            guard currentLicenseInfo().capabilities.clipboardImage else {
                logger?.info("sync.image_clipboard_gated", "Skipped local image clipboard broadcast under strict Free license gate.")
                return
            }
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

        broadcast(message, excludingClientId: nil)
    }

    fileprivate func handleIncomingClientMessage(
        _ message: ClipboardWSMessage,
        from session: SyncConnectionSession
    ) {
        switch message {
        case .textSync(let textMsg):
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
            if status == .applied {
                // Layer 3: Relay to other connected clients excluding origin_device_id.
                broadcast(.textSync(textMsg), excludingClientId: textMsg.originDeviceId ?? session.authenticatedClientId)
            }

        case .imageSync(let imgMsg):
            guard currentLicenseInfo().capabilities.clipboardImage else {
                session.sendWebSocketMessage(.ack(ClipboardAck(
                    id: imgMsg.id,
                    status: .rejected,
                    error: IPCErrorDetail(
                        code: .ipcPermissionDenied,
                        message: "Image clipboard sync requires an active SunDeck Pro license when strict licensing is enforced.",
                        retryable: false
                    )
                )))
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
                if status == .applied {
                    broadcast(.imageSync(imgMsg), excludingClientId: imgMsg.originDeviceId ?? session.authenticatedClientId)
                }

            case .failure(let err):
                session.sendWebSocketMessage(.ack(ClipboardAck(
                    id: imgMsg.id,
                    status: .rejected,
                    error: err.error
                )))
            }

        case .ping(let ping):
            session.sendWebSocketMessage(.pong(WsPongFrame(timestamp: ping.timestamp)))

        case .pong, .ack, .error:
            break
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
        if let licenseInfoProvider {
            return licenseInfoProvider()
        }
        return SyncLicenseInfo(
            tier: "free",
            licenseKey: legacyLicenseKeyProvider?(),
            capabilities: SyncCapabilities(),
            maxControllers: nil
        )
    }

    fileprivate func buildStatusResponse() -> ServerStatusResponse {
        let info = currentLicenseInfo()
        return ServerStatusResponse(
            serverId: config.serverId,
            serverName: Host.current().localizedName ?? "SunDeck-Mac",
            licenseTier: info.tier,
            licenseKey: info.licenseKey,
            virtualDisplayActive: displayStatusProvider.virtualDisplayActive(),
            activeDisplayId: displayStatusProvider.activeDisplayId(),
            capabilities: info.capabilities
        )
    }

    private func postFileReceivedNotification(_ record: ReceivedFileRecord) {
        // Avoid calling UNUserNotificationCenter inside headless `swift test` bundles without Bundle ID.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "SunDeck 已接收文件"
        content.body = record.savedName
        let request = UNNotificationRequest(
            identifier: "sundeck-file-\(record.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func emitSnapshot() {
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
        case webSocket
        case closing
        case closed
    }

    let id = UUID()
    private let connection: NWConnection
    private weak var server: SyncServer?
    private let queue: DispatchQueue
    private let logger: StructuredLogger?

    private var mode: Mode = .readingHead
    private var headBuffer = Data()
    private let wsCodec = WebSocketCodec()

    private(set) var isWebSocketActive = false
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

    func sendPing() {
        guard isWebSocketActive else { return }
        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .ping))
    }

    func close(sendWSClose: Bool, reason: String) {
        if sendWSClose && isWebSocketActive {
            var payload = Data([0x03, 0xF0]) // 1008 Policy Violation
            payload.append(contentsOf: reason.utf8.prefix(120))
            let closeFrame = WebSocketCodec.encodeServerFrame(opcode: .close, payload: payload)
            connection.send(content: closeFrame, completion: .contentProcessed({ [weak self] _ in
                self?.cleanup()
            }))
            return
        }
        cleanup()
    }

    private func cleanup() {
        if case .streamingUpload(_, _, _, let uploadSession) = mode {
            uploadSession.cancel()
        }
        if case .closed = mode {
            return
        }
        mode = .closed
        isWebSocketActive = false
        connection.cancel()
        server?.removeSession(id: id)
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let content, !content.isEmpty {
                self.handleIncomingBytes(content)
            }
            if isComplete || error != nil {
                self.cleanup()
                return
            }
            if case .closed = self.mode {
                return
            }
            if case .closing = self.mode {
                return
            }
            self.receiveNext()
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

        if head.method == "GET" && head.path == "/api/v1/ws" {
            handleWebSocketUpgrade(head: head, trailingBytes: initialBody)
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
                    code: .ipcPermissionDenied,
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

        case ("GET", "/api/v1/status"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized:
                sendHTTPAndClose(HTTPResponseBuilder.json(server.buildStatusResponse(), statusCode: 200))
            }

        case ("POST", "/api/v1/blobs"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized:
                if !server.currentLicenseInfo().capabilities.clipboardImage {
                    sendHTTPAndClose(HTTPResponseBuilder.error(IPCErrorResponse(
                        code: .ipcPermissionDenied,
                        message: "Image clipboard sync requires an active SunDeck Pro license when strict licensing is enforced."
                    )))
                    return
                }
                let mime = head.headers["content-type"] ?? ""
                let expectedSHA = head.headers["x-content-sha256"]
                switch server.blobStore.store(data: body, mime: mime, expectedSHA256: expectedSHA) {
                case .success(let resp):
                    sendHTTPAndClose(HTTPResponseBuilder.json(resp, statusCode: 201))
                case .failure(let err):
                    sendHTTPAndClose(HTTPResponseBuilder.error(err))
                }
            }

        case ("GET", let path) where path.hasPrefix("/api/v1/blobs/"):
            switch server.pairingManager.authenticate(authorizationHeader: head.headers["authorization"]) {
            case .error(let err):
                sendHTTPAndClose(HTTPResponseBuilder.error(err))
            case .authorized:
                let sha = String(path.dropFirst("/api/v1/blobs/".count))
                switch server.blobStore.fetch(sha256: sha) {
                case .success(let blob):
                    sendHTTPAndClose(HTTPResponseBuilder.build(
                        statusCode: 200,
                        contentType: blob.mime,
                        body: blob.data
                    ))
                case .failure(let err):
                    sendHTTPAndClose(HTTPResponseBuilder.error(err))
                }
            }

        default:
            sendHTTPAndClose(HTTPResponseBuilder.error(
                IPCErrorResponse(code: .protoBadRequest, message: "Unsupported endpoint \(head.method) \(head.path)."),
                statusCode: 404
            ))
        }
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
            authenticatedClientId = head.headers["x-client-id"] ?? client.id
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
        server.markWebSocketActivated()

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
