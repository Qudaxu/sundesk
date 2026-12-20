import Foundation

public enum SunshineEndpointResolution: Equatable, Sendable {
    case verified(baseURL: URL, webPort: UInt16, process: SunshineProcessInfo, configURL: URL)
    case unverified(reasonCode: String)
}

public protocol SunshineEndpointResolving: Sendable {
    func resolveVerifiedEndpoint() -> SunshineEndpointResolution
}

/// Resolves and verifies the local Sunshine Web Management API endpoint (`https://127.0.0.1:<port+1>`)
/// before any Basic Auth credentials are sent. Guards against custom `port` config, custom config
/// file arguments, unreadable configs, `SyncServer` port collisions, and unverified listener PIDs.
public final class DefaultSunshineEndpointResolver: SunshineEndpointResolving, @unchecked Sendable {
    public static let defaultStreamPort = 47989
    public static let defaultWebPort: UInt16 = 47990

    private let defaultConfigURL: URL
    private let syncServerPortProvider: @Sendable () -> UInt16
    private let processDiscovery: @Sendable (UInt16?) -> SunshineProcessDiscoveryResult
    private let configReader: @Sendable (URL) -> Result<[String: String], Error>
    private let fileExists: @Sendable (String) -> Bool

    public init(
        defaultConfigURL: URL = SystemDiagnostics.defaultSunshineConfigURL(),
        syncServerPortProvider: @escaping @Sendable () -> UInt16 = { SyncProtocolConstants.defaultPort },
        processDiscovery: @escaping @Sendable (UInt16?) -> SunshineProcessDiscoveryResult = { expected in
            SystemDiagnostics.discoverSunshineProcesses(expectedWebPort: expected)
        },
        configReader: @escaping @Sendable (URL) -> Result<[String: String], Error> = { url in
            SunshineConfigManager.parseConfigFile(at: url)
        },
        fileExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(atPath: path)
        }
    ) {
        self.defaultConfigURL = defaultConfigURL
        self.syncServerPortProvider = syncServerPortProvider
        self.processDiscovery = processDiscovery
        self.configReader = configReader
        self.fileExists = fileExists
    }

    public func resolveVerifiedEndpoint() -> SunshineEndpointResolution {
        // First pass: discover single active Sunshine instance (if multiple leaves exist, hint default port).
        let hintPort = readExpectedWebPortIfReadable(at: defaultConfigURL)
        let discovery = processDiscovery(hintPort)

        guard case .singleActive(let process) = discovery else {
            switch discovery {
            case .notRunning:
                return .unverified(reasonCode: "sunshine_not_running")
            case .ambiguous:
                return .unverified(reasonCode: "instance_ambiguous")
            case .unknown(let code):
                return .unverified(reasonCode: code)
            case .singleActive:
                return .unverified(reasonCode: "instance_not_unique")
            }
        }

        guard SystemDiagnostics.isTrustedOfficialInstallPath(process.executablePath) else {
            return .unverified(reasonCode: "untrusted_executable_path")
        }

        let resolvedConfigURL: URL
        if let customArg = process.configPathArgument?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customArg.isEmpty {
            let expanded = (customArg as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                // Never assume SunDeck's working directory matches Sunshine's working directory.
                return .unverified(reasonCode: "relative_config_path_unsupported")
            }
            resolvedConfigURL = URL(fileURLWithPath: expanded, isDirectory: false)
            if !fileExists(resolvedConfigURL.path) {
                return .unverified(reasonCode: "custom_config_missing")
            }
        } else {
            resolvedConfigURL = defaultConfigURL
        }

        let parsedValues: [String: String]
        switch configReader(resolvedConfigURL) {
        case .success(let map):
            parsedValues = map
        case .failure:
            // Never silently fall back to default 47990 if the config file exists but cannot be read.
            return .unverified(reasonCode: "config_unreadable")
        }

        let streamPort: Int
        if let rawPort = parsedValues["port"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPort.isEmpty {
            guard let parsed = Int(rawPort), (1...65534).contains(parsed) else {
                return .unverified(reasonCode: "config_port_invalid")
            }
            streamPort = parsed
        } else {
            streamPort = Self.defaultStreamPort
        }

        let webPort = UInt16(streamPort + 1)
        let syncPort = syncServerPortProvider()
        if syncPort > 0 && webPort == syncPort {
            return .unverified(reasonCode: "port_conflicts_sync_server")
        }

        guard process.listeningLoopbackTCPPorts.contains(webPort) else {
            return .unverified(reasonCode: "port_not_owned_by_sunshine")
        }

        guard let baseURL = URL(string: "https://127.0.0.1:\(webPort)") else {
            return .unverified(reasonCode: "invalid_base_url")
        }
        return .verified(baseURL: baseURL, webPort: webPort, process: process, configURL: resolvedConfigURL)
    }

    private func readExpectedWebPortIfReadable(at url: URL) -> UInt16? {
        guard case .success(let map) = configReader(url) else {
            return nil
        }
        guard let rawPort = map["port"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPort.isEmpty else {
            return Self.defaultWebPort
        }
        guard let parsed = Int(rawPort), (1...65534).contains(parsed) else {
            return nil
        }
        return UInt16(parsed + 1)
    }
}
