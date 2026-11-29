import CryptoKit
import Foundation
import Network
import Security
import XCTest
@testable import SunDeckCore

private final class TestPasteboard: PasteboardAccessing {
    var changeCount: Int = 1
    var text: String?
    var png: Data?

    func containsConcealedOrTransientMarkers() -> Bool { false }
    func readText() -> String? { text }
    func readImagePNG() -> Data? { png }
    func writeText(_ text: String) -> Bool {
        self.png = nil
        self.text = text
        changeCount += 1
        return true
    }
    func writeImage(_ data: Data, mime: String) -> Bool {
        self.text = nil
        self.png = data
        changeCount += 1
        return true
    }
}

final class SyncServerIntegrationTests: XCTestCase {
    func testEndToEndTLSPairingWSClipboardAnd5MBStreamingUpload() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sync-it-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let inboxDir = tmpRoot.appendingPathComponent("SunDeckInbox", isDirectory: true)
        let config = SyncServerConfig(
            listenPort: 0, // Ephemeral loopback port
            clipboardSyncEnabled: true,
            notifyOnFileReceived: false,
            revealInFinder: false,
            inboxPath: inboxDir.path,
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7"
        )
        let pasteboard = TestPasteboard()
        let clipboardMonitor = ClipboardMonitor(pasteboard: pasteboard)

        let server = try SyncServer(
            config: config,
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls", isDirectory: true),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired_clients.json"),
            clipboardMonitor: clipboardMonitor
        )
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        XCTAssertGreaterThan(port, 0)
        let expectedFP = server.identityBundle.certSHA256

        // 1) Generate 6-digit PIN and execute POST /api/v1/pair with TLS certificate fingerprint verification.
        let (pin, _) = server.refreshPairingPin()
        let clientId = "550e8400-e29b-41d4-a716-446655440000"
        let pairReq = PairRequest(
            pin: pin,
            clientId: clientId,
            clientName: "WinIntegration",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        let pairBody = try JSONEncoder().encode(pairReq)
        let pairHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/pair",
                headers: ["Content-Type": "application/json"],
                body: pairBody
            )
        )
        XCTAssertEqual(pairHTTP.statusCode, 200)
        let pairResp = try JSONDecoder().decode(PairResponse.self, from: pairHTTP.body)
        XCTAssertEqual(pairResp.certSHA256, expectedFP)
        XCTAssertNil(pairResp.licenseKey)

        // 2) Authenticated GET /api/v1/status
        let statusHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "GET",
                path: "/api/v1/status",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(statusHTTP.statusCode, 200)
        let statusResp = try JSONDecoder().decode(ServerStatusResponse.self, from: statusHTTP.body)
        XCTAssertEqual(statusResp.licenseTier, "free")
        XCTAssertNil(statusResp.licenseKey)

        // 3) Connect WSS /api/v1/ws, push Chinese text & image blob from Win -> Mac, and receive Mac -> Win text.
        let wsClient = try connectWebSocket(
            port: port,
            expectedCertSHA256: expectedFP,
            token: pairResp.token,
            clientId: clientId
        )
        defer { wsClient.close() }

        let (normText, textSha) = ClipboardMonitor.normalizeTextAndHash("跨端同步测试 🚀")
        let textMsg = ClipboardTextSync(
            sha256: textSha,
            payloadUTF8: normText,
            originDeviceId: clientId
        )
        try wsClient.sendText(ClipboardWSMessage.textSync(textMsg).encode())
        let ackFrame = try wsClient.receiveNextTextMessage(timeout: 3.0)
        guard case .ack(let ack) = try ClipboardWSMessage.decodeStrict(from: ackFrame) else {
            XCTFail("Expected clipboard_ack")
            return
        }
        XCTAssertEqual(ack.status, .applied)
        XCTAssertEqual(pasteboard.text, "跨端同步测试 🚀")

        // Image Blob upload -> WSS image_sync -> applied to Mac pasteboard.
        let imgBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xDE, 0xAD, 0xBE, 0xEF])
        let imgSha = ClipboardMonitor.sha256Hex(imgBytes)
        let blobHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/blobs",
                headers: [
                    "Authorization": "Bearer \(pairResp.token)",
                    "Content-Type": "image/png",
                    "X-Content-SHA256": imgSha
                ],
                body: imgBytes
            )
        )
        XCTAssertEqual(blobHTTP.statusCode, 201)
        let blobResp = try JSONDecoder().decode(BlobUploadResponse.self, from: blobHTTP.body)
        let imgSync = ClipboardImageRefSync(
            mime: "image/png",
            sha256: imgSha,
            fileURL: blobResp.fileURL,
            sizeBytes: imgBytes.count,
            originDeviceId: clientId
        )
        try wsClient.sendText(ClipboardWSMessage.imageSync(imgSync).encode())
        let imgAckData = try wsClient.receiveNextTextMessage(timeout: 3.0)
        guard case .ack(let imgAck) = try ClipboardWSMessage.decodeStrict(from: imgAckData) else {
            XCTFail("Expected image clipboard_ack")
            return
        }
        XCTAssertEqual(imgAck.status, .applied)
        XCTAssertEqual(pasteboard.png, imgBytes)

        // Mac local pasteboard change -> pushed to WSS client.
        pasteboard.text = "Mac回传中文"
        pasteboard.png = nil
        pasteboard.changeCount += 1
        clipboardMonitor.pollOnce()
        let macPushData = try wsClient.receiveNextTextMessage(timeout: 3.0)
        guard case .textSync(let macPushed) = try ClipboardWSMessage.decodeStrict(from: macPushData) else {
            XCTFail("Expected Mac clipboard_sync push")
            return
        }
        XCTAssertEqual(macPushed.payloadUTF8, "Mac回传中文")

        // 4) 5 MiB streaming multipart upload over TLS.
        let fiveMB = Data((0..<(5 * 1024 * 1024)).map { UInt8(($0 * 31) & 0xFF) })
        let fileSha = ClipboardMonitor.sha256Hex(fiveMB)
        let boundary = "----SunDeckIntegrationBoundary"
        var multipart = Data("--\(boundary)\r\n".utf8)
        multipart.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"sample.bin\"\r\n".utf8))
        multipart.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        multipart.append(fiveMB)
        multipart.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let uploadHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/files/upload",
                headers: [
                    "Authorization": "Bearer \(pairResp.token)",
                    "Content-Type": "multipart/form-data; boundary=\(boundary)",
                    "X-File-Name": "%E6%B5%8B%E8%AF%955MB.bin",
                    "X-File-SHA256": fileSha,
                    "X-File-Size": String(fiveMB.count)
                ],
                body: multipart
            )
        )
        XCTAssertEqual(uploadHTTP.statusCode, 201)
        let uploadResp = try JSONDecoder().decode(FileUploadResponse.self, from: uploadHTTP.body)
        XCTAssertEqual(uploadResp.savedName, "测试5MB.bin")
        XCTAssertEqual(uploadResp.sha256, fileSha)
        XCTAssertEqual(uploadResp.sizeBytes, UInt64(fiveMB.count))

        // 5) DELETE /api/v1/pair revokes token and subsequent GET /api/v1/status returns 401 AUTH_TOKEN_REVOKED.
        let delHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "DELETE",
                path: "/api/v1/pair",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(delHTTP.statusCode, 200)

        let postRevokeHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "GET",
                path: "/api/v1/status",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(postRevokeHTTP.statusCode, 401)
        let revokeErr = try JSONDecoder().decode(IPCErrorResponse.self, from: postRevokeHTTP.body)
        XCTAssertEqual(revokeErr.error.code, .authTokenRevoked)
    }

    func testSyncServerDistributesSignedLicenseOverPairAndStatusEndpoints() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sync-lic-it-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let testPubHex = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
        let testVectorPro =
            "SUNDECK1.eyJleHBpcmVzX2F0IjpudWxsLCJpc3N1ZWRfYXQiOjE3MzI1MDAwMDAsImxpY2Vuc2VfaWQiOiIxMTExMTExMS0xMTExLTQxMTEtODExMS0xMTExMTExMTExMTEiLCJtYXhfY29udHJvbGxlcnMiOm51bGwsIm1heF9tYWNfaG9zdHMiOjEsInRpZXIiOiJwcm8ifQ.qELK7FdL7aG0DcTlj9lnVwUfPn0wv6DXNPG83-gUCLZ4jS95USmDvnwRkj6vr3rLKcjfHmZn-2ZrJQTzJFdJCw"

        let pk = try XCTUnwrap(Ed25519LicenseVerifier.dataFromHex(testPubHex))
        let verifier = try Ed25519LicenseVerifier(
            publicKeyRaw: pk,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )
        let licenseManager = LicenseManager(
            storageURL: tmpRoot.appendingPathComponent("license.key"),
            verifier: verifier,
            strictGateEnforced: true
        )
        if case .activated = licenseManager.importKey(testVectorPro) {
            // activated
        } else {
            return XCTFail("Expected test license to activate")
        }

        let config = SyncServerConfig(
            listenPort: 0,
            clipboardSyncEnabled: true,
            notifyOnFileReceived: false,
            revealInFinder: false,
            inboxPath: tmpRoot.appendingPathComponent("Inbox", isDirectory: true).path,
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7"
        )
        let server = try SyncServer(
            config: config,
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls", isDirectory: true),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired_clients.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()),
            licenseInfoProvider: { licenseManager.syncLicenseInfo() }
        )
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let expectedFP = server.identityBundle.certSHA256
        let (pin, _) = server.refreshPairingPin()

        let pairReq = PairRequest(
            pin: pin,
            clientId: "550e8400-e29b-41d4-a716-446655440001",
            clientName: "WinProTest",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        let pairHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/pair",
                headers: ["Content-Type": "application/json"],
                body: try JSONEncoder().encode(pairReq)
            )
        )
        XCTAssertEqual(pairHTTP.statusCode, 200)
        let pairResp = try JSONDecoder().decode(PairResponse.self, from: pairHTTP.body)
        XCTAssertEqual(pairResp.licenseKey, testVectorPro)
        XCTAssertTrue(pairResp.capabilities.clipboardImage)
        XCTAssertTrue(pairResp.capabilities.fileUpload)

        let statusHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "GET",
                path: "/api/v1/status",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(statusHTTP.statusCode, 200)
        let statusResp = try JSONDecoder().decode(ServerStatusResponse.self, from: statusHTTP.body)
        XCTAssertEqual(statusResp.licenseTier, "pro")
        XCTAssertEqual(statusResp.licenseKey, testVectorPro)
    }

    // MARK: - TLS Loopback Test Helpers

    private func makePinnedTLSParameters(expectedCertSHA256: String) -> NWParameters {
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
            let fp = TLSIdentityManager.sha256Hex(of: der)
            completion(fp == expectedCertSHA256)
        }, DispatchQueue(label: "com.sundeck.test.tlsverify"))
        return NWParameters(tls: tls, tcp: .init())
    }

    private func buildHTTPRequest(
        method: String,
        path: String,
        headers: [String: String],
        body: Data
    ) -> Data {
        var text = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
        text += "Content-Length: \(body.count)\r\n"
        for (k, v) in headers {
            text += "\(k): \(v)\r\n"
        }
        text += "\r\n"
        var data = Data(text.utf8)
        data.append(body)
        return data
    }

    private func sendTLSHTTPRequest(
        port: UInt16,
        expectedCertSHA256: String,
        rawRequest: Data
    ) throws -> (statusCode: Int, body: Data) {
        let params = makePinnedTLSParameters(expectedCertSHA256: expectedCertSHA256)
        let conn = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port)!,
            using: params
        )
        let queue = DispatchQueue(label: "com.sundeck.test.http")
        let readySem = DispatchSemaphore(value: 0)
        var readyErr: Error?

        conn.stateUpdateHandler = { state in
            if case .ready = state {
                readySem.signal()
            } else if case .failed(let err) = state {
                readyErr = err
                readySem.signal()
            }
        }
        conn.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5.0)
        if let readyErr { throw readyErr }

        let sendSem = DispatchSemaphore(value: 0)
        conn.send(content: rawRequest, completion: .contentProcessed({ _ in sendSem.signal() }))
        _ = sendSem.wait(timeout: .now() + 5.0)

        var accumulated = Data()
        let readDone = DispatchSemaphore(value: 0)
        func readLoop() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data { accumulated.append(data) }
                if isComplete || error != nil {
                    readDone.signal()
                } else {
                    readLoop()
                }
            }
        }
        readLoop()
        _ = readDone.wait(timeout: .now() + 10.0)
        conn.cancel()

        let delim = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let sep = accumulated.range(of: delim) else {
            throw NSError(domain: "SyncTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing HTTP response headers"])
        }
        let headText = String(data: accumulated.subdata(in: 0..<sep.lowerBound), encoding: .utf8) ?? ""
        let firstLine = headText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let statusCode = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        let body = accumulated.subdata(in: sep.upperBound..<accumulated.endIndex)
        return (statusCode, body)
    }

    private final class LoopbackWSClient: @unchecked Sendable {
        private let conn: NWConnection
        private let queue = DispatchQueue(label: "com.sundeck.test.ws")
        private let codec = WebSocketCodec()
        private let lock = NSLock()
        private var messageQueue: [Data] = []
        private let msgSem = DispatchSemaphore(value: 0)

        init(conn: NWConnection, initialBytes: Data) {
            self.conn = conn
            if !initialBytes.isEmpty {
                feedIncoming(initialBytes)
            }
            startReading()
        }

        func sendText(_ data: Data) throws {
            let frame = WebSocketCodec.encodeClientFrame(opcode: .text, payload: data)
            let sem = DispatchSemaphore(value: 0)
            var sendErr: Error?
            conn.send(content: frame, completion: .contentProcessed({ err in
                sendErr = err
                sem.signal()
            }))
            _ = sem.wait(timeout: .now() + 3.0)
            if let sendErr { throw sendErr }
        }

        func receiveNextTextMessage(timeout: TimeInterval) throws -> Data {
            guard msgSem.wait(timeout: .now() + timeout) == .success else {
                throw NSError(domain: "WSTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for WS frame"])
            }
            lock.lock()
            defer { lock.unlock() }
            return messageQueue.removeFirst()
        }

        func close() {
            conn.cancel()
        }

        private func startReading() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.feedIncoming(data)
                }
                if !isComplete && error == nil {
                    self.startReading()
                }
            }
        }

        private func feedIncoming(_ data: Data) {
            if case .success(let frames) = codec.feed(data, requireMasking: false) {
                for frame in frames where frame.opcode == .text {
                    lock.lock()
                    messageQueue.append(frame.payload)
                    lock.unlock()
                    msgSem.signal()
                }
            }
        }
    }

    private func connectWebSocket(
        port: UInt16,
        expectedCertSHA256: String,
        token: String,
        clientId: String
    ) throws -> LoopbackWSClient {
        let params = makePinnedTLSParameters(expectedCertSHA256: expectedCertSHA256)
        let conn = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port)!,
            using: params
        )
        let queue = DispatchQueue(label: "com.sundeck.test.wsconnect")
        let readySem = DispatchSemaphore(value: 0)
        var readyErr: Error?

        conn.stateUpdateHandler = { state in
            if case .ready = state {
                readySem.signal()
            } else if case .failed(let err) = state {
                readyErr = err
                readySem.signal()
            }
        }
        conn.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5.0)
        if let readyErr { throw readyErr }

        let key = Data((0..<16).map { UInt8($0) }).base64EncodedString()
        let upgradeReq =
            "GET /api/v1/ws HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(port)\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: \(key)\r\n" +
            "Sec-WebSocket-Version: 13\r\n" +
            "Authorization: Bearer \(token)\r\n" +
            "X-Client-Id: \(clientId)\r\n\r\n"

        let sendSem = DispatchSemaphore(value: 0)
        conn.send(content: Data(upgradeReq.utf8), completion: .contentProcessed({ _ in sendSem.signal() }))
        _ = sendSem.wait(timeout: .now() + 3.0)

        var buf = Data()
        let delim = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let recvSem = DispatchSemaphore(value: 0)
        func readHandshake() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                if let data { buf.append(data) }
                if buf.range(of: delim) != nil || data == nil {
                    recvSem.signal()
                } else {
                    readHandshake()
                }
            }
        }
        readHandshake()
        _ = recvSem.wait(timeout: .now() + 3.0)

        guard let sep = buf.range(of: delim),
              let head = String(data: buf.subdata(in: 0..<sep.lowerBound), encoding: .utf8),
              head.contains("101 Switching Protocols") else {
            throw NSError(domain: "WSTest", code: 3, userInfo: [NSLocalizedDescriptionKey: "WebSocket upgrade failed"])
        }
        let trailing = buf.subdata(in: sep.upperBound..<buf.endIndex)
        return LoopbackWSClient(conn: conn, initialBytes: trailing)
    }
}
