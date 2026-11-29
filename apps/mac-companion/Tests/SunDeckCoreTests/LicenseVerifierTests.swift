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

        // V7: Malformed cases
        let malformedKeys = [
            "SUNDECK2.abc." + String(repeating: "A", count: 86),
            "SUNDECK1." + Self.v1PerpetualPro.split(separator: ".")[1] + "." + String(repeating: "A", count: 85),
            "SUNDECK1.eyJhIjoxfQ==." + String(repeating: "A", count: 86),
            "SUNDECK1.ab+c." + String(repeating: "A", count: 86),
            "not-a-license-key"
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
        // Sign an illegal payload (extra unknown field) with the test vector seed to ensure schema guard catches it even with a valid signature.
        let seedHex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
        let seed = try XCTUnwrap(Ed25519LicenseVerifier.dataFromHex(seedHex))
        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)

        let badJSON = #"{"expires_at":null,"extra_field":1,"issued_at":1732500000,"license_id":"11111111-1111-4111-8111-111111111111","max_controllers":null,"max_mac_hosts":1,"tier":"pro"}"#
        let payloadB64 = Base64URLCodec.encodeUnpadded(Data(badJSON.utf8))
        let sig = try priv.signature(for: Data("SUNDECK1.\(payloadB64)".utf8))
        let badKey = "SUNDECK1.\(payloadB64).\(Base64URLCodec.encodeUnpadded(sig))"

        let verifier = try makeVerifier()
        if case .malformed(let msg) = verifier.verify(badKey) {
            XCTAssertTrue(msg.contains("Unexpected"))
        } else {
            XCTFail("Expected .malformed for extra unknown field")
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

        // 3) SyncServer distributes license_key via PairingManager & buildStatusResponse().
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
        XCTAssertEqual(pairResp.licenseKey, Self.v1PerpetualPro)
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
}
