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
        XCTAssertTrue(updatedText.contains("ping_timeout = 30000"))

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

    func testPingTimeoutUpgradesLowValuePreservesHigherCustomAndRollsBack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let confURL = dir.appendingPathComponent("sunshine.conf")
        let lowConfig = """
        address_family = both
        encoder = videotoolbox
        vt_coder = auto
        vt_software = auto
        vt_realtime = enabled
        hevc_mode = 3
        ping_timeout = 10000
        global_prep_cmd = [{"do":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start","undo":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop"}]
        """
        try lowConfig.write(to: confURL, atomically: true, encoding: .utf8)

        let manager = SunshineConfigManager(
            configURL: confURL,
            cliExecutablePath: "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli"
        )

        let preAudit = manager.auditCurrentConfig()
        XCTAssertFalse(preAudit.isOfficePresetComplete)
        XCTAssertEqual(preAudit.currentPingTimeout, "10000")

        let applyRes = try manager.applyOfficePreset()
        XCTAssertTrue(applyRes.backupCreated)
        XCTAssertEqual(applyRes.changedKeys, ["ping_timeout"])
        let parsed = manager.parseKeyValues(from: try String(contentsOf: confURL, encoding: .utf8))
        XCTAssertEqual(parsed["ping_timeout"], "30000")
        XCTAssertTrue(manager.auditCurrentConfig().isOfficePresetComplete)

        // Idempotent when custom value >= 30000 is already present.
        let higherCustom = """
        address_family = both
        encoder = videotoolbox
        vt_coder = auto
        vt_software = auto
        vt_realtime = enabled
        hevc_mode = 3
        ping_timeout = 45000
        global_prep_cmd = [{"do":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session start","undo":"/Applications/SunDeck.app/Contents/MacOS/sundeck-cli session stop"}]
        """
        try higherCustom.write(to: confURL, atomically: true, encoding: .utf8)
        let customAudit = manager.auditCurrentConfig()
        XCTAssertTrue(customAudit.isOfficePresetComplete)
        XCTAssertEqual(customAudit.currentPingTimeout, "45000")
        let customApply = try manager.applyOfficePreset()
        XCTAssertTrue(customApply.changedKeys.isEmpty)

        // Rollback restores original 10000 value from sunshine.conf.bak.
        try manager.restoreFromBackup()
        let restored = manager.parseKeyValues(from: try String(contentsOf: confURL, encoding: .utf8))
        XCTAssertEqual(restored["ping_timeout"], "10000")
    }

    func testSunshineVersionAdvisorDetectsLegacyReleasesAndCellarPaths() {
        XCTAssertEqual(
            SunshineVersionAdvisor.parseVersionFromCellarPath("/opt/homebrew/Cellar/sunshine/2025.122.141614/bin/sunshine"),
            "2025.122.141614"
        )
        XCTAssertEqual(
            SunshineVersionAdvisor.parseVersionFromCellarPath("/usr/local/Cellar/sunshine/0.23.1/bin/sunshine"),
            "0.23.1"
        )
        XCTAssertNil(SunshineVersionAdvisor.parseVersionFromCellarPath("/Applications/Sunshine.app/Contents/MacOS/sunshine"))

        XCTAssertEqual(
            SunshineVersionAdvisor.evaluateUpdateHint(installed: true, detectedVersion: "2025.122.141614", language: .en),
            .upToDate(version: "2025.122.141614")
        )

        let legacyEn = SunshineVersionAdvisor.evaluateUpdateHint(installed: true, detectedVersion: "v0.23.1", language: .en)
        guard case .updateRecommended(let ver, let msgEn, let url) = legacyEn else {
            return XCTFail("Expected .updateRecommended for v0.23.1, got \(String(describing: legacyEn))")
        }
        XCTAssertEqual(ver, "0.23.1")
        XCTAssertEqual(url, SunshineVersionAdvisor.officialReleasesURL)
        XCTAssertTrue(msgEn.contains("0.23.1"))
        XCTAssertFalse(msgEn.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })

        let unknownZh = SunshineVersionAdvisor.evaluateUpdateHint(installed: true, detectedVersion: nil, language: .zhHans)
        guard case .checkRecommended(let msgZh, _) = unknownZh else {
            return XCTFail("Expected .checkRecommended when version unknown")
        }
        XCTAssertTrue(msgZh.contains("官方 Sunshine"))
        XCTAssertNil(SunshineVersionAdvisor.evaluateUpdateHint(installed: false, detectedVersion: "0.23.1", language: .en))
    }
}
