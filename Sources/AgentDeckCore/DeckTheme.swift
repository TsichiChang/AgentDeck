import AppKit
import QuartzCore
import SwiftUI

// MARK: - Window Visibility Environment

private struct DeckWindowVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var deckWindowVisible: Bool {
        get { self[DeckWindowVisibleKey.self] }
        set { self[DeckWindowVisibleKey.self] = newValue }
    }
}

@MainActor final class DeckWindowVisibility: ObservableObject {
    @Published private(set) var isVisible: Bool

    init(isVisible: Bool = true) {
        self.isVisible = isVisible
    }

    func update(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
    }
}

// MARK: - Appearance Mode

enum DeckAppearance: String, CaseIterable, Identifiable {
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

// MARK: - Color Hex & Perceptual Calibration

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

    /// Legibility-calibrated ink color derived from a hardware LED hex so text and
    /// badges remain crisp in both Studio Light and Obsidian Dark modes.
    static func deckInk(hex: String, scheme: ColorScheme) -> Color {
        let (r, g, b) = deckRGBComponents(hex)
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

        if scheme == .light {
            // Near-white / neutral hardware LEDs (e.g. idle #F5F8FF) become cool slate ink.
            if s < 0.14 && luminance > 0.65 {
                return Color(red: 0.34, green: 0.40, blue: 0.49)
            }
            // High-luminance hues (yellow/amber/mint/cyan) darken for AA+ readability.
            if luminance > 0.48 {
                let targetV = max(0.42, min(0.70, v * 0.68))
                let targetS = min(1.0, max(s, s * 1.18 + 0.06))
                return Color(nsColor: NSColor(hue: h, saturation: targetS, brightness: targetV, alpha: 1))
            }
            return Color(red: r, green: g, blue: b)
        } else {
            if s < 0.14 && luminance < 0.45 {
                return Color(red: 0.72, green: 0.77, blue: 0.85)
            }
            if luminance < 0.34 {
                let targetV = min(1.0, max(0.76, v * 1.45))
                let targetS = max(0.25, s * 0.88)
                return Color(nsColor: NSColor(hue: h, saturation: targetS, brightness: targetV, alpha: 1))
            }
            return Color(red: r, green: g, blue: b)
        }
    }

    /// Subtle tinted surface fill matching a status LED without harsh pastel wash.
    static func deckTintFill(hex: String, scheme: ColorScheme, emphasis: Double = 1.0) -> Color {
        let (r, g, b) = deckRGBComponents(hex)
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        if s < 0.14 {
            return scheme == .dark
                ? Color.white.opacity(0.04 * emphasis)
                : Color(red: 0.40, green: 0.46, blue: 0.56).opacity(0.06 * emphasis)
        }
        let base = deckInk(hex: hex, scheme: scheme)
        return base.opacity((scheme == .dark ? 0.14 : 0.085) * emphasis)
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

// MARK: - Timestamp Formatter

@MainActor enum DeckTimeFormatter {
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayClockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    nonisolated static func parse(_ raw: String?) -> Date? {
        DeckSession.parseISO8601(raw)
    }

    static func compact(_ raw: String?, now: Date = Date()) -> String {
        guard let date = parse(raw) else { return raw ?? "—" }
        let delta = max(0, now.timeIntervalSince(date))
        let clock = clockFormatter.string(from: date)
        if delta < 60 { return "刚刚 · \(clock)" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前 · \(clock)" }
        if delta < 86_400 { return "\(Int(delta / 3600)) 小时前 · \(clock)" }
        if delta < 172_800 { return "昨天 \(clock)" }
        return dayClockFormatter.string(from: date)
    }

    static func shortRelative(_ raw: String?, now: Date = Date()) -> String? {
        guard let date = parse(raw) else { return nil }
        let delta = max(0, now.timeIntervalSince(date))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60))m" }
        if delta < 86_400 { return "\(Int(delta / 3600))h" }
        return "\(Int(delta / 86_400))d"
    }
}

// MARK: - Shared Reusable Studio Components

/// Full-width modern Studio Card replacing legacy macOS GroupBox containers.
struct StudioSectionCard<Trailing: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var accent: Color? = nil
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(
        _ title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        accent: Color? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.accent = accent
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(width: 20, alignment: .center)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }

            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surface)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 14, lineWidth: 0.9, emphasis: 1.0))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1, x: 0, y: 0.5)
        .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
    }
}

/// Pure Core Animation GPU pulse halo so pulsing LEDs consume ~0% main-thread CPU
/// instead of triggering 60-120 Hz SwiftUI layout & ViewGraph invalidations.
private struct PulseHaloLayerView: NSViewRepresentable {
    let color: NSColor
    let size: CGFloat
    let active: Bool

    final class HaloNSView: NSView {
        private let haloLayer = CAShapeLayer()
        private var currentSize: CGFloat = 0
        private var isAnimating = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = false
            haloLayer.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(haloLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            syncGeometry()
        }

        func configure(color: NSColor, size: CGFloat, active: Bool) {
            currentSize = size
            haloLayer.fillColor = color.cgColor
            syncGeometry()
            if active {
                startAnimatingIfNeeded()
            } else {
                stopAnimating()
            }
        }

        private func syncGeometry() {
            let diameter = max(1, currentSize * 1.45)
            haloLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            haloLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            haloLayer.path = CGPath(ellipseIn: haloLayer.bounds, transform: nil)
        }

        private func startAnimatingIfNeeded() {
            guard !isAnimating else { return }
            isAnimating = true
            haloLayer.opacity = 0.85

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 2.15 / 1.45

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0.0

            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.45
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            haloLayer.add(group, forKey: "deckPulse")
        }

        private func stopAnimating() {
            guard isAnimating else {
                haloLayer.opacity = 0
                return
            }
            isAnimating = false
            haloLayer.removeAnimation(forKey: "deckPulse")
            haloLayer.opacity = 0
        }
    }

    func makeNSView(context: Context) -> HaloNSView {
        let view = HaloNSView()
        view.configure(color: color, size: size, active: active)
        return view
    }

    func updateNSView(_ nsView: HaloNSView, context: Context) {
        nsView.configure(color: color, size: size, active: active)
    }
}

/// Luminous physical-style LED indicator orb with bezel rim & optional GPU pulse halo.
struct StatusLEDOrb: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.deckWindowVisible) private var windowVisible
    let hex: String
    var size: CGFloat = 9
    var active: Bool = true
    var pulse: Bool = false

    private var ledColor: Color { Color(deckHex: hex) }
    private var ledNSColor: NSColor {
        let (r, g, b) = Color.deckRGBComponents(hex)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: scheme == .dark ? 0.35 : 0.28)
    }
    private var isNearWhite: Bool {
        let (r, g, b) = Color.deckRGBComponents(hex)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.82
    }

    var body: some View {
        ZStack {
            if active && pulse && windowVisible {
                PulseHaloLayerView(color: ledNSColor, size: size, active: true)
                    .allowsHitTesting(false)
            }

            if active && (!isNearWhite || scheme == .dark) {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                ledColor.opacity(scheme == .dark ? 0.24 : 0.15),
                                ledColor.opacity(0)
                            ],
                            center: .center,
                            startRadius: size * 0.30,
                            endRadius: size * 0.88
                        )
                    )
                    .frame(width: size * 1.65, height: size * 1.65)
            }

            Circle()
                .fill(active ? ledColor : DeckPalette.textTertiary.opacity(0.35))
                .frame(width: size, height: size)
                .overlay(
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [.white.opacity(active ? 0.65 : 0.15), .clear],
                                center: UnitPoint(x: 0.32, y: 0.30),
                                startRadius: 0,
                                endRadius: size * 0.65
                            )
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isNearWhite && scheme == .light
                                ? Color(red: 0.56, green: 0.62, blue: 0.72).opacity(0.55)
                                : Color.black.opacity(scheme == .dark ? 0.35 : 0.12),
                            lineWidth: 0.75
                        )
                )
        }
        .frame(width: size * 1.8, height: size * 1.8)
    }
}

/// Miniature sculpted hardware keycap legend pill (e.g. A1, C1, ⌘1, ⌃⌥⌘Q).
struct KeycapBadge: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var highlighted: Bool = false
    var accent: Color = DeckPalette.accent
    var darkSurface: Bool = false
    var fontSize: CGFloat = 11

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(background)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(highlighted ? 0.18 : (scheme == .dark || darkSurface ? 0.08 : 0.70)),
                                    Color.clear,
                                    Color.black.opacity(highlighted ? 0.12 : (scheme == .dark || darkSurface ? 0.16 : 0.04))
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderGradient, lineWidth: 0.85)
            )
            .shadow(
                color: darkSurface ? .black.opacity(0.55) : Color.black.opacity(scheme == .dark ? 0.42 : 0.09),
                radius: 0.5, x: 0, y: 1.2
            )
    }

    private var foreground: Color {
        if highlighted { return .white }
        if darkSurface { return Color.white.opacity(0.90) }
        return DeckPalette.textPrimary
    }

    private var background: Color {
        if highlighted { return accent }
        if darkSurface { return Color(red: 0.19, green: 0.20, blue: 0.22) }
        return scheme == .dark ? Color(red: 0.20, green: 0.205, blue: 0.225) : Color(red: 0.945, green: 0.95, blue: 0.965)
    }

    private var borderGradient: LinearGradient {
        if highlighted {
            return LinearGradient(
                colors: [Color.white.opacity(0.34), Color.white.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        if darkSurface || scheme == .dark {
            return LinearGradient(
                colors: [Color.white.opacity(0.20), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.black.opacity(0.08), Color.black.opacity(0.16)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Restrained macOS-style status pill: neutral container with crisp surgical LED dot.
struct StatusPill: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let hex: String
    var compact: Bool = false
    var pulse: Bool = false
    var tinted: Bool = false

    private var ink: Color { Color.deckInk(hex: hex, scheme: scheme) }

    var body: some View {
        HStack(spacing: compact ? 4.5 : 5.5) {
            StatusLEDOrb(hex: hex, size: compact ? 6 : 6.5, active: true, pulse: pulse)
                .frame(width: compact ? 8.5 : 10, height: compact ? 8.5 : 10)
            Text(title)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                .foregroundStyle(tinted ? ink : DeckPalette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 7.5 : 9)
        .padding(.vertical, compact ? 3 : 4)
        .background(
            tinted
                ? Color.deckTintFill(hex: hex, scheme: scheme, emphasis: 0.72)
                : DeckPalette.surfaceRecessed,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    tinted ? ink.opacity(scheme == .dark ? 0.22 : 0.16) : DeckPalette.border,
                    lineWidth: 0.75
                )
        )
    }
}

/// Pure macOS Control Center-style quiet status indicator: crisp 6pt dot + restrained label, zero pill noise.
struct QuietStatusLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let dotColor: Color
    var textColor: Color? = nil

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(textColor ?? DeckPalette.textSecondary)
                .lineLimit(1)
        }
    }
}

/// Shared semantic status presentation for a `DeckSession` across Dashboard cards,
/// Inspector badges, and Menu Bar popover rows so color/label semantics stay unified.
struct DeckSessionSignal {
    let dotColor: Color
    let textColor: Color
    let compactLabel: String
    let detailLabel: String
    let hasActiveSignal: Bool

    init(session: DeckSession, mutedTextColor: Color = DeckPalette.textSecondary) {
        let attentionState = session.effectiveAttentionState
        switch session.state {
        case .stale:
            dotColor = DeckPalette.textTertiary
            textColor = DeckPalette.textTertiary
            compactLabel = session.state.title
            detailLabel = "观测信号丢失"
            hasActiveSignal = false
        case .error:
            let unseen = (attentionState == .error)
            dotColor = DeckPalette.signalRed
            textColor = unseen ? DeckPalette.signalRed : mutedTextColor
            compactLabel = unseen ? "异常" : "异常（已读）"
            detailLabel = session.summary ?? session.state.title
            hasActiveSignal = unseen
        case .waitingInput:
            dotColor = DeckPalette.signalAmber
            textColor = DeckPalette.signalAmber
            let pending = session.pendingBlockers.count
            compactLabel = pending > 0 ? "待处理 \(pending)" : session.state.title
            detailLabel = pending > 0 ? "等待输入 · \(pending)" : session.state.title
            hasActiveSignal = true
        case .working:
            dotColor = DeckPalette.signalBlue
            textColor = DeckPalette.textPrimary
            compactLabel = session.state.title
            detailLabel = session.state.title
            hasActiveSignal = true
        case .finished:
            if attentionState == .finished {
                dotColor = DeckPalette.signalGreen
                textColor = DeckPalette.signalGreen
                compactLabel = "待验收"
                detailLabel = "回合完成 · 待验收"
                hasActiveSignal = true
            } else {
                dotColor = DeckPalette.textTertiary.opacity(0.55)
                textColor = mutedTextColor
                compactLabel = session.state.title
                detailLabel = session.state.title
                hasActiveSignal = false
            }
        case .idle:
            dotColor = DeckPalette.textTertiary.opacity(0.55)
            textColor = mutedTextColor
            compactLabel = session.state.title
            detailLabel = session.state.title
            hasActiveSignal = false
        }
    }
}

/// Tactile pressable button style for cards and deck pads.
struct TactilePadStyle: ButtonStyle {
    var scale: CGFloat = 0.982

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .brightness(configuration.isPressed ? -0.02 : 0)
            .animation(.spring(response: 0.20, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

/// Crisp, top-lit macOS primary action button that stays unmistakable in active & inactive windows.
struct DeckProminentButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color = DeckPalette.accent
    var fullWidth: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = compact ? 7.5 : 8.5
        return configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : DeckPalette.textTertiary)
            .padding(.horizontal, compact ? 11.5 : 14)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            isEnabled
                                ? tint
                                : (scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.055))
                        )
                    if isEnabled {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(configuration.isPressed ? 0.04 : 0.17),
                                        Color.clear,
                                        Color.black.opacity(0.10)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isEnabled
                            ? LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : DeckPalette.specularStroke(for: scheme, emphasis: 0.8),
                        lineWidth: 0.85
                    )
            )
            .shadow(
                color: isEnabled ? Color.black.opacity(configuration.isPressed ? 0.08 : 0.18) : .clear,
                radius: configuration.isPressed ? 1 : 2,
                x: 0,
                y: 1
            )
            .shadow(
                color: isEnabled && !configuration.isPressed ? tint.opacity(scheme == .dark ? 0.24 : 0.20) : .clear,
                radius: 6,
                x: 0,
                y: 2.5
            )
            .scaleEffect(configuration.isPressed ? 0.982 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

/// Tactile machined secondary button with top specular edge and subtle contact shadow.
struct DeckSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    var compact: Bool = false
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = compact ? 7.5 : 8.5
        return configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
            .foregroundStyle(
                !isEnabled
                    ? DeckPalette.textTertiary
                    : (destructive ? DeckPalette.signalRed : DeckPalette.textPrimary)
            )
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 5.5 : 7)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(configuration.isPressed ? DeckPalette.surfaceRecessed : DeckPalette.surfaceElevated)
                    if !configuration.isPressed {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if destructive {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(DeckPalette.signalRed.opacity(0.32), lineWidth: 0.9)
                    } else {
                        SpecularRimBorder(cornerRadius: radius, lineWidth: 0.9, emphasis: 1.15)
                    }
                }
            )
            .shadow(
                color: isEnabled && !configuration.isPressed ? DeckPalette.contactShadow(for: scheme).opacity(0.65) : .clear,
                radius: 1.2,
                x: 0,
                y: 1
            )
            .opacity(isEnabled ? 1 : 0.56)
            .scaleEffect(configuration.isPressed ? 0.982 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: configuration.isPressed)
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

/// Crisp tactile toggle switch that stays vibrant and legible even in inactive macOS windows.
struct StudioSwitch: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Binding var isOn: Bool
    var mini: Bool = false
    var tint: Color = DeckPalette.accent

    private var width: CGFloat { mini ? 30 : 36 }
    private var height: CGFloat { mini ? 17 : 20 }
    private var knobSize: CGFloat { height - 4 }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.80)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(
                        isOn
                            ? tint
                            : (scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.80, green: 0.82, blue: 0.86))
                    )
                    .overlay(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity(isOn ? 0.08 : 0.10),
                                        Color.clear,
                                        Color.white.opacity(isOn ? 0.08 : 0.04)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isOn ? Color.white.opacity(0.20) : DeckPalette.border,
                                lineWidth: 0.75
                            )
                    )

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white, Color(red: 0.94, green: 0.95, blue: 0.97)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: knobSize, height: knobSize)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.26), radius: 1.8, x: 0, y: 1)
                    .padding(2)
            }
            .frame(width: width, height: height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

/// Helper row for settings toggles with crisp switch style and optional description.
struct StudioToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(disabled ? DeckPalette.textTertiary : DeckPalette.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            StudioSwitch(isOn: $isOn)
        }
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }
}

/// Native AppKit vibrancy backdrop for translucent Control Center panels and macOS Settings sidebars.
struct StudioVisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != state { nsView.state = state }
    }
}
