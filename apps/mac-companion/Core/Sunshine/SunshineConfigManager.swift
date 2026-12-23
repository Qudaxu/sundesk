import AppKit
import Darwin
import Foundation
import Security

public enum MacQualityPreset: String, Codable, CaseIterable, Sendable {
    case office
    case smooth

    public var displayTitle: String {
        switch self {
        case .office: return SunDeckL10n.t("Work & Code (Razor-Sharp Text)", zh: "办公 / 写代码（文字超清晰）")
        case .smooth: return SunDeckL10n.t("Media & Low Bandwidth (Smoother)", zh: "影音 / 省流量（更流畅）")
        }
    }
}

public enum SunDeckMacPreferences {
    public static let remoteAccessIntentKey = "SunDeckRemoteAccessIntent"
    public static let qualityPresetKey = "SunDeckQualityPreset"
    public static let allowAutoRestartWhenStreamUnknownKey = "SunDeckAllowAutoRestartWhenStreamUnknown"
    public static let localCursorSyncEnabledKey = "SunDeckLocalCursorSyncEnabled"

    public static func remoteAccessIntent(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: remoteAccessIntentKey)
    }

    public static func setRemoteAccessIntent(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: remoteAccessIntentKey)
    }

    public static func qualityPreset(defaults: UserDefaults = .standard) -> MacQualityPreset {
        if let raw = defaults.string(forKey: qualityPresetKey),
           let parsed = MacQualityPreset(rawValue: raw) {
            return parsed
        }
        return .office
    }

    public static func setQualityPreset(_ preset: MacQualityPreset, defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: qualityPresetKey)
    }

    public static func allowAutoRestartWhenStreamUnknown(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: allowAutoRestartWhenStreamUnknownKey)
    }

    public static func setAllowAutoRestartWhenStreamUnknown(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: allowAutoRestartWhenStreamUnknownKey)
    }

    public static func localCursorSyncEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: localCursorSyncEnabledKey)
    }

    public static func setLocalCursorSyncEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: localCursorSyncEnabledKey)
    }
}

public enum SunshineUpdateHint: Equatable, Sendable {
    case upToDate(version: String)
    case updateRecommended(detectedVersion: String, message: String, releaseURL: URL)
    case checkRecommended(message: String, releaseURL: URL)
}

public enum SunshineVersionAdvisor {
    public static let officialReleasesURL = URL(string: "https://github.com/LizardByte/Sunshine/releases/latest")!
    public static let recommendedMinimumCalVerMajor = 2025

    public static func parseVersionFromCellarPath(_ path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let cellarIdx = components.firstIndex(of: "Cellar"),
              cellarIdx + 2 < components.count,
              components[cellarIdx + 1].caseInsensitiveCompare("sunshine") == .orderedSame else {
            return nil
        }
        let version = components[cellarIdx + 2].trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    public static func detectInstalledVersion(
        binaryPath: String?,
        fileManager: FileManager = .default
    ) -> String? {
        var plistCandidates: [URL] = []
        if let binaryPath, !binaryPath.isEmpty {
            if let appRange = binaryPath.range(of: ".app") {
                let appBundlePath = String(binaryPath[..<appRange.upperBound])
                plistCandidates.append(
                    URL(fileURLWithPath: appBundlePath, isDirectory: true)
                        .appendingPathComponent("Contents/Info.plist", isDirectory: false)
                )
            }
            let resolved = URL(fileURLWithPath: binaryPath).resolvingSymlinksInPath().path
            if let cellarVersion = parseVersionFromCellarPath(resolved) {
                return cellarVersion
            }
            if let cellarVersion = parseVersionFromCellarPath(binaryPath) {
                return cellarVersion
            }
        }

        let defaultAppPlist = URL(fileURLWithPath: "/Applications/Sunshine.app/Contents/Info.plist", isDirectory: false)
        if !plistCandidates.contains(defaultAppPlist) {
            plistCandidates.append(defaultAppPlist)
        }

        for plistURL in plistCandidates where fileManager.fileExists(atPath: plistURL.path) {
            if let data = try? Data(contentsOf: plistURL),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                if let shortVer = (dict["CFBundleShortVersionString"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !shortVer.isEmpty {
                    return shortVer
                }
                if let bundleVer = (dict["CFBundleVersion"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !bundleVer.isEmpty {
                    return bundleVer
                }
            }
        }
        return nil
    }

    public static func evaluateUpdateHint(
        installed: Bool,
        detectedVersion: String?,
        language: SunDeckResolvedLanguage? = nil
    ) -> SunshineUpdateHint? {
        guard installed else { return nil }
        let trimmed = detectedVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            let normalized = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
                ? String(trimmed.dropFirst())
                : trimmed
            if let firstPart = normalized.split(separator: ".").first,
               let major = Int(firstPart) {
                if major >= recommendedMinimumCalVerMajor {
                    return .upToDate(version: normalized)
                }
                return .updateRecommended(
                    detectedVersion: normalized,
                    message: SunDeckL10n.t(
                        "Detected official Sunshine v\(normalized). Upgrading to the latest official LizardByte Sunshine release (2025+) improves IPv6 and weak-network stability.",
                        zh: "检测到当前官方 Sunshine 为 v\(normalized)，建议升级到官方 LizardByte 最新版（2025+）以获得更好的 IPv6 与弱网抗断流表现。",
                        language: language
                    ),
                    releaseURL: officialReleasesURL
                )
            }
        }
        return .checkRecommended(
            message: SunDeckL10n.t(
                "Using official Sunshine. Check LizardByte's official releases page if you experience IPv6 or weak-network disconnects.",
                zh: "当前使用官方 Sunshine。如遇 IPv6 或弱网断流，建议前往官方发布页核对更新至最新正式版。",
                language: language
            ),
            releaseURL: officialReleasesURL
        )
    }
}

public enum SunshineCredentialInitResult: Equatable, Sendable {
    case alreadyConfigured
    case initialized(username: String)
    case existingUserCredentialsRequired
    case failed(String)
}

public struct SunshineConfigPresetItem: Equatable, Sendable {
    public let key: String
    public let currentValue: String?
    public let targetValue: String

    public var needsChange: Bool {
        currentValue != targetValue
    }

    public init(key: String, currentValue: String?, targetValue: String) {
        self.key = key
        self.currentValue = currentValue
        self.targetValue = targetValue
    }
}

public struct SunshineConfigAudit: Equatable, Sendable {
    public let configExists: Bool
    public let backupExists: Bool
    public let hasSunDeckPrepCommand: Bool
    public let isOfficePresetComplete: Bool
    public let presetItems: [SunshineConfigPresetItem]
    public let appsExcludingGlobalPrep: [String]
    public let recognizedDevices: [SunshineRecognizedDevice]
    public let parseWarning: String?
    public let currentPingTimeout: String?
    public let outputName: String?
    public let configuredPort: Int?

    public init(
        configExists: Bool,
        backupExists: Bool,
        hasSunDeckPrepCommand: Bool,
        isOfficePresetComplete: Bool,
        presetItems: [SunshineConfigPresetItem],
        appsExcludingGlobalPrep: [String],
        recognizedDevices: [SunshineRecognizedDevice] = [],
        parseWarning: String? = nil,
        currentPingTimeout: String? = nil,
        outputName: String? = nil,
        configuredPort: Int? = nil
    ) {
        self.configExists = configExists
        self.backupExists = backupExists
        self.hasSunDeckPrepCommand = hasSunDeckPrepCommand
        self.isOfficePresetComplete = isOfficePresetComplete
        self.presetItems = presetItems
        self.appsExcludingGlobalPrep = appsExcludingGlobalPrep
        self.recognizedDevices = recognizedDevices
        self.parseWarning = parseWarning
        self.currentPingTimeout = currentPingTimeout
        self.outputName = outputName
        self.configuredPort = configuredPort
    }
}

public struct SunshineConfigApplyResult: Equatable, Sendable {
    public let configPath: String
    public let backupPath: String
    public let backupCreated: Bool
    public let changedKeys: [String]
    public let appsExcludingGlobalPrep: [String]

    public init(
        configPath: String,
        backupPath: String,
        backupCreated: Bool,
        changedKeys: [String],
        appsExcludingGlobalPrep: [String]
    ) {
        self.configPath = configPath
        self.backupPath = backupPath
        self.backupCreated = backupCreated
        self.changedKeys = changedKeys
        self.appsExcludingGlobalPrep = appsExcludingGlobalPrep
    }
}

public enum SunshineConfigError: Error, LocalizedError, Sendable {
    case backupNotFound(String)
    case atomicWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .backupNotFound(let path):
            return SunDeckL10n.t("Backup file not found: \(path)", zh: "未找到备份文件：\(path)")
        case .atomicWriteFailed(let reason):
            return SunDeckL10n.t("Failed to atomically write Sunshine config: \(reason)", zh: "Sunshine 配置原子写入失败：\(reason)")
        }
    }
}

/// Lossless reader/writer for official `~/.config/sunshine/sunshine.conf` and read-only
/// inspector for `~/.config/sunshine/apps.json`.
/// Enforces atomic backup (`sunshine.conf.bak`) + same-directory temp write + `fsync` + `rename(2)`.
public final class SunshineConfigManager: @unchecked Sendable {
    public static let defaultCLIPath = "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli"
    public static let recommendedPingTimeoutMs = 30000
    public static let maxCustomPingTimeoutMs = 300000

    public static func resolveTargetPingTimeout(existingRaw: String?) -> String {
        if let raw = existingRaw?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Int(raw),
           parsed >= recommendedPingTimeoutMs,
           parsed <= maxCustomPingTimeoutMs {
            return String(parsed)
        }
        return String(recommendedPingTimeoutMs)
    }

    public let configURL: URL
    public let appsJSONURL: URL
    public let cliExecutablePath: String
    private let logger: StructuredLogger?

    public static func backupURL(for configURL: URL) -> URL {
        configURL.deletingLastPathComponent()
            .appendingPathComponent(configURL.lastPathComponent + ".bak", isDirectory: false)
    }

    public static func resolvedCLIPath(bundle: Bundle = .main) -> String {
        if let execDir = bundle.executableURL?.deletingLastPathComponent() {
            let bundledCLI = execDir.appendingPathComponent("sundeck-cli", isDirectory: false)
            if FileManager.default.isExecutableFile(atPath: bundledCLI.path),
               execDir.path.contains(".app/Contents/MacOS") {
                return bundledCLI.path
            }
        }
        if FileManager.default.isExecutableFile(atPath: defaultCLIPath) {
            return defaultCLIPath
        }
        return defaultCLIPath
    }

    public init(
        configURL: URL = SystemDiagnostics.defaultSunshineConfigURL(),
        appsJSONURL: URL? = nil,
        cliExecutablePath: String = SunshineConfigManager.resolvedCLIPath(),
        logger: StructuredLogger? = nil
    ) {
        self.configURL = configURL
        self.appsJSONURL = appsJSONURL ?? configURL.deletingLastPathComponent().appendingPathComponent("apps.json")
        self.cliExecutablePath = cliExecutablePath
        self.logger = logger
    }

    public var backupURL: URL {
        Self.backupURL(for: configURL)
    }

    public var stateFileURL: URL {
        configURL.deletingLastPathComponent().appendingPathComponent("sunshine_state.json", isDirectory: false)
    }

    public var targetGlobalPrepEntry: [String: String] {
        let shellSafePath = cliExecutablePath.range(of: #"^[A-Za-z0-9_./-]+$"#, options: .regularExpression) != nil
        let executable = shellSafePath ? cliExecutablePath
            : "'\(cliExecutablePath.replacingOccurrences(of: "'", with: "'\\''"))'"
        return [
            "do": "\(executable) session start",
            "undo": "\(executable) session stop"
        ]
    }

    /// Official Sunshine macOS office/smooth preset keys verified against LizardByte docs.
    public func desiredSettings(
        preset: MacQualityPreset,
        existingPrepRaw: String?,
        existingPingTimeoutRaw: String? = nil
    ) -> [(key: String, value: String)] {
        let mergedPrep = mergeGlobalPrepCmd(existingRaw: existingPrepRaw)
        let targetPingTimeout = Self.resolveTargetPingTimeout(existingRaw: existingPingTimeoutRaw)
        switch preset {
        case .office:
            return [
                ("address_family", "both"),
                ("encoder", "videotoolbox"),
                ("vt_coder", "auto"),
                ("vt_software", "auto"),
                ("vt_realtime", "enabled"),
                ("hevc_mode", "3"),
                ("ping_timeout", targetPingTimeout),
                ("global_prep_cmd", mergedPrep.jsonString)
            ]
        case .smooth:
            return [
                ("address_family", "both"),
                ("encoder", "videotoolbox"),
                ("vt_coder", "auto"),
                ("vt_software", "auto"),
                ("vt_realtime", "enabled"),
                ("hevc_mode", "3"),
                ("ping_timeout", targetPingTimeout),
                ("global_prep_cmd", mergedPrep.jsonString)
            ]
        }
    }

    /// Official Sunshine macOS office preset keys verified against LizardByte docs.
    public func desiredOfficeSettings(
        existingPrepRaw: String?,
        existingPingTimeoutRaw: String? = nil
    ) -> [(key: String, value: String)] {
        desiredSettings(
            preset: .office,
            existingPrepRaw: existingPrepRaw,
            existingPingTimeoutRaw: existingPingTimeoutRaw
        )
    }

    public func auditCurrentConfig() -> SunshineConfigAudit {
        let fm = FileManager.default
        let configExists = fm.fileExists(atPath: configURL.path)
        let backupExists = fm.fileExists(atPath: backupURL.path)

        let rawContent = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let parsedMap = parseKeyValues(from: rawContent)
        let existingPrepRaw = parsedMap["global_prep_cmd"]
        let existingPingTimeoutRaw = parsedMap["ping_timeout"]
        let prepInspection = inspectGlobalPrepCmd(existingRaw: existingPrepRaw)
        let desired = desiredOfficeSettings(
            existingPrepRaw: existingPrepRaw,
            existingPingTimeoutRaw: existingPingTimeoutRaw
        )

        let items = desired.map { pair in
            let current = parsedMap[pair.key]
            if pair.key == "global_prep_cmd" {
                let normalizedTarget = prepInspection.hasExactTarget ? (current ?? pair.value) : pair.value
                return SunshineConfigPresetItem(
                    key: pair.key,
                    currentValue: current,
                    targetValue: normalizedTarget
                )
            }
            return SunshineConfigPresetItem(key: pair.key, currentValue: current, targetValue: pair.value)
        }

        let complete = configExists && items.allSatisfy { !$0.needsChange }
        let excludedApps = inspectAppsExcludingGlobalPrep()
        let recognizedDevices = readRecognizedDevices(parsedConfig: parsedMap)
        let extra = Self.parsePortAndOutputName(from: rawContent)

        return SunshineConfigAudit(
            configExists: configExists,
            backupExists: backupExists,
            hasSunDeckPrepCommand: prepInspection.hasExactTarget,
            isOfficePresetComplete: complete,
            presetItems: items,
            appsExcludingGlobalPrep: excludedApps,
            recognizedDevices: recognizedDevices,
            parseWarning: prepInspection.parseWarning,
            currentPingTimeout: existingPingTimeoutRaw,
            outputName: extra.outputName,
            configuredPort: extra.port
        )
    }

    /// Atomically backs up `sunshine.conf` to `sunshine.conf.bak`, then atomically writes the
    /// selected preset + idempotent `global_prep_cmd` preserving all comments and unrelated keys.
    @discardableResult
    public func applyPreset(_ preset: MacQualityPreset) throws -> SunshineConfigApplyResult {
        let fm = FileManager.default
        let dir = configURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])

        let originalExists = fm.fileExists(atPath: configURL.path)
        var originalPermissions: Int = 0o644
        var originalData = Data()
        var originalContent = ""

        if originalExists {
            let attrs = try fm.attributesOfItem(atPath: configURL.path)
            if let perms = attrs[.posixPermissions] as? NSNumber {
                originalPermissions = perms.intValue
            }
            originalData = try Data(contentsOf: configURL)
            originalContent = String(data: originalData, encoding: .utf8) ?? ""
        }

        let (updatedContent, changedKeys) = renderUpdatedConfig(originalContent: originalContent, preset: preset)
        if !originalExists || !changedKeys.isEmpty {
            if originalExists {
                // Iron Law #2: always atomic-backup before modifying an existing sunshine.conf.
                try Self.atomicWrite(data: originalData, to: backupURL, permissions: originalPermissions)
            }
            guard let updatedData = updatedContent.data(using: .utf8) else {
                throw SunshineConfigError.atomicWriteFailed("UTF-8 encoding failed.")
            }
            try Self.atomicWrite(data: updatedData, to: configURL, permissions: originalPermissions)
        }

        let excludedApps = inspectAppsExcludingGlobalPrep()
        logger?.info("sunshine.preset_applied", "Applied Sunshine preset atomically.", fields: [
            "preset": .string(preset.rawValue),
            "config_path": .string(configURL.path),
            "backup_created": .bool(originalExists),
            "changed_key_count": .int(changedKeys.count)
        ])

        return SunshineConfigApplyResult(
            configPath: configURL.path,
            backupPath: backupURL.path,
            backupCreated: originalExists,
            changedKeys: changedKeys,
            appsExcludingGlobalPrep: excludedApps
        )
    }

    @discardableResult
    public func applyOfficePreset() throws -> SunshineConfigApplyResult {
        try applyPreset(.office)
    }

    // MARK: - Silent Credential Initialization & Process Control

    public func readRecognizedDevices(
        stateURL: URL? = nil,
        parsedConfig: [String: String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [SunshineRecognizedDevice] {
        let candidateURLs = candidateStateFileURLs(
            explicitURL: stateURL,
            parsedConfig: parsedConfig,
            homeDirectory: homeDirectory
        )
        for url in candidateURLs {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return Self.parseRecognizedDevicesFromStateData(data)
            }
        }
        return []
    }

    private func candidateStateFileURLs(
        explicitURL: URL?,
        parsedConfig: [String: String]?,
        homeDirectory: URL
    ) -> [URL] {
        if let explicitURL {
            return [explicitURL]
        }

        var urls: [URL] = []
        let map: [String: String]
        if let parsedConfig {
            map = parsedConfig
        } else {
            let raw = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
            map = parseKeyValues(from: raw)
        }

        if let customFileState = map["file_state"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customFileState.isEmpty {
            let expanded = (customFileState as NSString).expandingTildeInPath
            let customURL = expanded.hasPrefix("/")
                ? URL(fileURLWithPath: expanded, isDirectory: false)
                : configURL.deletingLastPathComponent().appendingPathComponent(expanded, isDirectory: false)
            urls.append(customURL)
        }

        urls.append(stateFileURL)

        let legacyStateURL = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("sunshine", isDirectory: true)
            .appendingPathComponent("sunshine_state.json", isDirectory: false)
        if !urls.contains(legacyStateURL) {
            urls.append(legacyStateURL)
        }

        return urls
    }

    public static func parseRecognizedDevicesFromStateData(_ data: Data) -> [SunshineRecognizedDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var containers: [[String: Any]] = []
        if let rootDict = root["root"] as? [String: Any] {
            containers.append(rootDict)
        }
        containers.append(root)

        var seenIds = Set<String>()
        var devices: [SunshineRecognizedDevice] = []
        var foundNamedArray = false

        for container in containers {
            for key in ["named_devices", "named_certs"] {
                guard let array = container[key] as? [[String: Any]] else { continue }
                foundNamedArray = true
                for entry in array {
                    if let enabled = entry["enabled"] as? Bool, !enabled {
                        continue
                    }
                    if let enabledStr = entry["enabled"] as? String,
                       enabledStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "false" {
                        continue
                    }
                    let uuid = (entry["uuid"] as? String) ?? (entry["id"] as? String)
                    let name = (entry["name"] as? String) ?? (entry["hostname"] as? String) ?? ""
                    let hasCert = entry["cert"] != nil
                    let trimmedUUID = uuid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedUUID.isEmpty || !trimmedName.isEmpty || hasCert else {
                        continue
                    }
                    let device = SunshineRecognizedDevice(uuid: uuid, name: name)
                    if seenIds.insert(device.id).inserted {
                        devices.append(device)
                    }
                }
            }
        }

        if foundNamedArray {
            return devices
        }

        // Fallback for older Sunshine state files storing unnamed certs under `devices[].certs`.
        for container in containers {
            guard let legacyDevices = container["devices"] as? [[String: Any]] else { continue }
            for entry in legacyDevices {
                if let certs = entry["certs"] as? [Any], !certs.isEmpty {
                    let uuid = entry["uniqueid"] as? String
                    let name = (entry["name"] as? String) ?? SunDeckL10n.t("Moonlight Device", zh: "Moonlight 设备")
                    let device = SunshineRecognizedDevice(uuid: uuid, name: name)
                    if seenIds.insert(device.id).inserted {
                        devices.append(device)
                    }
                }
            }
        }

        return devices
    }

    public static func hasExistingCredentialsInStateFile(at stateURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: stateURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let rootDict = root["root"] as? [String: Any],
           let user = rootDict["username"] as? String,
           !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let user = root["username"] as? String,
           !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    public static func generateSecureRandomCredentials() -> SunshineCredentials {
        let userSuffix = randomHexString(byteCount: 4)
        let password = randomBase64URLString(byteCount: 18)
        return SunshineCredentials(username: "sundeck_\(userSuffix)", password: password)
    }

    /// Initializes local Sunshine credentials via `sunshine --creds` ONLY when Sunshine has not
    /// been configured yet. Never overwrites existing user-configured credentials.
    public func initializeCredentialsIfNeeded(
        sunshineBinaryPath: String?,
        stateURL: URL? = nil,
        credentialStore: SunshineCredentialStoring = KeychainSunshineCredentialStore(),
        commandRunner: CommandRunning = DefaultCommandRunner()
    ) async -> SunshineCredentialInitResult {
        if credentialStore.loadCredentials() != nil {
            return .alreadyConfigured
        }

        let resolvedStateURL = stateURL ?? stateFileURL
        if Self.hasExistingCredentialsInStateFile(at: resolvedStateURL) {
            logger?.info("sunshine.creds_existing_detected", "Detected pre-existing Sunshine user credentials; skipping auto-creds to avoid overwrite.")
            return .existingUserCredentialsRequired
        }

        guard let binary = sunshineBinaryPath, !binary.isEmpty else {
            return .failed(SunDeckL10n.t(
                "Sunshine executable not found; unable to initialize local credentials.",
                zh: "未找到 Sunshine 可执行文件路径，无法初始化本地凭据。"
            ))
        }

        let executable = binary.hasSuffix(".app")
            ? URL(fileURLWithPath: binary).appendingPathComponent("Contents/MacOS/sunshine").path
            : binary

        let generated = Self.generateSecureRandomCredentials()
        do {
            let res = try await commandRunner.run(
                executablePath: executable,
                arguments: ["--creds", generated.username, generated.password],
                timeout: 15
            )
            guard res.exitCode == 0 else {
                logger?.warn("sunshine.creds_init_failed", "sunshine --creds exited non-zero.", fields: [
                    "exit_code": .int(Int(res.exitCode))
                ])
                return .failed(SunDeckL10n.t(
                    "Failed to initialize Sunshine credentials (exit code \(res.exitCode)).",
                    zh: "初始化 Sunshine 凭据失败（退出码 \(res.exitCode)）。"
                ))
            }
            try credentialStore.saveCredentials(generated)
            logger?.info("sunshine.creds_initialized", "Initialized local Sunshine credentials and stored in Keychain.")
            return .initialized(username: generated.username)
        } catch {
            logger?.warn("sunshine.creds_init_error", "sunshine --creds failed: \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    public func launchSunshineIfNeeded(
        diagnostics: SunshineInstallDiagnostics = SystemDiagnostics.detectSunshineInstallation(),
        commandRunner: CommandRunning = DefaultCommandRunner(),
        appOpener: @Sendable (URL) -> Bool = { url in
            NSWorkspace.shared.open(url)
        }
    ) async -> Bool {
        if diagnostics.isRunning {
            return true
        }
        if FileManager.default.fileExists(atPath: "/Applications/Sunshine.app") {
            return appOpener(URL(fileURLWithPath: "/Applications/Sunshine.app"))
        }
        if diagnostics.launchAgentPlistExists {
            let brewPath = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first {
                FileManager.default.isExecutableFile(atPath: $0)
            }
            if let brewPath,
               let res = try? await commandRunner.run(executablePath: brewPath, arguments: ["services", "start", "sunshine"], timeout: 15),
               res.exitCode == 0 {
                return true
            }
        }
        if let bin = diagnostics.binaryPath, FileManager.default.isExecutableFile(atPath: bin) {
            return appOpener(URL(fileURLWithPath: bin))
        }
        return false
    }

    private static func randomHexString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomBase64URLString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public func restoreFromBackup() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupURL.path) else {
            throw SunshineConfigError.backupNotFound(backupURL.path)
        }
        let data = try Data(contentsOf: backupURL)
        var permissions = 0o644
        if let attrs = try? fm.attributesOfItem(atPath: backupURL.path),
           let perms = attrs[.posixPermissions] as? NSNumber {
            permissions = perms.intValue
        }
        try Self.atomicWrite(data: data, to: configURL, permissions: permissions)
        logger?.info("sunshine.config_restored", "Restored sunshine.conf from backup.", fields: [
            "config_path": .string(configURL.path)
        ])
    }

    /// Read-only inspection of `apps.json` to warn if any app disables `global_prep_cmd`.
    public func inspectAppsExcludingGlobalPrep() -> [String] {
        guard let data = try? Data(contentsOf: appsJSONURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = root["apps"] as? [[String: Any]] else {
            return []
        }

        var excluded: [String] = []
        for app in apps {
            let name = (app["name"] as? String) ?? "Unnamed App"
            if let strVal = app["exclude-global-prep-cmd"] as? String,
               strVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" {
                excluded.append(name)
            } else if let boolVal = app["exclude-global-prep-cmd"] as? Bool, boolVal {
                excluded.append(name)
            }
        }
        return excluded
    }

    // MARK: - Lossless Config Parsing & Merging

    public static func parsePortAndOutputName(from content: String) -> (port: Int?, outputName: String?) {
        var port: Int?
        var outputName: String?
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                continue
            }
            guard let eqIndex = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIndex].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            if key == "port" {
                if let parsed = Int(value), (1...65534).contains(parsed) {
                    port = parsed
                } else {
                    port = nil
                }
            } else if key == "output_name" {
                outputName = value.isEmpty ? nil : value
            }
        }
        return (port, outputName)
    }

    public static func parseConfigFile(at url: URL) -> Result<[String: String], Error> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .success([:])
        }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            var result: [String: String] = [:]
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                    continue
                }
                guard let eqIndex = trimmed.firstIndex(of: "=") else { continue }
                let key = trimmed[..<eqIndex].trimmingCharacters(in: .whitespaces)
                let value = trimmed[trimmed.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    result[key] = value
                }
            }
            return .success(result)
        } catch {
            return .failure(error)
        }
    }

    public func parseKeyValues(from content: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                continue
            }
            guard let eqIndex = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIndex].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private func renderUpdatedConfig(
        originalContent: String,
        preset: MacQualityPreset = .office
    ) -> (content: String, changedKeys: [String]) {
        let existingMap = parseKeyValues(from: originalContent)
        let desired = desiredSettings(
            preset: preset,
            existingPrepRaw: existingMap["global_prep_cmd"],
            existingPingTimeoutRaw: existingMap["ping_timeout"]
        )
        let desiredDict = Dictionary(uniqueKeysWithValues: desired.map { ($0.key, $0.value) })

        let lineEnding = originalContent.contains("\r\n") ? "\r\n" : "\n"
        var lines = originalContent.isEmpty ? [] : originalContent
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }

        var updatedKeys = Set<String>()
        var changedKeys: [String] = []

        for idx in lines.indices {
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";"),
                  let eqIdx = trimmed.firstIndex(of: "=") else {
                continue
            }
            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces)
            guard let targetValue = desiredDict[key] else { continue }

            updatedKeys.insert(key)
            let currentValue = trimmed[trimmed.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if key == "global_prep_cmd" {
                let inspection = inspectGlobalPrepCmd(existingRaw: currentValue)
                if !inspection.hasExactTarget {
                    lines[idx] = "\(key) = \(targetValue)"
                    changedKeys.append(key)
                }
            } else if currentValue != targetValue {
                lines[idx] = "\(key) = \(targetValue)"
                changedKeys.append(key)
            }
        }

        let missingPairs = desired.filter { !updatedKeys.contains($0.key) }
        if !missingPairs.isEmpty {
            if !lines.isEmpty && !lines.last!.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append("")
            }
            if !lines.contains(where: { $0.contains("SunDeck Office Preset") }) {
                lines.append("# SunDeck Office Preset")
            }
            for pair in missingPairs {
                lines.append("\(pair.key) = \(pair.value)")
                changedKeys.append(pair.key)
            }
        }

        let joined = lines.joined(separator: lineEnding) + lineEnding
        return (joined, changedKeys)
    }

    private func inspectGlobalPrepCmd(existingRaw: String?) -> (hasExactTarget: Bool, parseWarning: String?) {
        guard let existingRaw, !existingRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (false, nil)
        }
        guard let data = existingRaw.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return (false, SunDeckL10n.t(
                "Existing global_prep_cmd is not a valid JSON array; applying the preset will rewrite it.",
                zh: "现有 global_prep_cmd 不是合法 JSON 数组；应用预设时将重写该键。"
            ))
        }

        let target = targetGlobalPrepEntry
        let exactCount = array.filter {
            ($0["do"] as? String) == target["do"] && ($0["undo"] as? String) == target["undo"]
        }.count
        let sunDeckCount = array.filter { isSunDeckPrepEntry($0) }.count

        return (exactCount == 1 && sunDeckCount == 1, nil)
    }

    private func mergeGlobalPrepCmd(existingRaw: String?) -> (jsonString: String, changed: Bool) {
        let target = targetGlobalPrepEntry
        var preserved: [[String: Any]] = []

        if let existingRaw,
           let data = existingRaw.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            preserved = array.filter { !isSunDeckPrepEntry($0) }
        }

        // Put SunDeck prep entry deterministically at the end while preserving all user entries.
        var merged: [[String: Any]] = preserved
        merged.append(target)

        let jsonString = encodeCompactJSONArray(merged)
        return (jsonString, true)
    }

    private func isSunDeckPrepEntry(_ entry: [String: Any]) -> Bool {
        let doCmd = (entry["do"] as? String) ?? ""
        let undoCmd = (entry["undo"] as? String) ?? ""
        return doCmd.contains("sundeck-cli") || undoCmd.contains("sundeck-cli")
    }

    private func encodeCompactJSONArray(_ items: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            let escapedDo = targetGlobalPrepEntry["do"]!
            let escapedUndo = targetGlobalPrepEntry["undo"]!
            return "[{\"do\":\"\(escapedDo)\",\"undo\":\"\(escapedUndo)\"}]"
        }
        return str
    }

    // MARK: - Atomic Temp + fsync + rename(2)

    private static func atomicWrite(data: Data, to destinationURL: URL, permissions: Int) throws {
        let dir = destinationURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)

        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(permissions))
        guard fd >= 0 else {
            throw SunshineConfigError.atomicWriteFailed("open(\(tempURL.path)) failed: errno \(errno)")
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                Darwin.unlink(tempURL.path)
            }
        }

        let writeErr: Int32? = data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress, data.count > 0 else { return nil }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                offset += written
            }
            return nil
        }

        if let writeErr {
            Darwin.close(fd)
            throw SunshineConfigError.atomicWriteFailed("write() failed: errno \(writeErr)")
        }

        _ = Darwin.fchmod(fd, mode_t(permissions))
        if Darwin.fsync(fd) != 0 {
            let err = errno
            Darwin.close(fd)
            throw SunshineConfigError.atomicWriteFailed("fsync() failed: errno \(err)")
        }
        Darwin.close(fd)

        if Darwin.rename(tempURL.path, destinationURL.path) != 0 {
            let err = errno
            throw SunshineConfigError.atomicWriteFailed("rename(2) failed: errno \(err)")
        }
        cleanupTemp = false
    }
}
