import AppKit
import Combine
import SunDeckCore
import SwiftUI

enum ConnectionDevice: String, CaseIterable, Identifiable {
    case windows
    case iPad
    case macBook

    var id: String { rawValue }

    func title(_ language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .windows: return SunDeckL10n.t("Windows Controller", zh: "Windows 控制伴侣", language: language)
        case .iPad: return "iPad"
        case .macBook: return "MacBook"
        }
    }
}

struct ConnectionDevicePicker: View {
    @Binding var device: ConnectionDevice
    let language: SunDeckResolvedLanguage

    var body: some View {
        SDToneSegmentedPicker(selection: $device, options: ConnectionDevice.allCases) { item in
            item.title(language)
        }
    }
}

struct WindowsPairingCodeView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate
    var centered: Bool = false

    @State private var now = Date()
    @State private var copied = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var language: SunDeckResolvedLanguage { model.languagePreference.resolve() }
    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: language) }

    private var currentPin: String? {
        guard let expiry = model.syncState.pinExpiresAt, expiry > now else { return nil }
        return model.syncState.activePin
    }

    private var preferredAddress: CandidateNetworkAddress? {
        let candidates = model.syncState.candidateAddresses
        if !SunDeckMacPreferences.remoteAccessIntent(), let lan = candidates.first(where: { $0.kind == .lanIPv4 }) {
            return lan
        }
        return candidates.first
    }

    private var pairingURI: String? {
        guard let address = preferredAddress, let currentPin else { return nil }
        return NetworkAddressDiscovery.buildPairingURI(
            host: address.address, port: model.syncState.listenPort,
            pin: currentPin, certSHA256: model.syncState.certSHA256
        )
    }

    var body: some View {
        SDSurfaceGroup {
            VStack(alignment: centered ? .center : .leading, spacing: 10) {
                Text(t("Enter the six-digit code in SunDeck for Windows", zh: "在 Windows 的 SunDeck 中输入"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SDTheme.inkSecondary)

                if let currentPin, let expiry = model.syncState.pinExpiresAt {
                    Text("\(currentPin.prefix(3)) \(currentPin.suffix(3))")
                        .font(.system(size: 32, weight: .semibold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(SDTheme.ink)
                        .accessibilityLabel(currentPin.map(String.init).joined(separator: " "))
                    let remaining = max(0, Int(ceil(expiry.timeIntervalSince(now))))
                    Text(t("Expires in \(remaining)s", zh: "\(remaining) 秒后到期"))
                        .font(.system(size: 12))
                        .foregroundStyle(SDTheme.inkMuted)
                        .monospacedDigit()
                } else if let lockedUntil = model.syncState.pairingLockedUntil, lockedUntil > now {
                    Text(t("Too many attempts. Try again when the timer ends.", zh: "尝试次数过多，请在倒计时结束后重试。"))
                        .font(.system(size: 13))
                        .foregroundStyle(SDTheme.warningInk)
                    Text(lockedUntil, style: .relative)
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                } else if !model.syncState.isListening {
                    Text(t("Companion service is offline. Check the port in Diagnostics.", zh: "伴侣服务未上线，请在诊断中检查端口。"))
                        .font(.system(size: 13))
                        .foregroundStyle(SDTheme.warningInk)
                }

                if let preferredAddress, currentPin != nil {
                    Text(t("Pairing link address", zh: "配对链接地址") + " · " + preferredAddress.kind.displayLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(SDTheme.inkMuted)
                }

                if model.syncState.isListening {
                    HStack(spacing: 10) {
                        Button(t("Refresh code", zh: "刷新配对码")) { delegate.refreshPairingPin() }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))
                            .disabled(model.syncState.pairingLockedUntil.map { $0 > now } ?? false)
                        if let pairingURI {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(pairingURI, forType: .string)
                                copied = true
                            } label: {
                                Label(
                                    copied ? t("Copied", zh: "已复制") : t("Copy pairing link", zh: "复制配对链接"),
                                    systemImage: copied ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .buttonStyle(SDToneButtonStyle(role: .ghost, compact: true))
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        }
        .onAppear {
            delegate.refreshSyncState()
            refreshIfNeeded()
        }
        .onReceive(timer) { value in
            now = value
            refreshIfNeeded()
        }
        .onChange(of: currentPin) { _ in copied = false }
    }

    private func refreshIfNeeded() {
        if currentPin == nil && model.syncState.isListening
            && !(model.syncState.pairingLockedUntil.map { $0 > now } ?? false) {
            delegate.refreshPairingPin()
        }
    }
}

struct DirectConnectionGuide: View {
    let language: SunDeckResolvedLanguage
    var device: ConnectionDevice?

    private func t(_ en: String, zh: String) -> String { SunDeckL10n.t(en, zh: zh, language: language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if device == nil || device == .iPad {
                Text(t("iPad · Moonlight", zh: "iPad · Moonlight"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                Text(t(
                    "Touch: use Trackpad to move the pointer by swiping, or Touchscreen to tap the target directly.",
                    zh: "触控：触控板模式可滑动移动指针，触屏模式可直接轻点目标。"
                ))
                Text(t("On-screen keyboard: tap with three fingers.", zh: "软键盘：用三根手指轻点屏幕。"))
                Text(t("Disconnect: swipe in from the left edge and confirm the desktop is no longer visible.", zh: "退出：从屏幕左边缘向内滑动，确认桌面画面已关闭。"))
                Text(t("External keyboard: connect it in iPadOS and test typing in a text field before trying modifier shortcuts.", zh: "外接键盘：在 iPadOS 中连接键盘，先在文本框试打，再验证组合键。"))
                Link(t("Moonlight input guide", zh: "Moonlight 输入指南"),
                     destination: URL(string: "https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide#keyboardmousegamepad-input-options")!)
                    .foregroundStyle(SDTheme.ink)
                    .underline()
            }
            if device == nil || device == .macBook {
                Text(t("MacBook · local network or Moonlight", zh: "MacBook · 局域网或 Moonlight"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                Text(t(
                    "On the same network, enable Screen Sharing on this Mac for your user, then connect using the MacBook’s Screen Sharing app.",
                    zh: "同一网络内，在这台 Mac 上为你的用户开启屏幕共享，再从 MacBook 的「屏幕共享」应用连接。"
                ))
                Text(t(
                    "Across networks, reach this Mac over your private network, add it in Moonlight, and approve the four-digit code. Start Desktop and check picture sizing and input. For direct input, use Ctrl+Alt+K until the HUD says Direct input.",
                    zh: "跨网时先通过私有网络访问这台 Mac，再在 Moonlight 添加并审批四位码。启动 Desktop 后核对画面适配与输入。若要原样输入，按 Ctrl+Alt+K 直到提示「原样输入」。"
                ))
                Link(t("Apple Screen Sharing guide", zh: "Apple 屏幕共享指南"),
                     destination: URL(string: "https://support.apple.com/guide/mac-help/mh14066/mac")!)
                    .foregroundStyle(SDTheme.ink)
                    .underline()
            }
            RemoteShortcutHint(language: language)
        }
        .font(.system(size: 13))
        .foregroundStyle(SDTheme.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
