import XCTest
@testable import SunDeckCore

final class PairingManagerTests: XCTestCase {
    private func makeManager(
        now: @escaping () -> Date,
        storageURL: URL
    ) -> PairingManager {
        PairingManager(
            storageURL: storageURL,
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7",
            serverName: "Test-Mac",
            certSHA256: String(repeating: "a", count: 64),
            now: now
        )
    }

    func testPinExpirySingleUseRateLimitAndSHA256TokenStorage() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-pair-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let storeURL = tmpDir.appendingPathComponent("paired_clients.json")

        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let manager = makeManager(now: { current }, storageURL: storeURL)

        let (pin1, _) = manager.generatePin()
        XCTAssertTrue(SyncValidation.isValidSixDigitPin(pin1))

        let clientId = "550e8400-e29b-41d4-a716-446655440000"
        let wrongReq = PairRequest(
            pin: pin1 == "000000" ? "111111" : "000000",
            clientId: clientId,
            clientName: "WinBox",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )

        // 4 failed attempts keep remaining_attempts > 0.
        for attempt in 1...4 {
            let res = manager.pair(request: wrongReq, remoteIP: "100.64.0.2")
            guard case .failure(let err) = res else {
                XCTFail("Expected failure on attempt \(attempt)")
                return
            }
            XCTAssertEqual(err.error.code, .authPinInvalid)
            XCTAssertEqual(err.error.details?["remaining_attempts"], .int(5 - attempt))
        }

        // 5th failure locks pairing for 60s with AUTH_RATE_LIMITED.
        if case .failure(let err5) = manager.pair(request: wrongReq, remoteIP: "100.64.0.2") {
            XCTAssertEqual(err5.error.code, .authRateLimited)
        } else {
            XCTFail("Expected AUTH_RATE_LIMITED on 5th failure")
        }

        // Still locked 30s later even with a valid request.
        current = current.addingTimeInterval(30)
        if case .failure(let errLocked) = manager.pair(request: wrongReq, remoteIP: "100.64.0.2") {
            XCTAssertEqual(errLocked.error.code, .authRateLimited)
        } else {
            XCTFail("Expected AUTH_RATE_LIMITED during cooldown")
        }

        // Cooldown expires after 60s -> generate fresh PIN and verify TTL expiry at +300s.
        current = current.addingTimeInterval(31)
        let (pin2, _) = manager.generatePin()
        current = current.addingTimeInterval(301)
        let expiredReq = PairRequest(
            pin: pin2,
            clientId: clientId,
            clientName: "WinBox",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        if case .failure(let expErr) = manager.pair(request: expiredReq, remoteIP: "100.64.0.2") {
            XCTAssertEqual(expErr.error.code, .authPinExpired)
        } else {
            XCTFail("Expected AUTH_PIN_EXPIRED")
        }

        // Successful pair consumes PIN once and persists ONLY SHA-256(token).
        let (pin3, _) = manager.generatePin()
        let okReq = PairRequest(
            pin: pin3,
            clientId: clientId,
            clientName: "WinBox",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        guard case .success(let pairResp) = manager.pair(request: okReq, remoteIP: "100.64.0.2") else {
            XCTFail("Expected pairing success")
            return
        }
        XCTAssertEqual(pairResp.token.count, 64)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(pairResp), as: UTF8.self).contains("license_key"))

        // Second use of same PIN must fail.
        if case .failure(let reuseErr) = manager.pair(request: okReq, remoteIP: "100.64.0.2") {
            XCTAssertEqual(reuseErr.error.code, .authPinExpired)
        } else {
            XCTFail("PIN must be single-use")
        }

        // Verify raw token does NOT exist in persisted JSON on disk.
        let diskJSON = try String(contentsOf: storeURL, encoding: .utf8)
        XCTAssertFalse(diskJSON.contains(pairResp.token))
        XCTAssertTrue(diskJSON.contains(PairingManager.sha256Hex(pairResp.token)))

        // Authenticate works, then revocation produces AUTH_TOKEN_REVOKED.
        if case .authorized(let summary) = manager.authenticate(authorizationHeader: "Bearer \(pairResp.token)") {
            XCTAssertEqual(summary.id, clientId)
        } else {
            XCTFail("Expected token authentication to succeed")
        }

        XCTAssertTrue(manager.revoke(clientId: clientId))
        if case .error(let revokedErr) = manager.authenticate(authorizationHeader: "Bearer \(pairResp.token)") {
            XCTAssertEqual(revokedErr.error.code, .authTokenRevoked)
        } else {
            XCTFail("Expected AUTH_TOKEN_REVOKED after revocation")
        }
    }

    func testPairingCandidatesExcludePrivatePointToPointIPv4ButKeepTailscale() {
        XCTAssertNil(NetworkAddressDiscovery.advertisedIPv4Kind("172.19.0.1", isPointToPoint: true))
        XCTAssertEqual(
            NetworkAddressDiscovery.advertisedIPv4Kind("172.19.0.1", isPointToPoint: false),
            .lanIPv4
        )
        XCTAssertEqual(
            NetworkAddressDiscovery.advertisedIPv4Kind("100.64.1.5", isPointToPoint: true),
            .tailscaleIPv4
        )
    }

    func testPairingURIFormattingForIPv4AndIPv6() {
        let fp = String(repeating: "f", count: 64)
        let v4 = NetworkAddressDiscovery.buildPairingURI(host: "100.64.1.5", port: 48100, pin: "123456", certSHA256: fp)
        XCTAssertEqual(v4, "sundeck://pair?host=100.64.1.5&port=48100&pin=123456&fp=\(fp)")

        let v6 = NetworkAddressDiscovery.buildPairingURI(host: "240e:1234::1", port: 48100, pin: "654321", certSHA256: fp)
        XCTAssertEqual(v6, "sundeck://pair?host=[240e:1234::1]&port=48100&pin=654321&fp=\(fp)")
    }
}
