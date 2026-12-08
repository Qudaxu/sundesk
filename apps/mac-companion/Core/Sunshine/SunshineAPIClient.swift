import Foundation
import Security

public protocol SunshineCredentialStoring: Sendable {
    func loadCredentials() -> SunshineCredentials?
    func saveCredentials(_ credentials: SunshineCredentials) throws
    func deleteCredentials() throws
}

public struct KeychainSunshineCredentialStore: SunshineCredentialStoring {
    public static let defaultService = "com.sundeck.sunshine.api"

    public let service: String
    private let allowEnvironmentOverride: Bool

    public init(service: String = KeychainSunshineCredentialStore.defaultService, allowEnvironmentOverride: Bool = true) {
        self.service = service
        self.allowEnvironmentOverride = allowEnvironmentOverride
    }

    public func loadCredentials() -> SunshineCredentials? {
        if allowEnvironmentOverride {
            let env = ProcessInfo.processInfo.environment
            if let user = env["SUNDECK_SUNSHINE_USERNAME"],
               let pass = env["SUNDECK_SUNSHINE_PASSWORD"],
               !user.isEmpty, !pass.isEmpty {
                return SunshineCredentials(username: user, password: pass)
            }
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let dict = item as? [String: Any],
              let username = dict[kSecAttrAccount as String] as? String,
              let passwordData = dict[kSecValueData as String] as? Data,
              let password = String(data: passwordData, encoding: .utf8),
              !username.isEmpty, !password.isEmpty else {
            return nil
        }
        return SunshineCredentials(username: username, password: password)
    }

    public func saveCredentials(_ credentials: SunshineCredentials) throws {
        guard !credentials.username.isEmpty, !credentials.password.isEmpty,
              let passwordData = credentials.password.data(using: .utf8) else {
            throw NSError(
                domain: "com.sundeck.sunshine",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: SunDeckL10n.t("Sunshine credentials cannot be empty.", zh: "Sunshine 凭据不能为空。")]
            )
        }

        // Remove any prior item for this service so account renames stay clean.
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: credentials.username,
            kSecValueData as String: passwordData,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(
                domain: "com.sundeck.sunshine",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: SunDeckL10n.t("Failed to write to Keychain (OSStatus \(status)).", zh: "写入钥匙串失败（OSStatus \(status)）。")]
            )
        }
    }

    public func deleteCredentials() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(
                domain: "com.sundeck.sunshine",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: SunDeckL10n.t("Failed to delete Keychain credentials (OSStatus \(status)).", zh: "删除钥匙串凭据失败（OSStatus \(status)）。")]
            )
        }
    }
}

public enum SunshineAuthProbeState: Equatable, Sendable {
    case authenticated
    case unconfigured
    case unauthorized
    case unreachable
}

public protocol SunshineRESTTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int)
}

public struct DefaultSunshineRESTTransport: SunshineRESTTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        let session = URLSession(
            configuration: .ephemeral,
            delegate: LocalhostSelfSignedTrustDelegate(),
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
    }
}

/// Official local Sunshine REST API client (`https://127.0.0.1:47990`).
/// Never logs Basic Auth headers, passwords, or pairing PINs.
public final class SunshineAPIClient: @unchecked Sendable {
    public static let defaultBaseURL = URL(string: "https://127.0.0.1:47990")!

    private let baseURL: URL
    private let credentialStore: SunshineCredentialStoring
    private let transport: SunshineRESTTransport
    private let logger: StructuredLogger?
    private let runningPIDsProvider: @Sendable () -> [Int32]
    private let restartVerifyMaxAttempts: Int
    private let restartVerifyPollIntervalNanoseconds: UInt64

    public init(
        baseURL: URL = SunshineAPIClient.defaultBaseURL,
        credentialStore: SunshineCredentialStoring = KeychainSunshineCredentialStore(),
        transport: SunshineRESTTransport = DefaultSunshineRESTTransport(),
        logger: StructuredLogger? = nil,
        runningPIDsProvider: @escaping @Sendable () -> [Int32] = { SystemDiagnostics.findRunningSunshinePIDs() },
        restartVerifyMaxAttempts: Int = 10,
        restartVerifyPollIntervalNanoseconds: UInt64 = 500_000_000
    ) {
        self.baseURL = baseURL
        self.credentialStore = credentialStore
        self.transport = transport
        self.logger = logger
        self.runningPIDsProvider = runningPIDsProvider
        self.restartVerifyMaxAttempts = max(1, restartVerifyMaxAttempts)
        self.restartVerifyPollIntervalNanoseconds = restartVerifyPollIntervalNanoseconds
    }

    public func probeAuthState(credentials: SunshineCredentials? = nil) async -> SunshineAuthProbeState {
        guard let url = URL(string: "/api/config", relativeTo: baseURL) else {
            return .unreachable
        }
        var request = URLRequest(url: url, timeoutInterval: 3.0)
        request.httpMethod = "GET"
        if let creds = credentials ?? credentialStore.loadCredentials(),
           let authData = "\(creds.username):\(creds.password)".data(using: .utf8) {
            request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, statusCode) = try await transport.send(request)
            if (200..<300).contains(statusCode) {
                return .authenticated
            }
            if statusCode == 401 || statusCode == 403 {
                if let body = String(data: data, encoding: .utf8)?.lowercased(),
                   body.contains("create") || body.contains("setup") || body.contains("first") {
                    return .unconfigured
                }
                return .unauthorized
            }
            return .unreachable
        } catch {
            return .unreachable
        }
    }

    public func restartSunshine(credentials: SunshineCredentials? = nil) async -> Result<Void, IPCErrorResponse> {
        guard let creds = credentials ?? credentialStore.loadCredentials() else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Local Sunshine credentials not found in Keychain. Please restart Sunshine manually.",
                    zh: "未在钥匙串找到 Sunshine 本地凭据，请手动重启远程画面服务。"
                )
            ))
        }
        guard let url = URL(string: "/api/restart", relativeTo: baseURL),
              let authData = "\(creds.username):\(creds.password)".data(using: .utf8) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Invalid Sunshine local API URL or credentials.",
                    zh: "无效的 Sunshine 本地 API 地址或凭据。"
                )
            ))
        }

        var request = URLRequest(url: url, timeoutInterval: 4.0)
        request.httpMethod = "POST"
        request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")

        let beforePIDs = runningPIDsProvider()

        do {
            let (_, statusCode) = try await transport.send(request)
            if (200..<300).contains(statusCode) {
                logger?.info("sunshine.api_restart", "Triggered Sunshine restart via local REST API.")
                return .success(())
            }
            if statusCode == 401 || statusCode == 403 {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected. Please re-authorize.",
                        zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"
                    ),
                    retryable: false
                ))
            }
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Sunshine local restart endpoint returned status \(statusCode).",
                    zh: "Sunshine 本地重启接口返回状态码 \(statusCode)。"
                ),
                retryable: true
            ))
        } catch {
            // macOS Sunshine frequently tears down its HTTP server immediately on /api/restart
            // before completing the response; verify whether Sunshine comes back authenticated.
            for _ in 0..<restartVerifyMaxAttempts {
                try? await Task.sleep(nanoseconds: restartVerifyPollIntervalNanoseconds)
                switch await probeAuthState(credentials: creds) {
                case .authenticated:
                    let afterPIDs = runningPIDsProvider()
                    logger?.info(
                        "sunshine.api_restart_confirmed",
                        "Confirmed Sunshine recovered after /api/restart connection close.",
                        fields: ["pid_changed": .bool(!beforePIDs.isEmpty && afterPIDs != beforePIDs)]
                    )
                    return .success(())
                case .unauthorized:
                    return .failure(IPCErrorResponse(
                        code: .controlApplyFailed,
                        message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected. Please re-authorize.",
                        zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"
                    ),
                        retryable: false
                    ))
                case .unconfigured, .unreachable:
                    continue
                }
            }
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Could not connect to local Sunshine service. Please confirm it is running.",
                    zh: "连接本机 Sunshine 服务失败，请确认其正在运行。"
                ),
                retryable: true
            ))
        }
    }

    private func lookupPairingId(credentials: SunshineCredentials) async -> Result<String?, IPCErrorResponse> {
        guard let url = URL(string: "/api/pin", relativeTo: baseURL),
              let authData = "\(credentials.username):\(credentials.password)".data(using: .utf8) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Invalid Sunshine API URL or credentials.",
                    zh: "无效的 Sunshine API 地址或凭据。"
                )
            ))
        }

        var request = URLRequest(url: url, timeoutInterval: 3.0)
        request.httpMethod = "GET"
        request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")

        do {
            let (data, statusCode) = try await transport.send(request)
            if statusCode == 404 || statusCode == 405 {
                return .success(nil)
            }
            if statusCode == 401 || statusCode == 403 {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected. Please re-authorize.",
                        zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"
                    ),
                    retryable: false
                ))
            }
            guard (200..<300).contains(statusCode) else {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Sunshine pending pairing query returned status \(statusCode).",
                        zh: "Sunshine 待配对请求查询返回状态码 \(statusCode)。"
                    ),
                    retryable: true
                ))
            }

            let root = try JSONSerialization.jsonObject(with: data)
            if let requests = root as? [[String: Any]] {
                guard let id = requests.last?["id"] as? String, !id.isEmpty else {
                    return .failure(IPCErrorResponse(
                        code: .controlApplyFailed,
                        message: SunDeckL10n.t(
                            "No pending pairing request found in Sunshine. Start pairing in Moonlight first, then try again.",
                            zh: "Sunshine 当前没有待审批的配对请求，请先在 Moonlight 中发起配对后重试。"
                        ),
                        retryable: true
                    ))
                }
                return .success(id)
            }
            guard let object = root as? [String: Any] else {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Invalid Sunshine pending pairing response format.",
                        zh: "Sunshine 待配对请求响应格式无效。"
                    ),
                    retryable: true
                ))
            }
            guard let requests = object["pairings"] as? [[String: Any]] else {
                return .success(nil)
            }
            guard let id = requests.last?["id"] as? String, !id.isEmpty else {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: "Sunshine 当前没有待审批的配对请求，请重试。",
                    retryable: true
                ))
            }
            return .success(id)
        } catch {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Unable to read pending Sunshine pairing requests.",
                    zh: "无法读取 Sunshine 待配对请求。"
                ),
                retryable: true
            ))
        }
    }

    public func submitPairingPin(
        pin: String,
        clientName: String,
        credentials: SunshineCredentials? = nil
    ) async -> Result<Void, IPCErrorResponse> {
        guard pin.count == 4, pin.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Moonlight PIN must be exactly 4 digits.",
                    zh: "Moonlight 配对码必须为 4 位数字。"
                )
            ))
        }
        let trimmedName = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 128 else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Invalid device name length.",
                    zh: "设备名称长度无效。"
                )
            ))
        }
        guard let creds = credentials ?? credentialStore.loadCredentials() else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Local Sunshine admin credentials are not saved on this Mac. Save them in Onboarding or Settings first.",
                    zh: "Mac 端尚未保存 Sunshine 本地管理凭据，无法自动代提交配对码。"
                ),
                retryable: false
            ))
        }
        guard let url = URL(string: "/api/pin", relativeTo: baseURL),
              let authData = "\(creds.username):\(creds.password)".data(using: .utf8) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Invalid Sunshine API URL.",
                    zh: "无效的 Sunshine API 地址。"
                )
            ))
        }

        var payload: [String: Any] = [
            "pin": pin,
            "name": trimmedName
        ]
        switch await lookupPairingId(credentials: creds) {
        case .success(let pairingId):
            if let pairingId {
                payload["pairing_id"] = pairingId
            }
        case .failure(let error):
            return .failure(error)
        }

        var request = URLRequest(url: url, timeoutInterval: 5.0)
        request.httpMethod = "POST"
        request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, statusCode) = try await transport.send(request)
            if (200..<300).contains(statusCode) {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ok = obj["status"] as? Bool, !ok {
                    return .failure(IPCErrorResponse(
                        code: .authPinInvalid,
                        message: SunDeckL10n.t(
                            "Sunshine rejected this 4-digit PIN. Please check Moonlight and try again.",
                            zh: "Sunshine 未接受该 4 位配对码，请重试。"
                        ),
                        retryable: true
                    ))
                }
                logger?.info("sunshine.api_pin_submitted", "Submitted Moonlight 4-digit PIN to local Sunshine REST API.", fields: [
                    "client_name": .string(trimmedName)
                ])
                return .success(())
            }
            if statusCode == 401 || statusCode == 403 {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected. Please re-authorize.",
                        zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"
                    ),
                    retryable: false
                ))
            }
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Sunshine pairing endpoint returned status \(statusCode).",
                    zh: "Sunshine 配对接口返回状态码 \(statusCode)。"
                ),
                retryable: true
            ))
        } catch {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Unable to connect to local Sunshine service.",
                    zh: "无法连接到本机 Sunshine 服务。"
                ),
                retryable: true
            ))
        }
    }

    public func listPairedClients(
        credentials: SunshineCredentials? = nil
    ) async -> Result<[SunshineRecognizedDevice], IPCErrorResponse> {
        guard let creds = credentials ?? credentialStore.loadCredentials() else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Local Sunshine admin credentials are not saved.",
                    zh: "未保存 Sunshine 本地管理凭据。"
                ),
                retryable: false
            ))
        }
        guard let url = URL(string: "/api/clients/list", relativeTo: baseURL),
              let authData = "\(creds.username):\(creds.password)".data(using: .utf8) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t(
                    "Invalid Sunshine API URL.",
                    zh: "无效的 Sunshine API 地址。"
                )
            ))
        }

        var request = URLRequest(url: url, timeoutInterval: 2.5)
        request.httpMethod = "GET"
        request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")

        do {
            let (data, statusCode) = try await transport.send(request)
            if statusCode == 401 || statusCode == 403 {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected.",
                        zh: "本机 Sunshine 管理凭据校验未通过。"
                    ),
                    retryable: false
                ))
            }
            guard (200..<300).contains(statusCode) else {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Sunshine client list endpoint returned status \(statusCode).",
                        zh: "Sunshine 设备列表接口返回状态码 \(statusCode)。"
                    ),
                    retryable: true
                ))
            }
            return Self.parseClientsListResponse(data)
        } catch {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Unable to connect to local Sunshine service.",
                    zh: "无法连接到本机 Sunshine 服务。"
                ),
                retryable: true
            ))
        }
    }

    public func unpairClient(
        uuid: String,
        credentials: SunshineCredentials? = nil
    ) async -> Result<Void, IPCErrorResponse> {
        let trimmedUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUUID.isEmpty else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t("Missing Sunshine client UUID.", zh: "缺少 Sunshine 设备 UUID。")
            ))
        }
        guard let creds = credentials ?? credentialStore.loadCredentials() else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Local Sunshine admin credentials are not saved.",
                    zh: "未保存 Sunshine 本地管理凭据。"
                ),
                retryable: false
            ))
        }
        guard let url = URL(string: "/api/clients/unpair", relativeTo: baseURL),
              let authData = "\(creds.username):\(creds.password)".data(using: .utf8) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: SunDeckL10n.t("Invalid Sunshine API URL.", zh: "无效的 Sunshine API 地址。")
            ))
        }

        var request = URLRequest(url: url, timeoutInterval: 4.0)
        request.httpMethod = "POST"
        request.setValue("Basic \(authData.base64EncodedString())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["uuid": trimmedUUID])

        do {
            let (data, statusCode) = try await transport.send(request)
            if (200..<300).contains(statusCode) {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let ok = obj["status"] as? Bool, !ok {
                    return .failure(IPCErrorResponse(
                        code: .controlApplyFailed,
                        message: SunDeckL10n.t(
                            "Sunshine rejected the unpair request.",
                            zh: "Sunshine 未接受取消配对请求。"
                        ),
                        retryable: true
                    ))
                }
                logger?.info("sunshine.api_client_unpaired", "Unpaired Moonlight client via local Sunshine REST API.")
                return .success(())
            }
            if statusCode == 401 || statusCode == 403 {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Local Sunshine admin credentials were rejected. Please re-authorize.",
                        zh: "本机 Sunshine 管理凭据校验未通过，请重新授权。"
                    ),
                    retryable: false
                ))
            }
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Sunshine unpair endpoint returned status \(statusCode).",
                    zh: "Sunshine 取消配对接口返回状态码 \(statusCode)。"
                ),
                retryable: true
            ))
        } catch {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Unable to connect to local Sunshine service.",
                    zh: "无法连接到本机 Sunshine 服务。"
                ),
                retryable: true
            ))
        }
    }

    public static func parseClientsListResponse(
        _ data: Data
    ) -> Result<[SunshineRecognizedDevice], IPCErrorResponse> {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Invalid Sunshine client list response format.",
                    zh: "Sunshine 设备列表响应格式无效。"
                ),
                retryable: true
            ))
        }

        var rawArrays: [[[String: Any]]] = []
        if let topArray = root as? [[String: Any]] {
            rawArrays.append(topArray)
        } else if let obj = root as? [String: Any] {
            if let ok = obj["status"] as? Bool, !ok {
                return .failure(IPCErrorResponse(
                    code: .controlApplyFailed,
                    message: SunDeckL10n.t(
                        "Sunshine did not return a valid client list.",
                        zh: "Sunshine 未返回有效设备列表。"
                    ),
                    retryable: true
                ))
            }
            for key in ["named_certs", "named_devices", "clients"] {
                if let arr = obj[key] as? [[String: Any]] {
                    rawArrays.append(arr)
                }
            }
            if let dataDict = obj["data"] as? [String: Any] {
                for key in ["named_certs", "named_devices", "clients"] {
                    if let arr = dataDict[key] as? [[String: Any]] {
                        rawArrays.append(arr)
                    }
                }
            } else if let dataArr = obj["data"] as? [[String: Any]] {
                rawArrays.append(dataArr)
            }
        } else {
            return .failure(IPCErrorResponse(
                code: .controlApplyFailed,
                message: SunDeckL10n.t(
                    "Invalid Sunshine client list response structure.",
                    zh: "Sunshine 设备列表响应结构无效。"
                ),
                retryable: true
            ))
        }

        var seenIds = Set<String>()
        var devices: [SunshineRecognizedDevice] = []
        for arr in rawArrays {
            for entry in arr {
                if let enabled = entry["enabled"] as? Bool, !enabled {
                    continue
                }
                if let enabledStr = entry["enabled"] as? String,
                   enabledStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "false" {
                    continue
                }
                let uuid = (entry["uuid"] as? String) ?? (entry["id"] as? String)
                let name = (entry["name"] as? String) ?? (entry["hostname"] as? String) ?? ""
                let trimmedUUID = uuid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedUUID.isEmpty || !trimmedName.isEmpty else {
                    continue
                }
                let device = SunshineRecognizedDevice(uuid: uuid, name: name)
                if seenIds.insert(device.id).inserted {
                    devices.append(device)
                }
            }
        }

        return .success(devices)
    }
}

private final class LocalhostSelfSignedTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let host = challenge.protectionSpace.host as String?,
           (host == "127.0.0.1" || host == "localhost" || host == "::1"),
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
