import AppKit
import SwiftUI

// Observable UI state also works with standalone Command Line Tools SDKs without SwiftUI macros.
final class DeckViewState: ObservableObject {
    @Published var tab = 0
    @Published var prompt = ""
    @Published var newMode = false
    @Published var newProject: UUID?
    @Published var projectPath = ""
    @Published var profileName = ""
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

struct DeckView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    @ObservedObject var visibility: DeckWindowVisibility
    @ObservedObject var permissions: DeckPermissionsMonitor
    let onOpenSettings: (SettingsPane) -> Void
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue
    @Namespace private var tabNamespace
    @State private var hoveredTab: DeckTab?

    @MainActor init(
        store: DeckStore,
        ui: DeckViewState? = nil,
        visibility: DeckWindowVisibility? = nil,
        permissions: DeckPermissionsMonitor? = nil,
        initialTab: Int = 0,
        onOpenSettings: @escaping (SettingsPane) -> Void = { _ in }
    ) {
        self.store = store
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
        DeckPermissionRequirement
            .evaluate(
                snapshot: permissions.snapshot,
                preferences: store.preferences,
                t3DetectedAvailable: store.t3Availability.isAvailable
            )
            .filter(\.needsAttention)
            .count
    }

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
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

                    if store.message != nil || !store.errors.isEmpty {
                        toastOverlay
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .clipped()
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: store.message)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: store.errors)

                StudioDivider()
                statusBar
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 900, minHeight: 640)
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .sheet(item: Binding(get: { store.intent }, set: { if $0 == nil { store.cancelIntent() } })) { intent in
            ConfirmationSheet(intent: intent, onCancel: { store.cancelIntent() }, onConfirm: { store.confirm(intent) })
                .preferredColorScheme(appearance.colorScheme)
        }
        .onChange(of: store.isT3Enabled) { _, enabled in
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
        let effective = (!store.isT3Enabled && requested == .commands) ? .dashboard : requested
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
        HStack(spacing: 3) {
            ForEach(store.availableTabs) { tab in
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
        .padding(3.5)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(scheme == .dark ? 0.22 : 0.045), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11.5, style: .continuous)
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
        )
    }

    private var telemetryAndActions: some View {
        HStack(spacing: 8) {
            // Adaptive live telemetry counters: hidden when 0, labeled & prioritized by urgency when active
            HStack(spacing: 5) {
                if store.errorCount > 0 {
                    telemetryCounter(
                        label: "失败",
                        dotColor: DeckPalette.signalRed,
                        count: store.errorCount,
                        tooltip: "\(store.errorCount) 个未查看的失败会话（点击定位）"
                    ) {
                        if store.selectNextSession(matching: \.hasUnseenError) != nil {
                            ui.newMode = false
                            withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                        }
                    }
                }
                if store.pendingCount > 0 {
                    telemetryCounter(
                        label: "待处理",
                        dotColor: DeckPalette.signalAmber,
                        count: store.pendingCount,
                        tooltip: "\(store.pendingCount) 个等待输入会话（点击定位）"
                    ) {
                        if store.selectNextSession(matching: { $0.state == .waitingInput }) != nil {
                            ui.newMode = false
                            withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                        }
                    }
                }
                if store.runningCount > 0 {
                    telemetryCounter(
                        label: "工作中",
                        dotColor: DeckPalette.signalBlue,
                        count: store.runningCount,
                        tooltip: "\(store.runningCount) 个运行中会话（点击定位）"
                    ) {
                        if store.selectNextSession(matching: { $0.state == .working }) != nil {
                            ui.newMode = false
                            withAnimation(.easeInOut(duration: 0.14)) { ui.tab = DeckTab.dashboard.rawValue }
                        }
                    }
                }
            }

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
                Group {
                    if store.isRefreshing && visibility.isVisible {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                            .frame(width: 28, height: 28)
                            .background(toolbarButtonBackground)
                            .overlay(SpecularRimBorder(cornerRadius: 8, lineWidth: 0.85, emphasis: 1.1))
                            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.8)
                    } else {
                        toolbarSquareIcon(
                            systemName: "arrow.clockwise",
                            foreground: store.isRefreshing ? DeckPalette.accent : DeckPalette.textPrimary,
                            weight: .semibold
                        )
                    }
                }
            }
            .buttonStyle(TactilePadStyle(scale: 0.94))
            .disabled(store.isRefreshing)
            .help("刷新工作区目录 (⌘R)")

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
            .help(missingPermissionCount > 0 ? "打开设置（有 \(missingPermissionCount) 项权限待处理 · ⌘,）" : "打开设置窗口 (⌘,)")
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

    // MARK: - Floating Toast Banner

    private var toastOverlay: some View {
        VStack(spacing: 6) {
            if let message = store.message {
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
                    Button { store.message = nil } label: {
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

            if !store.errors.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.orange)
                    Text(store.errors.joined(separator: "  ·  "))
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
    }

    // MARK: - Quiet Contextual Status Bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                if store.isRefreshing {
                    if visibility.isVisible {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                    }
                    Text("正在同步…")
                        .foregroundStyle(DeckPalette.textSecondary)
                } else if !store.errors.isEmpty {
                    Button {
                        store.input(.refresh)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(DeckPalette.signalAmber)
                                .frame(width: 6, height: 6)
                            Text("同步异常 · 点击重试")
                                .foregroundStyle(DeckPalette.signalAmber)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(store.lastRefresh != nil ? "已同步 · \(store.sessions.count) 个会话" : "等待首次同步")
                        .foregroundStyle(DeckPalette.textTertiary)
                        .monospacedDigit()
                        .help(store.lastRefresh.map { "上次同步 \($0.formatted(date: .omitted, time: .standard))" } ?? "等待连接 T3 Code")
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if missingPermissionCount > 0 {
                    statusBadge("待授权 \(missingPermissionCount)", dotColor: DeckPalette.signalAmber, prominent: true, help: "点击打开权限与安全设置") {
                        onOpenSettings(.permissions)
                    }
                }
                if store.preferences.nativeAmbient || store.preferences.lighting.keyMatrixEnabled {
                    let ready = store.isAmbientHardwareActive
                    let badgeTitle = store.preferences.lighting.keyMatrixEnabled
                        ? (ready ? "201+97 LED" : "MADE90 未就绪")
                        : (ready ? "201-LED" : "201-LED 未就绪")
                    statusBadge(
                        badgeTitle,
                        dotColor: ready ? DeckPalette.signalGreen : DeckPalette.signalAmber,
                        prominent: !ready,
                        help: store.ambientMessage
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) { ui.tab = DeckTab.lighting.rawValue }
                    }
                }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(DeckPalette.chrome)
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

// MARK: - High-Trust Confirmation Sheet

struct ConfirmationSheet: View {
    @Environment(\.colorScheme) private var scheme
    let intent: ActionIntent
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isNewSession: Bool {
        if case .new = intent.target { return true }
        return false
    }

    private var targetProjectName: String {
        switch intent.target {
        case .existing(_, _, let project), .new(let project):
            return project.name
        }
    }

    private var targetThreadTitle: String? {
        switch intent.target {
        case .existing(_, let title, _): return title
        case .new: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DeckPalette.surfaceRecessed)
                    Image(systemName: isNewSession ? "plus.bubble" : "paperplane")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                }
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(isNewSession ? "确认新建 T3 会话" : "确认发送指令到 T3")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text("目标已锁定，不会随焦点切换变化")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
                Spacer()
            }

            // Target Summary Card
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.accent)
                Text(targetProjectName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                if let title = targetThreadTitle {
                    Text("/")
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt Preview
            VStack(alignment: .leading, spacing: 6) {
                Text("指令内容")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                ScrollView {
                    Text(intent.prompt)
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(minHeight: 110, maxHeight: 230)
                .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
            }

            // Safety note
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .padding(.top, 1)
                Text("发送后由 T3 按当前项目的权限和会话设置执行。若会话正在运行，消息将排队进入下一轮。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

            StudioDivider()

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button {
                    onConfirm()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isNewSession ? "plus.circle.fill" : "paperplane.fill")
                            .font(.system(size: 12))
                        Text(isNewSession ? "确认新建" : "确认发送")
                        Text("⌘↩")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(tint: DeckPalette.accent))
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 500)
        .background(DeckPalette.surface)
    }
}
