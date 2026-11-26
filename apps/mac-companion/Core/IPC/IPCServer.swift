import Foundation
import Darwin

public enum IPCServerError: Error, LocalizedError, Sendable {
    case socketPathTooLong(Int)
    case directoryCreationFailed(String)
    case socketCreationFailed(Int32)
    case bindFailed(Int32, String)
    case chmodFailed(Int32, String)
    case listenFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let count):
            return "Unix socket path length (\(count)) exceeds sun_path limit."
        case .directoryCreationFailed(let reason):
            return "Failed to create IPC socket parent directory: \(reason)"
        case .socketCreationFailed(let err):
            return "socket(AF_UNIX) failed with errno \(err) (\(String(cString: strerror(err))))."
        case .bindFailed(let err, let path):
            return "bind(\(path)) failed with errno \(err) (\(String(cString: strerror(err))))."
        case .chmodFailed(let err, let path):
            return "chmod(\(path), 0600) failed with errno \(err)."
        case .listenFailed(let err):
            return "listen() failed with errno \(err)."
        }
    }
}

public final class IPCServer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (IPCRequest) -> IPCResponse

    public let socketPath: String
    private let handler: RequestHandler
    private let logger: StructuredLogger
    private let acceptQueue = DispatchQueue(label: "com.sundeck.ipc.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.sundeck.ipc.client", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var isRunning = false

    public static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let overridePath = environment["SUNDECK_SOCKET_PATH"], !overridePath.isEmpty {
            return (overridePath as NSString).expandingTildeInPath
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("SunDeck", isDirectory: true)
            .appendingPathComponent("sundeck.sock", isDirectory: false)
            .path
    }

    public init(
        socketPath: String = IPCServer.defaultSocketPath(),
        logger: StructuredLogger? = nil,
        handler: @escaping RequestHandler
    ) {
        self.socketPath = socketPath
        self.logger = logger ?? StructuredLogger(
            logFileURL: StructuredLogger.defaultLogFileURL(fileName: "companion.log"),
            component: "mac-companion"
        )
        self.handler = handler
    }

    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }

        if isRunning {
            return
        }

        let socketURL = URL(fileURLWithPath: socketPath)
        let parentURL = socketURL.deletingLastPathComponent()

        do {
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: parentURL.path, isDirectory: &isDir) {
                try FileManager.default.createDirectory(
                    at: parentURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            let resolvedParent = parentURL.resolvingSymlinksInPath().path
            if resolvedParent != "/tmp" && resolvedParent != "/private/tmp" {
                let attrs = try FileManager.default.attributesOfItem(atPath: resolvedParent)
                if let ownerUID = attrs[.ownerAccountID] as? NSNumber,
                   ownerUID.uint32Value == Darwin.getuid() {
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o700],
                        ofItemAtPath: resolvedParent
                    )
                }
            }
        } catch {
            throw IPCServerError.directoryCreationFailed(error.localizedDescription)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathUTF8 = Array(socketPath.utf8)
        guard pathUTF8.count < maxPathLen else {
            throw IPCServerError.socketPathTooLong(pathUTF8.count)
        }

        // Remove stale socket file if present.
        Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCServerError.socketCreationFailed(errno)
        }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathUTF8.enumerated() {
                rawBuffer[index] = byte
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.bind(fd, sockaddrPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw IPCServerError.bindFailed(err, socketPath)
        }

        guard Darwin.chmod(socketPath, 0o600) == 0 else {
            let err = errno
            Darwin.close(fd)
            Darwin.unlink(socketPath)
            throw IPCServerError.chmodFailed(err, socketPath)
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            Darwin.unlink(socketPath)
            throw IPCServerError.listenFailed(err)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler { [fd, socketPath] in
            Darwin.close(fd)
            Darwin.unlink(socketPath)
        }

        self.listenFD = fd
        self.acceptSource = source
        self.isRunning = true
        source.resume()

        logger.info("ipc.server_started", "IPC Unix domain socket server listening.", fields: [
            "socket_path": .string(socketPath)
        ])
    }

    public func stop() {
        stateLock.lock()
        let source = acceptSource
        let wasRunning = isRunning
        acceptSource = nil
        listenFD = -1
        isRunning = false
        stateLock.unlock()

        if let source {
            source.cancel()
        }
        if wasRunning {
            Darwin.unlink(socketPath)
            logger.info("ipc.server_stopped", "IPC Unix domain socket server stopped.")
        }
    }

    private func acceptPendingConnections() {
        stateLock.lock()
        let fd = listenFD
        stateLock.unlock()

        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientAddrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                    Darwin.accept(fd, sockaddrPtr, &clientAddrLen)
                }
            }

            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                break
            }

            clientQueue.async { [weak self] in
                self?.handleClientConnection(clientFD: clientFD)
            }
        }
    }

    private func handleClientConnection(clientFD: Int32) {
        defer {
            Darwin.close(clientFD)
        }

        // Ensure blocking reads/writes on accepted fd with 3000ms timeouts.
        let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let response: IPCResponse
        do {
            let lineData = try readNDJSONLine(fd: clientFD)
            let request = try IPCProtocolCodec.decodeRequest(from: lineData)
            response = handler(request)
        } catch let validationError as IPCProtocolValidationError {
            logger.warn("ipc.invalid_request", validationError.message)
            response = .error(
                IPCErrorResponse(
                    code: validationError.code,
                    message: validationError.message,
                    retryable: validationError.retryable
                )
            )
        } catch {
            logger.error("ipc.internal_error", "Unexpected error handling IPC frame: \(error.localizedDescription)")
            response = .error(
                IPCErrorResponse(
                    code: .protoInternalError,
                    message: "Internal error processing IPC request.",
                    retryable: true
                )
            )
        }

        do {
            var payload = try IPCProtocolCodec.encodeResponse(response)
            payload.append(0x0A)  // '\n'
            try writeAll(fd: clientFD, data: payload)
        } catch {
            logger.warn("ipc.write_failed", "Failed writing IPC response: \(error.localizedDescription)")
        }
    }

    private func readNDJSONLine(fd: Int32) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw IPCProtocolValidationError(
                        code: .ipcTimeout,
                        message: "Timed out waiting for IPC request line.",
                        retryable: true
                    )
                }
                throw IPCProtocolValidationError(message: "Failed reading IPC request (errno \(errno)).")
            }
            if n == 0 {
                break
            }

            if let newlineIdx = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                if buffer.count > IPCProtocolCodec.maxFrameBytes {
                    throw IPCProtocolValidationError(
                        message: "IPC frame exceeds maximum size of \(IPCProtocolCodec.maxFrameBytes) bytes."
                    )
                }
                break
            }

            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > IPCProtocolCodec.maxFrameBytes {
                throw IPCProtocolValidationError(
                    message: "IPC frame exceeds maximum size of \(IPCProtocolCodec.maxFrameBytes) bytes."
                )
            }
        }

        // Trim optional trailing '\r'
        if buffer.last == 0x0D {
            buffer.removeLast()
        }
        guard !buffer.isEmpty else {
            throw IPCProtocolValidationError(message: "Empty IPC request frame.")
        }
        return buffer
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw IPCProtocolValidationError(
                        code: .protoInternalError,
                        message: "Socket write failed with errno \(errno).",
                        retryable: true
                    )
                }
                offset += written
            }
        }
    }

    deinit {
        stop()
    }
}
