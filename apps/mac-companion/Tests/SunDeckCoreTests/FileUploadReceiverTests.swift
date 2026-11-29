import CryptoKit
import XCTest
@testable import SunDeckCore

final class FileUploadReceiverTests: XCTestCase {
    func testFilenameSanitizerRejectsTraversalAndAcceptsUTF8() {
        let ok = FileUploadSanitizer.sanitizeFilename(percentEncodedHeader: "%E8%AE%BE%E8%AE%A1%E7%A8%BF%20v2.pdf")
        XCTAssertEqual(try? ok.get(), "设计稿 v2.pdf")

        for bad in ["../evil.txt", "sub/evil.txt", "sub\\evil.txt", ".", "..", "%2e%2e%2fevil", "a\0b"] {
            let res = FileUploadSanitizer.sanitizeFilename(percentEncodedHeader: bad)
            if case .failure(let err) = res {
                XCTAssertEqual(err.error.code, .fileInvalidFilename, "Should reject \(bad)")
            } else {
                XCTFail("Expected rejection for \(bad)")
            }
        }
    }

    func testStreamingMultipartSplitChunksDuplicateNamesAndMismatchCleanup() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-upload-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let receiver = FileUploadReceiver(inboxDirectory: tmpDir, maxUploadBytes: 1_048_576)
        let boundary = "----SunDeckBoundary123"
        let payload = Data((0..<131_072).map { UInt8($0 & 0xFF) })
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        var body = Data("--\(boundary)\r\n".utf8)
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"report.bin\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(payload)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let headers = [
            "x-file-name": "%E6%B5%8B%E8%AF%95%20report.bin",
            "x-file-sha256": sha,
            "x-file-size": String(payload.count)
        ]
        let contentType = "multipart/form-data; boundary=\(boundary)"

        // Upload #1 in irregular tiny chunks (including splitting right across boundary).
        let session1 = try receiver.beginStreamingUpload(headers: headers, contentTypeHeader: contentType).get()
        var offset = 0
        while offset < body.count {
            let step = min(37, body.count - offset)
            let err = session1.appendChunk(body.subdata(in: offset..<(offset + step)))
            XCTAssertNil(err)
            offset += step
        }
        let resp1 = try session1.finish().get()
        XCTAssertEqual(resp1.savedName, "测试 report.bin")
        XCTAssertEqual(resp1.sizeBytes, UInt64(payload.count))
        XCTAssertEqual(resp1.sha256, sha)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: resp1.savedPath)), payload)

        // Upload #2 with same filename -> auto-renames to "测试 report (1).bin".
        let session2 = try receiver.beginStreamingUpload(headers: headers, contentTypeHeader: contentType).get()
        XCTAssertNil(session2.appendChunk(body))
        let resp2 = try session2.finish().get()
        XCTAssertEqual(resp2.savedName, "测试 report (1).bin")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resp1.savedPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: resp2.savedPath))

        // Upload #3 with wrong SHA-256 -> FILE_HASH_MISMATCH and no lingering .tmp file.
        var badHeaders = headers
        badHeaders["x-file-sha256"] = String(repeating: "0", count: 64)
        let session3 = try receiver.beginStreamingUpload(headers: badHeaders, contentTypeHeader: contentType).get()
        XCTAssertNil(session3.appendChunk(body))
        if case .failure(let err3) = session3.finish() {
            XCTAssertEqual(err3.error.code, .fileHashMismatch)
        } else {
            XCTFail("Expected FILE_HASH_MISMATCH")
        }

        // Upload #4 exceeding maxUploadBytes -> FILE_TOO_LARGE
        let overPayload = Data(repeating: 0x5A, count: 1_048_577)
        let overSha = SHA256.hash(data: overPayload).map { String(format: "%02x", $0) }.joined()
        var overBody = Data("--\(boundary)\r\n".utf8)
        overBody.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"big.bin\"\r\n\r\n".utf8))
        overBody.append(overPayload)
        overBody.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let overHeaders = [
            "x-file-name": "big.bin",
            "x-file-sha256": overSha
        ]
        let session4 = try receiver.beginStreamingUpload(headers: overHeaders, contentTypeHeader: contentType).get()
        let chunkErr = session4.appendChunk(overBody)
        XCTAssertEqual(chunkErr?.error.code, .fileTooLarge)

        let dirItems = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        XCTAssertFalse(dirItems.contains(where: { $0.hasSuffix(".tmp") }))
    }
}
