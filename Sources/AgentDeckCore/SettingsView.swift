import AppKit
import Carbon.HIToolbox
import Made90Lighting
import SwiftUI

// MARK: - Commands Studio (C1–C7)

struct CommandsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 2)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header Banner
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckPalette.surfaceElevated)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                        Image(systemName: "command")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                    }
                    .frame(width: 36, height: 36)
                    .overlay(SpecularRimBorder(cornerRadius: 10, lineWidth: 0.9, emphasis: 1.15))
                    .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1.5, x: 0, y: 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("快捷命令")
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("编辑后自动保存。发送到 T3 前，需确认目标和内容。")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }

                    Spacer()

                    Button {
                        store.edit(.resetCommands)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text("恢复默认")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }

                // Symmetric 4x2 Grid (C1–C7 + Quick Guide Card)
                let canDraft = store.canUseQuickCommandsOnSelection && !store.isSending
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                        HostActionEditorCard(
                            index: index,
                            command: command,
                            hotkeyDisplay: store.preferences.hotkeyBindings.t3Commands[command.id]?.displayString,
                            canDraft: canDraft,
                            onSaveTitle: { value in
                                guard store.preferences.commands.contains(where: { $0.id == command.id }) else { return }
                                store.edit(.commandTitle(command.id, value))
                            },
                            onSavePrompt: { value in
                                guard store.preferences.commands.contains(where: { $0.id == command.id }) else { return }
                                store.edit(.commandPrompt(command.id, value))
                            },
                            onTestDraft: { store.input(.command(index)) }
                        )
                    }
                    commandGuideCard
                }
            }
            .padding(20)
        }
    }

    private var commandGuideCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DeckPalette.textSecondary)
                Text("使用快捷命令")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 8) {
                guideBullet(icon: "hand.tap", text: "在控制台或菜单栏选择会话，再点击命令。")
                guideBullet(icon: "command", text: "在「设置 → 快捷键与通知」绑定快捷键。")
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.58 : 0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeckPalette.border, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
        )
    }

    private func guideBullet(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textTertiary)
                .frame(width: 15)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Debounced editor card for a single preset Host Action so typing stays silky-smooth
/// instead of performing synchronous atomic `preferences.json` writes on every character.
private struct HostActionEditorCard: View {
    @Environment(\.colorScheme) private var scheme
    let index: Int
    let command: DeckCommand
    let hotkeyDisplay: String?
    let canDraft: Bool
    let onSaveTitle: (String) -> Void
    let onSavePrompt: (String) -> Void
    let onTestDraft: () -> Void

    @State private var draftTitle: String
    @State private var draftPrompt: String
    @State private var saveTask: Task<Void, Never>?

    init(
        index: Int,
        command: DeckCommand,
        hotkeyDisplay: String?,
        canDraft: Bool,
        onSaveTitle: @escaping (String) -> Void,
        onSavePrompt: @escaping (String) -> Void,
        onTestDraft: @escaping () -> Void
    ) {
        self.index = index
        self.command = command
        self.hotkeyDisplay = hotkeyDisplay
        self.canDraft = canDraft
        self.onSaveTitle = onSaveTitle
        self.onSavePrompt = onSavePrompt
        self.onTestDraft = onTestDraft
        _draftTitle = State(initialValue: command.title)
        _draftPrompt = State(initialValue: command.prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                KeycapBadge(text: "C\(index + 1)", highlighted: false, fontSize: 11)
                if let hotkeyDisplay {
                    Text(hotkeyDisplay)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                }
                Spacer()
                Button {
                    flushPendingSaves()
                    onTestDraft()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "paperplane")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("预览草稿")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!canDraft)
                .help(canDraft ? "预览发给当前会话的指令" : "先在控制台选择可发送指令的 T3 会话")
            }

            // Title input
            HStack(spacing: 6) {
                Image(systemName: "tag")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textTertiary)
                TextField("命令名称", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .onSubmit { flushPendingSaves() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt input
            TextEditor(text: $draftPrompt)
                .font(.system(size: 12))
                .foregroundStyle(DeckPalette.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 76)
                .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))
        }
        .padding(14)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surface)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(DeckPalette.surfaceSheen(for: scheme))
            }
        )
        .overlay(SpecularRimBorder(cornerRadius: 14, lineWidth: 0.9, emphasis: 1.0))
        .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.5), radius: 1, x: 0, y: 0.6)
        .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
        .onChange(of: draftTitle) { _, _ in scheduleSave() }
        .onChange(of: draftPrompt) { _, _ in scheduleSave() }
        .onChange(of: command) { _, updated in
            if saveTask == nil {
                if draftTitle != updated.title { draftTitle = updated.title }
                if draftPrompt != updated.prompt { draftPrompt = updated.prompt }
            }
        }
        .onDisappear { flushPendingSaves() }
    }

    private func scheduleSave() {
        guard draftTitle != command.title || draftPrompt != command.prompt else {
            saveTask?.cancel()
            saveTask = nil
            return
        }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            flushPendingSaves()
        }
    }

    private func flushPendingSaves() {
        saveTask?.cancel()
        saveTask = nil
        if draftTitle != command.title {
            onSaveTitle(draftTitle)
        }
        if draftPrompt != command.prompt {
            onSavePrompt(draftPrompt)
        }
    }
}

// MARK: - Dedicated Native macOS Settings Window View

struct SettingsWindowView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    @ObservedObject var permissions: DeckPermissionsMonitor
    @ObservedObject var hotkeyCenter: HotkeyCenter
    @ObservedObject var navigation: SettingsNavigationState
    @ObservedObject var loginManager: LaunchAtLoginManager
    @ObservedObject var harnessOnboarding: HarnessOnboardingController
    @ObservedObject var visibility: DeckWindowVisibility
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue
    @FocusState private var searchFocused: Bool
    @State private var hoveredPane: SettingsPane?
    @State private var pendingDeleteProfile: DeckProfile?
    @State private var confirmClearAnchors = false
    @State private var confirmClearHotkeys = false
    @State private var confirmResetTCC = false
    @State private var showManualProjectInput = false
    @State private var troubleshootingExpandedOverride: Bool? = nil
    @State private var expandedPreviewPaths: Set<String> = []
    @State private var newAnchorLabel: String = ""
    @State private var newAnchorPath: String = ""
    @State private var newAnchorHost: DeckHostKind = .t3

    var openQuickSwitcher: () -> Void = {}
    let openLighting: () -> Void

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var projectPath: String {
        get { ui.projectPath }
        nonmutating set { ui.projectPath = newValue }
    }
    private var profileName: String {
        get { ui.profileName }
        nonmutating set { ui.profileName = newValue }
    }

    private var permissionRequirements: [DeckPermissionRequirement] {
        DeckPermissionRequirement.evaluate(
            snapshot: permissions.snapshot,
            preferences: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
    }

    private var missingPermissionCount: Int {
        permissionRequirements.filter(\.needsAttention).count
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.search(navigation.searchQuery, includeT3: store.isT3Enabled)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 228)

            Rectangle()
                .fill(DeckPalette.border)
                .frame(width: 1)

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 740, minHeight: 560)
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
        .background(keyboardShortcutHooks)
        .onAppear {
            permissions.refresh()
            loginManager.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
            loginManager.refresh()
        }
        .onChange(of: navigation.focusSearchTrigger) { _, _ in
            searchFocused = true
        }
        .alert("删除配置方案", isPresented: Binding(
            get: { pendingDeleteProfile != nil },
            set: { if !$0 { pendingDeleteProfile = nil } }
        ), presenting: pendingDeleteProfile) { profile in
            Button("取消", role: .cancel) { pendingDeleteProfile = nil }
            Button("删除", role: .destructive) {
                if store.edit(.removeProfile(profile.id)) {
                    navigation.showNotice("已删除配置方案「\(profile.name)」")
                }
                pendingDeleteProfile = nil
            }
        } message: { profile in
            Text("确定要删除配置方案「\(profile.name)」吗？此操作无法撤销。")
        }
        .alert("清空快捷入口", isPresented: $confirmClearAnchors) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) {
                if store.edit(.clearAnchors) {
                    hotkeyCenter.sync()
                    navigation.showNotice("已清空快捷入口")
                }
            }
        } message: {
            Text("将移除所有工作区和会话的快捷入口，保留原有文件和会话。")
        }
        .alert("清空全局快捷键", isPresented: $confirmClearHotkeys) {
            Button("取消", role: .cancel) {}
            Button("全部解除", role: .destructive) {
                if store.edit(.clearAllHotkeys) {
                    hotkeyCenter.sync()
                    navigation.showNotice("已清空全局快捷键")
                }
            }
        } message: {
            Text("这会清除所有已录制的快捷键，包括快捷入口和 T3 快捷键。")
        }
        .alert("重置辅助功能授权", isPresented: $confirmResetTCC) {
            Button("取消", role: .cancel) {}
            Button("重置授权", role: .destructive) {
                permissions.resetStaleTCCEntries()
            }
        } message: {
            Text("重置后，需要在系统设置中重新允许 AgentDeck 使用辅助功能。")
        }
    }

    // MARK: - Keyboard Shortcuts (⌘1–⌘7, ⌘F)

    private var keyboardShortcutHooks: some View {
        Group {
            ForEach(SettingsPane.allCases) { pane in
                Button("") {
                    navigation.searchQuery = ""
                    navigation.selectedPane = pane
                }
                .keyboardShortcut(KeyEquivalent(Character(String(pane.shortcutNumber))), modifiers: .command)
            }
            Button("") {
                searchFocused = true
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    // MARK: - Translucent Sidebar

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Search Box below traffic lights
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(searchFocused ? DeckPalette.accent : DeckPalette.textTertiary)

                TextField("搜索设置…", text: $navigation.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = searchResults.first {
                            navigation.navigate(to: first.pane, highlight: first.id)
                        }
                    }
                    .onExitCommand {
                        if !navigation.searchQuery.isEmpty {
                            navigation.searchQuery = ""
                        } else {
                            searchFocused = false
                        }
                    }

                if !navigation.searchQuery.isEmpty {
                    if !searchResults.isEmpty {
                        Text("↩")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    Button {
                        navigation.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索（Esc）")
                } else if !searchFocused {
                    Text("⌘F")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(
                            scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                scheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(searchFocused ? DeckPalette.accent.opacity(0.65) : DeckPalette.borderStrong, lineWidth: searchFocused ? 1.25 : 0.8)
            )
            .padding(.top, 42)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                if !navigation.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sidebarSearchResults
                } else {
                    sidebarNavigationGroups
                }
            }

            StudioDivider()

            // Compact Version Footer (shows signing note only when non-stable)
            HStack(spacing: 6) {
                Text("AgentDeck")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                Text("v\(appVersion)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                Spacer()
                if !permissions.signingStatus.isStable {
                    Text("临时签名")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(
            ZStack {
                StudioVisualEffectView(material: .sidebar, blendingMode: .behindWindow, state: .followsWindowActiveState)
                (scheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.11).opacity(0.50) : Color(red: 0.96, green: 0.96, blue: 0.97).opacity(0.35))
            }
        )
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }

    private var sidebarNavigationGroups: some View {
        VStack(alignment: .leading, spacing: 14) {
            sidebarGroup(title: "应用与设备", panes: [.general, .harnesses, .workspaces, .hardware])
            sidebarGroup(title: "快捷操作与权限", panes: [.automation, .profiles, .permissions])
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }

    private func sidebarGroup(title: String, panes: [SettingsPane]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textTertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(panes) { pane in
                sidebarRow(pane)
            }
        }
    }

    private func sidebarRow(_ pane: SettingsPane) -> some View {
        let selected = navigation.selectedPane == pane
        let hovered = hoveredPane == pane

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                navigation.selectedPane = pane
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: pane.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DeckPalette.accent : DeckPalette.textSecondary)
                    .frame(width: 20, height: 20, alignment: .center)

                Text(pane.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                sidebarTrailingBadge(for: pane)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            selected
                                ? (scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
                                : (hovered ? (scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)) : Color.clear)
                        )
                    if selected {
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: scheme == .dark
                                        ? [Color.white.opacity(0.16), Color.white.opacity(0.04)]
                                        : [Color.white.opacity(0.65), Color.black.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(pane.subtitle)
        .onHover { isHovering in
            hoveredPane = isHovering ? pane : (hoveredPane == pane ? nil : hoveredPane)
        }
    }

    @ViewBuilder
    private func sidebarTrailingBadge(for pane: SettingsPane) -> some View {
        switch pane {
        case .harnesses:
            if let report = harnessOnboarding.report {
                let installed = report.harnesses.filter { $0.status == .installed }.count
                Text("\(installed)/\(report.harnesses.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(installed == report.harnesses.count ? DeckPalette.signalGreen : DeckPalette.textTertiary)
            }
        case .workspaces:
            if store.allProjects.count > 0 {
                Text("\(store.allProjects.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
        case .hardware:
            let status = store.surfaceSnapshot.keyboardLightStatus
            if status == .waiting || status == .connected {
                Circle()
                    .fill(status == .connected ? DeckPalette.signalGreen : DeckPalette.signalAmber)
                    .frame(width: 5.5, height: 5.5)
            }
        case .profiles:
            if !store.preferences.profiles.isEmpty {
                Text("\(store.preferences.profiles.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
        case .permissions:
            if missingPermissionCount > 0 {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DeckPalette.signalAmber)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(missingPermissionCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.signalAmber)
                }
            }
        default:
            EmptyView()
        }
    }

    private var sidebarSearchResults: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("搜索结果（\(searchResults.count)）")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DeckPalette.textTertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            if searchResults.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16))
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text("没有找到匹配的设置")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                    Button("清空搜索") { navigation.searchQuery = "" }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                        .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ForEach(searchResults) { entry in
                    Button {
                        navigation.navigate(to: entry.pane, highlight: entry.id)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: entry.pane.icon)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .frame(width: 18, height: 18)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                    .lineLimit(1)
                                Text(entry.pane.title)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Text(entry.subtitle)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(navigation.selectedPane == entry.pane && navigation.highlightedEntryID == entry.id
                                      ? DeckPalette.accentSoft
                                      : (scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.6)))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(DeckPalette.border, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
    }

    // MARK: - Detail Column

    private var detailColumn: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                detailHeader
                StudioDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        paneContent
                    }
                    .padding(18)
                }
            }
            .background(DeckPalette.canvas)

            if let notice = navigation.inlineNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(deckHex: "22C55E"))
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer(minLength: 4)
                    Button { navigation.inlineNotice = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
                .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 3)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: navigation.inlineNotice)
    }

    private var detailHeader: some View {
        let pane = navigation.selectedPane

        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                Image(systemName: pane.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DeckPalette.textPrimary)
            }
            .frame(width: 30, height: 30)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))

            Text(pane.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)

            Spacer(minLength: 8)

            detailHeaderTrailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 13)
        .background(DeckPalette.chrome)
    }

    @ViewBuilder
    private var detailHeaderTrailing: some View {
        switch navigation.selectedPane {
        case .harnesses:
            HStack(spacing: 8) {
                QuietStatusLabel(
                    title: store.isMonitorConnected ? "监控已连接" : "监控未连接",
                    dotColor: store.isMonitorConnected ? DeckPalette.signalGreen : DeckPalette.signalAmber,
                    textColor: store.isMonitorConnected ? DeckPalette.textSecondary : DeckPalette.signalAmber
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DeckPalette.surfaceRecessed, in: Capsule())
                .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))

                Button {
                    Task {
                        await harnessOnboarding.refresh()
                        navigation.showNotice("已更新接入状态")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("重新检测")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(harnessOnboarding.isBusy)
            }

        case .hardware:
            let status = store.surfaceSnapshot.keyboardLightStatus
            hardwareBadge(
                status.title,
                enabled: status == .waiting,
                active: status == .connected,
                help: store.ambientMessage
            )

        case .permissions:
            HStack(spacing: 8) {
                if missingPermissionCount > 0 {
                    QuietStatusLabel(
                        title: "\(missingPermissionCount) 项待授权",
                        dotColor: DeckPalette.signalAmber,
                        textColor: DeckPalette.signalAmber
                    )
                }

                Button {
                    permissions.refresh()
                    navigation.showNotice("已更新权限状态")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("重新检测")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var paneContent: some View {
        switch navigation.selectedPane {
        case .general:
            generalPane
        case .harnesses:
            harnessesPane
        case .workspaces:
            workspacesPane
        case .hardware:
            hardwarePane
        case .automation:
            automationPane
        case .profiles:
            profilesPane
        case .permissions:
            permissionsPane
        }
    }

    private func highlightGlow(_ entryIDs: [String]) -> Color {
        guard let active = navigation.highlightedEntryID, entryIDs.contains(active) else { return .clear }
        return DeckPalette.accent.opacity(0.65)
    }

    // MARK: - Pane 1: General & Menu Bar

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 13) {
            StudioSectionCard(
                "外观",
                icon: "paintbrush.fill"
            ) {
                HStack(spacing: 10) {
                    ForEach(DeckAppearance.allCases) { mode in
                        appearanceOptionCard(mode)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["appearance"]), lineWidth: 2)
            )

            StudioSectionCard(
                "菜单栏样式",
                icon: "menubar.rectangle"
            ) {
                let status = MenuBarStatusSignature(snapshot: store.surfaceSnapshot)
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(MenuBarDisplayStyle.allCases) { style in
                            menuBarStyleCard(style, status: status)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if store.preferences.menuBarStyle == .lightBar {
                        HStack {
                            Text(lightBarHint(status))
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                            Spacer(minLength: 4)
                            Button("调整灯效…", action: openLighting)
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["menubar-style"]), lineWidth: 2)
            )

            StudioSectionCard(
                "启动",
                icon: "power.circle.fill"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启动时打开控制台",
                        subtitle: "关闭此选项后，启动时只显示菜单栏图标。",
                        isOn: Binding(
                            get: { store.preferences.openWindowOnLaunch },
                            set: { value in
                                if store.edit(.openWindowOnLaunch(value)) {
                                    navigation.showNotice(value ? "已设为启动时打开控制台" : "启动时仅显示菜单栏图标")
                                }
                            }
                        )
                    )

                    StudioDivider()

                    StudioToggleRow(
                        title: "登录时自动启动",
                        subtitle: loginManager.requiresApproval
                            ? "请在「系统设置 → 通用 → 登录项」中允许 AgentDeck"
                            : nil,
                        isOn: Binding(
                            get: { loginManager.isEnabled },
                            set: { value in loginManager.setEnabled(value) }
                        )
                    )

                    if let note = loginManager.statusNote {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.accent)
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if loginManager.requiresApproval {
                                Button("打开登录项") { loginManager.openLoginItemsSettings() }
                                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                            }
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["launch-window", "login-item"]), lineWidth: 2)
            )
        }
    }

    private func appearanceOptionCard(_ mode: DeckAppearance) -> some View {
        let selected = appearance == mode
        return Button {
            appearanceRaw = mode.rawValue
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    switch mode {
                    case .light:
                        appearanceThumbnail(dark: false)
                    case .dark:
                        appearanceThumbnail(dark: true)
                    case .system:
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                appearanceThumbnail(dark: false)
                                    .frame(width: geo.size.width * 0.5)
                                    .clipped()
                                appearanceThumbnail(dark: true)
                                    .frame(width: geo.size.width * 0.5)
                                    .clipped()
                            }
                        }
                    }
                }
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(selected ? DeckPalette.accent : DeckPalette.borderStrong, lineWidth: selected ? 1.5 : 0.8)
                )

                HStack(spacing: 5) {
                    Image(systemName: mode.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? DeckPalette.accent : DeckPalette.textSecondary)
                    Text(mode.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.accent)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(selected ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.62))
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 11, lineWidth: 0.8, emphasis: 0.9)
                    }
                }
            )
            .shadow(color: selected ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.14) : .clear, radius: 7, x: 0, y: 2)
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
    }

    private func appearanceThumbnail(dark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Color(dark ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.145, alpha: 1) : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Circle().fill(dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)).frame(width: 4, height: 4)
                    Spacer()
                }
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(dark ? Color.white.opacity(0.10) : Color.white)
                        .frame(height: 18)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08))
                        .frame(height: 18)
                }
            }
            .padding(6)
        }
    }

    private func lightBarHint(_ status: MenuBarStatusSignature) -> String {
        if reduceTransparency { return "系统已开启“降低透明度”，改用光点和计数。" }
        if !store.preferences.ambientEnabled || (status.indicator.count > 0 && status.lightBar == nil) {
            return "当前灯效已关闭，改用光点和计数。"
        }
        return "灯带随会话状态变色，空闲时熄灭。"
    }

    private func menuBarStyleCard(_ style: MenuBarDisplayStyle, status: MenuBarStatusSignature) -> some View {
        let selected = store.preferences.menuBarStyle == style
        let (tone, count) = status.indicator
        let previewTone: MenuBarSemanticTone = count > 0 ? tone : .running
        let previewLight = MenuBarLight(tone: previewTone, lighting: store.preferences.lighting)
        let tint = Color(deckHex: previewLight?.rule.color ?? "2484FF")

        return Button {
            _ = store.edit(.menuBarStyle(style))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                // Realistic mini macOS Menu Bar slice preview
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: previewTone == .error || previewTone == .waiting ? "command.square.fill" : "command.square")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                            if style == .smartCount || style == .statusDot {
                                Circle()
                                    .fill(Color(nsColor: previewTone.dotColor ?? .systemBlue))
                                    .frame(width: 4.8, height: 4.8)
                                    .offset(x: 2, y: -1.5)
                            }
                        }
                        if style.showsCount {
                            Text(count > 0 ? "\(count)" : "2")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(DeckPalette.surface)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.7))

                    Text("19:42")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6.5)
                .background {
                    ZStack {
                        scheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.055)
                        if style == .lightBar {
                            LinearGradient(colors: [tint.opacity(0.94), tint.opacity(0.45), tint.opacity(0.08)],
                                           startPoint: .top, endPoint: .bottom)
                                .mask(LinearGradient(colors: [.white.opacity(0.3), .white, .white.opacity(0.3)],
                                                     startPoint: .leading, endPoint: .trailing))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(style.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.accent)
                        }
                    }
                    Text(style.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(8.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(selected ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.62))
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 11, lineWidth: 0.8, emphasis: 0.9)
                    }
                }
            )
            .shadow(color: selected ? DeckPalette.accent.opacity(scheme == .dark ? 0.22 : 0.14) : .clear, radius: 7, x: 0, y: 2)
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
        .accessibilityLabel(style.title)
        .accessibilityHint(style.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Pane 2: Managed setup and per-launch plugins

    private var harnessesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "会话监控",
                subtitle: "接入后可实时接收状态变化。写入前自动备份原文件。",
                icon: "point.3.connected.trianglepath.dotted",
                trailing: {
                    HStack(spacing: 6) {
                        Button("预览批量接入") {
                            Task { await harnessOnboarding.previewSetup() }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy)

                        Button("批量接入") {
                            Task {
                                await harnessOnboarding.applySetup()
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已更新接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if let error = harnessOnboarding.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.signalRed)
                            Text(error)
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if let backupDir = harnessOnboarding.lastBackupDirectory {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.signalGreen)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已备份 \(harnessOnboarding.lastBackups.count) 个文件")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Text(backupDir)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textSecondary)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 6)
                            Button("在访达中打开") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: backupDir)
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }

                    if let preview = harnessOnboarding.activePreviewPlan {
                        harnessPlanPreviewCard(preview)
                    }

                    if let report = harnessOnboarding.report {
                        VStack(spacing: 9) {
                            ForEach(report.harnesses) { item in
                                harnessStatusRow(item, runtime: report.repo.repoDir)
                            }
                        }

                        if report.harnesses.contains(where: \.hasManagedConfig) {
                            HStack {
                                Text("移除接入时会保留你的自定义配置。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Spacer()
                                Button("预览全部移除") {
                                    Task { await harnessOnboarding.previewUninstall() }
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                                .disabled(harnessOnboarding.isBusy)
                            }
                            .padding(.top, 2)
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在检查接入状态…")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        .padding(.vertical, 12)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["harness-onboarding"]), lineWidth: 2)
            )

            if let report = harnessOnboarding.report {
                ForEach(HarnessDefinition.catalog) { definition in
                    if !report.harnesses.contains(where: { $0.harness == definition.id }),
                       let command = definition.launchCommand(runtime: report.repo.repoDir) {
                        pluginCard(definition, command: command)
                    }
                }
            }
            t3HostIntegrationCard
        }
        .task {
            if harnessOnboarding.report == nil {
                await harnessOnboarding.refresh()
            }
        }
    }

    private func pluginCard(_ definition: HarnessDefinition, command: String) -> some View {
        StudioSectionCard(
            "\(definition.displayName) · 只读插件",
            subtitle: "在项目目录中运行下方命令，仅本次启动生效。批量接入不会修改此工具的配置。",
            icon: "puzzlepiece.extension",
            trailing: {
                Button("复制启动命令") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(command, forType: .string) {
                        navigation.showNotice("已复制 \(definition.id.shortLabel) 启动命令")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var t3HostIntegrationCard: some View {
        let detected = store.t3Availability
        let isAuto = (store.preferences.t3IntegrationEnabled == nil)

        return StudioSectionCard(
            "T3 集成",
            subtitle: "可在 T3 中打开会话、发送指令和新建会话。",
            icon: "macwindow.badge.plus",
            trailing: {
                HStack(spacing: 6) {
                    if !isAuto {
                        Button("恢复自动检测") {
                            if store.edit(.t3IntegrationEnabled(nil)) {
                                navigation.showNotice("已恢复自动检测 T3")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    Button("重新检测") {
                        store.refreshT3Availability()
                        navigation.showNotice(store.t3Availability.isAvailable ? "已检测到 T3" : "未检测到 T3")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 11) {
                StudioToggleRow(
                    title: "启用 T3 集成",
                    subtitle: isAuto
                        ? (detected.isAvailable ? "已检测到 T3，自动开启。" : "未检测到 T3，可手动开启。")
                        : (store.isT3Enabled ? "已手动开启。" : "已手动关闭，发送和新建会话的入口已隐藏。"),
                    isOn: Binding(
                        get: { store.isT3Enabled },
                        set: { value in
                            if store.edit(.t3IntegrationEnabled(value)) {
                                navigation.showNotice(value ? "已开启 T3 集成" : "已关闭 T3 集成")
                            }
                        }
                    )
                )

                StudioDivider()

                HStack(spacing: 12) {
                    QuietStatusLabel(
                        title: detected.hasCLI ? "命令行可用" : "未找到命令行工具",
                        dotColor: detected.hasCLI ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasAppBundle ? "应用已安装" : "未找到应用",
                        dotColor: detected.hasAppBundle ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasUserdata ? "会话数据可用" : "未找到会话数据",
                        dotColor: detected.hasUserdata ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    Spacer()
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(highlightGlow(["t3-host-integration"]), lineWidth: 2)
        )
    }

    private func harnessStatusColor(_ status: HarnessHealthStatus) -> Color {
        switch status {
        case .installed: DeckPalette.signalGreen
        case .notInstalled: DeckPalette.textTertiary
        case .outdated, .partial: DeckPalette.signalAmber
        case .conflict, .invalidConfig: DeckPalette.signalRed
        }
    }

    private func harnessStatusRow(_ item: HarnessInspection, runtime: String) -> some View {
        let color = harnessStatusColor(item.status)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(item.harness.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        QuietStatusLabel(
                            title: item.status.title,
                            dotColor: color,
                            textColor: item.status == .notInstalled ? DeckPalette.textSecondary : color
                        )
                    }
                    if item.usesCLI != false && item.executablePath == nil {
                        Text("未找到命令行工具，可先配置接入。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button("预览") {
                        Task { await harnessOnboarding.previewSetup(for: [item.harness]) }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(harnessOnboarding.isBusy)

                    if item.status != .installed {
                        Button(item.status == .outdated ? "更新" : "接入") {
                            Task {
                                await harnessOnboarding.applySetup(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已更新 \(item.harness.displayName) 接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy || item.status == .invalidConfig
                                  || (item.status == .conflict && item.files.allSatisfy { $0.status == .conflict }))
                    }

                    if item.hasManagedConfig {
                        Button("移除接入") {
                            Task {
                                await harnessOnboarding.applyUninstall(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已移除 \(item.harness.displayName) 的接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                        .disabled(harnessOnboarding.isBusy)
                    }
                }
            }

            if let hint = item.harness.definition?.setupHint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(item.files, id: \.path) { file in
                if let reason = file.reason {
                    Text("\(URL(fileURLWithPath: file.path).lastPathComponent) · \(reason)")
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.signalRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if item.executablePath != nil || !item.files.isEmpty {
                DisclosureGroup("配置详情") {
                    VStack(alignment: .leading, spacing: 4) {
                        if let path = item.executablePath {
                            Text("命令行工具  \(path)")
                        }
                        ForEach(item.files, id: \.path) { file in
                            Text("\(file.role)  \(file.path)")
                        }
                        if item.status == .notInstalled,
                           let command = item.harness.definition?.launchCommand(runtime: runtime) {
                            Button("复制仅本次生效的启动命令") {
                                NSPasteboard.general.clearContents()
                                if NSPasteboard.general.setString(command, forType: .string) {
                                    navigation.showNotice("已复制 \(item.harness.shortLabel) 临时启动命令")
                                }
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 11))
            }

            ForEach(item.manualGuidance, id: \.self) { guidance in
                Text(guidance)
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.signalAmber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))
    }

    private func harnessPlanPreviewCard(_ plan: HarnessOperationPlan) -> some View {
        let isUninstall = (plan.operation == "uninstall")
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.accent)
                Text(isUninstall ? "预览移除内容" : "预览接入改动")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Spacer()
                Button("取消") { harnessOnboarding.dismissPreview() }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button(isUninstall ? "确认移除" : "确认写入") {
                    Task {
                        await harnessOnboarding.confirmActivePreview()
                        if harnessOnboarding.errorMessage == nil {
                            navigation.showNotice(isUninstall ? "已移除接入配置" : "已写入接入配置")
                        }
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(compact: true))
                .disabled(!plan.hasChanges || harnessOnboarding.isBusy)
            }

            if plan.needsBackup {
                Text("备份位置  \(plan.backupDir)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .textSelection(.enabled)
            }

            ForEach(plan.files) { file in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(file.action.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(file.action == .noop ? DeckPalette.textTertiary : DeckPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DeckPalette.surface, in: Capsule())
                        Text(file.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if let summary = file.summary ?? file.reason {
                            Text(summary)
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        if file.content != nil {
                            Button(expandedPreviewPaths.contains(file.id) ? "收起内容" : "查看内容") {
                                if expandedPreviewPaths.contains(file.id) {
                                    expandedPreviewPaths.remove(file.id)
                                } else {
                                    expandedPreviewPaths.insert(file.id)
                                }
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DeckPalette.accent)
                            .buttonStyle(.plain)
                        }
                    }
                    if let content = file.content, expandedPreviewPaths.contains(file.id) {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(content)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxHeight: 160)
                        .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(DeckPalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(DeckPalette.accent.opacity(0.45), lineWidth: 1))
    }

    // MARK: - Pane 3: Workspaces & Anchors

    private var workspacesPane: some View {
        let shouldShowManualEntry = !store.isT3Enabled
            || !store.preferences.watchAllT3Projects
            || !store.preferences.projects.isEmpty
            || showManualProjectInput
            || navigation.highlightedEntryID == "manual-projects"

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "工作区",
                icon: "folder.badge.gearshape"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    if store.isT3Enabled {
                        StudioToggleRow(
                            title: "自动发现 T3 工作区",
                            subtitle: "开启后，新建的 T3 工作区也会出现在列表中。",
                            isOn: Binding(
                                get: { store.preferences.watchAllT3Projects },
                                set: { value in store.edit(.watchAllT3Projects(value)) }
                            )
                        )

                        if store.preferences.watchAllT3Projects && !store.discoveredProjects.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.discoveredProjects) { project in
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

                    if !store.preferences.projects.isEmpty {
                        StudioDivider()
                        VStack(spacing: 6) {
                            ForEach(store.preferences.projects) { project in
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
                                TextField("工作区路径", text: $ui.projectPath)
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
                            .disabled(projectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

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
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["watch-all-t3", "manual-projects"]), lineWidth: 2)
            )

            anchorStudioSection
        }
    }

    private var emptyWorkspaceHostChoices: [DeckHostKind] {
        var list: [DeckHostKind] = []
        if store.isT3Enabled { list.append(.t3) }
        list.append(contentsOf: [.codexDesktop, .vscode, .cursor, .zed])
        return list
    }

    private var anchorStudioSection: some View {
        StudioSectionCard(
            "快捷入口",
            subtitle: "优先打开待处理会话。没有活跃会话时，打开新建会话界面。",
            icon: "pin.square.fill",
            trailing: {
                HStack(spacing: 6) {
                    if !store.sessions.isEmpty {
                        Menu {
                            ForEach(store.sessions) { session in
                                Button {
                                    let anchor = DeckAnchor(
                                        label: session.title,
                                        target: .session(sessionId: session.id, titleHint: session.title)
                                    )
                                    if store.edit(.upsertAnchor(anchor)) {
                                        navigation.showNotice("已添加快捷入口「\(session.title)」")
                                    }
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

                    if !store.preferences.anchors.isEmpty {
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
                        TextField("入口名称（选填）", text: $newAnchorLabel)
                            .help("留空时使用文件夹名")
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 150)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))

                        TextField("工作区路径", text: $newAnchorPath)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))

                        if !store.allProjects.isEmpty {
                            Menu {
                                ForEach(store.allProjects) { proj in
                                    Button("\(proj.name) (\(proj.path))") {
                                        newAnchorPath = proj.path
                                        if newAnchorLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            newAnchorLabel = proj.name
                                        }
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

                        Button("浏览…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                newAnchorPath = url.path
                                if newAnchorLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    newAnchorLabel = url.lastPathComponent
                                }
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
                                    newAnchorHost = hostKind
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
                            let trimmedPath = newAnchorPath.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmedPath.isEmpty else { return }
                            let anchor = DeckAnchor(
                                label: newAnchorLabel,
                                target: .workspace(path: trimmedPath, preferredHost: effectiveNewAnchorHost)
                            )
                            if store.edit(.upsertAnchor(anchor)) {
                                newAnchorLabel = ""
                                newAnchorPath = ""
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
                        .disabled(newAnchorPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(11)
                .background(DeckPalette.surfaceRecessed.opacity(0.55), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))

                if store.preferences.anchors.isEmpty {
                    Text("添加入口后，可以为它绑定快捷键和键盘指示灯。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 9) {
                        ForEach(store.preferences.anchors) { anchor in
                            anchorEditorRow(anchor)
                        }
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(highlightGlow(["anchors"]), lineWidth: 2)
        )
    }

    private var effectiveNewAnchorHost: DeckHostKind {
        if !store.isT3Enabled && newAnchorHost == .t3 {
            return .codexDesktop
        }
        return newAnchorHost
    }

    private func anchorEditorRow(_ anchor: DeckAnchor) -> some View {
        let primary = store.primarySession(for: anchor)
        let dotHex = primary.map { store.surfaceSnapshot.colorHex(for: $0.state) } ?? DeckColorHex.emptyStateColor
        let issue = hotkeyCenter.issuesByTarget[.anchor(anchor.id)]

        return VStack(alignment: .leading, spacing: 8) {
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

                Spacer(minLength: 8)

                if case .workspace(let path, let currentHost) = anchor.target {
                    Menu {
                        ForEach(emptyWorkspaceHostChoices) { hostKind in
                            Button {
                                var updated = anchor
                                updated.target = .workspace(path: path, preferredHost: hostKind)
                                _ = store.edit(.upsertAnchor(updated))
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
                    inferredKey: anchor.shortcut?.inferredMade90Key,
                    onSelectMode: { selectedMode in
                        var updated = anchor
                        updated.indicatorKeyMode = selectedMode
                        _ = store.edit(.upsertAnchor(updated))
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
                        hotkeyCenter.sync()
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

    // MARK: - Pane 4: MADE90 Hardware

    private var hardwarePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "MADE90 顶部灯带",
                subtitle: store.surfaceSnapshot.keyboardLightStatus == .waiting ? store.ambientMessage : nil,
                icon: "sparkles"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "同步会话灯效",
                        subtitle: store.preferences.lighting.lightBarSyncHint,
                        isOn: Binding(
                            get: { store.preferences.nativeAmbient },
                            set: { value in store.edit(.nativeAmbient(value)) }
                        )
                    )

                    if store.preferences.nativeAmbient {
                        AmbientLightBarView(
                            live: store.ambientLive,
                            snapshot: store.surfaceSnapshot,
                            height: 14,
                            showBezel: true
                        )
                    }

                    StudioDivider()

                    HStack(spacing: 8) {
                        Text("调整颜色、优先级和过渡效果")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer(minLength: 6)
                        Button {
                            openLighting()
                        } label: {
                            HStack(spacing: 4) {
                                Text("打开灯光页")
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["made90-ambient"]), lineWidth: 2)
            )

            Made90KeyMatrixSectionCard(
                isEnabled: Binding(
                    get: { store.preferences.lighting.keyMatrixEnabled },
                    set: { value in store.edit(.keyMatrixEnabled(value)) }
                ),
                backgroundColorHex: store.preferences.lighting.keyMatrixBackgroundColor,
                boundKeyCount: store.surfaceSnapshot.keyColors.count,
                onSelectPresetHex: { hex in
                    _ = store.edit(.keyMatrixBackgroundColor(hex))
                },
                onPickCustomHex: { hex in
                    _ = store.edit(.keyMatrixBackgroundColor(hex))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["made90-key-matrix"]), lineWidth: 2)
            )
        }
    }

    private func hardwareBadge(_ label: String, enabled: Bool, active: Bool, help: String) -> some View {
        let dotColor: Color = active ? DeckPalette.signalGreen : (enabled ? DeckPalette.signalAmber : DeckPalette.textTertiary.opacity(0.45))
        return HStack(spacing: 4.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(enabled ? DeckPalette.textPrimary : DeckPalette.textTertiary)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(DeckPalette.surfaceRecessed, in: Capsule())
        .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
        .help(help)
    }

    // MARK: - Pane 5: Automation (Sync, Hotkeys & Notifications)

    private var automationPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "全局快捷键",
                subtitle: "支持组合键、功能键和数字小键盘。MADE90 改键建议使用 F13–F20。",
                icon: "command.square.fill",
                trailing: {
                    if !hotkeyCenter.allConfiguredBindings(includingDisabledT3: true).isEmpty {
                        Button("解除全部") {
                            confirmClearHotkeys = true
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启用全局快捷键",
                        subtitle: store.hotkeyMessage ?? "关闭后保留已录制的快捷键。",
                        isOn: Binding(
                            get: { store.preferences.globalHotkeys },
                            set: { value in
                                if store.edit(.hotkeys(value)) {
                                    hotkeyCenter.sync()
                                }
                            }
                        )
                    )

                    StudioDivider()

                    hotkeyBindingRow(
                        title: "下一条待处理",
                        subtitle: "按优先级打开会话，重复按下可依次切换。",
                        target: .attentionQueue,
                        extraControl: {
                            Made90PhysicalKeyPicker(
                                mode: store.preferences.hotkeyBindings.attentionQueueIndicatorMode,
                                inferredKey: store.preferences.hotkeyBindings.attentionQueue?.inferredMade90Key,
                                onSelectMode: { mode in
                                    _ = store.edit(.setAttentionIndicatorMode(mode))
                                }
                            )
                        }
                    )

                    hotkeyBindingRow(
                        title: "搜索会话",
                        subtitle: "输入关键词，按回车打开会话。",
                        target: .quickSwitcher,
                        extraControl: {
                            Button("试用") {
                                openQuickSwitcher()
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    )

                    hotkeyBindingRow(
                        title: "显示或隐藏控制台",
                        target: .toggleDashboard
                    )

                    HStack(spacing: 8) {
                        Image(systemName: "pin.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.accent)
                        Text(store.preferences.anchors.isEmpty ? "工作区和会话快捷入口" : "快捷入口 · \(store.preferences.anchors.count) 个")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("管理入口…") {
                            navigation.navigate(to: .workspaces, highlight: "anchors")
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    .padding(10)
                    .background(DeckPalette.surfaceRecessed.opacity(0.55), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["global-hotkeys", "quick-switcher"]), lineWidth: 2)
            )

            if store.isT3Enabled {
                t3HotkeysSection
            } else {
                StudioSectionCard(
                    "T3 快捷键",
                    icon: "macwindow"
                ) {
                    HStack {
                        Text("开启 T3 集成后，可为侧边栏会话和命令绑定快捷键。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("设置 T3…") {
                            navigation.navigate(to: .harnesses, highlight: "t3-host-integration")
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            }

            StudioSectionCard(
                "系统通知",
                icon: "bell.badge.fill",
                trailing: {
                    if store.preferences.notifications && permissions.snapshot.notifications.isGranted {
                        Button("测试通知") {
                            permissions.sendTestNotification { feedback in
                                navigation.showNotice(feedback)
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioToggleRow(
                        title: "接收会话通知",
                        subtitle: "在需要回复、完成或失败时提醒。通知不含会话标题。",
                        isOn: Binding(
                            get: { store.preferences.notifications },
                            set: { value in store.edit(.notifications(value)) }
                        )
                    )

                    if store.preferences.notifications && !permissions.snapshot.notifications.isGranted {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.signalAmber)
                            Text("请允许 AgentDeck 发送通知。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                            Spacer()
                            Button("前往授权") {
                                navigation.navigate(to: .permissions, highlight: "perm-notifications")
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                        .padding(10)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["notifications"]), lineWidth: 2)
            )
        }
    }

    private var t3HotkeysSection: some View {
        StudioSectionCard(
            "T3 快捷键",
            subtitle: "按侧边栏位置切换会话，或为命令绑定快捷键。",
            icon: "macwindow.badge.plus"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if store.preferences.hotkeyBindings.hasAnyT3SidebarShortcut && !permissions.snapshot.accessibility.isGranted {
                    HStack(spacing: 8) {
                        Image(systemName: "accessibility")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DeckPalette.signalAmber)
                        Text("切换 T3 侧边栏会话需要「辅助功能」权限。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Spacer()
                        Button("立即授权") {
                            navigation.navigate(to: .permissions, highlight: "perm-accessibility")
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                    }
                    .padding(10)
                    .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                Text("侧边栏会话（⌘1–9）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(1...9, id: \.self) { digit in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("⌘\(digit)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Spacer()
                            }
                            ShortcutRecorderButton(
                                target: .t3Sidebar(digit: digit),
                                hotkeyCenter: hotkeyCenter,
                                compact: true,
                                onNotice: { navigation.showNotice($0) }
                            )
                            if let issue = hotkeyCenter.issuesByTarget[.t3Sidebar(digit: digit)] {
                                Text(issue.message)
                                    .font(.system(size: 10))
                                    .foregroundStyle(DeckPalette.signalRed)
                                    .lineLimit(2)
                            }
                        }
                        .padding(9)
                        .background(DeckPalette.surfaceRecessed.opacity(0.6), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                    }
                }

                StudioDivider()

                Text("快捷命令（确认后发送）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                VStack(spacing: 7) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, cmd in
                        hotkeyBindingRow(
                            title: "C\(index + 1) · \(cmd.title)",
                            target: .t3HostCommand(cmd.id)
                        )
                        .help(cmd.prompt)
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(highlightGlow(["t3-sidebar-hotkeys"]), lineWidth: 2)
        )
    }

    private func hotkeyBindingRow<Extra: View>(
        title: String,
        subtitle: String? = nil,
        target: DeckHotkeyTarget,
        @ViewBuilder extraControl: () -> Extra = { EmptyView() }
    ) -> some View {
        let issue = hotkeyCenter.issuesByTarget[target]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                extraControl()
                ShortcutRecorderButton(
                    target: target,
                    hotkeyCenter: hotkeyCenter,
                    onNotice: { navigation.showNotice($0) }
                )
            }
            if let issue {
                Text(issue.message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DeckPalette.signalRed)
            }
        }
        .padding(10)
        .background(DeckPalette.surfaceRecessed.opacity(0.58), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(issue != nil ? DeckPalette.signalRed.opacity(0.65) : DeckPalette.border, lineWidth: issue != nil ? 1.1 : 0.75)
        )
    }

    // MARK: - Pane 6: Profiles

    private var profilesPane: some View {
        StudioSectionCard(
            "保存当前设置",
            subtitle: "方案包含命令、配色和灯效，可从菜单栏切换。",
            icon: "tray.full.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                        TextField("方案名称", text: $ui.profileName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
                    .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))

                    Button("保存") {
                        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if store.edit(.saveProfile(name)) {
                            profileName = ""
                            navigation.showNotice("已保存配置方案「\(name)」")
                        }
                    }
                    .buttonStyle(DeckProminentButtonStyle(compact: true))
                    .disabled(profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if store.preferences.profiles.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray")
                            .font(.system(size: 18))
                            .foregroundStyle(DeckPalette.textTertiary)
                        Text("暂无已保存的方案")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .background(DeckPalette.surfaceRecessed.opacity(0.45), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    VStack(spacing: 7) {
                        ForEach(store.preferences.profiles) { profile in
                            let cfg = profile.lighting ?? .standard
                            let isCurrentMatch = profile.matches(store.preferences)
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    ForEach([AmbientStateKey.error, .waitingInput, .working, .finished, .idle], id: \.self) { k in
                                        StatusLEDOrb(hex: cfg.rule(for: k).color, size: 6.5, active: true, pulse: false)
                                            .frame(width: 9, height: 9)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.name)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(DeckPalette.textPrimary)
                                        if isCurrentMatch {
                                            QuietStatusLabel(title: "使用中", dotColor: DeckPalette.accent, textColor: DeckPalette.textSecondary)
                                        }
                                    }
                                    Text("\(profile.commands.count) 个命令 · 亮度 \(Int((cfg.brightness * 100).rounded()))%")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                                Spacer()
                                Button("更新") {
                                    if store.edit(.updateProfile(profile.id)) {
                                        navigation.showNotice("已更新「\(profile.name)」")
                                    }
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                                .help("用当前设置覆盖这个方案")

                                Button("应用") {
                                    if store.edit(.applyProfile(profile.id)) {
                                        navigation.showNotice("已切换至「\(profile.name)」")
                                    }
                                }
                                .buttonStyle(DeckProminentButtonStyle(compact: true))
                                .disabled(isCurrentMatch)

                                Button {
                                    pendingDeleteProfile = profile
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                                .help("删除「\(profile.name)」")
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(
                                DeckPalette.surfaceRecessed.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isCurrentMatch ? DeckPalette.borderStrong : DeckPalette.border, lineWidth: 0.85)
                            )
                        }
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(highlightGlow(["profiles-save"]), lineWidth: 2)
        )
    }

    // MARK: - Pane 7: Permissions & Security

    private var isTroubleshootingExpanded: Bool {
        troubleshootingExpandedOverride
            ?? (missingPermissionCount > 0 || !permissions.signingStatus.isStable || navigation.highlightedEntryID == "perm-tcc-reset")
    }

    private var permissionsPane: some View {
        // Critical-first ordering: permissions needing attention surface right at the top
        let sortedRequirements = permissionRequirements.sorted { lhs, rhs in
            if lhs.needsAttention != rhs.needsAttention {
                return lhs.needsAttention && !rhs.needsAttention
            }
            return false
        }

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "应用权限",
                subtitle: "查看会话状态和录制快捷键无需额外授权。",
                icon: "checkmark.shield.fill"
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sortedRequirements, id: \.kind) { req in
                        permissionRow(req)
                    }

                    if let note = permissions.statusNote {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.accent)
                                .padding(.top, 1)
                            Text(note)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8.5)
                        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .strokeBorder(DeckPalette.borderStrong, lineWidth: 0.85)
                        )
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["perm-accessibility", "perm-notifications"]), lineWidth: 2)
            )

            // Smart Progressive Troubleshooting Card: auto-expands when issues exist, collapses cleanly when healthy
            VStack(alignment: .leading, spacing: isTroubleshootingExpanded ? 12 : 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        troubleshootingExpandedOverride = !isTroubleshootingExpanded
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: permissions.signingStatus.isStable ? "checkmark.seal" : "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(permissions.signingStatus.isStable ? DeckPalette.textSecondary : DeckPalette.signalAmber)
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("授权问题排查")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DeckPalette.textPrimary)
                            Text(permissions.signingStatus.isStable ? "应用已签名" : "临时签名，重新构建后可能需要再次授权")
                                .font(.system(size: 11))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                        Spacer()
                        Image(systemName: isTroubleshootingExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isTroubleshootingExpanded {
                    StudioDivider()
                    HStack(spacing: 8) {
                        Button {
                            confirmResetTCC = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "eraser")
                                    .font(.system(size: 11, weight: .medium))
                                Text("重置辅助功能授权")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("重置后需重新授权")

                        Button {
                            permissions.revealAppInFinder()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                    .font(.system(size: 11, weight: .medium))
                                Text("在访达中显示")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("在访达中显示 AgentDeck.app")

                        Spacer()

                        Button {
                            permissions.relaunchApp()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("重启应用")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("断开 MADE90 后重启 AgentDeck")
                    }
                }
            }
            .padding(16)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DeckPalette.surface)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme))
                }
            )
            .overlay(
                Group {
                    if highlightGlow(["perm-tcc-reset"]) != .clear {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(highlightGlow(["perm-tcc-reset"]), lineWidth: 2)
                    } else {
                        SpecularRimBorder(cornerRadius: 14, lineWidth: 0.9, emphasis: 1.0)
                    }
                }
            )
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1, x: 0, y: 0.5)
            .shadow(color: DeckPalette.cardShadow(for: scheme), radius: scheme == .dark ? 8 : 5, x: 0, y: 2)
        }
    }

    private func permissionRow(_ req: DeckPermissionRequirement) -> some View {
        let dotColor: Color = req.status.isGranted
            ? DeckPalette.signalGreen
            : (req.needsAttention ? DeckPalette.signalAmber : DeckPalette.textTertiary.opacity(0.5))
        let statusColor: Color = req.needsAttention ? DeckPalette.signalAmber : DeckPalette.textSecondary

        return HStack(spacing: 0) {
            if req.needsAttention {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(DeckPalette.signalAmber)
                    .frame(width: 2.5)
                    .padding(.vertical, 10)
                    .padding(.leading, 9)
            }

            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(DeckPalette.surface)
                    Image(systemName: req.kind.icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(req.needsAttention ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                }
                .frame(width: 30, height: 30)
                .overlay(SpecularRimBorder(cornerRadius: 7.5, lineWidth: 0.75, emphasis: 0.9))

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 8) {
                        Text(req.kind.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)

                        QuietStatusLabel(title: req.status.badgeTitle, dotColor: dotColor, textColor: statusColor)

                        if req.needsAttention {
                            Text("· \(req.reasonBadge)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    if req.needsAttention {
                        Text(req.kind.scopeSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                if req.needsAttention {
                    Button {
                        permissions.requestOrOpen(req.kind)
                    } label: {
                        Text(req.primaryActionTitle)
                    }
                    .buttonStyle(DeckProminentButtonStyle(tint: DeckPalette.accent, compact: true))
                    .help(req.kind.settingsPathHint)
                } else {
                    Button {
                        permissions.requestOrOpen(req.kind)
                    } label: {
                        Text(req.status.isGranted ? "管理" : "前往设置")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .help("\(req.kind.scopeSummary)（\(req.kind.settingsPathHint)）")
                }
            }
            .padding(.leading, req.needsAttention ? 9 : 12)
            .padding(.trailing, 12)
            .padding(.vertical, req.needsAttention ? 10.5 : 8.5)
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(req.needsAttention ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.55))
                if req.needsAttention {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                }
            }
        )
        .overlay(
            Group {
                if req.needsAttention {
                    SpecularRimBorder(cornerRadius: 10.5, lineWidth: 0.9, emphasis: 1.1)
                } else {
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .strokeBorder(DeckPalette.border, lineWidth: 0.75)
                }
            }
        )
        .shadow(color: req.needsAttention ? DeckPalette.contactShadow(for: scheme).opacity(0.45) : .clear, radius: 1.5, x: 0, y: 1)
        .help(req.needsAttention ? "" : req.kind.scopeSummary)
    }
}

// MARK: - Native Global Shortcut Recorder & MADE90 97-Key Physical Indicator Picker

struct ShortcutRecorderButton: View {
    let target: DeckHotkeyTarget
    @ObservedObject var hotkeyCenter: HotkeyCenter
    var compact: Bool = false
    var onNotice: (String) -> Void = { _ in }

    @State private var transientRejection: String?
    @State private var localMonitorCleanup: (() -> Void)?

    private var isRecording: Bool {
        hotkeyCenter.activeRecordingTarget == target
    }

    private var currentShortcut: HotkeyShortcut? {
        hotkeyCenter.currentShortcut(for: target)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    if isRecording {
                        stopRecording(notifyCenter: true)
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRecording {
                            Circle()
                                .fill(DeckPalette.signalRed)
                                .frame(width: 6, height: 6)
                            Text("按键录制中…")
                                .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                                .foregroundStyle(DeckPalette.accent)
                        } else if let shortcut = currentShortcut {
                            Text(shortcut.displayString)
                                .font(.system(size: compact ? 11 : 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                        } else {
                            Image(systemName: "record.circle")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                            Text("录制")
                                .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                                .foregroundStyle(DeckPalette.textSecondary)
                        }
                    }
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 5 : 6)
                    .background(
                        isRecording ? DeckPalette.accentSoft : DeckPalette.surface,
                        in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(
                                isRecording ? DeckPalette.accent : DeckPalette.borderStrong,
                                lineWidth: isRecording ? 1.35 : 0.85
                            )
                    )
                }
                .buttonStyle(.plain)
                .help("按下快捷键进行录制，Delete 清除，Esc 取消。")
                .accessibilityLabel("录制「\(hotkeyCenter.title(for: target))」快捷键")
                .accessibilityValue(currentShortcut?.displayString ?? "未绑定")

                if currentShortcut != nil && !isRecording {
                    Button {
                        transientRejection = nil
                        _ = hotkeyCenter.bind(nil, to: target)
                        onNotice("已解除「\(hotkeyCenter.title(for: target))」快捷键")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("解除快捷键绑定")
                }
            }

            if let transientRejection {
                Text(transientRejection)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DeckPalette.signalAmber)
                    .lineLimit(2)
            }
        }
        .onChange(of: hotkeyCenter.activeRecordingTarget) { _, nextActive in
            if nextActive != target {
                stopRecording(notifyCenter: false)
            }
        }
        .onDisappear {
            stopRecording(notifyCenter: true)
        }
    }

    private func startRecording() {
        stopRecording(notifyCenter: false)
        transientRejection = nil
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard hotkeyCenter.activeRecordingTarget == target else { return event }
            switch HotkeyShortcut.evaluateRecording(event: event) {
            case .ignoreModifierOnly:
                return nil
            case .cancelRecording:
                stopRecording(notifyCenter: true)
                return nil
            case .clearBinding:
                stopRecording(notifyCenter: true)
                _ = hotkeyCenter.bind(nil, to: target)
                onNotice("已解除「\(hotkeyCenter.title(for: target))」快捷键")
                return nil
            case .rejected(let reason):
                transientRejection = reason
                return nil
            case .accepted(let shortcut):
                stopRecording(notifyCenter: true)
                let outcome = hotkeyCenter.bind(shortcut, to: target)
                switch outcome {
                case .bound(let bound):
                    transientRejection = nil
                    onNotice("已绑定 \(bound.displayString) → \(hotkeyCenter.title(for: target))")
                case .unbound:
                    transientRejection = nil
                case .rejected(let conflict):
                    transientRejection = nil
                    onNotice(conflict.message)
                }
                return nil
            }
        }
        var removed = false
        let removeOnce: () -> Void = {
            guard !removed else { return }
            removed = true
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        localMonitorCleanup = removeOnce
        hotkeyCenter.beginRecording(for: target, onCleanup: removeOnce)
    }

    private func stopRecording(notifyCenter: Bool) {
        localMonitorCleanup?()
        localMonitorCleanup = nil
        if notifyCenter {
            hotkeyCenter.endRecording(for: target)
        }
    }
}

struct Made90PhysicalKeyPicker: View {
    let mode: Made90KeyIndicatorMode
    let inferredKey: Made90Key?
    let onSelectMode: (Made90KeyIndicatorMode) -> Void

    private var hasExplicitCustomization: Bool {
        mode != .automatic
    }

    private var labelText: String {
        switch mode {
        case .explicit(let key):
            return "指示键 \(key.legend)"
        case .disabled:
            return "不点亮"
        case .automatic:
            if let inferredKey {
                return "自动 \(inferredKey.legend)"
            }
            return "指示键"
        }
    }

    var body: some View {
        Menu {
            Button {
                onSelectMode(.automatic)
            } label: {
                HStack {
                    Text(inferredKey.map { "自动跟随单键（\($0.legend)）" } ?? "自动（无对应按键时不点亮）")
                    if mode == .automatic { Image(systemName: "checkmark") }
                }
            }

            Button {
                onSelectMode(.disabled)
            } label: {
                HStack {
                    Text("不点亮")
                    if mode == .disabled { Image(systemName: "checkmark") }
                }
            }

            Divider()

            Menu("数字小键盘") {
                ForEach(Made90Key.numpadDigits + Made90Key.numpadOperators, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("功能键（F1–F12）") {
                ForEach(Made90Key.functionRowKeys, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("数字键（1–0）") {
                ForEach(Made90Key.numberRowDigits, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("导航键和方向键") {
                ForEach(Made90Key.navigationColumn + Made90Key.arrowCluster, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("全部按键") {
                ForEach(Array(Made90Key.allCases), id: \.self) { key in
                    keyMenuItem(key)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode == .disabled ? "lightbulb.slash" : "lightbulb.led")
                    .font(.system(size: 9.5))
                Text(labelText)
                    .font(.system(size: 10.5, weight: hasExplicitCustomization ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(mode.explicitKey != nil ? DeckPalette.accent : DeckPalette.textSecondary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                mode.explicitKey != nil ? DeckPalette.accentSoft : DeckPalette.surface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(mode.explicitKey != nil ? DeckPalette.accent.opacity(0.45) : DeckPalette.border, lineWidth: 0.8)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择 MADE90 上显示状态的按键。组合键和 F13–F20 需手动指定。")
    }

    private func keyMenuItem(_ key: Made90Key) -> some View {
        Button {
            onSelectMode(.explicit(key))
        } label: {
            HStack {
                Text("\(key.legend)  (LED #\(key.ledIndex))")
                if mode == .explicit(key) { Image(systemName: "checkmark") }
            }
        }
    }
}
