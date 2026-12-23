import Foundation

public enum CursorPixelFormat: String, Codable, Equatable, Sendable {
    case rgba8Premul = "rgba8_premul"
    case bgra8Premul = "bgra8_premul"
}

public enum CursorShapeMode: String, Codable, Equatable, Sendable {
    case macBitmap = "mac_bitmap"
    case hostReset = "host_reset"
    case unknownVisibility = "unknown_visibility"
}

public enum HostCursorVisibility: String, Codable, Equatable, Sendable {
    case visible
    case appHidden = "app_hidden"
    case unknown
}

public enum CursorRevokeReason: String, Codable, Equatable, Sendable {
    case hostReclaim = "host_reclaim"
    case licenseExpired = "license_expired"
    case revoked
    case sessionEnded = "session_ended"
    case physicalInput = "physical_input"
    case leaseTimeout = "lease_timeout"
    case clientReleased = "client_released"
    case clientDisconnected = "client_disconnected"
    case featureDisabled = "feature_disabled"
    case notOwner = "not_owner"
    case replaced
    case systemError = "system_error"
}

public enum CursorProtocolConstants {
    public static let maxCursorWebSocketFrameBytes = 131_072  // 128 KiB
    public static let maxCursorBitmapDim = 128
    public static let maxCursorDecompressedBytes = 65_536     // 128 * 128 * 4
    public static let maxCursorDeflateBase64Chars = 90_000
    public static let defaultLeaseTTLMs = 5_000
    public static let maxKnownHashes = 64
}

public struct CursorShapeUpdate: Codable, Equatable, Sendable {
    public let type: String
    public let seq: Int
    public let leaseId: String
    public let leaseEpoch: Int
    public let mode: CursorShapeMode
    public let hostCursorVisibility: HostCursorVisibility
    public let hashSHA256: String?
    public let width: Int?
    public let height: Int?
    public let hotspotX: Double?
    public let hotspotY: Double?
    public let macBackingScale: Double?
    public let pixelFormat: CursorPixelFormat?
    public let alphaPremultiplied: Bool?
    public let bitmapDeflateBase64: String?

    enum CodingKeys: String, CodingKey {
        case type
        case seq
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case mode
        case hostCursorVisibility = "host_cursor_visibility"
        case hashSHA256 = "hash_sha256"
        case width
        case height
        case hotspotX = "hotspot_x"
        case hotspotY = "hotspot_y"
        case macBackingScale = "mac_backing_scale"
        case pixelFormat = "pixel_format"
        case alphaPremultiplied = "alpha_premultiplied"
        case bitmapDeflateBase64 = "bitmap_deflate_base64"
    }

    public init(
        seq: Int,
        leaseId: String,
        leaseEpoch: Int,
        mode: CursorShapeMode,
        hostCursorVisibility: HostCursorVisibility,
        hashSHA256: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        hotspotX: Double? = nil,
        hotspotY: Double? = nil,
        macBackingScale: Double? = nil,
        pixelFormat: CursorPixelFormat? = nil,
        alphaPremultiplied: Bool? = nil,
        bitmapDeflateBase64: String? = nil
    ) {
        self.type = "cursor_shape_update"
        self.seq = seq
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.mode = mode
        self.hostCursorVisibility = hostCursorVisibility
        self.hashSHA256 = hashSHA256
        self.width = width
        self.height = height
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.macBackingScale = macBackingScale
        self.pixelFormat = pixelFormat
        self.alphaPremultiplied = alphaPremultiplied
        self.bitmapDeflateBase64 = bitmapDeflateBase64
    }
}

public struct CursorPrepare: Codable, Equatable, Sendable {
    public let type: String
    public let reqSeq: Int
    public let sessionId: String
    public let winDPI: Int
    public let cursorBaseSize: Int
    public let maxBitmapDim: Int

    enum CodingKeys: String, CodingKey {
        case type
        case reqSeq = "req_seq"
        case sessionId = "session_id"
        case winDPI = "win_dpi"
        case cursorBaseSize = "cursor_base_size"
        case maxBitmapDim = "max_bitmap_dim"
    }
}

public struct CursorPrepareAck: Codable, Equatable, Sendable {
    public let type: String
    public let reqSeq: Int
    public let leaseId: String
    public let leaseEpoch: Int
    public let sessionEpoch: Int
    public let ttlMs: Int
    public let dockEdgeWarning: Bool
    public let initialShape: CursorShapeUpdate

    enum CodingKeys: String, CodingKey {
        case type
        case reqSeq = "req_seq"
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case sessionEpoch = "session_epoch"
        case ttlMs = "ttl_ms"
        case dockEdgeWarning = "dock_edge_warning"
        case initialShape = "initial_shape"
    }

    public init(
        reqSeq: Int,
        leaseId: String,
        leaseEpoch: Int,
        sessionEpoch: Int,
        ttlMs: Int,
        dockEdgeWarning: Bool,
        initialShape: CursorShapeUpdate
    ) {
        self.type = "cursor_prepare_ack"
        self.reqSeq = reqSeq
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.sessionEpoch = sessionEpoch
        self.ttlMs = ttlMs
        self.dockEdgeWarning = dockEdgeWarning
        self.initialShape = initialShape
    }
}

public struct CursorReady: Codable, Equatable, Sendable {
    public let type: String
    public let reqSeq: Int
    public let leaseId: String
    public let leaseEpoch: Int
    public let initialHashSHA256: String

    enum CodingKeys: String, CodingKey {
        case type
        case reqSeq = "req_seq"
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case initialHashSHA256 = "initial_hash_sha256"
    }

    public init(
        type: String = "cursor_ready",
        reqSeq: Int,
        leaseId: String,
        leaseEpoch: Int,
        initialHashSHA256: String
    ) {
        self.type = type
        self.reqSeq = reqSeq
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.initialHashSHA256 = initialHashSHA256
    }
}

public struct CursorActivated: Codable, Equatable, Sendable {
    public let type: String
    public let leaseId: String
    public let leaseEpoch: Int
    public let ttlMs: Int

    enum CodingKeys: String, CodingKey {
        case type
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case ttlMs = "ttl_ms"
    }

    public init(leaseId: String, leaseEpoch: Int, ttlMs: Int) {
        self.type = "cursor_activated"
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.ttlMs = ttlMs
    }
}

public struct CursorLeaseRenew: Codable, Equatable, Sendable {
    public let type: String
    public let reqSeq: Int
    public let leaseId: String
    public let leaseEpoch: Int

    enum CodingKeys: String, CodingKey {
        case type
        case reqSeq = "req_seq"
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
    }
}

public struct CursorLeaseRenewAck: Codable, Equatable, Sendable {
    public let type: String
    public let reqSeq: Int
    public let leaseId: String
    public let leaseEpoch: Int
    public let ttlMs: Int

    enum CodingKeys: String, CodingKey {
        case type
        case reqSeq = "req_seq"
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case ttlMs = "ttl_ms"
    }

    public init(reqSeq: Int, leaseId: String, leaseEpoch: Int, ttlMs: Int) {
        self.type = "cursor_lease_renew_ack"
        self.reqSeq = reqSeq
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.ttlMs = ttlMs
    }
}

public struct CursorLeaseRelease: Codable, Equatable, Sendable {
    public let type: String
    public let leaseId: String
    public let leaseEpoch: Int
    public let reason: CursorRevokeReason

    enum CodingKeys: String, CodingKey {
        case type
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case reason
    }
}

public struct CursorLeaseRevoked: Codable, Equatable, Sendable {
    public let type: String
    public let leaseId: String
    public let leaseEpoch: Int
    public let reason: CursorRevokeReason
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case type
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case reason
        case message
    }

    public init(leaseId: String, leaseEpoch: Int, reason: CursorRevokeReason, message: String? = nil) {
        self.type = "cursor_lease_revoked"
        self.leaseId = leaseId
        self.leaseEpoch = leaseEpoch
        self.reason = reason
        self.message = message
    }
}

public struct CursorShapeAck: Codable, Equatable, Sendable {
    public let type: String
    public let seq: Int
    public let leaseId: String
    public let leaseEpoch: Int
    public let hashSHA256: String

    enum CodingKeys: String, CodingKey {
        case type
        case seq
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case hashSHA256 = "hash_sha256"
    }
}

public struct CursorBitmapRequest: Codable, Equatable, Sendable {
    public let type: String
    public let leaseId: String
    public let leaseEpoch: Int
    public let hashSHA256: String

    enum CodingKeys: String, CodingKey {
        case type
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case hashSHA256 = "hash_sha256"
    }
}

public struct CursorResync: Codable, Equatable, Sendable {
    public let type: String
    public let leaseId: String
    public let leaseEpoch: Int
    public let knownHashes: [String]

    enum CodingKeys: String, CodingKey {
        case type
        case leaseId = "lease_id"
        case leaseEpoch = "lease_epoch"
        case knownHashes = "known_hashes"
    }
}

public enum CursorWSInboundMessage: Equatable, Sendable {
    case prepare(CursorPrepare)
    case ready(CursorReady)
    case renew(CursorLeaseRenew)
    case release(CursorLeaseRelease)
    case shapeAck(CursorShapeAck)
    case bitmapRequest(CursorBitmapRequest)
    case resync(CursorResync)

    public static func decodeStrict(from data: Data) throws -> CursorWSInboundMessage {
        guard data.count <= CursorProtocolConstants.maxCursorWebSocketFrameBytes else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Cursor message exceeds 128 KiB limit.")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any],
              let type = dict["type"] as? String else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Invalid cursor WS message.")
        }

        let decoder = JSONDecoder()
        func requireKeys(_ keys: Set<String>) throws {
            let actual = Set(dict.keys)
            guard actual.isSubset(of: keys) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Unexpected field in \(type).")
            }
        }
        func requirePositiveInt(_ key: String) throws -> Int {
            guard let num = dict[key] as? NSNumber,
                  CFGetTypeID(num) != CFBooleanGetTypeID(),
                  let val = Int(exactly: num.int64Value),
                  val >= 1 else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid integer field '\(key)'.")
            }
            return val
        }
        func requireUUID(_ key: String) throws -> String {
            guard let str = dict[key] as? String, SyncValidation.isValidUUID(str) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid UUID field '\(key)'.")
            }
            return str
        }

        switch type {
        case "cursor_prepare":
            try requireKeys(["type", "req_seq", "session_id", "win_dpi", "cursor_base_size", "max_bitmap_dim"])
            let msg = try decoder.decode(CursorPrepare.self, from: data)
            _ = try requirePositiveInt("req_seq")
            _ = try requireUUID("session_id")
            guard (48...576).contains(msg.winDPI),
                  (16...256).contains(msg.cursorBaseSize),
                  (16...CursorProtocolConstants.maxCursorBitmapDim).contains(msg.maxBitmapDim) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "cursor_prepare parameters out of bounds.")
            }
            return .prepare(msg)

        case "cursor_ready":
            try requireKeys(["type", "req_seq", "lease_id", "lease_epoch", "initial_hash_sha256"])
            let msg = try decoder.decode(CursorReady.self, from: data)
            _ = try requirePositiveInt("req_seq")
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            guard SyncValidation.isValidLowercaseSHA256(msg.initialHashSHA256) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid initial_hash_sha256.")
            }
            return .ready(msg)

        case "cursor_lease_renew":
            try requireKeys(["type", "req_seq", "lease_id", "lease_epoch"])
            let msg = try decoder.decode(CursorLeaseRenew.self, from: data)
            _ = try requirePositiveInt("req_seq")
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            return .renew(msg)

        case "cursor_lease_release":
            try requireKeys(["type", "lease_id", "lease_epoch", "reason"])
            let msg = try decoder.decode(CursorLeaseRelease.self, from: data)
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            return .release(msg)

        case "cursor_shape_ack":
            try requireKeys(["type", "seq", "lease_id", "lease_epoch", "hash_sha256"])
            let msg = try decoder.decode(CursorShapeAck.self, from: data)
            _ = try requirePositiveInt("seq")
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            guard SyncValidation.isValidLowercaseSHA256(msg.hashSHA256) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid hash_sha256.")
            }
            return .shapeAck(msg)

        case "cursor_bitmap_request":
            try requireKeys(["type", "lease_id", "lease_epoch", "hash_sha256"])
            let msg = try decoder.decode(CursorBitmapRequest.self, from: data)
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            guard SyncValidation.isValidLowercaseSHA256(msg.hashSHA256) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid hash_sha256.")
            }
            return .bitmapRequest(msg)

        case "cursor_resync":
            try requireKeys(["type", "lease_id", "lease_epoch", "known_hashes"])
            let msg = try decoder.decode(CursorResync.self, from: data)
            _ = try requireUUID("lease_id")
            _ = try requirePositiveInt("lease_epoch")
            guard msg.knownHashes.count <= CursorProtocolConstants.maxKnownHashes,
                  Set(msg.knownHashes).count == msg.knownHashes.count,
                  msg.knownHashes.allSatisfy(SyncValidation.isValidLowercaseSHA256) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid known_hashes.")
            }
            return .resync(msg)

        default:
            throw SyncProtocolError(code: .protoBadRequest, message: "Unsupported cursor WS message type '\(type)'.")
        }
    }
}

public enum CursorWSOutboundMessage: Equatable, Sendable {
    case prepareAck(CursorPrepareAck)
    case activated(CursorActivated)
    case renewAck(CursorLeaseRenewAck)
    case revoked(CursorLeaseRevoked)
    case shapeUpdate(CursorShapeUpdate)

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        switch self {
        case .prepareAck(let msg): return try encoder.encode(msg)
        case .activated(let msg): return try encoder.encode(msg)
        case .renewAck(let msg): return try encoder.encode(msg)
        case .revoked(let msg): return try encoder.encode(msg)
        case .shapeUpdate(let msg): return try encoder.encode(msg)
        }
    }
}
