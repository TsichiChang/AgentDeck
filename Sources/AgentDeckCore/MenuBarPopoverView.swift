import AppKit
import SwiftUI

public enum PopoverFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case attention
    case running

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "全部"
        case .attention: "待处理"
        case .running: "工作中"
        }
    }

    public var next: PopoverFilter {
        switch self {
        case .all: .attention
        case .attention: .running
        case .running: .all
        }
    }
}

@MainActor
public final class PopoverInteractionModel: ObservableObject {
    @Published public var filter: PopoverFilter = .all
    @Published public var selectedProjectID: UUID? = nil
    @Published public var selectedHostKind: DeckHostKind? = nil
    @Published public var focusedSessionID: String? = nil
    @Published public var quickCommandSessionID: String? = nil
    @Published public var quickPromptText: String = ""
    @Published public var isPinned: Bool = false

    public init() {}

    public func resetTransientOnClose() {
        quickCommandSessionID = nil
        quickPromptText = ""
        focusedSessionID = nil
    }

    public func toggleFilter(_ target: PopoverFilter) {
        filter = (filter == target) ? .all : target
        quickCommandSessionID = nil
    }

    public func toggleQuickCommands(for sessionID: String) {
        if quickCommandSessionID == sessionID {
            quickCommandSessionID = nil
            quickPromptText = ""
        } else {
            focusedSessionID = sessionID
            quickCommandSessionID = sessionID
            quickPromptText = ""
        }
    }

    /// Returns `true` if Escape cleared an inner state; `false` if the popover should dismiss.
    public func handleEscape() -> Bool {
        if quickCommandSessionID != nil {
            quickCommandSessionID = nil
            quickPromptText = ""
            return true
        }
        if filter != .all || selectedProjectID != nil || selectedHostKind != nil {
            filter = .all
            selectedProjectID = nil
            selectedHostKind = nil
            return true
        }
        return false
    }

    public func effectiveProjectID(in store: DeckStore) -> UUID? {
        guard let selectedProjectID else { return nil }
        return store.allProjects.contains(where: { $0.id == selectedProjectID }) ? selectedProjectID : nil
    }

    public func effectiveHostKind(in store: DeckStore) -> DeckHostKind? {
        guard let selectedHostKind else { return nil }
        return store.activeHostKinds.contains(selectedHostKind) ? selectedHostKind : selectedHostKind
    }

    public func partitionSessions(in store: DeckStore) -> (attention: [DeckSession], secondary: [DeckSession]) {
        let activeProjectID = effectiveProjectID(in: store)
        let activeHost = selectedHostKind
        func matches(_ session: DeckSession) -> Bool {
            let projectOK = (activeProjectID == nil || session.project.id == activeProjectID)
            let hostOK = (activeHost == nil || session.host.kind == activeHost)
            return projectOK && hostOK
        }
        let attention: [DeckSession] = filter == .running ? [] : store.attentionSessions.filter(matches)
        let secondary: [DeckSession]
        switch filter {
        case .attention:
            secondary = []
        case .running:
            secondary = store.sessions.filter { $0.state == .working && matches($0) }
        case .all:
            let attentionIDs = Set(attention.map(\.id))
            let sourcePool: [DeckSession] = (activeHost != nil || activeProjectID != nil)
                ? store.sessions
                : store.slots.compactMap { $0 }
            secondary = sourcePool.filter { !attentionIDs.contains($0.id) && matches($0) }
        }
        return (attention, secondary)
    }

    public func visibleSessions(in store: DeckStore) -> [DeckSession] {
        let parts = partitionSessions(in: store)
        return parts.attention + parts.secondary
    }

    public func moveFocus(by delta: Int, store: DeckStore) {
        let list = visibleSessions(in: store)
        guard !list.isEmpty else {
            focusedSessionID = nil
            return
        }
        guard let currentID = focusedSessionID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            focusedSessionID = delta >= 0 ? list.first?.id : list.last?.id
            return
        }
        let nextIndex = (idx + delta + list.count) % list.count
        focusedSessionID = list[nextIndex].id
    }

    public func focusedSession(in store: DeckStore) -> DeckSession? {
        let list = visibleSessions(in: store)
        if let id = focusedSessionID, let found = list.first(where: { $0.id == id }) {
            return found
        }
        return list.first
    }
}

struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var visibility: DeckWindowVisibility
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var interaction: PopoverInteractionModel
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue

    let onOpenDashboard: () -> Void
    let onInspectSession: (DeckSession) -> Void
    let onPrepareCommand: (DeckSession, String) -> Void
    let onOpenSettings: (SettingsPane) -> Void
    let onOpenLighting: () -> Void
    let onDismissIfUnpinned: () -> Void
    let onQuit: () -> Void

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var missingPermissions: [DeckPermissionRequirement] {
        DeckPermissionRequirement
            .evaluate(snapshot: permissions.snapshot, preferences: store.preferences)
            .filter(\.needsAttention)
    }

    private var missingPermissionCount: Int {
        missingPermissions.count
    }

    private struct BoundEmptySlot: Identifiable {
        let index: Int
        let project: DeckProject
        var id: String { "bound-empty-\(index)" }
    }

    private func boundEmptySlots(slots: [DeckSession?], activeProjectID: UUID?) -> [BoundEmptySlot] {
        guard interaction.filter == .all, store.page == 0 else { return [] }
        var out: [BoundEmptySlot] = []
        for index in 0..<SessionBoard.size {
            if slots[index] == nil, let bound = store.preferences.slotProject(at: index) {
                if activeProjectID == nil || activeProjectID == bound.id {
                    out.append(BoundEmptySlot(index: index, project: bound))
                }
            }
        }
        return out
    }

    private var activeProjectName: String {
        guard let id = interaction.effectiveProjectID(in: store),
              let project = store.allProjects.first(where: { $0.id == id }) else {
            return "全部工程"
        }
        return project.name
    }

    private var currentLightingLabel: String {
        if store.preferences.followSlot == -1 { return "已关闭" }
        if store.preferences.followSlot == SessionBoard.followSelected { return "跟随选中" }
        if store.preferences.followSlot >= 0 { return "固定 A\(store.preferences.followSlot + 1)" }
        let cfg = store.preferences.lighting
        if cfg == .standard { return "默认动效" }
        if cfg == .focus { return "静谧专注" }
        if cfg == .minimal { return "极简纯色" }
        return "自定义"
    }

    private var totalAttentionCount: Int {
        store.attentionSessions.count
    }

    /// Show segmented filter pills only when there is active activity to slice.
    private var showFilterSegments: Bool {
        totalAttentionCount > 0 || store.runningCount > 0 || interaction.filter != .all
    }

    private var showToolbarRow: Bool {
        showFilterSegments
            || store.activeHostKinds.count > 1
            || interaction.selectedHostKind != nil
            || store.allProjects.count > 1
            || store.pageCount > 1
    }

    private var showAmbientStrip: Bool {
        store.preferences.followSlot != -1 && !store.sessions.isEmpty
    }

    /// Contextual headline answering "what needs attention right now?" instead of static sync noise.
    private var headerStatusSummary: (text: String, color: Color) {
        if store.isRefreshing {
            return ("正在同步…", DeckPalette.textSecondary)
        }
        if !store.errors.isEmpty {
            return ("同步异常", DeckPalette.signalAmber)
        }
        var activeParts: [String] = []
        if totalAttentionCount > 0 {
            activeParts.append("\(totalAttentionCount) 项待处理")
        }
        if store.runningCount > 0 {
            activeParts.append("\(store.runningCount) 个工作中")
        }
        if !activeParts.isEmpty {
            return (activeParts.joined(separator: " · "), DeckPalette.textSecondary)
        }
        if store.sessions.isEmpty {
            return ("等待本地 T3 会话", DeckPalette.textTertiary)
        }
        return ("全部空闲 · \(store.sessions.count) 个会话", DeckPalette.textTertiary)
    }

    private var refreshTooltip: String {
        if let last = store.lastRefresh {
            return "立即刷新（⌘R）· 上次同步 \(last.formatted(date: .omitted, time: .shortened))"
        }
        return "立即刷新 T3 会话（⌘R）"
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
            if !store.errors.isEmpty || missingPermissionCount > 0 {
                alertStripSection
            }
            sessionListSection
            popoverDivider
            quickControlsSection
            popoverDivider
            footerSection
        }
        .frame(width: 376)
        .background(
            ZStack {
                StudioVisualEffectView(material: .popover, blendingMode: .behindWindow, state: .active)
                (scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.76) : Color(red: 0.965, green: 0.968, blue: 0.978).opacity(0.72))
                LinearGradient(
                    colors: scheme == .dark
                        ? [Color.white.opacity(0.045), Color.clear, Color.black.opacity(0.10)]
                        : [Color.white.opacity(0.55), Color.clear, Color.black.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.08), Color.white.opacity(0.05)]
                            : [Color.white.opacity(0.90), Color.black.opacity(0.08), Color.black.opacity(0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: store.allProjects) { _, projects in
            if let selected = interaction.selectedProjectID,
               !projects.contains(where: { $0.id == selected }) {
                interaction.selectedProjectID = nil
            }
        }
    }

    // MARK: - Header (Single-Focus Contextual Summary)

    private var headerSection: some View {
        let status = headerStatusSummary
        return HStack(spacing: 10) {
            BrandEmblem(size: 26)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5.5) {
                    Text("AgentDeck")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if store.isAmbientHardwareActive {
                        Text("MADE90")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(neutralPillFill, in: Capsule())
                    }
                }
                Text(status.text)
                    .font(.system(size: 10.5, weight: totalAttentionCount > 0 ? .medium : .regular))
                    .foregroundStyle(status.color)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                popoverIconButton(
                    icon: interaction.isPinned ? "pin.fill" : "pin",
                    active: interaction.isPinned,
                    help: interaction.isPinned ? "取消钉住浮窗（⌘P）" : "钉住浮窗（⌘P）"
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        interaction.isPinned.toggle()
                    }
                }

                popoverIconButton(
                    icon: "arrow.clockwise",
                    spinning: store.isRefreshing && visibility.isVisible,
                    help: refreshTooltip
                ) {
                    store.input(.refresh)
                }
                .disabled(store.isRefreshing)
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
                lightingConfig: store.preferences.lighting,
                sessions: store.sessions,
                followSlot: store.preferences.followSlot,
                fallbackHex: store.frame.ambient,
                height: 4,
                showBezel: false,
                ambientGlow: true
            )
            .clipShape(Capsule())
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
        .help("点击打开 201-LED 灯光工作室")
    }

    // MARK: - Adaptive Filter Toolbar (Appears Only When Needed)

    private var filterToolbarSection: some View {
        HStack(spacing: 6) {
            if showFilterSegments {
                HStack(spacing: 2) {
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
                            dotColor: store.errorCount > 0 ? DeckPalette.signalRed : (store.pendingCount > 0 ? DeckPalette.signalAmber : nil),
                            selected: interaction.filter == .attention
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                interaction.toggleFilter(.attention)
                            }
                        }
                    }

                    if store.runningCount > 0 || interaction.filter == .running {
                        segmentedFilterTab(
                            title: "工作中",
                            count: store.runningCount,
                            dotColor: store.runningCount > 0 ? DeckPalette.signalBlue : nil,
                            selected: interaction.filter == .running
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                interaction.toggleFilter(.running)
                            }
                        }
                    }
                }
                .padding(2)
                .background(neutralTrackFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Spacer(minLength: 4)

            if store.activeHostKinds.count > 1 || interaction.selectedHostKind != nil {
                Menu {
                    Button {
                        interaction.selectedHostKind = nil
                    } label: {
                        HStack {
                            Text("全部宿主")
                            if interaction.selectedHostKind == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(store.activeHostKinds) { hostKind in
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
                        Text(interaction.selectedHostKind?.shortLabel ?? "全部宿主")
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

            if store.allProjects.count > 1 {
                Menu {
                    Button {
                        interaction.selectedProjectID = nil
                    } label: {
                        HStack {
                            Text("全部工程")
                            if interaction.selectedProjectID == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(store.allProjects) { project in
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
            } else if store.pageCount > 1 {
                pageControlPill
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

    private var pageControlPill: some View {
        HStack(spacing: 2) {
            Button { store.input(.previousPage) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .disabled(store.page == 0)
            .opacity(store.page == 0 ? 0.32 : 0.85)

            Text("\(store.page + 1)/\(store.pageCount)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(DeckPalette.textSecondary)

            Button { store.input(.nextPage) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .disabled(store.page + 1 >= store.pageCount)
            .opacity(store.page + 1 >= store.pageCount ? 0.32 : 0.85)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(neutralTrackFill, in: Capsule())
    }

    // MARK: - Contextual Actionable Alert Strip

    private var alertStripSection: some View {
        VStack(spacing: 4) {
            if let firstError = store.errors.first {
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
        let currentSlots = store.slots
        var slotNumbers: [String: Int] = [:]
        slotNumbers.reserveCapacity(SessionBoard.size)
        for (index, slot) in currentSlots.enumerated() {
            if let id = slot?.id { slotNumbers[id] = index + 1 }
        }
        let partitioned = interaction.partitionSessions(in: store)
        let attention = partitioned.attention
        let secondary = partitioned.secondary
        let emptyBound = boundEmptySlots(slots: currentSlots, activeProjectID: activeProjectID)
        let hasAnyVisible = !attention.isEmpty || !secondary.isEmpty || !emptyBound.isEmpty
        let showContextualBar = interaction.focusedSessionID != nil
            || interaction.filter != .all
            || activeProjectID != nil
            || interaction.selectedHostKind != nil

        return VStack(spacing: 0) {
            if store.sessions.isEmpty && emptyBound.isEmpty {
                emptyPopoverState
            } else if !hasAnyVisible {
                filteredEmptyState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 9) {
                        if !attention.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                sectionCaption(title: "需要处理", count: attention.count)
                                VStack(spacing: 4) {
                                    ForEach(attention) { session in
                                        sessionItemWithDrawer(session: session, slotNumber: slotNumbers[session.id], emphasized: true)
                                    }
                                }
                            }
                        }

                        if !secondary.isEmpty || !emptyBound.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                if !attention.isEmpty || store.pageCount > 1 || interaction.filter == .running {
                                    HStack {
                                        sectionCaption(
                                            title: interaction.filter == .running
                                                ? "工作中"
                                                : (attention.isEmpty ? "会话" : "其他"),
                                            count: secondary.count + emptyBound.count
                                        )
                                        if store.pageCount > 1 && store.allProjects.count > 1 && interaction.filter == .all {
                                            pageControlPill
                                        }
                                    }
                                }
                                VStack(spacing: 2) {
                                    ForEach(secondary) { session in
                                        sessionItemWithDrawer(session: session, slotNumber: slotNumbers[session.id], emphasized: false)
                                    }
                                    ForEach(emptyBound) { slot in
                                        PopoverBoundEmptySlotRow(
                                            slotNumber: slot.index + 1,
                                            project: slot.project,
                                            onActivate: {
                                                store.activateSlot(slot.index)
                                                onDismissIfUnpinned()
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, showContextualBar ? 5 : 8)
                }
                .frame(maxHeight: 332)

                // Progressive keyboard/filter hint: invisible at rest, appears only when actively navigating or filtering
                if showContextualBar {
                    popoverDivider
                        .opacity(0.6)
                    HStack(spacing: 10) {
                        if let focused = interaction.focusedSession(in: store), interaction.focusedSessionID != nil {
                            let hint = store.canSendHostAction(to: focused)
                                ? "↩ 打开宿主 · ⌘K 指令 · Esc 返回"
                                : "↩ 打开宿主 · Esc 返回"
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

    private func sessionItemWithDrawer(session: DeckSession, slotNumber slotNum: Int?, emphasized: Bool) -> some View {
        let isFocused = interaction.focusedSessionID == session.id
        let canSend = store.canSendHostAction(to: session)
        let isExpanded = canSend && interaction.quickCommandSessionID == session.id
        let isPinnedFav = store.preferences.favorites.contains(session.id)

        return VStack(spacing: 0) {
            PopoverSessionRow(
                session: session,
                slotNumber: slotNum,
                emphasized: emphasized,
                focused: isFocused,
                drawerOpen: isExpanded,
                isFavorite: isPinnedFav,
                canSendCommand: canSend,
                onOpenT3: {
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
                onToggleFavorite: { store.toggleFavorite(session) }
            )

            if isExpanded {
                QuickCommandDrawerView(
                    session: session,
                    commands: store.preferences.commands,
                    promptText: $interaction.quickPromptText,
                    disabled: session.isStale || store.isSending,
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

    private func sectionCaption(title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textTertiary)
            Text("\(count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(DeckPalette.textTertiary.opacity(0.75))
            Spacer()
        }
        .padding(.horizontal, 6)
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

            Text("暂无活跃 Agent 会话")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)

            Text("启动任意已接入的 Agent 会话后自动呈现。")
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textSecondary)

            HStack(spacing: 7) {
                Button("刷新") { store.input(.refresh) }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button("配置项目…") { onOpenSettings(.workspaces) }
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
                            Text("默认动效")
                            if store.preferences.followSlot == SessionBoard.dynamicAmbient && store.preferences.lighting == .standard {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.focus)
                    } label: {
                        HStack {
                            Text("静谧专注")
                            if store.preferences.followSlot == SessionBoard.dynamicAmbient && store.preferences.lighting == .focus {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.minimal)
                    } label: {
                        HStack {
                            Text("极简纯色")
                            if store.preferences.followSlot == SessionBoard.dynamicAmbient && store.preferences.lighting == .minimal {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Divider()
                    Button {
                        store.edit(.followSlot(-1))
                    } label: {
                        HStack {
                            Text("关闭光幕")
                            if store.preferences.followSlot == -1 { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    Button("打开灯光工作室…") { onOpenLighting() }
                } label: {
                    controlCenterModule(
                        icon: "sparkles",
                        title: "氛围灯",
                        value: currentLightingLabel,
                        active: store.preferences.followSlot != -1,
                        hasChevron: true
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                Button {
                    store.edit(.hotkeys(!store.preferences.globalHotkeys))
                } label: {
                    controlCenterModule(
                        icon: "command",
                        title: "快捷键",
                        value: store.preferences.globalHotkeys ? "已开启" : "已关闭",
                        active: store.preferences.globalHotkeys,
                        hasChevron: false
                    )
                }
                .buttonStyle(TactilePadStyle(scale: 0.97))

                Button {
                    store.edit(.notifications(!store.preferences.notifications))
                } label: {
                    controlCenterModule(
                        icon: store.preferences.notifications ? "bell.fill" : "bell.slash",
                        title: "通知",
                        value: store.preferences.notifications ? "已开启" : "已关闭",
                        active: store.preferences.notifications,
                        hasChevron: false
                    )
                }
                .buttonStyle(TactilePadStyle(scale: 0.97))
            }

            if !store.preferences.profiles.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "tray.full")
                        .font(.system(size: 10))
                        .foregroundStyle(DeckPalette.textTertiary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(store.preferences.profiles) { profile in
                                let matched = profile.matches(store.preferences)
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
            PopoverFooterButton(title: "打开控制台", shortcut: "⌘O", icon: "square.grid.2x2", action: onOpenDashboard)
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

// MARK: - Two-Tier Progressive Session Row & Inline Quick Command Drawer

private struct PopoverSessionRow: View {
    @Environment(\.colorScheme) private var scheme
    let session: DeckSession
    let slotNumber: Int?
    let emphasized: Bool
    let focused: Bool
    let drawerOpen: Bool
    let isFavorite: Bool
    let canSendCommand: Bool
    let onOpenT3: () -> Void
    let onToggleQuickCommands: () -> Void
    let onInspect: () -> Void
    let onToggleFavorite: () -> Void

    @State private var hovered = false
    @State private var cmdHovered = false

    private var signal: DeckSessionSignal {
        DeckSessionSignal(session: session, mutedTextColor: DeckPalette.textTertiary)
    }

    private var isActiveOrUrgent: Bool {
        emphasized || signal.hasActiveSignal || session.isStale
    }

    private var isCompactQuietRow: Bool {
        !isActiveOrUrgent && !focused && !drawerOpen
    }

    private var showQuickCommandTrigger: Bool {
        canSendCommand && (hovered || focused || drawerOpen)
    }

    private var signalDotColor: Color { signal.dotColor }
    private var statusText: String { signal.compactLabel }
    private var statusTextColor: Color { signal.textColor }

    private var subtitleLine: String {
        let rel = DeckTimeFormatter.shortRelative(session.updatedAt)
        var parts: [String] = [session.harness.shortLabel, session.host.shortLabel, session.project.name]
        if let rel {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onOpenT3) {
                HStack(spacing: 8) {
                    slotIndicator

                    if isCompactQuietRow {
                        // Ultra-clean 1-line layout for quiet done/idle sessions
                        HStack(spacing: 4) {
                            Text(session.title)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(DeckPalette.textPrimary.opacity(0.92))
                                .lineLimit(1)
                            if isFavorite {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 7.5))
                                    .foregroundStyle(DeckPalette.textTertiary)
                            }
                        }

                        Spacer(minLength: 4)

                        if !showQuickCommandTrigger {
                            HStack(spacing: 3.5) {
                                if session.state == .finished {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                                Text(DeckTimeFormatter.shortRelative(session.updatedAt) ?? session.state.title)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textTertiary)
                            }
                            .fixedSize()
                        }
                    } else {
                        // Rich 2-line layout for urgent, running, or focused sessions
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(session.title)
                                    .font(.system(size: 12, weight: emphasized ? .semibold : .medium))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                    .lineLimit(1)
                                if isFavorite {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 8))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                            }

                            Text(subtitleLine)
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        QuietStatusLabel(title: statusText, dotColor: signalDotColor, textColor: statusTextColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(
                session.host.supportsJump
                    ? "\(session.title)（\(session.harness.shortLabel) · \(session.host.displayName) · \(session.project.name)）"
                    : "\(session.title)（\(session.host.displayName)：\(DeckHost.statusOnlyHint)）"
            )

            // Progressive quick-command trigger: hidden at rest to avoid repetitive stacked boxes
            if showQuickCommandTrigger {
                Button(action: onToggleQuickCommands) {
                    Image(systemName: drawerOpen ? "chevron.up" : "paperplane")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle((drawerOpen || cmdHovered) ? DeckPalette.accent : DeckPalette.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            (drawerOpen || cmdHovered)
                                ? DeckPalette.accentSoft
                                : (scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .onHover { cmdHovered = $0 }
                .help(drawerOpen ? "收起快捷指令（Esc）" : "发送快捷指令（⌘K）")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, isCompactQuietRow ? 6 : 8)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(rowBackground)
                if emphasized || focused {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme, elevated: focused))
                }
            }
        )
        .overlay(
            Group {
                if focused {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .strokeBorder(DeckPalette.accent.opacity(0.80), lineWidth: 1.2)
                } else if emphasized {
                    SpecularRimBorder(cornerRadius: 10.5, lineWidth: 0.8, emphasis: 1.0)
                }
            }
        )
        .shadow(
            color: (emphasized || focused) ? DeckPalette.contactShadow(for: scheme).opacity(0.45) : .clear,
            radius: focused ? 4 : 2,
            x: 0,
            y: 1
        )
        .onHover { hovered = $0 }
        .contextMenu {
            if session.host.supportsJump {
                Button("在 \(session.host.displayName) 中打开", action: onOpenT3)
            } else {
                Button("仅状态展示（\(session.host.displayName)）", action: {}).disabled(true)
            }
            if canSendCommand {
                Button("发送快捷指令…", action: onToggleQuickCommands)
            }
            Button("在主控制台查看", action: onInspect)
            Divider()
            Button(isFavorite ? "取消固定收藏" : "固定到收藏", action: onToggleFavorite)
            Button("拷贝会话标题") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.title, forType: .string)
            }
        }
    }

    @ViewBuilder
    private var slotIndicator: some View {
        if let slotNumber {
            Text("A\(slotNumber)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(focused ? .white : (emphasized ? DeckPalette.textPrimary : DeckPalette.textTertiary))
                .frame(width: 25, height: 20)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(
                                focused
                                    ? DeckPalette.accent
                                    : (emphasized
                                        ? (scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                                        : (scheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.035)))
                            )
                        if emphasized || focused {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(focused ? 0.22 : (scheme == .dark ? 0.08 : 0.55)), Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(
                            focused
                                ? Color.white.opacity(0.28)
                                : (emphasized ? Color.white.opacity(scheme == .dark ? 0.14 : 0.5) : Color.clear),
                            lineWidth: 0.7
                        )
                )
                .shadow(color: emphasized || focused ? DeckPalette.contactShadow(for: scheme).opacity(0.45) : .clear, radius: 0.5, x: 0, y: 0.8)
        } else {
            Circle()
                .fill(signalDotColor)
                .frame(width: 6.5, height: 6.5)
                .frame(width: 25)
        }
    }

    private var rowBackground: Color {
        if focused {
            return scheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.95)
        }
        if hovered {
            return scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.045)
        }
        if emphasized {
            return scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.78)
        }
        return Color.clear
    }
}

private struct QuickCommandDrawerView: View {
    @Environment(\.colorScheme) private var scheme
    let session: DeckSession
    let commands: [DeckCommand]
    @Binding var promptText: String
    let disabled: Bool
    let onSelectCommand: (String) -> Void
    let onInspectInDeck: () -> Void

    private var canSubmitCustom: Bool {
        !disabled && !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("快捷指令")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                Spacer()
                Button("在控制台展开") { onInspectInDeck() }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DeckPalette.accent)
                    .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(commands.enumerated()), id: \.element.id) { idx, cmd in
                        Button {
                            onSelectCommand(cmd.prompt)
                        } label: {
                            HStack(spacing: 4) {
                                Text("C\(idx + 1)")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Text(cmd.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4.5)
                            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.75))
                        }
                        .buttonStyle(TactilePadStyle(scale: 0.96))
                        .disabled(disabled)
                        .help(cmd.prompt)
                    }
                }
                .padding(.trailing, 14)
            }
            .mask(
                HStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 18)
                }
            )

            HStack(spacing: 6) {
                TextField("输入自定义指令…", text: $promptText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .onSubmit {
                        if canSubmitCustom {
                            onSelectCommand(promptText)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.8))

                Button {
                    onSelectCommand(promptText)
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 24)
                        .background(
                            canSubmitCustom ? DeckPalette.accent : DeckPalette.textTertiary.opacity(0.35),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitCustom)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(scheme == .dark ? Color.black.opacity(0.24) : Color.black.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(DeckPalette.borderStrong, lineWidth: 0.75)
        )
        .padding(.top, 4)
    }
}

private struct PopoverBoundEmptySlotRow: View {
    @Environment(\.colorScheme) private var scheme
    let slotNumber: Int
    let project: DeckProject
    let onActivate: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: 8) {
                Text("A\(slotNumber)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .frame(width: 24, height: 19)
                    .background(
                        scheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                Text(project.name)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(hovered ? "新建会话" : "已绑定")
                    .font(.system(size: 10))
                    .foregroundStyle(hovered ? DeckPalette.accent : DeckPalette.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                hovered ? (scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.045)) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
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
