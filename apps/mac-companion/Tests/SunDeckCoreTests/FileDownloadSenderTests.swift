import CryptoKit
import Foundation
import XCTest
@testable import SunDeckCore

final class FileDownloadSenderTests: XCTestCase {
    func testSanitizePlainFilenameRejectsTraversalAndControlChars() {
        XCTAssertEqual(try? FileUploadSanitizer.sanitizePlainFilename("report v2.pdf").get(), "report v2.pdf")

        let invalidNames = [
            "",
            "   ",
            ".",
            "..",
            "../secret.txt",
            "dir/file.txt",
            "dir\\file.txt",
            "bad\u{0000}name.txt",
            "bad\u{0007}name.txt",
            String(repeating: "a", count: 256)
        ]
        for bad in invalidNames {
            if case .failure(let err) = FileUploadSanitizer.sanitizePlainFilename(bad) {
                XCTAssertEqual(err.error.code, .fileInvalidFilename)
            } else {
                XCTFail("Expected FILE_INVALID_FILENAME for '\(bad)'")
            }
        }
    }

    func testPrepareOfferRejectsDirectoriesAndExceeding4GiB() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-fds-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let subDir = tmpDir.appendingPathComponent("SomeFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let sender = FileDownloadSender(maxFileBytes: 1024)
        if case .failure(let dirErr) = sender.prepareOffer(fileURL: subDir) {
            XCTAssertEqual(dirErr.error.code, .fileInvalidFilename)
        } else {
            XCTFail("Expected directory rejection per D3")
        }

        let bigFile = tmpDir.appendingPathComponent("too_big.bin")
        try Data(repeating: 0xAB, count: 2048).write(to: bigFile)
        if case .failure(let sizeErr) = sender.prepareOffer(fileURL: bigFile) {
            XCTAssertEqual(sizeErr.error.code, .fileTooLarge)
        } else {
            XCTFail("Expected FILE_TOO_LARGE")
        }
    }

    func testTokenLifecycleExpiryCancelUnreadableConcurrentAndRetries() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-fds-life-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let fileA = tmpDir.appendingPathComponent("a.txt")
        let dataA = Data("hello world".utf8)
        try dataA.write(to: fileA)

        final class ClockBox: @unchecked Sendable {
            var now = Date(timeIntervalSince1970: 1_733_100_000)
        }
        let clock = ClockBox()
        let sender = FileDownloadSender(ttlSeconds: 300, maxRetries: 2, now: { clock.now })

        // 1) Prepare offer + client binding + concurrent guard + 2 retry limit
        let client1 = "550e8400-e29b-41d4-a716-446655440001"
        let client2 = "550e8400-e29b-41d4-a716-446655440002"
        guard case .success(let offerA) = sender.prepareOffer(fileURL: fileA, targetClientId: client1) else {
            return XCTFail("Expected offerA")
        }

        if case .failure(let wrongClient) = sender.beginDownload(transferId: offerA.transferId, clientId: client2) {
            XCTAssertEqual(wrongClient.error.code, .fileOfferNotFound)
        } else {
            XCTFail("Expected wrong client to be rejected")
        }

        guard case .success(let lease1) = sender.beginDownload(transferId: offerA.transferId, clientId: client1) else {
            return XCTFail("Expected lease1")
        }
        try? lease1.fileHandle.close()

        // Concurrent download denied
        if case .failure(let concurrentErr) = sender.beginDownload(transferId: offerA.transferId, clientId: client1) {
            XCTAssertTrue(concurrentErr.error.retryable)
        } else {
            XCTFail("Expected concurrent stream rejection")
        }

        // Fail twice -> still retryable; 3rd failure destroys token
        sender.finishDownload(transferId: offerA.transferId, succeeded: false) // retry 1
        guard case .success(let lease2) = sender.beginDownload(transferId: offerA.transferId, clientId: client1) else {
            return XCTFail("Expected retry 1 lease")
        }
        try? lease2.fileHandle.close()
        sender.finishDownload(transferId: offerA.transferId, succeeded: false) // retry 2
        guard case .success(let lease3) = sender.beginDownload(transferId: offerA.transferId, clientId: client1) else {
            return XCTFail("Expected retry 2 lease")
        }
        try? lease3.fileHandle.close()
        sender.finishDownload(transferId: offerA.transferId, succeeded: false) // retry 3 -> exceeds maxRetries=2
        if case .failure(let exhaustedErr) = sender.beginDownload(transferId: offerA.transferId, clientId: client1) {
            XCTAssertEqual(exhaustedErr.error.code, .fileOfferNotFound)
        } else {
            XCTFail("Expected token cleanup after exceeding retry limit")
        }

        // 2) Active streaming survives expiry sweep, while idle expired offer is cleaned up
        let fileB = tmpDir.appendingPathComponent("b.txt")
        try dataA.write(to: fileB)
        guard case .success(let offerB) = sender.prepareOffer(fileURL: fileB) else {
            return XCTFail("Expected offerB")
        }
        guard case .success(let activeStream) = sender.beginDownload(transferId: offerB.transferId, clientId: nil) else {
            return XCTFail("Expected active stream for offerB")
        }
        defer { try? activeStream.fileHandle.close() }

        let fileC = tmpDir.appendingPathComponent("c.txt")
        try dataA.write(to: fileC)
        guard case .success(let offerC) = sender.prepareOffer(fileURL: fileC) else {
            return XCTFail("Expected offerC")
        }

        clock.now = clock.now.addingTimeInterval(301)
        let swept = sender.sweepExpired()
        XCTAssertEqual(swept, 1) // offerC removed; offerB still streaming!
        if case .failure(let expErr) = sender.beginDownload(transferId: offerC.transferId, clientId: nil) {
            XCTAssertEqual(expErr.error.code, .fileOfferNotFound)
        } else {
            XCTFail("Expected offerC to be swept")
        }
        sender.finishDownload(transferId: offerB.transferId, succeeded: true)
        XCTAssertEqual(sender.activeTokenCount(), 0)

        // 3) Cancel returns 410 FILE_OFFER_CANCELLED if checked while streaming, or cleans up offered
        guard case .success(let offerD) = sender.prepareOffer(fileURL: fileB) else {
            return XCTFail("Expected offerD")
        }
        XCTAssertTrue(sender.cancel(transferId: offerD.transferId))
        XCTAssertEqual(sender.activeTokenCount(), 0)

        // 4) Unreadable / deleted source file returns 500 FILE_SOURCE_UNREADABLE
        guard case .success(let offerE) = sender.prepareOffer(fileURL: fileC) else {
            return XCTFail("Expected offerE")
        }
        try FileManager.default.removeItem(at: fileC)
        if case .failure(let unreadableErr) = sender.beginDownload(transferId: offerE.transferId, clientId: nil) {
            XCTAssertEqual(unreadableErr.error.code, .fileSourceUnreadable)
        } else {
            XCTFail("Expected FILE_SOURCE_UNREADABLE")
        }
    }
}
