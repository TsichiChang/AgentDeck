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
                        Text("快捷命令键")
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("配置 7 个高频 Prompt 宏键（C1–C7），触发后先确认草稿再发送。")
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
                        CommandEditorCard(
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
                Text("触发方式")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 8) {
                guideBullet(icon: "hand.tap", text: "控制台底部宏键区与菜单栏指令抽屉")
                guideBullet(icon: "command", text: "可在「设置 → 快捷键与通知」按需录制自定义全局快捷键")
                guideBullet(icon: "checkmark.shield", text: "所有方式均只准备草稿，需确认后发送")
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

/// Debounced editor card for a single command macro so typing stays silky-smooth
/// instead of performing synchronous atomic `preferences.json` writes on every character.
private struct CommandEditorCard: View {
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
                        Text("测试草稿")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!canDraft)
                .help(canDraft ? "使用当前选中的会话生成确认草稿" : "请先在控制台选择一个有效会话")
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

            HStack {
                Spacer()
                Text("\(draftPrompt.count) 字")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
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
    @State private var confirmResetBindings = false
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
        SettingsSearchIndex.search(navigation.searchQuery)
    }

    private let slotGridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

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
        .alert("删除配置档", isPresented: Binding(
            get: { pendingDeleteProfile != nil },
            set: { if !$0 { pendingDeleteProfile = nil } }
        ), presenting: pendingDeleteProfile) { profile in
            Button("取消", role: .cancel) { pendingDeleteProfile = nil }
            Button("删除", role: .destructive) {
                if store.edit(.removeProfile(profile.id)) {
                    navigation.showNotice("已删除配置档「\(profile.name)」")
                }
                pendingDeleteProfile = nil
            }
        } message: { profile in
            Text("确定要删除配置档「\(profile.name)」吗？此操作无法撤销。")
        }
        .alert("清空全部空间锚点", isPresented: $confirmResetBindings) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) {
                if store.edit(.clearAnchors) {
                    hotkeyCenter.sync()
                    navigation.showNotice("已清空全部空间锚点（Anchor）")
                }
            }
        } message: {
            Text("将移除所有已配置的工作区与钉住会话空间锚点（Anchor）。")
        }
        .alert("解除全部全局快捷键", isPresented: $confirmClearHotkeys) {
            Button("取消", role: .cancel) {}
            Button("全部解除", role: .destructive) {
                if store.edit(.clearAllHotkeys) {
                    hotkeyCenter.sync()
                    navigation.showNotice("已解除全部全局快捷键绑定")
                }
            }
        } message: {
            Text("所有已录制的 Attention Queue、速切浮窗、空间锚点与 T3 全局快捷键将被清除。")
        }
        .alert("清理旧版本授权缓存", isPresented: $confirmResetTCC) {
            Button("取消", role: .cancel) {}
            Button("清理缓存", role: .destructive) {
                permissions.resetStaleTCCEntries()
            }
        } message: {
            Text("将通过系统 tccutil 重置 AgentDeck 的辅助功能授权记录，随后需重新勾选授权一次。")
        }
    }

    // MARK: - Keyboard Shortcuts (⌘1–⌘6, ⌘F)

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
            sidebarGroup(title: "常规与工作区", panes: [.general, .harnesses, .workspaces, .hardware])
            sidebarGroup(title: "自动化与系统", panes: [.automation, .profiles, .permissions])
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
            if store.isAmbientHardwareActive {
                Circle()
                    .fill(DeckPalette.signalGreen)
                    .frame(width: 5.5, height: 5.5)
            } else if store.preferences.nativeAmbient {
                Circle()
                    .fill(DeckPalette.signalAmber)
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

            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Text(pane.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(1)
            }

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
                    title: store.isMonitorConnected ? "观测服务运行中" : "观测服务待就绪",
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
                        navigation.showNotice("已刷新四端 Harness 接入状态")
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

        case .workspaces:
            Text("\(store.allProjects.count) 个监控中")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(DeckPalette.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DeckPalette.surfaceRecessed, in: Capsule())
                .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))

        case .hardware:
            hardwareBadge(
                store.isAmbientHardwareActive ? "光幕已接管" : (store.preferences.nativeAmbient ? "光幕待连接" : "光幕未启用"),
                enabled: store.preferences.nativeAmbient,
                active: store.isAmbientHardwareActive,
                help: "MADE90 顶部 201 颗氛围光幕（0xFF60）"
            )

        case .permissions:
            HStack(spacing: 8) {
                QuietStatusLabel(
                    title: missingPermissionCount > 0 ? "待授权 \(missingPermissionCount) 项" : "已就绪 · \(permissions.snapshot.grantedCount)/\(permissions.snapshot.totalCount)",
                    dotColor: missingPermissionCount > 0 ? DeckPalette.signalAmber : DeckPalette.signalGreen,
                    textColor: missingPermissionCount > 0 ? DeckPalette.signalAmber : DeckPalette.textSecondary
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DeckPalette.surfaceRecessed, in: Capsule())
                .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))

                Button {
                    permissions.refresh()
                    navigation.showNotice("已重新检测系统权限状态")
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
                "外观主题",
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
                HStack(alignment: .top, spacing: 10) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        menuBarStyleCard(style)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(highlightGlow(["menubar-style"]), lineWidth: 2)
            )

            StudioSectionCard(
                "启动行为",
                icon: "power.circle.fill"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启动时打开主控制台",
                        subtitle: store.preferences.openWindowOnLaunch
                            ? "关闭窗口后继续驻留于顶部菜单栏"
                            : "仅静默驻留于顶部菜单栏，点击图标呼出浮窗",
                        isOn: Binding(
                            get: { store.preferences.openWindowOnLaunch },
                            set: { value in
                                if store.edit(.openWindowOnLaunch(value)) {
                                    navigation.showNotice(value ? "已设为启动时打开主控制台" : "已设为静默驻留菜单栏")
                                }
                            }
                        )
                    )

                    StudioDivider()

                    StudioToggleRow(
                        title: "登录时自动启动",
                        subtitle: loginManager.requiresApproval
                            ? "请在「系统设置 → 通用 → 登录项」中允许 AgentDeck"
                            : "开机登录后自动在后台启动 AgentDeck",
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

    private func menuBarStyleCard(_ style: MenuBarDisplayStyle) -> some View {
        let selected = store.preferences.menuBarStyle == style
        let previewCount = store.errorCount > 0 ? store.errorCount : (store.pendingCount > 0 ? store.pendingCount : max(1, store.runningCount))
        let previewDotHex = store.errorCount > 0 ? "FF3B30" : (store.pendingCount > 0 ? "FF9F0A" : "0A84FF")

        return Button {
            _ = store.edit(.menuBarStyle(style))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                // Realistic mini macOS Menu Bar slice preview
                HStack(spacing: 6) {
                    Spacer(minLength: 2)
                    HStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: style == .iconOnly ? "command.square" : "command.square.fill")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textPrimary)
                            if style != .iconOnly {
                                Circle()
                                    .fill(Color(deckHex: previewDotHex))
                                    .frame(width: 4.8, height: 4.8)
                                    .offset(x: 2, y: -1.5)
                            }
                        }
                        if style == .smartCount {
                            Text("\(previewCount)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                        }
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(DeckPalette.surface)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.7))

                    Image(systemName: "wifi")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(DeckPalette.textTertiary.opacity(0.75))
                    Text("19:42")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary.opacity(0.75))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(scheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.055))
                )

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
    }

    // MARK: - Pane 2: 4-Harness Health Check & One-Click Onboarding

    private var harnessesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "四端 Harness 一体化观测接入",
                subtitle: "内置 agent-monitor 统一采集 Claude Code、Codex、Antigravity (AGY) 与 Pi 规范六态；写入前支持预览变更并自动备份原文件。",
                icon: "point.3.connected.trianglepath.dotted",
                trailing: {
                    HStack(spacing: 6) {
                        Button("预览全部接入") {
                            Task { await harnessOnboarding.previewSetup() }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy)

                        Button("一键接入四端") {
                            Task {
                                await harnessOnboarding.applySetup()
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已完成四端 Harness 接入配置")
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
                                Text("已自动创建配置备份（\(harnessOnboarding.lastBackups.count) 个文件）")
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
                                harnessStatusRow(item)
                            }
                        }

                        if report.harnesses.contains(where: \.hasManagedConfig) {
                            HStack {
                                Text("如需移除 AgentDeck 受管 Hook / 扩展并保留个人自定义项：")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DeckPalette.textTertiary)
                                Spacer()
                                Button("预览全部卸载") {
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
                            Text("正在检测本机 Claude / Codex / AGY / Pi 接入健康度…")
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

            t3HostIntegrationCard
        }
        .task {
            if harnessOnboarding.report == nil {
                await harnessOnboarding.refresh()
            }
        }
    }

    private var t3HostIntegrationCard: some View {
        let detected = store.t3Availability
        let isAuto = (store.preferences.t3IntegrationEnabled == nil)

        return StudioSectionCard(
            "T3 Code 宿主集成",
            subtitle: "只读匹配 T3 本地映射表以启用 t3code:// 线程深链跳转与可选 Host Action；绝不用 T3 状态覆盖 agent-monitor 规范六态。",
            icon: "macwindow.badge.plus",
            trailing: {
                HStack(spacing: 6) {
                    if !isAuto {
                        Button("恢复自动探测") {
                            if store.edit(.t3IntegrationEnabled(nil)) {
                                navigation.showNotice("已恢复 T3 自动探测模式")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    Button("重新探测") {
                        store.refreshT3Availability()
                        navigation.showNotice(store.t3Availability.isAvailable ? "已探测到本机 T3 Code" : "未探测到本机 T3 Code")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 11) {
                StudioToggleRow(
                    title: "启用 T3 Code 宿主集成",
                    subtitle: isAuto
                        ? (detected.isAvailable ? "自动探测已启用：非 T3 原生会话与 T3 会话同屏展示" : "本机未检测到 T3，已自动停用写入口（可手动开启）")
                        : (store.isT3Enabled ? "已手动开启 T3 宿主跳转与 Host Action" : "已手动关闭 T3 集成，所有写入口自动隐藏"),
                    isOn: Binding(
                        get: { store.isT3Enabled },
                        set: { value in
                            if store.edit(.t3IntegrationEnabled(value)) {
                                navigation.showNotice(value ? "已开启 T3 Code 宿主集成" : "已关闭 T3 Code 宿主集成")
                            }
                        }
                    )
                )

                StudioDivider()

                HStack(spacing: 12) {
                    QuietStatusLabel(
                        title: detected.hasCLI ? "t3 CLI 就绪" : "未发现 t3 CLI",
                        dotColor: detected.hasCLI ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasAppBundle ? "T3 应用已安装" : "未发现 T3 应用",
                        dotColor: detected.hasAppBundle ? DeckPalette.signalGreen : DeckPalette.textTertiary,
                        textColor: DeckPalette.textSecondary
                    )
                    QuietStatusLabel(
                        title: detected.hasUserdata ? "本地映射表可读" : "无本地映射表",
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

    private func harnessStatusRow(_ item: HarnessInspection) -> some View {
        let color = harnessStatusColor(item.status)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(item.harness.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text(item.harness.rawValue)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(DeckPalette.surface, in: Capsule())
                        QuietStatusLabel(
                            title: item.status.title,
                            dotColor: color,
                            textColor: item.status == .notInstalled ? DeckPalette.textSecondary : color
                        )
                    }
                    Text(item.executablePath.map { "CLI：\($0)" } ?? "未在当前 PATH 检测到 CLI（可提前写入接入配置）")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button("预览") {
                        Task { await harnessOnboarding.previewSetup(for: [item.harness]) }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(harnessOnboarding.isBusy)

                    if item.status != .installed {
                        Button(item.status == .outdated ? "更新接入" : "一键接入") {
                            Task {
                                await harnessOnboarding.applySetup(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已更新 \(item.harness.displayName) 接入配置")
                                }
                            }
                        }
                        .buttonStyle(DeckProminentButtonStyle(compact: true))
                        .disabled(harnessOnboarding.isBusy || item.status == .invalidConfig)
                    }

                    if item.hasManagedConfig {
                        Button("卸载") {
                            Task {
                                await harnessOnboarding.applyUninstall(for: [item.harness])
                                if harnessOnboarding.errorMessage == nil {
                                    navigation.showNotice("已卸载 \(item.harness.displayName) 受管配置")
                                }
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                        .disabled(harnessOnboarding.isBusy)
                    }
                }
            }

            ForEach(item.files, id: \.path) { file in
                HStack(spacing: 6) {
                    Text(file.role)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    Text(file.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let reason = file.reason {
                        Text(reason)
                            .font(.system(size: 10))
                            .foregroundStyle(DeckPalette.signalRed)
                            .lineLimit(1)
                    }
                }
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
                Text(isUninstall ? "卸载变更预览（尚未写入磁盘）" : "接入变更预览（尚未写入磁盘）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                Spacer()
                Button("取消") { harnessOnboarding.dismissPreview() }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button(isUninstall ? "确认卸载" : "确认写入") {
                    Task {
                        await harnessOnboarding.confirmActivePreview()
                        if harnessOnboarding.errorMessage == nil {
                            navigation.showNotice(isUninstall ? "已按预览卸载受管配置" : "已按预览写入接入配置")
                        }
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(compact: true))
                .disabled(!plan.hasChanges || harnessOnboarding.isBusy)
            }

            if plan.needsBackup {
                Text("写入前自动备份至：\(plan.backupDir)")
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

    // MARK: - Pane 3: Workspaces & Slot Binding

    private var workspacesPane: some View {
        let shouldShowManualEntry = !store.preferences.watchAllT3Projects
            || !store.preferences.projects.isEmpty
            || showManualProjectInput
            || navigation.highlightedEntryID == "manual-projects"

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "工程目录监控",
                subtitle: "仅以只读方式监控本地 T3 工程。",
                icon: "folder.badge.gearshape"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "自动发现全部 T3 项目",
                        subtitle: store.preferences.watchAllT3Projects
                            ? "新建工程自动生效，无需逐个添加"
                            : "仅监听下方手动添加的项目目录",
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
                                        navigation.showNotice("已移除监控目录「\(project.name)」")
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                    }
                                    .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                                    .help("仅从 AgentDeck 移除")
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
                                TextField("输入项目目录路径…", text: $ui.projectPath)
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
                                    navigation.showNotice("已添加项目目录")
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
                                Text("手动添加额外目录…")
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
            "空间锚点（Anchor）",
            subtitle: "配置 0…N 个恒定不漂移的工作区或钉住会话捷径：有活跃会话时静默跳至最需关注的一项；空工作区免确认直达公开 CLI 新建界面。",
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
                                        navigation.showNotice("已钉住会话「\(session.title)」为 Anchor")
                                    }
                                } label: {
                                    Text("\(session.harness.shortLabel) · \(session.title)")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10))
                                Text("钉住活跃会话…")
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }

                    if !store.preferences.anchors.isEmpty {
                        Button("清空全部") {
                            confirmResetBindings = true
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
                        TextField("锚点名称（留空取目录名）", text: $newAnchorLabel)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 150)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 0.9))

                        TextField("工作区目录路径…", text: $newAnchorPath)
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
                            .help("从已知项目选择")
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
                        Text("空工作区打开方式：")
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
                                navigation.showNotice("已添加工作区 Anchor「\(anchor.label)」")
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("添加工作区 Anchor")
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
                    Text("当前尚未配置空间锚点（0 个）。你可以按需添加任意数量的工作区或会话 Anchor，并在右侧直接录制快捷键（支持 F13–F20 单键）及 MADE90 97 键物理指示灯。")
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
                            Text("活跃：\(primary.title)（\(primary.state.title)）")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .lineLimit(1)
                        } else {
                            Text("当前无活跃会话")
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
                                    Text("空闲打开：\(hostKind.displayName)")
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
                    .help("目标工作区无活跃会话时的免确认启动宿主")
                }

                Made90PhysicalKeyPicker(
                    explicitKey: anchor.made90IndicatorKey,
                    inferredKey: anchor.shortcut?.inferredMade90Key,
                    onSelect: { selectedKey in
                        var updated = anchor
                        updated.made90IndicatorKey = selectedKey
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
                .help("立即测试触发该 Anchor")

                Button {
                    if store.edit(.removeAnchor(anchor.id)) {
                        hotkeyCenter.sync()
                        navigation.showNotice("已移除 Anchor「\(anchor.label)」")
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                .help("移除 Anchor")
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

    // MARK: - Pane 3: MADE90 Hardware

    private var hardwarePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "顶部 201 颗氛围光幕",
                subtitle: "通过 MelGeek Raw HID（0xFF60）独立驱动顶部光幕；关闭或退出时自动交还原厂灯效。",
                icon: "sparkles"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启用氛围光幕控制",
                        subtitle: store.ambientMessage,
                        isOn: Binding(
                            get: { store.preferences.nativeAmbient },
                            set: { value in store.edit(.nativeAmbient(value)) }
                        )
                    )

                    if store.preferences.nativeAmbient {
                        AmbientLightBarView(
                            live: store.ambientLive,
                            lightingConfig: store.preferences.lighting,
                            sessions: store.sessions,
                            ambientEnabled: store.preferences.ambientEnabled,
                            fallbackHex: store.surfaceSnapshot.macroColorHex,
                            height: 14,
                            showBezel: true
                        )
                    }

                    StudioDivider()

                    HStack(spacing: 8) {
                        Text("灯效配色、优先级与实时预览")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer(minLength: 6)
                        Button {
                            openLighting()
                        } label: {
                            HStack(spacing: 4) {
                                Text("灯光工作室")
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

            StudioSectionCard(
                "MADE90 97 键矩阵状态灯（可选）",
                subtitle: "默认关闭以保留原厂按键背光；开启时按需点亮已绑定的功能指示键，并为其余未绑定按键填充统一静默底色，关闭或退出时恢复原厂灯效。",
                icon: "keyboard.fill"
            ) {
                VStack(alignment: .leading, spacing: 11) {
                    StudioToggleRow(
                        title: "启用 97 键矩阵状态灯模式",
                        subtitle: store.preferences.lighting.keyMatrixEnabled
                            ? "已启用（已绑定指示键 \(store.surfaceSnapshot.keyColors.count) 颗 · 底色 #\(store.preferences.lighting.keyMatrixBackgroundColor)）"
                            : "已关闭 · 保留键盘板载原厂按键背光",
                        isOn: Binding(
                            get: { store.preferences.lighting.keyMatrixEnabled },
                            set: { value in store.edit(.keyMatrixEnabled(value)) }
                        )
                    )

                    StudioDivider()

                    HStack(spacing: 10) {
                        Text("未绑定按键静默底色")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)

                        ForEach([("纯黑", "000000"), ("微光石板", "0E1117"), ("深海暗蓝", "0B1320"), ("暖炭", "171412")], id: \.1) { item in
                            let active = store.preferences.lighting.keyMatrixBackgroundColor == item.1
                            Button {
                                store.edit(.keyMatrixBackgroundColor(item.1))
                            } label: {
                                HStack(spacing: 4.5) {
                                    Circle()
                                        .fill(Color(deckHex: item.1))
                                        .frame(width: 7.5, height: 7.5)
                                        .overlay(Circle().strokeBorder(DeckPalette.borderStrong, lineWidth: 0.7))
                                    Text(item.0)
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(
                                    active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? DeckPalette.accent : DeckPalette.border, lineWidth: active ? 1.15 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        ColorPicker("", selection: Binding(
                            get: { Color(deckHex: store.preferences.lighting.keyMatrixBackgroundColor) },
                            set: { value in store.edit(.keyMatrixBackgroundColor(value.deckHex)) }
                        ), supportsOpacity: false)
                        .labelsHidden()

                        Text("#\(store.preferences.lighting.keyMatrixBackgroundColor)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }
            }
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

    // MARK: - Pane 4: Automation (Sync, Hotkeys & Notifications)

    private var automationPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "实时观测流",
                icon: "waveform.path.ecg"
            ) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("内置 agent-monitor 推送驱动")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                        Text("通过本机 Unix Socket 实时接收 Hook / 扩展事件并自动守护存量扫描，无需后台轮询间隔配置。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                    }
                    Spacer()
                    QuietStatusLabel(
                        title: store.isMonitorConnected ? "已连接" : "重连中",
                        dotColor: store.isMonitorConnected ? DeckPalette.signalGreen : DeckPalette.signalAmber,
                        textColor: store.isMonitorConnected ? DeckPalette.signalGreen : DeckPalette.signalAmber
                    )
                }
            }

            StudioSectionCard(
                "自由录制全局快捷键",
                subtitle: "默认零预占固定组合键。支持录制修饰组合键（如 ⌥Space）或单键触发；MADE90 用户推荐在 MelGeek HIVE 普通模式将专属键改键为 F13–F20 单键（无需开启 Codex 模式，无需输入监控权限）。",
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
                        title: "启用自定义全局快捷键",
                        subtitle: store.hotkeyMessage ?? "录制任意快捷键后自动生效；关闭可临时暂停所有全局拦截并保留配置",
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
                        title: "Attention Queue · 下一待处理",
                        subtitle: "静默直达最高优待处理会话宿主（不强弹 AgentDeck 主窗口），连续按下在多项待处理间依次流转",
                        target: .attentionQueue,
                        extraControl: {
                            Made90PhysicalKeyPicker(
                                explicitKey: store.preferences.hotkeyBindings.attentionQueueIndicatorKey,
                                inferredKey: store.preferences.hotkeyBindings.attentionQueue?.inferredMade90Key,
                                onSelect: { key in
                                    _ = store.edit(.setAttentionIndicatorKey(key))
                                }
                            )
                        }
                    )

                    hotkeyBindingRow(
                        title: "速切浮窗（Quick Switcher）",
                        subtitle: "呼出非抢占键盘检索浮窗，回车秒跳任意未绑 Anchor 或活跃会话",
                        target: .quickSwitcher,
                        extraControl: {
                            Button("立即呼出") {
                                openQuickSwitcher()
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    )

                    hotkeyBindingRow(
                        title: "打开 / 收起主控制台",
                        subtitle: "按需切换 AgentDeck 主面板窗口",
                        target: .toggleDashboard
                    )

                    hotkeyBindingRow(
                        title: "刷新工作区目录",
                        subtitle: "立即重新扫描已发现的工作区项目列表",
                        target: .refreshWorkspaces
                    )

                    HStack(spacing: 8) {
                        Image(systemName: "pin.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.accent)
                        Text("空间锚点（Anchor）快捷键：当前已配置 \(store.preferences.anchors.count) 个 Anchor。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("管理空间锚点…") {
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
                    "T3 专属全局快切与预设指令",
                    subtitle: "当前 T3 Code 宿主集成已关闭，T3 ⌘1–9 侧边栏转发与预设 Host Action 热键已自动隐藏并停用。",
                    icon: "macwindow"
                ) {
                    HStack {
                        Text("如需使用 T3 侧边栏 ⌘1–9 全局转发，请先在「Harness 接入」中开启 T3 宿主集成。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Spacer()
                        Button("前往开启…") {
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
                        Button("发送测试") {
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
                        title: "状态变更时推送通知",
                        subtitle: "仅在完成、等待审批或失败时提醒，不暴露会话标题",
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
                            Text("尚未授予通知权限，横幅可能无法弹出。")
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
            "T3 Code 侧边栏 ⌘1–9 转发与预设 Host Action",
            subtitle: "将任意全局快捷键映射为「激活 T3 并发送 ⌘1…⌘9」或触发预设 T3 指令（经一次性目标确认后投递）。",
            icon: "macwindow.badge.plus"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if store.preferences.hotkeyBindings.hasAnyT3SidebarShortcut && !permissions.snapshot.accessibility.isGranted {
                    HStack(spacing: 8) {
                        Image(systemName: "accessibility")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DeckPalette.signalAmber)
                        Text("转发合成 ⌘1–9 按键到 T3 需要 macOS「辅助功能」权限。")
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

                Text("侧边栏位置直达（⌘1 – ⌘9）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(1...9, id: \.self) { digit in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("T3 ⌘\(digit)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(DeckPalette.textPrimary)
                                Spacer()
                            }
                            ShortcutRecorderButton(
                                target: .t3Sidebar(digit),
                                hotkeyCenter: hotkeyCenter,
                                compact: true,
                                onNotice: { navigation.showNotice($0) }
                            )
                            if let issue = hotkeyCenter.issuesByTarget[.t3Sidebar(digit)] {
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

                Text("预设 T3 Host Action 热键（需确认后发送）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)

                VStack(spacing: 7) {
                    ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, cmd in
                        hotkeyBindingRow(
                            title: "C\(index + 1) · \(cmd.title)",
                            subtitle: cmd.prompt,
                            target: .t3HostCommand(cmd.id)
                        )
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
        subtitle: String,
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
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(2)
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

    // MARK: - Pane 5: Profiles

    private var profilesPane: some View {
        StudioSectionCard(
            "场景配置档",
            subtitle: "保存当前命令键与光幕方案，可在菜单栏一键切换。",
            icon: "tray.full.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                        TextField("输入新配置档名称（如：夜间专注）", text: $ui.profileName)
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
                            navigation.showNotice("已保存配置档「\(name)」")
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
                        Text("尚未保存配置档")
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
                                            QuietStatusLabel(title: "当前生效", dotColor: DeckPalette.accent, textColor: DeckPalette.textSecondary)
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
                                .help("使用当前配置覆写此快照")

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

    // MARK: - Pane 6: Permissions & Security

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
        let highlightRelaunch = false

        return VStack(alignment: .leading, spacing: 14) {
            StudioSectionCard(
                "系统授权",
                subtitle: "状态观测与自由录制的全局快捷键（含 F13–F20 单键）无需额外系统权限。",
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
                            Text("签名状态与授权排障")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DeckPalette.textPrimary)
                            Text(permissions.signingStatus.isStable ? "已使用稳定签名" : "临时签名 · 重编译后可能需要清理旧授权")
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
                                Text("清理旧授权缓存")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .help("运行 tccutil 清除旧签名残留权限记录")

                        Button {
                            permissions.revealAppInFinder()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                    .font(.system(size: 11, weight: .medium))
                                Text("在访达中定位")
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
                                Text("安全重启")
                            }
                        }
                        .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(highlightRelaunch ? DeckPalette.signalAmber.opacity(0.65) : .clear, lineWidth: 1.2)
                        )
                        .help("释放 MADE90 连接并重启应用以生效新权限")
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

                        if req.kind.requiresRestartAfterGrant {
                            Text("勾选授权后需点击下方「安全重启」生效")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(DeckPalette.signalAmber)
                        }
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

    @State private var isRecording = false
    @State private var transientRejection: String?
    @State private var localMonitor: Any?
    @State private var symbolicModeToken: UnsafeMutableRawPointer?

    private var currentShortcut: HotkeyShortcut? {
        hotkeyCenter.currentShortcut(for: target)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRecording {
                            Circle()
                                .fill(DeckPalette.signalRed)
                                .frame(width: 6, height: 6)
                            Text("按下按键… (Esc 取消)")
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
                            Text("录制快捷键")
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
                .help("点击后按下任意修饰组合键或 F13–F20 单键；按 Delete 清除，按 Esc 取消")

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
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        transientRejection = nil
        isRecording = true
        symbolicModeToken = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabled))
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard isRecording else { return event }
            switch HotkeyShortcut.evaluateRecording(event: event) {
            case .ignoreModifierOnly:
                return nil
            case .cancelRecording:
                stopRecording()
                return nil
            case .clearBinding:
                stopRecording()
                _ = hotkeyCenter.bind(nil, to: target)
                onNotice("已解除「\(hotkeyCenter.title(for: target))」快捷键")
                return nil
            case .rejected(let reason):
                transientRejection = reason
                return nil
            case .accepted(let shortcut):
                stopRecording()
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
    }

    private func stopRecording() {
        isRecording = false
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let symbolicModeToken {
            PopSymbolicHotKeyMode(symbolicModeToken)
            self.symbolicModeToken = nil
        }
    }
}

struct Made90PhysicalKeyPicker: View {
    let explicitKey: Made90Key?
    let inferredKey: Made90Key?
    let onSelect: (Made90Key?) -> Void

    private var labelText: String {
        if let explicitKey {
            return "灯位：\(explicitKey.legend)"
        }
        if let inferredKey {
            return "自动：\(inferredKey.legend)"
        }
        return "97 键灯位"
    }

    var body: some View {
        Menu {
            Button {
                onSelect(nil)
            } label: {
                HStack {
                    Text(inferredKey.map { "自动跟随物理键（\($0.legend)）" } ?? "不额外指定（若使用 HIVE F13–F20 请手动选择物理键）")
                    if explicitKey == nil { Image(systemName: "checkmark") }
                }
            }

            Divider()

            Menu("数字小键盘（Numpad）") {
                ForEach(Made90Key.numpadDigits + Made90Key.numpadOperators, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("顶部功能键（F1–F12）") {
                ForEach(Made90Key.functionRowKeys, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("主区数字排（1–0）") {
                ForEach(Made90Key.numberRowDigits, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("导航与方向键区") {
                ForEach(Made90Key.navigationColumn + Made90Key.arrowCluster, id: \.self) { key in
                    keyMenuItem(key)
                }
            }

            Menu("全部 97 键（按灯珠序号）") {
                ForEach(Array(Made90Key.allCases), id: \.self) { key in
                    keyMenuItem(key)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "lightbulb.led")
                    .font(.system(size: 9.5))
                Text(labelText)
                    .font(.system(size: 10.5, weight: explicitKey != nil ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(explicitKey != nil ? DeckPalette.accent : DeckPalette.textSecondary)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                explicitKey != nil ? DeckPalette.accentSoft : DeckPalette.surface,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(explicitKey != nil ? DeckPalette.accent.opacity(0.45) : DeckPalette.border, lineWidth: 0.8)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("MADE90 97 键状态灯物理指示位置（HIVE 普通模式映射 F13–F20 时可在此指定实际物理按键）")
    }

    private func keyMenuItem(_ key: Made90Key) -> some View {
        Button {
            onSelect(key)
        } label: {
            HStack {
                Text("\(key.legend)  (LED #\(key.ledIndex))")
                if explicitKey == key { Image(systemName: "checkmark") }
            }
        }
    }
}
