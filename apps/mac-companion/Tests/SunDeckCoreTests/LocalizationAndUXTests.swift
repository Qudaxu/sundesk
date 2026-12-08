import Foundation
import XCTest
@testable import SunDeckCore

final class LocalizationAndUXTests: XCTestCase {
    override func tearDown() {
        SunDeckL10n.setOverrideForTesting(nil)
        super.tearDown()
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }

    func testLanguageDetectionDefaultsToEnglishAndDetectsChinese() {
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["ja-JP", "en-US"]), .en)
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["de-DE"]), .en)
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: []), .en)

        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["zh-Hans-CN", "en-US"]), .zhHans)
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["zh-Hant-TW"]), .zhHans)
        XCTAssertEqual(SunDeckLanguagePreference.detectSystemLanguage(preferredLanguages: ["zh"]), .zhHans)

        XCTAssertEqual(SunDeckLanguagePreference.en.resolve(preferredLanguages: ["zh-Hans"]), .en)
        XCTAssertEqual(SunDeckLanguagePreference.zhHans.resolve(preferredLanguages: ["en-US"]), .zhHans)
    }

    func testKeymapDisplayNamesRemoveUUBrandingWhilePreservingWireRawValues() {
        XCTAssertEqual(MacKeymapMode.uuOffice.rawValue, "uu_office")
        XCTAssertEqual(MacKeymapMode.macPhysical.rawValue, "mac_physical")
        XCTAssertEqual(MacKeymapMode.bypass.rawValue, "bypass")

        SunDeckL10n.setOverrideForTesting(.en)
        XCTAssertEqual(MacKeymapMode.uuOffice.displayName, "Windows Shortcuts (Ctrl ↔ ⌘)")
        XCTAssertFalse(containsCJK(MacKeymapMode.uuOffice.displayName))
        XCTAssertFalse(containsCJK(MacKeymapMode.macPhysical.displayName))
        XCTAssertFalse(containsCJK(MacKeymapMode.bypass.displayName))
        for mode in MacKeymapMode.allCases {
            XCTAssertFalse(mode.displayName.localizedCaseInsensitiveContains("uu"))
        }

        SunDeckL10n.setOverrideForTesting(.zhHans)
        XCTAssertEqual(MacKeymapMode.uuOffice.displayName, "Windows 办公快捷键 (Ctrl ↔ ⌘)")
        for mode in MacKeymapMode.allCases {
            XCTAssertFalse(mode.displayName.localizedCaseInsensitiveContains("uu"))
        }
    }

    func testVirtualDisplayStatusFormatterEnAndZh() {
        let streamingHiDPI = VirtualDisplayStateSnapshot(
            activeDisplayId: 42,
            logicalWidth: 1560,
            logicalHeight: 1040,
            physicalWidth: 3120,
            physicalHeight: 2080,
            hiDPI: true,
            refreshRate: 60,
            appName: "Moonlight",
            powerAssertionActive: true,
            isStandby: false,
            scaleMode: .auto
        )
        let enActive = VirtualDisplayStatusFormatter.menuBarStatusLine(for: streamingHiDPI, language: .en)
        XCTAssertEqual(enActive, "Virtual Display: 3120×2080 @ 60Hz HiDPI (1560×1040)")
        XCTAssertFalse(containsCJK(enActive))

        let zhActive = VirtualDisplayStatusFormatter.menuBarStatusLine(for: streamingHiDPI, language: .zhHans)
        XCTAssertEqual(zhActive, "虚拟屏：3120×2080 @ 60Hz HiDPI (1560×1040)")

        let enSettings = VirtualDisplayStatusFormatter.settingsDisplaySummary(for: streamingHiDPI, language: .en)
        XCTAssertEqual(enSettings, "3120×2080 @ 60Hz HiDPI (1560×1040)")

        let standby = VirtualDisplayStateSnapshot(
            activeDisplayId: 42,
            logicalWidth: 1920,
            logicalHeight: 1080,
            hiDPI: false,
            refreshRate: 60,
            appName: nil,
            powerAssertionActive: false,
            isStandby: true,
            scaleMode: .auto
        )
        let enStandby = VirtualDisplayStatusFormatter.menuBarStatusLine(for: standby, language: .en)
        XCTAssertEqual(enStandby, "Virtual Display: Standby (1920×1080 @ 60Hz)")
        XCTAssertFalse(containsCJK(enStandby))

        let enInactive = VirtualDisplayStatusFormatter.menuBarStatusLine(for: .inactive, language: .en)
        XCTAssertFalse(containsCJK(enInactive))
        XCTAssertTrue(enInactive.contains("Standby"))
    }

    func testSunshinePinValidatorSanitizesAndValidates() {
        XCTAssertEqual(SunshinePinValidator.sanitizedDigits("12a34b56"), "1234")
        XCTAssertTrue(SunshinePinValidator.isValidPin("0492"))
        XCTAssertFalse(SunshinePinValidator.isValidPin("049"))
        XCTAssertFalse(SunshinePinValidator.isValidPin("04921"))
        XCTAssertFalse(SunshinePinValidator.isValidPin("12ab"))
        XCTAssertEqual(SunshinePinValidator.resolvedClientName("  iPad Pro  "), "iPad Pro")
        XCTAssertEqual(SunshinePinValidator.resolvedClientName("   "), "Moonlight Device")
    }

    func testLicenseStatusSummariesHaveZeroChineseLeakageInEnglish() {
        SunDeckL10n.setOverrideForTesting(.en)
        let now = Date()
        let states: [TrialState] = [
            .active(daysRemaining: 6, firstLaunchAt: now),
            .reminder(daysRemaining: 2, firstLaunchAt: now),
            .expired(firstLaunchAt: now),
            .licensed
        ]
        for trialState in states {
            let entitlements = LicenseEntitlements(
                effectiveTier: trialState.isLicensed ? .pro : .free,
                trialState: trialState,
                forceStrictGate: false
            )
            let snap = LicenseStatusSnapshot(
                validationState: .unlicensed,
                trialState: trialState,
                entitlements: entitlements,
                hasStoredKey: false
            )
            XCTAssertFalse(containsCJK(snap.statusSummaryText), "Chinese leaked in EN mode: \(snap.statusSummaryText)")
        }
    }

    func testDevicePairingStatusResolverCollectsAllDuplicateSunshineUUIDs() {
        let devices = [
            SunshineRecognizedDevice(uuid: "UUID-1", name: "iPad"),
            SunshineRecognizedDevice(uuid: "UUID-2", name: "iPad"),
            SunshineRecognizedDevice(uuid: "UUID-3", name: "HONOR_OF_QU")
        ]
        let resolved = DevicePairingStatusResolver.resolve(
            sunshineDevices: devices,
            pairedClients: [],
            connectedClientIds: []
        )
        XCTAssertEqual(resolved.count, 2)
        let ipad = resolved.first { $0.name == "iPad" }
        XCTAssertEqual(ipad?.sunshineUUIDs, ["UUID-1", "UUID-2"])
    }
}
