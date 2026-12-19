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

/// Tone UI (TN-BRAND-111 v1.2) Pure Ink Obsidian × Radix Sand 90/9/1 palette for macOS SwiftUI.
enum SDTheme {
    private typealias RGBA = (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)

    private static func adaptive(light: RGBA, dark: RGBA) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        })
    }

    // 90% Radix Sand Surfaces
    static let canvas = adaptive(
        light: (0.9804, 0.9804, 0.9765, 1.0), // #FAFAF9
        dark: (0.0667, 0.0667, 0.0627, 1.0)   // #111110
    )
    static let surface = adaptive(
        light: (1.0000, 1.0000, 1.0000, 1.0), // #FFFFFF
        dark: (0.0980, 0.0980, 0.0941, 1.0)   // #191918
    )
    static let subtle = adaptive(
        light: (0.9686, 0.9686, 0.9608, 1.0), // #F7F7F5
        dark: (0.0784, 0.0784, 0.0745, 1.0)   // #141413
    )
    static let hover = adaptive(
        light: (0.9373, 0.9373, 0.9216, 1.0), // #EFEFEB
        dark: (0.1333, 0.1333, 0.1255, 1.0)   // #222220
    )
    static let specularHighlight = adaptive(
        light: (1.0000, 1.0000, 1.0000, 0.00),
        dark: (1.0000, 1.0000, 1.0000, 0.06)
    )

    // 4-Tier Ink Ladder
    static let ink = adaptive(
        light: (0.1020, 0.1020, 0.0902, 1.0), // #1A1A17
        dark: (0.9412, 0.9412, 0.9255, 1.0)   // #F0F0EC
    )
    static let inkSecondary = adaptive(
        light: (0.2196, 0.2157, 0.2000, 1.0), // #383733
        dark: (0.8235, 0.8157, 0.7882, 1.0)   // #D2D0C9
    )
    static let inkMuted = adaptive(
        light: (0.3137, 0.3098, 0.2902, 1.0), // #504F4A
        dark: (0.7020, 0.6941, 0.6627, 1.0)   // #B3B1A9
    )

    // Borders
    static let borderSubtle = adaptive(
        light: (0.9098, 0.9098, 0.8902, 1.0), // #E8E8E3
        dark: (0.1451, 0.1451, 0.1333, 1.0)   // #252522
    )
    static let borderDefault = adaptive(
        light: (0.8235, 0.8196, 0.7961, 1.0), // #D2D1CB
        dark: (0.2627, 0.2588, 0.2392, 1.0)   // #43423D
    )

    // 9% Pure Ink Monochrome Primary & Accent
    static let primary = adaptive(
        light: (0.1020, 0.1020, 0.0902, 1.0), // #1A1A17
        dark: (0.9412, 0.9412, 0.9255, 1.0)   // #F0F0EC
    )
    static let primaryHover = adaptive(
        light: (0.1804, 0.1765, 0.1647, 1.0), // #2E2D2A
        dark: (1.0000, 1.0000, 1.0000, 1.0)
    )
    static let onPrimary = adaptive(
        light: (0.9922, 0.9922, 0.9882, 1.0), // #FDFDFC
        dark: (0.0667, 0.0667, 0.0627, 1.0)   // #111110
    )

    static let accent = primary
    static let accentInk = ink
    static let accentSoft = adaptive(
        light: (0.9333, 0.9333, 0.9176, 1.0), // #EEEEEA
        dark: (0.9333, 0.9333, 0.9255, 0.10)
    )
    static let accentBorder = adaptive(
        light: (0.8314, 0.8275, 0.8039, 1.0), // #D4D3CD
        dark: (0.9333, 0.9333, 0.9255, 0.22)
    )
    static let onAccent = onPrimary

    // 1% Functional Semantic Statuses
    static let success = adaptive(
        light: (0.1020, 0.4941, 0.3922, 1.0), // #1A7E64
        dark: (0.0902, 0.4706, 0.3686, 1.0)   // #17785E
    )
    static let successInk = adaptive(
        light: (0.0000, 0.4314, 0.3373, 1.0), // #006E56
        dark: (0.4588, 0.7647, 0.6588, 1.0)   // #75C3A8
    )
    static let successSoft = adaptive(
        light: (0.9137, 0.9725, 0.9490, 1.0), // #E9F8F2
        dark: (0.0902, 0.4706, 0.3686, 0.16)
    )

    static let warning = adaptive(
        light: (0.7216, 0.4667, 0.0000, 1.0), // #B87700
        dark: (1.0000, 0.7725, 0.2392, 1.0)   // #FFC53D
    )
    static let warningInk = adaptive(
        light: (0.5059, 0.3216, 0.0000, 1.0), // #815200
        dark: (0.9804, 0.7804, 0.3412, 1.0)   // #FAC757
    )
    static let warningSoft = adaptive(
        light: (0.9961, 0.9490, 0.8902, 1.0), // #FEF2E3
        dark: (1.0000, 0.7725, 0.2392, 0.16)
    )

    static let danger = adaptive(
        light: (0.8078, 0.1765, 0.1961, 1.0), // #CE2D32
        dark: (0.7765, 0.1608, 0.1804, 1.0)   // #C6292E
    )
    static let dangerInk = adaptive(
        light: (0.6471, 0.1608, 0.1686, 1.0), // #A5292B
        dark: (0.9961, 0.5451, 0.5137, 1.0)   // #FE8B83
    )
    static let dangerSoft = adaptive(
        light: (1.0000, 0.9412, 0.9333, 1.0), // #FFF0EE
        dark: (0.7765, 0.1608, 0.1804, 0.16)
    )

    static let shadowCard = adaptive(
        light: (0.1020, 0.1020, 0.0902, 0.055),
        dark: (0.0000, 0.0000, 0.0000, 0.40)
    )

    // Motion & Apple G² Continuous Squircle Radii
    static let radiusSm: CGFloat = 6
    static let radiusMd: CGFloat = 10
    static let radiusLg: CGFloat = 16
    static let radiusXl: CGFloat = 20

    static let easeOut = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.16)
    static let spring = Animation.spring(response: 0.28, dampingFraction: 0.81)
    static let switchSpring = Animation.spring(response: 0.25, dampingFraction: 0.78)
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

struct SDIconBadge: View {
    let systemImage: String
    var solidBrand: Bool = false
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.44, weight: .regular))
            .foregroundStyle(solidBrand ? SDTheme.onPrimary : SDTheme.ink)
            .frame(width: size, height: size)
            .background(solidBrand ? SDTheme.primary : SDTheme.subtle)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .stroke(solidBrand ? Color.clear : SDTheme.borderSubtle, lineWidth: 1)
            )
            .accessibilityHidden(true)
    }
}

enum SDStatusPillTone {
    case good
    case warning
    case neutral
}

struct SDStatusPill: View {
    let text: String
    let tone: SDStatusPillTone

    var body: some View {
        HStack(spacing: 6) {
            SDStatusDot(color: dotColor)
            Text(text)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(fgColor)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(bgColor)
        .clipShape(Capsule())
    }

    private var dotColor: Color {
        switch tone {
        case .good: return SDTheme.success
        case .warning: return SDTheme.warning
        case .neutral: return SDTheme.inkMuted
        }
    }

    private var fgColor: Color {
        switch tone {
        case .good: return SDTheme.successInk
        case .warning: return SDTheme.warningInk
        case .neutral: return SDTheme.inkSecondary
        }
    }

    private var bgColor: Color {
        switch tone {
        case .good: return SDTheme.successSoft
        case .warning: return SDTheme.warningSoft
        case .neutral: return SDTheme.subtle
        }
    }
}

struct SDAlertBanner: View {
    let message: String
    var tone: SDStatusPillTone = .warning

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(tone == .warning ? SDTheme.warningInk : SDTheme.ink)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(tone == .warning ? SDTheme.warningInk : SDTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone == .warning ? SDTheme.warningSoft : SDTheme.subtle)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusMd, style: .continuous))
    }
}

struct SDToneSegmentedPicker<Option: Hashable & Identifiable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    @Namespace private var indicatorNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = selection == option
                Button {
                    withAnimation(reduceMotion ? nil : SDTheme.spring) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: 12.5, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(active ? SDTheme.ink : SDTheme.inkSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background {
                            if active {
                                Capsule()
                                    .fill(SDTheme.surface)
                                    .overlay(
                                        Capsule()
                                            .stroke(SDTheme.borderDefault, lineWidth: 1)
                                    )
                                    .shadow(color: SDTheme.shadowCard, radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "tone-segment-indicator", in: indicatorNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(reduceMotion ? nil : SDTheme.spring, value: selection)
        .padding(3)
        .background(SDTheme.subtle)
        .clipShape(Capsule())
    }
}

struct SDToneToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label

            Button {
                guard isEnabled else { return }
                withAnimation(reduceMotion ? nil : SDTheme.switchSpring) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? SDTheme.primary : SDTheme.borderDefault)
                        .frame(width: 38, height: 22)
                        .overlay(
                            Capsule()
                                .stroke(configuration.isOn ? Color.clear : SDTheme.borderSubtle, lineWidth: 1)
                        )

                    Circle()
                        .fill(configuration.isOn ? SDTheme.onPrimary : SDTheme.surface)
                        .frame(width: 18, height: 18)
                        .shadow(color: SDTheme.shadowCard, radius: 2, y: 1)
                        .padding(2)
                }
                .animation(reduceMotion ? nil : SDTheme.switchSpring, value: configuration.isOn)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1.0 : 0.45)
        }
    }
}

enum SDToneButtonRole {
    case primary
    case accent
    case secondary
    case destructive
    case ghost
}

struct SDToneButtonStyle: ButtonStyle {
    let role: SDToneButtonRole
    var compact: Bool = false
    var fullWidth: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12.5 : 13, weight: .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 11 : 15)
            .frame(minHeight: compact ? 30 : 36)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(backgroundColor(pressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: compact ? SDTheme.radiusSm : SDTheme.radiusMd, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? SDTheme.radiusSm : SDTheme.radiusMd, style: .continuous)
                    .stroke(borderColor, lineWidth: role == .secondary ? 1 : 0)
            )
            .shadow(color: role == .primary || role == .accent ? SDTheme.shadowCard : .clear, radius: 3, y: 1)
            .opacity(isEnabled ? 1.0 : 0.48)
            .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .animation(reduceMotion ? nil : SDTheme.easeOut, value: configuration.isPressed)
    }

    private var foregroundColor: Color {
        switch role {
        case .primary, .accent: return SDTheme.onPrimary
        case .secondary, .ghost: return SDTheme.ink
        case .destructive: return SDTheme.dangerInk
        }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        switch role {
        case .primary, .accent:
            return pressed ? SDTheme.primaryHover : SDTheme.primary
        case .secondary:
            return pressed ? SDTheme.hover : SDTheme.surface
        case .destructive:
            return pressed ? SDTheme.dangerSoft.opacity(0.85) : SDTheme.dangerSoft
        case .ghost:
            return pressed ? SDTheme.hover : Color.clear
        }
    }

    private var borderColor: Color {
        switch role {
        case .secondary: return SDTheme.borderDefault
        default: return Color.clear
        }
    }
}

struct SDSurfaceGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(SDTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SDTheme.radiusLg, style: .continuous)
                .stroke(SDTheme.borderSubtle, lineWidth: 1)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SDTheme.specularHighlight)
                .frame(height: 1)
                .padding(.horizontal, 12)
        }
        .shadow(color: SDTheme.shadowCard, radius: 6, y: 2)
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
