import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

// MARK: - Pane 5: Automation (Global Hotkeys, T3 Hotkeys & Notifications)

struct SettingsAutomationPane: View {
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var feedbackBannerSlice: FeedbackBannerSlice
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var hotkeyCenter: HotkeyCenter
    @ObservedObject var navigation: SettingsNavigationState
    let openQuickSwitcher: () -> Void

    @State private var confirmClearHotkeys = false

    @MainActor
    init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        hotkeyCenter: HotkeyCenter,
        navigation: SettingsNavigationState,
        openQuickSwitcher: @escaping () -> Void
    ) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.feedbackBannerSlice = store.feedbackBannerSlice
        self.permissions = permissions
        self.hotkeyCenter = hotkeyCenter
        self.navigation = navigation
        self.openQuickSwitcher = openQuickSwitcher
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "全局快捷键",
                subtitle: "支持组合键、功能键和数字小键盘。MADE90 改键建议使用 F13–F20。",
                icon: "command.square.fill",
                trailing: {
                    if !hotkeyCenter.allConfiguredBindings(includingDisabledT3: true).isEmpty {
                        Button("解除全部") {
                            confirmClearHotkeys = true
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启用全局快捷键",
                        subtitle: feedbackBannerSlice.hotkeyMessage ?? "关闭后保留已录制的快捷键。",
                        isOn: Binding(
                            get: { preferences.globalHotkeys },
                            set: { value in
                                _ = store.edit(.hotkeys(value))
                            }
                        )
                    )

                    StudioDivider()

                    SettingsHotkeyBindingRow(
                        title: "下一条待处理",
                        subtitle: "按优先级打开会话，重复按下可依次切换。",
                        target: .attentionQueue,
                        hotkeyCenter: hotkeyCenter,
                        onNotice: { navigation.showNotice($0) },
                        extraControl: {
                            Made90PhysicalKeyPicker(
                                mode: preferences.hotkeyBindings.attentionQueueIndicatorMode,
                                inferredKey: preferences.hotkeyBindings.attentionQueue?.inferredKeyCode,
                                onSelectMode: { mode in
                                    _ = store.edit(.setAttentionIndicatorMode(mode))
                                }
                            )
                        }
                    )

                    SettingsHotkeyBindingRow(
                        title: "搜索会话",
                        subtitle: "输入关键词，按回车打开会话。",
                        target: .quickSwitcher,
                        hotkeyCenter: hotkeyCenter,
                        onNotice: { navigation.showNotice($0) },
                        extraControl: {
                            Button("试用") {
                                openQuickSwitcher()
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    )

                    SettingsHotkeyBindingRow(
                        title: "显示或隐藏控制台",
                        target: .toggleDashboard,
                        hotkeyCenter: hotkeyCenter,
                        onNotice: { navigation.showNotice($0) }
                    )

                    HStack(spacing: 8) {
                        Image(systemName: "pin.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.accent)
                        Text(preferences.anchors.isEmpty ? "工作区和会话快捷入口" : "快捷入口 · \(preferences.anchors.count) 个")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("管理入口…") {
                            navigation.navigate(to: .workspaces, highlight: "anchors")
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    .padding(10)
                    .background(DeckPalette.surfaceRecessed.opacity(0.55), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                }
            }
            .settingsSearchHighlight(["global-hotkeys", "quick-switcher"], highlightedID: navigation.highlightedEntryID)

            if preferencesSlice.isT3Enabled {
                t3HotkeysSection
            } else {
                StudioSectionCard(
                    "T3 快捷键",
                    icon: "macwindow"
                ) {
                    HStack {
                        Text("开启 T3 集成后，可为侧边栏会话和命令绑定快捷键。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("设置 T3…") {
                            navigation.navigate(to: .harnesses, highlight: "t3-host-integration")
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            }

            StudioSectionCard(
                "系统通知",
                icon: "bell.badge.fill",
                trailing: {
                    if preferences.notifications && permissions.snapshot.notifications.isGranted {
                        Button("测试通知") {
                            permissions.sendTestNotification { feedback in
                                navigation.showNotice(feedback)
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioToggleRow(
                        title: "接收会话通知",
                        subtitle: "在需要回复、完成或失败时提醒。通知不含会话标题。",
                        isOn: Binding(
                            get: { preferences.notifications },
                            set: { value in store.edit(.notifications(value)) }
                        )
                    )

                    if preferences.notifications && !permissions.snapshot.notifications.isGranted {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.signalAmber)
                            Text("请允许 AgentDeck 发送通知。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                            Spacer()
                            Button("前往授权") {
                                navigation.navigate(to: .permissions, highlight: "perm-notifications")
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                }
            }
            .settingsSearchHighlight(["notifications"], highlightedID: navigation.highlightedEntryID)
        }
        .alert("清空全局快捷键", isPresented: $confirmClearHotkeys) {
            Button("取消", role: .cancel) {}
            Button("全部解除", role: .destructive) {
                if store.edit(.clearAllHotkeys) {
                    navigation.showNotice("已清空全局快捷键")
                }
            }
        } message: {
            Text("这会清除所有已录制的快捷键，包括快捷入口和 T3 快捷键。")
        }
    }

    private var t3HotkeysSection: some View {
        StudioSectionCard(
            "T3 快捷键",
            subtitle: "按侧边栏位置切换会话，或为命令绑定快捷键。",
            icon: "macwindow.badge.plus"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if preferences.hotkeyBindings.hasAnyT3SidebarShortcut && !permissions.snapshot.accessibility.isGranted {
                    HStack(spacing: 8) {
                        Image(systemName: "accessibility")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DeckPalette.signalAmber)
                        Text("切换 T3 侧边栏会话需要「辅助功能」权限。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Spacer()
                        Button("立即授权") {
                            navigation.navigate(to: .permissions, highlight: "perm-accessibility")
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                    }
                    .padding(10)
                    .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                Text("侧边栏会话（⌘1–9）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(1...9, id: \.self) { digit in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("⌘\(digit)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Spacer()
                            }
                            ShortcutRecorderButton(
                                target: .t3Sidebar(digit: digit),
                                hotkeyCenter: hotkeyCenter,
                                compact: true,
                                onNotice: { navigation.showNotice($0) }
                            )
                            if let issue = hotkeyCenter.issuesByTarget[.t3Sidebar(digit: digit)] {
                                Text(issue.message)
                                    .font(.system(size: 10))
                                    .foregroundStyle(DeckPalette.signalRed)
                                    .lineLimit(2)
                            }
                        }
                        .padding(9)
                        .background(DeckPalette.surfaceRecessed.opacity(0.6), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                }

                StudioDivider()

                Text("快捷命令（确认后发送）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                VStack(spacing: 7) {
                    ForEach(Array(preferences.commands.enumerated()), id: \.element.id) { index, cmd in
                        SettingsHotkeyBindingRow(
                            title: "C\(index + 1) · \(cmd.title)",
                            target: .t3HostCommand(cmd.id),
                            hotkeyCenter: hotkeyCenter,
                            onNotice: { navigation.showNotice($0) }
                        )
                        .help(cmd.prompt)
                    }
                }
            }
        }
        .settingsSearchHighlight(["t3-sidebar-hotkeys"], highlightedID: navigation.highlightedEntryID)
    }
}
