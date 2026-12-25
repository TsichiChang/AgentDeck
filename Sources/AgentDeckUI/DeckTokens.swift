import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// MARK: - Appearance Mode

enum DeckAppearance: String, CaseIterable, Identifiable, Sendable {
    static let storageKey = "agentdeck.appearance"

    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    var next: DeckAppearance {
        switch self {
        case .system: .dark
        case .dark: .light
        case .light: .system
        }
    }
}

// MARK: - Color Hex Conversion

extension Color {
    init(deckHex: String) {
        let (r, g, b) = Self.deckRGBComponents(deckHex)
        self.init(red: r, green: g, blue: b)
    }

    var deckHex: String {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self).usingColorSpace(.deviceRGB) else { return "51565F" }
        return String(
            format: "%02X%02X%02X",
            Int((rgb.redComponent * 255).rounded()),
            Int((rgb.greenComponent * 255).rounded()),
            Int((rgb.blueComponent * 255).rounded())
        )
    }

    static func deckRGBComponents(_ hex: String) -> (Double, Double, Double) {
        let value = DeckColorHex.rgbValue(hex) ?? 0x51565F
        return (
            Double((value >> 16) & 255) / 255.0,
            Double((value >> 8) & 255) / 255.0,
            Double(value & 255) / 255.0
        )
    }
}

// MARK: - Adaptive Palette

enum DeckPalette {
    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    /// Window canvas background (authentic macOS neutral graphite / system light)
    static let canvas = dynamic(
        light: rgba(245, 245, 247),
        dark: rgba(24, 24, 26)
    )

    /// Elevated primary card surface
    static let surface = dynamic(
        light: rgba(255, 255, 255),
        dark: rgba(34, 34, 37)
    )

    /// Slightly lifted surface (selected controls, hover cards, active pills)
    static let surfaceElevated = dynamic(
        light: rgba(255, 255, 255),
        dark: rgba(45, 45, 49)
    )

    /// Recessed container / tray surface
    static let surfaceRecessed = dynamic(
        light: rgba(236, 236, 240),
        dark: rgba(28, 28, 31)
    )

    /// Input / editor well surface
    static let inputWell = dynamic(
        light: rgba(248, 248, 250),
        dark: rgba(21, 21, 24)
    )

    /// Right inspector panel surface
    static let inspector = dynamic(
        light: rgba(248, 248, 250),
        dark: rgba(28, 28, 31)
    )

    /// Top bar / bottom bar chrome
    static let chrome = dynamic(
        light: rgba(247, 247, 249, 0.94),
        dark: rgba(30, 30, 33, 0.94)
    )

    /// Hairline border
    static let border = dynamic(
        light: rgba(0, 0, 0, 0.08),
        dark: rgba(255, 255, 255, 0.085)
    )

    /// Stronger interactive border
    static let borderStrong = dynamic(
        light: rgba(0, 0, 0, 0.14),
        dark: rgba(255, 255, 255, 0.15)
    )

    /// Top specular highlight
    static let specular = dynamic(
        light: rgba(255, 255, 255, 0.90),
        dark: rgba(255, 255, 255, 0.08)
    )

    /// Primary ink
    static let textPrimary = dynamic(
        light: rgba(24, 24, 27),
        dark: rgba(242, 242, 245)
    )

    /// Secondary ink
    static let textSecondary = dynamic(
        light: rgba(98, 98, 106),
        dark: rgba(154, 154, 162)
    )

    /// Tertiary / muted ink
    static let textTertiary = dynamic(
        light: rgba(142, 142, 150),
        dark: rgba(108, 108, 116)
    )

    /// Unified macOS System Accent Blue
    static let accent = dynamic(
        light: rgba(0, 122, 255),
        dark: rgba(10, 132, 255)
    )

    static let accentSoft = dynamic(
        light: rgba(0, 122, 255, 0.10),
        dark: rgba(10, 132, 255, 0.16)
    )

    /// Restrained Apple-calibrated semantic signals (used surgically for status dots & key alerts)
    static let signalRed = dynamic(light: rgba(215, 48, 42), dark: rgba(255, 86, 78))
    static let signalAmber = dynamic(light: rgba(196, 118, 0), dark: rgba(245, 166, 35))
    static let signalBlue = dynamic(light: rgba(0, 112, 238), dark: rgba(56, 148, 255))
    static let signalGreen = dynamic(light: rgba(32, 138, 68), dark: rgba(56, 198, 106))

    /// Hardware anodized dark bezel (stays dark in both themes so LED optics pop)
    static let hardwareStage = Color(red: 0.085, green: 0.088, blue: 0.098)
    static let hardwareBezel = Color(red: 0.115, green: 0.120, blue: 0.132)
    static let hardwareKeyBase = Color(red: 0.135, green: 0.140, blue: 0.154)
    static let hardwareKeyDish = Color(red: 0.165, green: 0.172, blue: 0.188)

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.055)
    }

    static func contactShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.42) : Color.black.opacity(0.07)
    }

    /// Overhead-lit directional rim stroke (Linear / Things 3 / Apple Control Center craft).
    static func specularStroke(for scheme: ColorScheme, emphasis: Double = 1.0) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(min(0.28, 0.14 * emphasis)),
                    Color.white.opacity(min(0.14, 0.065 * emphasis)),
                    Color.white.opacity(min(0.10, 0.045 * emphasis))
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.black.opacity(min(0.14, 0.065 * emphasis)),
                    Color.black.opacity(min(0.16, 0.085 * emphasis)),
                    Color.black.opacity(min(0.20, 0.115 * emphasis))
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Subtle overhead surface luminance wash giving elevated cards physical mass.
    static func surfaceSheen(for scheme: ColorScheme, elevated: Bool = false) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(elevated ? 0.055 : 0.032),
                    Color.clear,
                    Color.black.opacity(elevated ? 0.06 : 0.04)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(elevated ? 0.70 : 0.45),
                    Color.clear,
                    Color.black.opacity(elevated ? 0.018 : 0.012)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - Surface & Emblem Primitives

/// Directional overhead-lit specular border overlay for cards, panels, and tactile controls.
struct SpecularRimBorder: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 14
    var lineWidth: CGFloat = 1
    var emphasis: Double = 1.0

    var body: some View {
        ZStack {
            if scheme == .light {
                // Crisp subtle white inner top rim on light cards (Things 3 / Apple craft)
                RoundedRectangle(cornerRadius: max(0, cornerRadius - 0.5), style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.85), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.8
                    )
                    .padding(0.5)
            }
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(DeckPalette.specularStroke(for: scheme, emphasis: emphasis), lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
    }
}

/// Shared precision-machined AgentDeck brand emblem squircle.
struct BrandEmblem: View {
    @Environment(\.colorScheme) private var scheme
    var size: CGFloat = 26

    private var radius: CGFloat { (size * 0.29).rounded() }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.22, green: 0.225, blue: 0.245), Color(red: 0.145, green: 0.15, blue: 0.165)]
                            : [Color.white, Color(red: 0.92, green: 0.93, blue: 0.95)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: "command")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
        }
        .frame(width: size, height: size)
        .overlay(SpecularRimBorder(cornerRadius: radius, lineWidth: 0.85, emphasis: 1.25))
        .shadow(color: DeckPalette.contactShadow(for: scheme), radius: 1.5, x: 0, y: 1)
    }
}

/// Clean divider tuned for studio surfaces.
struct StudioDivider: View {
    var body: some View {
        Rectangle()
            .fill(DeckPalette.border)
            .frame(height: 1)
    }
}
