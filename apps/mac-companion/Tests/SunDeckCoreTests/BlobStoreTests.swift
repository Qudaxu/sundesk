import CryptoKit
import XCTest
@testable import SunDeckCore

final class BlobStoreTests: XCTestCase {
    func testStoreFetchLimitsAndExpiry() {
        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let store = BlobStore(maxBlobBytes: 1024, maxTotalBytes: 2048, ttlSeconds: 300, now: { current })

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()

        guard case .success(let resp) = store.store(data: png, mime: "image/png", expectedSHA256: sha) else {
            XCTFail("Expected valid PNG blob store")
            return
        }
        XCTAssertEqual(resp.sha256, sha)
        XCTAssertEqual(resp.fileURL, "/api/v1/blobs/\(sha)")
        XCTAssertEqual(resp.sizeBytes, png.count)

        if case .success(let fetched) = store.fetch(sha256: sha) {
            XCTAssertEqual(fetched.data, png)
            XCTAssertEqual(fetched.mime, "image/png")
        } else {
            XCTFail("Expected blob fetch hit")
        }

        // Unsupported MIME -> 415
        if case .failure(let mimeErr) = store.store(data: png, mime: "image/gif") {
            XCTAssertEqual(mimeErr.error.code, .clipboardUnsupportedMime)
        } else {
            XCTFail("Expected CLIPBOARD_UNSUPPORTED_MIME")
        }

        // Too large -> 413
        let big = Data(repeating: 0xAA, count: 1025)
        if case .failure(let bigErr) = store.store(data: big, mime: "image/jpeg") {
            XCTAssertEqual(bigErr.error.code, .clipboardPayloadTooLarge)
        } else {
            XCTFail("Expected CLIPBOARD_PAYLOAD_TOO_LARGE")
        }

        // Hash mismatch -> 422
        if case .failure(let hashErr) = store.store(
            data: png,
            mime: "image/png",
            expectedSHA256: String(repeating: "0", count: 64)
        ) {
            XCTAssertEqual(hashErr.error.code, .clipboardHashMismatch)
        } else {
            XCTFail("Expected CLIPBOARD_HASH_MISMATCH")
        }

        // TTL Expiry -> 404
        current = current.addingTimeInterval(301)
        if case .failure(let notFoundErr) = store.fetch(sha256: sha) {
            XCTAssertEqual(notFoundErr.error.code, .clipboardBlobNotFound)
        } else {
            XCTFail("Expected CLIPBOARD_BLOB_NOT_FOUND after TTL expiry")
        }
    }
}
