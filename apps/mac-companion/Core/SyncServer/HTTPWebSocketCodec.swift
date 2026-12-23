import CryptoKit
import Foundation

public struct HTTPRequestHead: Equatable, Sendable {
    public let method: String
    public let path: String
    public let query: String?
    public let httpVersion: String
    public let headers: [String: String]

    public var contentLength: Int? {
        guard let raw = headers["content-length"] else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }

    public var isChunked: Bool {
        headers["transfer-encoding"]?.lowercased().contains("chunked") ?? false
    }

    public var isWebSocketUpgrade: Bool {
        let upgrade = headers["upgrade"]?.lowercased() == "websocket"
        let connection = headers["connection"]?.lowercased().contains("upgrade") ?? false
        return upgrade && connection
    }

    public static func parse(from buffer: Data) -> Result<(head: HTTPRequestHead, remainder: Data)?, IPCErrorResponse> {
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let endRange = buffer.range(of: delimiter) else {
            if buffer.count > SyncProtocolConstants.maxHTTPHeaderBytes {
                return .failure(IPCErrorResponse(
                    code: .protoBadRequest,
                    message: "HTTP request headers exceed 32 KiB limit."
                ))
            }
            return .success(nil)
        }

        let headerData = buffer.subdata(in: buffer.startIndex..<endRange.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Invalid UTF-8 in HTTP headers."))
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Empty HTTP request line."))
        }

        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count == 3 else {
            return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Malformed HTTP request line."))
        }

        let method = String(requestParts[0]).uppercased()
        let rawTarget = String(requestParts[1])
        let version = String(requestParts[2]).uppercased()
        guard version.hasPrefix("HTTP/1.") else {
            return .failure(IPCErrorResponse(code: .protoUnsupportedVersion, message: "Unsupported HTTP version '\(version)'."))
        }

        let path: String
        let query: String?
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            query = String(rawTarget[rawTarget.index(after: qIdx)...])
        } else {
            path = rawTarget
            query = nil
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Malformed HTTP header line."))
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if let existing = headers[name] {
                headers[name] = "\(existing), \(value)"
            } else {
                headers[name] = value
            }
        }

        let remainder = buffer.subdata(in: endRange.upperBound..<buffer.endIndex)
        let head = HTTPRequestHead(
            method: method,
            path: path,
            query: query,
            httpVersion: version,
            headers: headers
        )
        return .success((head, remainder))
    }
}

public final class ChunkedBodyDecoder {
    private enum State {
        case readingSize
        case readingData(remaining: Int)
        case readingCRLF
        case finished
    }

    private var buffer = Data()
    private var state: State = .readingSize
    public private(set) var isFinished = false

    public init() {}

    public func feed(_ chunk: Data) -> Result<[Data], IPCErrorResponse> {
        guard !isFinished else { return .success([]) }
        buffer.append(chunk)
        var out: [Data] = []

        while true {
            switch state {
            case .readingSize:
                let crlf = Data([0x0D, 0x0A])
                guard let lineEnd = buffer.range(of: crlf) else {
                    return .success(out)
                }
                let lineData = buffer.subdata(in: buffer.startIndex..<lineEnd.lowerBound)
                buffer.removeSubrange(..<lineEnd.upperBound)
                guard let lineStr = String(data: lineData, encoding: .ascii) else {
                    return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Invalid chunk size encoding."))
                }
                let sizeToken = lineStr.split(separator: ";", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                guard let size = Int(sizeToken, radix: 16), size >= 0 else {
                    return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Malformed chunked length '\(sizeToken)'."))
                }
                if size == 0 {
                    state = .finished
                    isFinished = true
                    return .success(out)
                }
                state = .readingData(remaining: size)

            case .readingData(let remaining):
                if buffer.isEmpty {
                    return .success(out)
                }
                let take = min(remaining, buffer.count)
                out.append(buffer.subdata(in: buffer.startIndex..<(buffer.startIndex + take)))
                buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + take))
                if take == remaining {
                    state = .readingCRLF
                } else {
                    state = .readingData(remaining: remaining - take)
                    return .success(out)
                }

            case .readingCRLF:
                guard buffer.count >= 2 else {
                    return .success(out)
                }
                guard buffer[buffer.startIndex] == 0x0D && buffer[buffer.startIndex + 1] == 0x0A else {
                    return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Missing CRLF after chunk payload."))
                }
                buffer.removeFirst(2)
                state = .readingSize

            case .finished:
                isFinished = true
                return .success(out)
            }
        }
    }
}

public enum HTTPResponseBuilder {
    public static func statusText(for code: Int) -> String {
        switch code {
        case 101: return "Switching Protocols"
        case 200: return "OK"
        case 201: return "Created"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 410: return "Gone"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 422: return "Unprocessable Entity"
        case 429: return "Too Many Requests"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 507: return "Insufficient Storage"
        default: return "OK"
        }
    }

    public static func json<T: Encodable>(_ value: T, statusCode: Int, extraHeaders: [String: String] = [:]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = (try? encoder.encode(value)) ?? Data("{\"ok\":false}".utf8)
        return build(statusCode: statusCode, contentType: "application/json; charset=utf-8", body: body, extraHeaders: extraHeaders)
    }

    public static func error(_ err: IPCErrorResponse, statusCode: Int? = nil, extraHeaders: [String: String] = [:]) -> Data {
        let code = statusCode ?? err.error.code.httpStatusCode
        return json(err, statusCode: code, extraHeaders: extraHeaders)
    }

    public static func build(
        statusCode: Int,
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:]
    ) -> Data {
        var header = "HTTP/1.1 \(statusCode) \(statusText(for: statusCode))\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }

    public static func streamHeaders(
        statusCode: Int = 200,
        contentType: String,
        contentLength: UInt64,
        extraHeaders: [String: String] = [:]
    ) -> Data {
        var header = "HTTP/1.1 \(statusCode) \(statusText(for: statusCode))\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(contentLength)\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        return Data(header.utf8)
    }

    public static func websocketUpgrade(acceptKey: String) -> Data {
        let header =
            "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(acceptKey)\r\n\r\n"
        return Data(header.utf8)
    }
}

public enum WebSocketOpcode: UInt8, Sendable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct WebSocketFrame: Equatable, Sendable {
    public let opcode: WebSocketOpcode
    public let payload: Data

    public init(opcode: WebSocketOpcode, payload: Data) {
        self.opcode = opcode
        self.payload = payload
    }
}

public final class WebSocketCodec {
    private static let magicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    private let maxFrameBytes: Int
    private var buffer = Data()
    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedPayload = Data()

    public init(maxFrameBytes: Int = SyncProtocolConstants.maxWebSocketFrameBytes) {
        self.maxFrameBytes = maxFrameBytes
    }

    public static func acceptKey(for clientKey: String) -> String {
        let combined = clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + magicGUID
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    public static func encodeServerFrame(opcode: WebSocketOpcode, payload: Data = Data()) -> Data {
        var frame = Data([0x80 | opcode.rawValue])
        let len = payload.count
        if len < 126 {
            frame.append(UInt8(len))
        } else if len <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(127)
            let len64 = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    public static func encodeClientFrame(opcode: WebSocketOpcode, payload: Data = Data()) -> Data {
        var frame = Data([0x80 | opcode.rawValue])
        let len = payload.count
        if len < 126 {
            frame.append(0x80 | UInt8(len))
        } else if len <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(0x80 | 127)
            let len64 = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        var mask = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &mask)
        frame.append(contentsOf: mask)
        var maskedPayload = Data(count: len)
        for i in 0..<len {
            maskedPayload[i] = payload[payload.startIndex + i] ^ mask[i & 3]
        }
        frame.append(maskedPayload)
        return frame
    }

    public func feed(_ data: Data, requireMasking: Bool = true) -> Result<[WebSocketFrame], IPCErrorResponse> {
        buffer.append(data)
        var frames: [WebSocketFrame] = []

        while buffer.count >= 2 {
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.startIndex + 1]
            let fin = (b0 & 0x80) != 0
            let rsv = (b0 & 0x70)
            guard rsv == 0 else {
                return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Unsupported WebSocket RSV bits."))
            }
            guard let opcode = WebSocketOpcode(rawValue: b0 & 0x0F) else {
                return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Unsupported WebSocket opcode."))
            }
            let masked = (b1 & 0x80) != 0
            if requireMasking && !masked {
                return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Client WebSocket frames must be masked."))
            }

            var headerLen = 2
            var payloadLen = Int(b1 & 0x7F)
            if payloadLen == 126 {
                guard buffer.count >= 4 else { break }
                payloadLen = (Int(buffer[buffer.startIndex + 2]) << 8) | Int(buffer[buffer.startIndex + 3])
                headerLen = 4
            } else if payloadLen == 127 {
                guard buffer.count >= 10 else { break }
                var val: UInt64 = 0
                for i in 0..<8 {
                    val = (val << 8) | UInt64(buffer[buffer.startIndex + 2 + i])
                }
                guard val <= UInt64(maxFrameBytes) else {
                    return .failure(IPCErrorResponse(code: .clipboardPayloadTooLarge, message: "WebSocket frame exceeds limit."))
                }
                payloadLen = Int(val)
                headerLen = 10
            }

            if payloadLen > maxFrameBytes {
                return .failure(IPCErrorResponse(code: .clipboardPayloadTooLarge, message: "WebSocket frame exceeds limit."))
            }

            let maskLen = masked ? 4 : 0
            let totalLen = headerLen + maskLen + payloadLen
            guard buffer.count >= totalLen else { break }

            var payload = Data(count: payloadLen)
            let payloadStart = buffer.startIndex + headerLen + maskLen
            if masked {
                let maskStart = buffer.startIndex + headerLen
                let m0 = buffer[maskStart]
                let m1 = buffer[maskStart + 1]
                let m2 = buffer[maskStart + 2]
                let m3 = buffer[maskStart + 3]
                let mask = [m0, m1, m2, m3]
                for i in 0..<payloadLen {
                    payload[i] = buffer[payloadStart + i] ^ mask[i & 3]
                }
            } else if payloadLen > 0 {
                payload = buffer.subdata(in: payloadStart..<(payloadStart + payloadLen))
            }

            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + totalLen))

            if opcode == .ping || opcode == .pong || opcode == .close {
                frames.append(WebSocketFrame(opcode: opcode, payload: payload))
                continue
            }

            if opcode == .continuation {
                guard let activeOpcode = fragmentedOpcode else {
                    return .failure(IPCErrorResponse(code: .protoBadRequest, message: "Unexpected continuation frame."))
                }
                if fragmentedPayload.count + payload.count > maxFrameBytes {
                    return .failure(IPCErrorResponse(code: .clipboardPayloadTooLarge, message: "Fragmented WebSocket message exceeds limit."))
                }
                fragmentedPayload.append(payload)
                if fin {
                    frames.append(WebSocketFrame(opcode: activeOpcode, payload: fragmentedPayload))
                    fragmentedOpcode = nil
                    fragmentedPayload.removeAll(keepingCapacity: false)
                }
            } else {
                if fin {
                    frames.append(WebSocketFrame(opcode: opcode, payload: payload))
                } else {
                    if payload.count > maxFrameBytes {
                        return .failure(IPCErrorResponse(code: .clipboardPayloadTooLarge, message: "Fragmented WebSocket message exceeds limit."))
                    }
                    fragmentedOpcode = opcode
                    fragmentedPayload = payload
                }
            }
        }

        return .success(frames)
    }
}
