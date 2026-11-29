import AppKit
import Darwin
import SunDeckCore
import SwiftUI

@MainActor
final class SunDeckCompanionModel: ObservableObject {
    @Published private(set) var displayState: VirtualDisplayStateSnapshot = .inactive
    @Published private(set) var inputState: MacInputStateSnapshot = MacInputStateSnapshot()
    @Published private(set) var syncState: SyncServerSnapshot = SyncServerSnapshot()
    @Published private(set) var ipcServerRunning = false
    @Published private(set) var socketPath: String = IPCServer.defaultSocketPath()
    @Published private(set) var lastError: String?

    fileprivate func updateDisplayState(_ state: VirtualDisplayStateSnapshot) {
        displayState = state
    }

    fileprivate func updateInputState(_ state: MacInputStateSnapshot) {
        inputState = state
    }

    fileprivate func updateSyncState(_ state: SyncServerSnapshot) {
        syncState = state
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
    private var pairingWindowController: PairingWindowController?
    private var signalSources: [DispatchSourceSignal] = []
    private var wasStreamingSession = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let logURL = StructuredLogger.defaultLogFileURL(fileName: "companion.log")
        let logger = StructuredLogger(logFileURL: logURL, component: "mac-companion")
        let manager = VirtualDisplayManager(logger: logger)
        let interceptor = MacInputInterceptor(logger: logger)
        let socketPath = IPCServer.defaultSocketPath()

        interceptor.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.model.updateInputState(state)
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
            }
        }

        let server = IPCServer(socketPath: socketPath, logger: logger) { request in
            manager.handleIPCRequest(request)
        }

        self.logger = logger
        self.displayManager = manager
        self.inputInterceptor = interceptor
        self.ipcServer = server
        self.pairingWindowController = PairingWindowController()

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

        startSyncServer(manager: manager, logger: logger)

        if manager.persistentStandby {
            DispatchQueue.global(qos: .userInitiated).async {
                manager.ensureStandbyDisplay()
            }
        }

        installSignalHandlers()
        logger.info("app.launched", "SunDeck Mac Companion launched.", fields: [
            "version": .string(SunDeckVersion.current),
            "socket_path": .string(socketPath),
            "persistent_standby": .bool(manager.persistentStandby)
        ])
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger?.info("app.terminating", "SunDeck Mac Companion shutting down gracefully.")
        syncServer?.stop()
        inputInterceptor?.stop()
        ipcServer?.stop()
        displayManager?.shutdown()
    }

    private func startSyncServer(manager: VirtualDisplayManager, logger: StructuredLogger) {
        let statusProvider = SyncDisplayStatusProvider(
            virtualDisplayActive: { [weak manager] in
                manager?.currentState().activeDisplayId != nil
            },
            activeDisplayId: { [weak manager] in
                manager?.currentState().activeDisplayId.map { Int($0) }
            }
        )

        do {
            let sync = try SyncServer(displayStatusProvider: statusProvider, logger: logger)
            sync.onSnapshotChange = { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    self?.model.updateSyncState(snapshot)
                }
            }
            self.syncServer = sync
            try sync.start()
            model.updateSyncState(sync.currentSnapshot())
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
        SunshineProcessTracker.openAccessibilitySettings()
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
        Text("Tip: Launch SunDeck before Sunshine")
        if let hint = model.displayState.sunshineRestartHint {
            Text("⚠️ \(hint)")
        }
        if let err = model.lastError {
            Text("Error: \(err)")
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
            Button((model.inputState.activeMode == mode ? "✓ " : "   ") + mode.displayName) {
                delegate.setKeymapMode(mode)
            }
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
