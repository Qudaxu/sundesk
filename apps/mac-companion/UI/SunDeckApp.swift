import AppKit
import Darwin
import ServiceManagement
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
    @Published var controllerUpdateNeeded = false
    @Published var appearancePreference: SunDeckAppearancePreference = SunDeckAppearancePreference.load()
    @Published var languagePreference: SunDeckLanguagePreference = SunDeckLanguagePreference.load()
    @Published var launchAtLoginEnabled: Bool = (SMAppService.mainApp.status == .enabled)
    @Published private(set) var onboardingCompleted: Bool = UserDefaults.standard.bool(forKey: OnboardingPolicy.completedOrSkippedDefaultsKey)

    fileprivate func updateDisplayState(_ state: VirtualDisplayStateSnapshot) {
        guard displayState != state else { return }
        displayState = state
    }

    fileprivate func updateInputState(_ state: MacInputStateSnapshot) {
        guard inputState != state else { return }
        inputState = state
    }

    fileprivate func updateSyncState(_ state: SyncServerSnapshot) {
        guard syncState != state else { return }
        syncState = state
    }

    fileprivate func updatePowerState(_ state: PowerAssertionSnapshot) {
        guard powerState != state else { return }
        powerState = state
    }

    fileprivate func updateLicenseState(_ state: LicenseStatusSnapshot) {
        guard licenseState != state else { return }
        licenseState = state
    }

    fileprivate func updateDiagnostics(_ report: FullSystemDiagnosticsReport) {
        // Ignore checkedAt timestamp so unchanged polling ticks never emit objectWillChange
        // and never tear down an open macOS MenuBarExtra submenu.
        let unchanged = diagnostics.permissions == report.permissions
            && diagnostics.sunshine == report.sunshine
            && diagnostics.network == report.network
            && diagnostics.configAudit == report.configAudit
        guard !unchanged else { return }
        diagnostics = report
    }

    fileprivate func updateOnboardingCompleted(_ completed: Bool) {
        guard onboardingCompleted != completed else { return }
        onboardingCompleted = completed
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
    private let hostHelpWindow = HostHelpWindow()
    private let remoteHotkeyHUD = RemoteHotkeyHUD()
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var quickPinWindowController: SunshinePinApprovalWindowController?
    private var fileDropDockController: MacFileDropDockController?
    private var signalSources: [DispatchSourceSignal] = []
    private var trialCheckTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var hadActiveVirtualDisplay = false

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
        model.appearancePreference.saveAndApply()

        let logURL = StructuredLogger.defaultLogFileURL(fileName: "companion.log")
        let logger = StructuredLogger(logFileURL: logURL, component: "mac-companion")
        let licenseMgr = LicenseManager(logger: logger)
        let sunshineMgr = SunshineConfigManager(cliExecutablePath: currentBundleCLIPath, logger: logger)
        let powerMgr = PowerAssertionManager(logger: logger)
        let manager = VirtualDisplayManager(
            powerManager: powerMgr,
            virtualDisplayCreationAllowed: { [weak licenseMgr] in
                licenseMgr?.currentSnapshot().entitlements.virtualDisplayEnabled ?? true
            },
            dynamicHiDPIAllowed: { [weak licenseMgr] in
                licenseMgr?.currentSnapshot().entitlements.dynamicHiDPI ?? true
            },
            logger: logger
        )
        let initialLicense = licenseMgr.currentSnapshot()
        let interceptor = MacInputInterceptor(
            logger: logger,
            uuOfficeAllowed: initialLicense.entitlements.uuOfficeKeymap
        )
        let socketPath = IPCServer.defaultSocketPath()

        model.updateLicenseState(initialLicense)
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
                self.inputInterceptor?.setTrialSuspended(!state.entitlements.keymapEnabled)
                self.fileDropDockController?.update(syncState: self.model.syncState, licenseState: state)

                // A running stream retains its display and session power assertion at expiry.
                if state.entitlements.virtualDisplayEnabled,
                   let mgr = self.displayManager, mgr.persistentStandby,
                   mgr.currentState().activeDisplayId == nil {
                    DispatchQueue.global(qos: .userInitiated).async {
                        mgr.ensureStandbyDisplay()
                    }
                }
                self.syncServer?.broadcastHostState(reason: .licenseChanged)

            }
        }

        interceptor.onRemoteHotkey = { [weak self, weak manager] hotkey in
            guard let display = manager?.currentState(), !display.isStandby,
                  let displayId = display.activeDisplayId else { return }
            Task { @MainActor [weak self, weak manager] in
                guard let self, let currentDisplay = manager?.currentState(),
                      currentDisplay.activeDisplayId == displayId,
                      !currentDisplay.isStandby else { return }
                self.remoteHotkeyHUD.show(
                    hotkey, displayId: displayId, language: self.model.languagePreference.resolve()
                )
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
                let hasActiveVirtualDisplay = (snapshot.activeDisplayId != nil && !snapshot.isStandby)
                if self.hadActiveVirtualDisplay && !hasActiveVirtualDisplay {
                    self.inputInterceptor?.flushSyntheticKeys(reason: "session_ended")
                }
                if !hasActiveVirtualDisplay || snapshot.activeDisplayId != self.model.displayState.activeDisplayId {
                    self.remoteHotkeyHUD.dismiss()
                }
                self.hadActiveVirtualDisplay = hasActiveVirtualDisplay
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
        self.settingsWindowController = SettingsWindowController()
        self.onboardingWindowController = OnboardingWindowController()
        self.quickPinWindowController = SunshinePinApprovalWindowController()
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

        if initialLicense.entitlements.keymapEnabled {
            _ = interceptor.start()
        } else {
            interceptor.setTrialSuspended(true)
        }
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

        if manager.persistentStandby && initialLicense.entitlements.virtualDisplayEnabled {
            DispatchQueue.global(qos: .userInitiated).async {
                manager.ensureStandbyDisplay()
            }
        }

        installSignalHandlers()
        installTrialReevaluationObservers()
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
        trialCheckTimer?.cancel()
        trialCheckTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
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
                licenseManager: licenseManager,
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
            sync.onGenerationMismatch = { [weak self] in
                Task { @MainActor [weak self] in self?.model.controllerUpdateNeeded = true }
            }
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

    func openHostHelp(_ topic: HostHelpTopic) {
        hostHelpWindow.show(topic, model: model)
    }

    func openSettingsWindow(tab: SettingsTab = .general) {
        settingsWindowController?.show(model: model, delegate: self, tab: tab)
    }

    func openPairingWindow() {
        openSettingsWindow(tab: .pairing)
    }

    func openQuickPinApprovalWindow() {
        quickPinWindowController?.show(model: model, delegate: self)
    }

    func setAppearancePreference(_ preference: SunDeckAppearancePreference) {
        model.appearancePreference = preference
        preference.saveAndApply()
    }

    func setLanguagePreference(_ preference: SunDeckLanguagePreference) {
        preference.save()
        model.languagePreference = preference
        let resolved = preference.resolve()
        settingsWindowController?.updateTitle(language: resolved)
        onboardingWindowController?.updateTitle(language: resolved)
        quickPinWindowController?.updateTitle(language: resolved)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            model.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        } catch {
            logger?.warn("app.launch_at_login_failed", "Failed to update launch at login: \(error.localizedDescription)")
            model.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        }
    }

    func setDisplayScaleMode(_ mode: ScaleMode) {
        guard let manager = displayManager else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = manager.applyScaleMode(mode)
        }
    }

    func refreshPairingPin() {
        _ = syncServer?.refreshPairingPin()
    }

    func refreshSyncState() {
        guard let syncServer else { return }
        let snap = syncServer.currentSnapshot()
        model.updateSyncState(snap)
        fileDropDockController?.update(syncState: snap, licenseState: model.licenseState)
    }

    func reclaimRemoteData() {
        syncServer?.reclaimRemoteData()
    }

    func resumeRemoteData() {
        syncServer?.resumeRemoteData()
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

    func sharedFolderStatus() -> SharedFolderStatus? {
        syncServer?.sharedFolderStatus()
    }

    func selectSharedFolder(_ folder: URL?) throws {
        guard let syncServer else { throw CocoaError(.fileWriteUnknown) }
        try syncServer.setSharedFolder(folder, allowedClientIds: [])
    }

    func setSharedFolderGrants(_ ids: Set<String>) throws {
        guard let syncServer else { throw CocoaError(.fileWriteUnknown) }
        try syncServer.setSharedFolderGrants(ids)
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
        panel.title = SunDeckL10n.t(
            "Choose Files to Send to Windows",
            zh: "选择要发送到 Windows 的文件",
            language: model.languagePreference.resolve()
        )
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

    func openOnboardingWindow(initialStep: OnboardingStep? = nil) {
        onboardingWindowController?.show(
            model: model, delegate: self, initialStep: initialStep ?? OnboardingWindowController.savedStep()
        )
    }

    func openLicenseWindow() {
        openSettingsWindow(tab: .license)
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
        model.updateOnboardingCompleted(true)
        logger?.info("onboarding.completed", "User completed onboarding wizard.")
    }

    func skipOnboarding() {
        UserDefaults.standard.set(true, forKey: OnboardingPolicy.completedOrSkippedDefaultsKey)
        model.updateOnboardingCompleted(true)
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
            openOnboardingWindow()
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

    private func installTrialReevaluationObservers() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 3600, repeating: 3600)
        timer.setEventHandler { [weak self] in
            self?.licenseManager?.reevaluate()
        }
        timer.resume()
        trialCheckTimer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.licenseManager?.reevaluate()
            }
        }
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
            SunDeckMenuBarView(model: appDelegate.model, delegate: appDelegate)
        }
        .menuBarExtraStyle(.menu)
    }
}
