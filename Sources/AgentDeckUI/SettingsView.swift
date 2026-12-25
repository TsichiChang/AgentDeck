import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// MARK: - Dedicated Native macOS Settings Window Shell

struct SettingsWindowView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var hotkeyCenter: HotkeyCenter
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var loginManager: LaunchAtLoginManager
    @ObservedObject var harnessOnboarding: HarnessOnboardingController
    @ObservedObject var updater: AppUpdater
    @ObservedObject var visibility: DeckWindowVisibility
    @AppStorage(DeckAppearance.storageKey) private var appearanceRaw = DeckAppearance.system.rawValue
    @FocusState private var searchFocused: Bool
    @State private var hoveredPane: SettingsPane?

    let openQuickSwitcher: () -> Void
    let openLighting: () -> Void

    @MainActor
    init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        hotkeyCenter: HotkeyCenter,
        navigation: SettingsNavigationState,
        loginManager: LaunchAtLoginManager,
        harnessOnboarding: HarnessOnboardingController,
        updater: AppUpdater,
        visibility: DeckWindowVisibility,
        openQuickSwitcher: @escaping () -> Void = {},
        openLighting: @escaping () -> Void
    ) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.permissions = permissions
        self.hotkeyCenter = hotkeyCenter
        self.navigation = navigation
        self.loginManager = loginManager
        self.harnessOnboarding = harnessOnboarding
        self.updater = updater
        self.visibility = visibility
        self.openQuickSwitcher = openQuickSwitcher
        self.openLighting = openLighting
    }

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var permissionSummary: DeckPermissionSummary {
        permissions.requirementsSummary(
            for: preferencesSlice.preferences,
            t3DetectedAvailable: preferencesSlice.t3Available
        )
    }

    private var permissionRequirements: [DeckPermissionRequirement] {
        permissionSummary.requirements
    }

    private var missingPermissionCount: Int {
        permissionSummary.missingCount
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.search(
            navigation.searchQuery,
            includeT3: preferencesSlice.isT3Enabled,
            catalog: harnessOnboarding.harnessCatalog
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 228)

            Rectangle()
                .fill(DeckPalette.border)
                .frame(width: 1)

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 740, minHeight: 560)
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .background(keyboardShortcutHooks)
        .onChange(of: navigation.focusSearchTrigger) { _, _ in
            searchFocused = true
        }
        .onChange(of: navigation.selectedPane) { _, _ in
            hotkeyCenter.endRecording()
        }
    }

    // MARK: - Keyboard Shortcuts (⌘1–⌘8, ⌘F)

    private var keyboardShortcutHooks: some View {
        Group {
            ForEach(SettingsPane.allCases) { pane in
                Button("") {
                    navigation.searchQuery = ""
                    navigation.selectedPane = pane
                }
                .keyboardShortcut(KeyEquivalent(Character(String(pane.shortcutNumber))), modifiers: .command)
            }
            Button("") {
                searchFocused = true
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    // MARK: - Translucent Sidebar

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Search Box below traffic lights
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(searchFocused ? DeckPalette.accent : DeckPalette.textTertiary)

                TextField("搜索设置…", text: $navigation.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = searchResults.first {
                            navigation.navigate(to: first.pane, highlight: first.id)
                        }
                    }
                    .onExitCommand {
                        if !navigation.searchQuery.isEmpty {
                            navigation.searchQuery = ""
                        } else {
                            searchFocused = false
                        }
                    }

                if !navigation.searchQuery.isEmpty {
                    if !searchResults.isEmpty {
                        Text("↩")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    Button {
                        navigation.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索（Esc）")
                } else if !searchFocused {
                    Text("⌘F")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(
                            scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                scheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(searchFocused ? DeckPalette.accent.opacity(0.65) : DeckPalette.borderStrong, lineWidth: searchFocused ? 1.25 : 0.8)
            )
            .padding(.top, 42)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                if !navigation.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sidebarSearchResults
                } else {
                    sidebarNavigationGroups
                }
            }

            StudioDivider()

            // Compact Version Footer (shows signing note only when non-stable)
            HStack(spacing: 6) {
                Text("AgentDeck")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                Text("v\(appVersion)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                Spacer()
                if !permissions.signingStatus.isStable {
                    Text("临时签名")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(
            ZStack {
                StudioVisualEffectView(material: .sidebar, blendingMode: .behindWindow, state: .followsWindowActiveState)
                (scheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.11).opacity(0.50) : Color(red: 0.96, green: 0.96, blue: 0.97).opacity(0.35))
            }
        )
    }

    private var appVersion: String {
        updater.currentVersion.description
    }

    private var sidebarNavigationGroups: some View {
        VStack(alignment: .leading, spacing: 14) {
            sidebarGroup(title: "应用与设备", panes: [.general, .menuBarLight, .hardware, .harnesses, .workspaces])
            sidebarGroup(title: "快捷操作与权限", panes: [.automation, .profiles, .permissions])
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }

    private func sidebarGroup(title: String, panes: [SettingsPane]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textTertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(panes) { pane in
                sidebarRow(pane)
            }
        }
    }

    private func sidebarRow(_ pane: SettingsPane) -> some View {
        let selected = navigation.selectedPane == pane
        let hovered = hoveredPane == pane

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                navigation.selectedPane = pane
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DeckPalette.accent : DeckPalette.textSecondary)
                    .frame(width: 20, height: 20, alignment: .center)

                Text(pane.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                sidebarTrailingBadge(for: pane)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            selected
                                ? (scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
                                : (hovered ? (scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)) : Color.clear)
                        )
                    if selected {
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: scheme == .dark
                                        ? [Color.white.opacity(0.16), Color.white.opacity(0.04)]
                                        : [Color.white.opacity(0.65), Color.black.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(pane.subtitle)
        .onHover { isHovering in
            hoveredPane = isHovering ? pane : (hoveredPane == pane ? nil : hoveredPane)
        }
    }

    @ViewBuilder
    private func sidebarTrailingBadge(for pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            if updater.hasUnignoredUpdate {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DeckPalette.signalGreen)
                        .frame(width: 5.5, height: 5.5)
                    Text("新版本")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DeckPalette.signalGreen)
                }
            }
        case .menuBarLight:
            if preferencesSlice.preferences.menuBarStyle == .lightBar {
                Circle()
                    .fill(DeckPalette.signalGreen)
                    .frame(width: 5.5, height: 5.5)
            }
        case .harnesses:
            if let report = harnessOnboarding.report {
                let installed = report.harnesses.filter { $0.status == .installed }.count
                Text("\(installed)/\(report.harnesses.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(installed == report.harnesses.count ? DeckPalette.signalGreen : DeckPalette.textTertiary)
            }
        case .workspaces:
            SettingsWorkspacesCountBadge(
                surface: store.dashboardSurface,
                preferencesSlice: preferencesSlice
            )
        case .hardware:
            SettingsHardwareSidebarDot(surface: store.dashboardSurface)
        case .profiles:
            if !preferencesSlice.preferences.profiles.isEmpty {
                Text("\(preferencesSlice.preferences.profiles.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
        case .permissions:
            if missingPermissionCount > 0 {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DeckPalette.signalAmber)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(missingPermissionCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.signalAmber)
                }
            }
        default:
            EmptyView()
        }
    }

    private var sidebarSearchResults: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("搜索结果（\(searchResults.count)）")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textTertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            if searchResults.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16))
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text("没有找到匹配的设置")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                    Button("清空搜索") { navigation.searchQuery = "" }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                        .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ForEach(searchResults) { entry in
                    Button {
                        navigation.navigate(to: entry.pane, highlight: entry.id)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: entry.pane.icon)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .frame(width: 18, height: 18)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                    .lineLimit(1)
                                Text(entry.pane.title)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Text(entry.subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(navigation.selectedPane == entry.pane && navigation.highlightedEntryID == entry.id
                                      ? DeckPalette.accentSoft
                                      : (scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.6)))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(DeckPalette.border, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }

    // MARK: - Detail Column

    private var detailColumn: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                detailHeader
                StudioDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        paneContent
                    }
                    .padding(18)
                }
            }
            .background(DeckPalette.canvas)

            if let notice = navigation.inlineNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(deckHex: "22C55E"))
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer(minLength: 4)
                    Button { navigation.inlineNotice = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 3)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: navigation.inlineNotice)
    }

    private var detailHeader: some View {
        let pane = navigation.selectedPane

        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                Image(systemName: pane.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DeckPalette.textPrimary)
            }
            .frame(width: 30, height: 30)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))

            Text(pane.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)

            Spacer(minLength: 8)

            detailHeaderTrailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 13)
        .background(DeckPalette.chrome)
    }

    @ViewBuilder
    private var detailHeaderTrailing: some View {
        switch navigation.selectedPane {
        case .harnesses:
            HStack(spacing: 8) {
                SettingsMonitorStatusPill(monitorStatusSlice: store.monitorStatusSlice)

                Button {
                    Task {
                        await harnessOnboarding.refresh()
                        navigation.showNotice("已更新接入状态")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("重新检测")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(harnessOnboarding.isBusy)
            }

        case .menuBarLight:
            let enabled = preferencesSlice.preferences.menuBarStyle == .lightBar
            QuietStatusLabel(
                title: enabled ? "已开启" : "未开启",
                dotColor: enabled ? DeckPalette.signalGreen : DeckPalette.textTertiary.opacity(0.5),
                textColor: enabled ? DeckPalette.textSecondary : DeckPalette.textTertiary
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(DeckPalette.surfaceRecessed, in: Capsule())
            .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))

        case .hardware:
            SettingsHardwareHeaderBadge(
                surface: store.dashboardSurface,
                feedbackBannerSlice: store.feedbackBannerSlice
            )

        case .permissions:
            HStack(spacing: 8) {
                if missingPermissionCount > 0 {
                    QuietStatusLabel(
                        title: "\(missingPermissionCount) 项待授权",
                        dotColor: DeckPalette.signalAmber,
                        textColor: DeckPalette.signalAmber
                    )
                }

                Button {
                    permissions.refresh(force: true)
                    navigation.showNotice("已更新权限状态")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("重新检测")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var paneContent: some View {
        switch navigation.selectedPane {
        case .general:
            SettingsGeneralPane(
                store: store,
                navigation: navigation,
                loginManager: loginManager,
                updater: updater,
                appearanceRaw: $appearanceRaw
            )
        case .menuBarLight:
            SettingsMenuBarLightPane(
                store: store,
                navigation: navigation
            )
        case .harnesses:
            SettingsHarnessesPane(
                store: store,
                navigation: navigation,
                harnessOnboarding: harnessOnboarding
            )
        case .workspaces:
            SettingsWorkspacesAndAnchorsPane(
                store: store,
                hotkeyCenter: hotkeyCenter,
                navigation: navigation
            )
        case .hardware:
            SettingsHardwarePane(
                store: store,
                navigation: navigation,
                openLighting: openLighting
            )
        case .automation:
            SettingsAutomationPane(
                store: store,
                permissions: permissions,
                hotkeyCenter: hotkeyCenter,
                navigation: navigation,
                openQuickSwitcher: openQuickSwitcher
            )
        case .profiles:
            SettingsProfilesPane(
                store: store,
                navigation: navigation
            )
        case .permissions:
            SettingsPermissionsPane(
                permissions: permissions,
                navigation: navigation,
                permissionRequirements: permissionRequirements
            )
        }
    }
}

// MARK: - Narrow Leaf Observers for Dynamic Settings Chrome

private struct SettingsMonitorStatusPill: View {
    @ObservedObject var monitorStatusSlice: MonitorStatusSlice

    var body: some View {
        QuietStatusLabel(
            title: monitorStatusSlice.isMonitorConnected ? "监控已连接" : "监控未连接",
            dotColor: monitorStatusSlice.isMonitorConnected ? DeckPalette.signalGreen : DeckPalette.signalAmber,
            textColor: monitorStatusSlice.isMonitorConnected ? DeckPalette.textSecondary : DeckPalette.signalAmber
        )
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }
}

private struct SettingsHardwareSidebarDot: View {
    @ObservedObject var surface: DashboardSurfaceModel

    var body: some View {
        let status = surface.snapshot.keyboardLightStatus
        if status == .waiting || status == .connected {
            Circle()
                .fill(status == .connected ? DeckPalette.signalGreen : DeckPalette.signalAmber)
                .frame(width: 5.5, height: 5.5)
        }
    }
}

private struct SettingsHardwareHeaderBadge: View {
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var feedbackBannerSlice: FeedbackBannerSlice

    var body: some View {
        let status = surface.snapshot.keyboardLightStatus
        SettingsHardwareStatusBadge(
            label: status.title,
            enabled: status == .waiting,
            active: status == .connected,
            help: feedbackBannerSlice.ambientMessage
        )
    }
}

private struct SettingsWorkspacesCountBadge: View {
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var preferencesSlice: DeckPreferencesSlice

    private var totalCount: Int {
        var seen = Set(preferencesSlice.preferences.projects.map(\.path))
        if preferencesSlice.isT3Enabled && preferencesSlice.preferences.watchAllT3Projects {
            for project in preferencesSlice.discoveredProjects {
                seen.insert(project.path)
            }
        }
        for session in surface.snapshot.sessions {
            seen.insert(session.project.path)
        }
        return seen.count
    }

    var body: some View {
        if totalCount > 0 {
            Text("\(totalCount)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(DeckPalette.textTertiary)
        }
    }
}
