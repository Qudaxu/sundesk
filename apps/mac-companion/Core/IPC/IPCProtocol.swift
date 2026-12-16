import Foundation

public enum SunDeckVersion {
    public static let current = "1.0.0-beta.1"
}

public enum ScaleMode: String, Codable, Sendable, CaseIterable {
    case auto
    case hidpi3x = "hidpi_3x"
    case hidpi2x = "hidpi_2x"
    case hidpi1_5x = "hidpi_1_5x"
    case hidpi1_25x = "hidpi_1_25x"
    case native1x = "native_1x"
}

public struct SessionStartRequest: Codable, Equatable, Sendable {
    public let action: String
    public let clientWidth: Int
    public let clientHeight: Int
    public let clientFPS: Int
    public let hdr: Bool
    public let appName: String
    public let scaleMode: ScaleMode?
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case action
        case clientWidth = "client_width"
        case clientHeight = "client_height"
        case clientFPS = "client_fps"
        case hdr
        case appName = "app_name"
        case scaleMode = "scale_mode"
        case requestId = "request_id"
    }

    public init(
        clientWidth: Int,
        clientHeight: Int,
        clientFPS: Int = 60,
        hdr: Bool = false,
        appName: String = "Desktop",
        scaleMode: ScaleMode? = nil,
        requestId: String? = nil
    ) {
        self.action = "session_start"
        self.clientWidth = clientWidth
        self.clientHeight = clientHeight
        self.clientFPS = clientFPS
        self.hdr = hdr
        self.appName = appName
        self.scaleMode = scaleMode
        self.requestId = requestId
    }
}

public struct SessionStopRequest: Codable, Equatable, Sendable {
    public let action: String
    public let reason: String?
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case action
        case reason
        case requestId = "request_id"
    }

    public init(reason: String? = nil, requestId: String? = nil) {
        self.action = "session_stop"
        self.reason = reason
        self.requestId = requestId
    }
}

public struct StatusRequest: Codable, Equatable, Sendable {
    public let action: String
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case action
        case requestId = "request_id"
    }

    public init(requestId: String? = nil) {
        self.action = "status"
        self.requestId = requestId
    }
}

public enum IPCRequest: Equatable, Sendable {
    case sessionStart(SessionStartRequest)
    case sessionStop(SessionStopRequest)
    case status(StatusRequest)

    public var requestId: String? {
        switch self {
        case .sessionStart(let req): return req.requestId
        case .sessionStop(let req): return req.requestId
        case .status(let req): return req.requestId
        }
    }
}

public struct SessionStartResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let displayId: Int
    public let appliedLogicalWidth: Int
    public let appliedLogicalHeight: Int
    public let hidpi: Bool
    public let appliedRefreshRate: Int?
    public let powerAssertionActive: Bool?
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case displayId = "display_id"
        case appliedLogicalWidth = "applied_logical_width"
        case appliedLogicalHeight = "applied_logical_height"
        case hidpi
        case appliedRefreshRate = "applied_refresh_rate"
        case powerAssertionActive = "power_assertion_active"
        case requestId = "request_id"
    }

    public init(
        displayId: Int,
        appliedLogicalWidth: Int,
        appliedLogicalHeight: Int,
        hidpi: Bool,
        appliedRefreshRate: Int? = nil,
        powerAssertionActive: Bool? = false,
        requestId: String? = nil
    ) {
        self.ok = true
        self.displayId = displayId
        self.appliedLogicalWidth = appliedLogicalWidth
        self.appliedLogicalHeight = appliedLogicalHeight
        self.hidpi = hidpi
        self.appliedRefreshRate = appliedRefreshRate
        self.powerAssertionActive = powerAssertionActive
        self.requestId = requestId
    }
}

public struct SessionStopResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let destroyedDisplayId: Int?
    public let powerAssertionReleased: Bool
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case destroyedDisplayId = "destroyed_display_id"
        case powerAssertionReleased = "power_assertion_released"
        case requestId = "request_id"
    }

    public init(
        destroyedDisplayId: Int?,
        powerAssertionReleased: Bool = false,
        requestId: String? = nil
    ) {
        self.ok = true
        self.destroyedDisplayId = destroyedDisplayId
        self.powerAssertionReleased = powerAssertionReleased
        self.requestId = requestId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        if let destroyedDisplayId {
            try container.encode(destroyedDisplayId, forKey: .destroyedDisplayId)
        } else {
            try container.encodeNil(forKey: .destroyedDisplayId)
        }
        try container.encode(powerAssertionReleased, forKey: .powerAssertionReleased)
        try container.encodeIfPresent(requestId, forKey: .requestId)
    }
}

public struct StatusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let activeDisplayId: Int?
    public let powerAssertionActive: Bool
    public let companionVersion: String
    public let uptimeSeconds: Int?
    public let requestId: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case activeDisplayId = "active_display_id"
        case powerAssertionActive = "power_assertion_active"
        case companionVersion = "companion_version"
        case uptimeSeconds = "uptime_seconds"
        case requestId = "request_id"
    }

    public init(
        activeDisplayId: Int?,
        powerAssertionActive: Bool = false,
        companionVersion: String = SunDeckVersion.current,
        uptimeSeconds: Int? = nil,
        requestId: String? = nil
    ) {
        self.ok = true
        self.activeDisplayId = activeDisplayId
        self.powerAssertionActive = powerAssertionActive
        self.companionVersion = companionVersion
        self.uptimeSeconds = uptimeSeconds
        self.requestId = requestId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        if let activeDisplayId {
            try container.encode(activeDisplayId, forKey: .activeDisplayId)
        } else {
            try container.encodeNil(forKey: .activeDisplayId)
        }
        try container.encode(powerAssertionActive, forKey: .powerAssertionActive)
        try container.encode(companionVersion, forKey: .companionVersion)
        try container.encodeIfPresent(uptimeSeconds, forKey: .uptimeSeconds)
        try container.encodeIfPresent(requestId, forKey: .requestId)
    }
}

public enum IPCErrorCode: String, Codable, Sendable {
    case ipcInvalidRequest = "IPC_INVALID_REQUEST"
    case ipcMissingEnv = "IPC_MISSING_ENV"
    case ipcDisplayCreateFailed = "IPC_DISPLAY_CREATE_FAILED"
    case ipcDisplayNotActive = "IPC_DISPLAY_NOT_ACTIVE"
    case ipcPermissionDenied = "IPC_PERMISSION_DENIED"
    case ipcTimeout = "IPC_TIMEOUT"
    case authPinInvalid = "AUTH_PIN_INVALID"
    case authPinExpired = "AUTH_PIN_EXPIRED"
    case authRateLimited = "AUTH_RATE_LIMITED"
    case authTokenMissing = "AUTH_TOKEN_MISSING"
    case sessionNotOwner = "SESSION_NOT_OWNER"
    case authTokenInvalid = "AUTH_TOKEN_INVALID"
    case authTokenRevoked = "AUTH_TOKEN_REVOKED"
    case authTLSFingerprintMismatch = "AUTH_TLS_FINGERPRINT_MISMATCH"
    case clipboardPayloadTooLarge = "CLIPBOARD_PAYLOAD_TOO_LARGE"
    case clipboardUnsupportedMime = "CLIPBOARD_UNSUPPORTED_MIME"
    case clipboardHashMismatch = "CLIPBOARD_HASH_MISMATCH"
    case clipboardBlobNotFound = "CLIPBOARD_BLOB_NOT_FOUND"
    case clipboardWriteFailed = "CLIPBOARD_WRITE_FAILED"
    case fileInvalidFilename = "FILE_INVALID_FILENAME"
    case fileMissingHeader = "FILE_MISSING_HEADER"
    case fileHashMismatch = "FILE_HASH_MISMATCH"
    case fileTooLarge = "FILE_TOO_LARGE"
    case fileInsufficientSpace = "FILE_INSUFFICIENT_SPACE"
    case fsPathForbidden = "FS_PATH_FORBIDDEN"
    case fsTCCPermissionRequired = "FS_TCC_PERMISSION_REQUIRED"
    case fsSourceChanged = "FS_SOURCE_CHANGED"
    case fsConflict = "FS_CONFLICT"
    case fileIOError = "FILE_IO_ERROR"
    case fileOfferNotFound = "FILE_OFFER_NOT_FOUND"
    case fileOfferExpired = "FILE_OFFER_EXPIRED"
    case fileOfferCancelled = "FILE_OFFER_CANCELLED"
    case fileSourceUnreadable = "FILE_SOURCE_UNREADABLE"
    case licenseStorageFailed = "LICENSE_STORAGE_FAILED"
    case licenseTargetMismatch = "LICENSE_TARGET_MISMATCH"
    case licenseKeyInvalid = "LICENSE_KEY_INVALID"
    case licenseProRequired = "LICENSE_PRO_REQUIRED"
    case controlUnsupportedField = "CONTROL_UNSUPPORTED_FIELD"
    case controlDisplayNotActive = "CONTROL_DISPLAY_NOT_ACTIVE"
    case controlApplyFailed = "CONTROL_APPLY_FAILED"
    case protoBadRequest = "PROTO_BAD_REQUEST"
    case protoUnsupportedVersion = "PROTO_UNSUPPORTED_VERSION"
    case protoInternalError = "PROTO_INTERNAL_ERROR"
}

public enum IPCJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}

public struct IPCErrorDetail: Codable, Equatable, Sendable {
    public let code: IPCErrorCode
    public let message: String
    public let retryable: Bool
    public let details: [String: IPCJSONValue]?

    public init(
        code: IPCErrorCode,
        message: String,
        retryable: Bool,
        details: [String: IPCJSONValue]? = nil
    ) {
        self.code = code
        self.message = String(message.prefix(1024))
        self.retryable = retryable
        self.details = details
    }
}

public struct IPCErrorResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: IPCErrorDetail

    public init(
        code: IPCErrorCode,
        message: String,
        retryable: Bool = false,
        details: [String: IPCJSONValue]? = nil
    ) {
        self.ok = false
        self.error = IPCErrorDetail(code: code, message: message, retryable: retryable, details: details)
    }
}

public enum IPCResponse: Equatable, Sendable {
    case sessionStart(SessionStartResponse)
    case sessionStop(SessionStopResponse)
    case status(StatusResponse)
    case error(IPCErrorResponse)
}

public struct IPCProtocolValidationError: Error, Sendable {
    public let code: IPCErrorCode
    public let message: String
    public let retryable: Bool

    public init(code: IPCErrorCode = .ipcInvalidRequest, message: String, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }
}

public enum IPCProtocolCodec {
    public static let maxFrameBytes = 65_536

    public static func encodeRequest(_ request: IPCRequest) throws -> Data {
        let encoder = makeEncoder()
        switch request {
        case .sessionStart(let req): return try encoder.encode(req)
        case .sessionStop(let req): return try encoder.encode(req)
        case .status(let req): return try encoder.encode(req)
        }
    }

    public static func encodeResponse(_ response: IPCResponse) throws -> Data {
        let encoder = makeEncoder()
        switch response {
        case .sessionStart(let res): return try encoder.encode(res)
        case .sessionStop(let res): return try encoder.encode(res)
        case .status(let res): return try encoder.encode(res)
        case .error(let err): return try encoder.encode(err)
        }
    }

    public static func decodeRequest(from data: Data) throws -> IPCRequest {
        guard data.count <= maxFrameBytes else {
            throw IPCProtocolValidationError(message: "IPC frame exceeds maximum size of \(maxFrameBytes) bytes.")
        }

        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw IPCProtocolValidationError(message: "Malformed JSON payload: \(error.localizedDescription)")
        }

        guard let dict = rawObj as? [String: Any] else {
            throw IPCProtocolValidationError(message: "IPC payload must be a JSON object.")
        }

        guard let action = dict["action"] as? String else {
            throw IPCProtocolValidationError(message: "Missing or invalid string field 'action'.")
        }

        switch action {
        case "session_start":
            return .sessionStart(try validateSessionStart(dict))
        case "session_stop":
            return .sessionStop(try validateSessionStop(dict))
        case "status":
            return .status(try validateStatus(dict))
        default:
            throw IPCProtocolValidationError(message: "Unsupported IPC action '\(action)'.")
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func validateSessionStart(_ dict: [String: Any]) throws -> SessionStartRequest {
        let allowedKeys: Set<String> = [
            "action", "client_width", "client_height", "client_fps",
            "hdr", "app_name", "scale_mode", "request_id"
        ]
        try rejectUnknownKeys(dict, allowed: allowedKeys)

        let width = try requireInt(dict, key: "client_width", min: 320, max: 15_360)
        let height = try requireInt(dict, key: "client_height", min: 240, max: 8_640)
        let fps = try requireInt(dict, key: "client_fps", min: 1, max: 240)
        let hdr = try requireBool(dict, key: "hdr")
        let appName = try requireString(dict, key: "app_name", minLength: 1, maxLength: 256)
        let scaleMode = try optionalScaleMode(dict, key: "scale_mode")
        let requestId = try optionalUUID(dict, key: "request_id")

        return SessionStartRequest(
            clientWidth: width,
            clientHeight: height,
            clientFPS: fps,
            hdr: hdr,
            appName: appName,
            scaleMode: scaleMode,
            requestId: requestId
        )
    }

    private static func validateSessionStop(_ dict: [String: Any]) throws -> SessionStopRequest {
        let allowedKeys: Set<String> = ["action", "reason", "request_id"]
        try rejectUnknownKeys(dict, allowed: allowedKeys)

        let reason = try optionalString(dict, key: "reason", minLength: 0, maxLength: 128)
        let requestId = try optionalUUID(dict, key: "request_id")
        return SessionStopRequest(reason: reason, requestId: requestId)
    }

    private static func validateStatus(_ dict: [String: Any]) throws -> StatusRequest {
        let allowedKeys: Set<String> = ["action", "request_id"]
        try rejectUnknownKeys(dict, allowed: allowedKeys)

        let requestId = try optionalUUID(dict, key: "request_id")
        return StatusRequest(requestId: requestId)
    }

    private static func rejectUnknownKeys(_ dict: [String: Any], allowed: Set<String>) throws {
        let extras = Set(dict.keys).subtracting(allowed)
        if !extras.isEmpty {
            let sorted = extras.sorted().joined(separator: ", ")
            throw IPCProtocolValidationError(message: "Unexpected field(s): \(sorted).")
        }
    }

    private static func requireInt(_ dict: [String: Any], key: String, min: Int, max: Int) throws -> Int {
        guard let raw = dict[key] else {
            throw IPCProtocolValidationError(message: "Missing required integer field '\(key)'.")
        }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw IPCProtocolValidationError(message: "Field '\(key)' must be an integer.")
        }
        let doubleValue = number.doubleValue
        guard doubleValue.rounded(.towardZero) == doubleValue,
              doubleValue >= Double(Int.min),
              doubleValue <= Double(Int.max) else {
            throw IPCProtocolValidationError(message: "Field '\(key)' must be an integer.")
        }
        let intValue = number.intValue
        guard intValue >= min && intValue <= max else {
            throw IPCProtocolValidationError(message: "Field '\(key)' (\(intValue)) must be between \(min) and \(max).")
        }
        return intValue
    }

    private static func requireBool(_ dict: [String: Any], key: String) throws -> Bool {
        guard let raw = dict[key] else {
            throw IPCProtocolValidationError(message: "Missing required boolean field '\(key)'.")
        }
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw IPCProtocolValidationError(message: "Field '\(key)' must be a boolean.")
        }
        return number.boolValue
    }

    private static func requireString(
        _ dict: [String: Any],
        key: String,
        minLength: Int,
        maxLength: Int
    ) throws -> String {
        guard let raw = dict[key] as? String else {
            throw IPCProtocolValidationError(message: "Missing or invalid string field '\(key)'.")
        }
        guard raw.count >= minLength && raw.count <= maxLength else {
            throw IPCProtocolValidationError(
                message: "Field '\(key)' length must be between \(minLength) and \(maxLength)."
            )
        }
        return raw
    }

    private static func optionalString(
        _ dict: [String: Any],
        key: String,
        minLength: Int,
        maxLength: Int
    ) throws -> String? {
        guard let raw = dict[key] else {
            return nil
        }
        guard let str = raw as? String else {
            throw IPCProtocolValidationError(message: "Field '\(key)' must be a string.")
        }
        guard str.count >= minLength && str.count <= maxLength else {
            throw IPCProtocolValidationError(
                message: "Field '\(key)' length must be between \(minLength) and \(maxLength)."
            )
        }
        return str
    }

    private static func optionalScaleMode(_ dict: [String: Any], key: String) throws -> ScaleMode? {
        guard let raw = dict[key] else {
            return nil
        }
        guard let str = raw as? String, let mode = ScaleMode(rawValue: str) else {
            throw IPCProtocolValidationError(message: "Field '\(key)' has invalid scale_mode value.")
        }
        return mode
    }

    private static func optionalUUID(_ dict: [String: Any], key: String) throws -> String? {
        guard let raw = dict[key] else {
            return nil
        }
        guard let str = raw as? String, UUID(uuidString: str) != nil else {
            throw IPCProtocolValidationError(message: "Field '\(key)' must be a valid UUID string.")
        }
        return str
    }
}
