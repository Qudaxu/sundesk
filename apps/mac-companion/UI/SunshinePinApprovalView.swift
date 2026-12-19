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
    var focusesPIN = false
    var onApproved: (() -> Void)? = nil

    @FocusState private var pinFocused: Bool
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
            VStack(alignment: .leading, spacing: 4) {
                Text(t(
                    "Approve Moonlight 4-Digit PIN",
                    zh: "审批 Moonlight 4 位配对码"
                ))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(SDTheme.ink)

                Text(t(
                    "Open this Mac in Moonlight, then enter the four-digit code and the requesting device’s name here.",
                    zh: "在 Moonlight 中选择这台 Mac，在此输入所显示的四位码以及发起请求的设备名。"
                ))
                .font(.system(size: 12.5))
                .foregroundStyle(SDTheme.inkSecondary)
            }

            HStack(spacing: 10) {
                TextField(t("4-digit PIN", zh: "4 位数字"), text: $pinInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .frame(width: 104)
                    .focused($pinFocused)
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
                    t("Device name (e.g. iPad Pro)", zh: "请求设备名（如 iPad Pro）"),
                    text: $deviceName
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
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
                        Text(t("Approve", zh: "批准"))
                    }
                }
                .buttonStyle(SDToneButtonStyle(role: .primary, compact: true))
                .disabled(!SunshinePinValidator.isValidPin(sanitizedPin) || isSubmitting)
            }

            if !model.diagnostics.sunshine.isRunning {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(SDTheme.warningInk)
                    Text(t(
                        "Sunshine is not currently running on this Mac.",
                        zh: "当前未检测到 Sunshine 正在运行。"
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkSecondary)
                    Spacer()
                    Button(t("Start Sunshine", zh: "启动 Sunshine")) {
                        Task { @MainActor in
                            let diag = SystemDiagnostics.detectSunshineInstallation()
                            _ = await delegate.sunshineConfigManagerInstance.launchSunshineIfNeeded(diagnostics: diag)
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            delegate.refreshDiagnostics()
                        }
                    }
                    .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                }
            }

            if let feedbackMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(isError ? SDTheme.dangerInk : SDTheme.successInk)
                    Text(feedbackMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(isError ? SDTheme.dangerInk : SDTheme.successInk)
                }
            }
        }
        .onAppear { if focusesPIN { pinFocused = true } }
        .padding(compact ? 14 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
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
                    "Approved \"\(resolvedName)\". Start Desktop in Moonlight to check the picture.",
                    zh: "已审批「\(resolvedName)」。请在 Moonlight 中启动 Desktop 并核对画面。"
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
        win.setContentSize(NSSize(width: 460, height: 240))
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
                    .font(.system(size: 12))
                    .foregroundStyle(SDTheme.inkMuted)
                    .lineLimit(1)
                Spacer()
                Button(t("Done", zh: "完成")) {
                    onClose()
                }
                .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .background(SDTheme.canvas)
    }
}
