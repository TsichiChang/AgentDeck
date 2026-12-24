import AppKit
import SwiftUI

// MARK: - Pane 1: General & Menu Bar

struct SettingsGeneralPane: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var loginManager: LaunchAtLoginManager
    @ObservedObject var updater: AppUpdater
    @Binding var appearanceRaw: String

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
                            Button("配置 Mac 顶部灯带…") {
                                navigation.navigate(to: .menuBarLight, highlight: "menubar-light")
                            }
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

            softwareUpdatesCard
                .settingsSearchHighlight(["software-updates"], highlightedID: navigation.highlightedEntryID)
        }
    }

    private var softwareUpdatesCard: some View {
        StudioSectionCard(
            "软件更新",
            subtitle: "当前版本 v\(updater.currentVersion.description)（build \(updater.currentBuildNumber)）· GitHub Releases",
            icon: "arrow.down.circle.fill"
        ) {
            VStack(alignment: .leading, spacing: 11) {
                StudioToggleRow(
                    title: "自动检查更新",
                    subtitle: "启动后与后台定期检查 GitHub Releases 新版本。",
                    isOn: Binding(
                        get: { store.preferences.autoCheckUpdates },
                        set: { value in
                            if store.edit(.autoCheckUpdates(value)) {
                                navigation.showNotice(value ? "已开启自动检查更新" : "已关闭自动检查更新")
                            }
                        }
                    )
                )

                StudioDivider()

                updateStatusContent

                HStack(spacing: 8) {
                    if case .available(let update) = updater.state {
                        if update.canInstallAutomatically {
                            Button {
                                Task { await updater.downloadAndInstallUpdate() }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.to.line")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text("下载并更新到 v\(update.version.description)")
                                }
                            }
                            .buttonStyle(DeckProminentButtonStyle(compact: true))
                        } else {
                            Button("前往 GitHub 下载") {
                                updater.openReleasePage()
                            }
                            .buttonStyle(DeckProminentButtonStyle(compact: true))
                        }

                        if updater.skippedVersion != update.version.description {
                            Button("跳过此版本") {
                                updater.skipAvailableVersion()
                                navigation.showNotice("已忽略 v\(update.version.description) 提醒")
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        Button {
                            Task { await updater.checkForUpdates(manual: true) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(updater.state == .checking ? "正在检查…" : "检查更新")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .disabled(updater.isBusy)
                    }

                    Spacer(minLength: 4)

                    Button("发行说明") {
                        updater.openReleasePage()
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    @ViewBuilder
    private var updateStatusContent: some View {
        switch updater.state {
        case .idle:
            HStack(spacing: 6) {
                Text(updater.lastCheckedAt.map { "上次检查：\($0.formatted(date: .abbreviated, time: .shortened))" } ?? "尚未检查更新。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                Spacer(minLength: 4)
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在连接 GitHub Releases 检查最新版本…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

        case .upToDate(let checkedAt, _):
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.signalGreen)
                Text("已是最新版本（\(checkedAt.formatted(date: .abbreviated, time: .shortened))）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

        case .available(let update):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(DeckPalette.signalGreen)
                        .frame(width: 6, height: 6)
                    Text("发现新版本 \(update.tagName)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if let size = update.formattedSize {
                        Text(size)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    Spacer(minLength: 4)
                    if let published = update.publishedAt {
                        Text(published.formatted(date: .abbreviated, time: .omitted))
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }
                if !update.notes.isEmpty {
                    ScrollView {
                        Text(update.notes)
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 96)
                }
                if !update.canInstallAutomatically {
                    Text("该版本未附带适配当前架构或 SHA-256 校验包，请点击下方按钮前往 GitHub 手动下载。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DeckPalette.signalAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.signalGreen.opacity(0.35), lineWidth: 0.9))

        case .downloading(let update, let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在下载 AgentDeck \(update.tagName)…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer()
                    if let progress {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                }
                if let progress {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(10)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

        case .verifying(let update):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在校验 \(update.tagName) 的 SHA-256 与代码签名…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

        case .installing(let update):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在替换为 \(update.tagName) 并重启 AgentDeck…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(DeckPalette.textPrimary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

        case .failed(let message, _):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.signalAmber)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            .padding(10)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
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
        if status.indicator.count > 0 && status.lightBar == nil {
            return "当前状态的顶部灯带已关闭，改用光点和计数。"
        }
        return "灯带随会话状态变色，空闲时熄灭，配置独立于 MADE90 键盘。"
    }

    private func menuBarStyleCard(_ style: MenuBarDisplayStyle, status: MenuBarStatusSignature) -> some View {
        let selected = store.preferences.menuBarStyle == style
        let (tone, count) = status.indicator
        let previewTone: MenuBarSemanticTone = count > 0 ? tone : .running
        let previewLight = MenuBarLight(tone: previewTone, lighting: store.preferences.menuBarLighting)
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

// MARK: - Pane 3: MADE90 Hardware Lighting

struct SettingsHardwarePane: View {
    @ObservedObject var store: DeckStore
    @ObservedObject var navigation: SettingsNavigationState
    let openLighting: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "MADE90 顶部 201 颗灯带",
                subtitle: store.surfaceSnapshot.keyboardLightStatus == .waiting
                    ? store.ambientMessage
                    : "仅作用于 MelGeek MADE90 键盘，独立于 Mac 屏幕顶部灯带。",
                icon: "sparkles"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "同步到 MADE90 键盘",
                        subtitle: store.preferences.lighting.lightBarSyncHint,
                        isOn: Binding(
                            get: { store.preferences.nativeAmbient },
                            set: { value in store.edit(.nativeAmbient(value)) }
                        )
                    )

                    StudioDivider()

                    StudioToggleRow(
                        title: "跟随会话状态",
                        subtitle: "关闭后 MADE90 顶部灯带不响应会话状态（不影响 Mac 顶部灯带）。",
                        isOn: Binding(
                            get: { store.preferences.ambientEnabled },
                            set: { value in store.edit(.ambientEnabled(value)) }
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
                        Text("调整 MADE90 灯带颜色、优先级与过渡动效")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer(minLength: 6)
                        Button {
                            openLighting()
                        } label: {
                            HStack(spacing: 4) {
                                Text("打开 MADE90 灯光台")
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
