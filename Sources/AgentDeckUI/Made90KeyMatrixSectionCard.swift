import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

/// Narrow leaf observer for MADE90 master-card hardware status subtitle so parent lighting editors
/// remain insulated from unrelated monitor and feedback ticks.
struct Made90KeyboardLightSubtitleView: View {
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var feedbackBannerSlice: FeedbackBannerSlice
    let defaultSubtitle: String

    var body: some View {
        Text(
            surface.snapshot.keyboardLightStatus == .waiting
                ? feedbackBannerSlice.ambientMessage
                : defaultSubtitle
        )
        .font(.system(size: 11.5))
        .foregroundStyle(DeckPalette.textSecondary)
    }
}

/// Shared MADE90 97-key matrix status light card used by both `LightingView` and `SettingsHardwarePane`.
struct Made90KeyMatrixSectionCard: View {
    static let backgroundPresets: [(title: String, hex: String)] = [
        ("纯黑", "000000"),
        ("深灰", "0E1117"),
        ("深蓝", "0B1320"),
        ("暖灰", "171412")
    ]

    @Binding var isEnabled: Bool
    let backgroundColorHex: String
    let surface: DashboardSurfaceModel
    let onSelectPresetHex: (String) -> Void
    let onPickCustomHex: (String) -> Void

    var body: some View {
        StudioSectionCard(
            "按键背光",
            subtitle: "关闭按键背光控制或退出应用后，恢复原厂背光。",
            icon: "keyboard.fill",
            trailing: {
                Made90BoundKeyCountBadge(surface: surface, isEnabled: isEnabled)
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "用按键显示状态",
                    subtitle: "已绑定的按键显示对应状态，其余按键使用下方底色。",
                    isOn: $isEnabled
                )

                StudioDivider()

                HStack(spacing: 10) {
                    Text("其他按键底色")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)

                    ForEach(Self.backgroundPresets, id: \.hex) { preset in
                        let active = backgroundColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                        Button {
                            onSelectPresetHex(preset.hex)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color(deckHex: preset.hex))
                                    .frame(width: 8, height: 8)
                                    .overlay(Circle().strokeBorder(DeckPalette.borderStrong, lineWidth: 0.75))
                                Text(preset.title)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5)
                            .background(
                                active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(active ? DeckPalette.accent : DeckPalette.border, lineWidth: active ? 1.2 : 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    ColorPicker("", selection: Binding(
                        get: { Color(deckHex: backgroundColorHex) },
                        set: { value in onPickCustomHex(value.deckHex) }
                    ), supportsOpacity: false)
                    .labelsHidden()

                    Text("#\(backgroundColorHex)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
            }
        }
    }
}

private struct Made90BoundKeyCountBadge: View {
    @ObservedObject var surface: DashboardSurfaceModel
    let isEnabled: Bool

    var body: some View {
        QuietStatusLabel(
            title: isEnabled ? "已绑定 \(surface.snapshot.keyColors.count) 个按键" : "原厂背光",
            dotColor: isEnabled ? DeckPalette.signalGreen : DeckPalette.textTertiary.opacity(0.45),
            textColor: DeckPalette.textSecondary
        )
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }
}
