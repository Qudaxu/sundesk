import Foundation
import CoreFoundation
import Security
import Darwin

public enum SunshineActivityState: Equatable, Sendable {
    case activeStream
    case idle
    case processDown
    case unknown
}

public protocol SunshineStatusProviding: Sendable {
    func queryActivityState() -> SunshineActivityState
}

public struct SunshineCredentials: Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public final class DefaultSunshineStatusProvider: SunshineStatusProviding, @unchecked Sendable {
    private static let keychainService = "com.sundeck.sunshine.api"
    private let logger: StructuredLogger?
    private let baseURL: URL
    private let endpointResolver: SunshineEndpointResolving?
    private let stateQueue = DispatchQueue(label: "com.sundeck.sunshine.provider")
    private var loggedMissingCredentialsHint = false

    public init(
        logger: StructuredLogger? = nil,
        baseURL: URL = URL(string: "https://127.0.0.1:47990")!,
        endpointResolver: SunshineEndpointResolving? = nil
    ) {
        self.logger = logger
        self.baseURL = baseURL
        self.endpointResolver = endpointResolver
    }

    public func queryActivityState() -> SunshineActivityState {
        if let credentials = loadCredentials() {
            if let apiState = queryLocalRESTAPI(credentials: credentials) {
                return apiState
            }
        } else {
            logMissingCredentialsHintOnce()
        }

        return isSunshineProcessAlive() == false ? .processDown : .unknown
    }

    private func logMissingCredentialsHintOnce() {
        var shouldLog = false
        stateQueue.sync {
            if !loggedMissingCredentialsHint {
                loggedMissingCredentialsHint = true
                shouldLog = true
            }
        }
        if shouldLog {
            logger?.info(
                "watchdog.credentials_missing",
                "Sunshine REST credentials not configured in Keychain; falling back to sunshine process liveness check."
            )
        }
    }

    private func loadCredentials() -> SunshineCredentials? {
        let env = ProcessInfo.processInfo.environment
        if let user = env["SUNDECK_SUNSHINE_USERNAME"],
           let pass = env["SUNDECK_SUNSHINE_PASSWORD"],
           !user.isEmpty, !pass.isEmpty {
            return SunshineCredentials(username: user, password: pass)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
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

    private func queryLocalRESTAPI(credentials: SunshineCredentials) -> SunshineActivityState? {
        let session = URLSession(
            configuration: .ephemeral,
            delegate: LocalhostSelfSignedDelegate(),
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        let authRaw = "\(credentials.username):\(credentials.password)"
        guard let authData = authRaw.data(using: .utf8) else {
            return nil
        }
        let authHeader = "Basic \(authData.base64EncodedString())"

        var sawIdle = false
        let endpoints = ["/api/apps", "/api/config"]
        for path in endpoints {
            // Re-verify endpoint ownership before every individual HTTP request.
            let targetBaseURL: URL
            if let endpointResolver {
                guard case .verified(let resolvedURL, _, _, _) = endpointResolver.resolveVerifiedEndpoint() else {
                    return nil
                }
                targetBaseURL = resolvedURL
            } else {
                targetBaseURL = baseURL
            }

            guard let url = URL(string: path, relativeTo: targetBaseURL) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 2.0)
            request.httpMethod = "GET"
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")

            let semaphore = DispatchSemaphore(value: 0)
            var resultData: Data?
            var resultResponse: HTTPURLResponse?

            let task = session.dataTask(with: request) { data, response, _ in
                resultData = data
                resultResponse = response as? HTTPURLResponse
                semaphore.signal()
            }
            task.resume()
            _ = semaphore.wait(timeout: .now() + 2.5)

            guard let http = resultResponse, (200..<300).contains(http.statusCode) else {
                continue
            }

            if let data = resultData,
               let state = Self.activityState(from: data) {
                if state == .activeStream {
                    return .activeStream
                }
                if state == .idle {
                    sawIdle = true
                }
            }
        }

        return sawIdle ? .idle : nil
    }

    static func activityState(from data: Data) -> SunshineActivityState? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // Strict priority: active stream evidence (non-empty current_app) ALWAYS overrides active_sessions == 0.
        if let currentApp = json["current_app"] as? String,
           !currentApp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .activeStream
        }
        if let count = json["active_sessions"] as? NSNumber,
           CFGetTypeID(count) != CFBooleanGetTypeID(),
           let activeSessions = count as? Int, activeSessions >= 0 {
            return activeSessions > 0 ? .activeStream : .idle
        }
        // The app catalog and configuration can be returned while a stream is active.
        return nil
    }

    private func isSunshineProcessAlive() -> Bool? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else {
            return nil
        }

        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        for i in 0..<actualCount {
            var comm = procs[i].kp_proc.p_comm
            let name = withUnsafePointer(to: &comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name.lowercased() == "sunshine" {
                return true
            }
        }
        return false
    }
}

private final class LocalhostSelfSignedDelegate: NSObject, URLSessionDelegate {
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

public final class SunshineWatchdog: @unchecked Sendable {
    private let provider: SunshineStatusProviding
    private let pollInterval: TimeInterval
    private let timeoutSeconds: TimeInterval
    private let disabled: Bool
    private let clock: @Sendable () -> Date
    private let logger: StructuredLogger?

    private let queue = DispatchQueue(label: "com.sundeck.watchdog")
    private var timer: DispatchSourceTimer?
    private var inactiveSince: Date?
    private var monitoring = false
    private var onTimeoutHandler: (@Sendable () -> Void)?

    public init(
        provider: SunshineStatusProviding = DefaultSunshineStatusProvider(),
        pollInterval: TimeInterval = 5.0,
        timeoutSeconds: TimeInterval? = nil,
        disabled: Bool? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        logger: StructuredLogger? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.provider = provider
        self.pollInterval = max(0.05, pollInterval)
        if let timeoutSeconds {
            self.timeoutSeconds = max(0.05, timeoutSeconds)
        } else if let envTimeout = environment["SUNDECK_WATCHDOG_TIMEOUT_SECONDS"],
                  let parsed = TimeInterval(envTimeout), parsed > 0 {
            self.timeoutSeconds = parsed
        } else {
            self.timeoutSeconds = 30.0
        }

        if let disabled {
            self.disabled = disabled
        } else {
            self.disabled = environment["SUNDECK_DISABLE_WATCHDOG"] == "1"
        }

        self.clock = clock
        self.logger = logger
    }

    public func startMonitoring(onTimeout: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopTimerLocked()
            self.inactiveSince = nil
            self.onTimeoutHandler = onTimeout

            guard !self.disabled else {
                self.monitoring = false
                self.logger?.info("watchdog.disabled", "Sunshine watchdog disabled via configuration.")
                return
            }

            self.monitoring = true
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + self.pollInterval, repeating: self.pollInterval)
            timer.setEventHandler { [weak self] in
                self?.evaluateOnceLocked()
            }
            self.timer = timer
            timer.resume()
        }
    }

    public func stopMonitoring() {
        queue.sync {
            self.monitoring = false
            self.inactiveSince = nil
            self.onTimeoutHandler = nil
            self.stopTimerLocked()
        }
    }

    /// Exposed for deterministic unit tests.
    @discardableResult
    public func evaluateTickNow() -> Bool {
        var didTimeout = false
        var handler: (@Sendable () -> Void)?
        queue.sync {
            if !self.monitoring && self.onTimeoutHandler == nil {
                return
            }
            (didTimeout, handler) = self.evaluateOnceLocked(invokeCallback: false)
        }
        if didTimeout {
            handler?()
        }
        return didTimeout
    }

    @discardableResult
    private func evaluateOnceLocked(invokeCallback: Bool = true) -> (Bool, (@Sendable () -> Void)?) {
        let state = provider.queryActivityState()
        let now = clock()

        switch state {
        case .activeStream, .unknown:
            inactiveSince = nil
            return (false, nil)

        case .idle, .processDown:
            if inactiveSince == nil {
                inactiveSince = now
                return (false, nil)
            }
            guard let started = inactiveSince, now.timeIntervalSince(started) >= timeoutSeconds else {
                return (false, nil)
            }

            let callback = onTimeoutHandler
            monitoring = false
            inactiveSince = nil
            onTimeoutHandler = nil
            stopTimerLocked()

            logger?.warn(
                "watchdog.timeout_triggered",
                "Sunshine inactive timeout reached; destroying virtual display.",
                fields: ["timeout_seconds": .double(timeoutSeconds)]
            )

            if invokeCallback {
                DispatchQueue.global(qos: .userInitiated).async {
                    callback?()
                }
            }
            return (true, callback)
        }
    }

    private func stopTimerLocked() {
        timer?.cancel()
        timer = nil
    }

    deinit {
        stopMonitoring()
    }
}
