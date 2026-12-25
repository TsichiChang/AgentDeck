import AgentDeckDomain
import AgentDeckRuntime
import SwiftUI

/// Dedicated lighting studio tab focused on low cognitive load & tactile optical feedback.
struct LightingView: View {
    @Environment(\.colorScheme) private var scheme
    let store: DeckStore
    @ObservedObject private var preferencesSlice: DeckPreferencesSlice
    @ObservedObject private var feedbackBannerSlice: FeedbackBannerSlice
    @StateObject private var localPreview = LocalAmbientPreviewModel()
    @StateObject private var lightingDraft: DebouncedPreferenceDraft<AmbientLightingConfig>
    @State private var showFineTransition = false
    @State private var showKeyColors = false

    @MainActor
    init(store: DeckStore) {
        self.store = store
        self.preferencesSlice = store.preferencesSlice
        self.feedbackBannerSlice = store.feedbackBannerSlice
        _lightingDraft = StateObject(wrappedValue: DebouncedPreferenceDraft(
            initialValue: store.preferencesSlice.preferences.lighting,
            debounceInterval: .milliseconds(220),
            normalize: { $0.normalized() },
            onCommit: { [weak store] updated in
                store?.edit(.updateLighting(updated))
            }
        ))
    }

    private var preferences: DeckPreferences { preferencesSlice.preferences }
    private var lighting: AmbientLightingConfig { lightingDraft.value }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                opticalPreviewStage
                masterSection
                if preferences.ambientEnabled {
                    stateRulesSection
                    transitionSection
                }
                keyMatrixSection
                keypadColorsSection
            }
            .padding(20)
        }
        .onAppear {
            lightingDraft.syncExternal(preferences.lighting)
        }
        .onChange(of: preferences.lighting) { _, updated in
            lightingDraft.syncExternal(updated)
        }
        .onDisappear {
            lightingDraft.flush()
        }
    }

    // MARK: - Hero Optical Lightbar Stage & Visual Presets

    private var opticalPreviewStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                AmbientLivePreviewHeader(
                    live: store.ambientLive,
                    localActive: preferences.ambientEnabled,
                    onDemo: { triggerPreview(.transitionDemo()) },
                    onReset: {
                        lightingDraft.discard()
                        store.edit(.resetLighting)
                        lightingDraft.reset(to: preferencesSlice.preferences.lighting)
                    },
                    canDemo: preferences.ambientEnabled
                )

                SurfaceDrivenAmbientLightBar(
                    surface: store.dashboardSurface,
                    live: store.ambientLive,
                    lightingOverride: lighting,
                    localPreview: localPreview,
                    height: 36,
                    showFallbackLabel: true,
                    showBezel: false,
                    ambientGlow: true
                )
            }
            .padding(18)
            .background(
                ZStack {
                    DeckPalette.hardwareStage
                    LinearGradient(
                        colors: [Color.white.opacity(0.065), Color.clear, Color.black.opacity(0.24)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.55 : 0.20), radius: 14, x: 0, y: 5)

            HStack(spacing: 10) {
                scenarioPresetCard(
                    title: "默认",
                    subtitle: "工作时蓝光往返，异常时红灯闪烁",
                    dots: ["FF1E28", "FFB800", "2484FF", "30D158", "F5F8FF"],
                    preset: .standard
                )
                scenarioPresetCard(
                    title: "静谧专注",
                    subtitle: lighting.keyMatrixEnabled ? "亮度 80%，空闲时灯带熄灭" : "亮度 80%，空闲时恢复原厂灯效",
                    dots: ["FF1E28", "FFB800", "2484FF", "30D158"],
                    preset: .focus,
                    nativeIdle: true
                )
                scenarioPresetCard(
                    title: "极简纯色",
                    subtitle: "平时常亮，异常时闪烁 3 次",
                    dots: ["FF1E28", "FFB800", "2484FF", "30D158", "F5F8FF"],
                    preset: .minimal
                )
            }
        }
    }

    private func scenarioPresetCard(
        title: String,
        subtitle: String,
        dots: [String],
        preset: AmbientLightingConfig,
        nativeIdle: Bool = false
    ) -> some View {
        let isActive = preferences.ambientEnabled && lighting.matchesPreset(preset)
        return SelectableOptionCard(
            selected: isActive,
            cornerRadius: 12.5,
            horizontalPadding: 12,
            verticalPadding: 12,
            useSurfaceWhenInactive: true,
            pressScale: 0.982
        ) {
            applyPreset(preset)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(Array(dots.enumerated()), id: \.offset) { _, hex in
                            StatusLEDOrb(hex: hex, size: 7, active: true, pulse: false)
                                .frame(width: 10, height: 10)
                        }
                        if nativeIdle {
                            Image(systemName: "keyboard")
                                .font(.system(size: 9.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                        }
                    }
                    Spacer()
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(DeckPalette.accent)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func applyPreset(_ preset: AmbientLightingConfig) {
        lightingDraft.discard()
        store.edit(.applyLightingPreset(preset))
        lightingDraft.reset(to: preferencesSlice.preferences.lighting)
    }

    // MARK: - Master Control

    private var masterSection: some View {
        StudioSectionCard(
            "MADE90 顶部 201 颗灯带",
            subtitle: store.surfaceSnapshot.keyboardLightStatus == .waiting
                ? feedbackBannerSlice.ambientMessage
                : "仅控制 MelGeek MADE90 键盘灯光，独立于 Mac 屏幕顶部灯带。",
            icon: "dial.medium.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "同步到键盘",
                    subtitle: lighting.lightBarSyncHint,
                    isOn: Binding(
                        get: { preferences.nativeAmbient },
                        set: { store.edit(.nativeAmbient($0)) }
                    )
                )

                StudioDivider()

                HStack(spacing: 18) {
                    HStack(spacing: 8) {
                        Text("灯效模式")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(DeckPalette.textSecondary)
                        Picker("", selection: Binding(
                            get: { preferences.ambientEnabled },
                            set: { store.edit(.ambientEnabled($0)) }
                        )) {
                            Text("跟随会话状态").tag(true)
                            Text("关闭灯效").tag(false)
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }

                    if preferences.ambientEnabled {
                        HStack(spacing: 8) {
                            Image(systemName: "sun.min")
                                .font(.system(size: 11.5))
                                .foregroundStyle(DeckPalette.textTertiary)
                            Slider(value: Binding(
                                get: { lighting.brightness },
                                set: { value in stageLighting { $0.brightness = value } }
                            ), in: 0.25...1.0, step: 0.05) { editing in
                                if !editing { flushLightingDraft() }
                            }
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.textSecondary)
                            Text("\(Int((lighting.brightness * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DeckPalette.textPrimary)
                                .frame(width: 38, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Per-State Priority & Rules

    private var stateRulesSection: some View {
        StudioSectionCard(
            "状态优先级",
            subtitle: "多个会话同时运行时，灯带显示排在最前的状态。用箭头调整顺序。",
            icon: "list.number"
        ) {
            VStack(spacing: 9) {
                ForEach(Array(lighting.priorityOrder.enumerated()), id: \.element) { rank, key in
                    AmbientStateRuleEditorRow(
                        rank: rank + 1,
                        total: lighting.priorityOrder.count,
                        stateKey: key,
                        rule: lighting.rule(for: key),
                        layout: .studio(inactiveLabel: lighting.inactiveLightBarLabel),
                        onMoveUp: { mutateLighting { $0.movePriority(key, by: -1) } },
                        onMoveDown: { mutateLighting { $0.movePriority(key, by: 1) } },
                        onChange: { updated in mutateLighting { $0.setRule(updated, for: key) } },
                        onStageChange: { updated in stageLighting { $0.setRule(updated, for: key) } },
                        onCommitChange: { flushLightingDraft() },
                        onPreview: { triggerPreview(.state(key)) }
                    )
                }
            }
        }
    }

    // MARK: - State Transitions

    private var transitionSection: some View {
        StudioSectionCard(
            "灯效过渡",
            icon: "waveform.path.ecg",
            trailing: {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        showFineTransition.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showFineTransition ? "收起微调" : "微调")
                        Image(systemName: showFineTransition ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                LightingTransitionPresetPicker(
                    selected: LightingTransitionPreset.matching(lighting),
                    style: .studio
                ) { preset in
                    mutateLighting { preset.apply(to: &$0) }
                }

                if showFineTransition {
                    StudioDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        LightingSliderRow(
                            title: "切换时长",
                            value: Binding(
                                get: { lighting.transitionSeconds },
                                set: { value in stageLighting { $0.transitionSeconds = value } }
                            ),
                            range: 0.0...2.0,
                            step: 0.05,
                            readout: String(format: "%.2fs", lighting.transitionSeconds),
                            titleWidth: 96,
                            titleFontSize: 12,
                            readoutWidth: 48,
                            readoutFontSize: 11.5,
                            onCommit: { flushLightingDraft() }
                        )
                        LightingSliderRow(
                            title: "切入闪烁时长",
                            value: Binding(
                                get: { lighting.urgentTransitionSeconds },
                                set: { value in stageLighting { $0.urgentTransitionSeconds = value } }
                            ),
                            range: 0.0...0.5,
                            step: 0.02,
                            readout: String(format: "%.2fs", lighting.urgentTransitionSeconds),
                            titleWidth: 96,
                            titleFontSize: 12,
                            readoutWidth: 48,
                            readoutFontSize: 11.5,
                            onCommit: { flushLightingDraft() }
                        )
                        HStack {
                            Text("缓动曲线")
                                .font(.system(size: 12))
                                .foregroundStyle(DeckPalette.textSecondary)
                                .frame(width: 96, alignment: .leading)
                            Picker("", selection: Binding(
                                get: { lighting.transitionCurve },
                                set: { value in mutateLighting { $0.transitionCurve = value } }
                            )) {
                                ForEach(TransitionCurve.allCases) { curve in
                                    Text(curve.title).tag(curve)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 240)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Optional MADE90 97-Key Matrix Status Light Mode

    private var keyMatrixSection: some View {
        Made90KeyMatrixSectionCard(
            isEnabled: Binding(
                get: { lighting.keyMatrixEnabled },
                set: { value in mutateLighting { $0.keyMatrixEnabled = value } }
            ),
            backgroundColorHex: lighting.keyMatrixBackgroundColor,
            boundKeyCount: store.surfaceSnapshot.keyColors.count,
            onSelectPresetHex: { hex in
                mutateLighting { $0.keyMatrixBackgroundColor = hex }
            },
            onPickCustomHex: { hex in
                stageLighting { $0.keyMatrixBackgroundColor = hex }
            }
        )
    }

    // MARK: - Session & Indicator State Colors

    private var keypadColorsSection: some View {
        let effective = lighting.effectiveKeyColors(overrides: preferences.colors)
        return StudioSectionCard(
            "状态颜色",
            icon: "square.grid.3x2.fill",
            trailing: {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        showKeyColors.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showKeyColors ? "收起" : "调整颜色")
                        Image(systemName: showKeyColors ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "与顶部灯带同步",
                    subtitle: "会话卡片和按键沿用灯带颜色。“状态未知”可单独设置。",
                    isOn: Binding(
                        get: { lighting.syncKeyColors },
                        set: { value in mutateLighting { $0.syncKeyColors = value } }
                    )
                )

                if !showKeyColors {
                    HStack(spacing: 8) {
                        ForEach([DeckState.working, .waitingInput, .finished, .error, .idle, .stale], id: \.rawValue) { state in
                            let hex = effective[state.rawValue] ?? state.hex
                            HStack(spacing: 5) {
                                StatusLEDOrb(hex: hex, size: 7, active: true, pulse: false)
                                    .frame(width: 10, height: 10)
                                Text(state.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(DeckPalette.textSecondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(DeckPalette.surfaceRecessed.opacity(0.8), in: Capsule())
                            .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
                        }
                        Spacer()
                    }
                } else {
                    StudioDivider()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 8) {
                        ForEach(DeckState.allCases, id: \.rawValue) { state in
                            let synced = lighting.syncKeyColors && AmbientStateKey.allCases.contains(where: { $0.deckState == state })
                            let hex = effective[state.rawValue] ?? state.hex
                            HStack(spacing: 8) {
                                ColorPicker("", selection: Binding(
                                    get: { Color(deckHex: hex) },
                                    set: { value in
                                        let hex = value.deckHex
                                        if synced, let key = AmbientStateKey.allCases.first(where: { $0.deckState == state }) {
                                            stageLighting { cfg in
                                                var r = cfg.rule(for: key)
                                                r.color = hex
                                                cfg.setRule(r, for: key)
                                            }
                                        } else {
                                            store.edit(.color(state, hex))
                                        }
                                    }
                                ), supportsOpacity: false)
                                .labelsHidden()

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(state.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(DeckPalette.textPrimary)
                                    Text("#\(hex)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(DeckPalette.textTertiary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(DeckPalette.surfaceRecessed.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))
                        }
                    }

                    HStack {
                        Spacer()
                        Button("恢复默认颜色") { store.edit(.resetColors) }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                }
            }
        }
    }

    private func mutateLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        lightingDraft.commit(transform)
    }

    private func stageLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        lightingDraft.stage(transform)
    }

    private func flushLightingDraft() {
        lightingDraft.flush()
    }

    private func triggerPreview(_ request: AmbientPreviewRequest) {
        lightingDraft.flush()
        if !preferences.ambientEnabled {
            store.edit(.ambientEnabled(true))
        }
        // Always animate immediately on the local optical preview stage
        localPreview.trigger(request, config: lighting)
        // Mirror to physical MADE90 hardware when enabled
        if preferences.nativeAmbient {
            store.previewAmbient(request)
        }
    }
}
