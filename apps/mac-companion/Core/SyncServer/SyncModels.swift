import Foundation

public enum SyncProtocolConstants {
    public static let defaultPort: UInt16 = 48_100
    public static let fallbackPort: UInt16 = 48_101
    public static let protocolVersion = "v1"
    public static let pinTTLSeconds: TimeInterval = 300
    public static let maxPinAttempts = 5
    public static let rateLimitLockoutSeconds: TimeInterval = 60
    public static let maxTextClipboardBytes = 1_048_576
    public static let maxImageBlobBytes = 10_485_760
    public static let blobTTLSeconds: TimeInterval = 300
    public static let maxBlobStoreTotalBytes = 67_108_864
    public static let maxUploadFileBytes: UInt64 = 4_294_967_296
    public static let maxDownloadFileBytes: UInt64 = 4_294_967_296
    public static let wsPingIntervalSeconds: TimeInterval = 25
    public static let wsPongTimeoutSeconds: TimeInterval = 60
    public static let maxWebSocketFrameBytes = 2_097_152
    public static let maxHTTPHeaderBytes = 32_768
}

public enum SyncValidation {
    public static func isValidLowercaseSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            let isDigit = (v >= 48 && v <= 57)
            let isLowerHex = (v >= 97 && v <= 102)
            if !isDigit && !isLowerHex {
                return false
            }
        }
        return true
    }

    public static func isValidSixDigitPin(_ value: String) -> Bool {
        guard value.count == 6 else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    public static func isValidUUID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }
}

public enum ClientOS: String, Codable, Sendable, CaseIterable {
    case windows
    case macos
    case ios
    case harmonyos
    case web
}

public struct PairRequest: Codable, Equatable, Sendable {
    public let pin: String
    public let clientId: String
    public let clientName: String
    public let clientOS: ClientOS
    public let clientVersion: String

    enum CodingKeys: String, CodingKey {
        case pin
        case clientId = "client_id"
        case clientName = "client_name"
        case clientOS = "client_os"
        case clientVersion = "client_version"
    }

    public init(
        pin: String,
        clientId: String,
        clientName: String,
        clientOS: ClientOS,
        clientVersion: String
    ) {
        self.pin = pin
        self.clientId = clientId
        self.clientName = clientName
        self.clientOS = clientOS
        self.clientVersion = clientVersion
    }

    public static func decodeStrict(from data: Data) throws -> PairRequest {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Malformed JSON payload: \(error.localizedDescription)"
            )
        }
        guard let dict = obj as? [String: Any] else {
            throw SyncProtocolError(code: .protoBadRequest, message: "PairRequest must be a JSON object.")
        }
        let allowed: Set<String> = ["pin", "client_id", "client_name", "client_os", "client_version"]
        let extras = Set(dict.keys).subtracting(allowed)
        if !extras.isEmpty {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Unexpected field(s): \(extras.sorted().joined(separator: ", "))."
            )
        }
        guard let pin = dict["pin"] as? String, SyncValidation.isValidSixDigitPin(pin) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'pin' must be a 6-digit string.")
        }
        guard let clientId = dict["client_id"] as? String, SyncValidation.isValidUUID(clientId) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_id' must be a valid UUID.")
        }
        guard let clientName = dict["client_name"] as? String,
              (1...128).contains(clientName.count) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_name' must be 1..128 characters.")
        }
        guard let osRaw = dict["client_os"] as? String,
              let clientOS = ClientOS(rawValue: osRaw) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_os' is invalid.")
        }
        guard let clientVersion = dict["client_version"] as? String,
              (1...64).contains(clientVersion.count) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field 'client_version' must be 1..64 characters.")
        }
        return PairRequest(
            pin: pin,
            clientId: clientId,
            clientName: clientName,
            clientOS: clientOS,
            clientVersion: clientVersion
        )
    }
}

public struct SyncCapabilities: Codable, Equatable, Sendable {
    public let clipboardText: Bool
    public let clipboardImage: Bool
    public let fileUpload: Bool
    public let fileDownload: Bool
    public let remoteControl: Bool
    public let dynamicHiDPI: Bool
    public let uuOfficeKeymap: Bool
    public let maxClipboardImageBytes: Int
    public let maxUploadFileBytes: UInt64
    public let maxDownloadFileBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case clipboardText = "clipboard_text"
        case clipboardImage = "clipboard_image"
        case fileUpload = "file_upload"
        case fileDownload = "file_download"
        case remoteControl = "remote_control"
        case dynamicHiDPI = "dynamic_hidpi"
        case uuOfficeKeymap = "uu_office_keymap"
        case maxClipboardImageBytes = "max_clipboard_image_bytes"
        case maxUploadFileBytes = "max_upload_file_bytes"
        case maxDownloadFileBytes = "max_download_file_bytes"
    }

    public init(
        clipboardText: Bool = true,
        clipboardImage: Bool = true,
        fileUpload: Bool = true,
        fileDownload: Bool = true,
        remoteControl: Bool = true,
        dynamicHiDPI: Bool = true,
        uuOfficeKeymap: Bool = true,
        maxClipboardImageBytes: Int = SyncProtocolConstants.maxImageBlobBytes,
        maxUploadFileBytes: UInt64 = SyncProtocolConstants.maxUploadFileBytes,
        maxDownloadFileBytes: UInt64 = SyncProtocolConstants.maxDownloadFileBytes
    ) {
        self.clipboardText = clipboardText
        self.clipboardImage = clipboardImage
        self.fileUpload = fileUpload
        self.fileDownload = fileDownload
        self.remoteControl = remoteControl
        self.dynamicHiDPI = dynamicHiDPI
        self.uuOfficeKeymap = uuOfficeKeymap
        self.maxClipboardImageBytes = maxClipboardImageBytes
        self.maxUploadFileBytes = maxUploadFileBytes
        self.maxDownloadFileBytes = maxDownloadFileBytes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.clipboardText = try container.decode(Bool.self, forKey: .clipboardText)
        self.clipboardImage = try container.decode(Bool.self, forKey: .clipboardImage)
        self.fileUpload = try container.decode(Bool.self, forKey: .fileUpload)
        self.fileDownload = try container.decodeIfPresent(Bool.self, forKey: .fileDownload) ?? true
        self.remoteControl = try container.decodeIfPresent(Bool.self, forKey: .remoteControl) ?? true
        self.dynamicHiDPI = try container.decodeIfPresent(Bool.self, forKey: .dynamicHiDPI) ?? true
        self.uuOfficeKeymap = try container.decodeIfPresent(Bool.self, forKey: .uuOfficeKeymap) ?? true
        self.maxClipboardImageBytes = try container.decode(Int.self, forKey: .maxClipboardImageBytes)
        self.maxUploadFileBytes = try container.decode(UInt64.self, forKey: .maxUploadFileBytes)
        self.maxDownloadFileBytes = try container.decodeIfPresent(UInt64.self, forKey: .maxDownloadFileBytes)
            ?? SyncProtocolConstants.maxDownloadFileBytes
    }
}

public struct NetworkProfile: Codable, Equatable, Sendable {
    public let remoteAccessEnabled: Bool
    public let tailscaleHost: String?
    public let lanHosts: [String]
    public let publicIPv6Hosts: [String]

    enum CodingKeys: String, CodingKey {
        case remoteAccessEnabled = "remote_access_enabled"
        case tailscaleHost = "tailscale_host"
        case lanHosts = "lan_hosts"
        case publicIPv6Hosts = "public_ipv6_hosts"
    }

    public init(
        remoteAccessEnabled: Bool,
        tailscaleHost: String? = nil,
        lanHosts: [String] = [],
        publicIPv6Hosts: [String] = []
    ) {
        self.remoteAccessEnabled = remoteAccessEnabled
        self.tailscaleHost = tailscaleHost
        self.lanHosts = lanHosts
        self.publicIPv6Hosts = publicIPv6Hosts
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(remoteAccessEnabled, forKey: .remoteAccessEnabled)
        if let tailscaleHost, !tailscaleHost.isEmpty {
            try container.encode(tailscaleHost, forKey: .tailscaleHost)
        } else {
            try container.encodeNil(forKey: .tailscaleHost)
        }
        try container.encode(lanHosts, forKey: .lanHosts)
        try container.encode(publicIPv6Hosts, forKey: .publicIPv6Hosts)
    }
}

public struct PairResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let token: String
    public let serverId: String
    public let serverName: String
    public let certSHA256: String
    public let protocolVersion: String
    public let trialDaysRemaining: Int
    public let trialExpiresAt: Int64?
    public let licenseTier: String
    public let capabilities: SyncCapabilities
    public let networkProfile: NetworkProfile?

    enum CodingKeys: String, CodingKey {
        case ok
        case token
        case serverId = "server_id"
        case serverName = "server_name"
        case certSHA256 = "cert_sha256"
        case protocolVersion = "protocol_version"
        case trialDaysRemaining = "trial_days_remaining"
        case trialExpiresAt = "trial_expires_at"
        case licenseTier = "license_tier"
        case capabilities
        case networkProfile = "network_profile"
    }

    public init(
        token: String,
        serverId: String,
        serverName: String,
        certSHA256: String,
        protocolVersion: String = SyncProtocolConstants.protocolVersion,
        license: SyncLicenseInfo,
        networkProfile: NetworkProfile? = nil
    ) {
        self.ok = true
        self.token = token
        self.serverId = serverId
        self.serverName = serverName
        self.certSHA256 = certSHA256
        self.protocolVersion = protocolVersion
        self.trialDaysRemaining = license.trialDaysRemaining
        self.trialExpiresAt = license.trialExpiresAt
        self.licenseTier = license.tier
        self.capabilities = license.capabilities
        self.networkProfile = networkProfile
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(token, forKey: .token)
        try container.encode(serverId, forKey: .serverId)
        try container.encode(serverName, forKey: .serverName)
        try container.encode(certSHA256, forKey: .certSHA256)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(trialDaysRemaining, forKey: .trialDaysRemaining)
        try container.encode(trialExpiresAt, forKey: .trialExpiresAt)
        try container.encode(licenseTier, forKey: .licenseTier)
        try container.encode(capabilities, forKey: .capabilities)
        try container.encodeIfPresent(networkProfile, forKey: .networkProfile)
    }
}

public struct ServerStatusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let serverId: String
    public let serverName: String
    public let serverVersion: String
    public let protocolVersion: String
    public let trialDaysRemaining: Int
    public let trialExpiresAt: Int64?
    public let licenseTier: String
    public let virtualDisplayActive: Bool
    public let activeDisplayId: Int?
    public let capabilities: SyncCapabilities
    public let networkProfile: NetworkProfile?

    enum CodingKeys: String, CodingKey {
        case ok
        case serverId = "server_id"
        case serverName = "server_name"
        case serverVersion = "server_version"
        case protocolVersion = "protocol_version"
        case trialDaysRemaining = "trial_days_remaining"
        case trialExpiresAt = "trial_expires_at"
        case licenseTier = "license_tier"
        case virtualDisplayActive = "virtual_display_active"
        case activeDisplayId = "active_display_id"
        case capabilities
        case networkProfile = "network_profile"
    }

    public init(
        serverId: String,
        serverName: String,
        serverVersion: String = SunDeckVersion.current,
        protocolVersion: String = SyncProtocolConstants.protocolVersion,
        virtualDisplayActive: Bool,
        activeDisplayId: Int?,
        license: SyncLicenseInfo,
        networkProfile: NetworkProfile? = nil
    ) {
        self.ok = true
        self.serverId = serverId
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.trialDaysRemaining = license.trialDaysRemaining
        self.trialExpiresAt = license.trialExpiresAt
        self.licenseTier = license.tier
        self.virtualDisplayActive = virtualDisplayActive
        self.activeDisplayId = activeDisplayId
        self.capabilities = license.capabilities
        self.networkProfile = networkProfile
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(serverId, forKey: .serverId)
        try container.encode(serverName, forKey: .serverName)
        try container.encode(serverVersion, forKey: .serverVersion)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(trialDaysRemaining, forKey: .trialDaysRemaining)
        try container.encode(trialExpiresAt, forKey: .trialExpiresAt)
        try container.encode(licenseTier, forKey: .licenseTier)
        try container.encode(virtualDisplayActive, forKey: .virtualDisplayActive)
        if let activeDisplayId {
            try container.encode(activeDisplayId, forKey: .activeDisplayId)
        } else {
            try container.encodeNil(forKey: .activeDisplayId)
        }
        try container.encode(capabilities, forKey: .capabilities)
        try container.encodeIfPresent(networkProfile, forKey: .networkProfile)
    }
}

public struct SimpleOKResponse: Codable, Equatable, Sendable {
    public let ok: Bool

    public init() {
        self.ok = true
    }
}

public struct SunshinePairRequest: Codable, Equatable, Sendable {
    public let pin: String
    public let clientName: String

    enum CodingKeys: String, CodingKey {
        case pin
        case clientName = "client_name"
    }

    public init(pin: String, clientName: String) {
        self.pin = pin
        self.clientName = clientName
    }
}

public struct SunshinePairResponse: Codable, Equatable, Sendable {
    public let ok: Bool

    public init(ok: Bool = true) {
        self.ok = ok
    }
}

public struct ClipboardTextSync: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let mime: String
    public let sha256: String
    public let payloadUTF8: String
    public let timestamp: Int64
    public let originDeviceId: String?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case mime
        case sha256
        case payloadUTF8 = "payload_utf8"
        case timestamp
        case originDeviceId = "origin_device_id"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        sha256: String,
        payloadUTF8: String,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        originDeviceId: String? = nil
    ) {
        self.type = "clipboard_sync"
        self.id = id
        self.mime = "text/plain"
        self.sha256 = sha256
        self.payloadUTF8 = payloadUTF8
        self.timestamp = timestamp
        self.originDeviceId = originDeviceId
    }
}

public struct ClipboardImageRefSync: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let mime: String
    public let sha256: String
    public let fileURL: String
    public let sizeBytes: Int
    public let timestamp: Int64
    public let originDeviceId: String?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case mime
        case sha256
        case fileURL = "file_url"
        case sizeBytes = "size_bytes"
        case timestamp
        case originDeviceId = "origin_device_id"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        mime: String,
        sha256: String,
        fileURL: String,
        sizeBytes: Int,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        originDeviceId: String? = nil
    ) {
        self.type = "clipboard_sync"
        self.id = id
        self.mime = mime
        self.sha256 = sha256
        self.fileURL = fileURL
        self.sizeBytes = sizeBytes
        self.timestamp = timestamp
        self.originDeviceId = originDeviceId
    }
}

public enum ClipboardAckStatus: String, Codable, Sendable {
    case applied
    case ignoredDuplicate = "ignored_duplicate"
    case rejected
}

public struct ClipboardAck: Codable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let status: ClipboardAckStatus
    public let error: IPCErrorDetail?

    public init(id: String, status: ClipboardAckStatus, error: IPCErrorDetail? = nil) {
        self.type = "clipboard_ack"
        self.id = id
        self.status = status
        self.error = error
    }
}

public struct WsPingFrame: Codable, Equatable, Sendable {
    public let type: String
    public let timestamp: Int64

    public init(timestamp: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.type = "ping"
        self.timestamp = timestamp
    }
}

public struct WsPongFrame: Codable, Equatable, Sendable {
    public let type: String
    public let timestamp: Int64

    public init(timestamp: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.type = "pong"
        self.timestamp = timestamp
    }
}

public struct WsErrorFrame: Codable, Equatable, Sendable {
    public let type: String
    public let error: IPCErrorDetail

    public init(error: IPCErrorDetail) {
        self.type = "error"
        self.error = error
    }
}

// MARK: - V1.0 Remote Control & Bidirectional File Delivery Models

public enum RemoteControlField: String, Codable, CaseIterable, Sendable {
    case keymapMode = "keymap_mode"
    case keymapPaused = "keymap_paused"
    case cursorGuardEnabled = "cursor_guard_enabled"
    case terminalBypassEnabled = "terminal_bypass_enabled"
    case preventSleepEnabled = "prevent_sleep_enabled"
    case displayScaleMode = "display_scale_mode"
    case clipboardSyncEnabled = "clipboard_sync_enabled"
}

public struct RemoteControlChanges: Codable, Equatable, Sendable {
    public var keymapMode: MacKeymapMode?
    public var keymapPaused: Bool?
    public var cursorGuardEnabled: Bool?
    public var terminalBypassEnabled: Bool?
    public var preventSleepEnabled: Bool?
    public var displayScaleMode: ScaleMode?
    public var clipboardSyncEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case keymapMode = "keymap_mode"
        case keymapPaused = "keymap_paused"
        case cursorGuardEnabled = "cursor_guard_enabled"
        case terminalBypassEnabled = "terminal_bypass_enabled"
        case preventSleepEnabled = "prevent_sleep_enabled"
        case displayScaleMode = "display_scale_mode"
        case clipboardSyncEnabled = "clipboard_sync_enabled"
    }

    public init(
        keymapMode: MacKeymapMode? = nil,
        keymapPaused: Bool? = nil,
        cursorGuardEnabled: Bool? = nil,
        terminalBypassEnabled: Bool? = nil,
        preventSleepEnabled: Bool? = nil,
        displayScaleMode: ScaleMode? = nil,
        clipboardSyncEnabled: Bool? = nil
    ) {
        self.keymapMode = keymapMode
        self.keymapPaused = keymapPaused
        self.cursorGuardEnabled = cursorGuardEnabled
        self.terminalBypassEnabled = terminalBypassEnabled
        self.preventSleepEnabled = preventSleepEnabled
        self.displayScaleMode = displayScaleMode
        self.clipboardSyncEnabled = clipboardSyncEnabled
    }

    public var isEmpty: Bool {
        keymapMode == nil &&
        keymapPaused == nil &&
        cursorGuardEnabled == nil &&
        terminalBypassEnabled == nil &&
        preventSleepEnabled == nil &&
        displayScaleMode == nil &&
        clipboardSyncEnabled == nil
    }
}

public enum RemoteControlAction: String, Codable, Sendable {
    case getState = "get_state"
    case update
}

public struct RemoteControlRequest: Codable, Equatable, Sendable {
    public let type: String
    public let requestId: String
    public let action: RemoteControlAction
    public let sessionId: String?
    public let changes: RemoteControlChanges?
    public let timestamp: Int64

    enum CodingKeys: String, CodingKey {
        case type
        case requestId = "request_id"
        case action
        case sessionId = "session_id"
        case changes
        case timestamp
    }

    public init(
        requestId: String = UUID().uuidString.lowercased(),
        action: RemoteControlAction,
        changes: RemoteControlChanges? = nil,
        sessionId: String? = nil,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.type = "remote_control_request"
        self.requestId = requestId
        self.action = action
        self.sessionId = sessionId
        self.changes = changes
        self.timestamp = timestamp
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(requestId, forKey: .requestId)
        try container.encode(action, forKey: .action)
        if action == .update {
            try container.encodeIfPresent(changes, forKey: .changes)
            try container.encodeIfPresent(sessionId, forKey: .sessionId)
        }
        try container.encode(timestamp, forKey: .timestamp)
    }
}

public struct VirtualDisplaySummary: Codable, Equatable, Sendable {
    public let active: Bool
    public let isStandby: Bool
    public let displayId: Int?
    public let logicalWidth: Int?
    public let logicalHeight: Int?
    public let physicalWidth: Int?
    public let physicalHeight: Int?
    public let hidpi: Bool
    public let refreshRate: Int?
    public let availableScaleModes: [ScaleMode]
    public let appName: String?

    enum CodingKeys: String, CodingKey {
        case active
        case isStandby = "is_standby"
        case displayId = "display_id"
        case logicalWidth = "logical_width"
        case logicalHeight = "logical_height"
        case physicalWidth = "physical_width"
        case physicalHeight = "physical_height"
        case hidpi
        case refreshRate = "refresh_rate"
        case availableScaleModes = "available_scale_modes"
        case appName = "app_name"
    }

    public init(
        active: Bool = false,
        isStandby: Bool = false,
        displayId: Int? = nil,
        logicalWidth: Int? = nil,
        logicalHeight: Int? = nil,
        physicalWidth: Int? = nil,
        physicalHeight: Int? = nil,
        hidpi: Bool = false,
        refreshRate: Int? = nil,
        availableScaleModes: [ScaleMode] = [],
        appName: String? = nil
    ) {
        self.active = active
        self.isStandby = isStandby
        self.displayId = displayId
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.hidpi = hidpi
        self.refreshRate = refreshRate
        self.availableScaleModes = availableScaleModes
        self.appName = appName
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(active, forKey: .active)
        try container.encode(isStandby, forKey: .isStandby)
        if let displayId { try container.encode(displayId, forKey: .displayId) } else { try container.encodeNil(forKey: .displayId) }
        if let logicalWidth { try container.encode(logicalWidth, forKey: .logicalWidth) } else { try container.encodeNil(forKey: .logicalWidth) }
        if let logicalHeight { try container.encode(logicalHeight, forKey: .logicalHeight) } else { try container.encodeNil(forKey: .logicalHeight) }
        if let physicalWidth { try container.encode(physicalWidth, forKey: .physicalWidth) } else { try container.encodeNil(forKey: .physicalWidth) }
        if let physicalHeight { try container.encode(physicalHeight, forKey: .physicalHeight) } else { try container.encodeNil(forKey: .physicalHeight) }
        try container.encode(hidpi, forKey: .hidpi)
        if let refreshRate { try container.encode(refreshRate, forKey: .refreshRate) } else { try container.encodeNil(forKey: .refreshRate) }
        try container.encode(availableScaleModes, forKey: .availableScaleModes)
        if let appName, !appName.isEmpty {
            try container.encode(appName, forKey: .appName)
        } else {
            try container.encodeNil(forKey: .appName)
        }
    }
}

public struct RemoteHostState: Codable, Equatable, Sendable {
    public internal(set) var serverId: String = ""
    public internal(set) var remoteDataPaused: Bool?
    public let keymapMode: MacKeymapMode
    public let keymapPaused: Bool
    public let cursorGuardEnabled: Bool
    public let terminalBypassEnabled: Bool
    public let inputEngineReady: Bool
    public let accessibilityGranted: Bool
    public let preventSleepEnabled: Bool
    public let sessionPowerAssertionActive: Bool
    public let clipboardSyncEnabled: Bool
    public let displayScaleMode: ScaleMode
    public let virtualDisplay: VirtualDisplaySummary
    public let trialDaysRemaining: Int
    public let trialExpiresAt: Int64?
    public let licenseTier: String
    public let strictGateEnforced: Bool
    public let capabilities: SyncCapabilities

    enum CodingKeys: String, CodingKey {
        case serverId = "server_id"
        case remoteDataPaused = "remote_data_paused"
        case keymapMode = "keymap_mode"
        case keymapPaused = "keymap_paused"
        case cursorGuardEnabled = "cursor_guard_enabled"
        case terminalBypassEnabled = "terminal_bypass_enabled"
        case inputEngineReady = "input_engine_ready"
        case accessibilityGranted = "accessibility_granted"
        case preventSleepEnabled = "prevent_sleep_enabled"
        case sessionPowerAssertionActive = "session_power_assertion_active"
        case clipboardSyncEnabled = "clipboard_sync_enabled"
        case displayScaleMode = "display_scale_mode"
        case virtualDisplay = "virtual_display"
        case trialDaysRemaining = "trial_days_remaining"
        case trialExpiresAt = "trial_expires_at"
        case licenseTier = "license_tier"
        case strictGateEnforced = "strict_gate_enforced"
        case capabilities
    }

    public init(
        keymapMode: MacKeymapMode = .uuOffice,
        keymapPaused: Bool = false,
        cursorGuardEnabled: Bool = true,
        terminalBypassEnabled: Bool = true,
        inputEngineReady: Bool = true,
        accessibilityGranted: Bool = true,
        preventSleepEnabled: Bool = false,
        sessionPowerAssertionActive: Bool = false,
        clipboardSyncEnabled: Bool = true,
        displayScaleMode: ScaleMode = .auto,
        virtualDisplay: VirtualDisplaySummary = VirtualDisplaySummary(),
        license: SyncLicenseInfo
    ) {
        self.keymapMode = keymapMode
        self.keymapPaused = keymapPaused
        self.cursorGuardEnabled = cursorGuardEnabled
        self.terminalBypassEnabled = terminalBypassEnabled
        self.inputEngineReady = inputEngineReady
        self.accessibilityGranted = accessibilityGranted
        self.preventSleepEnabled = preventSleepEnabled
        self.sessionPowerAssertionActive = sessionPowerAssertionActive
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.displayScaleMode = displayScaleMode
        self.virtualDisplay = virtualDisplay
        self.trialDaysRemaining = license.trialDaysRemaining
        self.trialExpiresAt = license.trialExpiresAt
        self.licenseTier = license.tier
        self.strictGateEnforced = true
        self.capabilities = license.capabilities
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(serverId, forKey: .serverId)
        try container.encodeIfPresent(remoteDataPaused, forKey: .remoteDataPaused)
        try container.encode(keymapMode, forKey: .keymapMode)
        try container.encode(keymapPaused, forKey: .keymapPaused)
        try container.encode(cursorGuardEnabled, forKey: .cursorGuardEnabled)
        try container.encode(terminalBypassEnabled, forKey: .terminalBypassEnabled)
        try container.encode(inputEngineReady, forKey: .inputEngineReady)
        try container.encode(accessibilityGranted, forKey: .accessibilityGranted)
        try container.encode(preventSleepEnabled, forKey: .preventSleepEnabled)
        try container.encode(sessionPowerAssertionActive, forKey: .sessionPowerAssertionActive)
        try container.encode(clipboardSyncEnabled, forKey: .clipboardSyncEnabled)
        try container.encode(displayScaleMode, forKey: .displayScaleMode)
        try container.encode(virtualDisplay, forKey: .virtualDisplay)
        try container.encode(trialDaysRemaining, forKey: .trialDaysRemaining)
        try container.encode(trialExpiresAt, forKey: .trialExpiresAt)
        try container.encode(licenseTier, forKey: .licenseTier)
        try container.encode(strictGateEnforced, forKey: .strictGateEnforced)
        try container.encode(capabilities, forKey: .capabilities)
    }
}

public enum RemoteStateSyncStatus: String, Codable, Sendable {
    case sync
    case applied
    case rejected
}

public enum RemoteStateSyncReason: String, Codable, Sendable {
    case initialSync = "initial_sync"
    case query
    case controlRequest = "control_request"
    case hostChanged = "host_changed"
    case sessionChanged = "session_changed"
    case licenseChanged = "license_changed"
}

public struct RemoteStateSync: Codable, Equatable, Sendable {
    public let type: String
    public let requestId: String?
    public let status: RemoteStateSyncStatus
    public let reason: RemoteStateSyncReason
    public let timestamp: Int64
    public let state: RemoteHostState
    public let rejectedFields: [RemoteControlField]?
    public let error: IPCErrorDetail?

    enum CodingKeys: String, CodingKey {
        case type
        case requestId = "request_id"
        case status
        case reason
        case timestamp
        case state
        case rejectedFields = "rejected_fields"
        case error
    }

    public init(
        requestId: String? = nil,
        status: RemoteStateSyncStatus,
        reason: RemoteStateSyncReason,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        state: RemoteHostState,
        rejectedFields: [RemoteControlField]? = nil,
        error: IPCErrorDetail? = nil
    ) {
        self.type = "remote_state_sync"
        self.requestId = requestId
        self.status = status
        self.reason = reason
        self.timestamp = timestamp
        self.state = state
        self.rejectedFields = rejectedFields
        self.error = error
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        if let requestId {
            try container.encode(requestId, forKey: .requestId)
        } else {
            try container.encodeNil(forKey: .requestId)
        }
        try container.encode(status, forKey: .status)
        try container.encode(reason, forKey: .reason)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(rejectedFields, forKey: .rejectedFields)
        if let error {
            try container.encode(error, forKey: .error)
        } else {
            try container.encodeNil(forKey: .error)
        }
    }
}

public struct SessionIntent: Encodable, Equatable, Sendable {
    public let serverId: String
    public let clientId: String
    public let sessionId: String

    private enum CodingKeys: String, CodingKey {
        case type
        case serverId = "server_id"
        case clientId = "client_id"
        case sessionId = "session_id"
    }

    private let type = "session_intent"
}

struct SessionState: Encodable {
    enum Status: String, Encodable {
        case pending, confirmed, unknown
    }

    let identity: SessionIntent
    var status: Status

    private enum CodingKeys: String, CodingKey {
        case type, status, reason
        case serverId = "server_id"
        case clientId = "client_id"
        case sessionId = "session_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("session_state", forKey: .type)
        try container.encode(identity.serverId, forKey: .serverId)
        try container.encode(identity.clientId, forKey: .clientId)
        try container.encode(identity.sessionId, forKey: .sessionId)
        try container.encode(status, forKey: .status)
        if status == .unknown {
            try container.encode("unknown", forKey: .reason)
        } else {
            try container.encodeNil(forKey: .reason)
        }
    }
}

public enum ClipboardWSMessage: Equatable, Sendable {
    case textSync(ClipboardTextSync)
    case imageSync(ClipboardImageRefSync)
    case ack(ClipboardAck)
    case ping(WsPingFrame)
    case pong(WsPongFrame)
    case error(WsErrorFrame)
    case sessionIntent(SessionIntent)
    case remoteControlRequest(RemoteControlRequest)
    case remoteStateSync(RemoteStateSync)

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch self {
        case .textSync(let msg): return try encoder.encode(msg)
        case .imageSync(let msg): return try encoder.encode(msg)
        case .ack(let msg): return try encoder.encode(msg)
        case .ping(let msg): return try encoder.encode(msg)
        case .pong(let msg): return try encoder.encode(msg)
        case .error(let msg): return try encoder.encode(msg)
        case .sessionIntent(let msg): return try encoder.encode(msg)
        case .remoteControlRequest(let msg): return try encoder.encode(msg)
        case .remoteStateSync(let msg): return try encoder.encode(msg)
        }
    }

    public static func decodeStrict(from data: Data) throws -> ClipboardWSMessage {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Malformed WebSocket JSON frame: \(error.localizedDescription)"
            )
        }
        guard let dict = obj as? [String: Any], let type = dict["type"] as? String else {
            throw SyncProtocolError(code: .protoBadRequest, message: "WebSocket frame must contain string 'type'.")
        }

        switch type {
        case "clipboard_sync":
            guard let mime = dict["mime"] as? String else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Missing 'mime' field.")
            }
            if mime == "text/plain" {
                try rejectUnknownKeys(dict, allowed: ["type", "id", "mime", "sha256", "payload_utf8", "timestamp", "origin_device_id"])
                let id = try requireUUID(dict, key: "id")
                let sha = try requireSHA256(dict, key: "sha256")
                guard let payload = dict["payload_utf8"] as? String else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Missing 'payload_utf8'.")
                }
                if payload.utf8.count > SyncProtocolConstants.maxTextClipboardBytes {
                    throw SyncProtocolError(
                        code: .clipboardPayloadTooLarge,
                        message: "Text clipboard payload exceeds 1 MiB limit."
                    )
                }
                let ts = try requireNonNegativeInt64(dict, key: "timestamp")
                let origin = try optionalUUID(dict, key: "origin_device_id")
                return .textSync(ClipboardTextSync(
                    id: id,
                    sha256: sha,
                    payloadUTF8: payload,
                    timestamp: ts,
                    originDeviceId: origin
                ))
            } else if mime == "image/png" || mime == "image/jpeg" {
                try rejectUnknownKeys(dict, allowed: ["type", "id", "mime", "sha256", "file_url", "size_bytes", "timestamp", "origin_device_id"])
                let id = try requireUUID(dict, key: "id")
                let sha = try requireSHA256(dict, key: "sha256")
                guard let fileURL = dict["file_url"] as? String,
                      fileURL.hasPrefix("/api/v1/blobs/"),
                      SyncValidation.isValidLowercaseSHA256(String(fileURL.dropFirst("/api/v1/blobs/".count))) else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Invalid 'file_url' format.")
                }
                let sizeBytes = try requireInt(dict, key: "size_bytes", min: 1, max: SyncProtocolConstants.maxImageBlobBytes)
                let ts = try requireNonNegativeInt64(dict, key: "timestamp")
                let origin = try optionalUUID(dict, key: "origin_device_id")
                return .imageSync(ClipboardImageRefSync(
                    id: id,
                    mime: mime,
                    sha256: sha,
                    fileURL: fileURL,
                    sizeBytes: sizeBytes,
                    timestamp: ts,
                    originDeviceId: origin
                ))
            } else {
                throw SyncProtocolError(code: .clipboardUnsupportedMime, message: "Unsupported clipboard mime '\(mime)'.")
            }

        case "clipboard_ack":
            try rejectUnknownKeys(dict, allowed: ["type", "id", "status", "error"])
            let id = try requireUUID(dict, key: "id")
            guard let statusRaw = dict["status"] as? String,
                  let status = ClipboardAckStatus(rawValue: statusRaw) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid 'status' in clipboard_ack.")
            }
            var detail: IPCErrorDetail?
            if let rawError = dict["error"] {
                let errData = try JSONSerialization.data(withJSONObject: rawError, options: [])
                detail = try JSONDecoder().decode(IPCErrorDetail.self, from: errData)
            }
            return .ack(ClipboardAck(id: id, status: status, error: detail))

        case "ping":
            try rejectUnknownKeys(dict, allowed: ["type", "timestamp"])
            return .ping(WsPingFrame(timestamp: try requireNonNegativeInt64(dict, key: "timestamp")))

        case "pong":
            try rejectUnknownKeys(dict, allowed: ["type", "timestamp"])
            return .pong(WsPongFrame(timestamp: try requireNonNegativeInt64(dict, key: "timestamp")))

        case "error":
            let decoded = try JSONDecoder().decode(WsErrorFrame.self, from: data)
            return .error(decoded)

        case "session_intent":
            try rejectUnknownKeys(dict, allowed: ["type", "server_id", "client_id", "session_id"])
            return .sessionIntent(SessionIntent(
                serverId: try requireUUID(dict, key: "server_id"),
                clientId: try requireUUID(dict, key: "client_id"),
                sessionId: try requireUUID(dict, key: "session_id")
            ))

        case "remote_control_request":
            guard let actionRaw = dict["action"] as? String,
                  let action = RemoteControlAction(rawValue: actionRaw) else {
                throw SyncProtocolError(code: .protoBadRequest, message: "Invalid 'action' in remote_control_request.")
            }
            let requestId = try requireUUID(dict, key: "request_id")
            let ts = try requireNonNegativeInt64(dict, key: "timestamp")
            switch action {
            case .getState:
                try rejectUnknownKeys(dict, allowed: ["type", "request_id", "action", "timestamp"])
                return .remoteControlRequest(RemoteControlRequest(
                    requestId: requestId,
                    action: .getState,
                    changes: nil,
                    timestamp: ts
                ))
            case .update:
                try rejectUnknownKeys(dict, allowed: ["type", "request_id", "action", "changes", "session_id", "timestamp"])
                guard let rawChanges = dict["changes"] as? [String: Any], !rawChanges.isEmpty else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "'changes' must be a non-empty JSON object.")
                }
                let sessionId = try requireUUID(dict, key: "session_id")
                let allowedChangeKeys: Set<String> = ["keymap_mode", "keymap_paused", "display_scale_mode"]
                let extraChangeKeys = Set(rawChanges.keys).subtracting(allowedChangeKeys)
                if !extraChangeKeys.isEmpty {
                    throw SyncProtocolError(
                        code: .controlUnsupportedField,
                        message: "Unsupported remote control field(s): \(extraChangeKeys.sorted().joined(separator: ", "))."
                    )
                }
                for (k, v) in rawChanges where v is NSNull {
                    throw SyncProtocolError(
                        code: .controlUnsupportedField,
                        message: "Remote control field '\(k)' cannot be null."
                    )
                }
                let changesData = try JSONSerialization.data(withJSONObject: rawChanges, options: [])
                let changes: RemoteControlChanges
                do {
                    changes = try JSONDecoder().decode(RemoteControlChanges.self, from: changesData)
                } catch {
                    throw SyncProtocolError(
                        code: .controlUnsupportedField,
                        message: "Invalid remote control field value: \(error.localizedDescription)"
                    )
                }
                guard !changes.isEmpty else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "'changes' must contain at least one field.")
                }
                return .remoteControlRequest(RemoteControlRequest(
                    requestId: requestId,
                    action: .update,
                    changes: changes,
                    sessionId: sessionId,
                    timestamp: ts
                ))
            }

        case "remote_state_sync":
            try rejectUnknownKeys(dict, allowed: ["type", "request_id", "status", "reason", "timestamp", "state", "rejected_fields", "error"])
            let decoded = try JSONDecoder().decode(RemoteStateSync.self, from: data)
            if let reqId = decoded.requestId, !SyncValidation.isValidUUID(reqId) {
                throw SyncProtocolError(code: .protoBadRequest, message: "Field 'request_id' must be a valid UUID.")
            }
            if decoded.status == .rejected {
                guard decoded.requestId != nil,
                      let fields = decoded.rejectedFields, !fields.isEmpty,
                      decoded.error != nil else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Rejected remote_state_sync must include request_id, rejected_fields, and error.")
                }
            } else if decoded.status == .applied {
                guard decoded.requestId != nil, decoded.error == nil else {
                    throw SyncProtocolError(code: .protoBadRequest, message: "Applied remote_state_sync must include request_id and null error.")
                }
            }
            return .remoteStateSync(decoded)

        default:
            throw SyncProtocolError(code: .protoBadRequest, message: "Unsupported WebSocket frame type '\(type)'.")
        }
    }

    private static func rejectUnknownKeys(_ dict: [String: Any], allowed: Set<String>) throws {
        let extras = Set(dict.keys).subtracting(allowed)
        if !extras.isEmpty {
            throw SyncProtocolError(
                code: .protoBadRequest,
                message: "Unexpected field(s): \(extras.sorted().joined(separator: ", "))."
            )
        }
    }

    private static func requireUUID(_ dict: [String: Any], key: String) throws -> String {
        guard let str = dict[key] as? String, SyncValidation.isValidUUID(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be a valid UUID.")
        }
        return str
    }

    private static func optionalUUID(_ dict: [String: Any], key: String) throws -> String? {
        guard let raw = dict[key] else { return nil }
        guard let str = raw as? String, SyncValidation.isValidUUID(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be a valid UUID.")
        }
        return str
    }

    private static func requireSHA256(_ dict: [String: Any], key: String) throws -> String {
        guard let str = dict[key] as? String, SyncValidation.isValidLowercaseSHA256(str) else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be 64-char lowercase hex.")
        }
        return str
    }

    private static func requireNonNegativeInt64(_ dict: [String: Any], key: String) throws -> Int64 {
        guard let num = dict[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be an integer.")
        }
        let val = num.int64Value
        guard val >= 0 else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be >= 0.")
        }
        return val
    }

    private static func requireInt(_ dict: [String: Any], key: String, min: Int, max: Int) throws -> Int {
        guard let num = dict[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' must be an integer.")
        }
        let val = num.intValue
        guard val >= min && val <= max else {
            if key == "size_bytes" && val > max {
                throw SyncProtocolError(code: .clipboardPayloadTooLarge, message: "Blob exceeds 10 MiB limit.")
            }
            throw SyncProtocolError(code: .protoBadRequest, message: "Field '\(key)' out of range [\(min), \(max)].")
        }
        return val
    }

}

public struct BlobUploadResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sha256: String
    public let fileURL: String
    public let mime: String
    public let sizeBytes: Int
    public let expiresAt: Int64

    enum CodingKeys: String, CodingKey {
        case ok
        case sha256
        case fileURL = "file_url"
        case mime
        case sizeBytes = "size_bytes"
        case expiresAt = "expires_at"
    }

    public init(sha256: String, fileURL: String, mime: String, sizeBytes: Int, expiresAt: Int64) {
        self.ok = true
        self.sha256 = sha256
        self.fileURL = fileURL
        self.mime = mime
        self.sizeBytes = sizeBytes
        self.expiresAt = expiresAt
    }
}

public struct SyncProtocolError: Error, Sendable {
    public let code: IPCErrorCode
    public let message: String
    public let retryable: Bool
    public let details: [String: IPCJSONValue]?

    public init(
        code: IPCErrorCode,
        message: String,
        retryable: Bool = false,
        details: [String: IPCJSONValue]? = nil
    ) {
        self.code = code
        self.message = message
        self.retryable = retryable
        self.details = details
    }

    public var response: IPCErrorResponse {
        IPCErrorResponse(code: code, message: message, retryable: retryable, details: details)
    }
}

extension IPCErrorResponse: Error {}

public extension IPCErrorCode {
    var httpStatusCode: Int {
        switch self {
        case .authPinInvalid, .authTokenMissing, .authTokenInvalid, .authTokenRevoked:
            return 401
        case .authPinExpired, .fileOfferExpired, .fileOfferCancelled:
            return 410
        case .authRateLimited:
            return 429
        case .clipboardPayloadTooLarge, .fileTooLarge:
            return 413
        case .clipboardUnsupportedMime:
            return 415
        case .licenseKeyInvalid, .clipboardHashMismatch, .fileHashMismatch:
            return 422
        case .clipboardBlobNotFound, .fileOfferNotFound:
            return 404
        case .fileInsufficientSpace:
            return 507
        case .fileInvalidFilename, .fileMissingHeader, .controlUnsupportedField, .protoBadRequest, .protoUnsupportedVersion:
            return 400
        case .licenseTargetMismatch, .controlDisplayNotActive, .fsSourceChanged, .fsConflict:
            return 409
        case .licenseStorageFailed, .fileIOError, .fileSourceUnreadable, .controlApplyFailed, .protoInternalError, .ipcInvalidRequest, .ipcMissingEnv,
             .ipcDisplayCreateFailed, .ipcDisplayNotActive,
             .ipcTimeout, .authTLSFingerprintMismatch, .clipboardWriteFailed:
            return 500
        case .ipcPermissionDenied, .licenseProRequired, .sessionNotOwner, .fsPathForbidden, .fsTCCPermissionRequired:
            return 403
        }
    }
}

public struct SyncLicenseInfo: Equatable, Sendable {
    public let trialDaysRemaining: Int
    public let trialExpiresAt: Int64?
    public let tier: String
    public let capabilities: SyncCapabilities
    public let maxControllers: Int?
    public let strictGateEnforced: Bool

    public init(
        tier: String = "trial",
        trialDaysRemaining: Int = 7,
        trialExpiresAt: Int64? = Int64(Date().timeIntervalSince1970) + 604800,
        capabilities: SyncCapabilities = SyncCapabilities(),
        maxControllers: Int? = nil,
        strictGateEnforced: Bool = false
    ) {
        self.tier = tier
        self.trialDaysRemaining = tier == "trial" ? trialDaysRemaining : 0
        self.trialExpiresAt = tier == "pro" ? nil : trialExpiresAt
        self.capabilities = capabilities
        self.maxControllers = maxControllers
        self.strictGateEnforced = strictGateEnforced
    }
}

public struct SyncServerConfig: Codable, Equatable, Sendable {
    public var listenPort: UInt16
    public var clipboardSyncEnabled: Bool
    // Preserve legacy config fields across saves so paired rollback can reuse the selected inbox.
    public var notifyOnFileReceived: Bool
    public var revealInFinder: Bool
    public var inboxPath: String
    public var serverId: String

    enum CodingKeys: String, CodingKey {
        case listenPort = "listen_port"
        case clipboardSyncEnabled = "clipboard_sync_enabled"
        case notifyOnFileReceived = "notify_on_file_received"
        case revealInFinder = "reveal_in_finder"
        case inboxPath = "inbox_path"
        case serverId = "server_id"
    }

    public init(
        listenPort: UInt16 = SyncProtocolConstants.defaultPort,
        clipboardSyncEnabled: Bool = true,
        notifyOnFileReceived: Bool = true,
        revealInFinder: Bool = false,
        inboxPath: String = SyncServerConfig.defaultInboxURL().path,
        serverId: String = UUID().uuidString.lowercased()
    ) {
        self.listenPort = listenPort
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.notifyOnFileReceived = notifyOnFileReceived
        self.revealInFinder = revealInFinder
        self.inboxPath = inboxPath
        self.serverId = serverId
    }

    public static func defaultSupportDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("SunDeck", isDirectory: true)
    }

    public static func defaultConfigFileURL() -> URL {
        defaultSupportDirectoryURL().appendingPathComponent("sync_config.json", isDirectory: false)
    }

    public static func defaultInboxURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("SunDeckInbox", isDirectory: true)
    }
}

public enum SyncServerConfigStore {
    public static func loadOrCreate(at url: URL = SyncServerConfig.defaultConfigFileURL()) -> SyncServerConfig {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(SyncServerConfig.self, from: data),
           SyncValidation.isValidUUID(decoded.serverId),
           decoded.listenPort > 0 {
            return decoded
        }
        let fresh = SyncServerConfig()
        try? save(fresh, to: url)
        _ = fm
        return fresh
    }

    public static func save(_ config: SyncServerConfig, to url: URL = SyncServerConfig.defaultConfigFileURL()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        let tmp = dir.appendingPathComponent(".sync_config-\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: tmp, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = Darwin.rename(tmp.path, url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public struct PairedClientSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let clientName: String
    public let clientOS: ClientOS
    public let pairedAt: Int64
    public var lastSeenAt: Int64

    enum CodingKeys: String, CodingKey {
        case id = "client_id"
        case clientName = "client_name"
        case clientOS = "client_os"
        case pairedAt = "paired_at"
        case lastSeenAt = "last_seen_at"
    }

    public init(
        id: String,
        clientName: String,
        clientOS: ClientOS,
        pairedAt: Int64,
        lastSeenAt: Int64
    ) {
        self.id = id
        self.clientName = clientName
        self.clientOS = clientOS
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }
}

public enum NetworkAddressKind: Int, Comparable, Sendable {
    case tailscaleIPv4 = 0
    case publicIPv6 = 1
    case tailscaleIPv6 = 2
    case lanIPv4 = 3
    case other = 4

    public static func < (lhs: NetworkAddressKind, rhs: NetworkAddressKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayLabel: String {
        switch self {
        case .tailscaleIPv4: return "Tailscale IPv4"
        case .publicIPv6: return SunDeckL10n.t("Public IPv6", zh: "公网 IPv6")
        case .tailscaleIPv6: return "Tailscale IPv6"
        case .lanIPv4: return SunDeckL10n.t("LAN IPv4", zh: "局域网 IPv4")
        case .other: return SunDeckL10n.t("Local Address", zh: "本机地址")
        }
    }
}

public struct CandidateNetworkAddress: Identifiable, Equatable, Sendable {
    public let id: String
    public let address: String
    public let interfaceName: String
    public let kind: NetworkAddressKind
    public let isIPv6: Bool

    public init(address: String, interfaceName: String, kind: NetworkAddressKind, isIPv6: Bool) {
        self.id = "\(interfaceName):\(address)"
        self.address = address
        self.interfaceName = interfaceName
        self.kind = kind
        self.isIPv6 = isIPv6
    }

    public var formattedHost: String {
        isIPv6 ? "[\(address)]" : address
    }
}

public struct SyncServerSnapshot: Equatable, Sendable {
    public var isListening: Bool
    public var listenPort: UInt16
    public var portConflictError: String?
    public var certSHA256: String
    public var clipboardSyncEnabled: Bool
    public var remoteDataPaused: Bool
    public var connectedClientCount: Int
    public var connectedClientIds: Set<String>
    public var viewingClientId: String?
    public var videoStatusUnverified: Bool
    public var clipboardClientId: String?
    public var pairedClients: [PairedClientSummary]
    public var activePin: String?
    public var pinExpiresAt: Date?
    public var pairingLockedUntil: Date?
    public var candidateAddresses: [CandidateNetworkAddress]
    public var fileTransferClientIds: Set<String>

    public init(
        isListening: Bool = false,
        listenPort: UInt16 = SyncProtocolConstants.defaultPort,
        portConflictError: String? = nil,
        certSHA256: String = "",
        clipboardSyncEnabled: Bool = true,
        remoteDataPaused: Bool = false,
        connectedClientCount: Int = 0,
        connectedClientIds: Set<String> = [],
        viewingClientId: String? = nil,
        videoStatusUnverified: Bool = false,
        clipboardClientId: String? = nil,
        pairedClients: [PairedClientSummary] = [],
        activePin: String? = nil,
        pinExpiresAt: Date? = nil,
        pairingLockedUntil: Date? = nil,
        candidateAddresses: [CandidateNetworkAddress] = [],
        fileTransferClientIds: Set<String> = []
    ) {
        self.isListening = isListening
        self.listenPort = listenPort
        self.portConflictError = portConflictError
        self.certSHA256 = certSHA256
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.remoteDataPaused = remoteDataPaused
        self.connectedClientCount = connectedClientCount
        self.connectedClientIds = connectedClientIds
        self.viewingClientId = viewingClientId
        self.videoStatusUnverified = videoStatusUnverified
        self.clipboardClientId = clipboardClientId
        self.pairedClients = pairedClients
        self.activePin = activePin
        self.pinExpiresAt = pinExpiresAt
        self.pairingLockedUntil = pairingLockedUntil
        self.candidateAddresses = candidateAddresses
        self.fileTransferClientIds = fileTransferClientIds
    }
}
