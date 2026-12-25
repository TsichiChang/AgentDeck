import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

struct DashboardView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var ui: DeckViewState
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var commandGateSlice: CommandGateSlice
    @ObservedObject private var monitorStatusSlice: MonitorStatusSlice
    let editCommands: () -> Void
    var openWorkspacesSettings: () -> Void = {}

    @MainActor
    init(
        store: DeckStore,
        surface: DashboardSurfaceModel? = nil,
        ui: DeckViewState,
        editCommands: @escaping () -> Void,
        openWorkspacesSettings: @escaping () -> Void = {}
    ) {
        self.store = store
        self.surface = surface ?? store.dashboardSurface
        self.ui = ui
        self.preferencesSlice = store.preferencesSlice
        self.commandGateSlice = store.commandGateSlice
        self.monitorStatusSlice = store.monitorStatusSlice
        self.editCommands = editCommands
        self.openWorkspacesSettings = openWorkspacesSettings
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    private var allProjects: [DeckProject] {
        var result = preferences.projects
        var seen = Set(result.map(\.path))
        if preferencesSlice.isT3Enabled && preferences.watchAllT3Projects {
            for project in preferencesSlice.discoveredProjects where seen.insert(project.path).inserted {
                result.append(project)
            }
        }
        for session in surface.snapshot.sessions where seen.insert(session.project.path).inserted {
            result.append(session.project)
        }
        return result
    }

    var selectedItem: DeckSurfaceSessionItem? {
        if let selectedID = surface.selectedSessionID,
           let match = surface.items.first(where: { $0.id == selectedID }) {
            return match
        }
        return surface.board.selection.map { surface.snapshot.projectedItem(for: $0) }
    }

    private var selectedSession: DeckSession? {
        selectedItem?.session ?? surface.board.selection
    }

    private var canCreateNewT3Session: Bool {
        commandGateSlice.enabledActionHosts.contains(.t3)
    }

    private var canUseQuickCommandsOnSelectedSession: Bool {
        guard let session = selectedSession, !session.isStale else { return false }
        return commandGateSlice.enabledActionHosts.contains(session.host.kind)
            && session.host.supportsSessionHostAction
    }

    private let sessionColumns = Array(repeating: GridItem(.flexible(), spacing: 11), count: 3)

    var body: some View {
        HStack(spacing: 0) {
            // Left Unbounded Active Session Stage
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    toolbarRow
                    activeSessionStage
                    if !ui.newMode && canUseQuickCommandsOnSelectedSession {
                        HostActionDeckView(
                            commands: preferences.commands,
                            commandHotkeys: preferences.hotkeyBindings.t3Commands,
                            showHotkeys: preferences.globalHotkeys,
                            disabled: selectedSession == nil || selectedSession?.isStale == true || commandGateSlice.isSending,
                            onTriggerCommand: { store.input(.command($0)) },
                            onEditCommands: editCommands
                        )
                    }
                    if surface.snapshot.sessions.isEmpty && monitorStatusSlice.lastRefresh != nil && monitorStatusSlice.errors.isEmpty {
                        emptySessionsBanner
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(DeckPalette.border)
                .frame(width: 1)

            // Right Session Inspector & Composer
            ScrollView {
                SessionInspectorPanel(
                    ui: ui,
                    selectedItem: selectedItem,
                    hasVisibleItems: !surface.items.isEmpty,
                    projectFilter: surface.projectFilter,
                    allProjects: allProjects,
                    canCreateNewT3Session: canCreateNewT3Session,
                    canUseQuickCommandsOnSelectedSession: canUseQuickCommandsOnSelectedSession,
                    isSending: commandGateSlice.isSending,
                    onToggleFavorite: { store.toggleFavorite($0) },
                    onOpenSelection: { store.openSelection() },
                    onOpenNewSessionInHost: { path in
                        Task {
                            await store.openNewSessionInHost(workspacePath: path, preferredHost: .t3)
                        }
                    },
                    onPrepareNew: { project, prompt in
                        store.prepareNew(project: project, prompt: prompt)
                    },
                    onPrepareSend: { prompt in
                        store.prepareSend(prompt)
                    }
                )
                .padding(16)
            }
            .frame(width: 332)
            .background(DeckPalette.inspector, ignoresSafeAreaEdges: [])
            .clipped()
        }
    }

    // MARK: - Top Filter, Attention Queue & Sort Row

    private var toolbarRow: some View {
        let count = surface.visibleSessions.count
        let total = surface.snapshot.sessions.count
        return HStack(spacing: 10) {
            Menu {
                Button {
                    store.filter = nil
                } label: {
                    HStack {
                        Text("全部工作区")
                        if surface.projectFilter == nil { Image(systemName: "checkmark") }
                    }
                }
                if !allProjects.isEmpty {
                    Divider()
                    ForEach(allProjects) { project in
                        Button {
                            store.filter = project.id
                        } label: {
                            HStack {
                                Text(project.name)
                                if surface.projectFilter == project.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                    Text(activeProjectName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(1)
                    Text(count == total ? "\(count)" : "\(count)/\(total)")
                        .help("显示 \(count) 个会话，共 \(total) 个")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(DeckPalette.surfaceRecessed, in: Capsule())
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(DeckPalette.surfaceElevated)
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                )
                .overlay(SpecularRimBorder(cornerRadius: 9, lineWidth: 0.9, emphasis: 1.15))
                .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.8)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()

            if surface.activeHostKinds.count > 1 || surface.hostFilter != nil {
                Menu {
                    Button {
                        store.hostFilter = nil
                    } label: {
                        HStack {
                            Text("全部来源")
                            if surface.hostFilter == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(surface.activeHostKinds) { hostKind in
                        Button {
                            store.hostFilter = hostKind
                        } label: {
                            HStack {
                                Text(hostKind.displayName)
                                if surface.hostFilter == hostKind { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6.5) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Text(surface.hostFilter?.displayName ?? "全部来源")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6.5)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(DeckPalette.surfaceElevated)
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                        }
                    )
                    .overlay(SpecularRimBorder(cornerRadius: 9, lineWidth: 0.9, emphasis: 1.15))
                    .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.8)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if surface.activeHarnesses.count > 1 || surface.harnessFilter != nil {
                SegmentedPillBar(style: .surface, spacing: 3, padding: 2.5, cornerRadius: 8.5) {
                    harnessFilterPill(title: "全部", selected: surface.harnessFilter == nil) {
                        store.harnessFilter = nil
                    }
                    ForEach(surface.activeHarnesses) { harness in
                        harnessFilterPill(
                            title: surface.snapshot.harnessCatalog.shortLabel(for: harness),
                            selected: surface.harnessFilter == harness
                        ) {
                            store.harnessFilter = (surface.harnessFilter == harness) ? nil : harness
                        }
                    }
                }
            }

            Spacer()

            if !surface.snapshot.attentionQueue.isEmpty {
                Button {
                    _ = store.activateNextAttentionSession()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(surface.snapshot.unseenErrorCount > 0 ? DeckPalette.signalRed : DeckPalette.signalAmber)
                            .frame(width: 5.5, height: 5.5)
                        Text("下一条待处理 (\(surface.snapshot.attentionQueue.count))")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("打开下一条待处理会话")
            }

            Button {
                store.prioritize()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("按优先级排序")
                }
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .help("按置顶、待处理与工作中优先级重新排列")
        }
    }

    private func harnessFilterPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 4)
                .background(
                    selected ? DeckPalette.surfaceElevated : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private var activeProjectName: String {
        guard let filter = surface.projectFilter,
              let project = allProjects.first(where: { $0.id == filter }) else {
            return "全部工作区"
        }
        return project.name
    }

    // MARK: - Unbounded Active Session Stage

    private var activeSessionStage: some View {
        let snapshot = surface.snapshot
        let projectedItems = surface.items
        return VStack(alignment: .leading, spacing: 11) {
            if snapshot.ambientEnabled {
                AmbientLightBarView(
                    live: store.ambientLive,
                    snapshot: snapshot,
                    height: 9,
                    showBezel: true,
                    ambientGlow: true
                )
            }

            if !projectedItems.isEmpty {
                LazyVGrid(columns: sessionColumns, spacing: 11) {
                    ForEach(projectedItems) { item in
                        let selected = item.id == surface.selectedSessionID

                        SessionDeckCard(
                            item: item,
                            selected: selected,
                            onSelect: {
                                ui.newMode = false
                                store.selectSession(item.id, acknowledge: true)
                            },
                            onOpenHost: {
                                store.openSession(item.session)
                            }
                        )
                    }
                }
            } else if !snapshot.sessions.isEmpty {
                Text("当前筛选下没有会话")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
        .padding(12)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(scheme == .dark ? DeckPalette.surfaceRecessed : DeckPalette.surfaceRecessed.opacity(0.75))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.black.opacity(scheme == .dark ? 0.24 : 0.045),
                                Color.clear,
                                Color.white.opacity(scheme == .dark ? 0.015 : 0.25)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.black.opacity(0.32), Color.white.opacity(0.09)]
                            : [Color.black.opacity(0.10), Color.white.opacity(0.80)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.95
                )
        )
    }

    private var emptySessionsBanner: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DeckPalette.accentSoft)
                Image(systemName: "rectangle.stack.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DeckPalette.accent)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("暂无活跃会话")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text("启动已接入的 Agent 后，会话会出现在这里。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }
            Spacer()
            Button("管理工作区…", action: openWorkspacesSettings)
                .buttonStyle(DeckProminentButtonStyle(compact: true))
            Button("刷新") { store.input(.refresh) }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
        }
        .padding(14)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }
}
