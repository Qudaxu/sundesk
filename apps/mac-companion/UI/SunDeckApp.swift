import AppKit
import Darwin
import SunDeckCore
import SwiftUI

@MainActor
final class SunDeckCompanionModel: ObservableObject {
    @Published private(set) var displayState: VirtualDisplayStateSnapshot = .inactive
    @Published private(set) var ipcServerRunning = false
    @Published private(set) var socketPath: String = IPCServer.defaultSocketPath()
    @Published private(set) var lastError: String?

    fileprivate func updateDisplayState(_ state: VirtualDisplayStateSnapshot) {
        displayState = state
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
    private var ipcServer: IPCServer?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let logURL = StructuredLogger.defaultLogFileURL(fileName: "companion.log")
        let logger = StructuredLogger(logFileURL: logURL, component: "mac-companion")
        let manager = VirtualDisplayManager(logger: logger)
        let socketPath = IPCServer.defaultSocketPath()

        manager.onStateChange = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.model.updateDisplayState(snapshot)
            }
        }

        let server = IPCServer(socketPath: socketPath, logger: logger) { request in
            manager.handleIPCRequest(request)
        }

        self.logger = logger
        self.displayManager = manager
        self.ipcServer = server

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
        ipcServer?.stop()
        displayManager?.shutdown()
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

        Button("Open Logs Folder") {
            delegate.openLogsFolder()
        }

        Button("Quit SunDeck") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
