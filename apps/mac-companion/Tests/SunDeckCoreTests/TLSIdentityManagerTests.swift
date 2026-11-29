import XCTest
@testable import SunDeckCore

final class TLSIdentityManagerTests: XCTestCase {
    func testCreateAndReloadIdentityPreservesCertFingerprint() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-tls-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let manager = TLSIdentityManager(storageDirectory: tmpDir)
        let first = try manager.loadOrCreateIdentity()
        XCTAssertTrue(SyncValidation.isValidLowercaseSHA256(first.certSHA256))
        XCTAssertFalse(first.certificateDER.isEmpty)

        // Verify restricted permissions on stored artifacts.
        let p12Path = tmpDir.appendingPathComponent("identity.p12").path
        let attrs = try FileManager.default.attributesOfItem(atPath: p12Path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // Reloading must yield the exact same certificate and fingerprint.
        let second = try manager.loadOrCreateIdentity()
        XCTAssertEqual(second.certSHA256, first.certSHA256)
        XCTAssertEqual(second.certificateDER, first.certificateDER)
    }
}
