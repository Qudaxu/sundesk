import Foundation
import Darwin

public enum IPCClientError: Error, LocalizedError, Equatable, Sendable {
    case socketPathTooLong(Int)
    case payloadTooLarge(Int)
    case connectionFailed(String)
    case timeout(Int)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let count):
            return "Unix socket path length (\(count)) exceeds sun_path limit."
        case .payloadTooLarge(let count):
            return "IPC request payload (\(count) bytes) exceeds 65536 byte limit."
        case .connectionFailed(let msg):
            return msg
        case .timeout(let ms):
            return "IPC request timed out after \(ms)ms."
        case .invalidResponse(let msg):
            return msg
        }
    }

    public var strictExitCode: Int32 {
        switch self {
        case .socketPathTooLong, .connectionFailed, .timeout:
            return 3
        case .payloadTooLarge, .invalidResponse:
            return 1
        }
    }
}

public struct IPCClientResult: Equatable, Sendable {
    public let ok: Bool
    public let rawJSONLine: String

    public init(ok: Bool, rawJSONLine: String) {
        self.ok = ok
        self.rawJSONLine = rawJSONLine
    }
}

public enum IPCClient {
    public static let maxFrameBytes = 65_536

    public static func send(
        command: CLICommand,
        socketPath: String,
        timeoutMs: Int = 3000
    ) throws -> IPCClientResult {
        let requestData = try encodeCommand(command)
        return try sendRawLine(requestData, socketPath: socketPath, timeoutMs: timeoutMs)
    }

    public static func encodeCommand(_ command: CLICommand) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch command {
        case .sessionStart(let payload):
            return try encoder.encode(payload)
        case .sessionStop(let payload):
            return try encoder.encode(payload)
        case .status(let payload):
            return try encoder.encode(payload)
        case .help, .version:
            throw IPCClientError.invalidResponse("Non-IPC command cannot be encoded.")
        }
    }

    public static func sendRawLine(
        _ jsonData: Data,
        socketPath: String,
        timeoutMs: Int = 3000
    ) throws -> IPCClientResult {
        var outgoing = jsonData
        if outgoing.last != 0x0A {
            outgoing.append(0x0A)
        }
        guard outgoing.count <= maxFrameBytes else {
            throw IPCClientError.payloadTooLarge(outgoing.count)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathUTF8 = Array(socketPath.utf8)
        guard pathUTF8.count < maxPathLen else {
            throw IPCClientError.socketPathTooLong(pathUTF8.count)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCClientError.connectionFailed("socket() failed with errno \(errno).")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathUTF8.enumerated() {
                rawBuffer[index] = byte
            }
        }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(1, timeoutMs)) * 1_000_000

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.connect(fd, sockaddrPtr, addrLen)
            }
        }

        if connectResult < 0 {
            let err = errno
            if err == EINPROGRESS {
                try waitForSocket(fd: fd, events: Int16(POLLOUT), deadlineNs: deadline, timeoutMs: timeoutMs)
                var soError: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                if Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) != 0 || soError != 0 {
                    throw IPCClientError.connectionFailed(
                        "Failed to connect to \(socketPath): \(String(cString: strerror(soError)))."
                    )
                }
            } else {
                throw IPCClientError.connectionFailed(
                    "Failed to connect to \(socketPath): \(String(cString: strerror(err)))."
                )
            }
        }

        try writeAll(fd: fd, data: outgoing, deadlineNs: deadline, timeoutMs: timeoutMs)
        let responseData = try readLine(fd: fd, deadlineNs: deadline, timeoutMs: timeoutMs)

        guard let line = String(data: responseData, encoding: .utf8),
              let jsonObj = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let ok = jsonObj["ok"] as? Bool else {
            throw IPCClientError.invalidResponse("Companion returned malformed JSON response.")
        }

        return IPCClientResult(ok: ok, rawJSONLine: line)
    }

    private static func remainingMs(until deadlineNs: UInt64, timeoutMs: Int) throws -> Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadlineNs {
            throw IPCClientError.timeout(timeoutMs)
        }
        let diffMs = (deadlineNs - now) / 1_000_000
        return Int32(max(1, min(Int64(Int32.max), Int64(diffMs))))
    }

    private static func waitForSocket(fd: Int32, events: Int16, deadlineNs: UInt64, timeoutMs: Int) throws {
        while true {
            let rem = try remainingMs(until: deadlineNs, timeoutMs: timeoutMs)
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let rc = Darwin.poll(&pfd, 1, rem)
            if rc < 0 {
                if errno == EINTR { continue }
                throw IPCClientError.connectionFailed("poll() failed with errno \(errno).")
            }
            if rc == 0 {
                throw IPCClientError.timeout(timeoutMs)
            }
            if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                throw IPCClientError.connectionFailed("Socket error during IPC communication.")
            }
            return
        }
    }

    private static func writeAll(fd: Int32, data: Data, deadlineNs: UInt64, timeoutMs: Int) throws {
        try data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                try waitForSocket(fd: fd, events: Int16(POLLOUT), deadlineNs: deadlineNs, timeoutMs: timeoutMs)
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                        continue
                    }
                    throw IPCClientError.connectionFailed("Socket write failed with errno \(errno).")
                }
                offset += written
            }
        }
    }

    private static func readLine(fd: Int32, deadlineNs: UInt64, timeoutMs: Int) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            try waitForSocket(fd: fd, events: Int16(POLLIN), deadlineNs: deadlineNs, timeoutMs: timeoutMs)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                }
                throw IPCClientError.connectionFailed("Socket read failed with errno \(errno).")
            }
            if n == 0 {
                break
            }

            if let newlineIdx = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                break
            }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > maxFrameBytes {
                throw IPCClientError.invalidResponse("IPC response exceeded 65536 bytes.")
            }
        }

        if buffer.last == 0x0D {
            buffer.removeLast()
        }
        guard !buffer.isEmpty else {
            throw IPCClientError.invalidResponse("Empty IPC response from companion.")
        }
        return buffer
    }
}

public final class CLILogger {
    private static let sensitiveKeys = ["token", "authorization", "pin", "license", "password", "secret", "clipboard"]

    public static func defaultLogFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let dir: URL
        if let overrideDir = environment["SUNDECK_LOG_DIR"], !overrideDir.isEmpty {
            dir = URL(fileURLWithPath: (overrideDir as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("SunDeck", isDirectory: true)
        }
        return dir.appendingPathComponent("cli.log", isDirectory: false)
    }

    public static func log(
        level: String,
        event: String,
        message: String,
        fields: [String: String] = [:],
        logFileURL: URL = defaultLogFileURL()
    ) {
        var sanitizedFields: [String: String] = [:]
        for (k, v) in fields {
            let lower = k.lowercased()
            if sensitiveKeys.contains(where: { lower.contains($0) }) {
                sanitizedFields[k] = "[REDACTED]"
            } else {
                sanitizedFields[k] = redact(v)
            }
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let entry: [String: Any] = [
            "timestamp": formatter.string(from: Date()),
            "level": level,
            "component": "sundeck-cli",
            "event": event,
            "message": redact(message),
            "fields": sanitizedFields
        ]

        guard var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
            return
        }
        data.append(0x0A)

        do {
            try FileManager.default.createDirectory(
                at: logFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: logFileURL.path) {
                FileManager.default.createFile(
                    atPath: logFileURL.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            }
            let handle = try FileHandle(forWritingTo: logFileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // CLI logging must never abort execution.
        }
    }

    public static func redact(_ text: String) -> String {
        var result = text
        if let bearerRegex = try? NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9\-._~+/=]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = bearerRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "Bearer [REDACTED]")
        }
        if let licenseRegex = try? NSRegularExpression(pattern: #"SUNDECK1\.[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = licenseRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "SUNDECK1.[REDACTED]")
        }
        return result
    }
}
