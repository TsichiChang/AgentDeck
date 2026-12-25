import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import Foundation
import SwiftUI

// MARK: - Pure Anchor Draft Normalization & Editing Helpers

/// Pure form state and mutation helpers for creating and updating Spatial Anchors in Settings.
public struct SettingsAnchorDraft: Equatable, Sendable {
    public var label: String
    public var path: String
    public var preferredHost: DeckHostKind

    public init(label: String = "", path: String = "", preferredHost: DeckHostKind = .t3) {
        self.label = label
        self.path = path
        self.preferredHost = preferredHost
    }

    public static func availableEmptyWorkspaceHosts(t3Enabled: Bool) -> [DeckHostKind] {
        DeckHostKind.allCases.filter { kind in
            kind.supportsEmptyWorkspaceLaunch && (kind != .t3 || t3Enabled)
        }
    }

    public func effectiveHost(t3Enabled: Bool) -> DeckHostKind {
        if !t3Enabled && preferredHost == .t3 {
            return .codexDesktop
        }
        return preferredHost
    }

    public var normalizedPath: String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var canSubmit: Bool {
        !normalizedPath.isEmpty
    }

    public mutating func applySelectedWorkspace(path: String, suggestedLabel: String) {
        self.path = path
        if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            label = suggestedLabel
        }
    }

    public func buildWorkspaceAnchor(t3Enabled: Bool) -> DeckAnchor? {
        let trimmedPath = normalizedPath
        guard !trimmedPath.isEmpty else { return nil }
        return DeckAnchor(
            label: label,
            target: .workspace(path: trimmedPath, preferredHost: effectiveHost(t3Enabled: t3Enabled))
        )
    }

    public mutating func reset() {
        label = ""
        path = ""
    }

    public static func updatingWorkspaceHost(_ anchor: DeckAnchor, to host: DeckHostKind) -> DeckAnchor {
        guard case .workspace(let path, _) = anchor.target else { return anchor }
        var updated = anchor
        updated.target = .workspace(path: path, preferredHost: host)
        return updated
    }

    public static func updatingIndicatorMode(_ anchor: DeckAnchor, to mode: DeckKeyIndicatorMode) -> DeckAnchor {
        var updated = anchor
        updated.indicatorKeyMode = mode
        return updated
    }
}

// MARK: - Pane 3: Workspaces & Spatial Anchors

struct SettingsWorkspacesAndAnchorsPane: View {
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject var hotkeyCenter: HotkeyCenter
    @ObservedObject var navigation: SettingsNavigationState

    @State private var projectPath = ""
    @State private var showManualProjectInput = false
    @State private var anchorDraft = SettingsAnchorDraft()
    @State private var confirmClearAnchors = false

    @MainActor
    init(
        store: DeckStore,
        hotkeyCenter: HotkeyCenter,
        navigation: SettingsNavigationState
    ) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.hotkeyCenter = hotkeyCenter
        self.navigation = navigation
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    private var isT3Enabled: Bool {
        preferencesSlice.isT3Enabled
    }

    private var emptyWorkspaceHostChoices: [DeckHostKind] {
        SettingsAnchorDraft.availableEmptyWorkspaceHosts(t3Enabled: isT3Enabled)
    }

    private var effectiveNewAnchorHost: DeckHostKind {
        anchorDraft.effectiveHost(t3Enabled: isT3Enabled)
    }

    var body: some View {
        let shouldShowManualEntry = !isT3Enabled
            || !preferences.watchAllT3Projects
            || !preferences.projects.isEmpty
            || showManualProjectInput
            || navigation.highlightedEntryID == "manual-projects"

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "工作区",
                icon: "folder.badge.gearshape"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    if isT3Enabled {
                        StudioToggleRow(
                            title: "自动发现 T3 工作区",
                            subtitle: "开启后，新建的 T3 工作区也会出现在列表中。",
                            isOn: Binding(
                                get: { preferences.watchAllT3Projects },
                                set: { value in store.edit(.watchAllT3Projects(value)) }
                            )
                        )

                        if preferences.watchAllT3Projects && !preferencesSlice.discoveredProjects.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(preferencesSlice.discoveredProjects) { project in
                                        HStack(spacing: 4) {
                                            Image(systemName: "folder")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(DeckPalette.textTertiary)
                                            Text(project.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(DeckPalette.textPrimary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(DeckPalette.surfaceRecessed, in: Capsule())
                                        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
                                        .help(project.path)
                                    }
                                }
                            }
                        }
                    }

                    if !preferences.projects.isEmpty {
                        StudioDivider()
                        VStack(spacing: 6) {
                            ForEach(preferences.projects) { project in
                                HStack(spacing: 10) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(DeckPalette.textSecondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(project.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(DeckPalette.textPrimary)
                                        Text(project.path)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(DeckPalette.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button {
                                        store.removeProject(project.id)
                                        navigation.showNotice("已移除工作区「\(project.name)」")
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                    }
                                    .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                                    .help("从列表移除，保留本地文件")
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                            }
                        }
                    }

                    if shouldShowManualEntry {
                        HStack(spacing: 8) {
                            HStack(spacing: 7) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 12))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                TextField("工作区路径", text: $projectPath)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

                            Button("添加") {
                                if store.addProject(projectPath) {
                                    projectPath = ""
                                    navigation.showNotice("已添加工作区")
                                }
                            }
                            .buttonStyle(DeckProminentButtonStyle(compact: true))
                            .disabled(projectPath.nonEmptyTrimmed == nil)

                            Button("选择文件夹…") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = false
                                panel.canChooseDirectories = true
                                panel.allowsMultipleSelection = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    if store.addProject(url.path) {
                                        navigation.showNotice("已添加「\(url.lastPathComponent)」")
                                    }
                                }
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showManualProjectInput = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("添加本地工作区…")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(DeckPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
            .settingsSearchHighlight(["watch-all-t3", "manual-projects"], highlightedID: navigation.highlightedEntryID)

            anchorStudioSection
        }
        .alert("清空快捷入口", isPresented: $confirmClearAnchors) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) {
                if store.edit(.clearAnchors) {
                    navigation.showNotice("已清空快捷入口")
                }
            }
        } message: {
            Text("将移除所有工作区和会话的快捷入口，保留原有文件和会话。")
        }
    }

    private var anchorStudioSection: some View {
        StudioSectionCard(
            "快捷入口",
            subtitle: "优先打开待处理会话。没有活跃会话时，打开新建会话界面。",
            icon: "pin.square.fill",
            trailing: {
                HStack(spacing: 6) {
                    SettingsAddSessionAnchorMenu(
                        surface: store.dashboardSurface,
                        onAddSession: { session in
                            let anchor = DeckAnchor(
                                label: session.title,
                                target: .session(sessionId: session.id, titleHint: session.title)
                            )
                            if store.edit(.upsertAnchor(anchor)) {
                                navigation.showNotice("已添加快捷入口「\(session.title)」")
                            }
                        }
                    )

                    if !preferences.anchors.isEmpty {
                        Button("清空全部") {
                            confirmClearAnchors = true
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                // Quick Add Workspace Anchor Bar
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("入口名称（选填）", text: $anchorDraft.label)
                            .help("留空时使用文件夹名")
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 150)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))

                        TextField("工作区路径", text: $anchorDraft.path)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))

                        SettingsAnchorWorkspaceQuickPickMenu(
                            surface: store.dashboardSurface,
                            preferencesSlice: preferencesSlice,
                            onSelectProject: { proj in
                                anchorDraft.applySelectedWorkspace(path: proj.path, suggestedLabel: proj.name)
                            }
                        )

                        Button("浏览…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                anchorDraft.applySelectedWorkspace(path: url.path, suggestedLabel: url.lastPathComponent)
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }

                    HStack(spacing: 8) {
                        Text("无会话时使用")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)

                        Menu {
                            ForEach(emptyWorkspaceHostChoices) { hostKind in
                                Button {
                                    anchorDraft.preferredHost = hostKind
                                } label: {
                                    HStack {
                                        Text(hostKind.displayName)
                                        if effectiveNewAnchorHost == hostKind { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(effectiveNewAnchorHost.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.8))
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)

                        Spacer()

                        Button {
                            guard let anchor = anchorDraft.buildWorkspaceAnchor(t3Enabled: isT3Enabled) else { return }
                            if store.edit(.upsertAnchor(anchor)) {
                                anchorDraft.reset()
                                navigation.showNotice("已添加快捷入口「\(anchor.label)」")
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("添加工作区入口")
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(!anchorDraft.canSubmit)
                    }
                }
                .padding(11)
                .background(DeckPalette.surfaceRecessed.opacity(0.55), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))

                if preferences.anchors.isEmpty {
                    Text("添加入口后，可以为它绑定快捷键和键盘指示灯。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 9) {
                        ForEach(preferences.anchors) { anchor in
                            anchorEditorRow(anchor)
                        }
                    }
                }
            }
        }
        .settingsSearchHighlight(["anchors"], highlightedID: navigation.highlightedEntryID)
    }

    private func anchorEditorRow(_ anchor: DeckAnchor) -> some View {
        let issue = hotkeyCenter.issuesByTarget[.anchor(anchor.id)]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                SettingsAnchorLiveSummary(
                    surface: store.dashboardSurface,
                    anchor: anchor,
                    resolvePrimary: { store.primarySession(for: anchor) }
                )

                Spacer(minLength: 8)

                if case .workspace(_, let currentHost) = anchor.target {
                    Menu {
                        ForEach(emptyWorkspaceHostChoices) { hostKind in
                            Button {
                                _ = store.edit(.upsertAnchor(SettingsAnchorDraft.updatingWorkspaceHost(anchor, to: hostKind)))
                            } label: {
                                HStack {
                                    Text("无会话时用 \(hostKind.displayName)")
                                    if currentHost == hostKind { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Text(currentHost.shortLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("没有活跃会话时，用此应用打开工作区")
                }

                Made90PhysicalKeyPicker(
                    mode: anchor.indicatorKeyMode,
                    inferredKey: anchor.shortcut?.inferredKeyCode,
                    onSelectMode: { selectedMode in
                        _ = store.edit(.upsertAnchor(SettingsAnchorDraft.updatingIndicatorMode(anchor, to: selectedMode)))
                    }
                )

                ShortcutRecorderButton(
                    target: .anchor(anchor.id),
                    hotkeyCenter: hotkeyCenter,
                    onNotice: { navigation.showNotice($0) }
                )

                Button {
                    store.triggerAnchor(id: anchor.id)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("打开此入口")

                Button {
                    if store.edit(.removeAnchor(anchor.id)) {
                        navigation.showNotice("已移除快捷入口「\(anchor.label)」")
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                .help("移除快捷入口")
            }

            if let issue {
                Text(issue.message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DeckPalette.signalRed)
            }
        }
        .padding(11)
        .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(issue != nil ? DeckPalette.signalRed.opacity(0.65) : DeckPalette.border, lineWidth: issue != nil ? 1.1 : 0.8)
        )
    }
}

// MARK: - Narrow Surface Observers for Anchor Live State

private struct SettingsAnchorWorkspaceQuickPickMenu: View {
    @ObservedObject var surface: DashboardSurfaceModel
    @ObservedObject var preferencesSlice: DeckPreferencesSlice
    let onSelectProject: (DeckProject) -> Void

    private var projects: [DeckProject] {
        var result = preferencesSlice.preferences.projects
        var seen = Set(result.map(\.path))
        if preferencesSlice.isT3Enabled && preferencesSlice.preferences.watchAllT3Projects {
            for project in preferencesSlice.discoveredProjects where seen.insert(project.path).inserted {
                result.append(project)
            }
        }
        for session in surface.snapshot.sessions where seen.insert(session.project.path).inserted {
            result.append(session.project)
        }
        return result
    }

    var body: some View {
        let allProjects = projects
        if !allProjects.isEmpty {
            Menu {
                ForEach(allProjects) { proj in
                    Button("\(proj.name) (\(proj.path))") {
                        onSelectProject(proj)
                    }
                }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 11.5))
            }
            .menuStyle(.button)
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .help("选择已有工作区")
        }
    }
}

private struct SettingsAddSessionAnchorMenu: View {
    @ObservedObject var surface: DashboardSurfaceModel
    let onAddSession: (DeckSession) -> Void

    var body: some View {
        if !surface.snapshot.sessions.isEmpty {
            Menu {
                ForEach(surface.snapshot.sessions) { session in
                    Button {
                        onAddSession(session)
                    } label: {
                        Text("\(session.harness.shortLabel) · \(session.title)")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                    Text("添加会话…")
                }
            }
            .menuStyle(.button)
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
        }
    }
}

private struct SettingsAnchorLiveSummary: View {
    @ObservedObject var surface: DashboardSurfaceModel
    let anchor: DeckAnchor
    let resolvePrimary: () -> DeckSession?

    var body: some View {
        let primary = resolvePrimary()
        let dotHex = primary.map { surface.snapshot.colorHex(for: $0.state) } ?? DeckColorHex.emptyStateColor

        HStack(spacing: 9) {
            Circle()
                .fill(Color(deckHex: dotHex))
                .frame(width: 7.5, height: 7.5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(anchor.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)

                    if let primary {
                        Text("\(primary.title) · \(primary.state.title)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text("暂无活跃会话")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }

                Text(anchor.targetSummary)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
