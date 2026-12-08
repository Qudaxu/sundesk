import AppKit
import SunDeckCore
import SwiftUI

/// Reusable 4-digit Sunshine PIN approval card used in Onboarding Step 4,
/// Settings -> Device Pairing, and the Menu Bar quick approval window.
/// Never logs PINs or Sunshine credentials.
struct SunshinePinApprovalCard: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    var compact: Bool = false
    var onApproved: (() -> Void)? = nil

    @State private var pinInput: String = ""
    @State private var deviceName: String = ""
    @State private var isSubmitting = false
    @State private var feedbackMessage: String?
    @State private var isError = false

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    private var sanitizedPin: String {
        SunshinePinValidator.sanitizedDigits(pinInput)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t(
                    "Approve Moonlight 4-Digit PIN",
                    zh: "审批 Moonlight 4 位配对码"
                ))
                .font(.system(size: compact ? 13 : 13.5, weight: .semibold))

                Text(t(
                    "Open Moonlight on your iPad, Steam Deck, MacBook, Apple TV, or Android, tap this Mac, then enter the 4-digit PIN here — no Sunshine WebUI needed.",
                    zh: "在 iPad、Steam Deck、MacBook、Apple TV 或 Android 上打开官方 Moonlight 点击这台 Mac，把屏幕上显示的 4 位数字填到下方即可一键通过，全程无需打开 Sunshine 网页。"
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Text(t(
                    "Tip: In Moonlight Settings → Video Resolution, choose Native (and 120 FPS if supported) for zero-black-bar Retina HiDPI.",
                    zh: "提示：在客户端 Moonlight 设置 → 视频分辨率中选择「原生 / Native」（支持高刷可开启 120 FPS），即可自动生成无黑边 Retina HiDPI 虚拟屏。"
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                TextField(t("4-digit PIN", zh: "4 位数字 PIN"), text: $pinInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .frame(width: 120)
                    .onChange(of: pinInput) { newValue in
                        let filtered = SunshinePinValidator.sanitizedDigits(newValue)
                        if filtered != newValue {
                            pinInput = filtered
                        }
                    }
                    .onSubmit {
                        if SunshinePinValidator.isValidPin(sanitizedPin) && !isSubmitting {
                            submitPin()
                        }
                    }

                TextField(
                    t("Device name (e.g. iPad Pro)", zh: "设备名（如 iPad Pro）"),
                    text: $deviceName
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onSubmit {
                    if SunshinePinValidator.isValidPin(sanitizedPin) && !isSubmitting {
                        submitPin()
                    }
                }

                Button {
                    submitPin()
                } label: {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 64)
                    } else {
                        Text(t("Approve", zh: "一键审批"))
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SDTheme.accent)
                .controlSize(.small)
                .disabled(!SunshinePinValidator.isValidPin(sanitizedPin) || isSubmitting)
            }

            if !model.diagnostics.sunshine.isRunning {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(SDTheme.warning)
                    Text(t(
                        "Sunshine is not currently running on this Mac.",
                        zh: "当前未检测到 Sunshine 正在运行。"
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(t("Start Sunshine", zh: "启动 Sunshine")) {
                        Task { @MainActor in
                            let diag = SystemDiagnostics.detectSunshineInstallation()
                            _ = await delegate.sunshineConfigManagerInstance.launchSunshineIfNeeded(diagnostics: diag)
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            delegate.refreshDiagnostics()
                        }
                    }
                    .controlSize(.mini)
                }
            }

            if let feedbackMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(isError ? SDTheme.danger : SDTheme.success)
                    Text(feedbackMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isError ? SDTheme.danger : SDTheme.success)
                }
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
    }

    private func submitPin() {
        let pin = sanitizedPin
        guard SunshinePinValidator.isValidPin(pin) else { return }
        let resolvedName = SunshinePinValidator.resolvedClientName(
            deviceName,
            fallback: t("Moonlight Device", zh: "Moonlight 设备")
        )
        isSubmitting = true
        feedbackMessage = nil
        isError = false

        Task { @MainActor in
            let result = await delegate.sunshineAPIClient.submitPairingPin(
                pin: pin,
                clientName: resolvedName
            )
            isSubmitting = false
            switch result {
            case .success:
                pinInput = ""
                deviceName = ""
                isError = false
                feedbackMessage = t(
                    "Approved \"\(resolvedName)\". Start a stream in Moonlight to verify your HiDPI virtual display.",
                    zh: "已审批「\(resolvedName)」。现在可在 Moonlight 中启动串流，自动生成 HiDPI 虚拟屏。"
                )
                delegate.refreshDiagnostics()
                onApproved?()
            case .failure(let err):
                isError = true
                feedbackMessage = err.error.message
            }
        }
    }
}

@MainActor
final class SunshinePinApprovalWindowController {
    private var window: NSWindow?

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate) {
        let lang = model.languagePreference.resolve()
        let title = SunDeckL10n.t("Approve Moonlight 4-Digit PIN", zh: "审批 Moonlight 4 位配对码", language: lang)
        delegate.refreshDiagnostics()

        if let existing = window {
            existing.title = title
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SunshineQuickPinWindowView(
            model: model,
            delegate: delegate,
            onClose: { [weak self] in
                self?.window?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = title
        win.styleMask = [.titled, .closable]
        win.setContentSize(NSSize(width: 440, height: 220))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func updateTitle(language: SunDeckResolvedLanguage) {
        window?.title = SunDeckL10n.t("Approve Moonlight 4-Digit PIN", zh: "审批 Moonlight 4 位配对码", language: language)
    }
}

private struct SunshineQuickPinWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    let onClose: () -> Void

    private var lang: SunDeckResolvedLanguage {
        model.languagePreference.resolve()
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: lang)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SunshinePinApprovalCard(model: model, delegate: delegate, compact: true)

            HStack {
                Text(VirtualDisplayStatusFormatter.menuBarStatusLine(for: model.displayState, language: lang))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(t("Done", zh: "完成")) {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
