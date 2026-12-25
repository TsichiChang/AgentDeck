import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// MARK: - Shared Studio Container & Panel Chrome

/// Default static subtitle view used by `StudioSectionCard` when given a plain `String?`.
struct StudioSectionCardSubtitleText: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
        }
    }
}

/// Full-width modern Studio Card replacing legacy macOS GroupBox containers.
struct StudioSectionCard<Subtitle: View, Trailing: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var icon: String? = nil
    @ViewBuilder var subtitleContent: Subtitle
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(
        _ title: String,
        icon: String? = nil,
        @ViewBuilder subtitleContent: () -> Subtitle,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.subtitleContent = subtitleContent()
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
                    subtitleContent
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

extension StudioSectionCard where Subtitle == StudioSectionCardSubtitleText {
    init(
        _ title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title,
            icon: icon,
            subtitleContent: { StudioSectionCardSubtitleText(text: subtitle) },
            trailing: trailing,
            content: content
        )
    }
}

/// Shared translucent vibrancy panel chrome with rounded clipping and directional rim stroke
/// used across floating utility panels (`MenuBarPopoverView`, `QuickSwitcherView`).
struct FrostedPanelChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 16
    var material: NSVisualEffectView.Material = .popover
    var state: NSVisualEffectView.State = .active
    var darkTintOpacity: Double = 0.80
    var lightTintOpacity: Double = 0.80
    var showSheen: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    StudioVisualEffectView(material: material, blendingMode: .behindWindow, state: state)
                    (scheme == .dark
                        ? Color(red: 0.11, green: 0.11, blue: 0.125).opacity(darkTintOpacity)
                        : Color(red: 0.968, green: 0.970, blue: 0.980).opacity(lightTintOpacity))
                    if showSheen {
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.white.opacity(0.045), Color.clear, Color.black.opacity(0.10)]
                                : [Color.white.opacity(0.55), Color.clear, Color.black.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.white.opacity(0.22), Color.white.opacity(0.08), Color.white.opacity(0.05)]
                                : [Color.white.opacity(0.90), Color.black.opacity(0.08), Color.black.opacity(0.12)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func frostedPanelChrome(
        cornerRadius: CGFloat = 16,
        material: NSVisualEffectView.Material = .popover,
        state: NSVisualEffectView.State = .active,
        darkTintOpacity: Double = 0.80,
        lightTintOpacity: Double = 0.80,
        showSheen: Bool = false
    ) -> some View {
        modifier(
            FrostedPanelChrome(
                cornerRadius: cornerRadius,
                material: material,
                state: state,
                darkTintOpacity: darkTintOpacity,
                lightTintOpacity: lightTintOpacity,
                showSheen: showSheen
            )
        )
    }
}

// MARK: - Segmented Pill Bar & Selectable Option Cards

enum SegmentedPillBarStyle: Equatable, Sendable {
    /// Deep recessed studio track with subtle inner shadow and directional rim (DeckView tabs, Inspector mode bar).
    case recessed
    /// Neutral recessed pill track on opaque studio chrome (DashboardView harness filter).
    case surface
    /// Frosted translucent track on floating vibrancy panels (MenuBarPopoverView, QuickSwitcherView).
    case translucent
}

/// Shared segmented pill track container harmonizing tab bars, scope toggles, and filter strips.
struct SegmentedPillBar<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var style: SegmentedPillBarStyle = .surface
    var spacing: CGFloat = 2
    var padding: CGFloat = 2.5
    var cornerRadius: CGFloat = 8.5
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: spacing) {
            content()
        }
        .padding(padding)
        .background(trackBackground)
        .overlay(trackBorder)
    }

    @ViewBuilder
    private var trackBackground: some View {
        switch style {
        case .recessed:
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(scheme == .dark ? 0.22 : 0.045), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        case .surface:
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(DeckPalette.surfaceRecessed)
        case .translucent:
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.052))
        }
    }

    @ViewBuilder
    private var trackBorder: some View {
        if style == .recessed {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.black.opacity(0.30), Color.white.opacity(0.10)]
                            : [Color.black.opacity(0.10), Color.white.opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        }
    }
}

/// Shared selectable tactile option card used for appearance modes, menu bar styles, and lighting presets.
struct SelectableOptionCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let selected: Bool
    var cornerRadius: CGFloat = 11
    var horizontalPadding: CGFloat = 8.5
    var verticalPadding: CGFloat = 8.5
    var useSurfaceWhenInactive: Bool = false
    var expandHeight: Bool = false
    var showShadow: Bool = true
    var pressScale: CGFloat = 0.98
    let action: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity, maxHeight: expandHeight ? .infinity : nil, alignment: .topLeading)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                selected
                                    ? DeckPalette.surfaceElevated
                                    : (useSurfaceWhenInactive ? DeckPalette.surface : DeckPalette.surfaceRecessed.opacity(0.62))
                            )
                        if selected || useSurfaceWhenInactive {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(DeckPalette.surfaceSheen(for: scheme, elevated: selected))
                        }
                    }
                )
                .overlay(
                    Group {
                        if selected {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                        } else if useSurfaceWhenInactive || showShadow {
                            SpecularRimBorder(cornerRadius: cornerRadius, lineWidth: 0.85, emphasis: useSurfaceWhenInactive ? 1.0 : 0.9)
                        } else {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(DeckPalette.border, lineWidth: 0.8)
                        }
                    }
                )
                .shadow(
                    color: showShadow && useSurfaceWhenInactive ? DeckPalette.contactShadow(for: scheme).opacity(0.55) : .clear,
                    radius: 1,
                    x: 0,
                    y: 0.8
                )
                .shadow(
                    color: showShadow
                        ? (selected
                            ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.14)
                            : (useSurfaceWhenInactive ? DeckPalette.cardShadow(for: scheme) : .clear))
                        : .clear,
                    radius: selected ? 7 : 4,
                    x: 0,
                    y: 2
                )
        }
        .buttonStyle(TactilePadStyle(scale: pressScale))
    }
}

// MARK: - LED Indicators, Badges & Quiet Status Labels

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

/// Shared spatial anchor capsule badge used across Dashboard cards, Inspector, Popover rows, and Quick Switcher.
struct AnchorBadge: View {
    let label: String
    var icon: String? = nil
    var fontSize: CGFloat = 9.5
    var horizontalPadding: CGFloat = 5.5
    var verticalPadding: CGFloat = 1.5

    var body: some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: max(7.5, fontSize - 1.5)))
            }
            Text(label)
                .font(.system(size: fontSize, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(DeckPalette.accent)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(DeckPalette.accentSoft, in: Capsule())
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

// MARK: - Buttons & Toggles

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
