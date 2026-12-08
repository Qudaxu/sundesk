import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SunDeckCore
import SwiftUI

enum SunDeckAppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let defaultsKey = "SunDeckAppearancePreference"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return SunDeckL10n.t("System", zh: "跟随系统")
        case .light: return SunDeckL10n.t("Light", zh: "浅色")
        case .dark: return SunDeckL10n.t("Dark", zh: "深色")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func load() -> SunDeckAppearancePreference {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let pref = SunDeckAppearancePreference(rawValue: raw) else {
            return .system
        }
        return pref
    }

    func saveAndApply() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
        NSApp.appearance = nsAppearance
    }
}

enum SDTheme {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1.0) // #3B82F6
            : NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 1.0) // #2563EB
    })

    static let accentSubtle = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 0.16)
            : NSColor(srgbRed: 0.145, green: 0.388, blue: 0.922, alpha: 0.10)
    })

    static let success = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.133, green: 0.773, blue: 0.369, alpha: 1.0) // #22C55E
            : NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1.0) // #16A34A
    })

    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0) // #F59E0B
            : NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1.0) // #D97706
    })

    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.937, green: 0.267, blue: 0.267, alpha: 1.0) // #EF4444
            : NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1.0) // #DC2626
    })

    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let subtle = Color.primary.opacity(0.05)
    static let hover = Color.primary.opacity(0.08)
    static let borderSubtle = Color.primary.opacity(0.08)
    static let borderDefault = Color.primary.opacity(0.14)
}

struct SDDivider: View {
    var body: some View {
        Rectangle()
            .fill(SDTheme.borderSubtle)
            .frame(height: 1)
    }
}

struct SDStatusDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

struct SDSurfaceGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
    }
}

enum SDQRCodeGenerator {
    static func makeImage(from text: String, size: CGFloat = 148) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }
}
