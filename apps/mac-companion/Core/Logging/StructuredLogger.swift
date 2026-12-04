import Foundation

public enum LogLevel: String, Codable, Sendable {
    case debug
    case info
    case warn
    case error
}

public enum StructuredLogValue: Encodable, Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v)
        case .bool(let v):
            try container.encode(v)
        case .null:
            try container.encodeNil()
        }
    }
}

private struct StructuredLogEntry: Encodable {
    let timestamp: String
    let level: LogLevel
    let component: String
    let event: String
    let message: String
    let fields: [String: StructuredLogValue]?
}

public final class StructuredLogger: @unchecked Sendable {
    private static let sensitiveKeySubstrings = [
        "token",
        "authorization",
        "pin",
        "license",
        "password",
        "secret",
        "clipboard",
        "payload_utf8"
    ]

    public let logFileURL: URL
    private let component: String
    private let queue: DispatchQueue
    private let encoder: JSONEncoder
    private let dateFormatter: ISO8601DateFormatter

    public static func defaultLogDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let overrideDir = environment["SUNDECK_LOG_DIR"], !overrideDir.isEmpty {
            return URL(fileURLWithPath: (overrideDir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("SunDeck", isDirectory: true)
    }

    public static func defaultLogFileURL(
        fileName: String = "companion.log",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        defaultLogDirectoryURL(environment: environment).appendingPathComponent(fileName, isDirectory: false)
    }

    public init(logFileURL: URL, component: String = "mac-companion") {
        self.logFileURL = logFileURL
        self.component = component
        self.queue = DispatchQueue(label: "com.sundeck.logger.\(component)", qos: .utility)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
    }

    public func log(
        _ level: LogLevel,
        event: String,
        message: String,
        fields: [String: StructuredLogValue]? = nil
    ) {
        let timestamp = dateFormatter.string(from: Date())
        let redactedMessage = Self.redact(message)
        let redactedFields = fields.map { Self.redactFields($0) }

        let entry = StructuredLogEntry(
            timestamp: timestamp,
            level: level,
            component: component,
            event: event,
            message: redactedMessage,
            fields: redactedFields
        )

        queue.async { [logFileURL, encoder] in
            Self.writeEntry(entry, to: logFileURL, encoder: encoder)
        }
    }

    public func debug(_ event: String, _ message: String, fields: [String: StructuredLogValue]? = nil) {
        log(.debug, event: event, message: message, fields: fields)
    }

    public func info(_ event: String, _ message: String, fields: [String: StructuredLogValue]? = nil) {
        log(.info, event: event, message: message, fields: fields)
    }

    public func warn(_ event: String, _ message: String, fields: [String: StructuredLogValue]? = nil) {
        log(.warn, event: event, message: message, fields: fields)
    }

    public func error(_ event: String, _ message: String, fields: [String: StructuredLogValue]? = nil) {
        log(.error, event: event, message: message, fields: fields)
    }

    public func flush() {
        queue.sync {}
    }

    public static func redact(_ text: String) -> String {
        var result = text

        // Scrub "Bearer <token>" and "Basic <base64>" patterns.
        if let bearerRegex = try? NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9\-._~+/=]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = bearerRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "Bearer [REDACTED]")
        }
        if let basicRegex = try? NSRegularExpression(pattern: #"(?i)\bBasic\s+[A-Za-z0-9+/=]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = basicRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "Basic [REDACTED]")
        }

        // Scrub "sunshine --creds <user> <pass>" patterns.
        if let credsRegex = try? NSRegularExpression(pattern: #"(--creds\s+\S+\s+)\S+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = credsRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
        }

        // Scrub "SUNDECK1.<payload>.<sig>" offline license keys.
        if let licenseRegex = try? NSRegularExpression(pattern: #"SUNDECK1\.[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = licenseRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "SUNDECK1.[REDACTED]")
        }

        // Scrub "pin=<digits>" query/text fragments.
        if let pinRegex = try? NSRegularExpression(pattern: #"(?i)(pin\s*[=:]\s*"?)([0-9]{4,8})"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = pinRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
        }

        // Scrub JSON "token":"..." and "password":"..." values.
        if let tokenJsonRegex = try? NSRegularExpression(pattern: #"(?i)("(?:token|password)"\s*:\s*")((?:[^"\\]|\\.)*)(")"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = tokenJsonRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]$3")
        }

        // Scrub JSON "payload_utf8":"..." clipboard contents.
        if let payloadRegex = try? NSRegularExpression(pattern: #"(?i)("payload_utf8"\s*:\s*")((?:[^"\\]|\\.)*)(")"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = payloadRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]$3")
        }

        return result
    }

    public static func redactFields(_ fields: [String: StructuredLogValue]) -> [String: StructuredLogValue] {
        var output: [String: StructuredLogValue] = [:]
        output.reserveCapacity(fields.count)
        for (key, value) in fields {
            let lower = key.lowercased()
            if sensitiveKeySubstrings.contains(where: { lower.contains($0) }) {
                output[key] = .string("[REDACTED]")
            } else if case .string(let stringVal) = value {
                output[key] = .string(redact(stringVal))
            } else {
                output[key] = value
            }
        }
        return output
    }

    private static func writeEntry(_ entry: StructuredLogEntry, to url: URL, encoder: JSONEncoder) {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var data = try encoder.encode(entry)
            data.append(0x0A)  // '\n'

            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            }

            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Logging must never crash the host process.
        }
    }
}
