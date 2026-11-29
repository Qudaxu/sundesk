import CryptoKit
import Foundation

public enum LicenseTier: String, Codable, Equatable, Sendable {
    case free
    case pro
}

public struct LicensePayload: Codable, Equatable, Sendable {
    public let licenseId: String
    public let tier: LicenseTier
    public let issuedAt: Int64
    public let expiresAt: Int64?
    public let maxMacHosts: Int
    public let maxControllers: Int?
    public let holderHash: String?

    enum CodingKeys: String, CodingKey {
        case licenseId = "license_id"
        case tier
        case issuedAt = "issued_at"
        case expiresAt = "expires_at"
        case maxMacHosts = "max_mac_hosts"
        case maxControllers = "max_controllers"
        case holderHash = "holder_hash"
    }

    public init(
        licenseId: String,
        tier: LicenseTier,
        issuedAt: Int64,
        expiresAt: Int64?,
        maxMacHosts: Int,
        maxControllers: Int?,
        holderHash: String? = nil
    ) {
        self.licenseId = licenseId
        self.tier = tier
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.maxMacHosts = maxMacHosts
        self.maxControllers = maxControllers
        self.holderHash = holderHash
    }

    public var isPerpetual: Bool {
        expiresAt == nil
    }
}

public enum LicenseValidationState: Equatable, Sendable {
    case unlicensed
    case valid(LicensePayload)
    case expired(LicensePayload)
    case invalidSignature
    case malformed(String)

    public var isValidPro: Bool {
        if case .valid(let payload) = self {
            return payload.tier == .pro
        }
        return false
    }

    public var effectiveTier: LicenseTier {
        if case .valid(let payload) = self {
            return payload.tier
        }
        return .free
    }

    public var payload: LicensePayload? {
        switch self {
        case .valid(let p), .expired(let p):
            return p
        case .unlicensed, .invalidSignature, .malformed:
            return nil
        }
    }
}

public enum Base64URLCodec {
    private static let encodeTable = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    private static let decodeTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for (idx, byte) in encodeTable.enumerated() {
            table[Int(byte)] = Int8(idx)
        }
        return table
    }()

    public static func encodeUnpadded(_ data: Data) -> String {
        let bytes = Array(data)
        if bytes.isEmpty { return "" }

        var out: [UInt8] = []
        out.reserveCapacity(((bytes.count + 2) / 3) * 4)

        var i = 0
        while i < bytes.count {
            let b0 = UInt32(bytes[i])
            let rem = bytes.count - i
            if rem >= 3 {
                let b1 = UInt32(bytes[i + 1])
                let b2 = UInt32(bytes[i + 2])
                let n = (b0 << 16) | (b1 << 8) | b2
                out.append(encodeTable[Int((n >> 18) & 0x3F)])
                out.append(encodeTable[Int((n >> 12) & 0x3F)])
                out.append(encodeTable[Int((n >> 6) & 0x3F)])
                out.append(encodeTable[Int(n & 0x3F)])
                i += 3
            } else if rem == 2 {
                let b1 = UInt32(bytes[i + 1])
                let n = (b0 << 16) | (b1 << 8)
                out.append(encodeTable[Int((n >> 18) & 0x3F)])
                out.append(encodeTable[Int((n >> 12) & 0x3F)])
                out.append(encodeTable[Int((n >> 6) & 0x3F)])
                i += 2
            } else {
                let n = b0 << 16
                out.append(encodeTable[Int((n >> 18) & 0x3F)])
                out.append(encodeTable[Int((n >> 12) & 0x3F)])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decodeUnpadded(_ string: String) -> Data? {
        let chars = Array(string.utf8)
        let len = chars.count
        guard len > 0, len % 4 != 1 else {
            return nil
        }

        var values = [UInt8](repeating: 0, count: len)
        for idx in 0..<len {
            let decoded = decodeTable[Int(chars[idx])]
            guard decoded >= 0 else { return nil }
            values[idx] = UInt8(decoded)
        }

        // Enforce canonical zero trailing bits matching libsodium sodium_base642bin strictness.
        if len % 4 == 2 && (values[len - 1] & 0x0F) != 0 {
            return nil
        }
        if len % 4 == 3 && (values[len - 1] & 0x03) != 0 {
            return nil
        }

        var output = Data()
        output.reserveCapacity((len * 3) / 4)

        var i = 0
        while i + 4 <= len {
            let n = (UInt32(values[i]) << 18)
                | (UInt32(values[i + 1]) << 12)
                | (UInt32(values[i + 2]) << 6)
                | UInt32(values[i + 3])
            output.append(UInt8((n >> 16) & 0xFF))
            output.append(UInt8((n >> 8) & 0xFF))
            output.append(UInt8(n & 0xFF))
            i += 4
        }

        let rem = len - i
        if rem == 2 {
            let n = (UInt32(values[i]) << 18) | (UInt32(values[i + 1]) << 12)
            output.append(UInt8((n >> 16) & 0xFF))
        } else if rem == 3 {
            let n = (UInt32(values[i]) << 18) | (UInt32(values[i + 1]) << 12) | (UInt32(values[i + 2]) << 6)
            output.append(UInt8((n >> 16) & 0xFF))
            output.append(UInt8((n >> 8) & 0xFF))
        }

        return output
    }
}

/// Offline Ed25519 verifier for `SUNDECK1.<payload_b64>.<sig_b64>` matching `license.schema.json`.
public final class Ed25519LicenseVerifier: @unchecked Sendable {
    public static let keyPrefix = "SUNDECK1"

    /// Replaceable 32-byte production Ed25519 public key placeholder (private key is NEVER stored in repo).
    public static let defaultPublicKeyHex = "8237eb4fe6a19199566fe8767f6893cd9b86fe843b5a76c94c90074bac641773"

    public static let defaultPublicKeyRaw: Data = dataFromHex(defaultPublicKeyHex)!

    private let publicKey: Curve25519.Signing.PublicKey
    private let now: @Sendable () -> Date

    public init(
        publicKeyRaw: Data = Ed25519LicenseVerifier.defaultPublicKeyRaw,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyRaw)
        self.now = now
    }

    public func verify(_ rawKey: String) -> LicenseValidationState {
        let parts = rawKey.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return .malformed("License key must contain exactly 3 dot-separated segments.")
        }

        let prefix = String(parts[0])
        let payloadB64 = String(parts[1])
        let sigB64 = String(parts[2])

        guard prefix == Self.keyPrefix else {
            return .malformed("Unsupported license prefix '\(prefix)'.")
        }
        guard !payloadB64.isEmpty else {
            return .malformed("Empty license payload segment.")
        }
        guard sigB64.count == 86 else {
            return .malformed("Signature segment must be 86 unpadded Base64URL characters.")
        }

        guard let sigData = Base64URLCodec.decodeUnpadded(sigB64), sigData.count == 64 else {
            return .malformed("Invalid Base64URL encoding in signature segment.")
        }

        guard let payloadData = Base64URLCodec.decodeUnpadded(payloadB64) else {
            return .malformed("Invalid Base64URL encoding in payload segment.")
        }

        let signedMessage = Data("\(Self.keyPrefix).\(payloadB64)".utf8)
        guard publicKey.isValidSignature(sigData, for: signedMessage) else {
            return .invalidSignature
        }

        let payload: LicensePayload
        do {
            payload = try decodeAndValidatePayload(from: payloadData)
        } catch let err as LicenseSchemaError {
            return .malformed(err.message)
        } catch {
            return .malformed("Malformed license payload JSON.")
        }

        if let expiresAt = payload.expiresAt {
            let nowEpoch = Int64(now().timeIntervalSince1970)
            if nowEpoch >= expiresAt {
                return .expired(payload)
            }
        }

        return .valid(payload)
    }

    public static func isValidLicenseKeySyntax(_ rawKey: String) -> Bool {
        let parts = rawKey.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == keyPrefix,
              !parts[1].isEmpty,
              parts[2].count == 86 else {
            return false
        }
        return isBase64URLChars(parts[1]) && isBase64URLChars(parts[2])
    }

    private static func isBase64URLChars(_ slice: Substring) -> Bool {
        slice.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 45
                || v == 95
        }
    }

    private func decodeAndValidatePayload(from data: Data) throws -> LicensePayload {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw LicenseSchemaError("Payload is not valid JSON.")
        }

        guard let dict = obj as? [String: Any] else {
            throw LicenseSchemaError("Payload must be a JSON object.")
        }

        let requiredKeys: Set<String> = [
            "license_id", "tier", "issued_at", "expires_at", "max_mac_hosts", "max_controllers"
        ]
        let allowedKeys = requiredKeys.union(["holder_hash"])
        let keys = Set(dict.keys)

        let missing = requiredKeys.subtracting(keys)
        if !missing.isEmpty {
            throw LicenseSchemaError("Missing required field(s): \(missing.sorted().joined(separator: ", ")).")
        }

        let extras = keys.subtracting(allowedKeys)
        if !extras.isEmpty {
            throw LicenseSchemaError("Unexpected field(s): \(extras.sorted().joined(separator: ", ")).")
        }

        guard let licenseId = dict["license_id"] as? String, UUID(uuidString: licenseId) != nil else {
            throw LicenseSchemaError("Field 'license_id' must be a valid UUID.")
        }

        guard let tierRaw = dict["tier"] as? String, let tier = LicenseTier(rawValue: tierRaw) else {
            throw LicenseSchemaError("Field 'tier' must be 'free' or 'pro'.")
        }

        let issuedAt = try requireInt64(dict["issued_at"], field: "issued_at", min: 0)
        let expiresAt = try requireNullableInt64(dict["expires_at"], field: "expires_at", min: 0)
        let maxMacHosts = try requireInt(dict["max_mac_hosts"], field: "max_mac_hosts", min: 1)
        let maxControllers = try requireNullableInt(dict["max_controllers"], field: "max_controllers", min: 1)

        var holderHash: String?
        if let rawHolder = dict["holder_hash"] {
            guard let hashStr = rawHolder as? String, SyncValidation.isValidLowercaseSHA256(hashStr) else {
                throw LicenseSchemaError("Field 'holder_hash' must be a 64-char lowercase hex string.")
            }
            holderHash = hashStr
        }

        return LicensePayload(
            licenseId: licenseId,
            tier: tier,
            issuedAt: issuedAt,
            expiresAt: expiresAt,
            maxMacHosts: maxMacHosts,
            maxControllers: maxControllers,
            holderHash: holderHash
        )
    }

    private func requireInt64(_ raw: Any?, field: String, min: Int64) throws -> Int64 {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw LicenseSchemaError("Field '\(field)' must be an integer.")
        }
        let d = num.doubleValue
        guard d.rounded(.towardZero) == d,
              d >= Double(Int64.min),
              d <= Double(Int64.max) else {
            throw LicenseSchemaError("Field '\(field)' must be an integer.")
        }
        let val = num.int64Value
        guard val >= min else {
            throw LicenseSchemaError("Field '\(field)' must be >= \(min).")
        }
        return val
    }

    private func requireNullableInt64(_ raw: Any?, field: String, min: Int64) throws -> Int64? {
        if raw is NSNull {
            return nil
        }
        return try requireInt64(raw, field: field, min: min)
    }

    private func requireInt(_ raw: Any?, field: String, min: Int) throws -> Int {
        let val = try requireInt64(raw, field: field, min: Int64(min))
        guard val <= Int64(Int.max) else {
            throw LicenseSchemaError("Field '\(field)' exceeds Int range.")
        }
        return Int(val)
    }

    private func requireNullableInt(_ raw: Any?, field: String, min: Int) throws -> Int? {
        if raw is NSNull {
            return nil
        }
        return try requireInt(raw, field: field, min: min)
    }

    public static func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }
}

private struct LicenseSchemaError: Error {
    let message: String
    init(_ message: String) {
        self.message = message
    }
}
