import AppKit
import SunDeckCore
import SwiftUI

enum HostHelpTopic {
    case guide
    case logs
    case videoCheck

    func title(language: SunDeckResolvedLanguage) -> String {
        switch self {
        case .guide: return SunDeckL10n.t("Direct connection guide", zh: "直连指南", language: language)
        case .logs: return SunDeckL10n.t("Redacted log preview", zh: "脱敏日志预览", language: language)
        case .videoCheck: return SunDeckL10n.t("Check video status", zh: "核对画面", language: language)
        }
    }
}

@MainActor
final class HostHelpWindow {
    private var window: NSWindow?

    func show(_ topic: HostHelpTopic, model: SunDeckCompanionModel) {
        let lang = model.languagePreference.resolve()
        let window = self.window ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 450),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = topic.title(language: lang)
        window.contentViewController = NSHostingController(rootView: HostHelpContent(topic: topic, language: lang))
        window.setContentSize(NSSize(width: 560, height: 450))
        window.isReleasedWhenClosed = false
        if self.window == nil { window.center() }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct HostHelpContent: View {
    let topic: HostHelpTopic
    let language: SunDeckResolvedLanguage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(topic.title(language: language))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(SDTheme.ink)
                switch topic {
                case .guide:
                    DirectConnectionGuide(language: language)
                case .logs:
                    RedactedLogPreview(language: language)
                case .videoCheck:
                    Text(SunDeckL10n.t(
                        "On the device playing this Mac’s desktop, disconnect the session in Moonlight and check whether the picture has stopped.",
                        zh: "在正在播放这台 Mac 桌面的设备上，在 Moonlight 断开该会话并确认画面已关闭。",
                        language: language
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(SDTheme.inkSecondary)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(SDTheme.canvas)
    }
}

private struct RedactedLogPreview: View {
    let language: SunDeckResolvedLanguage
    @State private var preview = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SunDeckL10n.t(
                "Recent timestamps, severity, and event categories.",
                zh: "最近的时间、严重程度和事件类别。",
                language: language
            ))
            .foregroundStyle(.secondary)

            if preview.isEmpty {
                Text(SunDeckL10n.t("No events to show.", zh: "暂无可显示事件。", language: language))
            } else {
                Text(preview)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel(preview)
            }
        }
        .task {
            preview = await Task.detached(priority: .utility) { Self.readSummary() }.value
        }
    }

    private nonisolated static func readSummary() -> String {
        guard let file = try? FileHandle(forReadingFrom: StructuredLogger.defaultLogFileURL()) else { return "" }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return "" }
        let offset = size > 65_536 ? size - 65_536 : 0
        guard (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.read(upToCount: 65_536) else { return "" }

        let components: Set<String> = [
            "app", "input", "display", "power", "ipc", "sync", "pairing", "license", "sunshine", "onboarding"
        ]
        let dates = ISO8601DateFormatter()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        return lines.suffix(75).compactMap { line in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let timestamp = entry["timestamp"] as? String, let time = dates.date(from: timestamp),
                  let level = entry["level"] as? String, let severity = LogLevel(rawValue: level),
                  let event = entry["event"] as? String else { return nil }
            let category = String(event.prefix(while: { $0 != "." }))
            let label = components.contains(category) ? category : "other"
            return "\(dates.string(from: time))  \(severity.rawValue)  \(label)"
        }.joined(separator: "\n")
    }
}
