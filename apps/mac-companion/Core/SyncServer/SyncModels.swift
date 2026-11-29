import Foundation

public enum SyncProtocolConstants {
    public static let defaultPort: UInt16 = 48_100
    public static let fallbackPort: UInt16 = 48_101
    public static let protocolVersion = "v1"
    public static let pinTTLSeconds: TimeInterval = 300
    public static let maxPinAttempts = 5
    public static let rateLimitLockoutSeconds: TimeInterval = 60
    public static let maxTextClipboardBytes = 1_048_576
    public static let maxImageBlobBytes = 10_485_760
    public static let blobTTLSeconds: TimeInterval = 300
    public static let maxBlobStoreTotalBytes = 67_108_864
    public static let maxUploadFileBytes: UInt64 = 4_294_967_296
    public static let wsPingIntervalSeconds: TimeInterval = 25
    public static let wsPongTimeoutSeconds: TimeInterval = 60
    public static let maxWebSocketFrameBytes = 2_097_152
    public static let maxHTTPHeaderBytes = 32_768
}

public enum SyncValidation {
    public static func isValidLowercaseSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            let isDigit = (v >= 48 && v <= 57)
            let isLowerHex = (v >= 97 && v <= 102)
            if !isDigit && !isLowerHex {
                return false
            }
        }
        return true
    }

    public static func isValidSixDigitPin(_ value: String) -> Bool {
        guard value.count == 6 else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    public static func isValidUUID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }
}

public enum ClientOS: String, Codable, Sendable, CaseIterable {
    case windows
    case macos
    case ios
    case harmonyos
    case web
}

public struct PairRequest: Codable, Equatable, Sendable {
    public let pin: String
    public let clientId: String
    public let clientName: String
    public let clientOS: ClientOS
    public let clientVersion: String

    enum CodingKeys: String, CodingKey {
        case pin
        case clientId = "client_id"
        case clientName = "client_name"
        case clientOS = "client_os"
        case clientVersion = "client_version"
    }

    public init(
        pin: String,
        clientId: String,
        clientName: String,
        clientOS: ClientOS,
        clientVersion: String
    ) {
        self.pin = pin
        self.clientId = clientId
        self.clientName = clientName
        self.clientOS = clientOS
        self.clientVersion = clientVersion
    }

    public static func decodeStrict(from data: Data) throws -> PairRequest {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Malformed JSON payload: \(error.localizedDescription)"
            )
        }
        guard let dict = obj as? [String: Any] else {
            throw SyncProtocolError(code: .protoBadRequest, message: "PairRequest must be a JSON object.")
        }
        let allowed: Set<String> = ["pin", "client_id", "client_name", "client_os", "client_version"]
        let extras = Set(dict.keys).subtracting(allowed)
        if !extras.isEmpty {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Unexpected field(s): \(extras.sorted().joined(separator: ", "))."
            )
        }
        guard let pin = dict["pin"] as? String, SyncValidation.isValidSixDigitPin(pin) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'pin' must be a 6-digit string.")
        }
        guard let clientId = dict["client_id"] as? String, SyncValidation.isValidUUID(clientId) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_id' must be a valid UUID.")
        }
        guard let clientName = dict["client_name"] as? String,
              (1...128).contains(clientName.count) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_name' must be 1..128 characters.")
        }
        guard let osRaw = dict["client_os"] as? String,
              let clientOS = ClientOS(rawValue: osRaw) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_os' is invalid.")
        }
        guard let clientVersion = dict["client_version"] as? String,
              (1...64).contains(clientVersion.count) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_version' must be 1..64 characters.")
        }
        return PairRequest(
            pin: pin,
            clientId: clientId,
            clientName: clientName,
            clientOS: clientOS,
            clientVersion: clientVersion
        )
    }
}

public struct SyncCapabilities: Codable, Equatable, Sendable {
    public let clipboardText: Bool
    public let clipboardImage: Bool
    public let fileUpload: Bool
    public let maxClipboardImageBytes: Int
    public let maxUploadFileBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case clipboardText = "clipboard_text"
        case clipboardImage = "clipboard_image"
        case fileUpload = "file_upload"
        case maxClipboardImageBytes = "max_clipboard_image_bytes"
        case maxUploadFileBytes = "max_upload_file_bytes"
    }

    public init(
        clipboardText: Bool = true,
        clipboardImage: Bool = true,
        fileUpload: Bool = true,
        maxClipboardImageBytes: Int = SyncProtocolConstants.maxImageBlobBytes,
        maxUploadFileBytes: UInt64 = SyncProtocolConstants.maxUploadFileBytes
    ) {
        self.clipboardText = clipboardText
        self.clipboardImage = clipboardImage
        self.fileUpload = fileUpload
        self.maxClipboardImageBytes = maxClipboardImageBytes
        self.maxUploadFileBytes = maxUploadFileBytes
    }
}

public struct PairResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let token: String
    public let serverId: String
    public let serverName: String
    public let certSHA256: String
    public let protocolVersion: String
    public let licenseKey: String?
    public let capabilities: SyncCapabilities

    enum CodingKeys: String, CodingKey {
        case ok
        case token
        case serverId = "server_id"
        case serverName = "server_name"
        case certSHA256 = "cert_sha256"
        case protocolVersion = "protocol_version"
        case licenseKey = "license_key"
        case capabilities
    }

    public init(
        token: String,
        serverId: String,
        serverName: String,
        certSHA256: String,
        protocolVersion: String = SyncProtocolConstants.protocolVersion,
        licenseKey: String? = nil,
        capabilities: SyncCapabilities = SyncCapabilities()
    ) {
        self.ok = true
        self.token = token
        self.serverId = serverId
        self.serverName = serverName
        self.certSHA256 = certSHA256
        self.protocolVersion = protocolVersion
        self.licenseKey = licenseKey
        self.capabilities = capabilities
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(token, forKey: .token)
        try container.encode(serverId, forKey: .serverId)
        try container.encode(serverName, forKey: .serverName)
        try container.encode(certSHA256, forKey: .certSHA256)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        if let licenseKey {
            try container.encode(licenseKey, forKey: .licenseKey)
        } else {
            try container.encodeNil(forKey: .licenseKey)
        }
        try container.encode(capabilities, forKey: .capabilities)
    }
}

public struct ServerStatusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let serverId: String
    public let serverName: String
    public let serverVersion: String
    public let protocolVersion: String
    public let licenseTier: String
    public let licenseKey: String?
    public let virtualDisplayActive: Bool
    public let activeDisplayId: Int?
    public let capabilities: SyncCapabilities

    enum CodingKeys: String, CodingKey {
        case ok
        case serverId = "server_id"
        case serverName = "server_name"
        case serverVersion = "server_version"
        case protocolVersion = "protocol_version"
        case licenseTier = "license_tier"
        case licenseKey = "license_key"
        case virtualDisplayActive = "virtual_display_active"
        case activeDisplayId = "active_display_id"
        case capabilities
    }

    public init(
        serverId: String,
        serverName: String,
        serverVersion: String = SunDeckVersion.current,
        protocolVersion: String = SyncProtocolConstants.protocolVersion,
        licenseTier: String = "free",
        licenseKey: String? = nil,
        virtualDisplayActive: Bool,
        activeDisplayId: Int?,
        capabilities: SyncCapabilities = SyncCapabilities()
    ) {
        self.ok = true
        self.serverId = serverId
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.licenseTier = licenseTier
        self.licenseKey = licenseKey
        self.virtualDisplayActive = virtualDisplayActive
        self.activeDisplayId = activeDisplayId
        self.capabilities = capabilities
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(serverId, forKey: .serverId)
        try container.encode(serverName, forKey: .serverName)
        try container.encode(serverVersion, forKey: .serverVersion)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(licenseTier, forKey: .licenseTier)
        if let licenseKey {
            try container.encode(licenseKey, forKey: .licenseKey)
        } else {
            try container.encodeNil(forKey: .licenseKey)
        }
        try container.encode(virtualDisplayActive, forKey: .virtualDisplayActive)
        if let activeDisplayId {
            try container.encode(activeDisplayId, forKey: .activeDisplayId)
        } else {
            try container.encodeNil(forKey: .activeDisplayId)
        }
        try container.encode(capabilities, forKey: .capabilities)
    }
}

public struct SimpleOKResponse: Codable, Equatable, Sendable {
    public let ok: Bool

    public init() {
        self.ok = true
    }
}

public struct ClipboardTextSync: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let mime: String
    public let sha256: String
    public let payloadUTF8: String
    public let timestamp: Int64
    public let originDeviceId: String?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case mime
        case sha256
        case payloadUTF8 = "payload_utf8"
        case timestamp
        case originDeviceId = "origin_device_id"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        sha256: String,
        payloadUTF8: String,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        originDeviceId: String? = nil
    ) {
        self.type = "clipboard_sync"
        self.id = id
        self.mime = "text/plain"
        self.sha256 = sha256
        self.payloadUTF8 = payloadUTF8
        self.timestamp = timestamp
        self.originDeviceId = originDeviceId
    }
}

public struct ClipboardImageRefSync: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let mime: String
    public let sha256: String
    public let fileURL: String
    public let sizeBytes: Int
    public let timestamp: Int64
    public let originDeviceId: String?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case mime
        case sha256
        case fileURL = "file_url"
        case sizeBytes = "size_bytes"
        case timestamp
        case originDeviceId = "origin_device_id"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        mime: String,
        sha256: String,
        fileURL: String,
        sizeBytes: Int,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        originDeviceId: String? = nil
    ) {
        self.type = "clipboard_sync"
        self.id = id
        self.mime = mime
        self.sha256 = sha256
        self.fileURL = fileURL
        self.sizeBytes = sizeBytes
        self.timestamp = timestamp
        self.originDeviceId = originDeviceId
    }
}

public enum ClipboardAckStatus: String, Codable, Sendable {
    case applied
    case ignoredDuplicate = "ignored_duplicate"
    case rejected
}

public struct ClipboardAck: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let status: ClipboardAckStatus
    public let error: IPCErrorDetail?

    public init(id: String, status: ClipboardAckStatus, error: IPCErrorDetail? = nil) {
        self.type = "clipboard_ack"
        self.id = id
        self.status = status
        self.error = error
    }
}

public struct WsPingFrame: Codable, Equatable, Sendable {
    public let type: String
    public let timestamp: Int64

    public init(timestamp: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.type = "ping"
        self.timestamp = timestamp
    }
}

public struct WsPongFrame: Codable, Equatable, Sendable {
    public let type: String
    public let timestamp: Int64

    public init(timestamp: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.type = "pong"
        self.timestamp = timestamp
    }
}

public struct WsErrorFrame: Codable, Equatable, Sendable {
    public let type: String
    public let error: IPCErrorDetail

    public init(error: IPCErrorDetail) {
        self.type = "error"
        self.error = error
    }
}

public enum ClipboardWSMessage: Equatable, Sendable {
    case textSync(ClipboardTextSync)
    case imageSync(ClipboardImageRefSync)
    case ack(ClipboardAck)
    case ping(WsPingFrame)
    case pong(WsPongFrame)
    case error(WsErrorFrame)

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch self {
        case .textSync(let msg): return try encoder.encode(msg)
        case .imageSync(let msg): return try encoder.encode(msg)
        case .ack(let msg): return try encoder.encode(msg)
        case .ping(let msg): return try encoder.encode(msg)
        case .pong(let msg): return try encoder.encode(msg)
        case .error(let msg): return try encoder.encode(msg)
        }
    }

    public static func decodeStrict(from data: Data) throws -> ClipboardWSMessage {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Malformed WebSocket JSON frame: \(error.localizedDescription)"
            )
        }
        guard let dict = obj as? [String: Any], let type = dict["type"] as? String else {
            throw SyncProtocolError(code: .protoBadRequest, message: "WebSocket frame must contain string 'type'.")
        }

        switch type {
        case "clipboard_sync":
            guard let mime = dict["mime"] as? String else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Missing 'mime' field.")
            }
            if mime == "text/plain" {
                try rejectUnknownKeys(dict, allowed: ["type", "id", "mime", "sha256", "payload_utf8", "timestamp", "origin_device_id"])
                let id = try requireUUID(dict, key: "id")
                let sha = try requireSHA256(dict, key: "sha256")
                guard let payload = dict["payload_utf8"] as? String else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Missing 'payload_utf8'.")
                }
                if payload.utf8.count > SyncProtocolConstants.maxTextClipboardBytes {
                    throw SyncProtocolError(
                        code: .clipboardPayloadTooLarge,
                        message: "Text clipboard payload exceeds 1 MiB limit."
                    )
                }
                let ts = try requireNonNegativeInt64(dict, key: "timestamp")
                let origin = try optionalUUID(dict, key: "origin_device_id")
                return .textSync(ClipboardTextSync(
                    id: id,
                    sha256: sha,
                    payloadUTF8: payload,
                    timestamp: ts,
                    originDeviceId: origin
                ))
            } else if mime == "image/png" || mime == "image/jpeg" {
                try rejectUnknownKeys(dict, allowed: ["type", "id", "mime", "sha256", "file_url", "size_bytes", "timestamp", "origin_device_id"])
                let id = try requireUUID(dict, key: "id")
                let sha = try requireSHA256(dict, key: "sha256")
                guard let fileURL = dict["file_url"] as? String,
                      fileURL.hasPrefix("/api/v1/blobs/"),
                      SyncValidation.isValidLowercaseSHA256(String(fileURL.dropFirst("/api/v1/blobs/".count))) else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Invalid 'file_url' format.")
                }
                let sizeBytes = try requireInt(dict, key: "size_bytes", min: 1, max: SyncProtocolConstants.maxImageBlobBytes)
                let ts = try requireNonNegativeInt64(dict, key: "timestamp")
                let origin = try optionalUUID(dict, key: "origin_device_id")
                return .imageSync(ClipboardImageRefSync(
                    id: id,
                    mime: mime,
                    sha256: sha,
                    fileURL: fileURL,
                    sizeBytes: sizeBytes,
                    timestamp: ts,
                    originDeviceId: origin
                ))
            } else {
                throw SyncProtocolError(code: .clipboardUnsupportedMime, message: "Unsupported clipboard mime '\(mime)'.")
            }

        case "clipboard_ack":
            try rejectUnknownKeys(dict, allowed: ["type", "id", "status", "error"])
            let id = try requireUUID(dict, key: "id")
            guard let statusRaw = dict["status"] as? String,
                  let status = ClipboardAckStatus(rawValue: statusRaw) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid 'status' in clipboard_ack.")
            }
            var detail: IPCErrorDetail?
            if let rawError = dict["error"] {
                let errData = try JSONSerialization.data(withJSONObject: rawError, options: [])
                detail = try JSONDecoder().decode(IPCErrorDetail.self, from: errData)
            }
            return .ack(ClipboardAck(id: id, status: status, error: detail))

        case "ping":
            try rejectUnknownKeys(dict, allowed: ["type", "timestamp"])
            return .ping(WsPingFrame(timestamp: try requireNonNegativeInt64(dict, key: "timestamp")))

        case "pong":
            try rejectUnknownKeys(dict, allowed: ["type", "timestamp"])
            return .pong(WsPongFrame(timestamp: try requireNonNegativeInt64(dict, key: "timestamp")))

        case "error":
            let decoded = try JSONDecoder().decode(WsErrorFrame.self, from: data)
            return .error(decoded)

        default:
            throw SyncProtocolError(code: .protoBadRequest, message: "Unsupported WebSocket frame type '\(type)'.")
        }
    }

    private static func rejectUnknownKeys(_ dict: [String: Any], allowed: Set<String>) throws {
        let extras = Set(dict.keys).subtracting(allowed)
        if !extras.isEmpty {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Unexpected field(s): \(extras.sorted().joined(separator: ", "))."
            )
        }
    }

    private static func requireUUID(_ dict: [String: Any], key: String) throws -> String {
        guard let str = dict[key] as? String, SyncValidation.isValidUUID(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be a valid UUID.")
        }
        return str
    }

    private static func optionalUUID(_ dict: [String: Any], key: String) throws -> String? {
        guard let raw = dict[key] else { return nil }
        guard let str = raw as? String, SyncValidation.isValidUUID(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be a valid UUID.")
        }
        return str
    }

    private static func requireSHA256(_ dict: [String: Any], key: String) throws -> String {
        guard let str = dict[key] as? String, SyncValidation.isValidLowercaseSHA256(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be 64-char lowercase hex.")
        }
        return str
    }

    private static func requireNonNegativeInt64(_ dict: [String: Any], key: String) throws -> Int64 {
        guard let num = dict[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be an integer.")
        }
        let val = num.int64Value
        guard val >= 0 else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be >= 0.")
        }
        return val
    }

    private static func requireInt(_ dict: [String: Any], key: String, min: Int, max: Int) throws -> Int {
        guard let num = dict[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be an integer.")
        }
        let val = num.intValue
        guard val >= min && val <= max else {
            if key == "size_bytes" && val > max {
                throw SyncProtocolError(code: .clipboardPayloadTooLarge, message: "Blob exceeds 10 MiB limit.")
            }
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' out of range [\(min), \(max)].")
        }
        return val
    }
}

public struct BlobUploadResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sha256: String
    public let fileURL: String
    public let mime: String
    public let sizeBytes: Int
    public let expiresAt: Int64

    enum CodingKeys: String, CodingKey {
        case ok
        case sha256
        case fileURL = "file_url"
        case mime
        case sizeBytes = "size_bytes"
        case expiresAt = "expires_at"
    }

    public init(sha256: String, fileURL: String, mime: String, sizeBytes: Int, expiresAt: Int64) {
        self.ok = true
        self.sha256 = sha256
        self.fileURL = fileURL
        self.mime = mime
        self.sizeBytes = sizeBytes
        self.expiresAt = expiresAt
    }
}

public struct FileUploadResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let fileId: String
    public let savedName: String
    public let savedPath: String
    public let sizeBytes: UInt64
    public let sha256: String

    enum CodingKeys: String, CodingKey {
        case ok
        case fileId = "file_id"
        case savedName = "saved_name"
        case savedPath = "saved_path"
        case sizeBytes = "size_bytes"
        case sha256
    }

    public init(fileId: String, savedName: String, savedPath: String, sizeBytes: UInt64, sha256: String) {
        self.ok = true
        self.fileId = fileId
        self.savedName = savedName
        self.savedPath = savedPath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public struct SyncProtocolError: Error, Sendable {
    public let code: IPCErrorCode
    public let message: String
    public let retryable: Bool
    public let details: [String: IPCJSONValue]?

    public init(
        code: IPCErrorCode,
        message: String,
        retryable: Bool = false,
        details: [String: IPCJSONValue]? = nil
    ) {
        self.code = code
        self.message = message
        self.retryable = retryable
        self.details = details
    }

    public var response: IPCErrorResponse {
        IPCErrorResponse(code: code, message: message, retryable: retryable, details: details)
    }
}

extension IPCErrorResponse: Error {}

public extension IPCErrorCode {
    var httpStatusCode: Int {
        switch self {
        case .authPinInvalid, .authTokenMissing, .authTokenInvalid, .authTokenRevoked:
            return 401
        case .authPinExpired:
            return 410
        case .authRateLimited:
            return 429
        case .clipboardPayloadTooLarge, .fileTooLarge:
            return 413
        case .clipboardUnsupportedMime:
            return 415
        case .clipboardHashMismatch, .fileHashMismatch:
            return 422
        case .clipboardBlobNotFound:
            return 404
        case .fileInsufficientSpace:
            return 507
        case .fileInvalidFilename, .fileMissingHeader, .protoBadRequest, .protoUnsupportedVersion:
            return 400
        case .fileIOError, .protoInternalError, .ipcInvalidRequest, .ipcMissingEnv,
             .ipcDisplayCreateFailed, .ipcDisplayNotActive,
             .ipcTimeout, .authTLSFingerprintMismatch, .clipboardWriteFailed:
            return 500
        case .ipcPermissionDenied:
            return 403
        }
    }
}

public struct SyncLicenseInfo: Equatable, Sendable {
    public let tier: String
    public let licenseKey: String?
    public let capabilities: SyncCapabilities
    public let maxControllers: Int?

    public init(
        tier: String = "free",
        licenseKey: String? = nil,
        capabilities: SyncCapabilities = SyncCapabilities(),
        maxControllers: Int? = nil
    ) {
        self.tier = tier
        self.licenseKey = licenseKey
        self.capabilities = capabilities
        self.maxControllers = maxControllers
    }
}

public struct SyncServerConfig: Codable, Equatable, Sendable {
    public var listenPort: UInt16
    public var clipboardSyncEnabled: Bool
    public var notifyOnFileReceived: Bool
    public var revealInFinder: Bool
    public var inboxPath: String
    public var serverId: String

    enum CodingKeys: String, CodingKey {
        case listenPort = "listen_port"
        case clipboardSyncEnabled = "clipboard_sync_enabled"
        case notifyOnFileReceived = "notify_on_file_received"
        case revealInFinder = "reveal_in_finder"
        case inboxPath = "inbox_path"
        case serverId = "server_id"
    }

    public init(
        listenPort: UInt16 = SyncProtocolConstants.defaultPort,
        clipboardSyncEnabled: Bool = true,
        notifyOnFileReceived: Bool = true,
        revealInFinder: Bool = false,
        inboxPath: String = SyncServerConfig.defaultInboxURL().path,
        serverId: String = UUID().uuidString.lowercased()
    ) {
        self.listenPort = listenPort
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.notifyOnFileReceived = notifyOnFileReceived
        self.revealInFinder = revealInFinder
        self.inboxPath = inboxPath
        self.serverId = serverId
    }

    public static func defaultSupportDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("SunDeck", isDirectory: true)
    }

    public static func defaultConfigFileURL() -> URL {
        defaultSupportDirectoryURL().appendingPathComponent("sync_config.json", isDirectory: false)
    }

    public static func defaultInboxURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("SunDeckInbox", isDirectory: true)
    }
}

public enum SyncServerConfigStore {
    public static func loadOrCreate(at url: URL = SyncServerConfig.defaultConfigFileURL()) -> SyncServerConfig {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(SyncServerConfig.self, from: data),
           SyncValidation.isValidUUID(decoded.serverId),
           decoded.listenPort > 0 {
            return decoded
        }
        let fresh = SyncServerConfig()
        try? save(fresh, to: url)
        _ = fm
        return fresh
    }

    public static func save(_ config: SyncServerConfig, to url: URL = SyncServerConfig.defaultConfigFileURL()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        let tmp = dir.appendingPathComponent(".sync_config-\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: tmp, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = Darwin.rename(tmp.path, url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public struct ReceivedFileRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let savedName: String
    public let savedPath: String
    public let sizeBytes: UInt64
    public let sha256: String
    public let receivedAt: Date

    public init(
        id: String,
        savedName: String,
        savedPath: String,
        sizeBytes: UInt64,
        sha256: String,
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.savedName = savedName
        self.savedPath = savedPath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.receivedAt = receivedAt
    }
}

public struct PairedClientSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let clientName: String
    public let clientOS: ClientOS
    public let pairedAt: Int64
    public var lastSeenAt: Int64

    enum CodingKeys: String, CodingKey {
        case id = "client_id"
        case clientName = "client_name"
        case clientOS = "client_os"
        case pairedAt = "paired_at"
        case lastSeenAt = "last_seen_at"
    }

    public init(
        id: String,
        clientName: String,
        clientOS: ClientOS,
        pairedAt: Int64,
        lastSeenAt: Int64
    ) {
        self.id = id
        self.clientName = clientName
        self.clientOS = clientOS
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }
}

public enum NetworkAddressKind: Int, Comparable, Sendable {
    case tailscaleIPv4 = 0
    case publicIPv6 = 1
    case tailscaleIPv6 = 2
    case lanIPv4 = 3
    case other = 4

    public static func < (lhs: NetworkAddressKind, rhs: NetworkAddressKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayLabel: String {
        switch self {
        case .tailscaleIPv4: return "Tailscale IPv4"
        case .publicIPv6: return "公网 IPv6"
        case .tailscaleIPv6: return "Tailscale IPv6"
        case .lanIPv4: return "局域网 IPv4"
        case .other: return "本机地址"
        }
    }
}

public struct CandidateNetworkAddress: Identifiable, Equatable, Sendable {
    public let id: String
    public let address: String
    public let interfaceName: String
    public let kind: NetworkAddressKind
    public let isIPv6: Bool

    public init(address: String, interfaceName: String, kind: NetworkAddressKind, isIPv6: Bool) {
        self.id = "\(interfaceName):\(address)"
        self.address = address
        self.interfaceName = interfaceName
        self.kind = kind
        self.isIPv6 = isIPv6
    }

    public var formattedHost: String {
        isIPv6 ? "[\(address)]" : address
    }
}

public struct SyncServerSnapshot: Equatable, Sendable {
    public var isListening: Bool
    public var listenPort: UInt16
    public var portConflictError: String?
    public var certSHA256: String
    public var clipboardSyncEnabled: Bool
    public var connectedClientCount: Int
    public var pairedClients: [PairedClientSummary]
    public var activePin: String?
    public var pinExpiresAt: Date?
    public var pairingLockedUntil: Date?
    public var candidateAddresses: [CandidateNetworkAddress]
    public var recentFiles: [ReceivedFileRecord]
    public var inboxPath: String

    public init(
        isListening: Bool = false,
        listenPort: UInt16 = SyncProtocolConstants.defaultPort,
        portConflictError: String? = nil,
        certSHA256: String = "",
        clipboardSyncEnabled: Bool = true,
        connectedClientCount: Int = 0,
        pairedClients: [PairedClientSummary] = [],
        activePin: String? = nil,
        pinExpiresAt: Date? = nil,
        pairingLockedUntil: Date? = nil,
        candidateAddresses: [CandidateNetworkAddress] = [],
        recentFiles: [ReceivedFileRecord] = [],
        inboxPath: String = SyncServerConfig.defaultInboxURL().path
    ) {
        self.isListening = isListening
        self.listenPort = listenPort
        self.portConflictError = portConflictError
        self.certSHA256 = certSHA256
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.connectedClientCount = connectedClientCount
        self.pairedClients = pairedClients
        self.activePin = activePin
        self.pinExpiresAt = pinExpiresAt
        self.pairingLockedUntil = pairingLockedUntil
        self.candidateAddresses = candidateAddresses
        self.recentFiles = recentFiles
        self.inboxPath = inboxPath
    }
}
