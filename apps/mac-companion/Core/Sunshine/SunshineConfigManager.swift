import Darwin
import Foundation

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
    public let parseWarning: String?

    public init(
        configExists: Bool,
        backupExists: Bool,
        hasSunDeckPrepCommand: Bool,
        isOfficePresetComplete: Bool,
        presetItems: [SunshineConfigPresetItem],
        appsExcludingGlobalPrep: [String],
        parseWarning: String? = nil
    ) {
        self.configExists = configExists
        self.backupExists = backupExists
        self.hasSunDeckPrepCommand = hasSunDeckPrepCommand
        self.isOfficePresetComplete = isOfficePresetComplete
        self.presetItems = presetItems
        self.appsExcludingGlobalPrep = appsExcludingGlobalPrep
        self.parseWarning = parseWarning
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
            return "未找到备份文件：\(path)"
        case .atomicWriteFailed(let reason):
            return "Sunshine 配置原子写入失败：\(reason)"
        }
    }
}

/// Lossless reader/writer for official `~/.config/sunshine/sunshine.conf` and read-only
/// inspector for `~/.config/sunshine/apps.json`.
/// Enforces atomic backup (`sunshine.conf.bak`) + same-directory temp write + `fsync` + `rename(2)`.
public final class SunshineConfigManager: @unchecked Sendable {
    public static let defaultCLIPath = "/Applications/SunDeck.app/Contents/MacOS/sundeck-cli"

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

    public var targetGlobalPrepEntry: [String: String] {
        [
            "do": "\(cliExecutablePath) session start",
            "undo": "\(cliExecutablePath) session stop"
        ]
    }

    /// Official Sunshine macOS office preset keys verified against LizardByte docs.
    public func desiredOfficeSettings(existingPrepRaw: String?) -> [(key: String, value: String)] {
        let mergedPrep = mergeGlobalPrepCmd(existingRaw: existingPrepRaw)
        return [
            ("address_family", "both"),
            ("encoder", "videotoolbox"),
            ("vt_coder", "auto"),
            ("vt_software", "auto"),
            ("vt_realtime", "enabled"),
            ("hevc_mode", "3"),
            ("global_prep_cmd", mergedPrep.jsonString)
        ]
    }

    public func auditCurrentConfig() -> SunshineConfigAudit {
        let fm = FileManager.default
        let configExists = fm.fileExists(atPath: configURL.path)
        let backupExists = fm.fileExists(atPath: backupURL.path)

        let rawContent = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let parsedMap = parseKeyValues(from: rawContent)
        let existingPrepRaw = parsedMap["global_prep_cmd"]
        let prepInspection = inspectGlobalPrepCmd(existingRaw: existingPrepRaw)
        let desired = desiredOfficeSettings(existingPrepRaw: existingPrepRaw)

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

        return SunshineConfigAudit(
            configExists: configExists,
            backupExists: backupExists,
            hasSunDeckPrepCommand: prepInspection.hasExactTarget,
            isOfficePresetComplete: complete,
            presetItems: items,
            appsExcludingGlobalPrep: excludedApps,
            parseWarning: prepInspection.parseWarning
        )
    }

    /// Atomically backs up `sunshine.conf` to `sunshine.conf.bak`, then atomically writes the
    /// office preset + idempotent `global_prep_cmd` preserving all comments and unrelated keys.
    @discardableResult
    public func applyOfficePreset() throws -> SunshineConfigApplyResult {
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

        let (updatedContent, changedKeys) = renderUpdatedConfig(originalContent: originalContent)
        if !originalExists || !changedKeys.isEmpty {
            if originalExists {
                // Iron Law #2: always atomic-backup before modifying sunshine.conf.
                try Self.atomicWrite(data: originalData, to: backupURL, permissions: originalPermissions)
            }
            guard let updatedData = updatedContent.data(using: .utf8) else {
                throw SunshineConfigError.atomicWriteFailed("UTF-8 encoding failed.")
            }
            try Self.atomicWrite(data: updatedData, to: configURL, permissions: originalPermissions)

            if !originalExists {
                // Ensure a backup baseline exists even on a fresh install.
                try Self.atomicWrite(data: updatedData, to: backupURL, permissions: originalPermissions)
            }
        }

        let excludedApps = inspectAppsExcludingGlobalPrep()
        logger?.info("sunshine.office_preset_applied", "Applied Sunshine office preset atomically.", fields: [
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

    private func renderUpdatedConfig(originalContent: String) -> (content: String, changedKeys: [String]) {
        let existingMap = parseKeyValues(from: originalContent)
        let desired = desiredOfficeSettings(existingPrepRaw: existingMap["global_prep_cmd"])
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
            return (false, "现有 global_prep_cmd 不是合法 JSON 数组；应用预设时将重写该键。")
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
