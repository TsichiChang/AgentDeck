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
        case .light: "浅色工作室"
        case .dark: "深空黑曜"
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
        guard let rgb = NSColor(self).usingColorSpace(.deviceRGB) else { return "51565F" }
        return String(
            format: "%02X%02X%02X",
            Int((rgb.redComponent * 255).rounded()),
            Int((rgb.greenComponent * 255).rounded()),
            Int((rgb.blueComponent * 255).rounded())
        )
    }

    static func deckRGBComponents(_ hex: String) -> (Double, Double, Double) {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt32(clean, radix: 16) ?? 0x51565F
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

    /// Window canvas background
    static let canvas = dynamic(
        light: rgba(241, 243, 248),
        dark: rgba(11, 13, 19)
    )

    /// Elevated primary card surface
    static let surface = dynamic(
        light: rgba(255, 255, 255),
        dark: rgba(20, 24, 34)
    )

    /// Slightly lifted surface (selected controls, hover cards, active pills)
    static let surfaceElevated = dynamic(
        light: rgba(255, 255, 255),
        dark: rgba(27, 32, 46)
    )

    /// Recessed container / tray surface
    static let surfaceRecessed = dynamic(
        light: rgba(232, 236, 244),
        dark: rgba(15, 18, 26)
    )

    /// Input / editor well surface
    static let inputWell = dynamic(
        light: rgba(246, 247, 251),
        dark: rgba(13, 16, 24)
    )

    /// Right inspector panel surface
    static let inspector = dynamic(
        light: rgba(248, 249, 252),
        dark: rgba(15, 18, 27)
    )

    /// Top bar / bottom bar chrome
    static let chrome = dynamic(
        light: rgba(255, 255, 255, 0.90),
        dark: rgba(16, 19, 28, 0.94)
    )

    /// Hairline border
    static let border = dynamic(
        light: rgba(15, 23, 42, 0.085),
        dark: rgba(255, 255, 255, 0.085)
    )

    /// Stronger interactive border
    static let borderStrong = dynamic(
        light: rgba(15, 23, 42, 0.15),
        dark: rgba(255, 255, 255, 0.16)
    )

    /// Top specular highlight
    static let specular = dynamic(
        light: rgba(255, 255, 255, 0.90),
        dark: rgba(255, 255, 255, 0.09)
    )

    /// Primary ink
    static let textPrimary = dynamic(
        light: rgba(17, 24, 39),
        dark: rgba(241, 245, 252)
    )

    /// Secondary ink
    static let textSecondary = dynamic(
        light: rgba(82, 95, 114),
        dark: rgba(148, 162, 184)
    )

    /// Tertiary / muted ink
    static let textTertiary = dynamic(
        light: rgba(134, 146, 166),
        dark: rgba(94, 107, 128)
    )

    /// Primary interactive accent
    static let accent = dynamic(
        light: rgba(37, 99, 235),
        dark: rgba(76, 141, 255)
    )

    static let accentSoft = dynamic(
        light: rgba(37, 99, 235, 0.11),
        dark: rgba(76, 141, 255, 0.18)
    )

    /// Hardware anodized dark bezel (stays dark in both themes so LED optics pop)
    static let hardwareStage = Color(red: 0.067, green: 0.078, blue: 0.110)
    static let hardwareBezel = Color(red: 0.098, green: 0.114, blue: 0.157)
    static let hardwareKeyBase = Color(red: 0.114, green: 0.133, blue: 0.184)
    static let hardwareKeyDish = Color(red: 0.145, green: 0.169, blue: 0.227)

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.42) : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.06)
    }
}

// MARK: - Timestamp Formatter

enum DeckTimeFormatter {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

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

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoFractional.date(from: raw) ?? isoStandard.date(from: raw)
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
            HStack(alignment: .center, spacing: 10) {
                if let icon {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill((accent ?? DeckPalette.accent).opacity(scheme == .dark ? 0.18 : 0.11))
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent ?? DeckPalette.accent)
                    }
                    .frame(width: 28, height: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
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
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DeckPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: 1)
        )
        .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 10 : 6, x: 0, y: 2)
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
                                ledColor.opacity(scheme == .dark ? 0.48 : 0.30),
                                ledColor.opacity(0)
                            ],
                            center: .center,
                            startRadius: size * 0.25,
                            endRadius: size * 0.95
                        )
                    )
                    .frame(width: size * 1.9, height: size * 1.9)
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

/// Miniature tactile hardware keycap legend pill (e.g. A1, C1, ⌘1, ⌃⌥⌘Q).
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
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
            .shadow(
                color: darkSurface ? .black.opacity(0.45) : Color.black.opacity(scheme == .dark ? 0.35 : 0.07),
                radius: 0.5, x: 0, y: 1
            )
    }

    private var foreground: Color {
        if highlighted { return .white }
        if darkSurface { return Color.white.opacity(0.88) }
        return DeckPalette.textPrimary
    }

    private var background: Color {
        if highlighted { return accent }
        if darkSurface { return Color.white.opacity(0.10) }
        return scheme == .dark ? Color.white.opacity(0.08) : Color(red: 0.94, green: 0.95, blue: 0.97)
    }

    private var border: Color {
        if highlighted { return Color.white.opacity(0.22) }
        if darkSurface { return Color.white.opacity(0.16) }
        return scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.10, green: 0.14, blue: 0.22).opacity(0.12)
    }
}

/// Legible status capsule badge with LED indicator dot.
struct StatusPill: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let hex: String
    var compact: Bool = false
    var pulse: Bool = false

    private var ink: Color { Color.deckInk(hex: hex, scheme: scheme) }
    private var fill: Color { Color.deckTintFill(hex: hex, scheme: scheme, emphasis: 1.15) }

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            StatusLEDOrb(hex: hex, size: compact ? 6 : 7, active: true, pulse: pulse)
                .frame(width: compact ? 9 : 11, height: compact ? 9 : 11)
            Text(title)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 3 : 4)
        .background(fill, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(ink.opacity(scheme == .dark ? 0.24 : 0.16), lineWidth: 0.75)
        )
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

/// Crisp, high-contrast primary action button that remains unmistakable even in inactive windows.
struct DeckProminentButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color = DeckPalette.accent
    var fullWidth: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : DeckPalette.textTertiary)
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isEnabled
                                ? [tint, tint.opacity(0.86)]
                                : (scheme == .dark
                                    ? [Color.white.opacity(0.08), Color.white.opacity(0.06)]
                                    : [Color(red: 0.89, green: 0.91, blue: 0.95), Color(red: 0.86, green: 0.88, blue: 0.93)]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
                    .strokeBorder(
                        isEnabled ? Color.white.opacity(0.22) : DeckPalette.border,
                        lineWidth: 1
                    )
            )
            .shadow(
                color: isEnabled ? tint.opacity(configuration.isPressed ? 0.14 : 0.28) : .clear,
                radius: configuration.isPressed ? 2 : 6,
                x: 0,
                y: configuration.isPressed ? 1 : 2
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

/// Crisp secondary button with subtle surface elevation and clean hover feedback.
struct DeckSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    var compact: Bool = false
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
            .foregroundStyle(
                !isEnabled
                    ? DeckPalette.textTertiary
                    : (destructive ? Color.red : DeckPalette.textPrimary)
            )
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 5.5 : 7)
            .background(
                RoundedRectangle(cornerRadius: compact ? 7.5 : 8.5, style: .continuous)
                    .fill(configuration.isPressed ? DeckPalette.surfaceRecessed : DeckPalette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 7.5 : 8.5, style: .continuous)
                    .strokeBorder(
                        destructive ? Color.red.opacity(0.28) : DeckPalette.borderStrong,
                        lineWidth: 1
                    )
            )
            .opacity(isEnabled ? 1 : 0.58)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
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
                            : (scheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.80, green: 0.83, blue: 0.89))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isOn ? Color.white.opacity(0.18) : DeckPalette.border,
                                lineWidth: 0.75
                            )
                    )

                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 0, y: 1)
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
