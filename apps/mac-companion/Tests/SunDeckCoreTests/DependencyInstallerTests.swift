import Foundation
import XCTest
@testable import SunDeckCore

private final class MockCommandRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executablePath: String
        let arguments: [String]
    }

    var calls: [Call] = []
    var handler: ((String, [String]) -> CommandExecutionResult)?

    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandExecutionResult {
        calls.append(Call(executablePath: executablePath, arguments: arguments))
        return handler?(executablePath, arguments) ?? CommandExecutionResult(exitCode: 0)
    }
}

private final class OpenerBox: @unchecked Sendable {
    var urls: [URL] = []
}

private final class MockHTTPFetcher: HTTPFetching, @unchecked Sendable {
    var jsonResponse: (Data, Int) = (Data("{}".utf8), 200)
    var downloadError: Error?
    var downloadedURLs: [URL] = []

    func fetchData(from url: URL, headers: [String: String]) async throws -> (data: Data, statusCode: Int) {
        jsonResponse
    }

    func downloadFile(from url: URL, to destinationURL: URL) async throws {
        downloadedURLs.append(url)
        if let downloadError {
            throw downloadError
        }
        try Data("installer-bytes".utf8).write(to: destinationURL)
    }
}

final class DependencyInstallerTests: XCTestCase {
    func testSelectOfficialSunshineAssetPrefersArm64PkgOverDmgAndRejectsNonGitHub() {
        let payload: [String: Any] = [
            "assets": [
                [
                    "name": "sunshine-macos-arm64.dmg",
                    "browser_download_url": "https://github.com/LizardByte/Sunshine/releases/download/v1.0/sunshine-macos-arm64.dmg"
                ],
                [
                    "name": "sunshine-macos-arm64.pkg",
                    "browser_download_url": "https://github.com/LizardByte/Sunshine/releases/download/v1.0/sunshine-macos-arm64.pkg"
                ],
                [
                    "name": "sunshine-macos-x86_64.pkg",
                    "browser_download_url": "https://github.com/LizardByte/Sunshine/releases/download/v1.0/sunshine-macos-x86_64.pkg"
                ],
                [
                    "name": "sunshine-windows.exe",
                    "browser_download_url": "https://github.com/LizardByte/Sunshine/releases/download/v1.0/sunshine-windows.exe"
                ],
                [
                    "name": "evil-macos-arm64.pkg",
                    "browser_download_url": "https://evil.example.com/evil-macos-arm64.pkg"
                ]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)

        let arm64 = DependencyInstaller.selectOfficialSunshineAsset(from: data, arch: "arm64")
        XCTAssertEqual(arm64?.name, "sunshine-macos-arm64.pkg")

        let x64 = DependencyInstaller.selectOfficialSunshineAsset(from: data, arch: "x86_64")
        XCTAssertEqual(x64?.name, "sunshine-macos-x86_64.pkg")
    }

    func testInstallSunshineDownloadsOfficialPkgAndOpensInstaller() async {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sundeck-inst-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let runner = MockCommandRunner()
        let fetcher = MockHTTPFetcher()
        let releaseJSON: [String: Any] = [
            "assets": [[
                "name": "sunshine-macos-arm64.pkg",
                "browser_download_url": "https://github.com/LizardByte/Sunshine/releases/download/v1.0/sunshine-macos-arm64.pkg"
            ]]
        ]
        fetcher.jsonResponse = (try! JSONSerialization.data(withJSONObject: releaseJSON), 200)

        let openerBox = OpenerBox()
        let installer = DependencyInstaller(
            commandRunner: runner,
            httpFetcher: fetcher,
            opener: { url in
                openerBox.urls.append(url)
                return true
            },
            fileExists: { _ in false }
        )

        let outcome = await installer.installSunshine(
            isAlreadyInstalled: false,
            arch: "arm64",
            tempDirectory: tmpDir
        )

        guard case .installerLaunched(let path) = outcome else {
            return XCTFail("Expected installerLaunched, got \(outcome)")
        }
        XCTAssertTrue(path.hasSuffix("sunshine-macos-arm64.pkg"))
        XCTAssertEqual(openerBox.urls.count, 1)
        XCTAssertEqual(fetcher.downloadedURLs.first?.host, "github.com")
    }

    func testInstallSunshineFallsBackToBrewThenBrowser() async {
        let runner = MockCommandRunner()
        runner.handler = { _, args in
            if args == ["tap", "LizardByte/homebrew"] {
                return CommandExecutionResult(exitCode: 0)
            }
            if args == ["install", "sunshine"] {
                return CommandExecutionResult(exitCode: 0)
            }
            return CommandExecutionResult(exitCode: 1)
        }
        let fetcher = MockHTTPFetcher()
        fetcher.jsonResponse = (Data("{\"assets\":[]}".utf8), 200)

        let brewInstaller = DependencyInstaller(
            commandRunner: runner,
            httpFetcher: fetcher,
            opener: { _ in true },
            fileExists: { path in path == "/opt/homebrew/bin/brew" }
        )
        let brewOutcome = await brewInstaller.installSunshine(isAlreadyInstalled: false)
        XCTAssertEqual(brewOutcome, .brewInstalled)
        XCTAssertEqual(runner.calls.count, 2)

        // When brew is unavailable and release fails, falls back to official browser URL.
        let browserBox = OpenerBox()
        let browserInstaller = DependencyInstaller(
            commandRunner: runner,
            httpFetcher: fetcher,
            opener: { url in
                browserBox.urls.append(url)
                return true
            },
            fileExists: { _ in false }
        )
        let browserOutcome = await browserInstaller.installSunshine(isAlreadyInstalled: false)
        guard case .fallbackToBrowser(let url, _) = browserOutcome else {
            return XCTFail("Expected browser fallback")
        }
        XCTAssertEqual(url, DependencyInstaller.sunshineReleasesWeb)
        XCTAssertEqual(browserBox.urls.first, DependencyInstaller.sunshineReleasesWeb)
    }

    func testParseTailscaleStatusJSONHandlesRunningAndNeedsLogin() {
        let runningJSON = """
        {
          "BackendState": "Running",
          "Self": {
            "HostName": "mac-mini",
            "TailscaleIPs": ["100.100.1.2", "fd7a:115c:a1e0::1"]
          }
        }
        """.data(using: .utf8)!
        let running = DependencyInstaller.parseTailscaleStatusJSON(runningJSON)
        XCTAssertTrue(running.installed)
        XCTAssertEqual(running.state, .running)
        XCTAssertTrue(running.isReady)
        XCTAssertEqual(running.tailscaleIPs, ["100.100.1.2", "fd7a:115c:a1e0::1"])
        XCTAssertEqual(running.hostName, "mac-mini")

        let needsLoginJSON = """
        {
          "BackendState": "NeedsLogin",
          "Self": {
            "HostName": "mac-mini",
            "TailscaleIPs": []
          }
        }
        """.data(using: .utf8)!
        let needsLogin = DependencyInstaller.parseTailscaleStatusJSON(needsLoginJSON)
        XCTAssertEqual(needsLogin.state, .needsLogin)
        XCTAssertFalse(needsLogin.isReady)
    }
}
