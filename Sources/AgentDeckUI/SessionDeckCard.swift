import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Unbounded Active Session Card

struct SessionDeckCard: View {
    @Environment(\.colorScheme) private var scheme
    let item: DeckSurfaceSessionItem
    let selected: Bool
    let onSelect: () -> Void
    let onOpenHost: () -> Void

    @State private var isHovered = false
    @State private var openHovered = false

    private var session: DeckSession { item.session }
    private var anchorLabels: [String] { item.anchorLabels }
    private var isFavorite: Bool { item.isFavorite }
    private var ledColor: Color { Color(deckHex: item.stateColorHex) }
    private var isNearWhiteLED: Bool {
        let (r, g, b) = Color.deckRGBComponents(item.stateColorHex)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.82
    }

    private var signal: DeckSessionSignal {
        DeckSessionSignal(session: session)
    }

    private var statusBarFill: Color {
        if isNearWhiteLED && scheme == .light {
            return Color(red: 0.72, green: 0.77, blue: 0.85)
        }
        return ledColor
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                // Top Row: Harness Badge + Attention Rank + Anchor + Relative Time + Pin
                HStack(spacing: 6) {
                    KeycapBadge(
                        text: item.harnessLabel,
                        highlighted: selected,
                        accent: DeckPalette.accent,
                        fontSize: 10
                    )

                    if let rank = item.attentionRank {
                        Text("#\(rank)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(session.state == .error ? DeckPalette.signalRed : DeckPalette.signalAmber)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(DeckPalette.surfaceRecessed, in: Capsule())
                    }

                    if let firstAnchor = anchorLabels.first {
                        AnchorBadge(
                            label: anchorLabels.count > 1 ? "\(firstAnchor) +\(anchorLabels.count - 1)" : firstAnchor
                        )
                    }

                    if let rel = DeckTimeFormatter.shortRelative(session.updatedAt) {
                        Text(rel)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }

                    Spacer(minLength: 4)

                    if isFavorite {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }

                // Title, Workspace & Optional Blocking Summary
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(2)
                        .lineSpacing(1.5)

                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                    }

                    if let blocking = item.blockingSummary {
                        Text(blocking)
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                session.state == .error
                                    ? DeckPalette.signalRed
                                    : (session.state == .waitingInput ? DeckPalette.signalAmber : DeckPalette.textTertiary)
                            )
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 46, alignment: .topLeading)

                Spacer(minLength: 0)

                // Bottom Quiet Status Row + Progressive Open Button
                HStack(spacing: 6) {
                    if signal.hasActiveSignal {
                        QuietStatusLabel(title: signal.compactLabel, dotColor: signal.dotColor, textColor: signal.textColor)
                    } else {
                        Text(signal.compactLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }

                    Spacer(minLength: 2)

                    if (isHovered || selected) && session.host.supportsJump {
                        Button(action: onOpenHost) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(openHovered ? DeckPalette.accent : DeckPalette.textSecondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    openHovered ? DeckPalette.accentSoft : DeckPalette.surfaceRecessed.opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(openHovered ? DeckPalette.accent.opacity(0.35) : DeckPalette.border, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { openHovered = $0 }
                        .help("在 \(session.host.shortLabel) 中打开")
                        .transition(.opacity)
                    } else {
                        Color.clear.frame(width: 22, height: 22)
                    }
                }

                Capsule()
                    .fill(statusBarFill)
                    .frame(height: 2.5)
                    .opacity(0.92)
                    .shadow(
                        color: statusBarFill.opacity(scheme == .dark ? 0.50 : 0.30),
                        radius: 3.5,
                        x: 0,
                        y: -1
                    )
            }
            .padding(11.5)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .background(
                ZStack {
                    selected ? DeckPalette.surfaceElevated : DeckPalette.surface
                    DeckPalette.surfaceSheen(for: scheme, elevated: selected || isHovered)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 11.5, style: .continuous))
            .overlay(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 11.5, lineWidth: 0.9, emphasis: isHovered ? 1.35 : 1.0)
                    }
                }
            )
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.65), radius: 1.2, x: 0, y: 0.8)
            .shadow(
                color: selected
                    ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.16)
                    : DeckPalette.cardShadow(for: scheme),
                radius: selected ? 9 : (isHovered ? 6 : 3),
                x: 0,
                y: selected ? 2.5 : 1.5
            )
        }
        .buttonStyle(TactilePadStyle())
        .onHover { isHovered = $0 }
        .help(item.sessionHelp)
        .accessibilityLabel([item.harnessLabel, session.title, item.subtitle, signal.compactLabel]
            .compactMap { $0 }.joined(separator: " · "))
    }
}
