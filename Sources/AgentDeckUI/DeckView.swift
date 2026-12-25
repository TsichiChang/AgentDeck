import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// Observable UI state also works with standalone Command Line Tools SDKs without SwiftUI macros.
package final class DeckViewState: ObservableObject {
    @Published package var tab = 0
    @Published package var prompt = ""
    @Published package var newMode = false
    @Published package var newProject: UUID?

    package init() {}
}

public enum DeckTab: Int, CaseIterable, Identifiable, Sendable {
    case dashboard = 0
    case commands = 1
    case lighting = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .dashboard: "控制台"
        case .commands: "命令"
        case .lighting: "灯光"
        }
    }

    public var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2.fill"
        case .commands: "command"
        case .lighting: "sparkles"
        }
    }

    public static func availableTabs(t3Enabled: Bool) -> [DeckTab] {
        t3Enabled ? [.dashboard, .commands, .lighting] : [.dashboard, .lighting]
    }
}

package struct DeckView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var commandGateSlice: CommandGateSlice
    @ObservedObject var ui: DeckViewState
    @ObservedObject var visibility: DeckWindowVisibility
    @ObservedObject var permissions: DeckPermissionsMonitor
    let onOpenSettings: (SettingsPane) -> Void
    @AppStorage(DeckAppearance.storageKey) private var appearanceRaw = DeckAppearance.system.rawValue
    @Namespace private var tabNamespace
    @State private var hoveredTab: DeckTab?

    @MainActor package init(
        store: DeckStore,
        ui: DeckViewState? = nil,
        visibility: DeckWindowVisibility? = nil,
        permissions: DeckPermissionsMonitor? = nil,
        initialTab: Int = 0,
        onOpenSettings: @escaping (SettingsPane) -> Void = { _ in }
    ) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.commandGateSlice = store.commandGateSlice
        if let ui {
            self.ui = ui
        } else {
            let state = DeckViewState()
            state.tab = initialTab
            self.ui = state
        }
        self.visibility = visibility ?? DeckWindowVisibility()
        self.permissions = permissions ?? DeckPermissionsMonitor()
        self.onOpenSettings = onOpenSettings
    }

    private var missingPermissionCount: Int {
        permissions.requirementsSummary(
            for: preferencesSlice.preferences,
            t3DetectedAvailable: preferencesSlice.t3Available
        ).missingCount
    }

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var availableTabs: [DeckTab] {
        DeckTab.availableTabs(t3Enabled: preferencesSlice.isT3Enabled)
    }

    package var body: some View {
        ZStack {
            DeckPalette.canvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .zIndex(10)
                StudioDivider()
                    .zIndex(10)

                ZStack(alignment: .bottom) {
                    activeTabContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    DeckToastOverlay(
                        feedbackBannerSlice: store.feedbackBannerSlice,
                        monitorStatusSlice: store.monitorStatusSlice,
                        onDismissMessage: { store.message = nil }
                    )
                }
                .clipped()

                DeckStatusBar(
                    surface: store.dashboardSurface,
                    monitorStatusSlice: store.monitorStatusSlice,
                    feedbackBannerSlice: store.feedbackBannerSlice,
                    missingPermissionCount: missingPermissionCount,
                    onRefresh: { store.input(.refresh) },
                    onOpenPermissions: { onOpenSettings(.permissions) },
                    onOpenLighting: {
                        withAnimation(.easeInOut(duration: 0.16)) { ui.tab = DeckTab.lighting.rawValue }
                    }
                )
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 900, minHeight: 640)
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .sheet(item: Binding(get: { commandGateSlice.intent }, set: { if $0 == nil { store.cancelIntent() } })) { intent in
            ConfirmationSheet(intent: intent, onCancel: { store.cancelIntent() }, onConfirm: { store.confirm(intent) })
                .preferredColorScheme(appearance.colorScheme)
        }
        .onChange(of: preferencesSlice.isT3Enabled) { _, enabled in
            if !enabled {
                ui.newMode = false
                if ui.tab == DeckTab.commands.rawValue {
                    ui.tab = DeckTab.dashboard.rawValue
                }
            }
        }
    }

    // MARK: - Active Tab Content

    @ViewBuilder
    private var activeTabContent: some View {
        let requested = DeckTab(rawValue: ui.tab) ?? .dashboard
        let effective = (!preferencesSlice.isT3Enabled && requested == .commands) ? .dashboard : requested
        switch effective {
        case .dashboard:
            DashboardView(
                store: store,
                ui: ui,
                editCommands: { withAnimation(.easeInOut(duration: 0.16)) { ui.tab = DeckTab.commands.rawValue } },
                openWorkspacesSettings: { onOpenSettings(.workspaces) }
            )
        case .commands:
            CommandsView(store: store)
        case .lighting:
            LightingView(store: store)
        }
    }

    // MARK: - Unified Top Navigation Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            brandCluster
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            tabPillBar
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            telemetryAndActions
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 78)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(
            ZStack {
                DeckPalette.chrome
                DeckPalette.surfaceSheen(for: scheme)
            }
        )
    }

    private var brandCluster: some View {
        HStack(spacing: 9) {
            BrandEmblem(size: 26)

            Text("AgentDeck")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
        }
    }

    private var tabPillBar: some View {
        SegmentedPillBar(style: .recessed, spacing: 3, padding: 3.5, cornerRadius: 11.5) {
            ForEach(availableTabs) { tab in
                let active = ui.tab == tab.rawValue
                let hovered = hoveredTab == tab
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                        ui.tab = tab.rawValue
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        active ? DeckPalette.textPrimary : (hovered ? DeckPalette.textPrimary.opacity(0.85) : DeckPalette.textSecondary)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if active {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(DeckPalette.surfaceElevated)
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                            }
                            .overlay(SpecularRimBorder(cornerRadius: 8, lineWidth: 0.85, emphasis: 1.25))
                            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.65), radius: 1.2, x: 0, y: 1)
                            .shadow(color: DeckPalette.cardShadow(for: scheme), radius: 3.5, x: 0, y: 1.5)
                            .matchedGeometryEffect(id: "activeDeckTab", in: tabNamespace)
                        } else if hovered {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DeckPalette.surfaceElevated.opacity(0.45))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isHovering in
                    hoveredTab = isHovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
            }
        }
    }

    private var telemetryAndActions: some View {
        HStack(spacing: 8) {
            DeckTopBarTelemetry(
                surface: store.dashboardSurface,
                onSelectError: {
                    if store.selectNextSession(matching: \.hasUnseenError) != nil {
                        ui.newMode = false
                        withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                    }
                },
                onSelectPending: {
                    if store.selectNextSession(matching: { $0.state == .waitingInput }) != nil {
                        ui.newMode = false
                        withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                    }
                },
                onSelectRunning: {
                    if store.selectNextSession(matching: { $0.state == .working }) != nil {
                        ui.newMode = false
                        withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                    }
                }
            )

            // Appearance quick cycle
            Button {
                appearanceRaw = appearance.next.rawValue
            } label: {
                toolbarSquareIcon(systemName: appearance.icon, foreground: DeckPalette.textSecondary)
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .help("外观：\(appearance.title)（点击切换）")

            // Refresh trigger
            Button {
                store.input(.refresh)
            } label: {
                toolbarSquareIcon(
                    systemName: "arrow.clockwise",
                    foreground: DeckPalette.textPrimary,
                    weight: .semibold
                )
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .help("刷新会话和工作区（⌘R）")

            // Dedicated Settings Window button (⌘,)
            Button {
                onOpenSettings(missingPermissionCount > 0 ? .permissions : .general)
            } label: {
                ZStack(alignment: .topTrailing) {
                    toolbarSquareIcon(systemName: "gearshape", foreground: DeckPalette.textSecondary)
                    if missingPermissionCount > 0 {
                        Circle()
                            .fill(DeckPalette.signalAmber)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(Circle().strokeBorder(DeckPalette.chrome, lineWidth: 1.2))
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .help(missingPermissionCount > 0 ? "打开设置（有 \(missingPermissionCount) 项权限待处理 · ⌘,）" : "设置（⌘,）")
        }
    }

    private var toolbarButtonBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DeckPalette.surfaceElevated)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
        }
    }

    private func toolbarSquareIcon(systemName: String, foreground: Color, weight: Font.Weight = .medium) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 12, weight: weight))
            .foregroundStyle(foreground)
            .frame(width: 28, height: 28)
            .background(toolbarButtonBackground)
            .overlay(SpecularRimBorder(cornerRadius: 8, lineWidth: 0.85, emphasis: 1.1))
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.8)
    }
}

// MARK: - Narrowly Observed Top-Bar Telemetry, Toast & Status Bar

private struct DeckTopBarTelemetry: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var surface: DashboardSurfaceModel
    let onSelectError: () -> Void
    let onSelectPending: () -> Void
    let onSelectRunning: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            if surface.errorCount > 0 {
                telemetryCounter(
                    label: "失败",
                    dotColor: DeckPalette.signalRed,
                    count: surface.errorCount,
                    tooltip: "\(surface.errorCount) 个未查看的失败会话（点击定位）",
                    action: onSelectError
                )
            }
            if surface.pendingCount > 0 {
                telemetryCounter(
                    label: "待处理",
                    dotColor: DeckPalette.signalAmber,
                    count: surface.pendingCount,
                    tooltip: "\(surface.pendingCount) 个等待输入会话（点击定位）",
                    action: onSelectPending
                )
            }
            if surface.runningCount > 0 {
                telemetryCounter(
                    label: "工作中",
                    dotColor: DeckPalette.signalBlue,
                    count: surface.runningCount,
                    tooltip: "\(surface.runningCount) 个运行中会话（点击定位）",
                    action: onSelectRunning
                )
            }
        }
    }

    private func telemetryCounter(label: String, dotColor: Color, count: Int, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DeckPalette.textSecondary)
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText())
                    .foregroundStyle(DeckPalette.textPrimary)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4.5)
            .background(
                ZStack {
                    Capsule().fill(DeckPalette.surfaceElevated)
                    Capsule().fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                }
            )
            .overlay(
                Capsule()
                    .strokeBorder(DeckPalette.specularStroke(for: scheme, emphasis: 1.05), lineWidth: 0.85)
            )
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.45), radius: 1, x: 0, y: 0.8)
        }
        .buttonStyle(TactilePadStyle(scale: 0.96))
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

private struct DeckToastOverlay: View {
    @ObservedObject var feedbackBannerSlice: FeedbackBannerSlice
    @ObservedObject var monitorStatusSlice: MonitorStatusSlice
    let onDismissMessage: () -> Void

    var body: some View {
        Group {
            if feedbackBannerSlice.message != nil || !monitorStatusSlice.errors.isEmpty {
                VStack(spacing: 6) {
                    if let message = feedbackBannerSlice.message {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(DeckPalette.accent)
                            Text(message)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            Button(action: onDismissMessage) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .frame(width: 20, height: 20)
                                    .background(DeckPalette.surfaceRecessed, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(DeckPalette.accent.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
                    }

                    if !monitorStatusSlice.errors.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.orange)
                            Text(monitorStatusSlice.errors.joined(separator: "  ·  "))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.40), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: feedbackBannerSlice.message)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: monitorStatusSlice.errors)
    }
}

private struct DeckStatusBar: View {
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var monitorStatusSlice: MonitorStatusSlice
    @ObservedObject var feedbackBannerSlice: FeedbackBannerSlice
    let missingPermissionCount: Int
    let onRefresh: () -> Void
    let onOpenPermissions: () -> Void
    let onOpenLighting: () -> Void

    private var showsKeyboardStatus: Bool {
        let status = surface.snapshot.keyboardLightStatus
        return status == .waiting || status == .connected
    }

    private var isVisible: Bool {
        !monitorStatusSlice.errors.isEmpty
            || monitorStatusSlice.lastRefresh == nil
            || missingPermissionCount > 0
            || showsKeyboardStatus
    }

    var body: some View {
        if isVisible {
            VStack(spacing: 0) {
                StudioDivider()
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        if !monitorStatusSlice.errors.isEmpty {
                            Button(action: onRefresh) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(DeckPalette.signalAmber)
                                        .frame(width: 6, height: 6)
                                    Text("同步失败，点击重试")
                                        .foregroundStyle(DeckPalette.signalAmber)
                                }
                            }
                            .buttonStyle(.plain)
                        } else if monitorStatusSlice.lastRefresh == nil {
                            Text("正在同步会话…")
                                .foregroundStyle(DeckPalette.textTertiary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        if missingPermissionCount > 0 {
                            statusBadge(
                                "待授权 \(missingPermissionCount)",
                                dotColor: DeckPalette.signalAmber,
                                prominent: true,
                                help: "点击打开权限与安全设置",
                                action: onOpenPermissions
                            )
                        }
                        if showsKeyboardStatus {
                            let status = surface.snapshot.keyboardLightStatus
                            let ready = status == .connected
                            statusBadge(
                                status.title,
                                dotColor: ready ? DeckPalette.signalGreen : DeckPalette.signalAmber,
                                prominent: !ready,
                                help: feedbackBannerSlice.ambientMessage,
                                action: onOpenLighting
                            )
                        }
                    }
                }
                .font(.system(size: 11))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(DeckPalette.chrome)
            }
        }
    }

    private func statusBadge(_ label: String, dotColor: Color, prominent: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(label)
                    .font(.system(size: 10.5, weight: prominent ? .medium : .regular))
                    .foregroundStyle(prominent ? DeckPalette.textPrimary : DeckPalette.textSecondary)
            }
            .padding(.horizontal, prominent ? 7.5 : 4)
            .padding(.vertical, 2)
            .background(prominent ? DeckPalette.surfaceRecessed : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(prominent ? DeckPalette.border : .clear, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
