import AppKit
import SwiftUI

// MARK: - Pane 2: Dedicated Mac Menu Bar Light Strip Settings

struct SettingsMenuBarLightPane: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @ObservedObject var navigation: SettingsNavigationState

    @State private var draftLighting: AmbientLightingConfig?
    @State private var saveTask: Task<Void, Never>?
    @State private var previewState: AmbientStateKey?
    @State private var previewResetTask: Task<Void, Never>?
    @State private var lastNonLightStyle: MenuBarDisplayStyle = .smartCount

    private var menuBarLighting: AmbientLightingConfig {
        draftLighting ?? store.preferences.menuBarLighting
    }

    private var isEnabled: Bool {
        store.preferences.menuBarStyle == .lightBar
    }

    private var orderedActiveStates: [AmbientStateKey] {
        menuBarLighting.priorityOrder.filter { $0 != .idle }
    }

    private var activePreviewState: AmbientStateKey {
        if let previewState { return previewState }
        let sig = MenuBarStatusSignature(snapshot: store.surfaceSnapshot)
        switch sig.indicator.tone {
        case .error: return .error
        case .waiting: return .waitingInput
        case .finished: return .finished
        case .running: return .working
        case .idle, .syncWarning:
            return orderedActiveStates.first(where: { menuBarLighting.rule(for: $0).enabled }) ?? .working
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            masterAndPreviewCard
                .settingsSearchHighlight(["menubar-light"], highlightedID: navigation.highlightedEntryID)

            stateRulesCard
                .settingsSearchHighlight(["menubar-light-rules"], highlightedID: navigation.highlightedEntryID)

            transitionCard
                .settingsSearchHighlight(["menubar-light-transition"], highlightedID: navigation.highlightedEntryID)
        }
        .onAppear {
            if store.preferences.menuBarStyle != .lightBar {
                lastNonLightStyle = store.preferences.menuBarStyle
            }
        }
        .onChange(of: store.preferences.menuBarStyle) { _, style in
            if style != .lightBar {
                lastNonLightStyle = style
            }
        }
        .onChange(of: store.preferences.menuBarLighting) { _, updated in
            if let draft = draftLighting, draft == updated {
                draftLighting = nil
            } else if saveTask == nil {
                draftLighting = nil
            }
        }
        .onDisappear {
            flushDraft()
            previewResetTask?.cancel()
        }
    }

    // MARK: - Master Switch, Preview & Presets

    private var masterAndPreviewCard: some View {
        StudioSectionCard(
            "屏幕顶部灯带",
            subtitle: "独立于 MADE90 键盘灯光，仅作用于 macOS 菜单栏后方。",
            icon: "rectangle.topthird.inset.filled",
            trailing: {
                Button("恢复默认") {
                    saveTask?.cancel()
                    saveTask = nil
                    draftLighting = nil
                    if store.edit(.resetMenuBarLighting) {
                        navigation.showNotice("已恢复 Mac 顶部灯带默认设置")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                simulatedMenuBarPreview

                StudioToggleRow(
                    title: "启用 Mac 顶部灯带",
                    subtitle: "在屏幕菜单栏后方显示会话状态光效，空闲时自动熄灭，无需外接键盘。",
                    isOn: Binding(
                        get: { isEnabled },
                        set: { enabled in
                            let nextStyle: MenuBarDisplayStyle = enabled ? .lightBar : lastNonLightStyle
                            if store.edit(.menuBarStyle(nextStyle)) {
                                navigation.showNotice(enabled ? "已开启 Mac 顶部灯带" : "已关闭 Mac 顶部灯带")
                            }
                        }
                    )
                )

                if let accessibilityNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.signalAmber)
                        Text(accessibilityNotice)
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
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

    private var accessibilityNotice: String? {
        if reduceTransparency {
            return "系统已开启「降低透明度」，菜单栏顶部灯带会自动退回为光点与计数。"
        }
        if reduceMotion {
            return "系统已开启「减少动态效果」，顶部灯带将以静态纯色呈现。"
        }
        return nil
    }

    private var simulatedMenuBarPreview: some View {
        let state = activePreviewState
        let rule = menuBarLighting.rule(for: state)
        let activeColor = Color(deckHex: rule.color)
        let opacity = isEnabled && rule.enabled ? max(0.25, menuBarLighting.brightness * rule.maxBrightness) : 0.0

        return VStack(alignment: .leading, spacing: 6) {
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
                    HStack(spacing: 3) {
                        Image(systemName: "command.square")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("2")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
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

    private func presetCard(title: String, subtitle: String, preset: AmbientLightingConfig) -> some View {
        let selected = menuBarLighting.matchesMenuBarPreset(preset)
        return Button {
            saveTask?.cancel()
            saveTask = nil
            draftLighting = nil
            if store.edit(.applyMenuBarLightingPreset(preset)) {
                navigation.showNotice("已应用 Mac 顶部灯带「\(title)」预设")
            }
        } label: {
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? DeckPalette.accent : DeckPalette.border, lineWidth: selected ? 1.35 : 0.8)
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
    }

    // MARK: - Per-State Priority & Rules

    private var stateRulesCard: some View {
        StudioSectionCard(
            "状态优先级与灯效",
            subtitle: "多个会话同时活跃时，顶部灯带与菜单栏计数显示排在最前的状态；无活跃状态时自动熄灭。",
            icon: "list.number"
        ) {
            VStack(spacing: 8) {
                ForEach(Array(orderedActiveStates.enumerated()), id: \.element) { idx, key in
                    MenuBarStateRuleRow(
                        rank: idx + 1,
                        total: orderedActiveStates.count,
                        stateKey: key,
                        rule: menuBarLighting.rule(for: key),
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
            HStack(spacing: 8) {
                transitionPill(index: 0, title: "立即", detail: "0s")
                transitionPill(index: 1, title: "轻快", detail: "0.35s")
                transitionPill(index: 2, title: "柔和", detail: "0.85s")
                transitionPill(index: 3, title: "极柔", detail: "1.40s")
            }
        }
    }

    private var transitionPresetIndex: Int {
        if menuBarLighting.transitionCurve == .none || menuBarLighting.transitionSeconds < 0.05 { return 0 }
        if menuBarLighting.transitionSeconds < 0.6 { return 1 }
        if menuBarLighting.transitionSeconds < 1.15 { return 2 }
        return 3
    }

    private func transitionPill(index: Int, title: String, detail: String) -> some View {
        let active = transitionPresetIndex == index
        return Button {
            mutateLighting { cfg in
                switch index {
                case 0:
                    cfg.transitionSeconds = 0.0
                    cfg.urgentTransitionSeconds = 0.0
                    cfg.transitionCurve = .none
                case 1:
                    cfg.transitionSeconds = 0.35
                    cfg.urgentTransitionSeconds = 0.10
                    cfg.transitionCurve = .smoothstep
                case 2:
                    cfg.transitionSeconds = 0.85
                    cfg.urgentTransitionSeconds = 0.18
                    cfg.transitionCurve = .smootherstep
                default:
                    cfg.transitionSeconds = 1.40
                    cfg.urgentTransitionSeconds = 0.26
                    cfg.transitionCurve = .smootherstep
                }
            }
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                Text(detail)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(active ? DeckPalette.textSecondary : DeckPalette.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7.5)
            .background(
                active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(active ? DeckPalette.accent : DeckPalette.border, lineWidth: active ? 1.35 : 0.8)
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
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
        saveTask?.cancel()
        saveTask = nil
        var next = menuBarLighting
        transform(&next)
        let normalized = next.normalized()
        draftLighting = nil
        if normalized != store.preferences.menuBarLighting {
            _ = store.edit(.updateMenuBarLighting(normalized))
        }
    }

    private func stageLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        var next = menuBarLighting
        transform(&next)
        draftLighting = next.normalized()
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            flushDraft()
        }
    }

    private func flushDraft() {
        saveTask?.cancel()
        saveTask = nil
        guard let pending = draftLighting else { return }
        draftLighting = nil
        if pending != store.preferences.menuBarLighting {
            _ = store.edit(.updateMenuBarLighting(pending))
        }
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

// MARK: - Compact Per-State Row for Settings Column

private struct MenuBarStateRuleRow: View {
    @Environment(\.colorScheme) private var scheme
    let rank: Int
    let total: Int
    let stateKey: AmbientStateKey
    let rule: AmbientStateRule
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onChange: (AmbientStateRule) -> Void
    let onStageChange: (AmbientStateRule) -> Void
    let onCommitChange: () -> Void
    let onPreview: () -> Void
    @State private var expanded = false

    private var motionOptions: [AmbientMotionStyle] {
        AmbientMotionStyle.options(for: stateKey).filter { $0 != .releaseNative }
    }

    private var speedPresets: (slow: Double, medium: Double, fast: Double) {
        switch rule.style {
        case .pingPong, .flowRight: return (4.6, 3.4, 1.8)
        default: return (4.4, 2.2, 0.95)
        }
    }

    private var activeSpeedTag: Int {
        let p = speedPresets
        let dSlow = abs(rule.periodSeconds - p.slow)
        let dMed = abs(rule.periodSeconds - p.medium)
        let dFast = abs(rule.periodSeconds - p.fast)
        if dFast <= dMed && dFast <= dSlow { return 2 }
        if dMed <= dSlow { return 1 }
        return 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(rule.enabled ? Color(deckHex: rule.color) : DeckPalette.textTertiary.opacity(0.35))
                    .frame(width: 3, height: 24)

                HStack(spacing: 3) {
                    Text("\(rank)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(width: 18, height: 18)
                        .background(DeckPalette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(DeckPalette.border, lineWidth: 0.75))

                    VStack(spacing: 1) {
                        Button(action: onMoveUp) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(rank == 1 ? DeckPalette.textTertiary.opacity(0.35) : DeckPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(rank == 1)

                        Button(action: onMoveDown) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(rank == total ? DeckPalette.textTertiary.opacity(0.35) : DeckPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(rank == total)
                    }
                }

                StudioSwitch(
                    isOn: Binding(
                        get: { rule.enabled },
                        set: { var next = rule; next.enabled = $0; onChange(next) }
                    ),
                    mini: true
                )

                Text(stateKey.shortTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                    .frame(width: 68, alignment: .leading)
                    .lineLimit(1)

                ColorPicker("", selection: Binding(
                    get: { Color(deckHex: rule.color) },
                    set: { var next = rule; next.color = $0.deckHex; onStageChange(next) }
                ), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28)

                Picker("", selection: Binding(
                    get: { rule.style },
                    set: { style in
                        var next = rule
                        next.style = style
                        if style == .pingPong || style == .flowRight {
                            next.periodSeconds = max(1.4, min(5.0, next.periodSeconds))
                        }
                        onChange(next)
                    }
                )) {
                    ForEach(motionOptions) { style in
                        Text(style.title).tag(style)
                    }
                }
                .labelsHidden()
                .frame(width: 108)

                Spacer(minLength: 4)

                Button(action: onPreview) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!rule.enabled)
                .help("在顶部预览栏查看此状态")

                if rule.enabled {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            expanded.toggle()
                        }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(expanded ? DeckPalette.accent : DeckPalette.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(
                                expanded ? DeckPalette.accentSoft : DeckPalette.surface,
                                in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .strokeBorder(expanded ? DeckPalette.accent.opacity(0.4) : DeckPalette.border, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("微调速度与亮度")
                }
            }

            if expanded && rule.enabled {
                StudioDivider()
                VStack(alignment: .leading, spacing: 8) {
                    if rule.style == .flash {
                        HStack(spacing: 8) {
                            Text("脉冲次数")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .frame(width: 64, alignment: .leading)
                            Stepper("\(rule.flashCount) 次", value: Binding(
                                get: { rule.flashCount },
                                set: { var next = rule; next.flashCount = $0; onChange(next) }
                            ), in: 1...10)
                            .font(.system(size: 11.5, design: .monospaced))
                        }
                    } else if rule.style.usesPeriod {
                        HStack(spacing: 8) {
                            Text("动效速度")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .frame(width: 64, alignment: .leading)
                            HStack(spacing: 6) {
                                speedChip("慢", tag: 0, value: speedPresets.slow)
                                speedChip("中", tag: 1, value: speedPresets.medium)
                                speedChip("快", tag: 2, value: speedPresets.fast)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Text("最高亮度")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .frame(width: 64, alignment: .leading)
                        Slider(value: Binding(
                            get: { rule.maxBrightness },
                            set: { var next = rule; next.maxBrightness = $0; onStageChange(next) }
                        ), in: 0.20...1.0, step: 0.05) { editing in
                            if !editing { onCommitChange() }
                        }
                        Text("\(Int((rule.maxBrightness * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
                .padding(.leading, 12)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .opacity(rule.enabled ? 1.0 : 0.55)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.72 : 0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: 0.9)
        )
    }

    private func speedChip(_ title: String, tag: Int, value: Double) -> some View {
        let active = activeSpeedTag == tag
        return Button(title) {
            var next = rule
            next.periodSeconds = value
            onChange(next)
        }
        .font(.system(size: 11, weight: active ? .semibold : .medium))
        .foregroundStyle(active ? DeckPalette.accent : DeckPalette.textSecondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            active ? DeckPalette.accentSoft : DeckPalette.surface,
            in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .strokeBorder(active ? DeckPalette.accent.opacity(0.45) : DeckPalette.border, lineWidth: 0.8)
        )
        .buttonStyle(.plain)
    }
}
