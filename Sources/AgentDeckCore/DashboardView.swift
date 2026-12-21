import SwiftUI

struct DashboardView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    let editCommands: () -> Void
    var openWorkspacesSettings: () -> Void = {}

    private var prompt: String { ui.prompt }
    private var newMode: Bool {
        get { ui.newMode }
        nonmutating set { ui.newMode = newValue }
    }
    private var newProject: UUID? {
        get { ui.newProject }
        nonmutating set { ui.newProject = newValue }
    }

    private let slotColumns = Array(repeating: GridItem(.flexible(), spacing: 11), count: 3)
    private let commandColumns = Array(repeating: GridItem(.flexible(), spacing: 9), count: 4)
    private let commandHotkeyLetters = ["Q", "W", "E", "R", "T", "Y", "U"]

    var body: some View {
        HStack(spacing: 0) {
            // Left Main Command Deck Stage
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    toolbarRow
                    superdockStage
                    if !newMode && store.canUseQuickCommandsOnSelection {
                        commandDeckSection
                    }
                    if store.sessions.isEmpty && !store.isRefreshing {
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

    // MARK: - Top Filter & Sort Row

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            Menu {
                Button {
                    store.filter = nil
                } label: {
                    HStack {
                        Text("全部项目")
                        if store.filter == nil { Image(systemName: "checkmark") }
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
                                if store.filter == project.id { Image(systemName: "checkmark") }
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
                    Text("\(store.visible.count)")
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

            if store.activeHostKinds.count > 1 || store.hostFilter != nil {
                Menu {
                    Button {
                        store.hostFilter = nil
                    } label: {
                        HStack {
                            Text("全部宿主")
                            if store.hostFilter == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(store.activeHostKinds) { hostKind in
                        Button {
                            store.hostFilter = hostKind
                        } label: {
                            HStack {
                                Text(hostKind.displayName)
                                if store.hostFilter == hostKind { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6.5) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Text(store.hostFilter?.displayName ?? "全部宿主")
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

            Spacer()

            if store.pageCount > 1 {
                HStack(spacing: 4) {
                    Button { store.input(.previousPage) } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 24, height: 24)
                            .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.page == 0)
                    .opacity(store.page == 0 ? 0.38 : 1)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("上一页 (⌘[)")

                    Text("\(store.page + 1) / \(store.pageCount)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(minWidth: 34)
                        .multilineTextAlignment(.center)

                    Button { store.input(.nextPage) } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 24, height: 24)
                            .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.page + 1 >= store.pageCount)
                    .opacity(store.page + 1 >= store.pageCount ? 0.38 : 1)
                    .keyboardShortcut("]", modifiers: .command)
                    .help("下一页 (⌘])")
                }
            }

            Button {
                store.prioritize()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("优先排序")
                }
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .help("按置顶、待处理与工作中优先级重新排列")
        }
    }

    private var activeProjectName: String {
        guard let filter = store.filter,
              let project = store.allProjects.first(where: { $0.id == filter }) else {
            return "全部项目"
        }
        return project.name
    }

    // MARK: - Machined Concentric Console Stage

    private var superdockStage: some View {
        let currentSlots = store.slots
        let currentFrame = store.frame
        return VStack(alignment: .leading, spacing: 11) {
            if store.preferences.followSlot != -1 {
                AmbientLightBarView(
                    live: store.ambientLive,
                    lightingConfig: store.preferences.lighting,
                    sessions: store.sessions,
                    followSlot: store.preferences.followSlot,
                    fallbackHex: currentFrame.ambient,
                    height: 9,
                    showBezel: true,
                    ambientGlow: true
                )
            }

            // 3x2 Agent Slot Grid
            LazyVGrid(columns: slotColumns, spacing: 11) {
                ForEach(0..<SessionBoard.size, id: \.self) { index in
                    let session = currentSlots[index]
                    let lightHex = currentFrame.slots[index].color
                    let selected = session != nil && session?.id == store.selectedID
                    let boundProject = store.page == 0 ? store.preferences.slotProject(at: index) : nil
                    let isFavorite = session.map { store.preferences.favorites.contains($0.id) } ?? false

                    SlotPadCard(
                        index: index,
                        page: store.page,
                        session: session,
                        lightHex: lightHex,
                        selected: selected,
                        boundProject: boundProject,
                        isFavorite: isFavorite,
                        t3Enabled: store.isT3Enabled,
                        onSelect: {
                            newMode = false
                            if session != nil { store.input(.slot(index)) }
                            else { store.activateSlot(index) }
                        },
                        onOpenT3: {
                            if store.page == 0 {
                                store.activateSlot(index)
                            } else if let session {
                                store.openSession(session)
                            } else {
                                store.activateSlot(index)
                            }
                        }
                    )
                }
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

    // MARK: - Symmetric 4x2 Command Macro Deck

    private var commandDeckSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("快捷命令")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                Spacer()
            }

            let commandsDisabled = store.selection == nil || store.selection?.isStale == true || store.isSending
            LazyVGrid(columns: commandColumns, spacing: 9) {
                ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                    CommandMacroPad(
                        index: index,
                        hotkeyLetter: commandHotkeyLetters.indices.contains(index) ? commandHotkeyLetters[index] : nil,
                        showHotkey: store.preferences.globalHotkeys,
                        title: command.title,
                        promptPreview: command.prompt,
                        disabled: commandsDisabled,
                        action: { store.input(.command(index)) }
                    )
                }

                // 8th slot: symmetric Edit Commands utility keycap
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
                Text("当前没有活跃的 Agent 会话")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text("启动已接入的 Claude Code、Codex、Antigravity 或 Pi 会话后将在此实时展示。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }
            Spacer()
            Button("配置项目…", action: openWorkspacesSettings)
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
            || (!newMode && store.canUseQuickCommandsOnSelection)

        return VStack(alignment: .leading, spacing: 15) {
            if store.canCreateNewT3Session {
                inspectorModeBar
            }

            if newMode && store.canCreateNewT3Session {
                newSessionCard
            } else if let session = store.selection {
                selectedSessionCard(session)
            } else {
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
                        newProject = store.selection?.project.id ?? store.filter ?? store.allProjects.first?.id
                    }
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("切换到新建 T3 会话模式 (⌘N)")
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

    private func selectedSessionCard(_ session: DeckSession) -> some View {
        let isFav = store.preferences.favorites.contains(session.id)
        let pending = session.pendingBlockers.count
        let isWaiting = session.state == .waitingInput
        let isFailed = session.hasUnseenError || session.state == .error
        let signal = DeckSessionSignal(session: session)

        let metaItems: [String] = {
            var parts = [session.harness.shortLabel, session.host.displayName, session.project.name]
            if let model = session.model, !model.isEmpty {
                parts.append(model)
            }
            if let rel = DeckTimeFormatter.shortRelative(session.updatedAt) {
                parts.append(rel)
            }
            return parts
        }()

        return VStack(alignment: .leading, spacing: 11) {
            // Status + Slot + Pin
            HStack(spacing: 8) {
                QuietStatusLabel(title: signal.detailLabel, dotColor: signal.dotColor, textColor: signal.textColor)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(DeckPalette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.8))

                if let slotNum = store.selectedSlotNumber {
                    KeycapBadge(text: "A\(slotNum)", fontSize: 10)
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

                Text(metaItems.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(2)
                    .help("最近更新：\(DeckTimeFormatter.compact(session.updatedAt))")
            }

            // Critical-Moment Contextual Banner (hidden when session is calm/running normally)
            if isWaiting {
                inspectorCallout(
                    icon: "exclamationmark.triangle.fill",
                    iconColor: DeckPalette.signalAmber,
                    title: pending > 0 ? "有 \(pending) 项待审批 / 输入请求" : "等待你的回复",
                    detail: session.summary ?? "请在原始会话宿主中核对并处理，AgentDeck 不会自动批准。"
                )
            } else if isFailed {
                inspectorCallout(
                    icon: "exclamationmark.octagon.fill",
                    iconColor: DeckPalette.signalRed,
                    title: "会话执行异常",
                    detail: session.summary ?? "建议打开会话宿主查看错误详情并决定重试或调整指令。"
                )
            } else if session.isStale {
                inspectorCallout(
                    icon: "wifi.exclamationmark",
                    iconColor: DeckPalette.textSecondary,
                    title: "观测信号已丢失",
                    detail: "进程心跳或观测通道暂时中断。"
                )
            }

            // Primary Host-routed jump action (or status-only notice when terminal lacks public CLI)
            if session.host.supportsJump {
                Button {
                    store.openSelection()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square.fill")
                            .font(.system(size: 12.5))
                        Text("在 \(session.host.displayName) 中打开")
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(fullWidth: true, compact: true))
            } else {
                inspectorCallout(
                    icon: "eye",
                    iconColor: DeckPalette.textSecondary,
                    title: "宿主：\(session.host.displayName)",
                    detail: DeckHost.statusOnlyHint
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
            Text("选择目标工程")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DeckPalette.textSecondary)

            Menu {
                Button("选择项目") { ui.newProject = nil }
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
                    Text(store.allProjects.first(where: { $0.id == ui.newProject })?.name ?? "请选择 T3 项目…")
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
                        Text("在 T3 Code 打开工程准备新会话")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }

            Text("填写下方初始指令后点击创建，系统将先弹出目标确认对话框并在启动后自动跳转。")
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
            Text("未选择会话")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
            Text("点击左侧 A1–A6 槽位或按 ⌘1–6 选择要控制的 T3 会话。")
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
                : (store.selection != nil && store.selection?.isStale != true))

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(newMode ? "初始指令" : "发送指令")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Spacer()
                if !ui.prompt.isEmpty {
                    Button("清空") { ui.prompt = "" }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .buttonStyle(.plain)
                }
            }

            ZStack(alignment: .topLeading) {
                if ui.prompt.isEmpty {
                    Text(newMode ? "输入新会话的初始任务指令…" : "输入要发送给当前会话的指令…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $ui.prompt)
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

// MARK: - Tactile Agent Slot Card (A1–A6)

private struct SlotPadCard: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let page: Int
    let session: DeckSession?
    let lightHex: String
    let selected: Bool
    let boundProject: DeckProject?
    let isFavorite: Bool
    let t3Enabled: Bool
    let onSelect: () -> Void
    let onOpenT3: () -> Void

    @State private var isHovered = false
    @State private var openHovered = false

    private var ledColor: Color { Color(deckHex: lightHex) }
    private var isNearWhiteLED: Bool {
        let (r, g, b) = Color.deckRGBComponents(lightHex)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.82
    }

    private var signal: DeckSessionSignal? {
        session.map { DeckSessionSignal(session: $0) }
    }

    private var statusText: String {
        signal?.compactLabel ?? (boundProject != nil ? "待新建" : "空闲槽位")
    }

    private var hasActiveSignal: Bool {
        signal?.hasActiveSignal ?? false
    }

    private var statusBarFill: Color {
        guard session != nil else { return DeckPalette.borderStrong }
        if isNearWhiteLED && scheme == .light {
            return Color(red: 0.72, green: 0.77, blue: 0.85)
        }
        return ledColor
    }

    private var quietDotColor: Color {
        signal?.dotColor ?? DeckPalette.textTertiary.opacity(0.45)
    }

    private var quietStatusColor: Color {
        signal?.textColor ?? DeckPalette.textTertiary
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                // Top Row: Keycap + Metadata + Pin
                HStack(spacing: 6) {
                    KeycapBadge(
                        text: "A\(index + 1)",
                        highlighted: selected,
                        accent: DeckPalette.accent,
                        fontSize: 10.5
                    )

                    if let boundProject, session != nil {
                        Text(boundProject.name)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(DeckPalette.surfaceRecessed, in: Capsule())
                    } else if let rel = DeckTimeFormatter.shortRelative(session?.updatedAt) {
                        Text(rel)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    } else if page == 0 {
                        Text("⌘\(index + 1)")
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

                // Title & Project
                if let session {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .lineLimit(2)
                            .lineSpacing(1.5)
                            .frame(height: 34, alignment: .topLeading)

                        Text("\(session.harness.shortLabel) · \(session.host.shortLabel) · \(session.project.name)")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(boundProject?.name ?? ((isHovered && t3Enabled) ? "点击切到 T3" : "空闲槽位"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(boundProject != nil ? DeckPalette.textPrimary : DeckPalette.textTertiary)
                            .lineLimit(1)
                        if boundProject != nil {
                            Text((isHovered && t3Enabled) ? "点击在 T3 新建会话" : "已绑定工程")
                                .font(.system(size: 11))
                                .foregroundStyle(DeckPalette.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(height: 50, alignment: .topLeading)
                }

                Spacer(minLength: 0)

                // Bottom Quiet Status Row + Progressive Open Button (revealed on hover or selection)
                HStack(spacing: 6) {
                    if hasActiveSignal {
                        QuietStatusLabel(title: statusText, dotColor: quietDotColor, textColor: quietStatusColor)
                    } else if session != nil {
                        Text(statusText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textTertiary)
                    } else {
                        Text("")
                            .font(.system(size: 10.5))
                    }

                    Spacer(minLength: 2)

                    let canJumpFromCard = session?.host.supportsJump ?? t3Enabled
                    if (isHovered || selected) && canJumpFromCard {
                        Button(action: onOpenT3) {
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
                        .help(session.map { "在 \($0.host.displayName) 中打开" } ?? (boundProject != nil ? "在 T3 打开该工程" : "切到 T3 并触发 ⌘\(index + 1)"))
                        .transition(.opacity)
                    } else {
                        Color.clear.frame(width: 22, height: 22)
                    }
                }

                // Bottom Recessed Hardware LED Bar (sole hardware keycap color line with subtle optical glow)
                Capsule()
                    .fill(statusBarFill)
                    .frame(height: 2.5)
                    .opacity(session != nil ? 0.92 : 0.25)
                    .shadow(
                        color: session != nil ? statusBarFill.opacity(scheme == .dark ? 0.50 : 0.30) : .clear,
                        radius: 3.5,
                        x: 0,
                        y: -1
                    )
            }
            .padding(11.5)
            .frame(maxWidth: .infinity, minHeight: 126, alignment: .leading)
            .background(cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 11.5, style: .continuous))
            .overlay(cardBorder)
            .shadow(
                color: session != nil ? DeckPalette.contactShadow(for: scheme).opacity(0.65) : .clear,
                radius: 1.2,
                x: 0,
                y: 0.8
            )
            .shadow(
                color: selected
                    ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.16)
                    : (session != nil ? DeckPalette.cardShadow(for: scheme) : .clear),
                radius: selected ? 9 : (isHovered ? 6 : 3),
                x: 0,
                y: selected ? 2.5 : 1.5
            )
        }
        .buttonStyle(TactilePadStyle())
        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
        .onHover { isHovered = $0 }
        .accessibilityLabel("槽位 \(index + 1)：\(session?.title ?? boundProject?.name ?? "未分配")")
    }

    @ViewBuilder
    private var cardBackground: some View {
        if session != nil {
            ZStack {
                selected ? DeckPalette.surfaceElevated : DeckPalette.surface
                DeckPalette.surfaceSheen(for: scheme, elevated: selected || isHovered)
            }
        } else {
            DeckPalette.surface.opacity(scheme == .dark ? 0.42 : 0.58)
        }
    }

    @ViewBuilder
    private var cardBorder: some View {
        if session == nil && !selected {
            RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                .strokeBorder(
                    isHovered ? DeckPalette.borderStrong : DeckPalette.border,
                    style: StrokeStyle(lineWidth: 0.9, dash: [4, 3])
                )
        } else if selected {
            RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
        } else {
            SpecularRimBorder(cornerRadius: 11.5, lineWidth: 0.9, emphasis: isHovered ? 1.35 : 1.0)
        }
    }
}

// MARK: - Command Macro Pad (C1–C7) & Utility Edit Keycap

private struct CommandMacroPad: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let hotkeyLetter: String?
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
                        if showHotkey, let letter = hotkeyLetter {
                            Text("⌃⌥⌘\(letter)")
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
