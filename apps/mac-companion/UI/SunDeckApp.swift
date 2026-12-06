import AppKit
import Darwin
import SunDeckCore
import SwiftUI

@MainActor
final class SunDeckCompanionModel: ObservableObject {
    @Published private(set) var displayState: VirtualDisplayStateSnapshot = .inactive
    @Published private(set) var inputState: MacInputStateSnapshot = MacInputStateSnapshot()
    @Published private(set) var syncState: SyncServerSnapshot = SyncServerSnapshot()
    @Published private(set) var powerState: PowerAssertionSnapshot = PowerAssertionSnapshot()
    @Published private(set) var licenseState: LicenseStatusSnapshot = LicenseStatusSnapshot()
    @Published private(set) var diagnostics: FullSystemDiagnosticsReport = SystemDiagnostics.collectFullReport()
    @Published private(set) var ipcServerRunning = false
    @Published private(set) var socketPath: String = IPCServer.defaultSocketPath()
    @Published private(set) var lastError: String?
    @Published var fileDropDockEnabled: Bool = UserDefaults.standard.object(forKey: "SunDeckMacFileDropDockEnabled") as? Bool ?? true

    fileprivate func updateDisplayState(_ state: VirtualDisplayStateSnapshot) {
        displayState = state
    }

    fileprivate func updateInputState(_ state: MacInputStateSnapshot) {
        inputState = state
    }

    fileprivate func updateSyncState(_ state: SyncServerSnapshot) {
        syncState = state
    }

    fileprivate func updatePowerState(_ state: PowerAssertionSnapshot) {
        powerState = state
    }

    fileprivate func updateLicenseState(_ state: LicenseStatusSnapshot) {
        licenseState = state
    }

    fileprivate func updateDiagnostics(_ report: FullSystemDiagnosticsReport) {
        diagnostics = report
    }

    fileprivate func updateServerStatus(running: Bool, socketPath: String, error: String? = nil) {
        self.ipcServerRunning = running
        self.socketPath = socketPath
        self.lastError = error
    }
}

@MainActor
final class SunDeckAppDelegate: NSObject, NSApplicationDelegate {
    let model = SunDeckCompanionModel()

    private var logger: StructuredLogger?
    private var displayManager: VirtualDisplayManager?
    private var inputInterceptor: MacInputInterceptor?
    private var ipcServer: IPCServer?
    private var syncServer: SyncServer?
    private var licenseManager: LicenseManager?
    private var sunshineConfigManager: SunshineConfigManager?
    private(set) var dependencyInstaller = DependencyInstaller()
    private(set) var sunshineAPIClient = SunshineAPIClient()
    private var pairingWindowController: PairingWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var fileDropDockController: MacFileDropDockController?
    private var signalSources: [DispatchSourceSignal] = []
    private var wasStreamingSession = false

    private var currentBundleCLIPath: String {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            return SunshineConfigManager.defaultCLIPath
        }
        return bundleURL.appendingPathComponent("Contents/MacOS/sundeck-cli").path
    }

    var sunshineConfigManagerInstance: SunshineConfigManager {
        sunshineConfigManager ?? SunshineConfigManager(cliExecutablePath: currentBundleCLIPath, logger: logger)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let logURL = StructuredLogger.defaultLogFileURL(fileName: "companion.log")
        let logger = StructuredLogger(logFileURL: logURL, component: "mac-companion")
        let licenseMgr = LicenseManager(logger: logger)
        let sunshineMgr = SunshineConfigManager(cliExecutablePath: currentBundleCLIPath, logger: logger)
        let powerMgr = PowerAssertionManager(logger: logger)
        let manager = VirtualDisplayManager(
            powerManager: powerMgr,
            dynamicHiDPIAllowed: { [weak licenseMgr] in
                licenseMgr?.currentSnapshot().entitlements.dynamicHiDPI ?? true
            },
            logger: logger
        )
        let interceptor = MacInputInterceptor(
            logger: logger,
            uuOfficeAllowed: licenseMgr.currentSnapshot().entitlements.uuOfficeKeymap
        )
        let socketPath = IPCServer.defaultSocketPath()

        model.updateLicenseState(licenseMgr.currentSnapshot())
        model.updatePowerState(powerMgr.currentSnapshot())

        powerMgr.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.updatePowerState(state)
                self.syncServer?.broadcastHostState(reason: .hostChanged)
            }
        }

        licenseMgr.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.updateLicenseState(state)
                self.inputInterceptor?.setUUOfficeAllowed(state.entitlements.uuOfficeKeymap)
                self.fileDropDockController?.update(syncState: self.model.syncState, licenseState: state)
                self.syncServer?.broadcastHostState(reason: .licenseChanged)
            }
        }

        interceptor.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.updateInputState(state)
                self.syncServer?.broadcastHostState(reason: .hostChanged)
            }
        }

        manager.onStateChange = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let isStreamingNow = (snapshot.activeDisplayId != nil && !snapshot.isStandby)
                if self.wasStreamingSession && !isStreamingNow {
                    self.inputInterceptor?.flushSyntheticKeys(reason: "session_ended")
                }
                self.wasStreamingSession = isStreamingNow
                self.model.updateDisplayState(snapshot)
                self.syncServer?.broadcastHostState(reason: .sessionChanged)
            }
        }

        let server = IPCServer(socketPath: socketPath, logger: logger) { request in
            manager.handleIPCRequest(request)
        }

        self.logger = logger
        self.displayManager = manager
        self.inputInterceptor = interceptor
        self.ipcServer = server
        self.licenseManager = licenseMgr
        self.sunshineConfigManager = sunshineMgr
        self.dependencyInstaller = DependencyInstaller(logger: logger)
        self.sunshineAPIClient = SunshineAPIClient(logger: logger)
        self.pairingWindowController = PairingWindowController()
        self.onboardingWindowController = OnboardingWindowController()
        self.fileDropDockController = MacFileDropDockController(
            onSendFiles: { [weak self] urls in
                self?.sendFilesToWindows(urls)
            },
            onChooseFiles: { [weak self] in
                self?.chooseAndSendFilesToWindows()
            },
            onCancelTransfer: { [weak self] transferId in
                self?.cancelOutgoingTransfer(transferId: transferId)
            }
        )
        self.fileDropDockController?.setEnabled(model.fileDropDockEnabled)

        _ = interceptor.start()
        model.updateInputState(interceptor.currentSnapshot())

        do {
            try server.start()
            Task { @MainActor [weak self] in
                self?.model.updateServerStatus(running: true, socketPath: socketPath, error: nil)
            }
        } catch {
            logger.error("app.ipc_start_failed", "Failed to start IPC server: \(error.localizedDescription)")
            Task { @MainActor [weak self] in
                self?.model.updateServerStatus(running: false, socketPath: socketPath, error: error.localizedDescription)
            }
        }

        startSyncServer(
            manager: manager,
            interceptor: interceptor,
            powerManager: powerMgr,
            licenseManager: licenseMgr,
            logger: logger
        )

        if manager.persistentStandby {
            DispatchQueue.global(qos: .userInitiated).async {
                manager.ensureStandbyDisplay()
            }
        }

        installSignalHandlers()
        refreshDiagnostics()
        maybeAutoPresentOnboarding()

        logger.info("app.launched", "SunDeck Mac Companion launched.", fields: [
            "version": .string(SunDeckVersion.current),
            "socket_path": .string(socketPath),
            "persistent_standby": .bool(manager.persistentStandby),
            "tier": .string(licenseMgr.currentSnapshot().effectiveTier.rawValue)
        ])
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger?.info("app.terminating", "SunDeck Mac Companion shutting down gracefully.")
        fileDropDockController?.shutdown()
        syncServer?.stop()
        inputInterceptor?.stop()
        ipcServer?.stop()
        displayManager?.shutdown()
    }

    private func startSyncServer(
        manager: VirtualDisplayManager,
        interceptor: MacInputInterceptor,
        powerManager: PowerAssertionManager,
        licenseManager: LicenseManager,
        logger: StructuredLogger
    ) {
        let statusProvider = SyncDisplayStatusProvider(
            virtualDisplayActive: { [weak manager] in
                manager?.currentState().activeDisplayId != nil
            },
            activeDisplayId: { [weak manager] in
                manager?.currentState().activeDisplayId.map { Int($0) }
            }
        )
        let remoteBridge = SyncRemoteControlBridge.live(
            displayManager: manager,
            inputInterceptor: interceptor,
            powerManager: powerManager
        )

        do {
            let apiClient = self.sunshineAPIClient
            let sync = try SyncServer(
                displayStatusProvider: statusProvider,
                remoteControlBridge: remoteBridge,
                logger: logger,
                licenseKeyProvider: { [weak licenseManager] in
                    licenseManager?.activeLicenseKeyForDistribution()
                },
                licenseInfoProvider: { [weak licenseManager] in
                    licenseManager?.syncLicenseInfo() ?? SyncLicenseInfo()
                },
                remoteAccessIntentProvider: {
                    SunDeckMacPreferences.remoteAccessIntent()
                },
                sunshinePinSubmitter: { pin, clientName, completion in
                    Task {
                        let result = await apiClient.submitPairingPin(pin: pin, clientName: clientName)
                        completion(result)
                    }
                }
            )
            sync.onSnapshotChange = { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.model.updateSyncState(snapshot)
                    self.fileDropDockController?.update(
                        syncState: snapshot,
                        licenseState: self.model.licenseState
                    )
                }
            }
            self.syncServer = sync
            try sync.start()
            let initialSnap = sync.currentSnapshot()
            model.updateSyncState(initialSnap)
            fileDropDockController?.update(syncState: initialSnap, licenseState: model.licenseState)
        } catch {
            logger.error("app.sync_start_failed", "Failed to start SyncServer: \(error.localizedDescription)")
            if let sync = self.syncServer {
                model.updateSyncState(sync.currentSnapshot())
            }
        }
    }

    func openPairingWindow() {
        pairingWindowController?.show(model: model, delegate: self)
    }

    func refreshPairingPin() {
        _ = syncServer?.refreshPairingPin()
    }

    func toggleClipboardSync() {
        guard let syncServer else { return }
        syncServer.setClipboardSyncEnabled(!model.syncState.clipboardSyncEnabled)
    }

    func changeSyncPort(_ newPort: UInt16) {
        do {
            try syncServer?.changePort(newPort)
        } catch {
            logger?.error("app.sync_port_change_failed", "Failed to bind SyncServer on port \(newPort): \(error.localizedDescription)")
        }
        if let syncServer {
            model.updateSyncState(syncServer.currentSnapshot())
        }
    }

    func revokePairedClient(clientId: String) {
        syncServer?.revokePairedClient(clientId: clientId)
    }

    func openInboxFolder() {
        let url = URL(fileURLWithPath: model.syncState.inboxPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func revealReceivedFile(_ record: ReceivedFileRecord) {
        let fileURL = URL(fileURLWithPath: record.savedPath, isDirectory: false)
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func chooseAndSendFilesToWindows() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择要发送到 Windows 的文件"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            sendFilesToWindows(panel.urls)
        }
    }

    func sendFilesToWindows(_ urls: [URL]) {
        guard let syncServer else { return }
        for url in urls {
            syncServer.offerFileToConnectedClients(fileURL: url) { [weak self] result in
                if case .failure(let err) = result {
                    Task { @MainActor [weak self] in
                        self?.fileDropDockController?.showNotice(err.error.message, isError: true)
                    }
                }
            }
        }
    }

    func cancelOutgoingTransfer(transferId: String) {
        syncServer?.cancelOutgoingTransfer(transferId: transferId)
    }

    func toggleFileDropDock() {
        let next = !model.fileDropDockEnabled
        model.fileDropDockEnabled = next
        UserDefaults.standard.set(next, forKey: "SunDeckMacFileDropDockEnabled")
        fileDropDockController?.setEnabled(next)
    }

    func setKeymapMode(_ mode: MacKeymapMode) {
        inputInterceptor?.setMode(mode)
    }

    func togglePauseInput() {
        let current = model.inputState.isPaused
        inputInterceptor?.setPaused(!current)
    }

    func toggleTerminalBypass() {
        let current = model.inputState.terminalBypassEnabled
        inputInterceptor?.setTerminalBypass(!current)
    }

    func toggleCursorGuard() {
        let current = model.inputState.cursorGuardEnabled
        inputInterceptor?.setCursorGuard(!current)
    }

    func openAccessibilitySettings() {
        SystemDiagnostics.requestAndOpenAccessibilitySettings()
    }

    func resetAndOpenAccessibilitySettings() {
        logger?.info("permissions.accessibility_reset_requested", "Resetting stale Accessibility TCC entry before reopening Settings.")
        SystemDiagnostics.resetAndOpenAccessibilitySettings()
    }

    func openScreenRecordingSettings() {
        SystemDiagnostics.requestAndOpenScreenRecordingSettings()
    }

    func resetAndOpenScreenRecordingSettings() {
        logger?.info("permissions.screen_recording_reset_requested", "Resetting stale ScreenCapture TCC entry before reopening Settings.")
        SystemDiagnostics.resetAndOpenScreenRecordingSettings()
    }

    func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            return
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; open \"$2\"",
            "_",
            String(pid),
            bundleURL.path
        ]
        do {
            try process.run()
            logger?.info("app.relaunching", "Relaunching SunDeck.app to pick up updated macOS permissions.")
            NSApp.terminate(nil)
        } catch {
            logger?.error("app.relaunch_failed", "Failed to schedule relaunch: \(error.localizedDescription)")
        }
    }

    func openOnboardingWindow(initialStep: OnboardingStep = .intent) {
        onboardingWindowController?.show(model: model, delegate: self, initialStep: initialStep)
    }

    func openLicenseWindow() {
        onboardingWindowController?.showLicenseWindow(model: model, delegate: self)
    }

    func applySunshinePreset(_ preset: MacQualityPreset) throws -> SunshineConfigApplyResult {
        guard let sunshineConfigManager else {
            throw SunshineConfigError.atomicWriteFailed("Config manager unavailable.")
        }
        let result = try sunshineConfigManager.applyPreset(preset)
        refreshDiagnostics()
        return result
    }

    func markOnboardingCompleted() {
        UserDefaults.standard.set(true, forKey: OnboardingPolicy.completedOrSkippedDefaultsKey)
        logger?.info("onboarding.completed", "User completed onboarding wizard.")
    }

    func skipOnboarding() {
        UserDefaults.standard.set(true, forKey: OnboardingPolicy.completedOrSkippedDefaultsKey)
        logger?.info("onboarding.skipped", "User skipped onboarding wizard.")
    }

    func refreshDiagnostics() {
        guard let sunshineConfigManager else { return }
        let report = SystemDiagnostics.collectFullReport(configManager: sunshineConfigManager)
        model.updateDiagnostics(report)
        if report.permissions.accessibilityGranted && !model.inputState.tapRunning {
            ensureInputInterceptorStarted()
        }
    }

    func applySunshineOfficePreset() throws -> SunshineConfigApplyResult {
        guard let sunshineConfigManager else {
            throw SunshineConfigError.atomicWriteFailed("Config manager unavailable.")
        }
        let result = try sunshineConfigManager.applyOfficePreset()
        refreshDiagnostics()
        return result
    }

    func restoreSunshineBackup() throws {
        guard let sunshineConfigManager else {
            throw SunshineConfigError.backupNotFound("Config manager unavailable.")
        }
        try sunshineConfigManager.restoreFromBackup()
        refreshDiagnostics()
    }

    func restartSunshineViaAPI(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        SystemDiagnostics.restartSunshineViaLocalREST { [weak self] result in
            Task { @MainActor [weak self] in
                completion(result)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.refreshDiagnostics()
            }
        }
    }

    func toggleIdleKeepAwake() {
        guard let powerManager = displayManager?.powerManager else { return }
        _ = powerManager.setIdleKeepAwake(!powerManager.isIdleKeepAwakeEnabled)
    }

    func importLicenseKey(_ rawKey: String) -> LicenseImportResult {
        guard let licenseManager else {
            return .rejected(.malformed("License manager unavailable."))
        }
        return licenseManager.importKey(rawKey)
    }

    func clearLicense() {
        licenseManager?.clearLicense()
    }

    private func maybeAutoPresentOnboarding() {
        let shouldShow = OnboardingPolicy.shouldAutoPresent(
            hasCompletedOrSkipped: UserDefaults.standard.bool(forKey: OnboardingPolicy.completedOrSkippedDefaultsKey),
            allPermissionsGranted: model.diagnostics.permissions.allGranted,
            hasSunDeckPrepCommand: model.diagnostics.configAudit.hasSunDeckPrepCommand,
            disableAutoEnv: ProcessInfo.processInfo.environment["SUNDECK_DISABLE_ONBOARDING_AUTO"] == "1"
        )
        if shouldShow {
            openOnboardingWindow(initialStep: .intent)
        }
    }

    func ensureInputInterceptorStarted() {
        _ = inputInterceptor?.startIfNeeded()
    }

    func retryInputInterceptor() {
        _ = inputInterceptor?.retryStart()
    }

    func ensureStandbyDisplay() {
        guard let manager = displayManager else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            manager.ensureStandbyDisplay()
        }
    }

    func createTestDisplay() {
        guard let manager = displayManager else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let request = SessionStartRequest(
                clientWidth: 2560,
                clientHeight: 1600,
                clientFPS: 60,
                hdr: false,
                appName: "MenuBarTest",
                scaleMode: .auto,
                requestId: UUID().uuidString.lowercased()
            )
            let response = manager.sessionStart(request, enableWatchdog: false)
            if case .error(let err) = response {
                Task { @MainActor [weak self] in
                    self?.model.updateServerStatus(
                        running: self?.model.ipcServerRunning ?? false,
                        socketPath: self?.model.socketPath ?? IPCServer.defaultSocketPath(),
                        error: err.error.message
                    )
                }
            }
        }
    }

    func returnToStandby() {
        guard let manager = displayManager else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = manager.sessionStop(SessionStopRequest(reason: "menu_bar_standby"))
        }
    }

    func destroyVirtualDisplay() {
        guard let manager = displayManager else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = manager.destroyVirtualDisplay(reason: "menu_bar_destroy")
        }
    }

    func openLogsFolder() {
        let dir = StructuredLogger.defaultLogDirectoryURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.logger?.info("app.signal_received", "Received termination signal \(sig).")
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

@main
struct SunDeckApp: App {
    @NSApplicationDelegateAdaptor(SunDeckAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("SunDeck", systemImage: appDelegate.model.displayState.activeDisplayId != nil ? "display.2" : "display") {
            SunDeckMenuContent(model: appDelegate.model, delegate: appDelegate)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct SunDeckMenuContent: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    var body: some View {
        Text("SunDeck Mac Companion v\(SunDeckVersion.current)")
        Divider()

        if let displayId = model.displayState.activeDisplayId,
           let w = model.displayState.logicalWidth,
           let h = model.displayState.logicalHeight {
            let hidpiLabel = model.displayState.hiDPI ? "HiDPI" : "1x"
            let fpsLabel = model.displayState.refreshRate.map { "\($0)Hz" } ?? ""
            if model.displayState.isStandby {
                Text("Virtual Display: Standby (#\(displayId))")
            } else {
                Text("Virtual Display: Streaming (#\(displayId))")
            }
            Text("Resolution: \(w)×\(h) \(hidpiLabel) \(fpsLabel)")
        } else {
            Text("Virtual Display: Inactive")
        }

        Text(model.ipcServerRunning ? "IPC Socket: Listening" : "IPC Socket: Stopped")
        Text("Power Assertion: \(model.powerState.sessionAssertionActive ? "Session Active" : (model.powerState.idleKeepAwakeEnabled ? "Idle Keep-Awake" : "Idle"))")
        Text("License: \(model.licenseState.statusSummaryText)")
        Text("Tip: Launch SunDeck before Sunshine")
        if let hint = model.displayState.sunshineRestartHint {
            Text("⚠️ \(hint)")
        }
        if let err = model.lastError {
            Text("Error: \(err)")
        }

        Divider()

        Button("Setup Wizard & Diagnostics...") {
            delegate.openOnboardingWindow(initialStep: .intent)
        }

        Button("License & Pro Activation...") {
            delegate.openLicenseWindow()
        }

        Button((model.powerState.idleKeepAwakeEnabled ? "✓ " : "   ") + "Prevent System Idle Sleep") {
            delegate.toggleIdleKeepAwake()
        }

        Divider()

        if model.displayState.activeDisplayId == nil {
            Button("Ensure Standby Display") {
                delegate.ensureStandbyDisplay()
            }
        }

        Button("Test HiDPI Switch (2560×1600)") {
            delegate.createTestDisplay()
        }

        if model.displayState.activeDisplayId != nil && !model.displayState.isStandby {
            Button("Return to Standby") {
                delegate.returnToStandby()
            }
        }

        Button("Destroy Virtual Display") {
            delegate.destroyVirtualDisplay()
        }
        .disabled(model.displayState.activeDisplayId == nil)

        Divider()

        if !model.inputState.accessibilityTrusted {
            Text("⚠️ Input Engine: Needs Accessibility Permission")
            Button("Open Accessibility Settings...") {
                delegate.openAccessibilitySettings()
            }
            Button("Retry Input Engine") {
                delegate.retryInputInterceptor()
            }
        } else if !model.inputState.tapRunning {
            Text("⚠️ Input Engine: Stopped")
            Button("Retry Input Engine") {
                delegate.retryInputInterceptor()
            }
        } else if model.inputState.isPaused {
            Text("Input Engine: Paused (\(model.inputState.activeMode.displayName))")
        } else {
            Text("Input Engine: \(model.inputState.activeMode.displayName)")
        }

        ForEach(MacKeymapMode.allCases, id: \.rawValue) { mode in
            let lockedByStrictGate = (mode == .uuOffice && !model.licenseState.entitlements.uuOfficeKeymap)
            Button((model.inputState.activeMode == mode ? "✓ " : "   ") + mode.displayName + (lockedByStrictGate ? " (Pro)" : "")) {
                delegate.setKeymapMode(mode)
            }
            .disabled(lockedByStrictGate)
        }

        Text("   Switch Mode: Ctrl+Alt+K")

        Button((model.inputState.isPaused ? "✓ " : "   ") + "Pause Keymap (Ctrl+Alt+P)") {
            delegate.togglePauseInput()
        }

        Button((model.inputState.terminalBypassEnabled ? "✓ " : "   ") + "Terminal Auto-Bypass") {
            delegate.toggleTerminalBypass()
        }

        Button((model.inputState.cursorGuardEnabled ? "✓ " : "   ") + "Remote Cursor Guard") {
            delegate.toggleCursorGuard()
        }

        Divider()

        if let portErr = model.syncState.portConflictError {
            Text("⚠️ Sync Server: \(portErr)")
            Button("Switch Sync Port to \(SyncProtocolConstants.fallbackPort)") {
                delegate.changeSyncPort(SyncProtocolConstants.fallbackPort)
            }
        } else if model.syncState.isListening {
            Text("Sync Server: [::]:\(model.syncState.listenPort) (\(model.syncState.connectedClientCount) online)")
        } else {
            Text("Sync Server: Stopped")
        }

        Button("Pair New Device (PIN / QR)...") {
            delegate.openPairingWindow()
        }

        Button((model.syncState.clipboardSyncEnabled ? "✓ " : "   ") + "Clipboard Sync (Text & Image)") {
            delegate.toggleClipboardSync()
        }

        Button("Open SunDeckInbox") {
            delegate.openInboxFolder()
        }

        let fileDownloadLocked = !model.licenseState.entitlements.fileDownload
        Button("发送文件到 Windows..." + (fileDownloadLocked ? " (Pro)" : "")) {
            delegate.chooseAndSendFilesToWindows()
        }
        .disabled(model.syncState.connectedClientCount == 0 || fileDownloadLocked)

        Button((model.fileDropDockEnabled ? "✓ " : "   ") + "显示文件发送悬浮坞") {
            delegate.toggleFileDropDock()
        }

        if !model.syncState.outgoingFiles.isEmpty {
            Menu("最近发送文件 (\(model.syncState.outgoingFiles.count))") {
                ForEach(model.syncState.outgoingFiles.prefix(5)) { record in
                    let pct = Int((record.progressFraction * 100).rounded())
                    if record.phase == .offered || record.phase == .streaming || record.phase == .hashing {
                        Button("取消: \(record.fileName) (\(pct)%)") {
                            delegate.cancelOutgoingTransfer(transferId: record.id)
                        }
                    } else {
                        Text("\(record.fileName) · \(record.phase.rawValue)")
                    }
                }
            }
        }

        if !model.syncState.recentFiles.isEmpty {
            Menu("Recent Received Files (\(model.syncState.recentFiles.count))") {
                ForEach(model.syncState.recentFiles.prefix(5)) { record in
                    Button("\(record.savedName) (\(ByteCountFormatter.string(fromByteCount: Int64(record.sizeBytes), countStyle: .file)))") {
                        delegate.revealReceivedFile(record)
                    }
                }
            }
        }

        Divider()

        Button("Open Logs Folder") {
            delegate.openLogsFolder()
        }

        Button("Quit SunDeck") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
