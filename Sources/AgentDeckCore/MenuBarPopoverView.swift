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
public final class PopoverInteractionModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "menubar-popover"
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public var filter: PopoverFilter = .all {
        didSet { if oldValue != filter { cachedPartition = nil } }
    }
    @Published public var selectedProjectID: UUID? = nil {
        didSet { if oldValue != selectedProjectID { cachedPartition = nil } }
    }
    @Published public var selectedHostKind: DeckHostKind? = nil {
        didSet { if oldValue != selectedHostKind { cachedPartition = nil } }
    }
    @Published public var focusedSessionID: String? = nil
    @Published public var quickCommandSessionID: String? = nil
    @Published public var quickPromptText: String = ""
    @Published public var isPinned: Bool = false

    private struct CachedPartition {
        let snapshotVersion: UInt64
        let usedStoreFallback: Bool
        let fallbackSnapshot: DeckSurfaceSnapshot?
        let filter: PopoverFilter
        let effectiveProjectID: UUID?
        let selectedHostKind: DeckHostKind?
        let attention: [DeckSurfaceSessionItem]
        let secondary: [DeckSurfaceSessionItem]
    }

    private var hasRenderedSnapshot = false
    private var snapshotVersion: UInt64 = 0
    private var cachedPartition: CachedPartition?
    private(set) var partitionRebuildCount: Int = 0

    public init() {}

    public func render(snapshot: DeckSurfaceSnapshot) {
        if hasRenderedSnapshot && self.snapshot == snapshot {
            return
        }
        hasRenderedSnapshot = true
        snapshotVersion &+= 1
        cachedPartition = nil
        self.snapshot = snapshot
        if let focused = focusedSessionID,
           !snapshot.sessions.contains(where: { $0.id == focused }) {
            focusedSessionID = nil
        }
        if let cmdID = quickCommandSessionID,
           !snapshot.sessions.contains(where: { $0.id == cmdID }) {
            quickCommandSessionID = nil
            quickPromptText = ""
        }
    }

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

    public func partitionItems(in store: DeckStore? = nil) -> (attention: [DeckSurfaceSessionItem], secondary: [DeckSurfaceSessionItem]) {
        let usedStoreFallback: Bool
        let sourceSnapshot: DeckSurfaceSnapshot
        if hasRenderedSnapshot {
            usedStoreFallback = false
            sourceSnapshot = snapshot
        } else if let store {
            usedStoreFallback = true
            sourceSnapshot = store.surfaceSnapshot
        } else {
            usedStoreFallback = false
            sourceSnapshot = snapshot
        }
        let activeProjectID = store.map { effectiveProjectID(in: $0) } ?? selectedProjectID
        let activeHost = selectedHostKind

        if let cached = cachedPartition,
           cached.snapshotVersion == snapshotVersion,
           cached.usedStoreFallback == usedStoreFallback,
           cached.filter == filter,
           cached.effectiveProjectID == activeProjectID,
           cached.selectedHostKind == activeHost,
           (!usedStoreFallback || cached.fallbackSnapshot == sourceSnapshot) {
            return (cached.attention, cached.secondary)
        }

        func matches(_ item: DeckSurfaceSessionItem) -> Bool {
            let projectOK = (activeProjectID == nil || item.session.project.id == activeProjectID)
            let hostOK = (activeHost == nil || item.session.host.kind == activeHost)
            return projectOK && hostOK
        }
        let attentionItems: [DeckSurfaceSessionItem] = filter == .running
            ? []
            : sourceSnapshot.projectedAttentionItems.filter(matches)
        let secondaryItems: [DeckSurfaceSessionItem]
        switch filter {
        case .attention:
            secondaryItems = []
        case .running:
            secondaryItems = sourceSnapshot.projectedItems.filter { $0.state == .working && matches($0) }
        case .all:
            let attentionIDs = Set(attentionItems.map(\.id))
            secondaryItems = sourceSnapshot.projectedItems.filter { !attentionIDs.contains($0.id) && matches($0) }
        }

        partitionRebuildCount += 1
        cachedPartition = CachedPartition(
            snapshotVersion: snapshotVersion,
            usedStoreFallback: usedStoreFallback,
            fallbackSnapshot: usedStoreFallback ? sourceSnapshot : nil,
            filter: filter,
            effectiveProjectID: activeProjectID,
            selectedHostKind: activeHost,
            attention: attentionItems,
            secondary: secondaryItems
        )
        return (attentionItems, secondaryItems)
    }

    public func partitionSessions(in store: DeckStore) -> (attention: [DeckSession], secondary: [DeckSession]) {
        let parts = partitionItems(in: store)
        return (parts.attention.map(\.session), parts.secondary.map(\.session))
    }

    public var visibleItems: [DeckSurfaceSessionItem] {
        let parts = partitionItems()
        return parts.attention + parts.secondary
    }

    public func visibleSessions(in store: DeckStore) -> [DeckSession] {
        let parts = partitionSessions(in: store)
        return parts.attention + parts.secondary
    }

    public func moveFocus(by delta: Int, store: DeckStore? = nil) {
        let parts = partitionItems(in: store)
        let list = parts.attention + parts.secondary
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

    public func focusedSession(in store: DeckStore? = nil) -> DeckSession? {
        let parts = partitionItems(in: store)
        let list = parts.attention + parts.secondary
        if let id = focusedSessionID, let found = list.first(where: { $0.id == id }) {
            return found.session
        }
        return list.first?.session
    }
}

struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var visibility: DeckWindowVisibility
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var interaction: PopoverInteractionModel
    @ObservedObject var updater: AppUpdater
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue

    let onOpenDashboard: () -> Void
    var onOpenQuickSwitcher: () -> Void = {}
    let onInspectSession: (DeckSession) -> Void
    let onPrepareCommand: (DeckSession, String) -> Void
    let onOpenSettings: (SettingsPane) -> Void
    var onOpenUpdates: (Bool) -> Void = { _ in }
    let onOpenLighting: () -> Void
    let onDismissIfUnpinned: () -> Void
    let onQuit: () -> Void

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

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var missingPermissions: [DeckPermissionRequirement] {
        DeckPermissionRequirement
            .evaluate(
                snapshot: permissions.snapshot,
                preferences: store.preferences,
                t3DetectedAvailable: store.t3Availability.isAvailable
            )
            .filter(\.needsAttention)
    }

    private var missingPermissionCount: Int {
        missingPermissions.count
    }

    private var activeProjectName: String {
        guard let id = interaction.effectiveProjectID(in: store),
              let project = store.allProjects.first(where: { $0.id == id }) else {
            return "全部工作区"
        }
        return project.name
    }

    private var currentLightingLabel: String {
        if !store.preferences.ambientEnabled { return "已关闭" }
        let cfg = store.preferences.lighting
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
            || store.activeHostKinds.count > 1
            || interaction.selectedHostKind != nil
            || store.allProjects.count > 1
    }

    private var showAmbientStrip: Bool {
        interaction.snapshot.ambientEnabled && !interaction.snapshot.sessions.isEmpty
    }

    private var refreshTooltip: String {
        if let last = store.lastRefresh {
            return "立即刷新（⌘R）· 上次同步 \(last.formatted(date: .omitted, time: .shortened))"
        }
        return "刷新会话和工作区（⌘R）"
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

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            BrandEmblem(size: 26)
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
                snapshot: store.surfaceSnapshot,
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
                            Text("全部来源")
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

            if store.allProjects.count > 1 {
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
                if store.errors.isEmpty {
                    if store.lastRefresh == nil {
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
                let anchorMatcher = DeckAnchorMatcher()
                let configuredAnchors = store.preferences.anchors
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 9) {
                        if !attention.isEmpty {
                            VStack(spacing: 4) {
                                ForEach(attention) { item in
                                    let labels = configuredAnchors.isEmpty
                                        ? []
                                        : configuredAnchors.compactMap { anchorMatcher.matches($0, item.session) ? $0.label : nil }
                                    sessionItemWithDrawer(item: item, anchorLabels: labels, emphasized: true)
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("待处理会话，\(attention.count) 条")
                        }

                        if !secondary.isEmpty {
                            VStack(spacing: 2) {
                                ForEach(secondary) { item in
                                    let labels = configuredAnchors.isEmpty
                                        ? []
                                        : configuredAnchors.compactMap { anchorMatcher.matches($0, item.session) ? $0.label : nil }
                                    sessionItemWithDrawer(item: item, anchorLabels: labels, emphasized: false)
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

                // Progressive keyboard/filter hint: invisible at rest, appears only when actively navigating or filtering
                if showContextualBar {
                    popoverDivider
                        .opacity(0.6)
                    HStack(spacing: 10) {
                        if let focused = interaction.focusedSession(in: store), interaction.focusedSessionID != nil {
                            let hint = store.canSendHostAction(to: focused)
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

    private func sessionItemWithDrawer(item: DeckSurfaceSessionItem, anchorLabels: [String], emphasized: Bool) -> some View {
        let session = item.session
        let isFocused = interaction.focusedSessionID == session.id
        let canSend = store.canSendHostAction(to: session)
        let isExpanded = canSend && interaction.quickCommandSessionID == session.id
        let isPinnedFav = store.preferences.favorites.contains(session.id)

        return VStack(spacing: 0) {
            PopoverSessionRow(
                item: item,
                anchorLabels: anchorLabels,
                emphasized: emphasized,
                focused: isFocused,
                drawerOpen: isExpanded,
                isFavorite: isPinnedFav,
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
                            if store.preferences.ambientEnabled && store.preferences.lighting.matchesPreset(.standard) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.focus)
                    } label: {
                        HStack {
                            Text("静谧专注")
                            if store.preferences.ambientEnabled && store.preferences.lighting.matchesPreset(.focus) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        applyLightingPreset(.minimal)
                    } label: {
                        HStack {
                            Text("极简纯色")
                            if store.preferences.ambientEnabled && store.preferences.lighting.matchesPreset(.minimal) {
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
                            if !store.preferences.ambientEnabled { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    Button("Mac 顶部灯带设置…") { onOpenSettings(.menuBarLight) }
                    Button("MADE90 灯光设置…") { onOpenLighting() }
                } label: {
                    controlCenterModule(
                        icon: "sparkles",
                        title: "灯效",
                        value: currentLightingLabel,
                        active: store.preferences.ambientEnabled,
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

// MARK: - Two-Tier Progressive Session Row & Inline Quick Command Drawer

private struct PopoverSessionRow: View {
    @Environment(\.colorScheme) private var scheme
    let item: DeckSurfaceSessionItem
    var anchorLabels: [String] = []
    let emphasized: Bool
    let focused: Bool
    let drawerOpen: Bool
    let isFavorite: Bool
    let canSendCommand: Bool
    let onOpenSession: () -> Void
    let onToggleQuickCommands: () -> Void
    let onInspect: () -> Void
    let onToggleFavorite: () -> Void
    var onPinSessionAnchor: () -> Void = {}

    @State private var hovered = false
    @State private var cmdHovered = false

    private var session: DeckSession { item.session }

    private var signal: DeckSessionSignal {
        DeckSessionSignal(session: session, mutedTextColor: DeckPalette.textTertiary)
    }

    private var isActiveOrUrgent: Bool {
        emphasized || signal.hasActiveSignal || session.isStale
    }

    private var isCompactQuietRow: Bool {
        !isActiveOrUrgent && !focused && !drawerOpen && item.blockingSummary == nil
    }

    private var showQuickCommandTrigger: Bool {
        canSendCommand && (hovered || focused || drawerOpen)
    }

    private var signalDotColor: Color { signal.dotColor }
    private var statusText: String { signal.compactLabel }
    private var statusTextColor: Color { signal.textColor }

    private var subtitleLine: String? {
        [item.subtitle, DeckTimeFormatter.shortRelative(session.updatedAt)]
            .compactMap { $0 }.joined(separator: " · ").nonEmptyTrimmed
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onOpenSession) {
                HStack(spacing: 8) {
                    harnessIndicator

                    if isCompactQuietRow {
                        HStack(spacing: 5) {
                            Text(session.title)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(DeckPalette.textPrimary.opacity(0.92))
                                .lineLimit(1)
                            if let firstAnchor = anchorLabels.first {
                                Text(firstAnchor)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(DeckPalette.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(DeckPalette.accentSoft, in: Capsule())
                            }
                            if let subtitle = item.subtitle {
                                Text("· \(subtitle)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                    .lineLimit(1)
                            }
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
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                Text(session.title)
                                    .font(.system(size: 12, weight: emphasized ? .semibold : .medium))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                    .lineLimit(1)
                                if let firstAnchor = anchorLabels.first {
                                    Text(firstAnchor)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(DeckPalette.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(DeckPalette.accentSoft, in: Capsule())
                                }
                                if isFavorite {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 8))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                            }

                            if let subtitleLine {
                                Text(subtitleLine)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .lineLimit(1)
                            }

                            if let blocking = item.blockingSummary {
                                Text(blocking)
                                    .font(.system(size: 10))
                                    .foregroundStyle(
                                        session.state == .error
                                            ? DeckPalette.signalRed
                                            : (session.state == .waitingInput ? DeckPalette.signalAmber : DeckPalette.textTertiary)
                                    )
                                    .lineLimit(1)
                            }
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
                    ? item.sessionHelp
                    : "\(item.sessionHelp) · 仅可查看状态"
            )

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
                .help(drawerOpen ? "收起快捷命令（Esc）" : "发送快捷命令（⌘K）")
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
                Button("在 \(session.host.shortLabel) 中打开", action: onOpenSession)
            } else {
                Button("\(session.host.displayName) 仅可查看状态", action: {}).disabled(true)
            }
            if canSendCommand {
                Button("发送快捷命令…", action: onToggleQuickCommands)
            }
            Button("在控制台查看", action: onInspect)
            Divider()
            Button(isFavorite ? "取消置顶" : "置顶会话", action: onToggleFavorite)
            Button("添加到快捷入口", action: onPinSessionAnchor)
            Button("复制会话标题") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.title, forType: .string)
            }
        }
    }

    private var harnessIndicator: some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(signalDotColor)
                .frame(width: 5.5, height: 5.5)
            Text(item.harnessLabel)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(focused ? .white : (emphasized ? DeckPalette.textPrimary : DeckPalette.textSecondary))
                .lineLimit(1)
        }
        .padding(.horizontal, 5.5)
        .frame(height: 19)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    focused
                        ? DeckPalette.accent
                        : (scheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045))
                )
        )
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
                Text("快捷命令")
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
                TextField("输入指令…", text: $promptText)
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
