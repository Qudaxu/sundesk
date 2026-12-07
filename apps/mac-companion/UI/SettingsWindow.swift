import AppKit
import Combine
import SunDeckCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case pairing
    case input
    case files
    case license
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用与显示"
        case .pairing: return "设备配对"
        case .input: return "键位与输入"
        case .files: return "文件与剪贴板"
        case .license: return "授权"
        case .advanced: return "高级与诊断"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "display"
        case .pairing: return "qrcode"
        case .input: return "keyboard"
        case .files: return "arrow.left.arrow.right"
        case .license: return "checkmark.seal"
        case .advanced: return "wrench.and.screwdriver"
        }
    }
}

@MainActor
private final class SettingsNavigationState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let navState = SettingsNavigationState()

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate, tab: SettingsTab = .general) {
        navState.selectedTab = tab
        delegate.refreshDiagnostics()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsWindowView(model: model, delegate: delegate, navState: navState)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "SunDeck 设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 640, height: 480))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }
}

private struct SettingsWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    @ObservedObject var navState: SettingsNavigationState

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $navState.selectedTab) { tab in
                Label(tab.title, systemImage: tab.systemImage)
                    .font(.system(size: 13))
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(172)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailContent
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(SDTheme.canvas)
        }
        .frame(width: 640, height: 480)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch navState.selectedTab {
        case .general:
            GeneralDisplaySettingsView(model: model, delegate: delegate)
        case .pairing:
            PairingSettingsView(model: model, delegate: delegate)
        case .input:
            InputSettingsView(model: model, delegate: delegate)
        case .files:
            FilesClipboardSettingsView(model: model, delegate: delegate)
        case .license:
            LicenseSettingsView(model: model, delegate: delegate)
        case .advanced:
            AdvancedDiagnosticsSettingsView(model: model, delegate: delegate)
        }
    }
}

// MARK: - Tab 1: General & Display

private struct GeneralDisplaySettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("通用与显示")
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("外观")
                            .font(.system(size: 13, weight: .medium))
                        Text("自动跟随系统或指定浅色/深色外观")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { model.appearancePreference },
                        set: { delegate.setAppearancePreference($0) }
                    )) {
                        ForEach(SunDeckAppearancePreference.allCases) { pref in
                            Text(pref.label).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 196)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录时自动启动")
                            .font(.system(size: 13, weight: .medium))
                        Text("开机后在菜单栏静默运行，随时接受远程连接")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { delegate.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("保持 Mac 不休眠")
                            .font(.system(size: 13, weight: .medium))
                        Text("避免合盖或长时间无操作后断开远程画面")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.powerState.idleKeepAwakeEnabled },
                        set: { _ in delegate.toggleIdleKeepAwake() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("远程画面清晰度")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(displaySummary)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        scaleModeButton(title: "自动推荐", mode: .auto)
                        scaleModeButton(title: "超清 2x", mode: .hidpi2x)
                        scaleModeButton(title: "适中 1.5x", mode: .hidpi1_5x)
                        scaleModeButton(title: "原生 1x", mode: .native1x)
                    }
                }
                .padding(14)
            }
        }
    }

    private var displaySummary: String {
        if let w = model.displayState.logicalWidth, let h = model.displayState.logicalHeight {
            let tag = model.displayState.hiDPI ? "超清" : "1x"
            let fps = model.displayState.refreshRate.map { " · \($0)Hz" } ?? ""
            return model.displayState.isStandby
                ? "待机虚拟屏 \(w)×\(h)\(fps)"
                : "\(w)×\(h) (\(tag)\(fps))"
        }
        return "待机未激活"
    }

    private func scaleModeButton(title: String, mode: ScaleMode) -> some View {
        let isSelected = model.displayState.scaleMode == mode
        let isLocked = (mode != .native1x && !model.licenseState.entitlements.dynamicHiDPI)
        return Button {
            if !isLocked {
                delegate.setDisplayScaleMode(mode)
            }
        } label: {
            HStack(spacing: 4) {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? .white : (isLocked ? .secondary : .primary))
            .background(isSelected ? SDTheme.accent : SDTheme.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Tab 2: Device Pairing

private struct PairingSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var now = Date()
    @State private var copiedHint = false
    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    private var primaryCandidate: CandidateNetworkAddress? {
        model.syncState.candidateAddresses.first
    }

    private var pairingURI: String? {
        guard let candidate = primaryCandidate, let pin = model.syncState.activePin else { return nil }
        return NetworkAddressDiscovery.buildPairingURI(
            host: candidate.address,
            port: model.syncState.listenPort,
            pin: pin,
            certSHA256: model.syncState.certSHA256
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("设备配对")
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("6 位一次性配对码")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)

                        Text(formattedPin(model.syncState.activePin))
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .tracking(3)

                        HStack(spacing: 10) {
                            Text(countdownText)
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button("刷新配对码") {
                                delegate.refreshPairingPin()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SDTheme.accent)
                        }

                        if let uri = pairingURI {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(uri, forType: .string)
                                copiedHint = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    copiedHint = false
                                }
                            } label: {
                                Label(copiedHint ? "已复制一键配对口令" : "复制一键配对口令", systemImage: copiedHint ? "checkmark" : "link")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SDTheme.accent)
                            .controlSize(.small)
                        }
                    }

                    Spacer()

                    if let uri = pairingURI, let qr = SDQRCodeGenerator.makeImage(from: uri, size: 120) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 120, height: 120)
                            .padding(8)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(16)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("已配对设备")
                    .font(.system(size: 13, weight: .semibold))
                if model.syncState.pairedClients.isEmpty {
                    SDSurfaceGroup {
                        Text("尚未配对任何控制端设备")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .padding(14)
                    }
                } else {
                    SDSurfaceGroup {
                        ForEach(Array(model.syncState.pairedClients.enumerated()), id: \.element.id) { idx, client in
                            if idx > 0 { SDDivider() }
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(client.clientName)
                                        .font(.system(size: 13, weight: .medium))
                                    let isOnline = model.syncState.connectedClientIds.contains { $0.caseInsensitiveCompare(client.id) == .orderedSame }
                                    Text("\(client.clientOS.rawValue.capitalized) · \(isOnline ? "在线" : "未连接")")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isOnline ? SDTheme.success : .secondary)
                                }
                                Spacer()
                                Button("撤销") {
                                    delegate.revokePairedClient(clientId: client.id)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SDTheme.danger)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
        }
        .onReceive(timer) { now = $0 }
    }

    private func formattedPin(_ pin: String?) -> String {
        guard let pin, pin.count == 6 else { return "------" }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    private var countdownText: String {
        guard let exp = model.syncState.pinExpiresAt else { return "等待生成" }
        let remain = max(0, Int(exp.timeIntervalSince(now)))
        return String(format: "%d:%02d 后自动刷新", remain / 60, remain % 60)
    }
}

// MARK: - Tab 3: Input & Keymap

private struct InputSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("键位与输入")
                .font(.system(size: 17, weight: .semibold))

            if !model.inputState.accessibilityTrusted {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SDTheme.warning)
                    Text("需要开启“辅助功能”权限以启用键盘顺手转换")
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("前往开启") {
                        delegate.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(SDTheme.warning.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            SDSurfaceGroup {
                modeRow(
                    title: "Windows 办公习惯",
                    subtitle: "Ctrl+C/V 直接复制粘贴，Alt+Tab 切应用",
                    mode: .uuOffice
                )
                SDDivider()
                modeRow(
                    title: "Mac 键盘手感",
                    subtitle: "Alt 作为 Command，贴近 Mac 物理布局",
                    mode: .macPhysical
                )
                SDDivider()
                modeRow(
                    title: "原始直通",
                    subtitle: "不做转换，适合游戏或排查按键",
                    mode: .bypass
                )
            }

            SDSurfaceGroup {
                toggleRow(
                    title: "暂停键位转换",
                    subtitle: "快捷键 Ctrl+Alt+P 随时暂停或恢复",
                    isOn: Binding(
                        get: { model.inputState.isPaused },
                        set: { _ in delegate.togglePauseInput() }
                    )
                )
                SDDivider()
                toggleRow(
                    title: "终端应用自动保留原始 Ctrl",
                    subtitle: "在 Terminal / iTerm2 中保留 Ctrl+C 中断命令",
                    isOn: Binding(
                        get: { model.inputState.terminalBypassEnabled },
                        set: { _ in delegate.toggleTerminalBypass() }
                    )
                )
                SDDivider()
                toggleRow(
                    title: "防止远程鼠标光标消失",
                    subtitle: "切屏或移动鼠标时自动保持光标可见",
                    isOn: Binding(
                        get: { model.inputState.cursorGuardEnabled },
                        set: { _ in delegate.toggleCursorGuard() }
                    )
                )
            }

            Text("快捷键：Ctrl+Alt+K 切换键位模式 · Ctrl+Alt+P 暂停/恢复")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private func modeRow(title: String, subtitle: String, mode: MacKeymapMode) -> some View {
        let selected = model.inputState.activeMode == mode
        let locked = (mode == .uuOffice && !model.licenseState.entitlements.uuOfficeKeymap)
        return Button {
            if !locked { delegate.setKeymapMode(mode) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? SDTheme.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        if locked {
                            Text("Pro")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(SDTheme.warning.opacity(0.16))
                                .foregroundStyle(SDTheme.warning)
                                .clipShape(Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(14)
    }
}

// MARK: - Tab 4: Files & Clipboard

private struct FilesClipboardSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("文件与剪贴板")
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SunDeck 接收文件夹")
                            .font(.system(size: 13, weight: .medium))
                        Text(model.syncState.inboxPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("打开文件夹") {
                        delegate.openInboxFolder()
                    }
                    .controlSize(.small)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("双向剪贴板同步")
                            .font(.system(size: 13, weight: .medium))
                        Text("自动在 Mac 与 Windows 之间同步文本与截图")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.syncState.clipboardSyncEnabled },
                        set: { _ in delegate.toggleClipboardSync() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)

                SDDivider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("屏幕边缘快速发文件条")
                            .font(.system(size: 13, weight: .medium))
                        Text("连接 Windows 时在屏幕边缘展示可拖放文件的隐身小条")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.fileDropDockEnabled },
                        set: { _ in delegate.toggleFileDropDock() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(14)
            }

            if !model.syncState.recentFiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("最近接收文件")
                        .font(.system(size: 13, weight: .semibold))
                    SDSurfaceGroup {
                        ForEach(Array(model.syncState.recentFiles.prefix(5).enumerated()), id: \.element.id) { idx, record in
                            if idx > 0 { SDDivider() }
                            HStack {
                                Text(record.savedName)
                                    .font(.system(size: 12.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(record.sizeBytes), countStyle: .file))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Button("定位") {
                                    delegate.revealReceivedFile(record)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SDTheme.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Tab 5: License

private struct LicenseSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var licenseInput = ""
    @State private var feedback: String?
    @State private var isError = false

    private var statusTitle: String {
        switch model.licenseState.trialState {
        case .licensed:
            return "SunDeck 永久授权"
        case .active(let daysRemaining, _):
            return "7 天全功能试用中（剩余 \(daysRemaining) 天）"
        case .reminder(let daysRemaining, _):
            return "试用即将到期（剩余 \(daysRemaining) 天）"
        case .expired:
            return "7 天试用已结束"
        }
    }

    private var statusIconName: String {
        switch model.licenseState.trialState {
        case .licensed:
            return "checkmark.seal.fill"
        case .active, .reminder:
            return "clock.badge.checkmark"
        case .expired:
            return "exclamationmark.triangle"
        }
    }

    private var statusIconColor: Color {
        switch model.licenseState.trialState {
        case .licensed:
            return SDTheme.success
        case .active:
            return SDTheme.accent
        case .reminder, .expired:
            return SDTheme.warning
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("授权")
                .font(.system(size: 17, weight: .semibold))

            SDSurfaceGroup {
                HStack(spacing: 12) {
                    Image(systemName: statusIconName)
                        .font(.system(size: 22))
                        .foregroundStyle(statusIconColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusTitle)
                            .font(.system(size: 14, weight: .semibold))
                        Text(model.licenseState.statusSummaryText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(16)
            }

            if model.licenseState.trialState.isExpired {
                SDSurfaceGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("虚拟屏创建、键位映射与同步服务已暂停；您仍可随时还原 Sunshine 原始配置或正常卸载。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        if model.diagnostics.configAudit.backupExists {
                            Button("一键还原 Sunshine 原配置 (sunshine.conf.bak)") {
                                do {
                                    try delegate.restoreSunshineBackup()
                                    feedback = "已还原 Sunshine 原始配置。"
                                    isError = false
                                } catch {
                                    feedback = "还原失败：\(error.localizedDescription)"
                                    isError = true
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(16)
                }
            }

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Text("离线激活码")
                        .font(.system(size: 13, weight: .medium))
                    TextField("粘贴 SUNDECK1... 激活码", text: $licenseInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))

                    HStack(spacing: 10) {
                        Button("激活") {
                            let res = delegate.importLicenseKey(licenseInput)
                            switch res {
                            case .activated:
                                licenseInput = ""
                                feedback = "激活成功，已解锁全部功能并支持同步到 Windows。"
                                isError = false
                            case .rejected(let reason):
                                feedback = "激活失败：\(reason)"
                                isError = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SDTheme.accent)
                        .controlSize(.small)
                        .disabled(licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if model.licenseState.hasStoredKey {
                            Button("移除本地授权") {
                                delegate.clearLicense()
                                feedback = "已移除本地授权。"
                                isError = false
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(SDTheme.danger)
                        }
                    }

                    if let feedback {
                        Text(feedback)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isError ? SDTheme.danger : SDTheme.success)
                    }
                }
                .padding(16)
            }
        }
    }
}

// MARK: - Tab 6: Advanced & Diagnostics (Collapsed by Default)

private struct AdvancedDiagnosticsSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var showNetworkDetails = false
    @State private var showMaintenance = false
    @State private var actionFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("高级与诊断")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("v\(SunDeckVersion.current)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text("以下选项仅用于排障或高级网络环境配置，日常使用无需修改。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            SDSurfaceGroup {
                DisclosureGroup("网络服务与证书指纹", isExpanded: $showNetworkDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("同步端口")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(model.syncState.listenPort)")
                                .font(.system(size: 12, design: .monospaced))
                            Button("切换备用 \(SyncProtocolConstants.fallbackPort)") {
                                let target: UInt16 = model.syncState.listenPort == SyncProtocolConstants.defaultPort
                                    ? SyncProtocolConstants.fallbackPort
                                    : SyncProtocolConstants.defaultPort
                                delegate.changeSyncPort(target)
                            }
                            .controlSize(.mini)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("TLS 证书指纹 (SHA-256)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            HStack {
                                Text(model.syncState.certSHA256)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("复制") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(model.syncState.certSHA256, forType: .string)
                                    actionFeedback = "已复制证书指纹。"
                                }
                                .controlSize(.mini)
                            }
                        }

                        if !model.syncState.candidateAddresses.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("本机可用地址")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                ForEach(model.syncState.candidateAddresses) { addr in
                                    Text("\(addr.interfaceName) · \(addr.address) (\(addr.kind.displayLabel))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(14)

                SDDivider()

                DisclosureGroup("维护、配置回滚与日志", isExpanded: $showMaintenance) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Button("重新运行配置向导") {
                                delegate.openOnboardingWindow(initialStep: .intent)
                            }
                            .controlSize(.small)

                            Button("还原原画面配置备份") {
                                do {
                                    try delegate.restoreSunshineBackup()
                                    actionFeedback = "已从备份还原配置。"
                                } catch {
                                    actionFeedback = "还原失败：\(error.localizedDescription)"
                                }
                            }
                            .controlSize(.small)
                            .disabled(!model.diagnostics.configAudit.backupExists)
                        }

                        HStack(spacing: 8) {
                            Button("重置虚拟屏") {
                                delegate.destroyVirtualDisplay()
                                actionFeedback = "已发送虚拟屏重置指令。"
                            }
                            .controlSize(.small)
                            .disabled(model.displayState.activeDisplayId == nil)

                            Button("重启键盘引擎") {
                                delegate.retryInputInterceptor()
                                actionFeedback = "已尝试重启键盘引擎。"
                            }
                            .controlSize(.small)

                            Button("打开日志文件夹") {
                                delegate.openLogsFolder()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 10)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(14)
            }

            if let actionFeedback {
                Text(actionFeedback)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
