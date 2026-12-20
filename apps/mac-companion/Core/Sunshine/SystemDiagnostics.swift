import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SystemConfiguration

public struct PermissionDiagnostics: Equatable, Sendable {
    public let screenRecordingGranted: Bool
    public let accessibilityGranted: Bool

    public init(screenRecordingGranted: Bool, accessibilityGranted: Bool) {
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
    }

    public var allGranted: Bool {
        screenRecordingGranted && accessibilityGranted
    }
}

public struct SunshineRecognizedDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let uuid: String?
    public let name: String

    public init(uuid: String? = nil, name: String) {
        let trimmedUUID = uuid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUUID = (trimmedUUID?.isEmpty == false) ? trimmedUUID : nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? SunDeckL10n.t("Moonlight Device", zh: "Moonlight 设备") : trimmedName
        self.uuid = cleanedUUID
        self.name = finalName
        self.id = cleanedUUID ?? "name:\(finalName.lowercased())"
    }
}

public enum SunDeckDevicePairState: Equatable, Sendable {
    case unpaired
    case pairedOffline(clientId: String, clientOS: ClientOS)
    case pairedConnected(clientId: String, clientOS: ClientOS)

    public var isPaired: Bool {
        switch self {
        case .unpaired:
            return false
        case .pairedOffline, .pairedConnected:
            return true
        }
    }

    public var isConnected: Bool {
        if case .pairedConnected = self {
            return true
        }
        return false
    }
}

public struct RecognizedDevicePairingStatus: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let recognizedBySunshine: Bool
    public let sunDeckState: SunDeckDevicePairState
    public let sunshineUUIDs: [String]

    public init(
        id: String,
        name: String,
        recognizedBySunshine: Bool,
        sunDeckState: SunDeckDevicePairState,
        sunshineUUIDs: [String] = []
    ) {
        self.id = id
        self.name = name
        self.recognizedBySunshine = recognizedBySunshine
        self.sunDeckState = sunDeckState
        self.sunshineUUIDs = sunshineUUIDs
    }
}

public enum DevicePairingStatusResolver {
    public static func normalizeDeviceName(_ raw: String) -> String {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasSuffix(".local"), normalized.count > ".local".count {
            normalized.removeLast(".local".count)
        }
        return normalized
    }

    /// Resolves Sunshine-recognized devices against SunDeck's paired and active WebSocket clients.
    public static func resolve(
        sunshineDevices: [SunshineRecognizedDevice],
        pairedClients: [PairedClientSummary],
        connectedClientIds: Set<String>
    ) -> [RecognizedDevicePairingStatus] {
        let normalizedConnectedIds = Set(connectedClientIds.map { $0.lowercased() })
        func isClientConnected(_ clientId: String) -> Bool {
            normalizedConnectedIds.contains(clientId.lowercased())
        }

        let sortedClients = pairedClients.sorted { lhs, rhs in
            let lhsOnline = isClientConnected(lhs.id)
            let rhsOnline = isClientConnected(rhs.id)
            if lhsOnline != rhsOnline {
                return lhsOnline && !rhsOnline
            }
            return lhs.pairedAt > rhs.pairedAt
        }

        var uuidsByName: [String: [String]] = [:]
        for sunDevice in sunshineDevices {
            let key = normalizeDeviceName(sunDevice.name)
            if let uuid = sunDevice.uuid, !uuid.isEmpty {
                var list = uuidsByName[key] ?? []
                if !list.contains(uuid) {
                    list.append(uuid)
                }
                uuidsByName[key] = list
            }
        }

        var consumedClientIds = Set<String>()
        var seenSunshineNames = Set<String>()
        var results: [RecognizedDevicePairingStatus] = []

        for sunDevice in sunshineDevices {
            let sunNormalized = normalizeDeviceName(sunDevice.name)
            guard seenSunshineNames.insert(sunNormalized).inserted else {
                continue
            }
            let matchedClient = sortedClients.first { client in
                guard !consumedClientIds.contains(client.id) else { return false }
                return normalizeDeviceName(client.clientName) == sunNormalized
            }

            let state: SunDeckDevicePairState
            if let client = matchedClient {
                consumedClientIds.insert(client.id)
                state = isClientConnected(client.id)
                    ? .pairedConnected(clientId: client.id, clientOS: client.clientOS)
                    : .pairedOffline(clientId: client.id, clientOS: client.clientOS)
            } else {
                state = .unpaired
            }

            results.append(RecognizedDevicePairingStatus(
                id: "sunshine:\(sunDevice.id)",
                name: sunDevice.name,
                recognizedBySunshine: true,
                sunDeckState: state,
                sunshineUUIDs: uuidsByName[sunNormalized] ?? []
            ))
        }

        for client in sortedClients where !consumedClientIds.contains(client.id) {
            let state: SunDeckDevicePairState = isClientConnected(client.id)
                ? .pairedConnected(clientId: client.id, clientOS: client.clientOS)
                : .pairedOffline(clientId: client.id, clientOS: client.clientOS)
            results.append(RecognizedDevicePairingStatus(
                id: "sundeck:\(client.id)",
                name: client.clientName,
                recognizedBySunshine: false,
                sunDeckState: state
            ))
        }

        return results
    }
}

public struct SunshineInstallDiagnostics: Equatable, Sendable {
    public let installed: Bool
    public let binaryPath: String?
    public let runningPIDs: [Int32]
    public let configPath: String
    public let configExists: Bool
    public let backupPath: String
    public let backupExists: Bool
    public let appsJSONPath: String
    public let appsJSONExists: Bool
    public let launchAgentPlistExists: Bool
    public let legacyAppSupportConfigPath: String?
    public let detectedVersion: String?
    public let updateHint: SunshineUpdateHint?

    public var isRunning: Bool { !runningPIDs.isEmpty }

    public init(
        installed: Bool,
        binaryPath: String?,
        runningPIDs: [Int32],
        configPath: String,
        configExists: Bool,
        backupPath: String,
        backupExists: Bool,
        appsJSONPath: String,
        appsJSONExists: Bool,
        launchAgentPlistExists: Bool,
        legacyAppSupportConfigPath: String? = nil,
        detectedVersion: String? = nil,
        updateHint: SunshineUpdateHint? = nil
    ) {
        self.installed = installed
        self.binaryPath = binaryPath
        self.runningPIDs = runningPIDs
        self.configPath = configPath
        self.configExists = configExists
        self.backupPath = backupPath
        self.backupExists = backupExists
        self.appsJSONPath = appsJSONPath
        self.appsJSONExists = appsJSONExists
        self.launchAgentPlistExists = launchAgentPlistExists
        self.legacyAppSupportConfigPath = legacyAppSupportConfigPath
        self.detectedVersion = detectedVersion
        self.updateHint = updateHint
    }
}

public struct NetworkDiagnosticsSummary: Equatable, Sendable {
    public let candidates: [CandidateNetworkAddress]
    public let tailscaleAddresses: [CandidateNetworkAddress]
    public let publicIPv6Addresses: [CandidateNetworkAddress]
    public let lanIPv4Addresses: [CandidateNetworkAddress]

    public var hasTailscale: Bool { !tailscaleAddresses.isEmpty }
    public var hasPublicIPv6: Bool { !publicIPv6Addresses.isEmpty }
    public var hasRemotePath: Bool { hasTailscale || hasPublicIPv6 }
    public var recommendedAddress: CandidateNetworkAddress? { candidates.first }

    public init(candidates: [CandidateNetworkAddress]) {
        self.candidates = candidates
        self.tailscaleAddresses = candidates.filter { $0.kind == .tailscaleIPv4 || $0.kind == .tailscaleIPv6 }
        self.publicIPv6Addresses = candidates.filter { $0.kind == .publicIPv6 }
        self.lanIPv4Addresses = candidates.filter { $0.kind == .lanIPv4 }
    }
}

public struct FullSystemDiagnosticsReport: Equatable, Sendable {
    public let permissions: PermissionDiagnostics
    public let sunshine: SunshineInstallDiagnostics
    public let network: NetworkDiagnosticsSummary
    public let configAudit: SunshineConfigAudit
    public let checkedAt: Date

    public init(
        permissions: PermissionDiagnostics,
        sunshine: SunshineInstallDiagnostics,
        network: NetworkDiagnosticsSummary,
        configAudit: SunshineConfigAudit,
        checkedAt: Date = Date()
    ) {
        self.permissions = permissions
        self.sunshine = sunshine
        self.network = network
        self.configAudit = configAudit
        self.checkedAt = checkedAt
    }
}

public enum OnboardingPolicy {
    public static let completedOrSkippedDefaultsKey = "SunDeckOnboardingCompleted"

    public static func shouldAutoPresent(
        hasCompletedOrSkipped: Bool,
        allPermissionsGranted: Bool,
        hasSunDeckPrepCommand: Bool,
        disableAutoEnv: Bool = false
    ) -> Bool {
        guard !disableAutoEnv, !hasCompletedOrSkipped else {
            return false
        }
        return !allPermissionsGranted || !hasSunDeckPrepCommand
    }
}

public enum SunshineInstallKind: String, Equatable, Sendable {
    case appBundle
    case homebrew
    case other
}

public struct SunshineProcessInfo: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let startTime: Date
    public let executablePath: String
    public let installKind: SunshineInstallKind
    public let listeningTCPPorts: [UInt16]
    public let listeningLoopbackTCPPorts: [UInt16]
    public let chainPIDs: [Int32]
    public let configPathArgument: String?
    public let isConsoleUserMatch: Bool?

    public init(
        pid: Int32,
        ppid: Int32,
        startTime: Date,
        executablePath: String,
        installKind: SunshineInstallKind,
        listeningTCPPorts: [UInt16] = [],
        listeningLoopbackTCPPorts: [UInt16]? = nil,
        chainPIDs: [Int32] = [],
        configPathArgument: String? = nil,
        isConsoleUserMatch: Bool? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.startTime = startTime
        self.executablePath = executablePath
        self.installKind = installKind
        self.listeningTCPPorts = listeningTCPPorts
        self.listeningLoopbackTCPPorts = listeningLoopbackTCPPorts ?? listeningTCPPorts
        self.chainPIDs = chainPIDs
        self.configPathArgument = configPathArgument
        self.isConsoleUserMatch = isConsoleUserMatch
    }
}

public enum SunshineProcessDiscoveryResult: Equatable, Sendable {
    case notRunning
    case singleActive(SunshineProcessInfo)
    case ambiguous(instanceCount: Int, pids: [Int32])
    case unknown(reasonCode: String)
}

public struct RawSunshineProcessCandidate: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let ruid: uid_t
    public let startTime: Date
    public let executablePath: String
    public let arguments: [String]
    public let listeningTCPPorts: [UInt16]
    public let listeningLoopbackTCPPorts: [UInt16]

    public init(
        pid: Int32,
        ppid: Int32,
        ruid: uid_t,
        startTime: Date,
        executablePath: String,
        arguments: [String] = [],
        listeningTCPPorts: [UInt16] = [],
        listeningLoopbackTCPPorts: [UInt16]? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.ruid = ruid
        self.startTime = startTime
        self.executablePath = executablePath
        self.arguments = arguments
        self.listeningTCPPorts = listeningTCPPorts
        self.listeningLoopbackTCPPorts = listeningLoopbackTCPPorts ?? listeningTCPPorts
    }
}

public enum SystemDiagnostics {
    public static let screenRecordingSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!
    public static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    public static func defaultSunshineConfigDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("sunshine", isDirectory: true)
    }

    public static func defaultSunshineConfigURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        defaultSunshineConfigDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent("sunshine.conf", isDirectory: false)
    }

    public static func defaultAppsJSONURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        defaultSunshineConfigDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent("apps.json", isDirectory: false)
    }

    public static func checkPermissions() -> PermissionDiagnostics {
        PermissionDiagnostics(
            screenRecordingGranted: CGPreflightScreenCaptureAccess(),
            accessibilityGranted: AXIsProcessTrusted()
        )
    }

    @discardableResult
    public static func requestScreenRecordingAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func requestAccessibilityPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func openScreenRecordingSettings() {
        DispatchQueue.main.async {
            NSWorkspace.shared.open(screenRecordingSettingsURL)
        }
    }

    public static func openAccessibilitySettings() {
        SunshineProcessTracker.openAccessibilitySettings()
    }

    internal static func performPermissionRequestAndOpen(
        request: @escaping @Sendable () -> Void,
        open: @escaping @Sendable () -> Void,
        openDelaySeconds: TimeInterval = 0.15
    ) {
        request()
        if openDelaySeconds <= 0 {
            DispatchQueue.main.async {
                open()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + openDelaySeconds) {
                open()
            }
        }
    }

    public static func requestAndOpenScreenRecordingSettings() {
        performPermissionRequestAndOpen(
            request: { _ = requestScreenRecordingAccess() },
            open: { openScreenRecordingSettings() }
        )
    }

    public static func requestAndOpenAccessibilitySettings() {
        performPermissionRequestAndOpen(
            request: { requestAccessibilityPrompt() },
            open: { openAccessibilitySettings() }
        )
    }

    @discardableResult
    public static func resetAccessibilityPermission(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        runner: ((String, [String]) -> Int32)? = nil
    ) -> Bool {
        runTCCReset(service: "Accessibility", bundleIdentifier: bundleIdentifier, runner: runner)
    }

    public static func resetAndOpenAccessibilitySettings(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        _ = resetAccessibilityPermission(bundleIdentifier: bundleIdentifier)
        requestAndOpenAccessibilitySettings()
    }

    @discardableResult
    public static func resetScreenRecordingPermission(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        runner: ((String, [String]) -> Int32)? = nil
    ) -> Bool {
        runTCCReset(service: "ScreenCapture", bundleIdentifier: bundleIdentifier, runner: runner)
    }

    public static func resetAndOpenScreenRecordingSettings(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        _ = resetScreenRecordingPermission(bundleIdentifier: bundleIdentifier)
        requestAndOpenScreenRecordingSettings()
    }

    private static func runTCCReset(
        service: String,
        bundleIdentifier: String?,
        runner: ((String, [String]) -> Int32)?
    ) -> Bool {
        guard let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty else {
            return false
        }
        let executablePath = "/usr/bin/tccutil"
        let arguments = ["reset", service, bundleID]
        if let runner {
            return runner(executablePath, arguments) == 0
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    public static func classifyInstallKind(executablePath: String) -> SunshineInstallKind {
        let lower = executablePath.lowercased()
        if lower.contains(".app/contents/macos/") {
            return .appBundle
        }
        if lower.contains("/homebrew/") || lower.contains("/usr/local/cellar/") || lower.contains("/usr/local/opt/") {
            return .homebrew
        }
        return .other
    }

    public static func isTrustedOfficialInstallPath(_ executablePath: String) -> Bool {
        let normalized = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath().path.lowercased()
        if normalized == "/applications/sunshine.app/contents/macos/sunshine" {
            return true
        }
        if normalized.hasPrefix("/opt/homebrew/cellar/sunshine/") && normalized.hasSuffix("/sunshine") {
            return true
        }
        if normalized.hasPrefix("/usr/local/cellar/sunshine/") && normalized.hasSuffix("/sunshine") {
            return true
        }
        if normalized.hasPrefix("/opt/homebrew/opt/sunshine/") && normalized.hasSuffix("/sunshine") {
            return true
        }
        if normalized.hasPrefix("/usr/local/opt/sunshine/") && normalized.hasSuffix("/sunshine") {
            return true
        }
        return false
    }

    public static func appBundleURL(for executablePath: String) -> URL? {
        guard let range = executablePath.range(of: ".app/Contents/MacOS/", options: [.caseInsensitive]) else {
            return nil
        }
        let bundlePath = String(executablePath[..<range.lowerBound]) + ".app"
        return URL(fileURLWithPath: bundlePath, isDirectory: true)
    }

    private static let shortLivedCLIFlags: Set<String> = [
        "--creds", "--help", "-h", "--version", "-v", "--version-only", "--list-devices"
    ]

    public static func parseSunshineArguments(
        _ arguments: [String]
    ) -> (isShortLivedCLI: Bool, configPathArgument: String?) {
        // arguments[0] is argv[0] (program path).
        let rest = arguments.count > 1 ? Array(arguments.dropFirst()) : []
        for arg in rest {
            let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            if shortLivedCLIFlags.contains(trimmed.lowercased()) {
                return (true, nil)
            }
        }
        let firstPositional = rest.first { arg in
            let t = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && !t.hasPrefix("-")
        }
        return (false, firstPositional)
    }

    public static func currentConsoleUserUID() -> uid_t? {
        var uid: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) else {
            return nil
        }
        let userName = name as String
        if userName.isEmpty || userName == "loginwindow" {
            return nil
        }
        return uid
    }

    /// Pure resolution logic for unit testing and live kernel sampling.
    public static func resolveSunshineProcesses(
        candidates: [RawSunshineProcessCandidate],
        sysctlSucceeded: Bool,
        currentUID: uid_t = getuid(),
        expectedWebPort: UInt16? = nil,
        consoleUserUID: uid_t? = nil
    ) -> SunshineProcessDiscoveryResult {
        guard sysctlSucceeded else {
            return .unknown(reasonCode: "sysctl_failed")
        }

        let userCandidates = candidates.filter { $0.ruid == currentUID }
        var serviceCandidates: [(candidate: RawSunshineProcessCandidate, configArg: String?)] = []
        serviceCandidates.reserveCapacity(userCandidates.count)
        for cand in userCandidates {
            let parsed = parseSunshineArguments(cand.arguments)
            if parsed.isShortLivedCLI {
                continue
            }
            serviceCandidates.append((cand, parsed.configPathArgument))
        }

        guard !serviceCandidates.isEmpty else {
            return .notRunning
        }

        let byPID = Dictionary(uniqueKeysWithValues: serviceCandidates.map { ($0.candidate.pid, $0) })
        let pidSet = Set(byPID.keys)

        // Group into connected parent-child lineages.
        var rootByPID: [Int32: Int32] = [:]
        func findRoot(_ pid: Int32) -> Int32 {
            if let cached = rootByPID[pid] {
                return cached
            }
            var visited = Set<Int32>()
            var current = pid
            while let entry = byPID[current],
                  pidSet.contains(entry.candidate.ppid),
                  entry.candidate.ppid != current,
                  visited.insert(current).inserted {
                current = entry.candidate.ppid
            }
            rootByPID[pid] = current
            return current
        }

        var groups: [Int32: [(candidate: RawSunshineProcessCandidate, configArg: String?)]] = [:]
        for item in serviceCandidates {
            let root = findRoot(item.candidate.pid)
            groups[root, default: []].append(item)
        }

        if groups.count > 1 {
            let allPIDs = serviceCandidates.map(\.candidate.pid).sorted()
            return .ambiguous(instanceCount: groups.count, pids: allPIDs)
        }

        guard let singleGroup = groups.values.first, !singleGroup.isEmpty else {
            return .notRunning
        }

        let parentPIDsInGroup = Set(singleGroup.map(\.candidate.ppid))
        let leaves = singleGroup.filter { !parentPIDsInGroup.contains($0.candidate.pid) }
        let leafCandidates = leaves.isEmpty ? singleGroup : leaves

        let chosen: (candidate: RawSunshineProcessCandidate, configArg: String?)
        if leafCandidates.count == 1 {
            chosen = leafCandidates[0]
        } else {
            // Multiple leaves in one lineage: disambiguate using kernel-verified listening TCP port.
            let targetPort = expectedWebPort
            let matchingExpected: [(candidate: RawSunshineProcessCandidate, configArg: String?)]
            if let targetPort {
                matchingExpected = leafCandidates.filter { $0.candidate.listeningTCPPorts.contains(targetPort) }
            } else {
                matchingExpected = []
            }
            if matchingExpected.count == 1 {
                chosen = matchingExpected[0]
            } else {
                let anyListening = leafCandidates.filter { !$0.candidate.listeningTCPPorts.isEmpty }
                if anyListening.count == 1 {
                    chosen = anyListening[0]
                } else {
                    let ambiguousPIDs = leafCandidates.map(\.candidate.pid).sorted()
                    return .ambiguous(instanceCount: leafCandidates.count, pids: ambiguousPIDs)
                }
            }
        }

        let cand = chosen.candidate
        // Collect ONLY strict ancestors of the chosen leaf (never sibling leaves in a forked lineage).
        var ancestors: [Int32] = []
        var visitedAncestors = Set<Int32>()
        var cursorPID: Int32 = cand.pid
        while visitedAncestors.insert(cursorPID).inserted {
            ancestors.append(cursorPID)
            guard let entry = byPID[cursorPID],
                  pidSet.contains(entry.candidate.ppid),
                  entry.candidate.ppid != cursorPID else {
                break
            }
            cursorPID = entry.candidate.ppid
        }
        let consoleMatch = consoleUserUID.map { $0 == cand.ruid }
        let info = SunshineProcessInfo(
            pid: cand.pid,
            ppid: cand.ppid,
            startTime: cand.startTime,
            executablePath: cand.executablePath,
            installKind: classifyInstallKind(executablePath: cand.executablePath),
            listeningTCPPorts: cand.listeningTCPPorts.sorted(),
            listeningLoopbackTCPPorts: cand.listeningLoopbackTCPPorts.sorted(),
            chainPIDs: ancestors.sorted(),
            configPathArgument: chosen.configArg,
            isConsoleUserMatch: consoleMatch
        )
        return .singleActive(info)
    }

    public static func discoverSunshineProcesses(
        expectedWebPort: UInt16? = nil
    ) -> SunshineProcessDiscoveryResult {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            return .unknown(reasonCode: "sysctl_failed")
        }

        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else {
            return .unknown(reasonCode: "sysctl_failed")
        }

        let currentUID = getuid()
        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        var candidates: [RawSunshineProcessCandidate] = []

        for i in 0..<actualCount {
            var comm = procs[i].kp_proc.p_comm
            let name = withUnsafePointer(to: &comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard name.caseInsensitiveCompare("sunshine") == .orderedSame else {
                continue
            }
            let pid = procs[i].kp_proc.p_pid
            let ppid = procs[i].kp_eproc.e_ppid
            let ruid = procs[i].kp_eproc.e_pcred.p_ruid
            guard ruid == currentUID else {
                continue
            }

            let tv = procs[i].kp_proc.p_un.__p_starttime
            let startTime = Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000.0)

            var pathBuf = [CChar](repeating: 0, count: 4096)
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            guard pathLen > 0 else {
                if Darwin.kill(pid, 0) == 0 || errno == EPERM {
                    return .unknown(reasonCode: "pidpath_unavailable")
                }
                continue
            }
            let executablePath = String(cString: pathBuf)

            guard let args = readProcessArguments(pid: pid) else {
                if Darwin.kill(pid, 0) == 0 || errno == EPERM {
                    return .unknown(reasonCode: "procargs_unavailable")
                }
                continue
            }

            let portInfo = readListeningTCPPorts(pid: pid)
            candidates.append(RawSunshineProcessCandidate(
                pid: pid,
                ppid: ppid,
                ruid: ruid,
                startTime: startTime,
                executablePath: executablePath,
                arguments: args,
                listeningTCPPorts: portInfo.all,
                listeningLoopbackTCPPorts: portInfo.loopbackOrWildcard
            ))
        }

        return resolveSunshineProcesses(
            candidates: candidates,
            sysctlSucceeded: true,
            currentUID: currentUID,
            expectedWebPort: expectedWebPort,
            consoleUserUID: currentConsoleUserUID()
        )
    }

    private static func readProcessArguments(pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc >= 0 else { return nil }

        var offset = MemoryLayout<Int32>.size
        // Skip exec_path C string.
        while offset < size && buffer[offset] != 0 {
            offset += 1
        }
        // Skip trailing NUL padding between exec_path and argv[0].
        while offset < size && buffer[offset] == 0 {
            offset += 1
        }

        var args: [String] = []
        args.reserveCapacity(Int(min(argc, 64)))
        for _ in 0..<Int(min(argc, 64)) {
            guard offset < size else { break }
            let start = offset
            while offset < size && buffer[offset] != 0 {
                offset += 1
            }
            if let str = String(bytes: buffer[start..<offset], encoding: .utf8) {
                args.append(str)
            }
            offset += 1
        }
        return args
    }

    private static func readListeningTCPPorts(pid: Int32) -> (all: [UInt16], loopbackOrWildcard: [UInt16]) {
        let estimatedBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard estimatedBytes > 0 else { return ([], []) }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = max(1, Int(estimatedBytes) / stride)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let filledBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(capacity * stride))
        guard filledBytes > 0 else { return ([], []) }
        let actualCount = Int(filledBytes) / stride

        var allPorts = Set<UInt16>()
        var loopbackPorts = Set<UInt16>()
        for i in 0..<actualCount where fds[i].proc_fdtype == PROX_FDTYPE_SOCKET {
            var sock = socket_fdinfo()
            let expectedSize = Int32(MemoryLayout<socket_fdinfo>.stride)
            let got = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &sock, expectedSize)
            if got == expectedSize,
               sock.psi.soi_kind == SOCKINFO_TCP,
               sock.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN {
                let ini = sock.psi.soi_proto.pri_tcp.tcpsi_ini
                let rawPort = UInt16(truncatingIfNeeded: ini.insi_lport)
                let port = UInt16(bigEndian: rawPort)
                guard port > 0 else { continue }
                allPorts.insert(port)

                let vflag = ini.insi_vflag
                var acceptsIPv4Loopback = false
                if (vflag & UInt8(INI_IPV4)) != 0 {
                    let addr = ini.insi_laddr.ina_46.i46a_addr4.s_addr
                    let hostOrder = UInt32(bigEndian: addr)
                    // Actual REST requests connect strictly to IPv4 127.0.0.1.
                    if hostOrder == INADDR_ANY || hostOrder == INADDR_LOOPBACK {
                        acceptsIPv4Loopback = true
                    }
                }
                if (vflag & UInt8(INI_IPV6)) != 0 {
                    let b = ini.insi_laddr.ina_6.__u6_addr.__u6_addr8
                    let isAnyV6 = (b.0 | b.1 | b.2 | b.3 | b.4 | b.5 | b.6 | b.7 | b.8 | b.9 | b.10 | b.11 | b.12 | b.13 | b.14 | b.15) == 0
                    let isMappedLoopbackV4 = (b.0 | b.1 | b.2 | b.3 | b.4 | b.5 | b.6 | b.7 | b.8 | b.9) == 0
                        && b.10 == 0xFF && b.11 == 0xFF
                        && b.12 == 127 && b.13 == 0 && b.14 == 0 && b.15 == 1
                    // Accept IPv6 dual-stack wildcard (::) or ::ffff:127.0.0.1, NOT ::1 alone.
                    if isAnyV6 || isMappedLoopbackV4 {
                        acceptsIPv4Loopback = true
                    }
                }
                if acceptsIPv4Loopback {
                    loopbackPorts.insert(port)
                }
            }
        }
        return (Array(allPorts).sorted(), Array(loopbackPorts).sorted())
    }

    public static func findRunningSunshinePIDs() -> [Int32] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            return []
        }

        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else {
            return []
        }

        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        var pids: [Int32] = []
        for i in 0..<actualCount {
            var comm = procs[i].kp_proc.p_comm
            let name = withUnsafePointer(to: &comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name.caseInsensitiveCompare("sunshine") == .orderedSame {
                pids.append(procs[i].kp_proc.p_pid)
            }
        }
        return pids.sorted()
    }

    public static func detectSunshineInstallation(
        configURL: URL = defaultSunshineConfigURL(),
        appsJSONURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        runningPIDsProvider: () -> [Int32] = { findRunningSunshinePIDs() }
    ) -> SunshineInstallDiagnostics {
        let resolvedAppsURL = appsJSONURL ?? configURL.deletingLastPathComponent().appendingPathComponent("apps.json")
        let backupURL = SunshineConfigManager.backupURL(for: configURL)

        var candidateBinaries = [
            "/opt/homebrew/bin/sunshine",
            "/usr/local/bin/sunshine",
            "/Applications/Sunshine.app/Contents/MacOS/sunshine"
        ]
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir), isDirectory: true)
                    .appendingPathComponent("sunshine", isDirectory: false)
                    .path
                if !candidateBinaries.contains(candidate) {
                    candidateBinaries.append(candidate)
                }
            }
        }

        let foundBinary = candidateBinaries.first { fileManager.isExecutableFile(atPath: $0) }
        let appBundleExists = fileManager.fileExists(atPath: "/Applications/Sunshine.app")
        let pids = runningPIDsProvider()

        let launchAgentPlist = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("homebrew.mxcl.sunshine.plist", isDirectory: false)
        let legacyConfig = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("sunshine", isDirectory: true)
            .appendingPathComponent("sunshine.conf", isDirectory: false)

        let primaryExists = fileManager.fileExists(atPath: configURL.path)
        let legacyExists = !primaryExists && fileManager.fileExists(atPath: legacyConfig.path)
        let installed = foundBinary != nil || appBundleExists || !pids.isEmpty
        let resolvedBinaryPath = foundBinary ?? (appBundleExists ? "/Applications/Sunshine.app" : nil)
        let detectedVersion = installed
            ? SunshineVersionAdvisor.detectInstalledVersion(binaryPath: resolvedBinaryPath, fileManager: fileManager)
            : nil
        let updateHint = SunshineVersionAdvisor.evaluateUpdateHint(
            installed: installed,
            detectedVersion: detectedVersion
        )

        return SunshineInstallDiagnostics(
            installed: installed,
            binaryPath: resolvedBinaryPath,
            runningPIDs: pids,
            configPath: configURL.path,
            configExists: primaryExists,
            backupPath: backupURL.path,
            backupExists: fileManager.fileExists(atPath: backupURL.path),
            appsJSONPath: resolvedAppsURL.path,
            appsJSONExists: fileManager.fileExists(atPath: resolvedAppsURL.path),
            launchAgentPlistExists: fileManager.fileExists(atPath: launchAgentPlist.path),
            legacyAppSupportConfigPath: legacyExists ? legacyConfig.path : nil,
            detectedVersion: detectedVersion,
            updateHint: updateHint
        )
    }

    public static func collectFullReport(
        configManager: SunshineConfigManager = SunshineConfigManager()
    ) -> FullSystemDiagnosticsReport {
        let perms = checkPermissions()
        let sunshine = detectSunshineInstallation(
            configURL: configManager.configURL,
            appsJSONURL: configManager.appsJSONURL
        )
        let net = NetworkDiagnosticsSummary(candidates: NetworkAddressDiscovery.discoverCandidates())
        let audit = configManager.auditCurrentConfig()
        return FullSystemDiagnosticsReport(
            permissions: perms,
            sunshine: sunshine,
            network: net,
            configAudit: audit
        )
    }

    /// Legacy completion wrapper that delegates to `SunshineAPIClient` so all restart
    /// paths share identical endpoint verification and post-restart checks.
    public static func restartSunshineViaLocalREST(
        baseURL: URL = SunshineAPIClient.defaultBaseURL,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        let client = SunshineAPIClient(baseURL: baseURL)
        Task {
            let result = await client.restartSunshine()
            switch result {
            case .success:
                completion(.success(()))
            case .failure(let err):
                completion(.failure(NSError(
                    domain: "com.sundeck.sunshine",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: err.error.message]
                )))
            }
        }
    }
}
