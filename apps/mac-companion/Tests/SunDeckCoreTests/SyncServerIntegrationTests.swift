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
    func testGrantedBinaryTransfersKeepBothAndDoNotCommitFailedUploads() throws {
        let temp = FileManager.default.temporaryDirectory.path
        let base = URL(fileURLWithPath: temp.hasPrefix("/var/") ? "/private" + temp : temp)
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("报告.txt")
        let original = Data("Local original".utf8)
        try original.write(to: target)
        let server = try SyncServer(config: SyncServerConfig(listenPort: 0, inboxPath: base.path),
            configURL: base.appendingPathComponent("config"), tlsDirectoryURL: base.appendingPathComponent("tls"),
            pairingStorageURL: base.appendingPathComponent("paired"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()))
        try server.start()
        defer { server.stop() }
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256
        let id = UUID().uuidString
        let pair = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: id, name: "Controller")
        try server.setSharedFolder(folder, allowedClientIds: [id])
        let observedTransfer = expectation(description: "Host publishes the controller identity during a G2 file transfer")
        observedTransfer.assertForOverFulfill = false
        server.onSnapshotChange = { snapshot in
            if snapshot.fileTransferClientIds.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
                observedTransfer.fulfill()
            }
        }

        func request(_ endpoint: String, body: Data = Data(), headers: [String: String] = [:],
                     token: String? = nil) throws -> (Int, Data) {
            var auth = headers
            auth["Authorization"] = "Bearer " + (token ?? pair.token)
            return try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest: buildHTTPRequest(
                method: endpoint == "roots" ? "GET" : "POST", path: "/api/v1/fs/" + endpoint,
                headers: auth, body: body))
        }
        let roots = try JSONSerialization.jsonObject(with: request("roots").1) as? [String: [[String: String]]]
        let root = try XCTUnwrap(roots?["roots"]?.first?["root_id"])
        let statBody = try JSONSerialization.data(withJSONObject: ["root_id": root, "paths": ["报告.txt"]])
        let statReply = try request("stat-batch", body: statBody)
        let stat = try JSONSerialization.jsonObject(with: statReply.1) as? [String: [[String: Any]]]
        let revision = try XCTUnwrap(stat?["entries"]?.first?["revision"] as? String)
        let download = try JSONSerialization.data(withJSONObject: ["root_id": root, "path": "报告.txt", "revision": revision])
        let fetched = try request("download", body: download)
        XCTAssertEqual(fetched.0, 200)
        XCTAssertEqual(fetched.1, original)
        try Data("Changed".utf8).write(to: target, options: .atomic)
        XCTAssertEqual(try request("download", body: download).0, 409)

        let incoming = Data(repeating: 0xAB, count: 130_000)
        func upload(_ data: Data, path: String = "报告.txt", match: Bool = true,
                    requireAbsent: Bool = false, replaceRevision: String? = nil,
                    token: String? = nil) throws -> (Int, Data) {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            var fields: [String: Any] = ["root_id": root, "path": path, "transfer_id": UUID().uuidString,
                "size_bytes": data.count, "sha256": match ? digest : String(repeating: "a", count: 64),
                "conflict": replaceRevision == nil ? "keep_both" : "overwrite"]
            if let replaceRevision { fields["revision"] = replaceRevision }
            let metadata = Base64URLCodec.encodeUnpadded(try JSONSerialization.data(withJSONObject: fields))
            var headers = ["X-SunDeck-Metadata": metadata]
            if requireAbsent { headers["X-SunDeck-Require-Absent"] = "1" }
            return try request("upload", body: data, headers: headers, token: token)
        }
        let ungranted = try pairSessionClient(server, id: UUID().uuidString)
        XCTAssertEqual(try upload(Data(), replaceRevision: revision, token: ungranted).0, 403)
        XCTAssertEqual(try upload(Data(), replaceRevision: revision).0, 409)
        let refreshed = try JSONSerialization.jsonObject(with: request("stat-batch", body: statBody).1)
            as? [String: [[String: Any]]]
        let freshRevision = try XCTUnwrap(refreshed?["entries"]?.first?["revision"] as? String)
        XCTAssertNotEqual(revision, freshRevision)
        XCTAssertEqual(try upload(Data(), replaceRevision: freshRevision).0, 409)
        XCTAssertEqual(try Data(contentsOf: target), Data("Changed".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["报告.txt"])
        let conflict = try upload(incoming, requireAbsent: true)
        XCTAssertEqual(conflict.0, 409)
        XCTAssertTrue(String(decoding: conflict.1, as: UTF8.self).contains("FS_CONFLICT"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["报告.txt"])
        let uploaded = try upload(incoming)
        XCTAssertEqual(uploaded.0, 201)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("报告 (1).txt")), incoming)
        XCTAssertEqual(try Data(contentsOf: target), Data("Changed".utf8))
        XCTAssertEqual(try upload(Data(), path: "empty", requireAbsent: true).0, 201)
        XCTAssertEqual(try upload(incoming, path: "failed", match: false).0, 422)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       ["报告.txt", "报告 (1).txt", "empty"])
        wait(for: [observedTransfer], timeout: 1.0)

    }

    func testReclaimCancelsAnAdmittedUploadAndPreservesPairing() throws {
        let (server, root) = try makeSessionServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let physicalRoot = root.path.hasPrefix("/var/") ? "/private" + root.path : root.path
        let folder = URL(fileURLWithPath: physicalRoot).appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let token = try pairSessionClient(server, id: id)
        try server.setSharedFolder(folder, allowedClientIds: [id])
        let port = server.currentListeningPort(), fingerprint = server.identityBundle.certSHA256
        let rootsResponse = try sendTLSHTTPRequest(port: port, expectedCertSHA256: fingerprint,
            rawRequest: buildHTTPRequest(method: "GET", path: "/api/v1/fs/roots",
                headers: ["Authorization": "Bearer \(token)"], body: Data()))
        let roots = try JSONSerialization.jsonObject(with: rootsResponse.body) as? [String: [[String: String]]]
        let rootId = try XCTUnwrap(roots?["roots"]?.first?["root_id"])
        let payload = Data(repeating: 0xAB, count: 256 * 1024)
        let fields: [String: Any] = ["root_id": rootId, "path": "incomplete.bin",
            "transfer_id": UUID().uuidString, "size_bytes": payload.count,
            "sha256": ClipboardMonitor.sha256Hex(payload), "conflict": "keep_both"]
        let metadata = Base64URLCodec.encodeUnpadded(try JSONSerialization.data(withJSONObject: fields))
        let connection = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)),
            using: makePinnedTLSParameters(expectedCertSHA256: fingerprint))
        let admitted = expectation(description: "Mac sees the authenticated upload")
        let reclaimed = expectation(description: "Reclaim removes upload activity")
        admitted.assertForOverFulfill = false
        reclaimed.assertForOverFulfill = false
        server.onSnapshotChange = { snapshot in
            if snapshot.fileTransferClientIds.contains(id) { admitted.fulfill() }
            if snapshot.remoteDataPaused && snapshot.fileTransferClientIds.isEmpty { reclaimed.fulfill() }
        }
        connection.start(queue: DispatchQueue(label: "com.sundeck.test.partial-upload"))
        defer { connection.cancel() }
        let head = "POST /api/v1/fs/upload HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SunDeck-Generation: 2\r\n" +
            "Authorization: Bearer \(token)\r\nContent-Type: application/octet-stream\r\n" +
            "Content-Length: \(payload.count)\r\nX-SunDeck-Metadata: \(metadata)\r\n\r\n"
        connection.send(content: Data(head.utf8) + payload.prefix(4096), completion: .contentProcessed { _ in })
        wait(for: [admitted], timeout: 5)
        server.reclaimRemoteData()
        wait(for: [reclaimed], timeout: 5)
        let afterReclaim = try connectWebSocket(port: port, expectedCertSHA256: fingerprint, token: token, clientId: id)
        defer { afterReclaim.close() }
        let reconnected = try readObject(afterReclaim)
        XCTAssertEqual((reconnected["state"] as? [String: Any])?["remote_data_paused"] as? Bool, true)
        XCTAssertEqual(server.currentSnapshot().pairedClients.count, 1)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, try !FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testSharedFolderRequiresExplicitGrantAndNeverFollowsLinks() throws {
        let tempPath = FileManager.default.temporaryDirectory.path
        let physicalTemp = tempPath.hasPrefix("/var/") ? "/private" + tempPath : tempPath
        let base = URL(fileURLWithPath: physicalTemp).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let shared = base.appendingPathComponent("Projects")
        let nested = shared.appendingPathComponent(".ssh")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: nested.appendingPathComponent("key"))
        try Data("regular".utf8).write(to: shared.appendingPathComponent("notes.txt"))
        let big = shared.appendingPathComponent("over-limit")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let sparse = try FileHandle(forWritingTo: big)
        try sparse.truncate(atOffset: 4_294_967_297)
        try sparse.close()
        try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent("alias"),
            withDestinationURL: nested)
        let server = try SyncServer(config: SyncServerConfig(listenPort: 0, inboxPath: base.path),
            configURL: base.appendingPathComponent("config"), tlsDirectoryURL: base.appendingPathComponent("tls"),
            pairingStorageURL: base.appendingPathComponent("paired"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()))
        try server.start()
        defer { server.stop() }
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256
        let a = UUID().uuidString, b = UUID().uuidString
        let first = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: a, name: "Same")
        let second = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: b, name: "Same")
        func request(_ endpoint: String, _ token: String, _ fields: [String: Any]? = nil) throws -> (Int, Data) {
            let body = try fields.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
            return try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest: buildHTTPRequest(
                method: fields == nil ? "GET" : "POST", path: "/api/v1/fs/" + endpoint,
                headers: ["Authorization": "Bearer " + token], body: body))
        }
        func roots(_ token: String) throws -> [[String: String]] {
            let (status, data) = try request("roots", token)
            XCTAssertEqual(status, 200)
            return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["roots"] as? [[String: String]])
        }
        XCTAssertTrue(try roots(first.token).isEmpty)
        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: first.token, clientId: a)
        defer { ws.close() }
        let initial = try readObject(ws)
        XCTAssertEqual(initial["type"] as? String, "remote_state_sync")
        try server.setSharedFolder(shared, allowedClientIds: [a])
        let changed = try readObject(ws)
        XCTAssertEqual(changed["type"] as? String, "file_access_changed")
        XCTAssertEqual(changed["server_id"] as? String, server.config.serverId)
        server.broadcastHostState(reason: .sessionChanged)
        let videoActivity = try readObject(ws)
        XCTAssertEqual(videoActivity["type"] as? String, "remote_state_sync")
        XCTAssertTrue(try roots(second.token).isEmpty)
        let id = try XCTUnwrap(roots(first.token).first?["root_id"])
        let requestFields: [String: Any] = ["root_id": id, "path": "", "show_hidden": true]
        let result = try request("list", first.token, requestFields)
        XCTAssertEqual(result.0, 200)
        let text = String(decoding: result.1, as: UTF8.self)
        XCTAssertTrue(text.contains("notes.txt"))
        XCTAssertTrue(text.contains("4294967297"))
        XCTAssertFalse(text.contains("alias"))
        XCTAssertFalse(text.contains(".ssh"))
        XCTAssertFalse(text.contains(base.path))
        XCTAssertEqual(try request("list", second.token, requestFields).0, 403)
        for path in ["../escape", ".ssh/key", "alias/key"] {
            XCTAssertEqual(try request("stat-batch", first.token, ["root_id": id, "paths": [path]]).0, 403)
        }
        XCTAssertEqual(try request("mkdir", first.token, ["root_id": id, "path": "New"]).0, 201)
        XCTAssertEqual(try request("mkdir", first.token, ["root_id": id, "path": ""]).0, 403)
        XCTAssertEqual(try request("mkdir", first.token, ["root_id": id, "path": "New"]).0, 409)
        let renewed = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: a, name: "Same")
        XCTAssertTrue(try roots(renewed.token).isEmpty)
        XCTAssertEqual(try request("list", first.token, requestFields).0, 401)
        try server.setSharedFolder(shared, allowedClientIds: [a, b])
        let smaller = shared.appendingPathComponent("New")
        try server.setSharedFolder(smaller, allowedClientIds: [b])
        XCTAssertTrue(try roots(renewed.token).isEmpty)
        XCTAssertNotEqual(try roots(second.token).first?["root_id"], id)
        XCTAssertEqual(try request("list", second.token, requestFields).0, 403)
        try server.setSharedFolder(shared, allowedClientIds: [])
        XCTAssertTrue(try roots(renewed.token).isEmpty)
        XCTAssertEqual(try request("list", renewed.token, requestFields).0, 403)
    }

    func testWebSocketRejectsAnIdentityDifferentFromTheBearer() throws {
        let (server, root) = try makeSessionServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let token = try pairSessionClient(server, id: UUID().uuidString)
        let request = Data(("GET /api/v1/ws HTTP/1.1\r\nHost: localhost\r\nX-SunDeck-Generation: 2\r\n" +
            "Authorization: Bearer \(token)\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n" +
            "Sec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA==\r\nX-Client-Id: \(UUID().uuidString)\r\n\r\n").utf8)
        let response = try sendTLSHTTPRequestFull(port: server.currentListeningPort(),
            expectedCertSHA256: server.identityBundle.certSHA256, rawRequest: request)
        XCTAssertEqual(response.statusCode, 403)
        XCTAssertTrue(String(decoding: response.body, as: UTF8.self).contains("SESSION_NOT_OWNER"))
    }

    func testSessionIntentWithoutEvidenceStaysUnknownAndOnlyItsBearerCanRequery() throws {
        let (server, root) = try makeSessionServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let firstId = UUID().uuidString
        let secondId = UUID().uuidString
        let firstToken = try pairSessionClient(server, id: firstId)
        let secondToken = try pairSessionClient(server, id: secondId)
        let serverId = server.config.serverId
        let sessionId = UUID().uuidString
        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256
        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: firstToken, clientId: firstId)
        defer { ws.close() }
        _ = try ws.receiveNextTextMessage(timeout: 3)
        XCTAssertFalse(server.currentSnapshot().videoStatusUnverified)
        XCTAssertNil(server.currentSnapshot().viewingClientId)
        XCTAssertNil(server.currentSnapshot().clipboardClientId)
        try sendSessionIntent(ws, serverId: serverId, clientId: secondId, sessionId: sessionId)
        XCTAssertEqual(try readObject(ws)["type"] as? String, "error")
        try sendSessionIntent(ws, serverId: serverId, clientId: firstId, sessionId: sessionId)
        let pending = try readObject(ws)
        XCTAssertEqual(pending["status"] as? String, "pending")
        XCTAssertTrue(pending["reason"] is NSNull)
        let unknown = try readObject(ws)
        XCTAssertEqual(unknown["status"] as? String, "unknown")
        XCTAssertEqual(unknown["reason"] as? String, "unknown")
        XCTAssertTrue(server.currentSnapshot().videoStatusUnverified)
        XCTAssertNil(server.currentSnapshot().viewingClientId)
        XCTAssertNil(server.currentSnapshot().clipboardClientId)

        let update: [String: Any] = [
            "type": "remote_control_request", "request_id": UUID().uuidString, "action": "update",
            "timestamp": 25, "session_id": sessionId, "changes": ["keymap_paused": true]
        ]
        try ws.sendText(JSONSerialization.data(withJSONObject: update))
        let rejected = try readObject(ws)
        XCTAssertEqual(rejected["status"] as? String, "rejected")
        XCTAssertEqual((rejected["error"] as? [String: Any])?["code"] as? String, "SESSION_NOT_OWNER")
        XCTAssertEqual((rejected["state"] as? [String: Any])?["keymap_paused"] as? Bool, false)

        let own = try querySession(server, token: firstToken, id: sessionId)
        XCTAssertEqual(own.statusCode, 200)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: own.body) as? [String: String])
        XCTAssertEqual(state["type"], "session_state")
        XCTAssertEqual(state["server_id"], serverId)
        XCTAssertEqual(state["client_id"], firstId)
        XCTAssertEqual(state["session_id"], sessionId)
        XCTAssertEqual(state["status"], "unknown")
        let other = try querySession(server, token: secondToken, id: sessionId)
        XCTAssertEqual(other.statusCode, 403)
        XCTAssertFalse(String(decoding: other.body, as: UTF8.self).contains(firstId.lowercased()))
    }

    func testLocalReclaimReportsUnknownAndPausesDataUntilLocalResume() throws {
        let sessionId = UUID().uuidString.lowercased()
        let newSessionId = UUID().uuidString.lowercased()
        let (server, root) = try makeSessionServer(confirming: [sessionId, newSessionId])
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let clientId = UUID().uuidString
        let token = try pairSessionClient(server, id: clientId)
        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256
        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: token, clientId: clientId)
        defer { ws.close() }
        _ = try readObject(ws)
        try sendSessionIntent(ws, serverId: server.config.serverId, clientId: clientId, sessionId: sessionId)
        XCTAssertEqual(try readObject(ws)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(ws)["status"] as? String, "confirmed")

        server.reclaimRemoteData()
        let recovered = try readObject(ws)
        XCTAssertEqual(recovered["type"] as? String, "session_state")
        XCTAssertEqual(recovered["status"] as? String, "unknown")
        XCTAssertEqual(recovered["reason"] as? String, "unknown")
        XCTAssertEqual(recovered["session_id"] as? String, sessionId)
        let dataState = try readObject(ws)
        XCTAssertEqual(dataState["type"] as? String, "remote_state_sync")
        XCTAssertEqual((dataState["state"] as? [String: Any])?["remote_data_paused"] as? Bool, true)
        XCTAssertTrue(server.currentSnapshot().remoteDataPaused)
        XCTAssertEqual(server.currentSnapshot().connectedClientCount, 1)
        XCTAssertTrue(server.currentSnapshot().videoStatusUnverified)
        XCTAssertNil(server.currentSnapshot().viewingClientId)
        XCTAssertNil(server.currentSnapshot().clipboardClientId)

        let readback = try querySession(server, token: token, id: sessionId)
        XCTAssertEqual(readback.statusCode, 200)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: readback.body) as? [String: Any])?["status"] as? String,
            "unknown")

        let blocked = try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest: buildHTTPRequest(
            method: "POST", path: "/api/v1/blobs", headers: [
                "Authorization": "Bearer \(token)", "Content-Type": "image/png"
            ], body: Data([0x01])))
        XCTAssertEqual(blocked.statusCode, 403)
        XCTAssertTrue(String(decoding: blocked.body, as: UTF8.self).contains("SESSION_NOT_OWNER"))

        // Resuming data does not reactivate the old session.
        server.resumeRemoteData()
        let resumed = try readObject(ws)
        XCTAssertEqual(resumed["type"] as? String, "remote_state_sync")
        XCTAssertNil((resumed["state"] as? [String: Any])?["remote_data_paused"])
        try sendSessionIntent(ws, serverId: server.config.serverId, clientId: clientId, sessionId: sessionId)
        let oldSession = try readObject(ws)
        XCTAssertEqual(oldSession["status"] as? String, "unknown")
        XCTAssertFalse(server.currentSnapshot().remoteDataPaused)
        try sendSessionIntent(ws, serverId: server.config.serverId, clientId: clientId, sessionId: newSessionId)
        XCTAssertEqual(try readObject(ws)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(ws)["status"] as? String, "confirmed")
    }

    func testClipboardIsExchangedOnlyWithTheConfirmedSameNameCompanion() throws {
        let sessionId = UUID().uuidString.lowercased()
        let nextSessionId = UUID().uuidString.lowercased()
        let pasteboard = TestPasteboard()
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        let (server, root) = try makeSessionServer(confirming: [sessionId, nextSessionId], clipboardMonitor: monitor)
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }

        let a = UUID().uuidString
        let b = UUID().uuidString
        let tokenA = try pairSessionClient(server, id: a)
        let tokenB = try pairSessionClient(server, id: b)
        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256
        let wsA = try connectWebSocket(port: port, expectedCertSHA256: fp, token: tokenA, clientId: a)
        let wsB = try connectWebSocket(port: port, expectedCertSHA256: fp, token: tokenB, clientId: b)
        defer { wsA.close(); wsB.close() }
        _ = try readObject(wsA)
        _ = try readObject(wsB)

        func confirm(_ ws: LoopbackWSClient, clientId: String, sessionId: String, status: String) throws {
            try sendSessionIntent(ws, serverId: server.config.serverId, clientId: clientId, sessionId: sessionId)
            XCTAssertEqual(try readObject(ws)["status"] as? String, "pending")
            XCTAssertEqual(try readObject(ws)["status"] as? String, status)
        }
        func sendText(_ text: String, from ws: LoopbackWSClient, origin: String) throws -> ClipboardAck {
            let frame = ClipboardTextSync(sha256: ClipboardMonitor.normalizeTextAndHash(text).sha256,
                payloadUTF8: text, originDeviceId: origin)
            try ws.sendText(ClipboardWSMessage.textSync(frame).encode())
            let data = try ws.receiveNextTextMessage(timeout: 3)
            guard case .ack(let ack) = try ClipboardWSMessage.decodeStrict(from: data) else {
                return try XCTUnwrap(nil as ClipboardAck?, "Expected clipboard_ack")
            }
            XCTAssertEqual(ack.id, frame.id)
            return ack
        }
        func assertNoClipboard(_ ws: LoopbackWSClient, file: StaticString = #filePath, line: UInt = #line) throws {
            try ws.sendText(ClipboardWSMessage.ping(WsPingFrame(timestamp: 1)).encode())
            XCTAssertEqual(try readObject(ws)["type"] as? String, "pong", file: file, line: line)
        }

        XCTAssertEqual(try sendText("Standby", from: wsB, origin: b).error?.code, .sessionNotOwner)
        XCTAssertNil(pasteboard.text)
        try confirm(wsB, clientId: b, sessionId: UUID().uuidString, status: "unknown")
        try confirm(wsA, clientId: a, sessionId: sessionId, status: "confirmed")
        XCTAssertEqual(server.currentSnapshot().viewingClientId, a)
        XCTAssertEqual(server.currentSnapshot().clipboardClientId, a)
        XCTAssertEqual(try sendText("Spoofed identity", from: wsA, origin: b).error?.code, .sessionNotOwner)
        XCTAssertEqual(try sendText("Unknown owner", from: wsB, origin: b).error?.code, .sessionNotOwner)
        XCTAssertEqual(try sendText("A to Mac", from: wsA, origin: a).status, .applied)
        XCTAssertEqual(pasteboard.text, "A to Mac")
        monitor.pollOnce()
        try assertNoClipboard(wsA)
        try assertNoClipboard(wsB)

        _ = pasteboard.writeText("Mac to A")
        monitor.pollOnce()
        XCTAssertEqual(try readObject(wsA)["payload_utf8"] as? String, "Mac to A")
        try assertNoClipboard(wsB)

        func blobRequest(_ method: String, _ path: String, token: String, body: Data = Data()) throws
            -> (statusCode: Int, body: Data) {
            try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest: buildHTTPRequest(
                method: method, path: path,
                headers: ["Authorization": "Bearer \(token)", "Content-Type": "image/png"], body: body))
        }
        func sendImage(_ data: Data, from ws: LoopbackWSClient, origin: String) throws -> ClipboardAckStatus {
            let hash = ClipboardMonitor.sha256Hex(data)
            let frame = ClipboardImageRefSync(mime: "image/png", sha256: hash,
                fileURL: "/api/v1/blobs/\(hash)", sizeBytes: data.count, originDeviceId: origin)
            try ws.sendText(ClipboardWSMessage.imageSync(frame).encode())
            let ack = try readObject(ws)
            XCTAssertEqual(ack["id"] as? String, frame.id)
            return try XCTUnwrap(ClipboardAckStatus(rawValue: ack["status"] as? String ?? ""))
        }

        let remoteImage = Data([1, 2, 3, 4])
        XCTAssertEqual(try blobRequest("POST", "/api/v1/blobs", token: tokenB, body: remoteImage).statusCode, 403)
        XCTAssertEqual(try blobRequest("POST", "/api/v1/blobs", token: tokenA, body: remoteImage).statusCode, 201)
        XCTAssertEqual(try sendImage(remoteImage, from: wsB, origin: b), .rejected)
        XCTAssertNil(pasteboard.png)
        XCTAssertEqual(try sendImage(remoteImage, from: wsA, origin: a), .applied)
        XCTAssertEqual(pasteboard.png, remoteImage)
        monitor.pollOnce()
        try assertNoClipboard(wsA)
        try assertNoClipboard(wsB)

        let localImage = Data([4, 3, 2, 1])
        _ = pasteboard.writeImage(localImage, mime: "image/png")
        monitor.pollOnce()
        let path = try XCTUnwrap(try readObject(wsA)["file_url"] as? String)
        XCTAssertEqual(try blobRequest("GET", path, token: tokenB).statusCode, 403)
        XCTAssertEqual(try blobRequest("GET", path, token: tokenA).body, localImage)
        try assertNoClipboard(wsB)

        for secret in ["sundeck://pair?host=mac&pin=123456", "Activation: SUNDECK1.payload.signature"] {
            let priorText = pasteboard.text
            XCTAssertEqual(try sendText(secret, from: wsA, origin: a).status, .rejected)
            XCTAssertEqual(pasteboard.text, priorText)
            _ = pasteboard.writeText(secret)
            monitor.pollOnce()
            try assertNoClipboard(wsA)
            try assertNoClipboard(wsB)
        }

        server.setClipboardSyncEnabled(false)
        XCTAssertEqual(try readObject(wsA)["type"] as? String, "remote_state_sync")
        XCTAssertEqual(try readObject(wsB)["type"] as? String, "remote_state_sync")
        XCTAssertEqual(try sendText("Paused remote copy", from: wsA, origin: a).error?.code, .sessionNotOwner)
        _ = pasteboard.writeText("Paused local copy")
        server.setClipboardSyncEnabled(true)
        XCTAssertEqual(try readObject(wsA)["type"] as? String, "remote_state_sync")
        XCTAssertEqual(try readObject(wsB)["type"] as? String, "remote_state_sync")
        monitor.pollOnce()
        try assertNoClipboard(wsA)
        try assertNoClipboard(wsB)
        XCTAssertEqual(try blobRequest("GET", path, token: tokenA).statusCode, 404)

        _ = pasteboard.writeImage(localImage, mime: "image/png")
        monitor.pollOnce()
        XCTAssertEqual(try readObject(wsA)["file_url"] as? String, path)

        let revoked = expectation(description: "Only A's file authorization is notified of revocation")
        server.onRemoteClientRevoked = { clientId in
            XCTAssertEqual(clientId, a)
            revoked.fulfill()
        }
        server.revokePairedClient(clientId: a)
        wait(for: [revoked], timeout: 3)
        let rejected = try blobRequest("GET", path, token: tokenA)
        XCTAssertEqual(rejected.statusCode, 401)
        XCTAssertEqual(try JSONDecoder().decode(IPCErrorResponse.self, from: rejected.body).error.code, .authTokenRevoked)
        XCTAssertEqual(server.currentSnapshot().pairedClients.map(\.id), [b])
        XCTAssertEqual(server.currentSnapshot().connectedClientIds, [b])
        try confirm(wsB, clientId: b, sessionId: nextSessionId, status: "confirmed")
        XCTAssertEqual(try blobRequest("GET", path, token: tokenB).statusCode, 404)
        monitor.pollOnce()
        try assertNoClipboard(wsB)
        XCTAssertEqual(try sendText("B to Mac", from: wsB, origin: b).status, .applied)
    }

    private func sendSessionIntent(_ ws: LoopbackWSClient, serverId: String, clientId: String, sessionId: String) throws {
        try ws.sendText(JSONSerialization.data(withJSONObject: [
            "type": "session_intent", "server_id": serverId, "client_id": clientId, "session_id": sessionId
        ]))
    }

    private func readObject(_ ws: LoopbackWSClient) throws -> [String: Any] {
        let data = try ws.receiveNextTextMessage(timeout: 3)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func querySession(_ server: SyncServer, token: String, id: String) throws -> (statusCode: Int, body: Data) {
        try sendTLSHTTPRequest(port: server.currentListeningPort(),
            expectedCertSHA256: server.identityBundle.certSHA256, rawRequest: buildHTTPRequest(
                method: "GET", path: "/api/v1/session/\(id)", headers: ["Authorization": "Bearer \(token)"],
                body: Data()))
    }

    private func makeSessionServer(
        confirming sessionIds: Set<String> = [], clipboardMonitor: ClipboardMonitor? = nil
    ) throws -> (SyncServer, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let server = try SyncServer(config: SyncServerConfig(listenPort: 0, inboxPath: root.path),
            configURL: root.appendingPathComponent("config.json"),
            tlsDirectoryURL: root.appendingPathComponent("tls"),
            pairingStorageURL: root.appendingPathComponent("pair.json"),
            clipboardMonitor: clipboardMonitor ?? ClipboardMonitor(pasteboard: TestPasteboard()), advertiseBonjour: false)
        if !sessionIds.isEmpty {
            server.sessionOwnershipEvidence = { identity, _ in sessionIds.contains(identity.sessionId) }
        }
        try server.start()
        return (server, root)
    }

    private func pairSessionClient(_ server: SyncServer, id: String) throws -> String {
        let request = PairRequest(pin: server.refreshPairingPin().pin, clientId: id, clientName: "Shared name",
            clientOS: .windows, clientVersion: "1.0")
        let response = try sendTLSHTTPRequest(port: server.currentListeningPort(),
            expectedCertSHA256: server.identityBundle.certSHA256, rawRequest: buildHTTPRequest(
                method: "POST", path: "/api/v1/pair", headers: ["Content-Type": "application/json"],
                body: JSONEncoder().encode(request)))
        XCTAssertEqual(response.statusCode, 200)
        return try JSONDecoder().decode(PairResponse.self, from: response.body).token
    }

    func testNegotiationRejectsOldClientsBeforeBusinessParsing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try SyncServer(
            config: SyncServerConfig(listenPort: 0, inboxPath: root.path),
            configURL: root.appendingPathComponent("config.json"),
            tlsDirectoryURL: root.appendingPathComponent("tls"),
            pairingStorageURL: root.appendingPathComponent("pair.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()))
        try server.start()
        defer { server.stop() }
        func request(_ path: String, _ header: String = "") throws -> (Int, Data) {
            let method = path == "pair" ? "POST" : "GET"
            return try sendTLSHTTPRequest(port: server.currentListeningPort(),
                expectedCertSHA256: server.identityBundle.certSHA256,
                rawRequest: Data("\(method) /api/v1/\(path) HTTP/1.1\r\nHost: localhost\r\n\(header)\r\n".utf8))
        }
        let (code, data) = try request("protocol")
        XCTAssertEqual(code, 200)
        let probe = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(probe["generation"] as? Int, 2)
        XCTAssertEqual(probe["features"] as? [String], ["host_license", "session_owner", "fs"])
        for path in ["ws", "status", "pair"] {
            for header in ["", "X-SunDeck-Generation: 1\r\n", "X-SunDeck-Generation: 2\r\nx-sundeck-generation: 2\r\n"] {
                let (status, error) = try request(path, header)
                XCTAssertEqual(status, 400)
                XCTAssertTrue(String(decoding: error, as: UTF8.self).contains("PROTO_UNSUPPORTED_VERSION"))
            }
        }
        XCTAssertEqual(try request("status", "X-SunDeck-Generation: 2\r\n").0, 401)
    }

    func testPairedClipboardSurvivesFileCutoverAndLegacyInboxIsUntouched() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sync-it-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let inboxDir = tmpRoot.appendingPathComponent("SunDeckInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        let existing = inboxDir.appendingPathComponent("old-receipt.txt")
        let existingContents = Data("Preserve legacy inbox".utf8)
        try existingContents.write(to: existing)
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
        let sessionId = UUID().uuidString.lowercased()
        server.sessionOwnershipEvidence = { identity, _ in identity.sessionId == sessionId }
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
        XCTAssertFalse(String(decoding: pairHTTP.body, as: UTF8.self).contains("license_key"))

        // A rolled-back controller must not invalidate the existing pairing.
        let mixed = try sendTLSHTTPRequest(port: port, expectedCertSHA256: expectedFP,
            rawRequest: Data("DELETE /api/v1/pair HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer \(pairResp.token)\r\n\r\n".utf8))
        XCTAssertEqual(mixed.statusCode, 400)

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
        XCTAssertEqual(statusResp.licenseTier, "trial")
        XCTAssertFalse(String(decoding: statusHTTP.body, as: UTF8.self).contains("license_key"))

        // 3) Connect WSS /api/v1/ws, push Chinese text & image blob from Win -> Mac, and receive Mac -> Win text.
        let wsClient = try connectWebSocket(
            port: port,
            expectedCertSHA256: expectedFP,
            token: pairResp.token,
            clientId: clientId
        )
        defer { wsClient.close() }

        let initialSyncData = try wsClient.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let initialSync) = try ClipboardWSMessage.decodeStrict(from: initialSyncData) else {
            XCTFail("Expected initial remote_state_sync frame upon WebSocket upgrade")
            return
        }
        XCTAssertEqual(initialSync.status, .sync)
        XCTAssertEqual(initialSync.reason, .initialSync)
        XCTAssertNil(initialSync.requestId)
        for data in [pairHTTP.body, statusHTTP.body, initialSyncData] {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let snapshot = obj["state"] as? [String: Any] ?? obj
            XCTAssertEqual(snapshot["server_id"] as? String, config.serverId)
            XCTAssertEqual(snapshot["license_tier"] as? String, "trial")
            XCTAssertEqual(snapshot["trial_days_remaining"] as? Int, 7)
            XCTAssertNotNil(snapshot["trial_expires_at"] as? Int)
        }

        try sendSessionIntent(wsClient, serverId: config.serverId, clientId: clientId, sessionId: sessionId)
        XCTAssertEqual(try readObject(wsClient)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(wsClient)["status"] as? String, "confirmed")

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

        // A formerly valid multipart upload must never write into the old inbox.
        let legacyBytes = Data(repeating: 0x61, count: 256)
        let fileSha = ClipboardMonitor.sha256Hex(legacyBytes)
        let boundary = "----SunDeckIntegrationBoundary"
        var multipart = Data("--\(boundary)\r\n".utf8)
        multipart.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"sample.bin\"\r\n".utf8))
        multipart.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        multipart.append(legacyBytes)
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
                    "X-File-Name": "legacy.bin",
                    "X-File-SHA256": fileSha,
                    "X-File-Size": String(legacyBytes.count)
                ],
                body: multipart
            )
        )
        XCTAssertEqual(uploadHTTP.statusCode, 404)
        XCTAssertEqual(try Data(contentsOf: existing), existingContents)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inboxDir.path), ["old-receipt.txt"])

        let retiredDownload = try sendTLSHTTPRequest(port: port, expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(method: "GET",
                path: "/api/v1/files/download/550e8400-e29b-41d4-a716-446655440999",
                headers: ["Authorization": "Bearer \(pairResp.token)"], body: Data()))
        XCTAssertEqual(retiredDownload.statusCode, 404)

        let retiredOffer = #"{"type":"file_offer","transfer_id":"550e8400-e29b-41d4-a716-446655440999","file_name":"a.bin","size_bytes":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","download_url":"/api/v1/files/download/550e8400-e29b-41d4-a716-446655440999","expires_at":1733100300,"timestamp":1733100000}"#
        let retiredAck = #"{"type":"file_transfer_ack","transfer_id":"550e8400-e29b-41d4-a716-446655440999","status":"accepted","timestamp":1733100000}"#
        for retired in [retiredOffer, retiredAck] {
            try wsClient.sendText(Data(retired.utf8))
            let rejection = try readObject(wsClient)
            XCTAssertEqual(rejection["type"] as? String, "error")
            XCTAssertEqual((rejection["error"] as? [String: Any])?["code"] as? String, "PROTO_BAD_REQUEST")
        }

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

    func testDayEightColdStartActivationAndReadbackOverTLS() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let signing = Curve25519.Signing.PrivateKey()
        let verifier = try Ed25519LicenseVerifier(publicKeyRaw: signing.publicKey.rawRepresentation)
        func key(_ tier: String = "pro", expiry: String = "null") throws -> String {
            let payload = """
            {"license_id":"\(UUID().uuidString)","tier":"\(tier)","issued_at":1700000000,"expires_at":\(expiry),"max_mac_hosts":1,"max_controllers":null}
            """
            let prefix = "SUNDECK1." + Base64URLCodec.encodeUnpadded(Data(payload.utf8))
            return prefix + "." + Base64URLCodec.encodeUnpadded(try signing.signature(for: Data(prefix.utf8)))
        }
        let dir = root.appendingPathComponent("keys")
        let file = dir.appendingPathComponent("license.key")
        let authority = LicenseManager(storageURL: file, verifier: verifier,
            trialKeychainStore: InMemoryTrialAnchorStore(initialTimestamp: 1_750_000_000),
            trialDefaultsStore: InMemoryTrialAnchorStore(),
            now: { Date(timeIntervalSince1970: 1_750_604_800) })
        let config = SyncServerConfig(listenPort: 0, inboxPath: root.path)
        let server = try SyncServer(config: config, configURL: root.appendingPathComponent("config"),
            tlsDirectoryURL: root.appendingPathComponent("tls"), pairingStorageURL: root.appendingPathComponent("pair"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()), licenseManager: authority)
        try server.start()
        defer { server.stop() }
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256
        let id = UUID().uuidString
        let pair = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: id, name: "Day 8")
        XCTAssertEqual(pair.licenseTier, "expired")
        XCTAssertEqual(pair.trialExpiresAt, 1_750_604_800)
        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pair.token, clientId: id)
        defer { ws.close() }
        func nextState() throws -> RemoteStateSync {
            let data = try ws.receiveNextTextMessage(timeout: 3)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("SUNDECK1."))
            guard case .remoteStateSync(let msg) = try ClipboardWSMessage.decodeStrict(from: data)
            else { throw CocoaError(.coderInvalidValue) }
            return msg
        }
        XCTAssertEqual(try nextState().state.licenseTier, "expired")
        @discardableResult
        func request(_ method: String, _ path: String, key: String? = nil, target: String? = nil,
                     authenticated: Bool = true, status: Int = 200, error: String? = nil) throws -> Data {
            let body = try key.map { try JSONEncoder().encode(["server_id": target ?? pair.serverId, "license_key": $0]) }
            var headers = ["Content-Type": "application/json"]
            if authenticated { headers["Authorization"] = "Bearer " + pair.token }
            let res = try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest:
                buildHTTPRequest(method: method, path: "/api/v1/" + path, headers: headers, body: body ?? Data()))
            XCTAssertEqual(res.statusCode, status)
            let text = String(decoding: res.body, as: UTF8.self)
            XCTAssertFalse(text.contains("SUNDECK1."))
            if let error { XCTAssertTrue(text.contains(error)) }
            return res.body
        }
        try ws.sendText(ClipboardWSMessage.remoteControlRequest(RemoteControlRequest(
            requestId: UUID().uuidString, action: .update,
            changes: RemoteControlChanges(keymapPaused: true), sessionId: UUID().uuidString)).encode())
        let rejected = try nextState()
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertEqual(rejected.error?.code, .licenseProRequired)
        XCTAssertFalse(rejected.state.keymapPaused)
        try request("POST", "fs/upload", status: 403, error: "LICENSE_PRO_REQUIRED")
        let endpoint = "license/activate", valid = try key()
        try request("POST", endpoint, key: valid, authenticated: false, status: 401)
        try request("POST", endpoint, key: valid, target: UUID().uuidString, status: 409, error: "LICENSE_TARGET_MISMATCH")
        try request("POST", endpoint, key: valid + "x", status: 422, error: "LICENSE_KEY_INVALID")
        try request("POST", endpoint, key: key(expiry: "1700000001"), status: 422, error: "LICENSE_KEY_INVALID")
        try Data().write(to: dir)
        try request("POST", endpoint, key: valid, status: 500, error: "LICENSE_STORAGE_FAILED")
        try FileManager.default.removeItem(at: dir)
        func status() throws -> ServerStatusResponse {
            try JSONDecoder().decode(ServerStatusResponse.self, from: request("GET", "status"))
        }
        XCTAssertEqual(try status().licenseTier, "expired")
        // Treat the first successful reply as lost. Recover from the durable state.
        try request("POST", endpoint, key: valid)
        let changed = try nextState()
        XCTAssertEqual(changed.reason, .licenseChanged)
        XCTAssertEqual(changed.state.licenseTier, "pro")
        XCTAssertTrue(LicenseManager(storageURL: file, verifier: verifier).currentSnapshot().isPro)
        XCTAssertEqual(try status().licenseTier, "pro")
        let replay = try request("POST", endpoint, key: valid)
        XCTAssertTrue(try XCTUnwrap(JSONSerialization.jsonObject(with: replay) as? [String: Any])["trial_expires_at"] is NSNull)
        try request("POST", endpoint, key: key("free"), status: 422, error: "LICENSE_KEY_INVALID")
        try request("POST", endpoint, key: key(expiry: "4102444800"), status: 422, error: "LICENSE_KEY_INVALID")
        XCTAssertEqual(try status().licenseTier, "pro")
        try ws.sendText(ClipboardWSMessage.remoteControlRequest(RemoteControlRequest(
            requestId: UUID().uuidString, action: .getState)).encode())
        XCTAssertEqual(try nextState().reason, .query)
        try request("DELETE", "pair")
        try request("GET", "status", status: 401)
    }

    func testPairAndStatusNeverExposeSignedLicense() throws {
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
            licenseManager: licenseManager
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
        XCTAssertFalse(String(decoding: pairHTTP.body, as: UTF8.self).contains("license_key"))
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
        XCTAssertFalse(String(decoding: statusHTTP.body, as: UTF8.self).contains("license_key"))
        XCTAssertTrue(statusResp.capabilities.fileDownload)
        XCTAssertTrue(statusResp.capabilities.remoteControl)
    }

    func testRemoteControlGetStateUpdateAndBroadcastToSecondClient() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-rc-it-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let mockDisplayDriver = IntegrationMockDisplayDriver()
        let powerMgr = PowerAssertionManager(driver: IntegrationNoOpPowerDriver())
        let displayMgr = VirtualDisplayManager(
            driver: mockDisplayDriver,
            powerManager: powerMgr,
            dynamicHiDPIAllowed: { true },
            persistentStandby: true
        )
        displayMgr.ensureStandbyDisplay()
        _ = displayMgr.sessionStart(
            SessionStartRequest(clientWidth: 2560, clientHeight: 1600, clientFPS: 120, scaleMode: .auto),
            enableWatchdog: false
        )
        defer { displayMgr.shutdown() }

        let inputInterceptor = MacInputInterceptor(
            logger: StructuredLogger(logFileURL: tmpRoot.appendingPathComponent("test.log"), component: "test"),
            store: MacInputPreferencesStore(fileURL: tmpRoot.appendingPathComponent("input_prefs.json")),
            uuOfficeAllowed: true
        )

        let bridge = SyncRemoteControlBridge.live(
            displayManager: displayMgr,
            inputInterceptor: inputInterceptor,
            powerManager: powerMgr
        )
        let server = try SyncServer(
            config: SyncServerConfig(listenPort: 0, inboxPath: tmpRoot.appendingPathComponent("Inbox").path),
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls"),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()),
            remoteControlBridge: bridge
        )
        let testSessionId = UUID().uuidString.lowercased()
        server.sessionOwnershipEvidence = { identity, _ in identity.sessionId == testSessionId }
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256

        // Pair client A and client B
        let (pinA, _) = server.refreshPairingPin()
        let pairA = try performPair(port: port, fp: fp, pin: pinA, clientId: "550e8400-e29b-41d4-a716-446655440010", name: "WinA")
        let (pinB, _) = server.refreshPairingPin()
        let pairB = try performPair(port: port, fp: fp, pin: pinB, clientId: "550e8400-e29b-41d4-a716-446655440011", name: "WinB")

        let wsA = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pairA.token, clientId: "550e8400-e29b-41d4-a716-446655440010")
        defer { wsA.close() }
        let wsB = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pairB.token, clientId: "550e8400-e29b-41d4-a716-446655440011")
        defer { wsB.close() }

        // Drain initial_sync on both
        _ = try wsA.receiveNextTextMessage(timeout: 3.0)
        _ = try wsB.receiveNextTextMessage(timeout: 3.0)

        // 1) get_state
        let getReqId = "550e8400-e29b-41d4-a716-446655440100"
        let getReq = RemoteControlRequest(requestId: getReqId, action: .getState)
        try wsA.sendText(ClipboardWSMessage.remoteControlRequest(getReq).encode())
        let queryRespData = try wsA.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let querySync) = try ClipboardWSMessage.decodeStrict(from: queryRespData) else {
            return XCTFail("Expected remote_state_sync query response")
        }
        XCTAssertEqual(querySync.requestId, getReqId)
        XCTAssertEqual(querySync.status, .sync)
        XCTAssertEqual(querySync.reason, .query)
        XCTAssertTrue(querySync.state.virtualDisplay.active)
        XCTAssertEqual(querySync.state.virtualDisplay.logicalWidth, 1280)

        try sendSessionIntent(wsA, serverId: server.config.serverId,
            clientId: "550e8400-e29b-41d4-a716-446655440010", sessionId: testSessionId)
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "confirmed")

        // Local Mac settings are outside the G2 write whitelist even for a confirmed owner.
        let hostOnlyUpdate = RemoteControlRequest(action: .update,
            changes: RemoteControlChanges(clipboardSyncEnabled: false), sessionId: testSessionId)
        try wsA.sendText(ClipboardWSMessage.remoteControlRequest(hostOnlyUpdate).encode())
        let hostOnlyRejection = try readObject(wsA)
        XCTAssertEqual((hostOnlyRejection["error"] as? [String: Any])?["code"] as? String,
            "CONTROL_UNSUPPORTED_FIELD")
        XCTAssertTrue(server.currentSnapshot().clipboardSyncEnabled)

        // 2) update multiple fields from WinA -> applied to WinA + host_changed broadcast to WinB
        let updReqId = "550e8400-e29b-41d4-a716-446655440101"
        let updReq = RemoteControlRequest(
            requestId: updReqId,
            action: .update,
            changes: RemoteControlChanges(
                keymapMode: .macPhysical,
                keymapPaused: true,
                displayScaleMode: .hidpi1_5x
            ),
            sessionId: testSessionId
        )
        try wsA.sendText(ClipboardWSMessage.remoteControlRequest(updReq).encode())

        let ackAData = try wsA.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let appliedA) = try ClipboardWSMessage.decodeStrict(from: ackAData) else {
            return XCTFail("Expected applied remote_state_sync on WinA")
        }
        XCTAssertEqual(appliedA.requestId, updReqId)
        XCTAssertEqual(appliedA.status, .applied)
        XCTAssertEqual(appliedA.reason, .controlRequest)
        XCTAssertEqual(appliedA.state.keymapMode, .macPhysical)
        XCTAssertTrue(appliedA.state.keymapPaused)
        XCTAssertEqual(appliedA.state.displayScaleMode, .hidpi1_5x)
        XCTAssertEqual(appliedA.state.virtualDisplay.logicalWidth, 1706)

        let pushBData = try wsB.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let hostChangedB) = try ClipboardWSMessage.decodeStrict(from: pushBData) else {
            return XCTFail("Expected host_changed broadcast on WinB")
        }
        XCTAssertNil(hostChangedB.requestId)
        XCTAssertEqual(hostChangedB.status, .sync)
        XCTAssertEqual(hostChangedB.reason, .hostChanged)
        XCTAssertEqual(hostChangedB.state.displayScaleMode, .hidpi1_5x)
        XCTAssertEqual(hostChangedB.state.keymapMode, .macPhysical)

        // A standby companion cannot update even when it knows the owner's session ID.
        try wsB.sendText(ClipboardWSMessage.remoteControlRequest(updReq).encode())
        let standbyRejection = try readObject(wsB)
        XCTAssertEqual((standbyRejection["error"] as? [String: Any])?["code"] as? String, "SESSION_NOT_OWNER")

        // 3) Host-initiated change on Mac -> proactively broadcast to both WinA and WinB
        inputInterceptor.setMode(.bypass)
        server.broadcastHostState(reason: .hostChanged)
        let hostPushA = try wsA.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let syncA) = try ClipboardWSMessage.decodeStrict(from: hostPushA) else {
            return XCTFail("Expected proactive host_changed on WinA")
        }
        XCTAssertEqual(syncA.state.keymapMode, .bypass)

        // Replacing the WebSocket voids the former connection's confirmed session.
        let replacement = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pairA.token,
            clientId: "550e8400-e29b-41d4-a716-446655440010")
        defer { replacement.close() }
        let replacementInitial = try readObject(replacement)
        XCTAssertEqual((replacementInitial["state"] as? [String: Any])?["keymap_paused"] as? Bool, false)
        try sendSessionIntent(replacement, serverId: server.config.serverId,
            clientId: "550e8400-e29b-41d4-a716-446655440010", sessionId: testSessionId)
        XCTAssertEqual(try readObject(replacement)["status"] as? String, "unknown")
        try replacement.sendText(ClipboardWSMessage.remoteControlRequest(updReq).encode())
        let staleRejection = try readObject(replacement)
        XCTAssertEqual((staleRejection["error"] as? [String: Any])?["code"] as? String, "SESSION_NOT_OWNER")
    }

    func testRemoteControlAtomicPreValidationAndStrictLicenseGate() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-rc-gate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let licenseManager = LicenseManager(
            storageURL: tmpRoot.appendingPathComponent("license.key"),
            strictGateEnforced: true
        )
        let mockDisplayDriver = IntegrationMockDisplayDriver()
        let powerMgr = PowerAssertionManager(driver: IntegrationNoOpPowerDriver())
        let displayMgr = VirtualDisplayManager(
            driver: mockDisplayDriver,
            powerManager: powerMgr,
            dynamicHiDPIAllowed: { licenseManager.currentSnapshot().entitlements.dynamicHiDPI },
            persistentStandby: true
        )
        displayMgr.ensureStandbyDisplay()
        defer { displayMgr.shutdown() }

        let inputInterceptor = MacInputInterceptor(
            logger: StructuredLogger(logFileURL: tmpRoot.appendingPathComponent("test.log"), component: "test"),
            store: MacInputPreferencesStore(fileURL: tmpRoot.appendingPathComponent("input_prefs.json")),
            uuOfficeAllowed: licenseManager.currentSnapshot().entitlements.uuOfficeKeymap
        )
        let bridge = SyncRemoteControlBridge.live(
            displayManager: displayMgr,
            inputInterceptor: inputInterceptor,
            powerManager: powerMgr
        )
        let server = try SyncServer(
            config: SyncServerConfig(listenPort: 0, inboxPath: tmpRoot.appendingPathComponent("Inbox").path),
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls"),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()),
            remoteControlBridge: bridge,
            licenseManager: licenseManager
        )
        let testSessionId = UUID().uuidString.lowercased()
        server.sessionOwnershipEvidence = { identity, _ in identity.sessionId == testSessionId }
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256
        let (pin, _) = server.refreshPairingPin()
        let pairResp = try performPair(port: port, fp: fp, pin: pin, clientId: "550e8400-e29b-41d4-a716-446655440020", name: "WinFree")

        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pairResp.token, clientId: "550e8400-e29b-41d4-a716-446655440020")
        defer { ws.close() }
        _ = try ws.receiveNextTextMessage(timeout: 3.0)

        try sendSessionIntent(ws, serverId: server.config.serverId,
            clientId: "550e8400-e29b-41d4-a716-446655440020", sessionId: testSessionId)
        XCTAssertEqual(try readObject(ws)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(ws)["status"] as? String, "confirmed")

        // A license rejection must leave pause unchanged.
        let reqId1 = "550e8400-e29b-41d4-a716-446655440201"
        let req1 = RemoteControlRequest(
            requestId: reqId1,
            action: .update,
            changes: RemoteControlChanges(keymapMode: .uuOffice, keymapPaused: true), sessionId: testSessionId
        )
        try ws.sendText(ClipboardWSMessage.remoteControlRequest(req1).encode())
        let resp1Data = try ws.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let rej1) = try ClipboardWSMessage.decodeStrict(from: resp1Data) else {
            return XCTFail("Expected rejected remote_state_sync")
        }
        XCTAssertEqual(rej1.requestId, reqId1)
        XCTAssertEqual(rej1.status, .rejected)
        XCTAssertEqual(rej1.error?.code, .licenseProRequired)
        XCTAssertEqual(rej1.rejectedFields, [.keymapMode])
        XCTAssertFalse(rej1.state.keymapPaused)

        // 2) Display scale change while standby -> CONTROL_DISPLAY_NOT_ACTIVE
        let reqId2 = "550e8400-e29b-41d4-a716-446655440202"
        let req2 = RemoteControlRequest(
            requestId: reqId2,
            action: .update,
            changes: RemoteControlChanges(displayScaleMode: .native1x), sessionId: testSessionId
        )
        try ws.sendText(ClipboardWSMessage.remoteControlRequest(req2).encode())
        let resp2Data = try ws.receiveNextTextMessage(timeout: 3.0)
        guard case .remoteStateSync(let rej2) = try ClipboardWSMessage.decodeStrict(from: resp2Data) else {
            return XCTFail("Expected rejected remote_state_sync")
        }
        XCTAssertEqual(rej2.status, .rejected)
        XCTAssertEqual(rej2.error?.code, .controlDisplayNotActive)
        XCTAssertEqual(rej2.rejectedFields, [.displayScaleMode])
    }

    func testStrictLicenseGateReturnsLicenseProRequiredAcrossAllPaths() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-strict-pro-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let licenseManager = LicenseManager(
            storageURL: tmpRoot.appendingPathComponent("license.key"),
            strictGateEnforced: true
        )
        let server = try SyncServer(
            config: SyncServerConfig(listenPort: 0, inboxPath: tmpRoot.appendingPathComponent("Inbox").path),
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls"),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()),
            licenseManager: licenseManager
        )
        let sessionId = UUID().uuidString.lowercased()
        server.sessionOwnershipEvidence = { identity, _ in identity.sessionId == sessionId }
        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let fp = server.identityBundle.certSHA256
        let (pin, _) = server.refreshPairingPin()
        let pairResp = try performPair(port: port, fp: fp, pin: pin, clientId: "550e8400-e29b-41d4-a716-446655440040", name: "WinStrict1")

        // Second controller pairing blocked with 403 LICENSE_PRO_REQUIRED
        let (pin2, _) = server.refreshPairingPin()
        let pair2Req = PairRequest(
            pin: pin2,
            clientId: "550e8400-e29b-41d4-a716-446655440041",
            clientName: "WinStrict2",
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        let pair2HTTP = try sendTLSHTTPRequestFull(
            port: port,
            expectedCertSHA256: fp,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/pair",
                headers: ["Content-Type": "application/json"],
                body: try JSONEncoder().encode(pair2Req)
            )
        )
        XCTAssertEqual(pair2HTTP.statusCode, 403)
        XCTAssertEqual(try JSONDecoder().decode(IPCErrorResponse.self, from: pair2HTTP.body).error.code, .licenseProRequired)

        // POST /api/v1/blobs -> 403 LICENSE_PRO_REQUIRED
        let blobHTTP = try sendTLSHTTPRequestFull(
            port: port,
            expectedCertSHA256: fp,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/blobs",
                headers: ["Authorization": "Bearer \(pairResp.token)", "Content-Type": "image/png"],
                body: Data([1, 2, 3, 4])
            )
        )
        XCTAssertEqual(blobHTTP.statusCode, 403)
        XCTAssertEqual(try JSONDecoder().decode(IPCErrorResponse.self, from: blobHTTP.body).error.code, .licenseProRequired)

        // POST /api/v1/fs/upload -> 403 LICENSE_PRO_REQUIRED
        let uploadHTTP = try sendTLSHTTPRequestFull(
            port: port,
            expectedCertSHA256: fp,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/fs/upload",
                headers: ["Authorization": "Bearer \(pairResp.token)", "Content-Type": "multipart/form-data; boundary=abc"],
                body: Data("--abc--\r\n".utf8)
            )
        )
        XCTAssertEqual(uploadHTTP.statusCode, 403)
        XCTAssertEqual(try JSONDecoder().decode(IPCErrorResponse.self, from: uploadHTTP.body).error.code, .licenseProRequired)

        // POST /api/v1/fs/download -> 403 LICENSE_PRO_REQUIRED
        let dlHTTP = try sendTLSHTTPRequestFull(
            port: port,
            expectedCertSHA256: fp,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/fs/download",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(dlHTTP.statusCode, 403)
        XCTAssertEqual(try JSONDecoder().decode(IPCErrorResponse.self, from: dlHTTP.body).error.code, .licenseProRequired)

        // WS imageSync -> rejected LICENSE_PRO_REQUIRED
        let ws = try connectWebSocket(port: port, expectedCertSHA256: fp, token: pairResp.token, clientId: "550e8400-e29b-41d4-a716-446655440040")
        defer { ws.close() }
        _ = try ws.receiveNextTextMessage(timeout: 3.0)
        try sendSessionIntent(ws, serverId: server.config.serverId, clientId: "550e8400-e29b-41d4-a716-446655440040",
            sessionId: sessionId)
        XCTAssertEqual(try readObject(ws)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(ws)["status"] as? String, "confirmed")

        let text = "Clipboard after expiry"
        let textFrame = ClipboardTextSync(sha256: ClipboardMonitor.normalizeTextAndHash(text).sha256, payloadUTF8: text)
        try ws.sendText(ClipboardWSMessage.textSync(textFrame).encode())
        let textAck = try readObject(ws)
        XCTAssertEqual(textAck["status"] as? String, "rejected")
        XCTAssertEqual((textAck["error"] as? [String: Any])?["code"] as? String, "LICENSE_PRO_REQUIRED")
        let dummySha = String(repeating: "a", count: 64)
        try ws.sendText(ClipboardWSMessage.imageSync(ClipboardImageRefSync(
            mime: "image/png",
            sha256: dummySha,
            fileURL: "/api/v1/blobs/\(dummySha)",
            sizeBytes: 128
        )).encode())
        let imgAckData = try ws.receiveNextTextMessage(timeout: 3.0)
        guard case .ack(let imgAck) = try ClipboardWSMessage.decodeStrict(from: imgAckData) else {
            return XCTFail("Expected clipboard_ack rejection")
        }
        XCTAssertEqual(imgAck.status, .rejected)
        XCTAssertEqual(imgAck.error?.code, .licenseProRequired)
    }

    private func performPair(
        port: UInt16,
        fp: String,
        pin: String,
        clientId: String,
        name: String
    ) throws -> PairResponse {
        let pairReq = PairRequest(
            pin: pin,
            clientId: clientId,
            clientName: name,
            clientOS: .windows,
            clientVersion: "0.1.0"
        )
        let pairHTTP = try sendTLSHTTPRequestFull(
            port: port,
            expectedCertSHA256: fp,
            rawRequest: buildHTTPRequest(
                method: "POST",
                path: "/api/v1/pair",
                headers: ["Content-Type": "application/json"],
                body: try JSONEncoder().encode(pairReq)
            )
        )
        XCTAssertEqual(pairHTTP.statusCode, 200)
        return try JSONDecoder().decode(PairResponse.self, from: pairHTTP.body)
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
        var text = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SunDeck-Generation: 2\r\nConnection: close\r\n"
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
        let full = try sendTLSHTTPRequestFull(port: port, expectedCertSHA256: expectedCertSHA256, rawRequest: rawRequest)
        return (full.statusCode, full.body)
    }

    private func sendTLSHTTPRequestFull(
        port: UInt16,
        expectedCertSHA256: String,
        rawRequest: Data
    ) throws -> (statusCode: Int, headers: [String: String], body: Data) {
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
        let lines = headText.components(separatedBy: "\r\n")
        let firstLine = lines.first ?? ""
        let parts = firstLine.split(separator: " ")
        let statusCode = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let body = accumulated.subdata(in: sep.upperBound..<accumulated.endIndex)
        return (statusCode, headers, body)
    }

    private final class LoopbackWSClient: @unchecked Sendable {
        private let conn: NWConnection
        private let queue = DispatchQueue(label: "com.sundeck.test.ws")
        private let codec = WebSocketCodec()
        private let lock = NSLock()
        private var messageQueue: [Data] = []
        private let msgSem = DispatchSemaphore(value: 0)
        private let closeSem = DispatchSemaphore(value: 0)
        private var closedCode: UInt16?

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

        func receiveNextCloseCode(timeout: TimeInterval) -> UInt16? {
            if closeSem.wait(timeout: .now() + timeout) == .timedOut {
                return nil
            }
            lock.lock()
            defer { lock.unlock() }
            return closedCode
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
                for frame in frames {
                    if frame.opcode == .text {
                        lock.lock()
                        messageQueue.append(frame.payload)
                        lock.unlock()
                        msgSem.signal()
                    } else if frame.opcode == .close {
                        let code: UInt16? = frame.payload.count >= 2
                            ? (UInt16(frame.payload[frame.payload.startIndex]) << 8) | UInt16(frame.payload[frame.payload.startIndex + 1])
                            : nil
                        lock.lock()
                        if closedCode == nil { closedCode = code }
                        lock.unlock()
                        closeSem.signal()
                    }
                }
            }
        }
    }

    private func connectWebSocket(
        port: UInt16,
        expectedCertSHA256: String,
        token: String,
        clientId: String,
        path: String = "/api/v1/ws"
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
            "GET \(path) HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(port)\r\n" +
            "Upgrade: websocket\r\nX-SunDeck-Generation: 2\r\n" +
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

    func testWebSocketDisconnectAndUnpairImmediatelyEmitUpdatedSnapshots() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sync-disconnect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let inboxDir = tmpRoot.appendingPathComponent("SunDeckInbox", isDirectory: true)
        let config = SyncServerConfig(
            listenPort: 0,
            clipboardSyncEnabled: true,
            notifyOnFileReceived: false,
            revealInFinder: false,
            inboxPath: inboxDir.path,
            serverId: "7c9e6679-7425-40de-944b-e07fc1f90ae7"
        )
        let server = try SyncServer(
            config: config,
            configURL: tmpRoot.appendingPathComponent("sync_config.json"),
            tlsDirectoryURL: tmpRoot.appendingPathComponent("tls", isDirectory: true),
            pairingStorageURL: tmpRoot.appendingPathComponent("paired_clients.json"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()),
            advertiseBonjour: false
        )

        let snapLock = NSLock()
        var latestSnapshot: SyncServerSnapshot?
        let disconnectExp = expectation(description: "snapshot emitted after WS disconnect")
        var waitingForDisconnect = false

        server.onSnapshotChange = { snap in
            snapLock.lock()
            latestSnapshot = snap
            let shouldFulfill = waitingForDisconnect && snap.connectedClientCount == 0
            if shouldFulfill {
                waitingForDisconnect = false
            }
            snapLock.unlock()
            if shouldFulfill {
                disconnectExp.fulfill()
            }
        }

        try server.start()
        defer { server.stop() }

        let port = server.currentListeningPort()
        let expectedFP = server.identityBundle.certSHA256
        let (pin, _) = server.refreshPairingPin()
        let clientId = "550e8400-e29b-41d4-a716-446655440099"
        let pairBody = try JSONEncoder().encode(PairRequest(
            pin: pin,
            clientId: clientId,
            clientName: "DESKTOP-WIN",
            clientOS: .windows,
            clientVersion: "0.1.0"
        ))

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

        let wsClient = try connectWebSocket(
            port: port,
            expectedCertSHA256: expectedFP,
            token: pairResp.token,
            clientId: clientId
        )
        _ = try wsClient.receiveNextTextMessage(timeout: 3.0)

        let connectedSnap = server.currentSnapshot()
        XCTAssertEqual(connectedSnap.connectedClientCount, 1)
        XCTAssertEqual(connectedSnap.connectedClientIds, [clientId])

        snapLock.lock()
        waitingForDisconnect = true
        snapLock.unlock()
        wsClient.close()

        wait(for: [disconnectExp], timeout: 3.0)
        snapLock.lock()
        let afterDisconnect = latestSnapshot
        snapLock.unlock()
        XCTAssertEqual(afterDisconnect?.connectedClientCount, 0)
        XCTAssertEqual(afterDisconnect?.connectedClientIds, [])
        XCTAssertEqual(afterDisconnect?.pairedClients.count, 1)

        // Now revoke from Windows via DELETE /api/v1/pair and verify pairedClients becomes empty immediately.
        let unpairHTTP = try sendTLSHTTPRequest(
            port: port,
            expectedCertSHA256: expectedFP,
            rawRequest: buildHTTPRequest(
                method: "DELETE",
                path: "/api/v1/pair",
                headers: ["Authorization": "Bearer \(pairResp.token)"],
                body: Data()
            )
        )
        XCTAssertEqual(unpairHTTP.statusCode, 200)
        let finalSnap = server.currentSnapshot()
        XCTAssertTrue(finalSnap.pairedClients.isEmpty)
        XCTAssertEqual(finalSnap.connectedClientCount, 0)
        XCTAssertTrue(finalSnap.connectedClientIds.isEmpty)
    }
}

private final class IntegrationNoOpPowerDriver: IOPMAssertionDriver, @unchecked Sendable {
    private var nextID: UInt32 = 1
    func createAssertion(kind: PowerAssertionKind, reason: String) throws -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }
    func releaseAssertion(id: UInt32) -> Bool { true }
}

private final class IntegrationMockDisplayDriver: VirtualDisplayDriver, @unchecked Sendable {
    var nextID: CGDirectDisplayID = 50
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

extension SyncServerIntegrationTests {
    func testSingleActiveCompanionControlConfirmsAloneAndBlocksMultiClientOrReclaim() throws {
        let (server, root) = try makeSessionServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        server.allowSingleActiveCompanionControl = true
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256

        let clientA = UUID().uuidString.lowercased()
        let tokenA = try pairSessionClient(server, id: clientA)
        let wsA = try connectWebSocket(port: port, expectedCertSHA256: fp, token: tokenA, clientId: clientA)
        defer { wsA.close() }
        _ = try readObject(wsA) // initial remote_state_sync

        // Single active authenticated companion confirms session control without Sunshine evidence
        let sid1 = UUID().uuidString.lowercased()
        try sendSessionIntent(wsA, serverId: server.config.serverId, clientId: clientA, sessionId: sid1)
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "confirmed")

        // Host reclaim immediately revokes session control and blocks new confirmation until resumed
        server.reclaimRemoteData()
        _ = try readObject(wsA) // session_state unknown
        _ = try readObject(wsA) // remote_state_sync paused
        let sid2 = UUID().uuidString.lowercased()
        try sendSessionIntent(wsA, serverId: server.config.serverId, clientId: clientA, sessionId: sid2)
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(wsA)["status"] as? String, "unknown")

        // After resume, if a second distinct companion is simultaneously connected, ambiguous takeover stays unknown
        server.resumeRemoteData()
        _ = try readObject(wsA) // remote_state_sync resumed
        let clientB = UUID().uuidString.lowercased()
        let tokenB = try pairSessionClient(server, id: clientB)
        let wsB = try connectWebSocket(port: port, expectedCertSHA256: fp, token: tokenB, clientId: clientB)
        defer { wsB.close() }
        _ = try readObject(wsB) // initial remote_state_sync

        let sid3 = UUID().uuidString.lowercased()
        try sendSessionIntent(wsB, serverId: server.config.serverId, clientId: clientB, sessionId: sid3)
        XCTAssertEqual(try readObject(wsB)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(wsB)["status"] as? String, "unknown")
    }

    func testDualControlAndCursorChannelsIsolateReplacementAndCloseWith1000() throws {
        let (server, root) = try makeSessionServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        server.allowSingleActiveCompanionControl = true
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256
        let clientId = UUID().uuidString.lowercased()
        let token = try pairSessionClient(server, id: clientId)

        let controlWS = try connectWebSocket(port: port, expectedCertSHA256: fp, token: token, clientId: clientId, path: "/api/v1/ws")
        defer { controlWS.close() }
        _ = try readObject(controlWS) // initial remote_state_sync

        let sid = UUID().uuidString.lowercased()
        try sendSessionIntent(controlWS, serverId: server.config.serverId, clientId: clientId, sessionId: sid)
        XCTAssertEqual(try readObject(controlWS)["status"] as? String, "pending")
        XCTAssertEqual(try readObject(controlWS)["status"] as? String, "confirmed")

        let cursorWS1 = try connectWebSocket(port: port, expectedCertSHA256: fp, token: token, clientId: clientId, path: "/api/v1/cursor/ws")
        defer { cursorWS1.close() }

        // Connecting a second cursor WS replaces only cursorWS1 with close code 1000 (never 1008)
        let cursorWS2 = try connectWebSocket(port: port, expectedCertSHA256: fp, token: token, clientId: clientId, path: "/api/v1/cursor/ws")
        defer { cursorWS2.close() }

        XCTAssertEqual(cursorWS1.receiveNextCloseCode(timeout: 3.0), 1000)

        // Control WS and confirmed session binding must remain untouched and alive
        let binding = server.confirmedControlBinding(clientId: clientId, sessionId: sid)
        XCTAssertNotNil(binding)
        XCTAssertTrue(server.isControlConnectionActive(binding!.controlConnectionId))

        // Revoking the paired client must tear down BOTH channels
        server.revokePairedClient(clientId: clientId)
        XCTAssertEqual(controlWS.receiveNextCloseCode(timeout: 3.0), 1008)
        XCTAssertNotNil(cursorWS2.receiveNextCloseCode(timeout: 3.0))
    }

    func testLoopbackTransfersExactlyFourGiB() throws {
        guard let script = ProcessInfo.processInfo.environment["SUNDECK_G2_SOAK_CLIENT"], !script.isEmpty else {
            throw XCTSkip("Set SUNDECK_G2_SOAK_CLIENT to the absolute path of scripts/test-g2-4gib-client.py.")
        }
        let temp = FileManager.default.temporaryDirectory.path
        let base = URL(fileURLWithPath: temp.hasPrefix("/var/") ? "/private" + temp : temp)
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let shared = base.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let server = try SyncServer(config: SyncServerConfig(listenPort: 0, inboxPath: base.path),
            configURL: base.appendingPathComponent("config"), tlsDirectoryURL: base.appendingPathComponent("tls"),
            pairingStorageURL: base.appendingPathComponent("paired"),
            clipboardMonitor: ClipboardMonitor(pasteboard: TestPasteboard()))
        try server.start()
        defer { server.stop() }
        let port = server.currentListeningPort(), fp = server.identityBundle.certSHA256
        let id = UUID().uuidString
        let pair = try performPair(port: port, fp: fp, pin: server.refreshPairingPin().0, clientId: id, name: "Loopback")
        try server.setSharedFolder(shared, allowedClientIds: [id])
        let request = buildHTTPRequest(method: "GET", path: "/api/v1/fs/roots",
                                       headers: ["Authorization": "Bearer " + pair.token], body: Data())
        let response = try sendTLSHTTPRequest(port: port, expectedCertSHA256: fp, rawRequest: request)
        XCTAssertEqual(response.statusCode, 200)
        let roots = try JSONSerialization.jsonObject(with: response.body) as? [String: [[String: String]]]
        let root = try XCTUnwrap(roots?["roots"]?.first?["root_id"])
        let input = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = ["python3", "-E", script]
        child.standardInput = input
        try child.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: [
            "root": root, "token": pair.token, "fingerprint": fp, "port": port, "server_id": server.config.serverId
        ]))
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
    }
}
