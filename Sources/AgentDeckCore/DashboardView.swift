import SwiftUI

struct DashboardView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var ui: DeckViewState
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
        self.editCommands = editCommands
        self.openWorkspacesSettings = openWorkspacesSettings
    }

    private var prompt: String { ui.prompt }
    private var newMode: Bool {
        get { ui.newMode }
        nonmutating set { ui.newMode = newValue }
    }
    private var newProject: UUID? {
        get { ui.newProject }
        nonmutating set { ui.newProject = newValue }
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

    private var canUseQuickCommandsOnSelectedSession: Bool {
        store.canSendHostAction(to: selectedSession)
    }

    private let sessionColumns = Array(repeating: GridItem(.flexible(), spacing: 11), count: 3)
    private let commandColumns = Array(repeating: GridItem(.flexible(), spacing: 9), count: 4)

    var body: some View {
        HStack(spacing: 0) {
            // Left Unbounded Active Session Stage
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    toolbarRow
                    activeSessionStage
                    if !newMode && canUseQuickCommandsOnSelectedSession {
                        commandDeckSection
                    }
                    if surface.snapshot.sessions.isEmpty && store.lastRefresh != nil && store.errors.isEmpty {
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
                inspectorPanel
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
                if !store.allProjects.isEmpty {
                    Divider()
                    ForEach(store.allProjects) { project in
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
                HStack(spacing: 3) {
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
                .padding(2.5)
                .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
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
              let project = store.allProjects.first(where: { $0.id == filter }) else {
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
                                newMode = false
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
                // Subtle recessed tray inner top shadow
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

    // MARK: - Symmetric 4x2 Host Action Deck

    private var commandDeckSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("快捷命令")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                Spacer()
            }

            let commandsDisabled = selectedSession == nil || selectedSession?.isStale == true || store.isSending
            LazyVGrid(columns: commandColumns, spacing: 9) {
                ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                    HostActionPad(
                        index: index,
                        hotkeyDisplay: store.preferences.hotkeyBindings.t3Commands[command.id]?.displayString,
                        showHotkey: store.preferences.globalHotkeys,
                        title: command.title,
                        promptPreview: command.prompt,
                        disabled: commandsDisabled,
                        action: { store.input(.command(index)) }
                    )
                }

                // 8th pad: symmetric Edit Host Actions utility keycap
                EditCommandsPad(action: editCommands)
            }
        }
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

    // MARK: - Right Inspector & Prompt Composer

    private var inspectorPanel: some View {
        let showComposer = (newMode && store.canCreateNewT3Session)
            || (!newMode && canUseQuickCommandsOnSelectedSession)

        return VStack(alignment: .leading, spacing: 15) {
            if store.canCreateNewT3Session {
                inspectorModeBar
            }

            if newMode && store.canCreateNewT3Session {
                newSessionCard
            } else if let item = selectedItem {
                selectedSessionCard(item)
            } else if !surface.items.isEmpty {
                noSelectionCard
            }

            if showComposer {
                StudioDivider()
                composerCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inspectorModeBar: some View {
        HStack(spacing: 3) {
            inspectorModePill(title: "当前会话", icon: "cpu", active: !newMode) {
                withAnimation(.easeInOut(duration: 0.16)) { newMode = false }
            }
            inspectorModePill(title: "新建会话", icon: "plus.circle", active: newMode) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    newMode = true
                    if newProject == nil {
                        newProject = selectedSession?.project.id ?? surface.projectFilter ?? store.allProjects.first?.id
                    }
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("新建 T3 会话（⌘N）")
        }
        .padding(3)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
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
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.black.opacity(0.28), Color.white.opacity(0.09)]
                            : [Color.black.opacity(0.09), Color.white.opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        )
    }

    private func inspectorModePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background {
                if active {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(DeckPalette.surfaceElevated)
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                    .overlay(SpecularRimBorder(cornerRadius: 7.5, lineWidth: 0.85, emphasis: 1.2))
                    .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1.2, x: 0, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func selectedSessionCard(_ item: DeckSurfaceSessionItem) -> some View {
        let session = item.session
        let isFav = item.isFavorite
        let pending = session.pendingBlockers.count
        let isWaiting = session.state == .waitingInput
        let isFailed = session.hasUnseenError || session.state == .error
        let signal = DeckSessionSignal(session: session)

        let metaItems = [
            session.branchLabel,
            session.model,
            DeckTimeFormatter.shortRelative(session.updatedAt)
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 11) {
            // Status + Harness + Constant Anchor Badges + Pin
            HStack(spacing: 8) {
                QuietStatusLabel(title: signal.detailLabel, dotColor: signal.dotColor, textColor: signal.textColor)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(DeckPalette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.8))

                KeycapBadge(text: item.harnessLabel, fontSize: 10)

                ForEach(Array(item.anchorLabels.enumerated()), id: \.offset) { _, label in
                    HStack(spacing: 3) {
                        Image(systemName: "pin.square.fill")
                            .font(.system(size: 8.5))
                        Text(label)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(DeckPalette.accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(DeckPalette.accentSoft, in: Capsule())
                }

                Spacer()

                Button {
                    store.toggleFavorite(session)
                } label: {
                    Image(systemName: isFav ? "pin.fill" : "pin")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isFav ? DeckPalette.accent : DeckPalette.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(
                            isFav ? DeckPalette.accentSoft : DeckPalette.surfaceRecessed,
                            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(isFav ? DeckPalette.accent.opacity(0.35) : DeckPalette.border, lineWidth: 0.9)
                        )
                }
                .buttonStyle(TactilePadStyle(scale: 0.94))
                .help(isFav ? "取消置顶" : "置顶该会话")
            }

            // Title + Compact Inline Metadata
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !metaItems.isEmpty {
                    Text(metaItems.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(2)
                        .help("上次更新 \(DeckTimeFormatter.compact(session.updatedAt))")
                }

                if let workspacePath = session.workspacePath {
                    Text(workspacePath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            // Critical-Moment Contextual Banner (hidden when session is calm/running normally)
            if isWaiting {
                inspectorCallout(
                    icon: "exclamationmark.triangle.fill",
                    iconColor: DeckPalette.signalAmber,
                    title: pending > 0 ? "\(pending) 项请求需要回复" : "等待你的回复",
                    detail: session.displaySummary ?? "请在原会话中处理。AgentDeck 不会自动批准。"
                )
            } else if isFailed {
                inspectorCallout(
                    icon: "exclamationmark.octagon.fill",
                    iconColor: DeckPalette.signalRed,
                    title: "执行失败",
                    detail: session.displaySummary ?? "打开原会话查看错误详情。"
                )
            }

            if session.host.supportsJump {
                Button {
                    store.openSelection()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square.fill")
                            .font(.system(size: 12.5))
                        Text("在 \(session.host.shortLabel) 中打开")
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(fullWidth: true, compact: true))
            } else {
                inspectorCallout(
                    icon: "eye",
                    iconColor: DeckPalette.textSecondary,
                    title: "\(session.host.displayName) 仅支持查看状态",
                    detail: "请在原应用中打开会话。"
                )
            }
        }
    }

    private func inspectorCallout(icon: String, iconColor: Color, title: String, detail: String) -> some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(iconColor)
                .frame(width: 2.5)
                .padding(.vertical, 9)
                .padding(.leading, 9)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(iconColor)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(DeckPalette.surface)
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 11, lineWidth: 0.85, emphasis: 1.05))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.45), radius: 1.5, x: 0, y: 1)
    }

    private var newSessionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("目标工作区")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DeckPalette.textSecondary)

            Menu {
                Button("选择工作区") { ui.newProject = nil }
                if !store.allProjects.isEmpty {
                    Divider()
                    ForEach(store.allProjects) { project in
                        Button {
                            ui.newProject = project.id
                        } label: {
                            HStack {
                                Text(project.name)
                                if ui.newProject == project.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.accent)
                    Text(store.allProjects.first(where: { $0.id == ui.newProject })?.name ?? "选择 T3 工作区…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ui.newProject == nil ? DeckPalette.textTertiary : DeckPalette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)

            if let selectedProject = store.allProjects.first(where: { $0.id == ui.newProject }) {
                Button {
                    Task {
                        await store.openNewSessionInHost(workspacePath: selectedProject.path, preferredHost: .t3)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5))
                        Text("在 T3 中打开工作区")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }

            Text("创建前需确认工作区和指令。")
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }

    private var noSelectionCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 22))
                .foregroundStyle(DeckPalette.textTertiary)
            Text("选择左侧会话查看详情。")
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }

    private var composerCard: some View {
        let canSend = !store.isSending
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (newMode
                ? store.allProjects.contains(where: { $0.id == newProject })
                : (selectedSession != nil && selectedSession?.isStale != true))

        return VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .topLeading) {
                if ui.prompt.isEmpty {
                    Text(newMode ? "描述要完成的任务…" : "输入指令…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $ui.prompt)
                    .accessibilityLabel(newMode ? "初始指令" : "发送指令")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 108, maxHeight: 150)
            }
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(DeckPalette.inputWell)
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.black.opacity(scheme == .dark ? 0.22 : 0.035), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.black.opacity(0.32), Color.white.opacity(0.11)]
                                : [Color.black.opacity(0.13), Color.black.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.95
                    )
            )

            HStack(spacing: 10) {
                if !ui.prompt.isEmpty {
                    Button("清空") { ui.prompt = "" }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .buttonStyle(.plain)
                }
                Button {
                    if newMode, let project = store.allProjects.first(where: { $0.id == newProject }) {
                        store.prepareNew(project: project, prompt: prompt)
                    } else if !newMode {
                        store.prepareSend(prompt)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: newMode ? "sparkles" : "paperplane.fill")
                            .font(.system(size: 11.5))
                        Text(newMode ? "创建会话…" : "发送指令…")
                        Spacer(minLength: 4)
                        Text("⌘↩")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(
                    tint: DeckPalette.accent,
                    fullWidth: true
                ))
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}

// MARK: - Unbounded Active Session Card

private struct SessionDeckCard: View {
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
                // Top Row: Harness Badge + Attention Rank + Relative Time + Pin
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
                        Text(anchorLabels.count > 1 ? "\(firstAnchor) +\(anchorLabels.count - 1)" : firstAnchor)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(DeckPalette.accentSoft, in: Capsule())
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

// MARK: - Host Action Pad (C1–C7) & Utility Edit Keycap

private struct HostActionPad: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let hotkeyDisplay: String?
    let showHotkey: Bool
    let title: String
    let promptPreview: String
    let disabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    KeycapBadge(text: "C\(index + 1)", fontSize: 10)
                    Spacer()
                    if isHovered && !disabled {
                        if showHotkey, let hotkeyDisplay {
                            Text(hotkeyDisplay)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(DeckPalette.textSecondary)
                        } else {
                            Image(systemName: "paperplane")
                                .font(.system(size: 9.5))
                                .foregroundStyle(DeckPalette.accent)
                        }
                    }
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(disabled ? DeckPalette.textTertiary : DeckPalette.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isHovered && !disabled ? DeckPalette.surfaceElevated : DeckPalette.surface)
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme, elevated: isHovered && !disabled))
                }
            )
            .overlay(
                Group {
                    if isHovered && !disabled {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(DeckPalette.accent.opacity(0.55), lineWidth: 1.05)
                    } else {
                        SpecularRimBorder(cornerRadius: 11, lineWidth: 0.9, emphasis: 1.0)
                    }
                }
            )
            .shadow(
                color: disabled ? .clear : DeckPalette.contactShadow(for: scheme).opacity(0.55),
                radius: 1,
                x: 0,
                y: 0.8
            )
            .shadow(
                color: disabled ? .clear : DeckPalette.cardShadow(for: scheme),
                radius: isHovered ? 6 : 3,
                x: 0,
                y: 1.5
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.975))
        .disabled(disabled)
        .opacity(disabled ? 0.56 : 1)
        .onHover { isHovered = $0 }
        .help(promptPreview)
    }
}

private struct EditCommandsPad: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isHovered ? DeckPalette.accent : DeckPalette.textSecondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                Text("编辑命令…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovered ? DeckPalette.accent : DeckPalette.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(isHovered ? DeckPalette.accentSoft.opacity(0.5) : DeckPalette.surfaceRecessed.opacity(0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(
                        isHovered ? DeckPalette.accent.opacity(0.45) : DeckPalette.borderStrong,
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.975))
        .onHover { isHovered = $0 }
        .help("前往「命令」标签自定义 7 个快捷命令键")
    }
}
