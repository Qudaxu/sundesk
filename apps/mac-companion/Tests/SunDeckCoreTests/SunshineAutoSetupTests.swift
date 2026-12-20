import Foundation
import Network
import Security
import XCTest
@testable import SunDeckCore

private final class PinCaptureBox: @unchecked Sendable {
    var pin: String?
    var clientName: String?
}

private enum LoopbackPinnedHTTP {
    static func request(
        port: UInt16,
        expectedFP: String,
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data
    ) throws -> (statusCode: Int, body: Data) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, completion in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let leaf = chain.first else {
                completion(false)
                return
            }
            let der = SecCertificateCopyData(leaf) as Data
            completion(TLSIdentityManager.sha256Hex(of: der) == expectedFP)
        }, DispatchQueue(label: "com.sundeck.test.sunpair.tls"))
        let conn = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: tls, tcp: .init()))
        let queue = DispatchQueue(label: "com.sundeck.test.sunpair.http")
        let readySem = DispatchSemaphore(value: 0)
        conn.stateUpdateHandler = { state in
            if case .ready = state { readySem.signal() }
            else if case .failed = state { readySem.signal() }
        }
        conn.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5.0)

        var reqText = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SunDeck-Generation: 2\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n"
        for (k, v) in headers { reqText += "\(k): \(v)\r\n" }
        reqText += "\r\n"
        var reqData = Data(reqText.utf8)
        reqData.append(body)

        let sendSem = DispatchSemaphore(value: 0)
        conn.send(content: reqData, completion: .contentProcessed { _ in sendSem.signal() })
        _ = sendSem.wait(timeout: .now() + 5.0)

        var accumulated = Data()
        let readSem = DispatchSemaphore(value: 0)
        func readLoop() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data { accumulated.append(data) }
                if isComplete || error != nil { readSem.signal() }
                else { readLoop() }
            }
        }
        readLoop()
        _ = readSem.wait(timeout: .now() + 5.0)
        conn.cancel()

        let delim = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let sep = accumulated.range(of: delim)!
        let headText = String(data: accumulated.subdata(in: 0..<sep.lowerBound), encoding: .utf8) ?? ""
        let firstLine = headText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let code = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        return (code, accumulated.subdata(in: sep.upperBound..<accumulated.endIndex))
    }
}

private final class InMemoryCredentialStore: SunshineCredentialStoring, @unchecked Sendable {
    var stored: SunshineCredentials?

    func loadCredentials() -> SunshineCredentials? {
        stored
    }

    func saveCredentials(_ credentials: SunshineCredentials) throws {
        stored = credentials
    }

    func deleteCredentials() throws {
        stored = nil
    }
}

private final class StubCommandRunner: CommandRunning, @unchecked Sendable {
    var invocations: [(String, [String])] = []
    var exitCode: Int32 = 0

    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandExecutionResult {
        invocations.append((executablePath, arguments))
        return CommandExecutionResult(exitCode: exitCode)
    }
}

private final class StubRESTTransport: SunshineRESTTransport, @unchecked Sendable {
    var lastRequest: URLRequest?
    var requests: [URLRequest] = []
    var response: (Data, Int) = (Data("{}".utf8), 200)
    var responses: [(Data, Int)] = []
    var results: [Result<(Data, Int), Error>] = []

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        lastRequest = request
        requests.append(request)
        if !results.isEmpty {
            return try results.removeFirst().get()
        }
        if !responses.isEmpty {
            let next = responses.removeFirst()
            response = next
        }
        return response
    }
}

final class SunshineAutoSetupTests: XCTestCase {
    func testInitializeCredentialsSkipsWhenStateFileHasExistingUser() async {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sun-creds-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let confURL = tmpDir.appendingPathComponent("sunshine.conf")
        let stateURL = tmpDir.appendingPathComponent("sunshine_state.json")
        try! "{\"root\":{\"username\":\"existing_admin\"}}".write(to: stateURL, atomically: true, encoding: .utf8)

        let manager = SunshineConfigManager(configURL: confURL)
        let store = InMemoryCredentialStore()
        let runner = StubCommandRunner()

        let res = await manager.initializeCredentialsIfNeeded(
            sunshineBinaryPath: "/Applications/Sunshine.app/Contents/MacOS/sunshine",
            stateURL: stateURL,
            credentialStore: store,
            commandRunner: runner
        )

        XCTAssertEqual(res, .existingUserCredentialsRequired)
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertNil(store.stored)
    }

    func testInitializeCredentialsRunsCredsAndSavesToStoreWhenFresh() async {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sun-fresh-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let confURL = tmpDir.appendingPathComponent("sunshine.conf")
        let stateURL = tmpDir.appendingPathComponent("sunshine_state.json")
        let manager = SunshineConfigManager(configURL: confURL)
        let store = InMemoryCredentialStore()
        let runner = StubCommandRunner()

        let res = await manager.initializeCredentialsIfNeeded(
            sunshineBinaryPath: "/Applications/Sunshine.app",
            stateURL: stateURL,
            credentialStore: store,
            commandRunner: runner
        )

        guard case .initialized(let user) = res else {
            return XCTFail("Expected .initialized, got \(res)")
        }
        XCTAssertTrue(user.hasPrefix("sundeck_"))
        XCTAssertEqual(store.stored?.username, user)
        XCTAssertFalse(store.stored?.password.isEmpty ?? true)
        XCTAssertEqual(runner.invocations.count, 1)
        XCTAssertEqual(runner.invocations[0].0, "/Applications/Sunshine.app/Contents/MacOS/sunshine")
        XCTAssertEqual(runner.invocations[0].1.first, "--creds")
    }

    func testLoggerRedactsBasicAuthAndCredsPassword() {
        let raw = "Header Authorization: Basic dXNlcjpzZWNyZXQ= and cmd sunshine --creds admin MySecretPass123! {\"password\":\"topsecret\"}"
        let redacted = StructuredLogger.redact(raw)
        XCTAssertFalse(redacted.contains("dXNlcjpzZWNyZXQ="))
        XCTAssertFalse(redacted.contains("MySecretPass123!"))
        XCTAssertFalse(redacted.contains("topsecret"))
        XCTAssertTrue(redacted.contains("Basic [REDACTED]"))
        XCTAssertTrue(redacted.contains("--creds admin [REDACTED]"))
    }

    func testProbeAuthStateUsesSuppliedCredentialsWithoutOverwritingStore() async {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "saved_user", password: "saved_pass")
        let transport = StubRESTTransport()
        transport.response = (Data("{}".utf8), 200)
        let client = SunshineAPIClient(credentialStore: store, transport: transport)

        let state = await client.probeAuthState(
            credentials: SunshineCredentials(username: "entered_user", password: "entered_pass")
        )

        XCTAssertEqual(state, .authenticated)
        let expectedAuth = Data("entered_user:entered_pass".utf8).base64EncodedString()
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Basic \(expectedAuth)")
        XCTAssertEqual(store.stored, SunshineCredentials(username: "saved_user", password: "saved_pass"))
    }

    func testRestartMarksUnauthorizedCredentialsForReauthorization() async {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "saved_user", password: "wrong_pass")
        let transport = StubRESTTransport()
        transport.response = (Data("Unauthorized".utf8), 401)
        let client = SunshineAPIClient(credentialStore: store, transport: transport)

        let result = await client.restartSunshine()

        guard case .failure(let error) = result else {
            return XCTFail("Expected unauthorized restart to fail")
        }
        XCTAssertFalse(error.error.retryable)
        XCTAssertEqual(error.error.code, .controlApplyFailed)
        XCTAssertTrue(
            error.error.message.contains("重新授权") || error.error.message.localizedCaseInsensitiveContains("re-authorize"),
            "Unexpected error message: \(error.error.message)"
        )
    }

    func testSubmitPairingPinSelectsPendingRequestForCurrentSunshine() async throws {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "saved_user", password: "saved_pass")
        let transport = StubRESTTransport()
        let pairingId = "0123456789abcdef0123456789abcdef"
        transport.responses = [
            (Data("{\"pairings\":[{\"id\":\"\(pairingId)\",\"name\":\"Moonlight\",\"address\":\"192.0.2.10\"}]}".utf8), 200),
            (Data("{\"status\":true}".utf8), 200)
        ]
        let client = SunshineAPIClient(credentialStore: store, transport: transport)

        let result = await client.submitPairingPin(pin: "4829", clientName: "WIN-DESKTOP")

        if case .failure(let error) = result {
            XCTFail("Expected pairing success, got \(error)")
        }
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests[0].httpMethod, "GET")
        XCTAssertEqual(transport.requests[1].httpMethod, "POST")
        let body = try XCTUnwrap(transport.requests[1].httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["pairing_id"] as? String, pairingId)
        XCTAssertEqual(payload["pin"] as? String, "4829")
    }

    func testSubmitPairingPinFallsBackForLegacySunshine() async throws {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "saved_user", password: "saved_pass")
        let transport = StubRESTTransport()
        transport.responses = [
            (Data("Not Found".utf8), 404),
            (Data("{\"status\":true}".utf8), 200)
        ]
        let client = SunshineAPIClient(credentialStore: store, transport: transport)

        let result = await client.submitPairingPin(pin: "4829", clientName: "WIN-DESKTOP")

        if case .failure(let error) = result {
            XCTFail("Expected legacy pairing success, got \(error)")
        }
        XCTAssertEqual(transport.requests.count, 2)
        let body = try XCTUnwrap(transport.requests[1].httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(payload["pairing_id"])
        XCTAssertEqual(payload["pin"] as? String, "4829")
    }

    func testSunshineAPIClientSubmitsFourDigitPinWithBasicAuth() async {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sundeck_ab", password: "pw")
        let transport = StubRESTTransport()
        transport.response = (Data("{\"status\":true}".utf8), 200)

        let client = SunshineAPIClient(credentialStore: store, transport: transport)
        let res = await client.submitPairingPin(pin: "4829", clientName: "WIN-DESKTOP")
        if case .failure(let err) = res {
            XCTFail("Expected success, got \(err)")
        }

        XCTAssertEqual(transport.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(transport.lastRequest?.url?.path, "/api/pin")
        XCTAssertEqual(transport.lastRequest?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic "), true)

        let badRes = await client.submitPairingPin(pin: "12ab", clientName: "WIN-DESKTOP")
        if case .success = badRes {
            XCTFail("Expected non-numeric PIN to fail")
        }
    }

    func testSunshinePresetBackupAndRestoreIsAtomic() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-preset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let confURL = tmpDir.appendingPathComponent("sunshine.conf")
        let originalText = "# user comment\nmin_log_level = info\n"
        try originalText.write(to: confURL, atomically: true, encoding: .utf8)

        let manager = SunshineConfigManager(configURL: confURL)
        let applyRes = try manager.applyPreset(.smooth)
        XCTAssertTrue(applyRes.backupCreated)

        let modified = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertTrue(modified.contains("encoder = videotoolbox"))
        XCTAssertTrue(modified.contains("vt_realtime = enabled"))
        XCTAssertTrue(modified.contains("hevc_mode = 3"))
        XCTAssertTrue(modified.contains("# user comment"))

        try manager.restoreFromBackup()
        let restored = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertEqual(restored, originalText)
    }

    func testSyncServerSunshinePairRouteAuthAndForwarding() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sunpair-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let box = PinCaptureBox()

        let config = SyncServerConfig(
            listenPort: 0,
            inboxPath: tmpRoot.appendingPathComponent("Inbox", isDirectory: true).path,
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7"
        )
        let server = try SyncServer(
            config: config,
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls", isDirectory: true),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired.json"),
            sunshinePinSubmitter: { pin, name, completion in
                box.pin = pin
                box.clientName = name
                completion(.success(()))
            },
            advertiseBonjour: false
        )
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let expectedFP = server.identityBundle.certSHA256
        let pin = server.refreshPairingPin().pin

        let pairBody = try JSONSerialization.data(withJSONObject: [
            "pin": pin,
            "client_id": "550e8400-e29b-41d4-a716-446655440000",
            "client_name": "WIN-WORK",
            "client_os": "windows",
            "client_version": "0.1.0"
        ])
        let pairResp = try LoopbackPinnedHTTP.request(
            port: port,
            expectedFP: expectedFP,
            method: "POST",
            path: "/api/v1/pair",
            body: pairBody
        )
        XCTAssertEqual(pairResp.statusCode, 200)
        let pairObj = try JSONSerialization.jsonObject(with: pairResp.body) as? [String: Any]
        let token = try XCTUnwrap(pairObj?["token"] as? String)

        // Unauthenticated call must fail 401.
        let unauthBody = try JSONSerialization.data(withJSONObject: [
            "pin": "5678",
            "client_name": "WIN-WORK"
        ])
        let unauthResp = try LoopbackPinnedHTTP.request(
            port: port,
            expectedFP: expectedFP,
            method: "POST",
            path: "/api/v1/sunshine/pair",
            body: unauthBody
        )
        XCTAssertEqual(unauthResp.statusCode, 401)

        // Authenticated valid call must forward and return 200 {"ok":true}.
        let authResp = try LoopbackPinnedHTTP.request(
            port: port,
            expectedFP: expectedFP,
            method: "POST",
            path: "/api/v1/sunshine/pair",
            headers: ["Authorization": "Bearer \(token)"],
            body: unauthBody
        )
        XCTAssertEqual(authResp.statusCode, 200)
        XCTAssertEqual(box.pin, "5678")
        XCTAssertEqual(box.clientName, "WIN-WORK")
    }

    func testRestartSunshineRecoversWhenSocketDropsAndNewPIDConfirmed() async {
        final class PIDSequenceBox: @unchecked Sendable {
            var values: [[Int32]] = [[100], [100], [200]]
            func next() -> [Int32] {
                if values.count > 1 { return values.removeFirst() }
                return values[0]
            }
        }
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sunshine", password: "secret")
        let transport = StubRESTTransport()
        let dropped = URLError(.networkConnectionLost)
        transport.results = [
            .failure(dropped),                      // POST /api/restart connection dropped by Sunshine
            .success((Data("{}".utf8), 200))        // Probe after new PID 200 appears
        ]
        let pids = PIDSequenceBox()

        let client = SunshineAPIClient(
            credentialStore: store,
            transport: transport,
            runningPIDsProvider: { pids.next() },
            restartVerifyMaxAttempts: 3,
            restartVerifyPollIntervalNanoseconds: 1_000_000
        )
        let res = await client.restartSunshine()
        if case .failure(let err) = res {
            XCTFail("Expected restart recovery success when PID changed, got \(err)")
        }
        XCTAssertEqual(transport.requests.map { $0.url?.path }, ["/api/restart", "/api/config"])
    }

    func testRestartSunshineReturnsUnverifiedWhenPIDDoesNotChangeAfterDrop() async {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sunshine", password: "secret")
        let transport = StubRESTTransport()
        transport.results = [
            .failure(URLError(.networkConnectionLost)),
            .success((Data("{}".utf8), 200)),
            .success((Data("{}".utf8), 200))
        ]

        let client = SunshineAPIClient(
            credentialStore: store,
            transport: transport,
            runningPIDsProvider: { [100] },
            restartVerifyMaxAttempts: 2,
            restartVerifyPollIntervalNanoseconds: 1_000_000
        )
        let res = await client.restartSunshine()
        guard case .failure(let err) = res else {
            return XCTFail("Expected unverified failure when PID never changed")
        }
        XCTAssertTrue(err.error.retryable)
    }

    func testRestartSunshineReturnsNonRetryableFailureOnUnauthorizedProbeAfterDrop() async {
        final class PIDSequenceBox: @unchecked Sendable {
            var values: [[Int32]] = [[100], [200]]
            func next() -> [Int32] {
                if values.count > 1 { return values.removeFirst() }
                return values[0]
            }
        }
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sunshine", password: "wrong")
        let transport = StubRESTTransport()
        transport.results = [
            .failure(URLError(.networkConnectionLost)),
            .success((Data("{\"error\":\"Unauthorized\"}".utf8), 401))
        ]
        let pids = PIDSequenceBox()

        let client = SunshineAPIClient(
            credentialStore: store,
            transport: transport,
            runningPIDsProvider: { pids.next() },
            restartVerifyMaxAttempts: 3,
            restartVerifyPollIntervalNanoseconds: 1_000_000
        )
        let res = await client.restartSunshine()
        guard case .failure(let err) = res else {
            return XCTFail("Expected unauthorized failure")
        }
        XCTAssertFalse(err.error.retryable)
    }

    func testRestartSunshineReturnsRetryableFailureWhenServiceRemainsUnreachable() async {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sunshine", password: "secret")
        let transport = StubRESTTransport()
        transport.results = [
            .failure(URLError(.networkConnectionLost)),
            .failure(URLError(.cannotConnectToHost)),
            .failure(URLError(.cannotConnectToHost))
        ]

        let client = SunshineAPIClient(
            credentialStore: store,
            transport: transport,
            runningPIDsProvider: { [] },
            restartVerifyMaxAttempts: 2,
            restartVerifyPollIntervalNanoseconds: 1_000_000
        )
        let res = await client.restartSunshine()
        guard case .failure(let err) = res else {
            return XCTFail("Expected retryable failure")
        }
        XCTAssertTrue(err.error.retryable)
    }

    func testSunshineStateFileReadsRecognizedDevicesAndAuditExposesThem() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sun-devices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let confURL = tmpDir.appendingPathComponent("sunshine.conf")
        let stateURL = tmpDir.appendingPathComponent("sunshine_state.json")
        try "encoder = videotoolbox\n".write(to: confURL, atomically: true, encoding: .utf8)
        let stateJSON = """
        {
          "root": {
            "named_devices": [
              {
                "uuid": "11111111-2222-3333-4444-555555555555",
                "name": "DESKTOP-WORK",
                "cert": "-----BEGIN CERTIFICATE-----\\n...\\n-----END CERTIFICATE-----"
              },
              {
                "uuid": "66666666-7777-8888-9999-aaaaaaaaaaaa",
                "name": "Disabled-PC",
                "enabled": false
              },
              {
                "uuid": "bbbbbbbb-cccc-dddd-eeee-ffffffffffff",
                "name": "Home-Laptop"
              }
            ]
          }
        }
        """
        try stateJSON.write(to: stateURL, atomically: true, encoding: .utf8)

        let manager = SunshineConfigManager(configURL: confURL)
        let devices = manager.readRecognizedDevices(stateURL: stateURL, homeDirectory: tmpDir)
        XCTAssertEqual(devices.map(\.name), ["DESKTOP-WORK", "Home-Laptop"])
        XCTAssertEqual(devices.first?.uuid, "11111111-2222-3333-4444-555555555555")

        let audit = manager.auditCurrentConfig()
        XCTAssertEqual(audit.recognizedDevices.map(\.name), ["DESKTOP-WORK", "Home-Laptop"])
    }

    func testSunshineAPIClientListsPairedClients() async throws {
        let store = InMemoryCredentialStore()
        store.stored = SunshineCredentials(username: "sundeck_admin", password: "secret")
        let transport = StubRESTTransport()
        transport.response = (
            Data("""
            {
              "status": true,
              "named_certs": [
                {"uuid": "abc-1", "name": "DESKTOP-WORK"},
                {"uuid": "abc-2", "hostname": "Surface-Pro"}
              ]
            }
            """.utf8),
            200
        )

        let client = SunshineAPIClient(credentialStore: store, transport: transport)
        let result = await client.listPairedClients()
        switch result {
        case .success(let devices):
            XCTAssertEqual(devices.map(\.name), ["DESKTOP-WORK", "Surface-Pro"])
            XCTAssertEqual(devices.map(\.uuid), ["abc-1", "abc-2"])
        case .failure(let error):
            XCTFail("Expected client list success, got \(error)")
        }
        XCTAssertEqual(transport.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(transport.lastRequest?.url?.path, "/api/clients/list")
    }

    func testDevicePairingStatusResolverDistinguishesSunshineOnlyVsSunDeckPairedAndOnline() {
        let sunshineDevices = [
            SunshineRecognizedDevice(uuid: "u-1", name: "DESKTOP-UNPAIRED"),
            SunshineRecognizedDevice(uuid: "u-2", name: "DESKTOP-ONLINE.local"),
            SunshineRecognizedDevice(uuid: "u-3", name: "LAPTOP-OFFLINE")
        ]
        let pairedClients = [
            PairedClientSummary(
                id: "c-online",
                clientName: "desktop-online",
                clientOS: .windows,
                pairedAt: 200,
                lastSeenAt: 210
            ),
            PairedClientSummary(
                id: "c-offline",
                clientName: "LAPTOP-OFFLINE",
                clientOS: .windows,
                pairedAt: 100,
                lastSeenAt: 150
            ),
            PairedClientSummary(
                id: "c-sundeck-only",
                clientName: "NEW-PC",
                clientOS: .windows,
                pairedAt: 300,
                lastSeenAt: 300
            )
        ]

        let statuses = DevicePairingStatusResolver.resolve(
            sunshineDevices: sunshineDevices,
            pairedClients: pairedClients,
            connectedClientIds: ["c-online", "c-sundeck-only"]
        )

        XCTAssertEqual(statuses.count, 4)

        XCTAssertEqual(statuses[0].name, "DESKTOP-UNPAIRED")
        XCTAssertTrue(statuses[0].recognizedBySunshine)
        XCTAssertEqual(statuses[0].sunDeckState, .unpaired)

        XCTAssertEqual(statuses[1].name, "DESKTOP-ONLINE.local")
        XCTAssertTrue(statuses[1].recognizedBySunshine)
        XCTAssertEqual(statuses[1].sunDeckState, .pairedConnected(clientId: "c-online", clientOS: .windows))

        XCTAssertEqual(statuses[2].name, "LAPTOP-OFFLINE")
        XCTAssertTrue(statuses[2].recognizedBySunshine)
        XCTAssertEqual(statuses[2].sunDeckState, .pairedOffline(clientId: "c-offline", clientOS: .windows))

        XCTAssertEqual(statuses[3].name, "NEW-PC")
        XCTAssertFalse(statuses[3].recognizedBySunshine)
        XCTAssertEqual(statuses[3].sunDeckState, .pairedConnected(clientId: "c-sundeck-only", clientOS: .windows))
    }

    func testDevicePairingStatusResolverDeduplicatesSameNameWithDifferentUUIDs() {
        let sunshineDevices = [
            SunshineRecognizedDevice(uuid: "4F564AB2-DDBF-2508-1A9C-C36FF9EF9F41", name: "HONOR_OF_QU"),
            SunshineRecognizedDevice(uuid: "F917A406-4B37-6921-AA82-6A0EF2D6EAEC", name: "HONOR_OF_QU")
        ]
        let statuses = DevicePairingStatusResolver.resolve(
            sunshineDevices: sunshineDevices,
            pairedClients: [],
            connectedClientIds: []
        )
        XCTAssertEqual(statuses.count, 1)
        XCTAssertEqual(statuses[0].name, "HONOR_OF_QU")
        XCTAssertTrue(statuses[0].recognizedBySunshine)
        XCTAssertEqual(statuses[0].sunDeckState, .unpaired)
    }
}
