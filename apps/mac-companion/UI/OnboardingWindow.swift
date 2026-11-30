import AppKit
import Combine
import SunDeckCore
import SwiftUI

public enum OnboardingStep: Int, CaseIterable, Identifiable {
    case environment = 0
    case network = 1
    case sunshinePreset = 2
    case license = 3

    public var id: Int { rawValue }

    var title: String {
        switch self {
        case .environment: return "1. 权限与环境"
        case .network: return "2. 网络与地址"
        case .sunshinePreset: return "3. 办公预设注入"
        case .license: return "4. 离线授权"
        }
    }
}

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let selectedStepModel = OnboardingStepState()

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate, initialStep: OnboardingStep = .environment) {
        selectedStepModel.step = initialStep
        delegate.refreshDiagnostics()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OnboardingWindowView(
            model: model,
            delegate: delegate,
            stepState: selectedStepModel,
            onCloseWindow: { [weak self] in
                self?.window?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "SunDeck 配置向导与体检"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 660, height: 640))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
        window = nil
    }
}

@MainActor
private final class OnboardingStepState: ObservableObject {
    @Published var step: OnboardingStep = .environment
}

private struct OnboardingWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    @ObservedObject var stepState: OnboardingStepState
    let onCloseWindow: () -> Void

    @State private var licenseInput: String = ""
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false

    private let pollTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            stepTabBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch stepState.step {
                    case .environment:
                        environmentStepView
                    case .network:
                        networkStepView
                    case .sunshinePreset:
                        sunshinePresetStepView
                    case .license:
                        licenseStepView
                    }

                    if let feedbackMessage {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(feedbackIsError ? .red : .green)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background((feedbackIsError ? Color.red : Color.green).opacity(0.08))
                            .cornerRadius(8)
                    }
                }
                .padding(20)
            }

            Divider()
            footerBar
        }
        .frame(width: 660, height: 640)
        .onReceive(pollTimer) { _ in
            delegate.refreshDiagnostics()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "checklist")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("SunDeck Mac Companion 配置向导")
                    .font(.headline)
                Text("无弹窗实时体检 · 原子备份修改 Sunshine 配置 · Ed25519 离线授权")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("刷新体检") {
                delegate.refreshDiagnostics()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var stepTabBar: some View {
        HStack(spacing: 8) {
            ForEach(OnboardingStep.allCases) { step in
                let active = (stepState.step == step)
                Button {
                    stepState.step = step
                } label: {
                    HStack(spacing: 6) {
                        statusDot(for: step)
                        Text(step.title)
                            .font(.caption.weight(active ? .semibold : .regular))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(active ? Color.accentColor.opacity(0.14) : Color.clear)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func statusDot(for step: OnboardingStep) -> some View {
        let diag = model.diagnostics
        let ok: Bool = {
            switch step {
            case .environment:
                return diag.permissions.allGranted && diag.sunshine.installed
            case .network:
                return !diag.network.candidates.isEmpty
            case .sunshinePreset:
                return diag.configAudit.isOfficePresetComplete
            case .license:
                return model.licenseState.isPro
            }
        }()
        Circle()
            .fill(ok ? Color.green : Color.orange)
            .frame(width: 8, height: 8)
    }

    // MARK: - Step 1: Permissions & Sunshine

    private var environmentStepView: some View {
        let perms = model.diagnostics.permissions
        let sun = model.diagnostics.sunshine

        return VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: "macOS 权限体检（无弹窗检测）") {
                permissionRow(
                    title: "辅助功能权限（B2 CGEventTap 键位引擎必需）",
                    granted: perms.accessibilityGranted,
                    actionTitle: "打开辅助功能设置",
                    onAction: { delegate.openAccessibilitySettings() }
                )
                if perms.accessibilityGranted && !model.inputState.tapRunning {
                    Button("权限已授予 — 立即启动 B2 输入引擎") {
                        delegate.retryInputInterceptor()
                    }
                    .controlSize(.small)
                }

                Divider()

                permissionRow(
                    title: "屏幕录制权限（需同时在系统设置中勾选 SunDeck 与 Sunshine）",
                    granted: perms.screenRecordingGranted,
                    actionTitle: "打开屏幕录制设置",
                    onAction: { delegate.openScreenRecordingSettings() }
                )
            }

            sectionCard(title: "官方 Sunshine 环境检测") {
                HStack {
                    Image(systemName: sun.installed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(sun.installed ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sun.installed ? "已检测到 Sunshine" : "未检测到官方 Sunshine")
                            .font(.subheadline.weight(.medium))
                        Text(sun.binaryPath ?? "请通过官方 Homebrew 或 GitHub Release 安装原版 Sunshine")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !sun.installed {
                        Button("复制 Brew 安装命令") {
                            copyToClipboard("brew tap LizardByte/homebrew && brew install sunshine")
                            setFeedback("已复制 Homebrew 安装命令", error: false)
                        }
                        .controlSize(.small)
                    }
                }

                HStack {
                    Image(systemName: sun.isRunning ? "bolt.circle.fill" : "pause.circle")
                        .foregroundStyle(sun.isRunning ? .green : .secondary)
                    Text(sun.isRunning
                         ? "Sunshine 运行中（PID: \(sun.runningPIDs.map(String.init).joined(separator: ", "))）"
                         : "Sunshine 当前未运行")
                        .font(.caption)
                }

                if let legacy = sun.legacyAppSupportConfigPath {
                    Text("⚠️ 检测到旧目录配置 \(legacy)，官方默认路径为 \(sun.configPath)。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            sectionCard(title: "IOKit 会话防休眠断言状态") {
                HStack {
                    Image(systemName: model.powerState.anyAssertionActive ? "moon.zzz.fill" : "moon")
                        .foregroundStyle(model.powerState.anyAssertionActive ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.powerState.sessionAssertionActive
                             ? "串流会话防休眠激活中（阻止系统与显示器休眠）"
                             : "当前无活跃串流会话断言（连接建立时自动创建，断开自动释放）")
                            .font(.caption)
                        Text("可通过菜单栏或 `pmset -g assertions` 实时验证。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("空闲防系统休眠", isOn: Binding(
                        get: { model.powerState.idleKeepAwakeEnabled },
                        set: { _ in delegate.toggleIdleKeepAwake() }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
            }
        }
    }

    // MARK: - Step 2: Network

    private var networkStepView: some View {
        let net = model.diagnostics.network
        let sync = model.syncState

        return VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: "远程可达网络体检（Tailscale / 公网 IPv6）") {
                HStack(spacing: 16) {
                    badgeLabel("Tailscale (100.x)", ok: net.hasTailscale)
                    badgeLabel("公网单播 IPv6", ok: net.hasPublicIPv6)
                    badgeLabel("局域网 IPv4", ok: !net.lanIPv4Addresses.isEmpty)
                }

                if net.candidates.isEmpty {
                    Text("未检测到可用非回环网卡，请检查 Tailscale、Wi-Fi 或以太网连接。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    ForEach(net.candidates) { item in
                        HStack {
                            Text(item.kind.displayLabel)
                                .font(.caption.bold())
                                .frame(width: 110, alignment: .leading)
                            Text("\(item.formattedHost):\(sync.listenPort)")
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Text(item.interfaceName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Button("复制地址") {
                                copyToClipboard("\(item.formattedHost):\(sync.listenPort)")
                                setFeedback("已复制 \(item.formattedHost):\(sync.listenPort)", error: false)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            sectionCard(title: "同步端口与配对") {
                HStack {
                    Text(sync.isListening
                         ? "SyncServer 监听中 [::]:\(sync.listenPort) · 已配对 \(sync.pairedClients.count) 台"
                         : "SyncServer 未监听")
                        .font(.caption)
                    Spacer()
                    Button("打开配对二维码与 6 位 PIN...") {
                        delegate.openPairingWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Step 3: Sunshine Office Preset

    private var sunshinePresetStepView: some View {
        let audit = model.diagnostics.configAudit
        let sun = model.diagnostics.sunshine

        return VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: "一键写入 Sunshine 办公优化预设（先原子备份 .bak）") {
                Text("目标配置文件：\(sun.configPath)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)

                ForEach(audit.presetItems, id: \.key) { item in
                    HStack(alignment: .top) {
                        Image(systemName: item.needsChange ? "circle.dotted" : "checkmark.circle.fill")
                            .foregroundStyle(item.needsChange ? .orange : .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.key)
                                .font(.system(.caption, design: .monospaced).bold())
                            Text("目标: \(item.targetValue)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            if item.needsChange, let current = item.currentValue {
                                Text("当前: \(current)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                    }
                }

                if let warning = audit.parseWarning {
                    Text("⚠️ \(warning)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                if !audit.appsExcludingGlobalPrep.isEmpty {
                    Text("⚠️ apps.json 中以下应用禁用了 global_prep_cmd：\(audit.appsExcludingGlobalPrep.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 10) {
                    Button(audit.isOfficePresetComplete ? "已对齐办公预设（再次校对写入）" : "备份并一键写入办公预设") {
                        do {
                            let res = try delegate.applySunshineOfficePreset()
                            if res.changedKeys.isEmpty {
                                setFeedback("配置已处于最新办公预设状态，无需修改。", error: false)
                            } else {
                                setFeedback("已原子备份至 sunshine.conf.bak 并更新 \(res.changedKeys.count) 项配置；请重启 Sunshine 生效。", error: false)
                            }
                        } catch {
                            setFeedback(error.localizedDescription, error: true)
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("从 .bak 一键回滚") {
                        do {
                            try delegate.restoreSunshineBackup()
                            setFeedback("已从 sunshine.conf.bak 原子恢复原配置。", error: false)
                        } catch {
                            setFeedback(error.localizedDescription, error: true)
                        }
                    }
                    .disabled(!audit.backupExists)
                }
            }

            sectionCard(title: "重启 Sunshine 使新配置生效") {
                Text("说明：YUV 4:4:4 与“捕获系统快捷键”需在 Windows/控制端 Moonlight 设置中同步开启。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("通过本机 Sunshine API 重启") {
                        delegate.restartSunshineViaAPI { result in
                            Task { @MainActor in
                                switch result {
                                case .success:
                                    setFeedback("已发送 Sunshine 重启指令，稍后自动刷新 PID。", error: false)
                                case .failure(let err):
                                    setFeedback(err.localizedDescription, error: true)
                                }
                            }
                        }
                    }
                    .controlSize(.small)

                    Button("复制 brew services restart sunshine") {
                        copyToClipboard("brew services restart sunshine")
                        setFeedback("已复制重启命令：brew services restart sunshine", error: false)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Step 4: Ed25519 Offline License

    private var licenseStepView: some View {
        let lic = model.licenseState

        return VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: "当前授权状态（Ed25519 离线验证 · Free + Pro 一次性买断）") {
                HStack {
                    Image(systemName: lic.isPro ? "checkmark.seal.fill" : "seal")
                        .font(.title3)
                        .foregroundStyle(lic.isPro ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lic.statusSummaryText)
                            .font(.subheadline.bold())
                        if let payload = lic.payload {
                            Text("License ID: \(payload.licenseId)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if lic.hasStoredKey {
                        Button("移除授权", role: .destructive) {
                            delegate.clearLicense()
                            setFeedback("已移除本地授权文件并切换回 Free 状态。", error: false)
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 12) {
                    badgeLabel("动态 HiDPI 虚拟屏", ok: lic.entitlements.dynamicHiDPI)
                    badgeLabel("UU 办公键位模式", ok: lic.entitlements.uuOfficeKeymap)
                    badgeLabel("图片剪贴板与文件直传", ok: lic.entitlements.fileUpload)
                }
                .padding(.top, 4)
            }

            sectionCard(title: "导入离线 License Key（SUNDECK1.<payload>.<sig>）") {
                Text("Mac 端激活后，已签名 Key 原件将通过配对接口自动同步下发至已配对的 Windows 控制端。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("粘贴 SUNDECK1.eyJ... 格式离线授权码", text: $licenseInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))

                HStack {
                    Button("验证并激活离线授权") {
                        let res = delegate.importLicenseKey(licenseInput)
                        switch res {
                        case .activated(let payload):
                            licenseInput = ""
                            setFeedback("授权激活成功（\(payload.tier.rawValue.uppercased())，\(payload.isPerpetual ? "永久买断" : "限时授权")）。", error: false)
                        case .rejected(let reason):
                            let msg: String
                            switch reason {
                            case .expired:
                                msg = "该授权码已过期，无法激活。"
                            case .invalidSignature:
                                msg = "Ed25519 签名验证失败，请检查是否完整粘贴。"
                            case .malformed(let detail):
                                msg = "授权码格式无效：\(detail)"
                            default:
                                msg = "授权码校验失败。"
                            }
                            setFeedback(msg, error: true)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(licenseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer()
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if stepState.step != .environment {
                Button("上一步") {
                    if let prev = OnboardingStep(rawValue: stepState.step.rawValue - 1) {
                        stepState.step = prev
                    }
                }
            }
            Button("跳过向导") {
                delegate.skipOnboarding()
                onCloseWindow()
            }
            Spacer()
            if stepState.step != .license {
                Button("下一步") {
                    if let next = OnboardingStep(rawValue: stepState.step.rawValue + 1) {
                        stepState.step = next
                    }
                }
            }
            Button("完成并记住选择") {
                delegate.markOnboardingCompleted()
                onCloseWindow()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.bold())
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    @ViewBuilder
    private func permissionRow(title: String, granted: Bool, actionTitle: String, onAction: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.caption)
            Spacer()
            if !granted {
                Button(actionTitle, action: onAction)
                    .controlSize(.small)
            } else {
                Text("已授权")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
    }

    @ViewBuilder
    private func badgeLabel(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(ok ? .green : .secondary)
            Text(text)
                .font(.caption2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background((ok ? Color.green : Color.secondary).opacity(0.1))
        .cornerRadius(6)
    }

    private func setFeedback(_ msg: String, error: Bool) {
        feedbackMessage = msg
        feedbackIsError = error
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
