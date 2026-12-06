import AppKit
import SunDeckCore
import SwiftUI

struct SunDeckMenuBarView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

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
            return "\(hostDisplayName) · 试用已到期"
        }
        if model.syncState.portConflictError != nil {
            return "\(hostDisplayName) · 端口冲突"
        }
        if hasConnectedClient {
            return "\(hostDisplayName) · 已连接 \(model.syncState.connectedClientCount) 台"
        }
        return model.syncState.isListening ? "\(hostDisplayName) · 等待连接" : "\(hostDisplayName) · 服务未就绪"
    }

    private var keymapMenuTitle: String {
        if model.inputState.isPaused {
            return "键位习惯：已暂停"
        }
        switch model.inputState.activeMode {
        case .uuOffice: return "键位习惯：Windows 办公"
        case .macPhysical: return "键位习惯：Mac 手感"
        case .bypass: return "键位习惯：原始直通"
        }
    }

    private var activeOutgoingTransfers: [OutgoingFileTransferRecord] {
        model.syncState.outgoingFiles.filter {
            $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
        }
    }

    private var onboardingMenuTitle: String {
        if !model.diagnostics.permissions.allGranted {
            return "配置向导（待开启权限）…"
        }
        if !model.diagnostics.configAudit.hasSunDeckPrepCommand {
            return "配置向导（待配置画面）…"
        }
        if model.onboardingCompleted {
            return "配置向导（已就绪）…"
        }
        return "配置向导（未完成）…"
    }

    var body: some View {
        // 状态头
        Text(statusHeaderText)

        if !model.diagnostics.permissions.allGranted {
            Button("需要开启系统权限…") {
                delegate.openOnboardingWindow(initialStep: .permissions)
            }
        }

        if case .reminder(let daysRemaining, _) = model.licenseState.trialState {
            Button("试用剩余 \(daysRemaining) 天 · 激活永久授权…") {
                delegate.openSettingsWindow(tab: .license)
            }
        } else if model.licenseState.trialState.isExpired {
            Button("7 天试用已到期 · 激活永久授权…") {
                delegate.openSettingsWindow(tab: .license)
            }
            if model.diagnostics.configAudit.backupExists {
                Button("一键还原 Sunshine 原配置") {
                    try? delegate.restoreSunshineBackup()
                }
            }
        }

        Divider()

        // 1 级：发送文件到 Windows
        Button(fileSendLocked ? "发送文件到 Windows…（需激活）" : "发送文件到 Windows…") {
            if fileSendLocked {
                delegate.openSettingsWindow(tab: .license)
            } else {
                delegate.chooseAndSendFilesToWindows()
            }
        }
        .disabled(!hasConnectedClient && !fileSendLocked)

        // 2 级：最近互传与接收文件夹
        Menu("最近互传") {
            if !activeOutgoingTransfers.isEmpty {
                ForEach(activeOutgoingTransfers.prefix(3)) { record in
                    let pct = Int((record.progressFraction * 100).rounded())
                    Button("取消发送：\(record.fileName) (\(pct)%)") {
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
                        Text("↑ \(record.fileName) · 已发送")
                    }
                }
                Divider()
            }

            if activeOutgoingTransfers.isEmpty && model.syncState.recentFiles.isEmpty && model.syncState.outgoingFiles.isEmpty {
                Text("暂无最近互传记录")
                Divider()
            }

            Button("打开接收文件夹") {
                delegate.openInboxFolder()
            }
        }

        Divider()

        // 2 级：键位与输入
        Menu(keymapMenuTitle) {
            keymapModeButton("Windows 办公习惯", mode: .uuOffice)
            keymapModeButton("Mac 键盘手感", mode: .macPhysical)
            keymapModeButton("原始直通", mode: .bypass)

            Divider()

            Button((model.inputState.isPaused ? "✓ " : "") + "暂停键位转换 (Ctrl+Alt+P)") {
                delegate.togglePauseInput()
            }
            Button((model.inputState.terminalBypassEnabled ? "✓ " : "") + "终端自动保留原始 Ctrl") {
                delegate.toggleTerminalBypass()
            }
            Button((model.inputState.cursorGuardEnabled ? "✓ " : "") + "防止远程鼠标光标消失") {
                delegate.toggleCursorGuard()
            }
        }

        // 1 级：高频开关
        Button((model.powerState.idleKeepAwakeEnabled ? "✓ " : "") + "保持 Mac 不休眠") {
            delegate.toggleIdleKeepAwake()
        }

        Button((model.syncState.clipboardSyncEnabled ? "✓ " : "") + "双向剪贴板同步") {
            delegate.toggleClipboardSync()
        }

        Divider()

        // 1 级：配置向导、设置、退出
        Button(onboardingMenuTitle) {
            let initialStep: OnboardingStep = (!model.diagnostics.permissions.allGranted && model.diagnostics.configAudit.hasSunDeckPrepCommand)
                ? .permissions
                : .intent
            delegate.openOnboardingWindow(initialStep: initialStep)
        }

        Button("设置…") {
            delegate.openSettingsWindow(tab: .general)
        }
        .keyboardShortcut(",")

        Divider()

        Button("退出 SunDeck") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    @ViewBuilder
    private func keymapModeButton(_ title: String, mode: MacKeymapMode) -> some View {
        let isSelected = model.inputState.activeMode == mode
        let isLocked = (mode == .uuOffice && !model.licenseState.entitlements.uuOfficeKeymap)
        Button((isSelected ? "✓ " : "") + title + (isLocked ? "（需激活）" : "")) {
            if isLocked {
                delegate.openSettingsWindow(tab: .license)
            } else {
                delegate.setKeymapMode(mode)
            }
        }
    }
}
