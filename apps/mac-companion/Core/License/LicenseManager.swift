import Darwin
import Foundation
import Security

public enum TrialState: Equatable, Sendable {
    public static let trialDurationDays = 7
    public static let reminderStartDay = 5
    public static let secondsPerDay: TimeInterval = 86_400

    case active(daysRemaining: Int, firstLaunchAt: Date)
    case reminder(daysRemaining: Int, firstLaunchAt: Date)
    case expired(firstLaunchAt: Date)
    case licensed

    public var isFullAccessUnlocked: Bool {
        switch self {
        case .active, .reminder, .licensed:
            return true
        case .expired:
            return false
        }
    }

    public var isTrialReminder: Bool {
        if case .reminder = self { return true }
        return false
    }

    public var isExpired: Bool {
        if case .expired = self { return true }
        return false
    }

    public var isLicensed: Bool {
        if case .licensed = self { return true }
        return false
    }

    public var daysRemaining: Int? {
        switch self {
        case .active(let days, _), .reminder(let days, _):
            return days
        case .expired:
            return 0
        case .licensed:
            return nil
        }
    }

    public var firstLaunchAt: Date? {
        switch self {
        case .active(_, let date), .reminder(_, let date), .expired(let date):
            return date
        case .licensed:
            return nil
        }
    }

    public static func evaluate(firstLaunchAt: Date, now: Date) -> TrialState {
        let elapsed = max(0, now.timeIntervalSince(firstLaunchAt))
        if elapsed >= Double(trialDurationDays) * secondsPerDay {
            return .expired(firstLaunchAt: firstLaunchAt)
        }
        let elapsedDays = Int(floor(elapsed / secondsPerDay))
        let remaining = max(1, trialDurationDays - elapsedDays)
        if elapsedDays < (reminderStartDay - 1) {
            return .active(daysRemaining: remaining, firstLaunchAt: firstLaunchAt)
        }
        return .reminder(daysRemaining: remaining, firstLaunchAt: firstLaunchAt)
    }
}

public protocol TrialAnchorStore: Sendable {
    func readTimestamp() -> Int64?
    func writeTimestamp(_ epochSeconds: Int64)
}

public final class InMemoryTrialAnchorStore: TrialAnchorStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int64?

    public init(initialTimestamp: Int64? = nil) {
        self.stored = initialTimestamp
    }

    public func readTimestamp() -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    public func writeTimestamp(_ epochSeconds: Int64) {
        lock.lock()
        stored = epochSeconds
        lock.unlock()
    }
}

public final class UserDefaultsTrialAnchorStore: TrialAnchorStore, @unchecked Sendable {
    public static let defaultKey = "com.sundeck.trial.firstLaunchEpoch"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsTrialAnchorStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func readTimestamp() -> Int64? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.double(forKey: key)
        guard value > 0 else { return nil }
        return Int64(value)
    }

    public func writeTimestamp(_ epochSeconds: Int64) {
        defaults.set(Double(epochSeconds), forKey: key)
    }
}

public final class KeychainTrialAnchorStore: TrialAnchorStore, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(
        service: String = "com.sundeck.mac-companion.trial",
        account: String = "first-launch-epoch"
    ) {
        self.service = service
        self.account = account
    }

    public func readTimestamp() -> Int64? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let value = Int64(str),
              value > 0 else {
            return nil
        }
        return value
    }

    public func writeTimestamp(_ epochSeconds: Int64) {
        let data = Data(String(epochSeconds).utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
}

internal final class DualAnchorTrialTracker: @unchecked Sendable {
    private let primary: TrialAnchorStore
    private let secondary: TrialAnchorStore
    private let lock = NSLock()
    private var cachedEpoch: Int64?

    init(primary: TrialAnchorStore, secondary: TrialAnchorStore) {
        self.primary = primary
        self.secondary = secondary
    }

    func resolveFirstLaunchDate(now: Date) -> Date {
        lock.lock()
        defer { lock.unlock() }

        let k = primary.readTimestamp()
        let d = secondary.readTimestamp()
        let resolved: Int64

        switch (k, d) {
        case (.some(let kv), .some(let dv)):
            resolved = min(kv, dv)
            if kv > resolved { primary.writeTimestamp(resolved) }
            if dv > resolved { secondary.writeTimestamp(resolved) }
        case (.some(let kv), .none):
            resolved = kv
            secondary.writeTimestamp(resolved)
        case (.none, .some(let dv)):
            resolved = dv
            primary.writeTimestamp(resolved)
        case (.none, .none):
            let baseline = cachedEpoch ?? max(1, Int64(now.timeIntervalSince1970))
            resolved = baseline
            primary.writeTimestamp(resolved)
            secondary.writeTimestamp(resolved)
        }

        cachedEpoch = resolved
        return Date(timeIntervalSince1970: TimeInterval(resolved))
    }
}

public struct LicenseEntitlements: Equatable, Sendable {
    public let effectiveTier: LicenseTier
    public let strictGateEnforced: Bool
    public let virtualDisplayEnabled: Bool
    public let keymapEnabled: Bool
    public let syncServiceEnabled: Bool
    public let isFullAccessUnlocked: Bool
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
        self.virtualDisplayEnabled = unlocked
        self.keymapEnabled = unlocked
        self.syncServiceEnabled = unlocked
        self.isFullAccessUnlocked = unlocked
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

    public init(
        effectiveTier: LicenseTier,
        trialState: TrialState,
        forceStrictGate: Bool,
        proMaxControllers: Int? = nil
    ) {
        self.effectiveTier = effectiveTier
        if effectiveTier == .pro {
            self.strictGateEnforced = false
            self.virtualDisplayEnabled = true
            self.keymapEnabled = true
            self.syncServiceEnabled = true
            self.isFullAccessUnlocked = true
            self.dynamicHiDPI = true
            self.uuOfficeKeymap = true
            self.clipboardImage = true
            self.fileUpload = true
            self.fileDownload = true
            self.maxControllers = proMaxControllers
        } else if forceStrictGate || trialState.isExpired {
            self.strictGateEnforced = true
            self.virtualDisplayEnabled = false
            self.keymapEnabled = false
            self.syncServiceEnabled = false
            self.isFullAccessUnlocked = false
            self.dynamicHiDPI = false
            self.uuOfficeKeymap = false
            self.clipboardImage = false
            self.fileUpload = false
            self.fileDownload = false
            self.maxControllers = 1
        } else {
            self.strictGateEnforced = false
            self.virtualDisplayEnabled = true
            self.keymapEnabled = true
            self.syncServiceEnabled = true
            self.isFullAccessUnlocked = true
            self.dynamicHiDPI = true
            self.uuOfficeKeymap = true
            self.clipboardImage = true
            self.fileUpload = true
            self.fileDownload = true
            self.maxControllers = nil
        }
    }

    public func toSyncCapabilities() -> SyncCapabilities {
        SyncCapabilities(
            clipboardText: isFullAccessUnlocked,
            clipboardImage: clipboardImage,
            fileUpload: fileUpload,
            fileDownload: fileDownload,
            remoteControl: isFullAccessUnlocked,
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
    public let trialState: TrialState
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
        case .valid(let payload):
            if payload.tier == .pro {
                return payload.isPerpetual
                    ? SunDeckL10n.t("Lifetime offline license active", zh: "永久离线授权已激活")
                    : SunDeckL10n.t("Time-limited offline license active", zh: "限时离线授权已激活")
            }
            return trialSummaryText
        case .expired:
            return SunDeckL10n.t(
                "Offline license expired (activate a lifetime license key to continue)",
                zh: "离线授权已过期（请重新激活永久授权码）"
            )
        case .invalidSignature:
            return SunDeckL10n.t(
                "Invalid signature (\(trialSummaryText))",
                zh: "签名校验失败（\(trialSummaryText)）"
            )
        case .malformed(let reason):
            return SunDeckL10n.t(
                "Invalid license format: \(reason)",
                zh: "授权格式无效：\(reason)"
            )
        case .unlicensed:
            return trialSummaryText
        }
    }

    private var trialSummaryText: String {
        switch trialState {
        case .licensed:
            return SunDeckL10n.t("Lifetime offline license active", zh: "永久离线授权已激活")
        case .active(let daysRemaining, _):
            return SunDeckL10n.t(
                "7-day full trial active (\(daysRemaining)d left)",
                zh: "7 天全功能试用中（剩余 \(daysRemaining) 天）"
            )
        case .reminder(let daysRemaining, _):
            return SunDeckL10n.t(
                "Trial ending soon (\(daysRemaining)d left)",
                zh: "试用即将到期（剩余 \(daysRemaining) 天）"
            )
        case .expired:
            return SunDeckL10n.t(
                "7-day trial ended · Active features paused (unlock lifetime or restore Sunshine backup anytime)",
                zh: "7 天试用已结束 · 活跃功能已暂停（可随时激活永久码或还原 Sunshine 配置）"
            )
        }
    }

    public init(
        validationState: LicenseValidationState = .unlicensed,
        trialState: TrialState = .active(daysRemaining: TrialState.trialDurationDays, firstLaunchAt: Date()),
        entitlements: LicenseEntitlements = LicenseEntitlements(effectiveTier: .free, strictGateEnforced: false),
        hasStoredKey: Bool = false
    ) {
        self.validationState = validationState
        self.trialState = trialState
        self.entitlements = entitlements
        self.hasStoredKey = hasStoredKey
    }
}

public enum LicenseImportResult: Equatable, Sendable {
    case storageFailed
    case activated(LicensePayload)
    case rejected(LicenseValidationState)
}

/// Persists the active `SUNDECK1...` license key in `0600` storage, exposes `LicenseEntitlements`,
/// and supplies only entitlement snapshots to `SyncServer`.
public final class LicenseManager: @unchecked Sendable {
    public let storageURL: URL
    public let strictGateEnforced: Bool

    private let verifier: Ed25519LicenseVerifier
    private let trialTracker: DualAnchorTrialTracker
    private let now: @Sendable () -> Date
    private let logger: StructuredLogger?
    private let lock = NSLock()

    private var storedRawKey: String?
    private var validationState: LicenseValidationState = .unlicensed

    public var onStateChange: (@Sendable (LicenseStatusSnapshot) -> Void)?

    public static func defaultStorageURL() -> URL {
        SyncServerConfig.defaultSupportDirectoryURL()
            .appendingPathComponent("license.key", isDirectory: false)
    }

    private static func isRunningUnderTests(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }

    public init(
        storageURL: URL = LicenseManager.defaultStorageURL(),
        verifier: Ed25519LicenseVerifier? = nil,
        strictGateEnforced: Bool? = nil,
        trialKeychainStore: TrialAnchorStore? = nil,
        trialDefaultsStore: TrialAnchorStore? = nil,
        now: (@Sendable () -> Date)? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        logger: StructuredLogger? = nil
    ) {
        self.storageURL = storageURL
        let resolvedNow: @Sendable () -> Date = now ?? { Date() }
        self.now = resolvedNow
        self.verifier = (try? verifier ?? Ed25519LicenseVerifier(now: resolvedNow))
            ?? (try! Ed25519LicenseVerifier(now: resolvedNow))
        self.strictGateEnforced = strictGateEnforced ?? (environment["SUNDECK_ENFORCE_LICENSE"] == "1")
        let useTestMemoryStores = (trialKeychainStore == nil && trialDefaultsStore == nil
            && Self.isRunningUnderTests(environment: environment))
        let primaryStore = trialKeychainStore
            ?? (useTestMemoryStores ? InMemoryTrialAnchorStore() : KeychainTrialAnchorStore())
        let secondaryStore = trialDefaultsStore
            ?? (useTestMemoryStores ? InMemoryTrialAnchorStore() : UserDefaultsTrialAnchorStore())
        self.trialTracker = DualAnchorTrialTracker(primary: primaryStore, secondary: secondaryStore)
        self.logger = logger
        _ = self.trialTracker.resolveFirstLaunchDate(now: resolvedNow())
        loadFromDisk()
    }

    public func currentSnapshot() -> LicenseStatusSnapshot {
        lock.lock()
        let snap = makeSnapshotLocked()
        lock.unlock()
        return snap
    }

    public func syncLicenseInfo() -> SyncLicenseInfo {
        lock.lock()
        let snap = makeSnapshotLocked()
        lock.unlock()

        return SyncLicenseInfo(
            tier: snap.isPro ? "pro" : (snap.trialState.isExpired ? "expired" : "trial"),
            trialDaysRemaining: snap.trialState.daysRemaining ?? 0,
            trialExpiresAt: snap.trialState.firstLaunchAt.map {
                Int64($0.timeIntervalSince1970 + Double(TrialState.trialDurationDays) * TrialState.secondsPerDay)
            },
            capabilities: snap.entitlements.toSyncCapabilities(),
            maxControllers: snap.entitlements.maxControllers,
            strictGateEnforced: snap.entitlements.strictGateEnforced
        )
    }

    @discardableResult
    public func importKey(_ rawInput: String) -> LicenseImportResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // Import, clear and read share a single commit order, including the rename.
        lock.lock()
        defer { lock.unlock() }
        let state = verifier.verify(trimmed)
        switch state {
        case .valid(let payload):
            guard payload.tier == .pro, payload.issuedAt <= Int64(now().timeIntervalSince1970) else {
                return .rejected(.malformed("A current Host Pro license is required."))
            }
            if case .valid(let current) = validationState, current.tier == .pro {
                if storedRawKey == trimmed { return .activated(current) }
                if (payload.expiresAt ?? .max) < (current.expiresAt ?? .max)
                    || (payload.maxControllers ?? .max) < (current.maxControllers ?? .max) {
                    return .rejected(.malformed("Cannot downgrade the active license."))
                }
            }
            do {
                try persistKeyAtomically(trimmed)
            } catch {
                logger?.error("license.persist_failed", "Could not save the license file.")
                return .storageFailed
            }

            storedRawKey = trimmed
            validationState = state
            let snap = makeSnapshotLocked()
            logger?.info("license.activated", "Activated offline Ed25519 license.", fields: [
                "license_id": .string(payload.licenseId),
                "tier": .string(payload.tier.rawValue),
                "perpetual": .bool(payload.isPerpetual)
            ])
            notifyStateChange(snap)
            return .activated(payload)

        case .expired, .invalidSignature, .malformed, .unlicensed:
            logger?.warn("license.import_rejected", "Rejected imported license key.")
            return .rejected(state)
        }
    }

    public func clearLicense() {
        lock.lock()
        try? FileManager.default.removeItem(at: storageURL)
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
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try data.write(to: tempURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
        if Darwin.rename(tempURL.path, storageURL.path) != 0 {
            let err = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }

    private func makeSnapshotLocked() -> LicenseStatusSnapshot {
        if case .valid(let payload) = validationState, let expiry = payload.expiresAt,
           Int64(now().timeIntervalSince1970) >= expiry {
            validationState = .expired(payload)
        }
        let tier = validationState.effectiveTier
        let proMax = validationState.payload?.maxControllers
        let currentNow = now()
        let firstLaunch = trialTracker.resolveFirstLaunchDate(now: currentNow)
        let trialState: TrialState = validationState.isValidPro
            ? .licensed
            : TrialState.evaluate(firstLaunchAt: firstLaunch, now: currentNow)
        let entitlements = LicenseEntitlements(
            effectiveTier: tier,
            trialState: trialState,
            forceStrictGate: strictGateEnforced,
            proMaxControllers: proMax
        )
        return LicenseStatusSnapshot(
            validationState: validationState,
            trialState: trialState,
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
