import Foundation

public enum CLIScaleMode: String, Codable, Sendable, CaseIterable {
    case auto
    case hidpi3x = "hidpi_3x"
    case hidpi2x = "hidpi_2x"
    case hidpi1_5x = "hidpi_1_5x"
    case hidpi1_25x = "hidpi_1_25x"
    case native1x = "native_1x"
}

public enum CLICommand: Equatable, Sendable {
    case sessionStart(SessionStartPayload)
    case sessionStop(SessionStopPayload)
    case status(StatusPayload)
    case help
    case version
}

public struct SessionStartPayload: Codable, Equatable, Sendable {
    public let action: String
    public let clientWidth: Int
    public let clientHeight: Int
    public let clientFPS: Int
    public let hdr: Bool
    public let appName: String
    public let scaleMode: CLIScaleMode?
    public let requestId: String

    enum CodingKeys: String, CodingKey {
        case action
        case clientWidth = "client_width"
        case clientHeight = "client_height"
        case clientFPS = "client_fps"
        case hdr
        case appName = "app_name"
        case scaleMode = "scale_mode"
        case requestId = "request_id"
    }

    public init(
        clientWidth: Int,
        clientHeight: Int,
        clientFPS: Int,
        hdr: Bool,
        appName: String,
        scaleMode: CLIScaleMode?,
        requestId: String = UUID().uuidString.lowercased()
    ) {
        self.action = "session_start"
        self.clientWidth = clientWidth
        self.clientHeight = clientHeight
        self.clientFPS = clientFPS
        self.hdr = hdr
        self.appName = appName
        self.scaleMode = scaleMode
        self.requestId = requestId
    }
}

public struct SessionStopPayload: Codable, Equatable, Sendable {
    public let action: String
    public let reason: String?
    public let requestId: String

    enum CodingKeys: String, CodingKey {
        case action
        case reason
        case requestId = "request_id"
    }

    public init(reason: String? = "sunshine_undo", requestId: String = UUID().uuidString.lowercased()) {
        self.action = "session_stop"
        self.reason = reason
        self.requestId = requestId
    }
}

public struct StatusPayload: Codable, Equatable, Sendable {
    public let action: String
    public let requestId: String

    enum CodingKeys: String, CodingKey {
        case action
        case requestId = "request_id"
    }

    public init(requestId: String = UUID().uuidString.lowercased()) {
        self.action = "status"
        self.requestId = requestId
    }
}

public struct ParsedCLIInvocation: Equatable, Sendable {
    public let command: CLICommand
    public let strict: Bool
    public let socketPath: String
    public let timeoutMs: Int

    public init(command: CLICommand, strict: Bool, socketPath: String, timeoutMs: Int = 3000) {
        self.command = command
        self.strict = strict
        self.socketPath = socketPath
        self.timeoutMs = timeoutMs
    }
}

public enum CLIParseError: Error, LocalizedError, Equatable, Sendable {
    case invalidArguments(String)
    case missingEnvironment(String)
    case invalidEnvironment(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArguments(let msg),
             .missingEnvironment(let msg),
             .invalidEnvironment(let msg):
            return msg
        }
    }

    public var errorCode: String {
        switch self {
        case .missingEnvironment:
            return "IPC_MISSING_ENV"
        case .invalidArguments, .invalidEnvironment:
            return "IPC_INVALID_REQUEST"
        }
    }
}

public enum EnvParser {
    public static let cliVersion = "1.0.0-beta.1"

    public static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let overridePath = environment["SUNDECK_SOCKET_PATH"], !overridePath.isEmpty {
            return (overridePath as NSString).expandingTildeInPath
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("SunDeck", isDirectory: true)
            .appendingPathComponent("sundeck.sock", isDirectory: false)
            .path
    }

    public static func parse(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ParsedCLIInvocation {
        var positional: [String] = []
        var strict = false
        var socketOverride: String?
        var scaleOverride: CLIScaleMode?
        var reasonOverride: String?
        var widthOverride: Int?
        var heightOverride: Int?
        var fpsOverride: Int?
        var hdrOverride: Bool?
        var appNameOverride: String?

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h":
                return ParsedCLIInvocation(
                    command: .help,
                    strict: strict,
                    socketPath: socketOverride ?? defaultSocketPath(environment: environment)
                )
            case "--version", "-v":
                return ParsedCLIInvocation(
                    command: .version,
                    strict: strict,
                    socketPath: socketOverride ?? defaultSocketPath(environment: environment)
                )
            case "--strict":
                strict = true
                index += 1
            case "--socket":
                let val = try nextValue(arguments, after: index, flag: arg)
                socketOverride = (val as NSString).expandingTildeInPath
                index += 2
            case "--scale":
                let val = try nextValue(arguments, after: index, flag: arg)
                guard let parsed = CLIScaleMode(rawValue: val) else {
                    throw CLIParseError.invalidArguments("Invalid --scale value '\(val)'.")
                }
                scaleOverride = parsed
                index += 2
            case "--reason":
                let val = try nextValue(arguments, after: index, flag: arg)
                guard val.count <= 128 else {
                    throw CLIParseError.invalidArguments("--reason exceeds 128 characters.")
                }
                reasonOverride = val
                index += 2
            case "--width":
                let val = try nextValue(arguments, after: index, flag: arg)
                widthOverride = try parseBoundedInt(val, name: "--width", min: 320, max: 15_360, isEnv: false)
                index += 2
            case "--height":
                let val = try nextValue(arguments, after: index, flag: arg)
                heightOverride = try parseBoundedInt(val, name: "--height", min: 240, max: 8_640, isEnv: false)
                index += 2
            case "--fps":
                let val = try nextValue(arguments, after: index, flag: arg)
                fpsOverride = try parseBoundedInt(val, name: "--fps", min: 1, max: 240, isEnv: false)
                index += 2
            case "--hdr":
                let val = try nextValue(arguments, after: index, flag: arg)
                hdrOverride = parseBool(val)
                index += 2
            case "--app-name":
                let val = try nextValue(arguments, after: index, flag: arg)
                guard !val.isEmpty, val.count <= 256 else {
                    throw CLIParseError.invalidArguments("--app-name must be 1..256 characters.")
                }
                appNameOverride = val
                index += 2
            default:
                if arg.hasPrefix("-") {
                    throw CLIParseError.invalidArguments("Unknown flag '\(arg)'.")
                }
                positional.append(arg)
                index += 1
            }
        }

        let resolvedSocket = socketOverride ?? defaultSocketPath(environment: environment)

        guard let first = positional.first else {
            throw CLIParseError.invalidArguments("Missing subcommand. Expected: session start | session stop | status.")
        }

        switch first {
        case "status":
            guard positional.count == 1 else {
                throw CLIParseError.invalidArguments("Unexpected arguments after 'status'.")
            }
            return ParsedCLIInvocation(
                command: .status(StatusPayload()),
                strict: strict,
                socketPath: resolvedSocket
            )

        case "session":
            guard positional.count == 2 else {
                throw CLIParseError.invalidArguments("Expected 'session start' or 'session stop'.")
            }
            switch positional[1] {
            case "start":
                let width: Int
                if let w = widthOverride {
                    width = w
                } else {
                    width = try parseRequiredEnvInt(
                        environment["SUNSHINE_CLIENT_WIDTH"],
                        key: "SUNSHINE_CLIENT_WIDTH",
                        min: 320,
                        max: 15_360
                    )
                }

                let height: Int
                if let h = heightOverride {
                    height = h
                } else {
                    height = try parseRequiredEnvInt(
                        environment["SUNSHINE_CLIENT_HEIGHT"],
                        key: "SUNSHINE_CLIENT_HEIGHT",
                        min: 240,
                        max: 8_640
                    )
                }

                let fps: Int
                if let f = fpsOverride {
                    fps = f
                } else if let rawFPS = environment["SUNSHINE_CLIENT_FPS"], !rawFPS.trimmingCharacters(in: .whitespaces).isEmpty {
                    fps = try parseBoundedInt(rawFPS, name: "SUNSHINE_CLIENT_FPS", min: 1, max: 240, isEnv: true)
                } else {
                    fps = 60
                }

                let hdr = hdrOverride ?? parseBool(environment["SUNSHINE_CLIENT_HDR"])

                let appName: String
                if let app = appNameOverride {
                    appName = app
                } else if let rawApp = environment["SUNSHINE_APP_NAME"], !rawApp.isEmpty {
                    guard rawApp.count <= 256 else {
                        throw CLIParseError.invalidEnvironment("SUNSHINE_APP_NAME exceeds 256 characters.")
                    }
                    appName = rawApp
                } else {
                    appName = "Desktop"
                }

                return ParsedCLIInvocation(
                    command: .sessionStart(
                        SessionStartPayload(
                            clientWidth: width,
                            clientHeight: height,
                            clientFPS: fps,
                            hdr: hdr,
                            appName: appName,
                            scaleMode: scaleOverride
                        )
                    ),
                    strict: strict,
                    socketPath: resolvedSocket
                )

            case "stop":
                return ParsedCLIInvocation(
                    command: .sessionStop(SessionStopPayload(reason: reasonOverride ?? "sunshine_undo")),
                    strict: strict,
                    socketPath: resolvedSocket
                )

            default:
                throw CLIParseError.invalidArguments("Unknown session subcommand '\(positional[1])'.")
            }

        default:
            throw CLIParseError.invalidArguments("Unknown subcommand '\(first)'.")
        }
    }

    private static func nextValue(_ arguments: [String], after index: Int, flag: String) throws -> String {
        guard index + 1 < arguments.count else {
            throw CLIParseError.invalidArguments("Missing value for \(flag).")
        }
        return arguments[index + 1]
    }

    private static func parseRequiredEnvInt(_ raw: String?, key: String, min: Int, max: Int) throws -> Int {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIParseError.missingEnvironment("Missing required environment variable \(key).")
        }
        return try parseBoundedInt(raw, name: key, min: min, max: max, isEnv: true)
    }

    private static func parseBoundedInt(_ raw: String, name: String, min: Int, max: Int, isEnv: Bool) throws -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else {
            let msg = "\(name) value '\(raw)' is not a valid integer."
            throw isEnv ? CLIParseError.invalidEnvironment(msg) : CLIParseError.invalidArguments(msg)
        }
        guard value >= min && value <= max else {
            let msg = "\(name) value (\(value)) must be between \(min) and \(max)."
            throw isEnv ? CLIParseError.invalidEnvironment(msg) : CLIParseError.invalidArguments(msg)
        }
        return value
    }

    private static func parseBool(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "true" || normalized == "1"
    }
}
