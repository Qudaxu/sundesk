import AppKit
import Foundation

public struct CommandExecutionResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol CommandRunning: Sendable {
    func run(executablePath: String, arguments: [String], timeout: TimeInterval) async throws -> CommandExecutionResult
}

public struct DefaultCommandRunner: CommandRunning {
    public init() {}

    public func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval = 120
    ) async throws -> CommandExecutionResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let lock = NSLock()
                var resumed = false

                let timeoutItem = DispatchWorkItem {
                    if process.isRunning {
                        process.terminate()
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

                do {
                    try process.run()

                    final class PipeDataBox: @unchecked Sendable {
                        var outData = Data()
                        var errData = Data()
                    }
                    let box = PipeDataBox()
                    let readGroup = DispatchGroup()

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        box.outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }
                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        box.errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }

                    process.waitUntilExit()
                    readGroup.wait()
                    timeoutItem.cancel()

                    let stdout = String(data: box.outData, encoding: .utf8) ?? ""
                    let stderr = String(data: box.errData, encoding: .utf8) ?? ""

                    lock.lock()
                    defer { lock.unlock() }
                    if !resumed {
                        resumed = true
                        continuation.resume(returning: CommandExecutionResult(
                            exitCode: process.terminationStatus,
                            stdout: stdout,
                            stderr: stderr
                        ))
                    }
                } catch {
                    timeoutItem.cancel()
                    lock.lock()
                    defer { lock.unlock() }
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}

public protocol HTTPFetching: Sendable {
    func fetchData(from url: URL, headers: [String: String]) async throws -> (data: Data, statusCode: Int)
    func downloadFile(from url: URL, to destinationURL: URL) async throws
}

public struct DefaultHTTPFetcher: HTTPFetching {
    public init() {}

    public func fetchData(from url: URL, headers: [String: String] = [:]) async throws -> (data: Data, statusCode: Int) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }

    public func downloadFile(from url: URL, to destinationURL: URL) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let req = URLRequest(url: url, timeoutInterval: 120)
        let (tempURL, resp) = try await session.download(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw NSError(
                domain: "com.sundeck.installer",
                code: status,
                userInfo: [NSLocalizedDescriptionKey: SunDeckL10n.t(
                    "Failed to download official installer (HTTP \(status)).",
                    zh: "下载官方安装包失败（HTTP \(status)）。"
                )]
            )
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)
    }
}

public struct OfficialReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL

    public init(name: String, downloadURL: URL) {
        self.name = name
        self.downloadURL = downloadURL
    }
}

public enum DependencyInstallOutcome: Equatable, Sendable {
    case alreadyInstalled
    case installerLaunched(path: String)
    case brewInstalled
    case fallbackToBrowser(url: URL, reason: String)
}

public enum MacTailscaleState: Equatable, Sendable {
    case notInstalled
    case needsLogin
    case stopped
    case running
}

public struct MacTailscaleStatus: Equatable, Sendable {
    public let installed: Bool
    public let state: MacTailscaleState
    public let tailscaleIPs: [String]
    public let hostName: String?

    public var isReady: Bool {
        installed && state == .running && !tailscaleIPs.isEmpty
    }

    public init(installed: Bool, state: MacTailscaleState, tailscaleIPs: [String], hostName: String?) {
        self.installed = installed
        self.state = state
        self.tailscaleIPs = tailscaleIPs
        self.hostName = hostName
    }
}

/// Official upstream dependency detector & guided installer for Sunshine and Tailscale.
/// Strictly complies with GPL-3.0 isolation: never embeds or redistributes upstream binaries.
public final class DependencyInstaller: @unchecked Sendable {
    public static let sunshineReleasesAPI = URL(string: "https://api.github.com/repos/LizardByte/Sunshine/releases/latest")!
    public static let sunshineReleasesWeb = URL(string: "https://github.com/LizardByte/Sunshine/releases/latest")!
    public static let tailscaleMacDownloadWeb = URL(string: "https://tailscale.com/download/mac")!
    public static let tailscalePkgURL = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg")!

    private let commandRunner: CommandRunning
    private let httpFetcher: HTTPFetching
    private let logger: StructuredLogger?
    private let opener: @Sendable (URL) -> Bool
    private let fileExists: @Sendable (String) -> Bool

    public init(
        commandRunner: CommandRunning = DefaultCommandRunner(),
        httpFetcher: HTTPFetching = DefaultHTTPFetcher(),
        logger: StructuredLogger? = nil,
        opener: @escaping @Sendable (URL) -> Bool = { url in
            NSWorkspace.shared.open(url)
        },
        fileExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: path)
        }
    ) {
        self.commandRunner = commandRunner
        self.httpFetcher = httpFetcher
        self.logger = logger
        self.opener = opener
        self.fileExists = fileExists
    }

    public static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public func detectSunshine() -> SunshineInstallDiagnostics {
        SystemDiagnostics.detectSunshineInstallation()
    }

    public func detectTailscaleBinaryPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        var candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir), isDirectory: true)
                    .appendingPathComponent("tailscale", isDirectory: false)
                    .path
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates.first { fileExists($0) }
    }

    public func detectBrewPath() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { fileExists($0) }
    }

    /// Selects the official macOS `.pkg` or `.dmg` release asset matching the host CPU architecture.
    public static func selectOfficialSunshineAsset(
        from releaseJSON: Data,
        arch: String = currentArchitecture()
    ) -> OfficialReleaseAsset? {
        guard let root = try? JSONSerialization.jsonObject(with: releaseJSON) as? [String: Any],
              let assets = root["assets"] as? [[String: Any]] else {
            return nil
        }

        let archTokens: [String] = arch == "arm64"
            ? ["arm64", "aarch64", "apple", "universal"]
            : ["x86_64", "x64", "amd64", "intel", "universal"]

        let parsed: [(name: String, url: URL, score: Int)] = assets.compactMap { item in
            guard let name = item["name"] as? String,
                  let rawURL = item["browser_download_url"] as? String,
                  let url = URL(string: rawURL),
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  host == "github.com" || host.hasSuffix(".githubusercontent.com") else {
                return nil
            }
            let lower = name.lowercased()
            let isPkg = lower.hasSuffix(".pkg")
            let isDmg = lower.hasSuffix(".dmg")
            guard isPkg || isDmg else { return nil }
            guard lower.contains("mac") || lower.contains("darwin") || lower.contains("osx") || isPkg || isDmg else {
                return nil
            }
            // Reject obviously non-macOS packages.
            if lower.contains("win") || lower.contains("linux") || lower.contains("appimage") || lower.contains(".deb") || lower.contains(".rpm") {
                return nil
            }

            var score = isPkg ? 20 : 10
            if archTokens.contains(where: { lower.contains($0) }) {
                score += 100
            } else if arch == "arm64" && (lower.contains("x86_64") || lower.contains("intel")) {
                score -= 50
            } else if arch != "arm64" && (lower.contains("arm64") || lower.contains("aarch64")) {
                score -= 50
            }
            return (name, url, score)
        }

        guard let best = parsed.sorted(by: { $0.score > $1.score }).first, best.score > 0 else {
            return nil
        }
        return OfficialReleaseAsset(name: best.name, downloadURL: best.url)
    }

    public func installSunshine(
        isAlreadyInstalled: Bool? = nil,
        arch: String = currentArchitecture(),
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        statusCallback: (@Sendable (String) -> Void)? = nil
    ) async -> DependencyInstallOutcome {
        let alreadyInstalled = isAlreadyInstalled ?? detectSunshine().installed
        if alreadyInstalled {
            return .alreadyInstalled
        }

        statusCallback?(SunDeckL10n.t(
            "Checking latest official Sunshine release…",
            zh: "正在获取官方 Sunshine 最新版本信息…"
        ))
        do {
            let (data, status) = try await httpFetcher.fetchData(
                from: Self.sunshineReleasesAPI,
                headers: ["Accept": "application/vnd.github+json", "User-Agent": "SunDeck-Mac"]
            )
            if (200..<300).contains(status),
               let asset = Self.selectOfficialSunshineAsset(from: data, arch: arch) {
                let targetURL = tempDirectory.appendingPathComponent(asset.name, isDirectory: false)
                statusCallback?(SunDeckL10n.t(
                    "Downloading official Sunshine installer (\(asset.name))…",
                    zh: "正在下载官方原版安装程序（\(asset.name)）…"
                ))
                try await httpFetcher.downloadFile(from: asset.downloadURL, to: targetURL)
                statusCallback?(SunDeckL10n.t(
                    "Opening official installer. Follow the prompts to finish installing…",
                    zh: "正在打开官方安装程序，请按提示完成安装…"
                ))
                if opener(targetURL) {
                    logger?.info("setup.sunshine_installer_launched", "Launched official Sunshine installer.", fields: [
                        "asset": .string(asset.name)
                    ])
                    return .installerLaunched(path: targetURL.path)
                }
            }
        } catch {
            logger?.warn("setup.sunshine_release_fetch_failed", "Failed fetching official Sunshine release: \(error.localizedDescription)")
        }

        if let brewPath = detectBrewPath() {
            statusCallback?(SunDeckL10n.t(
                "Installing official Sunshine via Homebrew…",
                zh: "正在通过官方 Homebrew 安装 Sunshine…"
            ))
            do {
                let tapRes = try await commandRunner.run(
                    executablePath: brewPath,
                    arguments: ["tap", "LizardByte/homebrew"],
                    timeout: 120
                )
                if tapRes.exitCode == 0 {
                    let installRes = try await commandRunner.run(
                        executablePath: brewPath,
                        arguments: ["install", "sunshine"],
                        timeout: 300
                    )
                    if installRes.exitCode == 0 {
                        logger?.info("setup.sunshine_brew_installed", "Installed official Sunshine via Homebrew.")
                        return .brewInstalled
                    }
                }
            } catch {
                logger?.warn("setup.sunshine_brew_failed", "Homebrew Sunshine install failed: \(error.localizedDescription)")
            }
        }

        _ = opener(Self.sunshineReleasesWeb)
        return .fallbackToBrowser(
            url: Self.sunshineReleasesWeb,
            reason: SunDeckL10n.t(
                "Opened the official download page. Return here after installation to continue automatically.",
                zh: "已为您打开官方下载页，请下载安装后返回向导自动继续。"
            )
        )
    }

    public static func parseTailscaleStatusJSON(_ data: Data) -> MacTailscaleStatus {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return MacTailscaleStatus(installed: true, state: .stopped, tailscaleIPs: [], hostName: nil)
        }
        let backendState = (root["BackendState"] as? String) ?? ""
        let selfObj = root["Self"] as? [String: Any]
        let ips = (selfObj?["TailscaleIPs"] as? [String]) ?? []
        let hostName = selfObj?["HostName"] as? String

        let mappedState: MacTailscaleState
        switch backendState {
        case "Running":
            mappedState = .running
        case "NeedsLogin", "NeedsMachineAuth":
            mappedState = .needsLogin
        default:
            mappedState = .stopped
        }

        return MacTailscaleStatus(
            installed: true,
            state: mappedState,
            tailscaleIPs: ips,
            hostName: hostName
        )
    }

    public func detectTailscaleStatus() async -> MacTailscaleStatus {
        let appExists = fileExists("/Applications/Tailscale.app")
        guard let cli = detectTailscaleBinaryPath() else {
            if appExists {
                return MacTailscaleStatus(installed: true, state: .stopped, tailscaleIPs: [], hostName: nil)
            }
            return MacTailscaleStatus(installed: false, state: .notInstalled, tailscaleIPs: [], hostName: nil)
        }

        do {
            let res = try await commandRunner.run(
                executablePath: cli,
                arguments: ["status", "--json"],
                timeout: 10
            )
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8) {
                return Self.parseTailscaleStatusJSON(data)
            }
        } catch {
            // Fall back to app/CLI presence check.
        }

        return MacTailscaleStatus(installed: true, state: .stopped, tailscaleIPs: [], hostName: nil)
    }

    public func installOrLaunchTailscale(
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        statusCallback: (@Sendable (String) -> Void)? = nil
    ) async -> DependencyInstallOutcome {
        let current = await detectTailscaleStatus()
        if current.installed {
            if !current.isReady {
                _ = opener(URL(fileURLWithPath: "/Applications/Tailscale.app"))
            }
            return .alreadyInstalled
        }

        statusCallback?(SunDeckL10n.t(
            "Downloading official Tailscale installer…",
            zh: "正在下载官方 Tailscale 安装程序…"
        ))
        let pkgURL = tempDirectory.appendingPathComponent("Tailscale-latest-macos.pkg", isDirectory: false)
        do {
            try await httpFetcher.downloadFile(from: Self.tailscalePkgURL, to: pkgURL)
            if opener(pkgURL) {
                logger?.info("setup.tailscale_installer_launched", "Launched official Tailscale macOS installer.")
                return .installerLaunched(path: pkgURL.path)
            }
        } catch {
            logger?.warn("setup.tailscale_download_failed", "Failed downloading Tailscale pkg: \(error.localizedDescription)")
        }

        _ = opener(Self.tailscaleMacDownloadWeb)
        return .fallbackToBrowser(
            url: Self.tailscaleMacDownloadWeb,
            reason: SunDeckL10n.t(
                "Opened the official Tailscale download page. Return here after signing in to continue automatically.",
                zh: "已为您打开官方 Tailscale 下载页，安装并登录后向导将自动继续。"
            )
        )
    }
}
