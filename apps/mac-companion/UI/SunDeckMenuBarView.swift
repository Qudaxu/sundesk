import AppKit
import SunDeckCore
import SwiftUI

struct SunDeckMenuBarView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    private var hostDisplayName: String {
        Host.current().localizedName ?? "Mac"
    }

    private var hasConnectedClient: Bool {
        model.syncState.connectedClientCount > 0
    }

    private var fileSendLocked: Bool {
        !model.licenseState.entitlements.fileDownload
    }

    private var statusHeaderText: String {
        if model.licenseState.trialState.isExpired {
            return t("\(hostDisplayName) · Trial Ended", zh: "\(hostDisplayName) · 试用已到期")
        }
        if model.syncState.portConflictError != nil {
            return t("\(hostDisplayName) · Port Conflict", zh: "\(hostDisplayName) · 端口冲突")
        }
        if hasConnectedClient {
            let n = model.syncState.connectedClientCount
            return t(
                "\(hostDisplayName) · \(n) Companion\(n == 1 ? "" : "s") Connected",
                zh: "\(hostDisplayName) · 已连接 \(n) 台伴侣"
            )
        }
        return model.syncState.isListening
            ? t("\(hostDisplayName) · Ready", zh: "\(hostDisplayName) · 等待连接")
            : t("\(hostDisplayName) · Service Offline", zh: "\(hostDisplayName) · 服务未就绪")
    }

    private var virtualDisplayStatusText: String {
        VirtualDisplayStatusFormatter.menuBarStatusLine(for: model.displayState, language: lang)
    }

    private var keymapMenuTitle: String {
        if model.inputState.isPaused {
            return t("Keymap: Paused", zh: "键位模式：已暂停")
        }
        switch model.inputState.activeMode {
        case .uuOffice:
            return t("Keymap: Windows Shortcuts (Ctrl ↔ ⌘)", zh: "键位模式：Windows 办公快捷键 (Ctrl ↔ ⌘)")
        case .macPhysical:
            return t("Keymap: Mac Physical Layout", zh: "键位模式：Mac 键盘手感")
        case .bypass:
            return t("Keymap: Direct Passthrough", zh: "键位模式：原始直通")
        }
    }

    private var activeOutgoingTransfers: [OutgoingFileTransferRecord] {
        model.syncState.outgoingFiles.filter {
            $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
        }
    }

    private var onboardingMenuTitle: String {
        if !model.diagnostics.permissions.allGranted {
            return t("Setup Wizard (Permissions Needed)…", zh: "配置向导（待开启权限）…")
        }
        if !model.diagnostics.configAudit.hasSunDeckPrepCommand {
            return t("Setup Wizard (Display Setup Needed)…", zh: "配置向导（待配置画面）…")
        }
        if model.onboardingCompleted {
            return t("Setup Wizard (Ready)…", zh: "配置向导（已就绪）…")
        }
        return t("Setup Wizard…", zh: "配置向导（未完成）…")
    }

    var body: some View {
        // Status header + real-time Virtual Display spec line (no polling flicker; updates only on state change)
        Text(statusHeaderText)
        Text(virtualDisplayStatusText)
        if model.syncState.remoteDataPaused {
            Text(t("Remote data paused. Check the video in Moonlight.", zh: "远程数据已暂停。请在 Moonlight 中核对画面。"))
            Button(t("Resume Remote Data", zh: "恢复远程数据")) {
                delegate.resumeRemoteData()
            }
        } else {
            if model.displayState.activeDisplayId != nil && !model.displayState.isStandby {
                Text(t("Viewer unverified. Check Moonlight.", zh: "观看者待确认。请检查 Moonlight。"))
            }
            if model.syncState.isListening {
                Button(t("Reclaim Mac", zh: "本机收回")) {
                    delegate.reclaimRemoteData()
                }
            }
        }
        if model.controllerUpdateNeeded {
            Button(t("Update the Windows companion · Dismiss", zh: "请更新 Windows 控制伴侣 · 知道了")) {
                model.controllerUpdateNeeded = false
            }
        }

        if !model.diagnostics.permissions.allGranted {
            Button(t("Grant macOS Permissions…", zh: "需要开启系统权限…")) {
                delegate.openOnboardingWindow(initialStep: .permissions)
            }
        }

        if case .reminder(let daysRemaining, _) = model.licenseState.trialState {
            Button(t(
                "Trial: \(daysRemaining)d left · Unlock Lifetime ($19 Early Bird)…",
                zh: "试用剩余 \(daysRemaining) 天 · $19 早鸟买断解锁…"
            )) {
                delegate.openSettingsWindow(tab: .license)
            }
        } else if model.licenseState.trialState.isExpired {
            Button(t(
                "7-Day Trial Ended · Unlock Lifetime ($19 Early Bird)…",
                zh: "7 天试用已到期 · 激活永久授权…"
            )) {
                delegate.openSettingsWindow(tab: .license)
            }
            if model.diagnostics.configAudit.backupExists {
                Button(t(
                    "Restore Original Sunshine Config (sunshine.conf.bak)",
                    zh: "一键还原 Sunshine 原配置 (sunshine.conf.bak)"
                )) {
                    try? delegate.restoreSunshineBackup()
                }
            }
        }

        Divider()

        // Quick 4-digit Moonlight PIN approval (zero Sunshine WebUI)
        Button(t("Approve Moonlight 4-Digit PIN…", zh: "审批 Moonlight 4 位配对码…")) {
            delegate.openQuickPinApprovalWindow()
        }

        // Send files to Windows companion
        Button(fileSendLocked
               ? t("Send Files to Windows… (Activation Required)", zh: "发送文件到 Windows…（需激活）")
               : t("Send Files to Windows…", zh: "发送文件到 Windows…")) {
            if fileSendLocked {
                delegate.openSettingsWindow(tab: .license)
            } else {
                delegate.chooseAndSendFilesToWindows()
            }
        }
        .disabled(model.syncState.remoteDataPaused || (!hasConnectedClient && !fileSendLocked))

        // Recent transfers & inbox folder
        Menu(t("Recent Transfers", zh: "最近互传")) {
            if !activeOutgoingTransfers.isEmpty {
                ForEach(activeOutgoingTransfers.prefix(3)) { record in
                    let pct = Int((record.progressFraction * 100).rounded())
                    Button(t("Cancel: \(record.fileName) (\(pct)%)", zh: "取消发送：\(record.fileName) (\(pct)%)")) {
                        delegate.cancelOutgoingTransfer(transferId: record.id)
                    }
                }
                Divider()
            }

            if !model.syncState.recentFiles.isEmpty {
                ForEach(model.syncState.recentFiles.prefix(5)) { record in
                    let sizeText = ByteCountFormatter.string(fromByteCount: Int64(record.sizeBytes), countStyle: .file)
                    Button("↓ \(record.savedName) (\(sizeText))") {
                        delegate.revealReceivedFile(record)
                    }
                }
                Divider()
            }

            if !model.syncState.outgoingFiles.isEmpty {
                ForEach(model.syncState.outgoingFiles.prefix(3)) { record in
                    if record.phase == .completed {
                        Text(t("↑ \(record.fileName) · Sent", zh: "↑ \(record.fileName) · 已发送"))
                    }
                }
                Divider()
            }

            if activeOutgoingTransfers.isEmpty && model.syncState.recentFiles.isEmpty && model.syncState.outgoingFiles.isEmpty {
                Text(t("No recent transfers", zh: "暂无最近互传记录"))
                Divider()
            }

            Button(t("Open Inbox Folder", zh: "打开接收文件夹")) {
                delegate.openInboxFolder()
            }
        }

        Divider()

        // Keymap & Input
        Menu(keymapMenuTitle) {
            keymapModeButton(
                t("Windows Shortcuts (Ctrl ↔ ⌘)", zh: "Windows 办公快捷键 (Ctrl ↔ ⌘)"),
                mode: .uuOffice
            )
            keymapModeButton(
                t("Mac Physical Layout", zh: "Mac 键盘手感"),
                mode: .macPhysical
            )
            keymapModeButton(
                t("Direct Passthrough", zh: "原始直通"),
                mode: .bypass
            )

            Divider()

            Button((model.inputState.isPaused ? "✓ " : "") + t("Pause Keymap (Ctrl+Alt+P)", zh: "暂停键位转换 (Ctrl+Alt+P)")) {
                delegate.togglePauseInput()
            }
            Button((model.inputState.terminalBypassEnabled ? "✓ " : "") + t("Keep Raw Ctrl in Terminals", zh: "终端自动保留原始 Ctrl")) {
                delegate.toggleTerminalBypass()
            }
            Button((model.inputState.cursorGuardEnabled ? "✓ " : "") + t("Prevent Remote Cursor Hiding", zh: "防止远程鼠标光标消失")) {
                delegate.toggleCursorGuard()
            }
        }

        // High-frequency toggles
        Button((model.powerState.idleKeepAwakeEnabled ? "✓ " : "") + t("Keep Mac Awake", zh: "保持 Mac 不休眠")) {
            delegate.toggleIdleKeepAwake()
        }

        Button((model.syncState.clipboardSyncEnabled ? "✓ " : "") + t("Bidirectional Clipboard Sync", zh: "双向剪贴板同步")) {
            delegate.toggleClipboardSync()
        }

        Divider()

        // Setup Wizard, Settings, Quit
        Button(onboardingMenuTitle) {
            let initialStep: OnboardingStep = (!model.diagnostics.permissions.allGranted && model.diagnostics.configAudit.hasSunDeckPrepCommand)
                ? .permissions
                : .intent
            delegate.openOnboardingWindow(initialStep: initialStep)
        }

        Button(t("Settings…", zh: "设置…")) {
            delegate.openSettingsWindow(tab: .general)
        }
        .keyboardShortcut(",")

        Divider()

        Button(t("Quit SunDeck", zh: "退出 SunDeck")) {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    @ViewBuilder
    private func keymapModeButton(_ title: String, mode: MacKeymapMode) -> some View {
        let isSelected = model.inputState.activeMode == mode
        let isLocked = (mode == .uuOffice && !model.licenseState.entitlements.uuOfficeKeymap)
        let suffix = isLocked ? t(" (Activation Required)", zh: "（需激活）") : ""
        Button((isSelected ? "✓ " : "") + title + suffix) {
            if isLocked {
                delegate.openSettingsWindow(tab: .license)
            } else {
                delegate.setKeymapMode(mode)
            }
        }
    }
}
