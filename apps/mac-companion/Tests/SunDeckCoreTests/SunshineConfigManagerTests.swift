import XCTest
@testable import SunDeckCore

final class SunshineConfigManagerTests: XCTestCase {
    func testPrepCommandQuotesCLIPathInRenamedAppBundle() {
        let manager = SunshineConfigManager(
            cliExecutablePath: "/Applications/SunDeck Test's.app/Contents/MacOS/sundeck-cli"
        )
        XCTAssertEqual(
            manager.targetGlobalPrepEntry["do"],
            #"'/Applications/SunDeck Test'\''s.app/Contents/MacOS/sundeck-cli' session start"#
        )
        XCTAssertEqual(
            manager.targetGlobalPrepEntry["undo"],
            #"'/Applications/SunDeck Test'\''s.app/Contents/MacOS/sundeck-cli' session stop"#
        )
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-sunshine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testAtomicBackupPreservesCommentsCustomKeysAndMergesPrepCmdIdempotently() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let confURL = dir.appendingPathComponent("sunshine.conf")
        let appsURL = dir.appendingPathComponent("apps.json")
        let original = """
        # My custom sunshine config
        sunshine_name = LivingRoomMac
        min_log_level = info
        address_family = ipv4
        global_prep_cmd = [{"do":"echo custom-before","undo":"echo custom-after"},{"do":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start","undo":"/old/path"}]
        """
        try original.write(to: confURL, atomically: true, encoding: .utf8)

        let appsJSON = """
        {
          "apps": [
            { "name": "Desktop", "exclude-global-prep-cmd": "false" },
            { "name": "LegacyGame", "exclude-global-prep-cmd": "true" }
          ]
        }
        """
        try appsJSON.write(to: appsURL, atomically: true, encoding: .utf8)

        let manager = SunshineConfigManager(
            configURL: confURL,
            appsJSONURL: appsURL,
            cliExecutablePath: "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli"
        )

        let preAudit = manager.auditCurrentConfig()
        XCTAssertTrue(preAudit.configExists)
        XCTAssertFalse(preAudit.backupExists)
        XCTAssertFalse(preAudit.isOfficePresetComplete)
        XCTAssertEqual(preAudit.appsExcludingGlobalPrep, ["LegacyGame"])

        let apply1 = try manager.applyOfficePreset()
        XCTAssertTrue(apply1.backupCreated)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.backupURL.path))
        XCTAssertEqual(apply1.appsExcludingGlobalPrep, ["LegacyGame"])

        // Backup matches byte-for-byte original content.
        let backupText = try String(contentsOf: manager.backupURL, encoding: .utf8)
        XCTAssertEqual(backupText, original)

        let updatedText = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertTrue(updatedText.contains("# My custom sunshine config"))
        XCTAssertTrue(updatedText.contains("sunshine_name = LivingRoomMac"))
        XCTAssertTrue(updatedText.contains("min_log_level = info"))
        XCTAssertTrue(updatedText.contains("address_family = both"))
        XCTAssertTrue(updatedText.contains("encoder = videotoolbox"))
        XCTAssertTrue(updatedText.contains("vt_coder = auto"))
        XCTAssertTrue(updatedText.contains("vt_software = auto"))
        XCTAssertTrue(updatedText.contains("vt_realtime = enabled"))
        XCTAssertTrue(updatedText.contains("hevc_mode = 3"))

        // Custom global_prep_cmd preserved and old SunDeck entry replaced cleanly (exactly 1 SunDeck entry).
        let parsed = manager.parseKeyValues(from: updatedText)
        let prepRaw = try XCTUnwrap(parsed["global_prep_cmd"])
        let prepArr = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(prepRaw.utf8)) as? [[String: Any]]
        )
        XCTAssertEqual(prepArr.count, 2)
        XCTAssertEqual(prepArr[0]["do"] as? String, "echo custom-before")
        XCTAssertEqual(prepArr[1]["do"] as? String, "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start")
        XCTAssertEqual(prepArr[1]["undo"] as? String, "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop")

        // Second apply must be completely idempotent (changedKeys == []).
        let postAudit = manager.auditCurrentConfig()
        XCTAssertTrue(postAudit.isOfficePresetComplete)
        XCTAssertTrue(postAudit.hasSunDeckPrepCommand)

        let apply2 = try manager.applyOfficePreset()
        XCTAssertTrue(apply2.changedKeys.isEmpty)

        // Rollback restores exact original sunshine.conf.
        try manager.restoreFromBackup()
        let restoredText = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertEqual(restoredText, original)
    }

    func testFreshInstallCreatesConfigWithoutFakeBackupAndRejectsRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let confURL = dir.appendingPathComponent("nested/sunshine.conf")
        let manager = SunshineConfigManager(configURL: confURL)

        let result = try manager.applyOfficePreset()
        XCTAssertFalse(result.backupCreated)
        XCTAssertTrue(FileManager.default.fileExists(atPath: confURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.backupURL.path))

        let audit = manager.auditCurrentConfig()
        XCTAssertTrue(audit.isOfficePresetComplete)
        XCTAssertFalse(audit.backupExists)

        XCTAssertThrowsError(try manager.restoreFromBackup())
    }

    func testOnboardingPolicySuppressesAutoPresentAfterCompleteOrSkip() {
        XCTAssertTrue(OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: false,
            allPermissionsGranted: false,
            hasSunDeckPrepCommand: true
        ))
        XCTAssertTrue(OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: false,
            allPermissionsGranted: true,
            hasSunDeckPrepCommand: false
        ))
        XCTAssertFalse(OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: false,
            allPermissionsGranted: true,
            hasSunDeckPrepCommand: true
        ))
        // Once completed or skipped, never auto-present even if permissions/prep are missing.
        XCTAssertFalse(OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: true,
            allPermissionsGranted: false,
            hasSunDeckPrepCommand: false
        ))
        XCTAssertFalse(OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: false,
            allPermissionsGranted: false,
            hasSunDeckPrepCommand: false,
            disableAutoEnv: true
        ))
    }
}
