import CryptoKit
import XCTest
@testable import SunDeckCore

final class LicenseVerifierTests: XCTestCase {
    // RFC 8032 Test Vector 1 public key (paired only with test vector fixture; never used in production).
    private static let testPublicKeyHex = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"

    // Shared cross-platform vectors (identical strings verified by Windows Catch2 + libsodium).
    private static let v1PerpetualPro =
        "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiIxMTExMTExMS0xMTExLTQxMTEtODExMS0xMTExMTExMTExMTEiLCJtYXhfY29udHJvbGxlcnMiOm51bGwsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.qELK7FdL7aG0DcTlj9lnVwUfPn0wv6DXNPG83-gUCLZ4jS95USmDvnwRkj6vr3rLKcjfHmZn-2ZrJQTzJFdJCw"
    private static let v2TimedPro =
        "SUNDECK1.eyJleHBpcmVzX2F0IjoyMDAwMDAwMDAwLCJob2xkZXJfaGFzaCI6ImFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWEiLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiIyMjIyMjIyMi0yMjIyLTQyMjItODIyMi0yMjIyMjIyMjIyMjIiLCJtYXhfY29udHJvbGxlcnMiOjUsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.jSZmowzfhbhTK0sZblMEPJYW0wV-9aQfliI205uRrB_hw-ka_KTbAwxeKh6u6Pt0GXy6GZA2io_mxTF5Smm8CQ"
    private static let v3ExpiredPro =
        "SUNDECK1.eyJleHBpcmVzX2F0IjoxNzAwMDAwMDAwLCJpc3N1ZWRfYXQiOjE2OTAwMDAwMDAsImxpY2Vuc2VfaWQiOiIzMzMzMzMzMy0zMzMzLTQzMzMtODMzMy0zMzMzMzMzMzMzMzMiLCJtYXhfY29udHJvbGxlcnMiOm51bGwsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.HUbWmQIxfsg5dchakdONNoLAK9QM-nfMpwQwrt3jl_Iisz90dUqRsuxUiNPyNbgKzxQE91NbkNgom1Sa8volAw"
    private static let v4ValidFree =
        "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiI0NDQ0NDQ0NC00NDQ0LTQ0NDQtODQ0NC00NDQ0NDQ0NDQ0NDQiLCJtYXhfY29udHJvbGxlcnMiOjEsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJmcmVlIn0.5nzvw94p6HlKUyfPCST7eZCCKwePERshlckMELDBKPWtx8DEfBZPgxqqkM3z5_YRaCFpFhThJvA9OI3Q3q76Dw"

    // Shared V7 pre-signed schema-violation vectors (valid Ed25519 signature over invalid payload).
    private static let v7SignedInvalidJSON =
        "SUNDECK1.e25vdC12YWxpZC1qc29u.aZ8dFJVTMRThggfrUuape7-bEoAbJUbms1E7s8N8QFl3eKFFVjFlZ0md7nYXM1yHcsSzFtfDL3lCHRgFtYYlBQ"
    private static let v7SignedMissingLicenseId =
        "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsIm1heF9jb250cm9sbGVycyI6bnVsbCwibWF4X21hY19ob3N0cyI6MSwidGllciI6InBybyJ9.RRqtf9cZ3DoB7Hf2lw5rOpgqJc1uj5BD3KNpEeFyKm-w8vngo20BMqrhWOYPSpA47lvfc6ztwthRpxpdZfNzBQ"
    private static let v7SignedExtraField =
        "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJleHRyYV9maWVsZCI6MSwiaXNzdWVkX2F0IjoxNzMyNTAwMDAwLCJsaWNlbnNlX2lkIjoiMTExMTExMTEtMTExMS00MTExLTgxMTEtMTExMTExMTExMTExIiwibWF4X2NvbnRyb2xsZXJzIjpudWxsLCJtYXhfbWFjX2hvc3RzIjoxLCJ0aWVyIjoicHJvIn0.vJL4RhjwV1BL0NFj_HvS8jp1NSzDoqQ-iAtsrKMHyXZAmcMn8aBcG5_e2Ecuw4klISEozZouQkYQc757v_MtDA"

    private func makeVerifier(epochNow: Int64 = 1_750_000_000) throws -> Ed25519LicenseVerifier {
        let pk = try XCTUnwrap(Ed25519LicenseVerifier.dataFromHex(Self.testPublicKeyHex))
        return try Ed25519LicenseVerifier(
            publicKeyRaw: pk,
            now: { Date(timeIntervalSince1970: TimeInterval(epochNow)) }
        )
    }

    func testSharedVectorsV1ThroughV7() throws {
        let verifier = try makeVerifier(epochNow: 1_750_000_000)

        // V1: Valid perpetual Pro (expires_at == null)
        if case .valid(let payload) = verifier.verify(Self.v1PerpetualPro) {
            XCTAssertEqual(payload.tier, .pro)
            XCTAssertNil(payload.expiresAt)
            XCTAssertTrue(payload.isPerpetual)
            XCTAssertNil(payload.maxControllers)
        } else {
            XCTFail("Expected V1 perpetual Pro to validate")
        }

        // V2: Valid timed Pro
        if case .valid(let payload) = verifier.verify(Self.v2TimedPro) {
            XCTAssertEqual(payload.tier, .pro)
            XCTAssertEqual(payload.expiresAt, 2_000_000_000)
            XCTAssertEqual(payload.maxControllers, 5)
            XCTAssertEqual(payload.holderHash, String(repeating: "a", count: 64))
        } else {
            XCTFail("Expected V2 timed Pro to validate")
        }

        // V3: Expired Pro -> downgraded to Free
        let v3State = verifier.verify(Self.v3ExpiredPro)
        if case .expired(let payload) = v3State {
            XCTAssertEqual(payload.tier, .pro)
            XCTAssertEqual(v3State.effectiveTier, .free)
            XCTAssertFalse(v3State.isValidPro)
        } else {
            XCTFail("Expected V3 to report .expired")
        }

        // V4: Valid Free key
        let v4State = verifier.verify(Self.v4ValidFree)
        if case .valid(let payload) = v4State {
            XCTAssertEqual(payload.tier, .free)
            XCTAssertEqual(v4State.effectiveTier, .free)
            XCTAssertFalse(v4State.isValidPro)
        } else {
            XCTFail("Expected V4 to validate as Free")
        }

        // V5: Tampered payload (1 char modified) -> invalidSignature
        var payloadTampered = Array(Self.v1PerpetualPro)
        let dotIdx = payloadTampered.firstIndex(of: ".")!
        let targetIdx = payloadTampered.index(dotIdx, offsetBy: 5)
        payloadTampered[targetIdx] = (payloadTampered[targetIdx] == "A") ? "B" : "A"
        XCTAssertEqual(verifier.verify(String(payloadTampered)), .invalidSignature)

        // V6: Tampered signature (1 char modified) -> invalidSignature
        var sigTampered = Array(Self.v1PerpetualPro)
        let lastIdx = sigTampered.count - 2
        sigTampered[lastIdx] = (sigTampered[lastIdx] == "A") ? "B" : "A"
        XCTAssertEqual(verifier.verify(String(sigTampered)), .invalidSignature)

        // V7: Malformed cases (syntax, 85/87-char sig, padding, non-URL base64, invalid JSON, missing required field, extra field)
        let goodPayloadB64 = Self.v1PerpetualPro.split(separator: ".")[1]
        let malformedKeys = [
            "SUNDECK2.abc." + String(repeating: "A", count: 86),
            "SUNDECK1.\(goodPayloadB64)." + String(repeating: "A", count: 85),
            "SUNDECK1.\(goodPayloadB64)." + String(repeating: "A", count: 87),
            "SUNDECK1.eyJhIjoxfQ==." + String(repeating: "A", count: 86),
            "SUNDECK1.ab+c." + String(repeating: "A", count: 86),
            "SUNDECK1.ab/c." + String(repeating: "A", count: 86),
            "not-a-license-key",
            Self.v7SignedInvalidJSON,
            Self.v7SignedMissingLicenseId,
            Self.v7SignedExtraField
        ]
        for key in malformedKeys {
            if case .malformed = verifier.verify(key) {
                // expected
            } else {
                XCTFail("Expected .malformed for \(key)")
            }
        }
    }

    func testSchemaRejectsAdditionalPropertiesAndMissingFields() throws {
        let verifier = try makeVerifier()

        if case .malformed(let msg) = verifier.verify(Self.v7SignedExtraField) {
            XCTAssertTrue(msg.contains("Unexpected"))
        } else {
            XCTFail("Expected .malformed for extra unknown field")
        }

        if case .malformed(let msg) = verifier.verify(Self.v7SignedMissingLicenseId) {
            XCTAssertTrue(msg.contains("Missing"))
        } else {
            XCTFail("Expected .malformed for missing license_id")
        }

        if case .malformed(let msg) = verifier.verify(Self.v7SignedInvalidJSON) {
            XCTAssertTrue(msg.contains("JSON"))
        } else {
            XCTFail("Expected .malformed for invalid JSON")
        }
    }

    func testEntitlementsSoftGateVsStrictGateAndSyncServerDistribution() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-lic-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let keyURL = tmpDir.appendingPathComponent("license.key")
        let verifier = try makeVerifier(epochNow: 1_750_000_000)

        // 1) Strict gate mode: Free -> restricted capabilities; Pro -> unlocked.
        let strictManager = LicenseManager(
            storageURL: keyURL,
            verifier: verifier,
            strictGateEnforced: true
        )
        let freeSnap = strictManager.currentSnapshot()
        XCTAssertEqual(freeSnap.effectiveTier, .free)
        XCTAssertFalse(freeSnap.entitlements.dynamicHiDPI)
        XCTAssertFalse(freeSnap.entitlements.uuOfficeKeymap)
        XCTAssertFalse(freeSnap.entitlements.clipboardImage)
        XCTAssertFalse(freeSnap.entitlements.fileUpload)
        XCTAssertEqual(freeSnap.entitlements.maxControllers, 1)

        // Import valid Pro key -> 0600 permissions + Pro entitlements.
        let res = strictManager.importKey("  \(Self.v1PerpetualPro)\n")
        if case .activated(let payload) = res {
            XCTAssertEqual(payload.tier, .pro)
        } else {
            XCTFail("Expected activation")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: keyURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let proSnap = strictManager.currentSnapshot()
        XCTAssertTrue(proSnap.isPro)
        XCTAssertTrue(proSnap.entitlements.dynamicHiDPI)
        XCTAssertTrue(proSnap.entitlements.uuOfficeKeymap)
        XCTAssertTrue(proSnap.entitlements.clipboardImage)
        XCTAssertTrue(proSnap.entitlements.fileUpload)
        XCTAssertNil(proSnap.entitlements.maxControllers)

        // Expired key import is rejected without overwriting valid stored Pro key.
        let expiredRes = strictManager.importKey(Self.v3ExpiredPro)
        if case .rejected(.expired) = expiredRes {
            // expected
        } else {
            XCTFail("Expected expired rejection")
        }
        XCTAssertTrue(strictManager.currentSnapshot().isPro)

        // 2) Soft-gate mode (default M4 option A): Free keeps features unlocked while reporting Free tier.
        let softManager = LicenseManager(
            storageURL: tmpDir.appendingPathComponent("soft.key"),
            verifier: verifier,
            strictGateEnforced: false
        )
        let softSnap = softManager.currentSnapshot()
        XCTAssertEqual(softSnap.effectiveTier, .free)
        XCTAssertTrue(softSnap.entitlements.dynamicHiDPI)
        XCTAssertTrue(softSnap.entitlements.uuOfficeKeymap)
        XCTAssertTrue(softSnap.entitlements.clipboardImage)
        XCTAssertTrue(softSnap.entitlements.fileUpload)
        XCTAssertNil(softSnap.entitlements.maxControllers)

        // 3) Pairing only discloses entitlements.
        let pairingManager = PairingManager(
            storageURL: tmpDir.appendingPathComponent("paired.json"),
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7",
            certSHA256: String(repeating: "b", count: 64),
            licenseInfoProvider: { strictManager.syncLicenseInfo() }
        )
        let (pin, _) = pairingManager.generatePin()
        let pairRes = pairingManager.pair(
            request: PairRequest(
                pin: pin,
                clientId: "550e8400-e29b-41d4-a716-446655440000",
                clientName: "WinHost",
                clientOS: .windows,
                clientVersion: "0.1.0"
            ),
            remoteIP: "127.0.0.1"
        )
        guard case .success(let pairResp) = pairRes else {
            return XCTFail("Expected pair success")
        }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(pairResp), as: UTF8.self).contains("license_key"))
        XCTAssertTrue(pairResp.capabilities.fileUpload)
    }

    func testStructuredLoggerRedactsLicenseKey() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-lic-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let logURL = tmpDir.appendingPathComponent("license.log")
        let logger = StructuredLogger(logFileURL: logURL)
        logger.warn("license.import_rejected", "Rejected \(Self.v1PerpetualPro)", fields: [
            "license_key": .string(Self.v1PerpetualPro)
        ])
        logger.flush()

        let text = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(text.contains("qELK7FdL7aG0DcTlj9lnVwUfPn0wv6DXNPG83"))
        XCTAssertTrue(text.contains("[REDACTED]"))
    }

    func testTrialStateActiveReminderExpiredAndImmediateLicenseRecovery() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-trial-state-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let baseEpoch: TimeInterval = 1_750_000_000
        let clock = TrialMutableClock(epoch: baseEpoch)
        let pk = try XCTUnwrap(Ed25519LicenseVerifier.dataFromHex(Self.testPublicKeyHex))
        let verifier = try Ed25519LicenseVerifier(publicKeyRaw: pk, now: { clock.now })
        let keychainAnchor = InMemoryTrialAnchorStore()
        let defaultsAnchor = InMemoryTrialAnchorStore()

        let manager = LicenseManager(
            storageURL: tmpDir.appendingPathComponent("license.key"),
            verifier: verifier,
            strictGateEnforced: false,
            trialKeychainStore: keychainAnchor,
            trialDefaultsStore: defaultsAnchor,
            now: { clock.now }
        )

        // Day 1 (+0d): Trial active, full capabilities unlocked.
        var snap = manager.currentSnapshot()
        if case .active(let days, _) = snap.trialState {
            XCTAssertEqual(days, 7)
        } else {
            return XCTFail("Expected .active on Day 1")
        }
        XCTAssertFalse(snap.trialState.isTrialReminder)
        XCTAssertFalse(snap.trialState.isExpired)
        XCTAssertTrue(snap.entitlements.virtualDisplayEnabled)
        XCTAssertTrue(snap.entitlements.keymapEnabled)
        XCTAssertTrue(snap.entitlements.syncServiceEnabled)
        XCTAssertTrue(snap.entitlements.dynamicHiDPI)
        XCTAssertTrue(snap.entitlements.uuOfficeKeymap)
        XCTAssertTrue(snap.entitlements.clipboardImage)
        XCTAssertTrue(snap.entitlements.fileUpload)
        XCTAssertTrue(snap.entitlements.fileDownload)
        XCTAssertFalse(snap.entitlements.strictGateEnforced)

        // Day 4 (+3.9d): Still active without reminder.
        clock.epoch = baseEpoch + 3.9 * 86_400
        manager.reevaluate()
        snap = manager.currentSnapshot()
        if case .active(let days, _) = snap.trialState {
            XCTAssertEqual(days, 4)
        } else {
            return XCTFail("Expected .active on Day 4")
        }
        XCTAssertFalse(snap.trialState.isTrialReminder)
        XCTAssertTrue(snap.entitlements.isFullAccessUnlocked)

        // Day 5 (+4d): Reminder state, all features remain unlocked.
        clock.epoch = baseEpoch + 4.0 * 86_400
        manager.reevaluate()
        snap = manager.currentSnapshot()
        if case .reminder(let days, _) = snap.trialState {
            XCTAssertEqual(days, 3)
        } else {
            return XCTFail("Expected .reminder on Day 5")
        }
        XCTAssertTrue(snap.trialState.isTrialReminder)
        XCTAssertTrue(snap.entitlements.isFullAccessUnlocked)

        // Day 7 (+6.5d): Final reminder day, still unlocked.
        clock.epoch = baseEpoch + 6.5 * 86_400
        manager.reevaluate()
        snap = manager.currentSnapshot()
        if case .reminder(let days, _) = snap.trialState {
            XCTAssertEqual(days, 1)
        } else {
            return XCTFail("Expected .reminder on Day 7")
        }
        XCTAssertTrue(snap.entitlements.isFullAccessUnlocked)

        // Day 8 (+7d): Trial expired -> active features paused.
        clock.epoch = baseEpoch + 7.0 * 86_400
        manager.reevaluate()
        snap = manager.currentSnapshot()
        XCTAssertTrue(snap.trialState.isExpired)
        XCTAssertEqual(snap.trialState.daysRemaining, 0)
        XCTAssertFalse(snap.entitlements.virtualDisplayEnabled)
        XCTAssertFalse(snap.entitlements.keymapEnabled)
        XCTAssertFalse(snap.entitlements.syncServiceEnabled)
        XCTAssertFalse(snap.entitlements.dynamicHiDPI)
        XCTAssertFalse(snap.entitlements.uuOfficeKeymap)
        XCTAssertFalse(snap.entitlements.clipboardImage)
        XCTAssertFalse(snap.entitlements.fileUpload)
        XCTAssertFalse(snap.entitlements.fileDownload)
        XCTAssertTrue(snap.entitlements.strictGateEnforced)
        XCTAssertFalse(manager.syncLicenseInfo().capabilities.fileUpload)

        // Import valid SUNDECK1 lifetime key -> immediately unlocks all features.
        let importResult = manager.importKey(Self.v1PerpetualPro)
        guard case .activated = importResult else {
            return XCTFail("Expected lifetime key activation to succeed")
        }
        snap = manager.currentSnapshot()
        XCTAssertEqual(snap.trialState, .licensed)
        XCTAssertTrue(snap.trialState.isLicensed)
        XCTAssertTrue(snap.entitlements.virtualDisplayEnabled)
        XCTAssertTrue(snap.entitlements.keymapEnabled)
        XCTAssertTrue(snap.entitlements.syncServiceEnabled)
        XCTAssertTrue(snap.entitlements.dynamicHiDPI)
        XCTAssertTrue(snap.entitlements.uuOfficeKeymap)
        XCTAssertTrue(snap.entitlements.clipboardImage)
        XCTAssertTrue(snap.entitlements.fileUpload)
        XCTAssertTrue(snap.entitlements.fileDownload)
        XCTAssertFalse(snap.entitlements.strictGateEnforced)
        XCTAssertEqual(manager.syncLicenseInfo().tier, "pro")

        // Clearing license on Day 8 immediately returns to expired state.
        manager.clearLicense()
        snap = manager.currentSnapshot()
        XCTAssertTrue(snap.trialState.isExpired)
        XCTAssertFalse(snap.entitlements.virtualDisplayEnabled)
    }

    func testTrialDualAnchorPersistenceAndAntiTamperHealing() throws {
        let baseEpoch: Int64 = 1_750_000_000
        let clock = TrialMutableClock(epoch: TimeInterval(baseEpoch + 2 * 86_400))

        // Case 1: UserDefaults cleared -> Keychain heals UserDefaults.
        let k1 = InMemoryTrialAnchorStore(initialTimestamp: baseEpoch)
        let d1 = InMemoryTrialAnchorStore(initialTimestamp: nil)
        let tracker1 = DualAnchorTrialTracker(primary: k1, secondary: d1)
        let resolved1 = tracker1.resolveFirstLaunchDate(now: clock.now)
        XCTAssertEqual(Int64(resolved1.timeIntervalSince1970), baseEpoch)
        XCTAssertEqual(d1.readTimestamp(), baseEpoch)

        // Case 2: Keychain cleared -> UserDefaults heals Keychain.
        let k2 = InMemoryTrialAnchorStore(initialTimestamp: nil)
        let d2 = InMemoryTrialAnchorStore(initialTimestamp: baseEpoch)
        let tracker2 = DualAnchorTrialTracker(primary: k2, secondary: d2)
        let resolved2 = tracker2.resolveFirstLaunchDate(now: clock.now)
        XCTAssertEqual(Int64(resolved2.timeIntervalSince1970), baseEpoch)
        XCTAssertEqual(k2.readTimestamp(), baseEpoch)

        // Case 3: Newer tampered UserDefaults timestamp -> adopts min (Keychain) and heals UserDefaults.
        let k3 = InMemoryTrialAnchorStore(initialTimestamp: baseEpoch)
        let d3 = InMemoryTrialAnchorStore(initialTimestamp: baseEpoch + 5 * 86_400)
        let tracker3 = DualAnchorTrialTracker(primary: k3, secondary: d3)
        let resolved3 = tracker3.resolveFirstLaunchDate(now: clock.now)
        XCTAssertEqual(Int64(resolved3.timeIntervalSince1970), baseEpoch)
        XCTAssertEqual(d3.readTimestamp(), baseEpoch)

        // Case 4: Clock rollback before firstLaunchAt clamps safely to Day 1 (7 days remaining).
        let rolledBack = TrialState.evaluate(
            firstLaunchAt: Date(timeIntervalSince1970: TimeInterval(baseEpoch)),
            now: Date(timeIntervalSince1970: TimeInterval(baseEpoch - 3 * 86_400))
        )
        if case .active(let days, _) = rolledBack {
            XCTAssertEqual(days, 7)
        } else {
            XCTFail("Expected clock rollback to clamp safely to Day 1 active")
        }
    }

    func testTrialExpiredPausesVirtualDisplayAndInputWhilePreservingSunshineRollback() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-trial-pause-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let firstLaunchEpoch: Int64 = 1_750_000_000
        let clock = TrialMutableClock(epoch: TimeInterval(firstLaunchEpoch + 7 * 86_400))
        let pk = try XCTUnwrap(Ed25519LicenseVerifier.dataFromHex(Self.testPublicKeyHex))
        let verifier = try Ed25519LicenseVerifier(publicKeyRaw: pk, now: { clock.now })

        let licenseManager = LicenseManager(
            storageURL: tmpDir.appendingPathComponent("license.key"),
            verifier: verifier,
            strictGateEnforced: false,
            trialKeychainStore: InMemoryTrialAnchorStore(initialTimestamp: firstLaunchEpoch),
            trialDefaultsStore: InMemoryTrialAnchorStore(initialTimestamp: firstLaunchEpoch),
            now: { clock.now }
        )
        XCTAssertTrue(licenseManager.currentSnapshot().trialState.isExpired)

        // 1) VirtualDisplayManager skips standby & rejects sessionStart when expired, then recovers on activation.
        let logger = StructuredLogger(logFileURL: tmpDir.appendingPathComponent("pause.log"), component: "test")
        let displayDriver = TrialTestMockDisplayDriver()
        let displayManager = VirtualDisplayManager(
            driver: displayDriver,
            powerManager: PowerAssertionManager(driver: TrialTestNoOpPowerDriver(), logger: logger),
            virtualDisplayCreationAllowed: { licenseManager.currentSnapshot().entitlements.virtualDisplayEnabled },
            dynamicHiDPIAllowed: { licenseManager.currentSnapshot().entitlements.dynamicHiDPI },
            logger: logger,
            persistentStandby: true
        )
        defer { displayManager.shutdown() }

        displayManager.ensureStandbyDisplay()
        XCTAssertNil(displayManager.currentState().activeDisplayId)

        let blockedResp = displayManager.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .auto),
            enableWatchdog: false
        )
        if case .error(let err) = blockedResp {
            XCTAssertEqual(err.error.code, .licenseProRequired)
        } else {
            XCTFail("Expected VirtualDisplayManager.sessionStart to be paused when trial expired")
        }

        // 2) MacInputInterceptor suspends when trial expired and resumes when activated.
        let interceptor = MacInputInterceptor(
            logger: logger,
            store: MacInputPreferencesStore(fileURL: tmpDir.appendingPathComponent("input.json")),
            uuOfficeAllowed: licenseManager.currentSnapshot().entitlements.uuOfficeKeymap,
            accessibilityTrustedProvider: { true },
            permissionPollInterval: 0.05
        )
        interceptor.tapLoopRunnerForTesting = { markRunning, waitForStop in
            markRunning()
            waitForStop()
            return true
        }
        interceptor.setTrialSuspended(!licenseManager.currentSnapshot().entitlements.keymapEnabled)
        XCTAssertFalse(interceptor.start())
        XCTAssertFalse(interceptor.currentSnapshot().tapRunning)

        // 3) SunshineConfigManager rollback ALWAYS works even while trial is expired.
        let confURL = tmpDir.appendingPathComponent("sunshine.conf")
        let appsURL = tmpDir.appendingPathComponent("apps.json")
        let originalConf = "# user original config\nsunshine_name = MyMac\n"
        try originalConf.write(to: confURL, atomically: true, encoding: .utf8)
        let sunshineConfig = SunshineConfigManager(
            configURL: confURL,
            appsJSONURL: appsURL,
            cliExecutablePath: "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli"
        )
        _ = try sunshineConfig.applyOfficePreset()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sunshineConfig.backupURL.path))
        XCTAssertNotEqual(try String(contentsOf: confURL, encoding: .utf8), originalConf)

        try sunshineConfig.restoreFromBackup()
        XCTAssertEqual(try String(contentsOf: confURL, encoding: .utf8), originalConf)

        // 4) Activating valid SUNDECK1 key immediately restores VirtualDisplayManager and MacInputInterceptor.
        guard case .activated = licenseManager.importKey(Self.v1PerpetualPro) else {
            return XCTFail("Expected activation to succeed")
        }
        interceptor.setTrialSuspended(!licenseManager.currentSnapshot().entitlements.keymapEnabled)
        XCTAssertTrue(interceptor.currentSnapshot().tapRunning)
        interceptor.stop()

        let recoveredResp = displayManager.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .auto),
            enableWatchdog: false
        )
        if case .sessionStart = recoveredResp {
            // expected
        } else {
            XCTFail("Expected VirtualDisplayManager.sessionStart to succeed after license activation")
        }
    }
}

private final class TrialMutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _epoch: TimeInterval

    init(epoch: TimeInterval) {
        self._epoch = epoch
    }

    var epoch: TimeInterval {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _epoch
        }
        set {
            lock.lock()
            _epoch = newValue
            lock.unlock()
        }
    }

    var now: Date {
        Date(timeIntervalSince1970: epoch)
    }
}

private final class TrialTestNoOpPowerDriver: IOPMAssertionDriver, @unchecked Sendable {
    private var nextID: UInt32 = 1
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }
    func releaseAssertion(id: UInt32) -> Bool { true }
}

private final class TrialTestMockDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var nextID: CGDirectDisplayID = 500
    func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool { true }
    func captureTopologySnapshot(excluding displayID: CGDirectDisplayID?) -> DisplaySnapshot? { nil }

    func createAndActivateDisplay(
        plan: VirtualDisplayPlan,
        backingCanvasSize: (width: Int, height: Int)?,
        makeMain: Bool,
        onSystemTermination: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) throws -> CreatedVirtualDisplayResult {
        let id = nextID
        nextID += 1
        let maxW = max(plan.maxPixelsWide, backingCanvasSize?.width ?? plan.maxPixelsWide)
        let maxH = max(plan.maxPixelsHigh, backingCanvasSize?.height ?? plan.maxPixelsHigh)
        return CreatedVirtualDisplayResult(
            displayID: id,
            appliedLogicalWidth: plan.targetLogicalWidth,
            appliedLogicalHeight: plan.targetLogicalHeight,
            hiDPI: plan.hiDPI,
            appliedRefreshRate: plan.refreshRate,
            maxPixelsWide: maxW,
            maxPixelsHigh: maxH,
            applyPlanInPlace: { newPlan, _ in
                AppliedDisplayMode(
                    logicalWidth: newPlan.targetLogicalWidth,
                    logicalHeight: newPlan.targetLogicalHeight,
                    pixelWidth: newPlan.targetLogicalWidth * (newPlan.hiDPI ? 2 : 1),
                    pixelHeight: newPlan.targetLogicalHeight * (newPlan.hiDPI ? 2 : 1),
                    hiDPI: newPlan.hiDPI,
                    refreshRate: newPlan.refreshRate
                )
            },
            invalidate: {}
        )
    }

    @discardableResult
    func restoreTopologySnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool
    ) -> Bool { true }
}
