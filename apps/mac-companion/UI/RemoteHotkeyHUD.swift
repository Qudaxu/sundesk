import AppKit
import SunDeckCore
import SwiftUI

struct RemoteShortcutHint: View {
    let language: SunDeckResolvedLanguage

    var body: some View {
        Label(
            SunDeckL10n.t(
                "In Moonlight: Ctrl+Alt+K switches keymap. Ctrl+Alt+P pauses or resumes it.",
                zh: "在 Moonlight 中按 Ctrl+Alt+K 切换键位，按 Ctrl+Alt+P 暂停或恢复。",
                language: language
            ),
            systemImage: "keyboard"
        )
        .font(.system(size: 12.5))
        .foregroundStyle(SDTheme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class RemoteHotkeyHUD {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(_ hotkey: MacHotkeyEvent, displayId: Int, language: SunDeckResolvedLanguage) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue == displayId
        }) else { return }

        let text: String
        switch hotkey {
        case .modeSwitched(let mode):
            text = mode.hostLabel(language: language)
        case .pauseToggled(let paused):
            text = paused
                ? SunDeckL10n.t("Keymap paused", zh: "键位已暂停", language: language)
                : SunDeckL10n.t("Keymap resumed", zh: "键位已恢复", language: language)
        case .none:
            return
        }
        dismiss()

        let content = NSHostingView(rootView: Label(text, systemImage: "keyboard")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(SDTheme.ink)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                    .stroke(SDTheme.borderSubtle, lineWidth: 1)
            ))
        let size = content.fittingSize
        let visibleFrame = screen.visibleFrame
        let rect = NSRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.maxY - size.height - 32,
            width: size.width,
            height: size.height
        )

        let window = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        window.contentView = content
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.orderFrontRegardless()
        panel = window

        hideTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1500))
                self?.dismiss()
            } catch is CancellationError {
                return
            } catch {
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
