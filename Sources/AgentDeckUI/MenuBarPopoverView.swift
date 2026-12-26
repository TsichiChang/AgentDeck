import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject var visibility: DeckWindowVisibility
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var interaction: PopoverInteractionModel
    @ObservedObject var updater: AppUpdater
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var commandGateSlice: CommandGateSlice
    @ObservedObject private var monitorStatusSlice: MonitorStatusSlice
    @AppStorage(DeckAppearance.storageKey) private var appearanceRaw = DeckAppearance.system.rawValue

    let onOpenDashboard: () -> Void
    let onOpenQuickSwitcher: () -> Void
    let onInspectSession: (DeckSession) -> Void
    let onPrepareCommand: (DeckSession, String) -> Void
    let onOpenSettings: (SettingsPane) -> Void
    let onOpenUpdates: (Bool) -> Void
    let onOpenLighting: () -> Void
    let onDismissIfUnpinned: () -> Void
    let onQuit: () -> Void

    @MainActor
    init(
        store: DeckStore,
        visibility: DeckWindowVisibility,
        permissions: DeckPermissionsMonitor,
        interaction: PopoverInteractionModel,
        updater: AppUpdater,
        onOpenDashboard: @escaping () -> Void,
        onOpenQuickSwitcher: @escaping () -> Void = {},
        onInspectSession: @escaping (DeckSession) -> Void,
        onPrepareCommand: @escaping (DeckSession, String) -> Void,
        onOpenSettings: @escaping (SettingsPane) -> Void,
        onOpenUpdates: @escaping (Bool) -> Void = { _ in },
        onOpenLighting: @escaping () -> Void,
        onDismissIfUnpinned: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.visibility = visibility
        self.permissions = permissions
        self.interaction = interaction
        self.updater = updater
        self.preferencesSlice = store.preferencesSlice
        self.commandGateSlice = store.commandGateSlice
        self.monitorStatusSlice = store.monitorStatusSlice
        self.onOpenDashboard = onOpenDashboard
        self.onOpenQuickSwitcher = onOpenQuickSwitcher
        self.onInspectSession = onInspectSession
        self.onPrepareCommand = onPrepareCommand
        self.onOpenSettings = onOpenSettings
        self.onOpenUpdates = onOpenUpdates
        self.onOpenLighting = onOpenLighting
        self.onDismissIfUnpinned = onDismissIfUnpinned
        self.onQuit = onQuit
    }

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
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
        for session in interaction.snapshot.sessions where seen.insert(session.project.path).inserted {
            result.append(session.project)
        }
        return result
    }

    private var activeHostKinds: [DeckHostKind] {
        let present = Set(interaction.snapshot.sessions.map(\.host.kind))
        return DeckHostKind.allCases.filter { present.contains($0) }
    }

    private var permissionSummary: DeckPermissionSummary {
        permissions.requirementsSummary(
            for: preferences,
            t3DetectedAvailable: preferencesSlice.t3Available
        )
    }

    private var missingPermissions: [DeckPermissionRequirement] {
        permissionSummary.missing
    }

    private var missingPermissionCount: Int {
        permissionSummary.missingCount
    }

    private var activeProjectName: String {
        guard let id = interaction.effectiveProjectID(in: store),
              let project = allProjects.first(where: { $0.id == id }) else {
            return "全部工作区"
        }
        return project.name
    }

    private var currentLightingLabel: String {
        if !preferences.ambientEnabled { return "已关闭" }
        let cfg = preferences.lighting
        if cfg.matchesPreset(.standard) { return "默认" }
        if cfg.matchesPreset(.focus) { return "静谧专注" }
        if cfg.matchesPreset(.minimal) { return "极简纯色" }
        return "自定义"
    }

    private var totalAttentionCount: Int {
        interaction.snapshot.attentionQueue.count
    }

    /// Show segmented filter pills only when there is active activity to slice.
    private var showFilterSegments: Bool {
        totalAttentionCount > 0 || interaction.snapshot.workingCount > 0 || interaction.filter != .all
    }

    private var showToolbarRow: Bool {
        showFilterSegments
            || activeHostKinds.count > 1
            || interaction.selectedHostKind != nil
            || allProjects.count > 1
    }

    private var showAmbientStrip: Bool {
        interaction.snapshot.ambientEnabled && !interaction.snapshot.sessions.isEmpty
    }

    private var refreshTooltip: String {
        if let last = monitorStatusSlice.lastRefresh {
            return "立即刷新（⌘R）· 上次同步 \(last.formatted(date: .omitted, time: .shortened))"
        }
        return "刷新会话和工作区（⌘R）"
    }

    private func canSendHostAction(to session: DeckSession) -> Bool {
        !session.isStale
            && commandGateSlice.enabledActionHosts.contains(session.host.kind)
            && session.host.supportsSessionHostAction
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            if showAmbientStrip {
                ambientHairlineStrip
            } else {
                popoverDivider
            }
            if showToolbarRow {
                filterToolbarSection
            }
            if !monitorStatusSlice.errors.isEmpty || missingPermissionCount > 0 {
                alertStripSection
            }
            sessionListSection
            if updater.hasUnignoredUpdate, let update = updater.availableUpdate {
                popoverDivider
                updateAvailableStrip(update)
            }
            popoverDivider
            quickControlsSection
            popoverDivider
            footerSection
        }
        .frame(width: 376)
        .frostedPanelChrome(
            cornerRadius: 18,
            darkTintOpacity: 0.76,
            lightTintOpacity: 0.72,
            showSheen: true
        )
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: allProjects) { _, projects in
            if let selected = interaction.selectedProjectID,
               !projects.contains(where: { $0.id == selected }) {
                interaction.selectedProjectID = nil
            }
        }
    }

    // MARK: - Update Banner

    private func updateAvailableStrip(_ update: AvailableUpdate) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(DeckPalette.signalGreen)
                .frame(width: 6, height: 6)
            Text("发现新版本 \(update.tagName)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("查看更新") {
                onOpenUpdates(false)
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            Button {
                updater.skipAvailableVersion()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("忽略此版本提醒")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(DeckPalette.signalGreen.opacity(scheme == .dark ? 0.12 : 0.08))
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            BrandEmblem(size: 26)
            Text("AgentDeck")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
            if interaction.snapshot.ambientHardwareActive {
                Text("MADE90")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(neutralPillFill, in: Capsule())
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                popoverIconButton(
                    icon: "magnifyingglass",
                    help: "搜索会话"
                ) {
                    onOpenQuickSwitcher()
                }

                popoverIconButton(
                    icon: interaction.isPinned ? "pin.fill" : "pin",
                    active: interaction.isPinned,
                    help: interaction.isPinned ? "取消置顶浮窗（⌘P）" : "置顶浮窗（⌘P）"
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        interaction.isPinned.toggle()
                    }
                }

                popoverIconButton(
                    icon: "arrow.clockwise",
                    help: refreshTooltip
                ) {
                    store.input(.refresh)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
    }

    // MARK: - Ultra-Slim Luminous Ambient Optical Strip

    private var ambientHairlineStrip: some View {
        Button(action: onOpenLighting) {
            AmbientLightBarView(
                live: store.ambientLive,
                snapshot: interaction.snapshot,
                height: 4,
                showBezel: false,
                ambientGlow: true
            )
            .clipShape(Capsule())
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
        .help("打开灯光设置")
    }

    // MARK: - Adaptive Filter Toolbar

    private var filterToolbarSection: some View {
        HStack(spacing: 6) {
            if showFilterSegments {
                SegmentedPillBar(style: .translucent, spacing: 2, padding: 2, cornerRadius: 8) {
                    segmentedFilterTab(
                        title: "全部",
                        count: nil,
                        dotColor: nil,
                        selected: interaction.filter == .all
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            interaction.filter = .all
                            interaction.quickCommandSessionID = nil
                        }
                    }

                    if totalAttentionCount > 0 || interaction.filter == .attention {
                        segmentedFilterTab(
                            title: "待处理",
                            count: totalAttentionCount,
                            dotColor: interaction.snapshot.unseenErrorCount > 0
                                ? DeckPalette.signalRed
                                : (interaction.snapshot.waitingInputCount > 0 ? DeckPalette.signalAmber : nil),
                            selected: interaction.filter == .attention
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                interaction.toggleFilter(.attention)
                            }
                        }
                    }

                    if interaction.snapshot.workingCount > 0 || interaction.filter == .running {
                        segmentedFilterTab(
                            title: "工作中",
                            count: interaction.snapshot.workingCount,
                            dotColor: interaction.snapshot.workingCount > 0 ? DeckPalette.signalBlue : nil,
                            selected: interaction.filter == .running
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                interaction.toggleFilter(.running)
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if activeHostKinds.count > 1 || interaction.selectedHostKind != nil {
                Menu {
                    Button {
                        interaction.selectedHostKind = nil
                    } label: {
                        HStack {
                            Text("全部来源")
                            if interaction.selectedHostKind == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(activeHostKinds) { hostKind in
                        Button {
                            interaction.selectedHostKind = hostKind
                        } label: {
                            HStack {
                                Text(hostKind.displayName)
                                if interaction.selectedHostKind == hostKind { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(interaction.selectedHostKind?.shortLabel ?? "全部来源")
                            .font(.system(size: 10.5, weight: interaction.selectedHostKind != nil ? .semibold : .medium))
                            .foregroundStyle(interaction.selectedHostKind != nil ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4.5)
                    .background(
                        interaction.selectedHostKind != nil ? liftedThumbFill : neutralTrackFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if allProjects.count > 1 {
                Menu {
                    Button {
                        interaction.selectedProjectID = nil
                    } label: {
                        HStack {
                            Text("全部工作区")
                            if interaction.selectedProjectID == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(allProjects) { project in
                        Button {
                            interaction.selectedProjectID = project.id
                        } label: {
                            HStack {
                                Text(project.name)
                                if interaction.selectedProjectID == project.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(activeProjectName)
                            .font(.system(size: 10.5, weight: interaction.selectedProjectID != nil ? .semibold : .medium))
                            .foregroundStyle(interaction.selectedProjectID != nil ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4.5)
                    .background(
                        interaction.selectedProjectID != nil ? liftedThumbFill : neutralTrackFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, showAmbientStrip ? 2 : 8)
        .padding(.bottom, 6)
    }

    private func segmentedFilterTab(
        title: String,
        count: Int?,
        dotColor: Color?,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(selected ? DeckPalette.textPrimary : DeckPalette.textTertiary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                selected ? liftedThumbFill : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .shadow(color: selected ? Color.black.opacity(scheme == .dark ? 0.22 : 0.08) : .clear, radius: 1.5, x: 0, y: 0.5)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Contextual Actionable Alert Strip

    private var alertStripSection: some View {
        VStack(spacing: 4) {
            if let firstError = monitorStatusSlice.errors.first {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.signalAmber)
                    Text(firstError)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("重试") { store.input(.refresh) }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(neutralCardFill, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.7))
            } else if let firstMissing = missingPermissions.first {
                let message = missingPermissions.count == 1
                    ? "需要「\(firstMissing.kind.title)」权限"
                    : "需要「\(firstMissing.kind.title)」等 \(missingPermissions.count) 项权限"
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckPalette.signalAmber)
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("前往授权") { onOpenSettings(.permissions) }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(neutralCardFill, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.7))
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 5)
    }

    // MARK: - Progressive Two-Tier Session List

    private var sessionListSection: some View {
        let activeProjectID = interaction.effectiveProjectID(in: store)
        let partitioned = interaction.partitionItems(in: store)
        let attention = partitioned.attention
        let secondary = partitioned.secondary
        let hasAnyVisible = !attention.isEmpty || !secondary.isEmpty
        let showContextualBar = interaction.focusedSessionID != nil
            || interaction.filter != .all
            || activeProjectID != nil
            || interaction.selectedHostKind != nil

        return VStack(spacing: 0) {
            if interaction.snapshot.sessions.isEmpty {
                if monitorStatusSlice.errors.isEmpty {
                    if monitorStatusSlice.lastRefresh == nil {
                        ProgressView("正在同步会话…")
                            .controlSize(.small)
                            .padding()
                    } else {
                        emptyPopoverState
                    }
                }
            } else if !hasAnyVisible {
                filteredEmptyState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 9) {
                        if !attention.isEmpty {
                            VStack(spacing: 4) {
                                ForEach(attention) { item in
                                    sessionItemWithDrawer(item: item, emphasized: true)
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("待处理会话，\(attention.count) 条")
                        }

                        if !secondary.isEmpty {
                            VStack(spacing: 2) {
                                ForEach(secondary) { item in
                                    sessionItemWithDrawer(item: item, emphasized: false)
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(attention.isEmpty ? "会话，\(secondary.count) 条" : "其他会话，\(secondary.count) 条")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, showContextualBar ? 5 : 8)
                }
                .frame(maxHeight: 332)

                if showContextualBar {
                    popoverDivider
                        .opacity(0.6)
                    HStack(spacing: 10) {
                        if let focused = interaction.focusedSession(in: store), interaction.focusedSessionID != nil {
                            let hint = canSendHostAction(to: focused)
                                ? "↩ 打开会话 · ⌘K 指令 · Esc 返回"
                                : "↩ 打开会话 · Esc 返回"
                            Text(hint)
                                .font(.system(size: 10))
                                .foregroundStyle(DeckPalette.textTertiary)
                        }
                        Spacer()
                        if interaction.filter != .all || activeProjectID != nil || interaction.selectedHostKind != nil {
                            Button("重置筛选") {
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    interaction.filter = .all
                                    interaction.selectedProjectID = nil
                                    interaction.selectedHostKind = nil
                                }
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DeckPalette.accent)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5.5)
                }
            }
        }
    }

    private func sessionItemWithDrawer(item: DeckSurfaceSessionItem, emphasized: Bool) -> some View {
        let session = item.session
        let isFocused = interaction.focusedSessionID == session.id
        let canSend = canSendHostAction(to: session)
        let isExpanded = canSend && interaction.quickCommandSessionID == session.id

        return VStack(spacing: 0) {
            PopoverSessionRow(
                item: item,
                emphasized: emphasized,
                focused: isFocused,
                drawerOpen: isExpanded,
                canSendCommand: canSend,
                onOpenSession: {
                    interaction.focusedSessionID = session.id
                    store.openSession(session)
                    if session.host.supportsJump {
                        onDismissIfUnpinned()
                    }
                },
                onToggleQuickCommands: {
                    guard canSend else { return }
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        interaction.toggleQuickCommands(for: session.id)
                    }
                },
                onInspect: { onInspectSession(session) },
                onToggleFavorite: { store.toggleFavorite(session) },
                onPinSessionAnchor: {
                    let anchor = DeckAnchor(
                        label: session.title,
                        target: .session(sessionId: session.id, titleHint: session.title)
                    )
                    _ = store.edit(.upsertAnchor(anchor))
                }
            )

            if isExpanded {
                QuickCommandDrawerView(
                    session: session,
                    commands: preferences.commands,
                    promptText: $interaction.quickPromptText,
                    disabled: session.isStale || commandGateSlice.isSending,
                    onSelectCommand: { prompt in
                        interaction.quickCommandSessionID = nil
                        interaction.quickPromptText = ""
                        onPrepareCommand(session, prompt)
                    },
                    onInspectInDeck: {
                        interaction.quickCommandSessionID = nil
                        onInspectSession(session)
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var filteredEmptyState: some View {
        VStack(spacing: 7) {
            Text("当前筛选下暂无会话")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DeckPalette.textSecondary)
            Button("查看全部") {
                withAnimation(.easeInOut(duration: 0.14)) {
                    interaction.filter = .all
                    interaction.selectedProjectID = nil
                    interaction.selectedHostKind = nil
                }
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
        }
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
    }

    private var emptyPopoverState: some View {
        VStack(spacing: 7) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(DeckPalette.textTertiary)

            Text("暂无活跃会话")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)

            Text("启动已接入的 Agent 后即可查看。")
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textSecondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 7) {
                Button("刷新") { store.input(.refresh) }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button("接入 Agent…") { onOpenSettings(.harnesses) }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
            }
            .padding(.top, 3)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Streamlined Control Center Quick Modules

    private var quickControlsSection: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Menu {
                    Button {
                        applyLightingPreset(.standard)
                    } label: {
                        HStack {
                            Text("默认")
                            if preferences.ambientEnabled && preferences.lighting.matchesPreset(.standard) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.focus)
                    } label: {
                        HStack {
                            Text("静谧专注")
                            if preferences.ambientEnabled && preferences.lighting.matchesPreset(.focus) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.minimal)
                    } label: {
                        HStack {
                            Text("极简纯色")
                            if preferences.ambientEnabled && preferences.lighting.matchesPreset(.minimal) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Divider()
                    Button {
                        store.edit(.ambientEnabled(false))
                    } label: {
                        HStack {
                            Text("关闭灯效")
                            if !preferences.ambientEnabled { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    Button {
                        _ = store.edit(.menuBarLightEnabled(!preferences.menuBarLightEnabled))
                    } label: {
                        HStack {
                            Text("Mac 顶部灯带")
                            if preferences.menuBarLightEnabled { Image(systemName: "checkmark") }
                        }
                    }
                    Button("Mac 顶部灯带设置…") { onOpenSettings(.menuBarLight) }
                    Button("MADE90 灯光设置…") { onOpenLighting() }
                } label: {
                    controlCenterModule(
                        icon: "sparkles",
                        title: "灯效",
                        value: currentLightingLabel,
                        active: preferences.ambientEnabled,
                        hasChevron: true
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                Button {
                    store.edit(.hotkeys(!preferences.globalHotkeys))
                } label: {
                    controlCenterModule(
                        icon: "command",
                        title: "快捷键",
                        value: preferences.globalHotkeys ? "已开启" : "已关闭",
                        active: preferences.globalHotkeys,
                        hasChevron: false
                    )
                }
                .buttonStyle(TactilePadStyle(scale: 0.97))

                Button {
                    store.edit(.notifications(!preferences.notifications))
                } label: {
                    controlCenterModule(
                        icon: preferences.notifications ? "bell.fill" : "bell.slash",
                        title: "通知",
                        value: preferences.notifications ? "已开启" : "已关闭",
                        active: preferences.notifications,
                        hasChevron: false
                    )
                }
                .buttonStyle(TactilePadStyle(scale: 0.97))
            }

            if !preferences.profiles.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "tray.full")
                        .font(.system(size: 10))
                        .foregroundStyle(DeckPalette.textTertiary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(preferences.profiles) { profile in
                                let matched = profile.matches(preferences)
                                Button {
                                    store.edit(.applyProfile(profile.id))
                                } label: {
                                    HStack(spacing: 4) {
                                        if matched {
                                            Circle()
                                                .fill(DeckPalette.accent)
                                                .frame(width: 4.5, height: 4.5)
                                        }
                                        Text(profile.name)
                                            .font(.system(size: 10.5, weight: matched ? .semibold : .medium))
                                            .foregroundStyle(matched ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 7.5)
                                    .padding(.vertical, 3)
                                    .background(matched ? liftedThumbFill : neutralTrackFill, in: Capsule())
                                }
                                .buttonStyle(TactilePadStyle(scale: 0.96))
                            }
                        }
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    /// Authentic macOS Control Center tile: top-lit frosted glass container, unified System Blue luminous orb when ON.
    private func controlCenterModule(
        icon: String,
        title: String,
        value: String,
        active: Bool,
        hasChevron: Bool
    ) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(
                        active
                            ? LinearGradient(
                                colors: [DeckPalette.accent, DeckPalette.accent.opacity(0.86)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: scheme == .dark
                                    ? [Color.white.opacity(0.13), Color.white.opacity(0.08)]
                                    : [Color.black.opacity(0.09), Color.black.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                Color.white.opacity(active ? 0.28 : (scheme == .dark ? 0.10 : 0.45)),
                                lineWidth: 0.7
                            )
                    )
                    .shadow(
                        color: active ? DeckPalette.accent.opacity(scheme == .dark ? 0.36 : 0.25) : .clear,
                        radius: 4,
                        x: 0,
                        y: 1.5
                    )
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(active ? Color.white : DeckPalette.textSecondary)
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 2) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(1)
                    if hasChevron {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }
                Text(value)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(neutralCardFill)
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 11, lineWidth: 0.75, emphasis: 0.95))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.45), radius: 1.5, x: 0, y: 1)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 6) {
            PopoverFooterButton(title: "控制台", shortcut: "⌘O", icon: "square.grid.2x2", action: onOpenDashboard)
            Spacer()
            PopoverFooterButton(title: "设置…", shortcut: "⌘,", icon: "gearshape", badgeDot: missingPermissionCount > 0) {
                onOpenSettings(missingPermissionCount > 0 ? .permissions : .general)
            }
            PopoverFooterButton(title: "退出", shortcut: "⌘Q", icon: nil, action: onQuit)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
    }

    // MARK: - Neutral Material Tokens

    private var neutralCardFill: Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.76)
    }

    private var neutralPillFill: Color {
        scheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    private var neutralTrackFill: Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
    }

    private var liftedThumbFill: Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.white
    }

    private var popoverDivider: some View {
        Rectangle()
            .fill(scheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.085))
            .frame(height: 1)
    }

    private func applyLightingPreset(_ preset: AmbientLightingConfig) {
        store.edit(.applyLightingPreset(preset))
    }

    private func popoverIconButton(
        icon: String,
        active: Bool = false,
        spinning: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if spinning {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.68)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(active ? DeckPalette.accent : DeckPalette.textSecondary)
                }
            }
            .frame(width: 26, height: 26)
            .background(active ? DeckPalette.accentSoft : neutralTrackFill, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(
                        active ? DeckPalette.accent.opacity(0.35) : Color.white.opacity(scheme == .dark ? 0.08 : 0.4),
                        lineWidth: 0.7
                    )
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.94))
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct PopoverFooterButton: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let shortcut: String
    let icon: String?
    var badgeDot: Bool = false
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .medium))
                        if badgeDot {
                            Circle()
                                .fill(DeckPalette.signalAmber)
                                .frame(width: 5, height: 5)
                                .offset(x: 2.5, y: -2)
                        }
                    }
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
            .foregroundStyle(destructive ? DeckPalette.signalRed : DeckPalette.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                hovered ? (scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
