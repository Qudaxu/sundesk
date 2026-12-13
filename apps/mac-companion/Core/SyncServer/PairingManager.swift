import CryptoKit
import Foundation
import Security

public enum TokenAuthResult: Sendable {
    case authorized(PairedClientSummary)
    case error(IPCErrorResponse)
}

private struct StoredPairedClient: Codable, Equatable {
    let clientId: String
    let clientName: String
    let clientOS: ClientOS
    let tokenHashSHA256: String
    let pairedAt: Int64
    var lastSeenAt: Int64

    enum CodingKeys: String, CodingKey {
        case clientId = "client_id"
        case clientName = "client_name"
        case clientOS = "client_os"
        case tokenHashSHA256 = "token_hash_sha256"
        case pairedAt = "paired_at"
        case lastSeenAt = "last_seen_at"
    }

    var summary: PairedClientSummary {
        PairedClientSummary(
            id: clientId,
            clientName: clientName,
            clientOS: clientOS,
            pairedAt: pairedAt,
            lastSeenAt: lastSeenAt
        )
    }
}

private struct PersistedPairingStore: Codable {
    var clients: [StoredPairedClient]
    var revokedTokenHashes: [String]
}

public final class PairingManager: @unchecked Sendable {
    private let lock = NSLock()
    private let storageURL: URL
    private let serverId: String
    private let serverName: String
    private let certSHA256: String
    private let logger: StructuredLogger?
    private let now: () -> Date
    private let licenseInfoProvider: (@Sendable () -> SyncLicenseInfo)?
    private let remoteAccessIntentProvider: (@Sendable () -> Bool)?

    private var activePin: String?
    private var pinExpiresAt: Date?
    private var pinFailedAttempts = 0
    private var ipFailedAttempts: [String: Int] = [:]
    private var lockedUntil: Date?

    private var clientsByTokenHash: [String: StoredPairedClient] = [:]
    private var revokedHashes: Set<String> = []

    public var onClientRevoked: ((String) -> Void)?

    public static func defaultStorageURL() -> URL {
        SyncServerConfig.defaultSupportDirectoryURL()
            .appendingPathComponent("paired_clients.json", isDirectory: false)
    }

    public init(
        storageURL: URL = PairingManager.defaultStorageURL(),
        serverId: String,
        serverName: String = Host.current().localizedName ?? "SunDeck-Mac",
        certSHA256: String,
        logger: StructuredLogger? = nil,
        now: @escaping () -> Date = { Date() },
        licenseInfoProvider: (@Sendable () -> SyncLicenseInfo)? = nil,
        remoteAccessIntentProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.storageURL = storageURL
        self.serverId = serverId
        self.serverName = serverName.isEmpty ? "SunDeck-Mac" : String(serverName.prefix(128))
        self.certSHA256 = certSHA256
        self.logger = logger
        self.now = now
        self.licenseInfoProvider = licenseInfoProvider
        self.remoteAccessIntentProvider = remoteAccessIntentProvider
        loadFromDisk()
    }

    @discardableResult
    public func generatePin() -> (pin: String, expiresAt: Date) {
        lock.lock()
        defer { lock.unlock() }

        let pin = Self.randomSixDigitPin()
        let current = now()
        let expires = current.addingTimeInterval(SyncProtocolConstants.pinTTLSeconds)
        activePin = pin
        pinExpiresAt = expires
        pinFailedAttempts = 0
        lockedUntil = nil
        ipFailedAttempts.removeAll()

        logger?.info("sync.pin_generated", "Generated new 6-digit pairing PIN.", fields: [
            "ttl_seconds": .int(Int(SyncProtocolConstants.pinTTLSeconds))
        ])
        return (pin, expires)
    }

    public func currentPinState() -> (pin: String?, expiresAt: Date?, lockedUntil: Date?) {
        lock.lock()
        defer { lock.unlock() }

        let current = now()
        if let exp = pinExpiresAt, current >= exp {
            activePin = nil
            pinExpiresAt = nil
        }
        if let lockEnd = lockedUntil, current >= lockEnd {
            lockedUntil = nil
        }
        return (activePin, pinExpiresAt, lockedUntil)
    }

    public func pairedClients() -> [PairedClientSummary] {
        lock.lock()
        defer { lock.unlock() }
        return clientsByTokenHash.values
            .map(\.summary)
            .sorted { $0.pairedAt > $1.pairedAt }
    }

    func fileSharingRevisions() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        var revisions: [String: String] = [:]
        for client in clientsByTokenHash.values {
            revisions[client.clientId.lowercased()] = Self.fileSharingRevision(tokenHash: client.tokenHashSHA256)
        }
        return revisions
    }

    func withCurrentFileGrant<T>(_ grant: SharedFolderAccess.Grant, _ operation: () throws -> T) throws -> T {
        try lock.withLock {
            guard clientsByTokenHash.values.contains(where: {
                $0.clientId.caseInsensitiveCompare(grant.clientId) == .orderedSame &&
                Self.fileSharingRevision(tokenHash: $0.tokenHashSHA256) == grant.pairingRevision
            }) else { throw SharedFolderAccessError.forbidden }
            return try operation()
        }
    }

    static func fileSharingRevision(authorizationHeader: String?) -> String? {
        guard let header = authorizationHeader else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else { return nil }
        return fileSharingRevision(tokenHash: sha256Hex(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func fileSharingRevision(tokenHash: String) -> String {
        sha256Hex("SunDeck shared folder grant " + tokenHash)
    }

    public func pair(
        request: PairRequest,
        remoteIP: String
    ) -> Result<PairResponse, IPCErrorResponse> {
        lock.lock()
        defer { lock.unlock() }

        let current = now()
        if let lockEnd = lockedUntil {
            if current < lockEnd {
                let remaining = max(1, Int(ceil(lockEnd.timeIntervalSince(current))))
                return .failure(IPCErrorResponse(
                    code: .authRateLimited,
                    message: "Pairing temporarily locked due to too many failed attempts.",
                    retryable: true,
                    details: ["retry_after_seconds": .int(remaining)]
                ))
            } else {
                lockedUntil = nil
                ipFailedAttempts.removeAll()
            }
        }

        guard let expectedPin = activePin, let expires = pinExpiresAt else {
            return .failure(IPCErrorResponse(
                code: .authPinExpired,
                message: "No active pairing PIN. Refresh PIN on Mac.",
                retryable: true
            ))
        }

        if current >= expires {
            activePin = nil
            pinExpiresAt = nil
            return .failure(IPCErrorResponse(
                code: .authPinExpired,
                message: "Pairing PIN has expired. Refresh PIN on Mac.",
                retryable: true
            ))
        }

        guard Self.constantTimeEquals(request.pin, expectedPin) else {
            pinFailedAttempts += 1
            let ipAttempts = (ipFailedAttempts[remoteIP] ?? 0) + 1
            ipFailedAttempts[remoteIP] = ipAttempts

            let maxObserved = max(pinFailedAttempts, ipAttempts)
            if maxObserved >= SyncProtocolConstants.maxPinAttempts {
                activePin = nil
                pinExpiresAt = nil
                pinFailedAttempts = 0
                ipFailedAttempts.removeAll()
                lockedUntil = current.addingTimeInterval(SyncProtocolConstants.rateLimitLockoutSeconds)
                logger?.warn("sync.pair_rate_limited", "Pairing locked after repeated invalid PIN attempts.", fields: [
                    "remote_ip": .string(remoteIP)
                ])
                return .failure(IPCErrorResponse(
                    code: .authRateLimited,
                    message: "Too many failed pairing attempts. PIN invalidated and locked for 60 seconds.",
                    retryable: true,
                    details: ["retry_after_seconds": .int(Int(SyncProtocolConstants.rateLimitLockoutSeconds))]
                ))
            }

            let remainingAttempts = SyncProtocolConstants.maxPinAttempts - maxObserved
            logger?.warn("sync.pair_invalid_pin", "Rejected pairing attempt with invalid PIN.", fields: [
                "remote_ip": .string(remoteIP),
                "remaining_attempts": .int(remainingAttempts)
            ])
            return .failure(IPCErrorResponse(
                code: .authPinInvalid,
                message: "Invalid pairing PIN.",
                retryable: true,
                details: ["remaining_attempts": .int(remainingAttempts)]
            ))
        }

        let licenseInfo = licenseInfoProvider?() ?? SyncLicenseInfo(
            tier: "trial",
            capabilities: SyncCapabilities(),
            maxControllers: nil
        )

        if let maxControllers = licenseInfo.maxControllers {
            let distinctOtherClients = Set(clientsByTokenHash.values.map { $0.clientId.lowercased() })
                .subtracting([request.clientId.lowercased()])
            if distinctOtherClients.count >= maxControllers {
                logger?.warn("sync.pair_controller_limit", "Rejected pairing due to license max_controllers limit.", fields: [
                    "max_controllers": .int(maxControllers)
                ])
                return .failure(IPCErrorResponse(
                    code: .licenseProRequired,
                    message: "Controller limit (\(maxControllers)) reached under current license tier. Revoke an existing device or upgrade to Pro.",
                    retryable: false
                ))
            }
        }

        // Single-use PIN consumed immediately on success.
        activePin = nil
        pinExpiresAt = nil
        pinFailedAttempts = 0
        ipFailedAttempts.removeAll()
        lockedUntil = nil

        let rawToken = Self.randomTokenHex(byteCount: 32)
        let tokenHash = Self.sha256Hex(rawToken)
        let epochNow = Int64(current.timeIntervalSince1970)

        // Replace any older token belonging to the same client_id.
        let existingKeys = clientsByTokenHash
            .filter { $0.value.clientId.caseInsensitiveCompare(request.clientId) == .orderedSame }
            .map(\.key)
        for oldHash in existingKeys {
            clientsByTokenHash.removeValue(forKey: oldHash)
            revokedHashes.insert(oldHash)
        }

        let record = StoredPairedClient(
            clientId: request.clientId,
            clientName: request.clientName,
            clientOS: request.clientOS,
            tokenHashSHA256: tokenHash,
            pairedAt: epochNow,
            lastSeenAt: epochNow
        )
        clientsByTokenHash[tokenHash] = record
        persistToDiskLocked()

        logger?.info("sync.pair_succeeded", "Paired new client device.", fields: [
            "client_id": .string(request.clientId),
            "client_os": .string(request.clientOS.rawValue)
        ])

        return .success(PairResponse(
            token: rawToken,
            serverId: serverId,
            serverName: serverName,
            certSHA256: certSHA256,
            license: licenseInfo,
            networkProfile: NetworkAddressDiscovery.buildNetworkProfile(
                remoteAccessIntent: remoteAccessIntentProvider?()
            )
        ))
    }

    public func authenticate(authorizationHeader: String?) -> TokenAuthResult {
        guard let header = authorizationHeader, !header.isEmpty else {
            return .error(IPCErrorResponse(
                code: .authTokenMissing,
                message: "Missing Authorization Bearer header."
            ))
        }

        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2,
              parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else {
            return .error(IPCErrorResponse(
                code: .authTokenInvalid,
                message: "Malformed Authorization header."
            ))
        }

        let rawToken = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawToken.count >= 43, rawToken.count <= 128 else {
            return .error(IPCErrorResponse(
                code: .authTokenInvalid,
                message: "Bearer token format is invalid."
            ))
        }

        let hash = Self.sha256Hex(rawToken)

        lock.lock()
        defer { lock.unlock() }

        if revokedHashes.contains(hash) {
            return .error(IPCErrorResponse(
                code: .authTokenRevoked,
                message: "Bearer token has been revoked."
            ))
        }
        guard var client = clientsByTokenHash[hash] else {
            return .error(IPCErrorResponse(
                code: .authTokenInvalid,
                message: "Unknown Bearer token."
            ))
        }

        client.lastSeenAt = Int64(now().timeIntervalSince1970)
        clientsByTokenHash[hash] = client
        return .authorized(client.summary)
    }

    @discardableResult
    public func revokeByAuthorizationHeader(_ header: String?) -> Bool {
        guard let header, !header.isEmpty else { return false }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2,
              parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else {
            return false
        }
        let hash = Self.sha256Hex(String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines))

        var revokedClientId: String?
        lock.lock()
        if let removed = clientsByTokenHash.removeValue(forKey: hash) {
            revokedHashes.insert(hash)
            revokedClientId = removed.clientId
            persistToDiskLocked()
        }
        lock.unlock()

        if let revokedClientId {
            logger?.info("sync.client_revoked", "Client revoked its own pairing token.", fields: [
                "client_id": .string(revokedClientId)
            ])
            onClientRevoked?(revokedClientId)
            return true
        }
        return false
    }

    @discardableResult
    public func revoke(clientId: String) -> Bool {
        var didRevoke = false
        lock.lock()
        let matchingHashes = clientsByTokenHash
            .filter { $0.value.clientId.caseInsensitiveCompare(clientId) == .orderedSame }
            .map(\.key)
        for hash in matchingHashes {
            clientsByTokenHash.removeValue(forKey: hash)
            revokedHashes.insert(hash)
            didRevoke = true
        }
        if didRevoke {
            persistToDiskLocked()
        }
        lock.unlock()

        if didRevoke {
            logger?.info("sync.client_revoked", "Revoked paired client from Mac UI.", fields: [
                "client_id": .string(clientId)
            ])
            onClientRevoked?(clientId)
        }
        return didRevoke
    }

    // MARK: - Persistence & Helpers

    private func loadFromDisk() {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: storageURL),
              let store = try? JSONDecoder().decode(PersistedPairingStore.self, from: data) else {
            return
        }
        clientsByTokenHash = Dictionary(uniqueKeysWithValues: store.clients.map { ($0.tokenHashSHA256, $0) })
        revokedHashes = Set(store.revokedTokenHashes)
    }

    private func persistToDiskLocked() {
        let dir = storageURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let store = PersistedPairingStore(
                clients: Array(clientsByTokenHash.values),
                revokedTokenHashes: Array(revokedHashes.suffix(256))
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(store)

            let tmp = dir.appendingPathComponent(".paired_clients-\(UUID().uuidString).tmp", isDirectory: false)
            try data.write(to: tmp, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            _ = Darwin.rename(tmp.path, storageURL.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        } catch {
            logger?.error("sync.persist_clients_failed", "Failed to persist paired clients: \(error.localizedDescription)")
        }
    }

    public static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomSixDigitPin() -> String {
        var digits = ""
        digits.reserveCapacity(6)
        while digits.count < 6 {
            var byte: UInt8 = 0
            _ = SecRandomCopyBytes(kSecRandomDefault, 1, &byte)
            // Unbiased rejection sampling for 0...249 (25 * 10)
            if byte < 250 {
                digits.append(String(byte % 10))
            }
        }
        return digits
    }

    private static func randomTokenHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }
}
