import SwiftUI

struct DashboardView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    let editCommands: () -> Void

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
                VStack(alignment: .leading, spacing: 16) {
                    toolbarRow
                    superdockStage
                    commandDeckSection
                    if store.sessions.isEmpty && !store.isRefreshing {
                        emptySessionsBanner
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(DeckPalette.border)
                .frame(width: 1)

            // Right Session Inspector & Composer
            ScrollView {
                inspectorPanel
                    .padding(18)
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
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.accent)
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
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(DeckPalette.borderStrong, lineWidth: 1)
                )
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()

            Spacer()

            Button {
                store.prioritize()
            } label: {
                HStack(spacing: 5.5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text("优先排序")
                }
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .help("固定会话优先，其次等待处理和运行中的会话")
        }
    }

    private var activeProjectName: String {
        guard let filter = store.filter,
              let project = store.allProjects.first(where: { $0.id == filter }) else {
            return "全部项目"
        }
        return project.name
    }

    // MARK: - SUPERDOCK Console Stage

    private var superdockStage: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Stage Header
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.ambientLive.snapshot.hardwareActive ? Color(deckHex: "22C55E") : DeckPalette.accent)
                        .frame(width: 6, height: 6)
                    Text("SUPERDOCK")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                        .foregroundStyle(DeckPalette.textSecondary)
                    Text("⌘1–6")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }

                Spacer()

                // Compact inline pagination
                HStack(spacing: 5) {
                    Button { store.input(.previousPage) } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 22, height: 22)
                            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.page == 0)
                    .opacity(store.page == 0 ? 0.42 : 1)

                    Text("\(store.page + 1) / \(store.pageCount)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(minWidth: 34)
                        .multilineTextAlignment(.center)

                    Button { store.input(.nextPage) } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 22, height: 22)
                            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.page + 1 >= store.pageCount)
                    .opacity(store.page + 1 >= store.pageCount ? 0.42 : 1)
                }
            }

            // Machined 201-LED Ambient Optical Bar
            AmbientLightBarView(
                live: store.ambientLive,
                lightingConfig: store.preferences.lighting,
                sessions: store.sessions,
                followSlot: store.preferences.followSlot,
                fallbackHex: store.frame.ambient,
                height: 14,
                showBezel: true
            )

            // 3x2 Agent Slot Grid
            LazyVGrid(columns: slotColumns, spacing: 11) {
                ForEach(0..<SessionBoard.size, id: \.self) { index in
                    let session = store.slots[index]
                    let lightHex = store.frame.slots[index].color
                    let selected = session != nil && session?.id == store.selectedID
                    let boundProject = store.page == 0 ? store.preferences.slotProject(at: index) : nil
                    let isFavorite = session.map { store.preferences.favorites.contains($0.id) || $0.thread.pinned == true } ?? false

                    SlotPadCard(
                        index: index,
                        page: store.page,
                        session: session,
                        lightHex: lightHex,
                        selected: selected,
                        boundProject: boundProject,
                        isFavorite: isFavorite,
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
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(scheme == .dark ? DeckPalette.surfaceRecessed : DeckPalette.surfaceRecessed.opacity(0.68))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: 1)
        )
    }

    // MARK: - Symmetric 4x2 Command Macro Deck

    private var commandDeckSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("快捷命令")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text("点击准备草稿 · 发送前确认")
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textTertiary)
                Spacer()
                if store.preferences.globalHotkeys {
                    KeycapBadge(text: "⌃⌥⌘ Q–U", fontSize: 10)
                }
            }

            let commandsDisabled = store.selection == nil || store.selection?.stale == true || store.isSending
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
                Text("当前没有发现 T3 会话")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text("在「设置」中添加 T3 项目目录，或确认本机 T3 Code 正在运行后刷新。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }
            Spacer()
            Button("刷新") { store.input(.refresh) }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
        }
        .padding(14)
        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
    }

    // MARK: - Right Inspector & Prompt Composer

    private var inspectorPanel: some View {
        VStack(alignment: .leading, spacing: 15) {
            inspectorModeBar

            if newMode {
                newSessionCard
            } else if let session = store.selection {
                selectedSessionCard(session)
            } else {
                noSelectionCard
            }

            composerCard

            HStack(alignment: .top, spacing: 6.5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .padding(.top, 1.5)
                Text("发送前需二次确认；中断任务、审批权限或切换模型请通过「打开 T3」完成。")
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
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
        }
        .padding(3)
        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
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
            .background(
                active ? DeckPalette.surfaceElevated : Color.clear,
                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(active ? DeckPalette.borderStrong : .clear, lineWidth: 0.75)
            )
            .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }

    private func selectedSessionCard(_ session: DeckSession) -> some View {
        let effectiveColors = store.preferences.lighting.effectiveKeyColors(overrides: store.preferences.colors)
        let stateKey: DeckState = session.stale ? .unknown : session.state
        let stateHex = effectiveColors[stateKey.rawValue] ?? stateKey.hex
        let isFav = store.preferences.favorites.contains(session.id)
        let pending = session.thread.pendingRequestCount

        return VStack(alignment: .leading, spacing: 12) {
            // Status + Quick Actions
            HStack(spacing: 8) {
                StatusPill(
                    title: session.stale ? "数据已过期" : session.state.title,
                    hex: stateHex,
                    pulse: !session.stale && (session.state == .running || session.state == .waiting)
                )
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
                        .frame(width: 28, height: 28)
                        .background(
                            isFav ? DeckPalette.accentSoft : DeckPalette.surfaceRecessed,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isFav ? DeckPalette.accent.opacity(0.35) : DeckPalette.border, lineWidth: 1)
                        )
                }
                .buttonStyle(TactilePadStyle(scale: 0.94))
                .help(isFav ? "取消固定" : "固定到收藏；优先排序时置顶")
            }

            // Session Title
            Text(session.thread.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(DeckPalette.textPrimary)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            // Metadata Grid Card
            VStack(spacing: 0) {
                metaRow(icon: "folder.fill", label: "项目", value: session.project.name)
                StudioDivider()
                metaRow(icon: "cpu", label: "模型", value: session.thread.model ?? "—", monospaced: true)
                StudioDivider()
                metaRow(
                    icon: "bell.badge",
                    label: "待处理请求",
                    value: pending.map { $0 > 0 ? "\($0) 项等待" : "无" } ?? "未查询",
                    highlightHex: (pending ?? 0) > 0 ? "FFB800" : nil
                )
                StudioDivider()
                metaRow(
                    icon: "clock",
                    label: "最近更新",
                    value: DeckTimeFormatter.compact(session.thread.updatedAt),
                    monospaced: true
                )
            }
            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Primary Open in T3 action
            Button {
                store.openSelection()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.right.square.fill")
                        .font(.system(size: 12.5))
                    Text("在 T3 Code 中打开")
                }
            }
            .buttonStyle(DeckProminentButtonStyle(fullWidth: true, compact: true))

            if session.state == .waiting && !session.stale {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.deckInk(hex: "FFB800", scheme: scheme))
                        .padding(.top, 1)
                    Text("请在 T3 原始会话中核对并处理待审批请求，AgentDeck 不会自动批准。")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.deckInk(hex: "FFB800", scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.deckTintFill(hex: "FFB800", scheme: scheme, emphasis: 1.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.deckInk(hex: "FFB800", scheme: scheme).opacity(0.28), lineWidth: 1)
                )
            }
        }
    }

    private func metaRow(icon: String, label: String, value: String, monospaced: Bool = false, highlightHex: String? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textTertiary)
                .frame(width: 15)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
            Spacer(minLength: 6)
            Text(value)
                .font(monospaced ? .system(size: 11.5, weight: .medium, design: .monospaced) : .system(size: 12, weight: .semibold))
                .foregroundStyle(highlightHex.map { Color.deckInk(hex: $0, scheme: scheme) } ?? DeckPalette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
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

            Text("填写下方初始指令后点击创建，系统将先弹出目标确认对话框。")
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
                : (store.selection != nil && store.selection?.stale != true))

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(newMode ? "初始指令" : "发送自定义指令")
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
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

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
                tint: newMode ? Color(deckHex: "10B981") : DeckPalette.accent,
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
    let onSelect: () -> Void
    let onOpenT3: () -> Void

    @State private var isHovered = false
    @State private var openHovered = false

    private var ledColor: Color { Color(deckHex: lightHex) }
    private var inkColor: Color { Color.deckInk(hex: lightHex, scheme: scheme) }
    private var isNearWhiteLED: Bool {
        let (r, g, b) = Color.deckRGBComponents(lightHex)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.82
    }

    private var isActivePulse: Bool {
        guard let session, !session.stale else { return false }
        return session.state == .running || session.state == .waiting
    }

    private var statusText: String {
        guard let session else {
            return boundProject != nil ? "待新建" : "快捷位"
        }
        if session.stale { return "连接失效" }
        if session.state == .waiting, let count = session.thread.pendingRequestCount, count > 0 {
            return "等待 · \(count)"
        }
        return session.state.title
    }

    private var statusBarFill: Color {
        guard session != nil else { return DeckPalette.borderStrong }
        if isNearWhiteLED && scheme == .light {
            return Color(red: 0.72, green: 0.77, blue: 0.85)
        }
        return ledColor
    }

    private var focusRingColor: Color {
        if session == nil { return DeckPalette.accent }
        return isNearWhiteLED && scheme == .light ? DeckPalette.accent : inkColor
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                // Top Row: Keycap + Metadata + Pin + LED
                HStack(spacing: 6) {
                    KeycapBadge(
                        text: "A\(index + 1)",
                        highlighted: selected,
                        accent: focusRingColor,
                        fontSize: 10.5
                    )

                    if let boundProject {
                        Text(boundProject.name)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(DeckPalette.surfaceRecessed, in: Capsule())
                    } else if let rel = DeckTimeFormatter.shortRelative(session?.thread.updatedAt) {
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
                            .font(.system(size: 9.5))
                            .foregroundStyle(DeckPalette.accent)
                    }

                    StatusLEDOrb(
                        hex: lightHex,
                        size: 8,
                        active: session != nil,
                        pulse: isActivePulse
                    )
                }

                // Title & Project
                VStack(alignment: .leading, spacing: 3) {
                    Text(session?.thread.title ?? (boundProject != nil ? "点击在 T3 新建会话" : "切到 T3 · ⌘\(index + 1)"))
                        .font(.system(size: 12.5, weight: session != nil ? .semibold : .medium))
                        .foregroundStyle(session != nil ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                        .lineLimit(2)
                        .lineSpacing(1.5)
                        .frame(height: 34, alignment: .topLeading)

                    HStack(spacing: 4) {
                        Image(systemName: session != nil ? "folder" : "link")
                            .font(.system(size: 9.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                        Text(session?.project.name ?? boundProject?.name ?? "未绑定工程")
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                // Bottom Status Row + Non-Overlapping Open Button
                HStack(spacing: 6) {
                    if session != nil {
                        StatusPill(title: statusText, hex: lightHex, compact: true, pulse: false)
                    } else {
                        Text(statusText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textTertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(DeckPalette.surfaceRecessed, in: Capsule())
                    }

                    Spacer(minLength: 2)

                    Button(action: onOpenT3) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .bold))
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
                    .help(boundProject != nil ? "在 T3 打开该工程" : (page == 0 ? "切到 T3 并触发 ⌘\(index + 1)" : "在 T3 打开该会话"))
                }

                // Bottom Recessed LED Bar
                Capsule()
                    .fill(statusBarFill)
                    .frame(height: 3)
                    .shadow(
                        color: (session != nil && (!isNearWhiteLED || scheme == .dark))
                            ? ledColor.opacity(scheme == .dark ? 0.65 : 0.35)
                            : .clear,
                        radius: 4,
                        x: 0,
                        y: 0
                    )
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .background(cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
            .overlay(cardBorder)
            .shadow(
                color: selected
                    ? focusRingColor.opacity(scheme == .dark ? 0.28 : 0.16)
                    : DeckPalette.cardShadow(for: scheme),
                radius: selected ? 9 : (isHovered ? 7 : 4),
                x: 0,
                y: selected ? 3 : 2
            )
        }
        .buttonStyle(TactilePadStyle())
        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
        .onHover { isHovered = $0 }
        .accessibilityLabel("槽位 \(index + 1)：\(session?.thread.title ?? boundProject?.name ?? "未分配")")
    }

    @ViewBuilder
    private var cardBackground: some View {
        ZStack {
            if session != nil {
                DeckPalette.surface
                // Subtle luminous corner wash matched to slot status
                LinearGradient(
                    colors: [
                        Color.deckTintFill(hex: lightHex, scheme: scheme, emphasis: selected ? 1.1 : 0.65),
                        Color.clear
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            } else {
                DeckPalette.surface.opacity(scheme == .dark ? 0.55 : 0.70)
            }
        }
    }

    @ViewBuilder
    private var cardBorder: some View {
        if session == nil && !selected {
            RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                .strokeBorder(
                    isHovered ? DeckPalette.borderStrong : DeckPalette.border,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        } else {
            RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                .strokeBorder(
                    selected ? focusRingColor : (isHovered ? DeckPalette.borderStrong : DeckPalette.border),
                    lineWidth: selected ? 1.75 : 1
                )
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
                    if showHotkey, let letter = hotkeyLetter {
                        Text("⌃⌥⌘\(letter)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    } else {
                        Image(systemName: "paperplane")
                            .font(.system(size: 9.5))
                            .foregroundStyle(isHovered && !disabled ? DeckPalette.accent : DeckPalette.textTertiary.opacity(0.65))
                    }
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(disabled ? DeckPalette.textTertiary : DeckPalette.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(isHovered && !disabled ? DeckPalette.surfaceElevated : DeckPalette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(
                        isHovered && !disabled ? DeckPalette.accent.opacity(0.45) : DeckPalette.border,
                        lineWidth: 1
                    )
            )
            .shadow(
                color: disabled ? .clear : DeckPalette.cardShadow(for: scheme),
                radius: isHovered ? 5 : 2.5,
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
