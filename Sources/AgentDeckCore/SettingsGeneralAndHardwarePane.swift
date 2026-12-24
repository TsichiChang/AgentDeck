import AppKit
import SwiftUI

// MARK: - Pane 1: General & Menu Bar

struct SettingsGeneralPane: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var loginManager: LaunchAtLoginManager
    @Binding var appearanceRaw: String
    let openLighting: () -> Void

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            StudioSectionCard(
                "外观",
                icon: "paintbrush.fill"
            ) {
                HStack(spacing: 10) {
                    ForEach(DeckAppearance.allCases) { mode in
                        appearanceOptionCard(mode)
                    }
                }
            }
            .settingsSearchHighlight(["appearance"], highlightedID: navigation.highlightedEntryID)

            StudioSectionCard(
                "菜单栏样式",
                icon: "menubar.rectangle"
            ) {
                let status = MenuBarStatusSignature(snapshot: store.surfaceSnapshot)
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(MenuBarDisplayStyle.allCases) { style in
                            menuBarStyleCard(style, status: status)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if store.preferences.menuBarStyle == .lightBar {
                        HStack {
                            Text(lightBarHint(status))
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                            Spacer(minLength: 4)
                            Button("调整灯效…", action: openLighting)
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    }
                }
            }
            .settingsSearchHighlight(["menubar-style"], highlightedID: navigation.highlightedEntryID)

            StudioSectionCard(
                "启动",
                icon: "power.circle.fill"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启动时打开控制台",
                        subtitle: "关闭此选项后，启动时只显示菜单栏图标。",
                        isOn: Binding(
                            get: { store.preferences.openWindowOnLaunch },
                            set: { value in
                                if store.edit(.openWindowOnLaunch(value)) {
                                    navigation.showNotice(value ? "已设为启动时打开控制台" : "启动时仅显示菜单栏图标")
                                }
                            }
                        )
                    )

                    StudioDivider()

                    StudioToggleRow(
                        title: "登录时自动启动",
                        subtitle: loginManager.requiresApproval
                            ? "请在「系统设置 → 通用 → 登录项」中允许 AgentDeck"
                            : nil,
                        isOn: Binding(
                            get: { loginManager.isEnabled },
                            set: { value in loginManager.setEnabled(value) }
                        )
                    )

                    if let note = loginManager.statusNote {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.accent)
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if loginManager.requiresApproval {
                                Button("打开登录项") { loginManager.openLoginItemsSettings() }
                                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                            }
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }
            .settingsSearchHighlight(["launch-window", "login-item"], highlightedID: navigation.highlightedEntryID)
        }
    }

    private func appearanceOptionCard(_ mode: DeckAppearance) -> some View {
        let selected = appearance == mode
        return Button {
            appearanceRaw = mode.rawValue
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    switch mode {
                    case .light:
                        appearanceThumbnail(dark: false)
                    case .dark:
                        appearanceThumbnail(dark: true)
                    case .system:
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                appearanceThumbnail(dark: false)
                                    .frame(width: geo.size.width * 0.5)
                                    .clipped()
                                appearanceThumbnail(dark: true)
                                    .frame(width: geo.size.width * 0.5)
                                    .clipped()
                            }
                        }
                    }
                }
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(selected ? DeckPalette.accent : DeckPalette.borderStrong, lineWidth: selected ? 1.5 : 0.8)
                )

                HStack(spacing: 5) {
                    Image(systemName: mode.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? DeckPalette.accent : DeckPalette.textSecondary)
                    Text(mode.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.accent)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(selected ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.62))
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 11, lineWidth: 0.8, emphasis: 0.9)
                    }
                }
            )
            .shadow(color: selected ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.14) : .clear, radius: 7, x: 0, y: 2)
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
    }

    private func appearanceThumbnail(dark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Color(dark ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.145, alpha: 1) : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Spacer()
                }
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(dark ? Color.white.opacity(0.10) : Color.white)
                        .frame(height: 18)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08))
                        .frame(height: 18)
                }
            }
            .padding(6)
        }
    }

    private func lightBarHint(_ status: MenuBarStatusSignature) -> String {
        if reduceTransparency { return "系统已开启“降低透明度”，改用光点和计数。" }
        if !store.preferences.ambientEnabled || (status.indicator.count > 0 && status.lightBar == nil) {
            return "当前灯效已关闭，改用光点和计数。"
        }
        return "灯带随会话状态变色，空闲时熄灭。"
    }

    private func menuBarStyleCard(_ style: MenuBarDisplayStyle, status: MenuBarStatusSignature) -> some View {
        let selected = store.preferences.menuBarStyle == style
        let (tone, count) = status.indicator
        let previewTone: MenuBarSemanticTone = count > 0 ? tone : .running
        let previewLight = MenuBarLight(tone: previewTone, lighting: store.preferences.lighting)
        let tint = Color(deckHex: previewLight?.rule.color ?? "2484FF")

        return Button {
            _ = store.edit(.menuBarStyle(style))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                // Realistic mini macOS Menu Bar slice preview
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: previewTone == .error || previewTone == .waiting ? "command.square.fill" : "command.square")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                            if style == .smartCount || style == .statusDot {
                                Circle()
                                    .fill(Color(nsColor: previewTone.dotColor ?? .systemBlue))
                                    .frame(width: 4.8, height: 4.8)
                                    .offset(x: 2, y: -1.5)
                            }
                        }
                        if style.showsCount {
                            Text(count > 0 ? "\(count)" : "2")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(DeckPalette.surface)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.7))

                    Text("19:42")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6.5)
                .background {
                    ZStack {
                        scheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.055)
                        if style == .lightBar {
                            LinearGradient(
                                colors: [tint.opacity(0.94), tint.opacity(0.45), tint.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .mask(
                                LinearGradient(
                                    colors: [.white.opacity(0.3), .white, .white.opacity(0.3)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(style.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.accent)
                        }
                    }
                    Text(style.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(8.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(selected ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.62))
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 11, lineWidth: 0.8, emphasis: 0.9)
                    }
                }
            )
            .shadow(color: selected ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.14) : .clear, radius: 7, x: 0, y: 2)
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
        .accessibilityLabel(style.title)
        .accessibilityHint(style.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Pane 4: MADE90 Hardware

struct SettingsHardwarePane: View {
    @ObservedObject var store: DeckStore
    @ObservedObject var navigation: SettingsNavigationState
    let openLighting: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "MADE90 顶部灯带",
                subtitle: store.surfaceSnapshot.keyboardLightStatus == .waiting ? store.ambientMessage : nil,
                icon: "sparkles"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "同步会话灯效",
                        subtitle: store.preferences.lighting.lightBarSyncHint,
                        isOn: Binding(
                            get: { store.preferences.nativeAmbient },
                            set: { value in store.edit(.nativeAmbient(value)) }
                        )
                    )

                    if store.preferences.nativeAmbient {
                        AmbientLightBarView(
                            live: store.ambientLive,
                            snapshot: store.surfaceSnapshot,
                            height: 14,
                            showBezel: true
                        )
                    }

                    StudioDivider()

                    HStack(spacing: 8) {
                        Text("调整颜色、优先级和过渡效果")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer(minLength: 6)
                        Button {
                            openLighting()
                        } label: {
                            HStack(spacing: 4) {
                                Text("打开灯光页")
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                    }
                }
            }
            .settingsSearchHighlight(["made90-ambient"], highlightedID: navigation.highlightedEntryID)

            Made90KeyMatrixSectionCard(
                isEnabled: Binding(
                    get: { store.preferences.lighting.keyMatrixEnabled },
                    set: { value in store.edit(.keyMatrixEnabled(value)) }
                ),
                backgroundColorHex: store.preferences.lighting.keyMatrixBackgroundColor,
                boundKeyCount: store.surfaceSnapshot.keyColors.count,
                onSelectPresetHex: { hex in
                    _ = store.edit(.keyMatrixBackgroundColor(hex))
                },
                onPickCustomHex: { hex in
                    _ = store.edit(.keyMatrixBackgroundColor(hex))
                }
            )
            .settingsSearchHighlight(["made90-key-matrix"], highlightedID: navigation.highlightedEntryID)
        }
    }
}
