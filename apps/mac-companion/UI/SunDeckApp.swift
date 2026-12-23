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
    @Published private(set) var sunshineSyncState: SunshineCoordinationSnapshot = .initial
    @Published private(set) var diagnostics: FullSystemDiagnosticsReport = SystemDiagnostics.collectFullReport()
    @Published private(set) var ipcServerRunning = false
    @Published private(set) var socketPath: String = IPCServer.defaultSocketPath()
    @Published private(set) var lastError: String?
    @Published var controllerUpdateNeeded = false
    @Published var appearancePreference: SunDeckAppearancePreference = SunDeckAppearancePreference.load()
    @Published var languagePreference: SunDeckLanguagePreference = SunDeckLanguagePreference.load()
    @Published var allowAutoRestartWhenStreamUnknown: Bool = SunDeckMacPreferences.allowAutoRestartWhenStreamUnknown()
    @Published var localCursorSyncEnabled: Bool = SunDeckMacPreferences.localCursorSyncEnabled()
    @Published var localCursorRecoveryNeeded: Bool = false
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

    fileprivate func updateSunshineSyncState(_ state: SunshineCoordinationSnapshot) {
        guard sunshineSyncState != state else { return }
        sunshineSyncState = state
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
    private var localCursorController: LocalCursorHostController?
    private var ipcServer: IPCServer?
    private var syncServer: SyncServer?
    private var licenseManager: LicenseManager?
    private var sunshineConfigManager: SunshineConfigManager?
    private(set) var endpointResolver: SunshineEndpointResolving?
    private(set) var sunshineCoordinator: SunshineLifecycleCoordinator?
    private final class ListeningPortBox: @unchecked Sendable {
        private let lock = NSLock()
        private var port: UInt16 = SyncProtocolConstants.defaultPort
        func get() -> UInt16 { lock.lock(); defer { lock.unlock() }; return port }
        func set(_ newPort: UInt16) { lock.lock(); defer { lock.unlock() }; port = newPort }
    }
    private let syncPortBox = ListeningPortBox()
    private(set) var dependencyInstaller = DependencyInstaller()
    private(set) var sunshineAPIClient = SunshineAPIClient()
    private let hostHelpWindow = HostHelpWindow()
    private let remoteHotkeyHUD = RemoteHotkeyHUD()
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var quickPinWindowController: SunshinePinApprovalWindowController?
    private var signalSources: [DispatchSourceSignal] = []
    private var trialCheckTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?
    private var hadActiveVirtualDisplay = false
    private var lastVirtualDisplaySessionEpoch: UInt64 = 0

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
        let portBox = self.syncPortBox
        let resolver = DefaultSunshineEndpointResolver(
            defaultConfigURL: sunshineMgr.configURL,
            syncServerPortProvider: {
                portBox.get()
            }
        )
        let apiClient = SunshineAPIClient(
            logger: logger,
            endpointResolver: resolver,
            processDiscoveryProvider: {
                let port = sunshineMgr.auditCurrentConfig().configuredPort
                let expectedWeb: UInt16? = port.flatMap { (1...65534).contains($0) ? UInt16($0 + 1) : nil } ?? DefaultSunshineEndpointResolver.defaultWebPort
                return SystemDiagnostics.discoverSunshineProcesses(expectedWebPort: expectedWeb)
            }
        )
        let watchdog = SunshineWatchdog(
            provider: DefaultSunshineStatusProvider(logger: logger, endpointResolver: resolver),
            logger: logger
        )
        let powerMgr = PowerAssertionManager(logger: logger)
        let manager = VirtualDisplayManager(
            watchdog: watchdog,
            powerManager: powerMgr,
            virtualDisplayCreationAllowed: { [weak licenseMgr] in
                licenseMgr?.currentSnapshot().entitlements.virtualDisplayEnabled ?? true
            },
            dynamicHiDPIAllowed: { [weak licenseMgr] in
                licenseMgr?.currentSnapshot().entitlements.dynamicHiDPI ?? true
            },
            logger: logger
        )
        let coordinator = SunshineLifecycleCoordinator(
            displayManager: manager,
            actions: DefaultSunshineLifecycleActions(
                apiClient: apiClient,
                configManager: sunshineMgr,
                endpointResolver: resolver
            ),
            logger: logger
        )
        coordinator.onSnapshotChange = { [weak self] snap in
            Task { @MainActor [weak self] in
                self?.model.updateSunshineSyncState(snap)
            }
        }
        model.updateSunshineSyncState(coordinator.currentSnapshot())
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
                if !state.entitlements.keymapEnabled {
                    self.localCursorController?.handleContextInvalidated(reason: .licenseExpired)
                }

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
                if (self.hadActiveVirtualDisplay && !hasActiveVirtualDisplay) ||
                    (self.hadActiveVirtualDisplay && snapshot.sessionEpoch != self.lastVirtualDisplaySessionEpoch) {
                    self.inputInterceptor?.flushSyntheticKeys(reason: "session_ended")
                    self.syncServer?.retireCursorAuthorityForEndedDisplaySession()
                    self.localCursorController?.handleContextInvalidated(reason: .sessionEnded)
                }
                if !hasActiveVirtualDisplay || snapshot.activeDisplayId != self.model.displayState.activeDisplayId {
                    self.remoteHotkeyHUD.dismiss()
                }
                self.hadActiveVirtualDisplay = hasActiveVirtualDisplay
                self.lastVirtualDisplaySessionEpoch = snapshot.sessionEpoch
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
        self.endpointResolver = resolver
        self.sunshineCoordinator = coordinator
        self.dependencyInstaller = DependencyInstaller(logger: logger)
        self.sunshineAPIClient = apiClient
        self.settingsWindowController = SettingsWindowController()
        self.onboardingWindowController = OnboardingWindowController()
        self.quickPinWindowController = SunshinePinApprovalWindowController()

        let cursorController = LocalCursorHostController(
            enabled: SunDeckMacPreferences.localCursorSyncEnabled(),
            logger: logger
        )
        cursorController.setCursorGuardSuppressed = { [weak interceptor] suppressed in
            interceptor?.setCursorGuardSuppressedForLocalCursor(suppressed)
        }
        cursorController.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.model.localCursorRecoveryNeeded = state.recoveryNeededOnLaunch
            }
        }
        interceptor.onPhysicalInputObserved = { [weak cursorController] in
            cursorController?.handlePhysicalInput()
        }
        interceptor.onSunshineMouseActivity = { [weak cursorController] _ in
            cursorController?.handleSunshineActivity()
        }
        interceptor.onSunshineKeyActivity = { [weak cursorController] in
            cursorController?.handleSunshineActivity()
        }
        cursorController.recoverFromCrashFlagIfNeeded()
        self.localCursorController = cursorController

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

        if coordinator.isDisabledForTesting {
            if manager.persistentStandby && initialLicense.entitlements.virtualDisplayEnabled {
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = manager.ensureStandbyDisplay()
                }
            }
        } else {
            coordinator.handleAppLaunched()
            coordinator.startPeriodicChecks(intervalSeconds: 30.0)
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
        sunshineCoordinator?.stop()
        localCursorController?.shutdown()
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
            sync.allowSingleActiveCompanionControl = true
            if let cursorController = self.localCursorController {
                cursorController.contextProvider = { [weak sync, weak manager, weak interceptor] clientId, sessionId in
                    let disp = manager?.currentState()
                    let inputSnap = interceptor?.currentSnapshot()
                    let isRealActive = (disp?.activeDisplayId != nil && disp?.isStandby == false)
                    let isTest = (disp?.sessionOrigin == .localMenuTest)
                    let scale: Double = (disp?.hiDPI == true) ? 2.0 : 1.0
                    let binding = sync?.confirmedControlBinding(clientId: clientId, sessionId: sessionId)
                    return LocalCursorHostController.SessionContext(
                        hasRealActiveVirtualDisplay: isRealActive,
                        isTestSession: isTest,
                        sessionEpoch: Int(disp?.sessionEpoch ?? 0),
                        backingScale: scale,
                        controlBinding: binding,
                        inputEngineReady: inputSnap?.tapRunning ?? false,
                        accessibilityGranted: inputSnap?.accessibilityTrusted ?? false
                    )
                }
                cursorController.sendMessage = { [weak sync] message, connId in
                    sync?.sendCursorMessage(message, to: connId)
                }
                sync.onCursorInboundMessage = { [weak cursorController] msg, connId, clientId in
                    cursorController?.handleInbound(msg, cursorConnectionId: connId, clientId: clientId)
                }
                sync.onCursorChannelDisconnected = { [weak cursorController] connId, reason in
                    cursorController?.handleCursorChannelDisconnected(connectionId: connId, reason: reason)
                }
                sync.onCursorContextInvalidated = { [weak cursorController] reason in
                    cursorController?.handleContextInvalidated(reason: reason)
                }
                sync.onCursorControlConnectionClosed = { [weak cursorController] connId, reason in
                    cursorController?.handleControlConnectionClosed(connectionId: connId, reason: reason)
                }
            }
            sync.onGenerationMismatch = { [weak self] in
                Task { @MainActor [weak self] in self?.model.controllerUpdateNeeded = true }
            }
            sync.onSnapshotChange = { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.model.updateSyncState(snapshot)
                }
            }
            self.syncServer = sync
            try sync.start()
            let initialSnap = sync.currentSnapshot()
            syncPortBox.set(initialSnap.listenPort)
            model.updateSyncState(initialSnap)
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
            let snap = syncServer.currentSnapshot()
            syncPortBox.set(snap.listenPort)
            model.updateSyncState(snap)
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

    func setLocalCursorSyncEnabled(_ enabled: Bool) {
        SunDeckMacPreferences.setLocalCursorSyncEnabled(enabled)
        model.localCursorSyncEnabled = enabled
        localCursorController?.setEnabled(enabled)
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

    func setAllowAutoRestartWhenStreamUnknown(_ enabled: Bool) {
        SunDeckMacPreferences.setAllowAutoRestartWhenStreamUnknown(enabled)
        model.allowAutoRestartWhenStreamUnknown = enabled
    }

    func requestManualSunshineRestart(forceEvenIfAligned: Bool = false) {
        guard let coordinator = sunshineCoordinator else { return }
        Task { @MainActor [weak self] in
            await coordinator.requestManualRestart(forceEvenIfAligned: forceEvenIfAligned)
            self?.refreshDiagnostics()
        }
    }

    func recheckSunshineSync() {
        guard let coordinator = sunshineCoordinator else { return }
        Task { @MainActor [weak self] in
            await coordinator.recheckNow(allowAutoRestart: false, performAuthProbeOnUnverified: true)
            self?.refreshDiagnostics()
        }
    }

    func retryCreateStandbyDisplay() {
        guard let coordinator = sunshineCoordinator else {
            ensureStandbyDisplay()
            return
        }
        Task { @MainActor [weak self] in
            _ = await coordinator.retryCreateStandbyDisplay()
            self?.refreshDiagnostics()
        }
    }

    func resetVirtualDisplayAndSyncSunshine() {
        guard let coordinator = sunshineCoordinator else {
            destroyVirtualDisplay()
            return
        }
        Task { @MainActor [weak self] in
            _ = await coordinator.resetVirtualDisplayAndSyncSunshine()
            self?.refreshDiagnostics()
        }
    }

    func launchSunshineManually() {
        guard let coordinator = sunshineCoordinator else { return }
        Task { @MainActor [weak self] in
            let ok = await coordinator.launchSunshineManually()
            if !ok {
                self?.logger?.warn("sunshine_sync.manual_launch_failed", "Manual Sunshine launch did not succeed.")
            }
            self?.refreshDiagnostics()
        }
    }

    func restartSunshineViaAPI(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        guard let coordinator = sunshineCoordinator else {
            completion(.failure(NSError(
                domain: "com.sundeck.sunshine",
                code: 503,
                userInfo: [NSLocalizedDescriptionKey: "Coordinator unavailable."]
            )))
            return
        }
        Task { @MainActor [weak self] in
            await coordinator.requestManualRestart(forceEvenIfAligned: true)
            let snap = coordinator.currentSnapshot()
            self?.refreshDiagnostics()
            switch snap.operationState {
            case .idle:
                completion(.success(()))
            case .restartUnverified(_, let code):
                completion(.failure(NSError(
                    domain: "com.sundeck.sunshine",
                    code: 504,
                    userInfo: [NSLocalizedDescriptionKey: "Sunshine restart unverified (\(code))."]
                )))
            case .restartFailed(_, let code, _):
                completion(.failure(NSError(
                    domain: "com.sundeck.sunshine",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: "Sunshine restart failed (\(code))."]
                )))
            case .restarting:
                completion(.success(()))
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
            let response = manager.sessionStart(request, enableWatchdog: false, origin: .localMenuTest)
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
                self?.sunshineCoordinator?.handleSystemWake()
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
struct SunDeckAppEntry {
    static func main() {
        let args = CommandLine.arguments
        if args.count >= 4,
           args[1] == "--cursor-recovery-watchdog",
           let parentPid = pid_t(args[2]),
           parentPid > 1 {
            exit(ProcessCursorCrashWatchdog.runWatchdogLoop(parentPid: parentPid, flagPath: args[3]))
        }
        SunDeckApp.main()
    }
}

struct SunDeckApp: App {
    @NSApplicationDelegateAdaptor(SunDeckAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("SunDeck", systemImage: appDelegate.model.displayState.activeDisplayId != nil ? "display.2" : "display") {
            SunDeckMenuBarView(model: appDelegate.model, delegate: appDelegate)
        }
        .menuBarExtraStyle(.menu)
    }
}
