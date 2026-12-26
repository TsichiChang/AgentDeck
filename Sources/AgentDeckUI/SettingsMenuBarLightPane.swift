import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

// MARK: - Pane 2: Dedicated Mac Menu Bar Light Strip Settings

struct SettingsMenuBarLightPane: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject var navigation: SettingsNavigationState

    @StateObject private var lightingDraft: DebouncedPreferenceDraft<AmbientLightingConfig>
    @StateObject private var screenInventory = ScreenInventoryMonitor()
    @State private var previewState: AmbientStateKey?
    @State private var previewResetTask: Task<Void, Never>?

    @MainActor
    init(store: DeckStore, navigation: SettingsNavigationState) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.navigation = navigation
        _lightingDraft = StateObject(wrappedValue: DebouncedPreferenceDraft(
            initialValue: store.preferencesSlice.preferences.menuBarLighting,
            debounceInterval: .milliseconds(160),
            normalize: { $0.normalized() },
            onCommit: { [weak store] updated in
                _ = store?.edit(.updateMenuBarLighting(updated))
            }
        ))
    }

    private var preferences: DeckPreferences {
        preferencesSlice.preferences
    }

    private var menuBarLighting: AmbientLightingConfig {
        lightingDraft.value
    }

    private var isEnabled: Bool {
        preferences.menuBarLightEnabled
    }

    private var displayTarget: ScreenLightDisplayTarget {
        preferences.menuBarLightDisplayTarget
    }

    private var orderedActiveStates: [AmbientStateKey] {
        menuBarLighting.priorityOrder.filter { $0 != .idle }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            masterAndPreviewCard
                .settingsSearchHighlight(["menubar-light"], highlightedID: navigation.highlightedEntryID)

            displayTargetCard
                .settingsSearchHighlight(["menubar-light-displays"], highlightedID: navigation.highlightedEntryID)

            stateRulesCard
                .settingsSearchHighlight(["menubar-light-rules"], highlightedID: navigation.highlightedEntryID)

            transitionCard
                .settingsSearchHighlight(["menubar-light-transition"], highlightedID: navigation.highlightedEntryID)
        }
        .onAppear {
            lightingDraft.syncExternal(preferences.menuBarLighting)
            screenInventory.refresh()
        }
        .onChange(of: preferences.menuBarLighting) { _, updated in
            lightingDraft.syncExternal(updated)
        }
        .onDisappear {
            lightingDraft.flush()
            previewResetTask?.cancel()
        }
    }

    // MARK: - Master Switch, Preview & Presets

    private var masterAndPreviewCard: some View {
        StudioSectionCard(
            "屏幕顶部灯带",
            subtitle: "独立于菜单栏图标与 MADE90 键盘灯光，作用于 macOS 屏幕顶部菜单栏后方。",
            icon: "rectangle.topthird.inset.filled",
            trailing: {
                Button("恢复默认") {
                    lightingDraft.discard()
                    if store.edit(.resetMenuBarLighting) {
                        lightingDraft.reset(to: preferencesSlice.preferences.menuBarLighting)
                        navigation.showNotice("已恢复 Mac 顶部灯带默认设置")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsSimulatedMenuBarPreview(
                    surface: store.dashboardSurface,
                    menuBarIconEnabled: preferences.menuBarIconEnabled,
                    menuBarStyle: preferences.menuBarStyle,
                    menuBarLighting: menuBarLighting,
                    orderedActiveStates: orderedActiveStates,
                    isEnabled: isEnabled,
                    previewState: previewState
                )

                StudioToggleRow(
                    title: "启用 Mac 顶部灯带",
                    subtitle: "在屏幕菜单栏后方显示会话状态光效，空闲时自动熄灭，无需开启菜单栏图标或外接键盘。",
                    isOn: Binding(
                        get: { isEnabled },
                        set: { enabled in
                            if store.edit(.menuBarLightEnabled(enabled)) {
                                navigation.showNotice(enabled ? "已开启 Mac 顶部灯带" : "已关闭 Mac 顶部灯带")
                            }
                        }
                    )
                )

                if let accessibilityNotice {
                    inlineNoticeRow(icon: "info.circle.fill", color: DeckPalette.signalAmber, text: accessibilityNotice)
                }

                StudioDivider()

                // Presets
                VStack(alignment: .leading, spacing: 7) {
                    Text("灯效预设")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)

                    HStack(spacing: 8) {
                        presetCard(
                            title: "默认",
                            subtitle: "工作往返，异常脉冲",
                            preset: .standard
                        )
                        presetCard(
                            title: "柔和护眼",
                            subtitle: "72% 亮度，轻柔呼吸",
                            preset: .menuBarSoft
                        )
                        presetCard(
                            title: "极简纯色",
                            subtitle: "常亮显示，减少动态",
                            preset: .minimal
                        )
                    }
                }

                StudioDivider()

                // Brightness
                HStack(spacing: 10) {
                    Text("整体亮度")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(width: 64, alignment: .leading)

                    Image(systemName: "sun.min")
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textTertiary)

                    Slider(value: Binding(
                        get: { menuBarLighting.brightness },
                        set: { value in stageLighting { $0.brightness = value } }
                    ), in: 0.20...1.0, step: 0.05) { editing in
                        if !editing { flushDraft() }
                    }

                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)

                    Text("\(Int((menuBarLighting.brightness * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - Multi-Display Target Selection

    private var displayTargetCard: some View {
        let displays = screenInventory.displays
        let connectedIDs = Set(displays.map(\.id))
        let offlineSavedIDs = displayTarget.mode == .specific
            ? displayTarget.displayIDs.filter { !connectedIDs.contains($0) }
            : []

        return StudioSectionCard(
            "显示屏幕",
            subtitle: "多显示器连接时，可选择在所有屏幕或指定屏幕上展示顶部灯带。",
            icon: "display.2",
            trailing: {
                Text("已连接 \(displays.count) 台")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(DeckPalette.surfaceRecessed, in: Capsule())
                    .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
            }
        ) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    ForEach(ScreenLightDisplayTarget.Mode.allCases) { mode in
                        displayModeCard(mode)
                    }
                }

                if !screenInventory.screensHaveSeparateSpaces && displays.count > 1 {
                    inlineNoticeRow(
                        icon: "info.circle.fill",
                        color: DeckPalette.signalAmber,
                        text: "系统已关闭「显示器具有单独的空间」，macOS 仅在主显示器显示菜单栏，副屏无法展示顶部灯带。"
                    )
                }

                if displayTarget.mode == .specific && displayTarget.displayIDs.isEmpty {
                    inlineNoticeRow(
                        icon: "exclamationmark.triangle.fill",
                        color: DeckPalette.signalAmber,
                        text: "尚未勾选任何屏幕，顶部灯带当前不会在任何屏幕上显示。"
                    )
                } else if displayTarget.mode == .specific
                            && !displayTarget.displayIDs.isEmpty
                            && !displays.contains(where: { displayTarget.includes(displayID: $0.id) }) {
                    inlineNoticeRow(
                        icon: "info.circle.fill",
                        color: DeckPalette.signalAmber,
                        text: "已指定的显示器当前未连接，重新接入后将自动恢复展示。"
                    )
                }

                if !displays.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(displays) { display in
                            connectedDisplayRow(display, totalCount: displays.count)
                        }

                        ForEach(offlineSavedIDs, id: \.self) { savedID in
                            offlineDisplayRow(id: savedID)
                        }
                    }
                }
            }
        }
    }

    private func displayModeCard(_ mode: ScreenLightDisplayTarget.Mode) -> some View {
        let selected = displayTarget.mode == mode
        return SelectableOptionCard(
            selected: selected,
            cornerRadius: 9,
            horizontalPadding: 10,
            verticalPadding: 8.5,
            showShadow: false
        ) {
            selectDisplayMode(mode)
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: mode == .all ? "rectangle.split.2x1" : "checkmark.rectangle.stack")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? DeckPalette.accent : DeckPalette.textSecondary)
                    Text(mode.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.accent)
                    }
                }
                Text(mode.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private func connectedDisplayRow(_ display: ConnectedDisplayInfo, totalCount: Int) -> some View {
        let isSelected = displayTarget.includes(displayID: display.id)
        let ineligibleSecondary = !screenInventory.screensHaveSeparateSpaces && !display.isPrimary

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(isSelected ? DeckPalette.accentSoft : DeckPalette.surfaceRecessed)
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isSelected ? DeckPalette.accent : DeckPalette.textSecondary)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(display.displayLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(1)

                    if display.isPrimary {
                        Text("主屏幕")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DeckPalette.accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(DeckPalette.accentSoft, in: Capsule())
                    }
                }

                HStack(spacing: 5) {
                    Text(display.resolutionText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DeckPalette.textTertiary)
                    if ineligibleSecondary {
                        Text("· 无独立菜单栏")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.signalAmber)
                    } else if !display.hasMenuBar {
                        Text("· 菜单栏当前隐藏")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            if displayTarget.mode == .all {
                if totalCount > 1 {
                    Button("仅此屏幕") {
                        focusSingleDisplay(display)
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                } else {
                    Text("展示中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DeckPalette.signalGreen)
                }
            } else {
                Toggle("", isOn: Binding(
                    get: { displayTarget.displayIDs.contains(display.id) },
                    set: { checked in toggleDisplay(display, selected: checked) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(
                    displayTarget.mode == .specific && isSelected ? DeckPalette.accent.opacity(0.45) : DeckPalette.border,
                    lineWidth: 0.8
                )
        )
    }

    private func offlineDisplayRow(id: String) -> some View {
        let name = displayTarget.displayNames[id] ?? "已保存的显示器"
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(DeckPalette.surfaceRecessed)
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                    Text("未连接")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(DeckPalette.surfaceRecessed, in: Capsule())
                }
                Text("重新接入该显示器后将自动展示顶部灯带")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textTertiary)
            }

            Spacer(minLength: 8)

            Button("移除") {
                removeOfflineDisplay(id: id)
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(DeckPalette.surfaceRecessed.opacity(0.45), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
    }

    private func selectDisplayMode(_ mode: ScreenLightDisplayTarget.Mode) {
        var next = displayTarget
        next.mode = mode
        if mode == .specific {
            let connectedIDs = Set(screenInventory.displays.map(\.id))
            let hasConnectedSelection = next.displayIDs.contains { connectedIDs.contains($0) }
            if !hasConnectedSelection, let primary = screenInventory.displays.first {
                next.displayIDs.append(primary.id)
                next.displayNames[primary.id] = primary.displayLabel
            }
        }
        if store.edit(.menuBarLightDisplayTarget(next)) {
            navigation.showNotice(mode == .all ? "Mac 顶部灯带将在所有屏幕上展示" : "已切换为指定屏幕展示")
        }
    }

    private func focusSingleDisplay(_ display: ConnectedDisplayInfo) {
        let next = ScreenLightDisplayTarget(
            mode: .specific,
            displayIDs: [display.id],
            displayNames: [display.id: display.displayLabel]
        )
        if store.edit(.menuBarLightDisplayTarget(next)) {
            navigation.showNotice("Mac 顶部灯带将仅在「\(display.displayLabel)」展示")
        }
    }

    private func toggleDisplay(_ display: ConnectedDisplayInfo, selected: Bool) {
        var next = displayTarget
        next.mode = .specific
        if selected {
            if !next.displayIDs.contains(display.id) {
                next.displayIDs.append(display.id)
            }
            next.displayNames[display.id] = display.displayLabel
        } else {
            next.displayIDs.removeAll { $0 == display.id }
            next.displayNames.removeValue(forKey: display.id)
        }
        _ = store.edit(.menuBarLightDisplayTarget(next))
    }

    private func removeOfflineDisplay(id: String) {
        var next = displayTarget
        next.displayIDs.removeAll { $0 == id }
        next.displayNames.removeValue(forKey: id)
        _ = store.edit(.menuBarLightDisplayTarget(next))
    }

    private func inlineNoticeRow(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(DeckPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
    }

    private var accessibilityNotice: String? {
        if reduceTransparency {
            return "系统已开启「降低透明度」，屏幕顶部灯带暂不可用。"
        }
        if reduceMotion {
            return "系统已开启「减少动态效果」，顶部灯带将以静态纯色呈现。"
        }
        return nil
    }

    private func presetCard(title: String, subtitle: String, preset: AmbientLightingConfig) -> some View {
        let selected = menuBarLighting.matchesMenuBarPreset(preset)
        return SelectableOptionCard(
            selected: selected,
            cornerRadius: 9,
            horizontalPadding: 10,
            verticalPadding: 8,
            showShadow: false
        ) {
            lightingDraft.discard()
            if store.edit(.applyMenuBarLightingPreset(preset)) {
                lightingDraft.reset(to: preferencesSlice.preferences.menuBarLighting)
                navigation.showNotice("已应用 Mac 顶部灯带「\(title)」预设")
            }
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.accent)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Per-State Priority & Rules

    private var stateRulesCard: some View {
        StudioSectionCard(
            "状态优先级与灯效",
            subtitle: "多个会话同时活跃时，顶部灯带与菜单栏图标显示排在最前的状态；无活跃状态时自动熄灭。",
            icon: "list.number"
        ) {
            VStack(spacing: 8) {
                ForEach(Array(orderedActiveStates.enumerated()), id: \.element) { idx, key in
                    AmbientStateRuleEditorRow(
                        rank: idx + 1,
                        total: orderedActiveStates.count,
                        stateKey: key,
                        rule: menuBarLighting.rule(for: key),
                        layout: .compact,
                        onMoveUp: { moveActivePriority(key, by: -1) },
                        onMoveDown: { moveActivePriority(key, by: 1) },
                        onChange: { updated in mutateLighting { $0.setRule(updated, for: key) } },
                        onStageChange: { updated in stageLighting { $0.setRule(updated, for: key) } },
                        onCommitChange: { flushDraft() },
                        onPreview: { triggerPreview(for: key) }
                    )
                }
            }
        }
    }

    // MARK: - Transition Speed

    private var transitionCard: some View {
        StudioSectionCard(
            "颜色过渡",
            subtitle: "控制状态切换时屏幕顶部灯带的颜色渐变速度。",
            icon: "waveform.path.ecg"
        ) {
            LightingTransitionPresetPicker(
                selected: LightingTransitionPreset.matching(menuBarLighting),
                style: .compact
            ) { preset in
                mutateLighting { preset.apply(to: &$0) }
            }
        }
    }

    // MARK: - Helpers

    private func moveActivePriority(_ key: AmbientStateKey, by delta: Int) {
        mutateLighting { cfg in
            var active = cfg.priorityOrder.filter { $0 != .idle }
            guard let current = active.firstIndex(of: key) else { return }
            let target = min(active.count - 1, max(0, current + delta))
            guard target != current else { return }
            active.remove(at: current)
            active.insert(key, at: target)
            cfg.priorityOrder = active + [.idle]
        }
    }

    private func mutateLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        lightingDraft.commit(transform)
    }

    private func stageLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        lightingDraft.stage(transform)
    }

    private func flushDraft() {
        lightingDraft.flush()
    }

    private func triggerPreview(for key: AmbientStateKey) {
        previewState = key
        previewResetTask?.cancel()
        previewResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            previewState = nil
        }
    }
}

private struct SettingsSimulatedMenuBarPreview: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var surface: DashboardSurfaceModel
    let menuBarIconEnabled: Bool
    let menuBarStyle: MenuBarDisplayStyle
    let menuBarLighting: AmbientLightingConfig
    let orderedActiveStates: [AmbientStateKey]
    let isEnabled: Bool
    let previewState: AmbientStateKey?

    private var activePreviewState: AmbientStateKey {
        if let previewState { return previewState }
        let sig = MenuBarStatusSignature(snapshot: surface.snapshot)
        if let key = sig.indicator.tone.ambientStateKey {
            return key
        }
        return orderedActiveStates.first(where: { menuBarLighting.rule(for: $0).enabled }) ?? .working
    }

    var body: some View {
        let state = activePreviewState
        let rule = menuBarLighting.rule(for: state)
        let activeColor = Color(deckHex: rule.color)
        let opacity = isEnabled && rule.enabled ? max(0.25, menuBarLighting.brightness * rule.maxBrightness) : 0.0
        let semanticTone = MenuBarSemanticTone(ambientState: state)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("AgentDeck")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("文件  编辑  显示")
                        .font(.system(size: 10))
                        .opacity(0.75)
                }
                .foregroundStyle(DeckPalette.textPrimary)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if menuBarIconEnabled {
                        HStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: semanticTone == .error || semanticTone == .waiting ? "command.square.fill" : "command.square")
                                    .font(.system(size: 10.5, weight: .medium))
                                if menuBarStyle.showsDot, let dot = semanticTone.dotColor {
                                    Circle()
                                        .fill(Color(nsColor: dot))
                                        .frame(width: 4.2, height: 4.2)
                                        .offset(x: 1.5, y: -1)
                                }
                            }
                            if menuBarStyle.showsCount {
                                Text("2")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            }
                        }
                    }
                    Text("19:42")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(DeckPalette.textPrimary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                ZStack {
                    scheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.06)
                    if opacity > 0 {
                        LinearGradient(
                            colors: [
                                activeColor.opacity(0.92 * opacity),
                                activeColor.opacity(0.55 * opacity),
                                activeColor.opacity(0.10 * opacity)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .mask(
                            LinearGradient(
                                colors: [.white.opacity(0.35), .white, .white.opacity(0.35)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(DeckPalette.borderStrong, lineWidth: 0.75)
            )

            HStack {
                Text(
                    isEnabled
                        ? (rule.enabled ? "当前预览：\(state.title)（\(rule.style.title) · \(Int((menuBarLighting.brightness * 100).rounded()))%）" : "当前预览：\(state.title)已关闭，灯带熄灭")
                        : "Mac 顶部灯带未开启（启用后即在屏幕顶部实时生效）"
                )
                .font(.system(size: 10.5))
                .foregroundStyle(DeckPalette.textTertiary)
                Spacer()
                if previewState != nil {
                    Text("预览中")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                }
            }
        }
    }
}
