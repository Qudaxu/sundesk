import Darwin
import Foundation

public struct LicenseEntitlements: Equatable, Sendable {
    public let effectiveTier: LicenseTier
    public let strictGateEnforced: Bool
    public let dynamicHiDPI: Bool
    public let uuOfficeKeymap: Bool
    public let clipboardImage: Bool
    public let fileUpload: Bool
    public let fileDownload: Bool
    public let maxControllers: Int?

    public init(
        effectiveTier: LicenseTier,
        strictGateEnforced: Bool,
        proMaxControllers: Int? = nil
    ) {
        self.effectiveTier = effectiveTier
        self.strictGateEnforced = strictGateEnforced

        let unlocked = (effectiveTier == .pro) || !strictGateEnforced
        self.dynamicHiDPI = unlocked
        self.uuOfficeKeymap = unlocked
        self.clipboardImage = unlocked
        self.fileUpload = unlocked
        self.fileDownload = unlocked
        if effectiveTier == .pro {
            self.maxControllers = proMaxControllers
        } else {
            self.maxControllers = strictGateEnforced ? 1 : nil
        }
    }

    public func toSyncCapabilities() -> SyncCapabilities {
        SyncCapabilities(
            clipboardText: true,
            clipboardImage: clipboardImage,
            fileUpload: fileUpload,
            fileDownload: fileDownload,
            remoteControl: true,
            dynamicHiDPI: dynamicHiDPI,
            uuOfficeKeymap: uuOfficeKeymap,
            maxClipboardImageBytes: SyncProtocolConstants.maxImageBlobBytes,
            maxUploadFileBytes: SyncProtocolConstants.maxUploadFileBytes,
            maxDownloadFileBytes: SyncProtocolConstants.maxDownloadFileBytes
        )
    }
}

public struct LicenseStatusSnapshot: Equatable, Sendable {
    public let validationState: LicenseValidationState
    public let entitlements: LicenseEntitlements
    public let hasStoredKey: Bool

    public var effectiveTier: LicenseTier {
        validationState.effectiveTier
    }

    public var isPro: Bool {
        validationState.isValidPro
    }

    public var payload: LicensePayload? {
        validationState.payload
    }

    public var statusSummaryText: String {
        switch validationState {
        case .unlicensed:
            return entitlements.strictGateEnforced ? "Free（基础版）" : "Free（预览模式已开启全功能）"
        case .valid(let payload):
            if payload.tier == .pro {
                return payload.isPerpetual ? "Pro（一次性买断永久授权）" : "Pro（限时授权）"
            }
            return "Free（已验证授权）"
        case .expired:
            return "授权已过期（已降级 Free）"
        case .invalidSignature:
            return "签名校验失败（已降级 Free）"
        case .malformed(let reason):
            return "授权格式无效：\(reason)"
        }
    }

    public init(
        validationState: LicenseValidationState = .unlicensed,
        entitlements: LicenseEntitlements = LicenseEntitlements(effectiveTier: .free, strictGateEnforced: false),
        hasStoredKey: Bool = false
    ) {
        self.validationState = validationState
        self.entitlements = entitlements
        self.hasStoredKey = hasStoredKey
    }
}

public enum LicenseImportResult: Equatable, Sendable {
    case activated(LicensePayload)
    case rejected(LicenseValidationState)
}

/// Persists the active `SUNDECK1...` license key in `0600` storage, exposes `LicenseEntitlements`,
/// and supplies signed license keys + capabilities to `SyncServer`.
public final class LicenseManager: @unchecked Sendable {
    public let storageURL: URL
    public let strictGateEnforced: Bool

    private let verifier: Ed25519LicenseVerifier
    private let logger: StructuredLogger?
    private let lock = NSLock()

    private var storedRawKey: String?
    private var validationState: LicenseValidationState = .unlicensed

    public var onStateChange: (@Sendable (LicenseStatusSnapshot) -> Void)?

    public static func defaultStorageURL() -> URL {
        SyncServerConfig.defaultSupportDirectoryURL()
            .appendingPathComponent("license.key", isDirectory: false)
    }

    public init(
        storageURL: URL = LicenseManager.defaultStorageURL(),
        verifier: Ed25519LicenseVerifier? = nil,
        strictGateEnforced: Bool? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        logger: StructuredLogger? = nil
    ) {
        self.storageURL = storageURL
        self.verifier = (try? verifier ?? Ed25519LicenseVerifier()) ?? (try! Ed25519LicenseVerifier())
        self.strictGateEnforced = strictGateEnforced ?? (environment["SUNDECK_ENFORCE_LICENSE"] == "1")
        self.logger = logger
        loadFromDisk()
    }

    public func currentSnapshot() -> LicenseStatusSnapshot {
        lock.lock()
        let snap = makeSnapshotLocked()
        lock.unlock()
        return snap
    }

    /// Returns the raw signed license key ONLY when the license is currently valid (not expired/tampered).
    public func activeLicenseKeyForDistribution() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard case .valid = validationState else {
            return nil
        }
        return storedRawKey
    }

    public func syncLicenseInfo() -> SyncLicenseInfo {
        lock.lock()
        let snap = makeSnapshotLocked()
        let shareableKey: String? = {
            if case .valid = validationState {
                return storedRawKey
            }
            return nil
        }()
        lock.unlock()

        return SyncLicenseInfo(
            tier: snap.effectiveTier.rawValue,
            licenseKey: shareableKey,
            capabilities: snap.entitlements.toSyncCapabilities(),
            maxControllers: snap.entitlements.maxControllers,
            strictGateEnforced: snap.entitlements.strictGateEnforced
        )
    }

    @discardableResult
    public func importKey(_ rawInput: String) -> LicenseImportResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = verifier.verify(trimmed)

        switch state {
        case .valid(let payload):
            do {
                try persistKeyAtomically(trimmed)
            } catch {
                logger?.error("license.persist_failed", "Failed to save license key: \(error.localizedDescription)")
                return .rejected(.malformed("本地保存授权文件失败：\(error.localizedDescription)"))
            }

            lock.lock()
            storedRawKey = trimmed
            validationState = state
            let snap = makeSnapshotLocked()
            lock.unlock()

            logger?.info("license.activated", "Activated offline Ed25519 license.", fields: [
                "license_id": .string(payload.licenseId),
                "tier": .string(payload.tier.rawValue),
                "perpetual": .bool(payload.isPerpetual)
            ])
            notifyStateChange(snap)
            return .activated(payload)

        case .expired, .invalidSignature, .malformed, .unlicensed:
            logger?.warn("license.import_rejected", "Rejected imported license key.", fields: [
                "license_key": .string(trimmed)
            ])
            return .rejected(state)
        }
    }

    public func clearLicense() {
        try? FileManager.default.removeItem(at: storageURL)
        lock.lock()
        storedRawKey = nil
        validationState = .unlicensed
        let snap = makeSnapshotLocked()
        lock.unlock()

        logger?.info("license.cleared", "Cleared stored offline license.")
        notifyStateChange(snap)
    }

    public func reevaluate() {
        lock.lock()
        if let raw = storedRawKey {
            validationState = verifier.verify(raw)
        } else {
            validationState = .unlicensed
        }
        let snap = makeSnapshotLocked()
        lock.unlock()
        notifyStateChange(snap)
    }

    private func loadFromDisk() {
        guard let rawData = try? Data(contentsOf: storageURL),
              let rawText = String(data: rawData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawText.isEmpty else {
            lock.lock()
            storedRawKey = nil
            validationState = .unlicensed
            lock.unlock()
            return
        }

        let state = verifier.verify(rawText)
        lock.lock()
        storedRawKey = rawText
        validationState = state
        lock.unlock()

        switch state {
        case .valid(let payload):
            logger?.info("license.loaded", "Loaded valid offline license from disk.", fields: [
                "license_id": .string(payload.licenseId),
                "tier": .string(payload.tier.rawValue)
            ])
        case .expired, .invalidSignature, .malformed, .unlicensed:
            logger?.warn("license.loaded_downgraded", "Stored license failed validation; downgraded to Free.")
        }
    }

    private func persistKeyAtomically(_ rawKey: String) throws {
        let dir = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = Data((rawKey + "\n").utf8)
        let tempURL = dir.appendingPathComponent(".license.key.\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: tempURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
        if Darwin.rename(tempURL.path, storageURL.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }

    private func makeSnapshotLocked() -> LicenseStatusSnapshot {
        let tier = validationState.effectiveTier
        let proMax = validationState.payload?.maxControllers
        let entitlements = LicenseEntitlements(
            effectiveTier: tier,
            strictGateEnforced: strictGateEnforced,
            proMaxControllers: proMax
        )
        return LicenseStatusSnapshot(
            validationState: validationState,
            entitlements: entitlements,
            hasStoredKey: storedRawKey != nil
        )
    }

    private func notifyStateChange(_ snapshot: LicenseStatusSnapshot) {
        let callback = onStateChange
        DispatchQueue.main.async {
            callback?(snapshot)
        }
    }
}
