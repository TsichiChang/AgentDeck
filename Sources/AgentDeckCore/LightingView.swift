import CoreGraphics
import Made90Lighting
import SwiftUI

/// Local software preview model that mirrors `Made90AmbientEngine` for smooth, real-time
/// 201-LED previews even when no physical MADE90 keyboard is connected.
/// Drives its animation loop on an explicit timer outside SwiftUI `body` evaluation so
/// views read a pure `renderedOutput` snapshot without mutating state during layout/render.
@MainActor
final class LocalAmbientPreviewModel: ObservableObject {
    private var engine = Made90AmbientEngine()
    private let origin: Date
    private var currentActivity: AmbientActivity = .empty
    private var currentConfig: AmbientLightingConfig = .standard
    private var isVisible = false
    private var frameInterval: TimeInterval = 1.0 / 30.0
    private var activeTimerInterval: TimeInterval?
    nonisolated(unsafe) private var animationTimer: Timer?

    @Published private(set) var renderedOutput: Made90AmbientOutput = .releaseNative(state: nil)
    @Published private(set) var hasRendered = false
    @Published private(set) var isAnimating = false

    init(origin: Date = Date()) {
        self.origin = origin
    }

    deinit {
        animationTimer?.invalidate()
    }

    func configure(
        activity: AmbientActivity,
        config: AmbientLightingConfig,
        visible: Bool,
        frameInterval: TimeInterval
    ) {
        currentActivity = activity
        currentConfig = config
        isVisible = visible
        self.frameInterval = frameInterval

        let now = elapsedSeconds()
        engine.observe(activity, now: now)
        let output = engine.render(at: now, config: config)
        let nextAnimating = engine.needsAnimation(at: now, config: config)
        applyRendered(output: output, animating: nextAnimating)
        syncTimer()
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            stepNow()
        } else {
            stopTimer()
        }
    }

    func trigger(_ request: AmbientPreviewRequest, config: AmbientLightingConfig) {
        currentConfig = config
        let now = elapsedSeconds()
        engine.startPreview(request, at: now, config: config)
        let output = engine.render(at: now, config: config)
        let nextAnimating = engine.needsAnimation(at: now, config: config)
        applyRendered(output: output, animating: nextAnimating)
        syncTimer()
    }

    func stepNow(at date: Date = Date()) {
        let now = max(0, date.timeIntervalSince(origin))
        engine.observe(currentActivity, now: now)
        let output = engine.render(at: now, config: currentConfig)
        let nextAnimating = engine.needsAnimation(at: now, config: currentConfig)
        applyRendered(output: output, animating: nextAnimating)
        syncTimer()
    }

    var isPreviewActive: Bool { engine.isPreviewActive }
    var hasActiveTimer: Bool { animationTimer != nil }

    private func elapsedSeconds() -> Double {
        max(0, Date().timeIntervalSince(origin))
    }

    private func applyRendered(output: Made90AmbientOutput, animating: Bool) {
        if !hasRendered {
            hasRendered = true
        }
        if renderedOutput != output {
            renderedOutput = output
        }
        if isAnimating != animating {
            isAnimating = animating
        }
    }

    private func syncTimer() {
        guard isVisible && isAnimating else {
            stopTimer()
            return
        }
        if activeTimerInterval == frameInterval, animationTimer != nil {
            return
        }
        stopTimer()
        activeTimerInterval = frameInterval
        let timer = Timer(timeInterval: frameInterval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                self.stepNow()
            }
        }
        timer.tolerance = 0.004
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
        activeTimerInterval = nil
    }
}

/// Dedicated lighting studio tab focused on low cognitive load & tactile optical feedback.
struct LightingView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: DeckStore
    @StateObject private var localPreview = LocalAmbientPreviewModel()
    @State private var showFineTransition = false
    @State private var showKeyColors = false
    @State private var draftLighting: AmbientLightingConfig?
    @State private var lightingSaveTask: Task<Void, Never>?

    private var lighting: AmbientLightingConfig { draftLighting ?? store.preferences.lighting }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                opticalPreviewStage
                masterSection
                if store.preferences.ambientEnabled {
                    stateRulesSection
                    transitionSection
                }
                keyMatrixSection
                keypadColorsSection
            }
            .padding(20)
        }
        .onChange(of: store.preferences.lighting) { _, updated in
            if let draft = draftLighting, draft == updated {
                draftLighting = nil
            } else if lightingSaveTask == nil {
                draftLighting = nil
            }
        }
        .onDisappear {
            flushLightingDraft()
        }
    }

    // MARK: - Hero Optical Lightbar Stage & Visual Presets

    private var opticalPreviewStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Anodized Hardware Lightbar Stage
            VStack(alignment: .leading, spacing: 12) {
                AmbientLivePreviewHeader(
                    live: store.ambientLive,
                    localActive: store.preferences.ambientEnabled,
                    onDemo: { triggerPreview(.transitionDemo()) },
                    onReset: {
                        lightingSaveTask?.cancel()
                        lightingSaveTask = nil
                        draftLighting = nil
                        store.edit(.resetLighting)
                    },
                    canDemo: store.preferences.ambientEnabled
                )

                AmbientLightBarView(
                    live: store.ambientLive,
                    snapshot: store.surfaceSnapshot,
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

            // 3 Rich Scenario Preset Cards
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
        let isActive = store.preferences.ambientEnabled && lighting.matchesPreset(preset)
        return Button {
            applyPreset(preset)
        } label: {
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
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                        .fill(isActive ? DeckPalette.surfaceElevated : DeckPalette.surface)
                    RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                        .fill(DeckPalette.surfaceSheen(for: scheme, elevated: isActive))
                }
            )
            .overlay(
                Group {
                    if isActive {
                        RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.5)
                    } else {
                        SpecularRimBorder(cornerRadius: 12.5, lineWidth: 0.9, emphasis: 1.0)
                    }
                }
            )
            .shadow(color: DeckPalette.contactShadow(for: scheme).opacity(0.55), radius: 1, x: 0, y: 0.8)
            .shadow(
                color: isActive ? DeckPalette.accent.opacity(scheme == .dark ? 0.20 : 0.14) : DeckPalette.cardShadow(for: scheme),
                radius: isActive ? 8 : 4,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(TactilePadStyle())
    }

    private func applyPreset(_ preset: AmbientLightingConfig) {
        lightingSaveTask?.cancel()
        lightingSaveTask = nil
        draftLighting = nil
        store.edit(.applyLightingPreset(preset))
    }

    // MARK: - Master Control

    private var masterSection: some View {
        StudioSectionCard(
            "MADE90 顶部 201 颗灯带",
            subtitle: store.surfaceSnapshot.keyboardLightStatus == .waiting
                ? store.ambientMessage
                : "仅控制 MelGeek MADE90 键盘灯光，独立于 Mac 屏幕顶部灯带。",
            icon: "dial.medium.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "同步到键盘",
                    subtitle: lighting.lightBarSyncHint,
                    isOn: Binding(
                        get: { store.preferences.nativeAmbient },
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
                            get: { store.preferences.ambientEnabled },
                            set: { store.edit(.ambientEnabled($0)) }
                        )) {
                            Text("跟随会话状态").tag(true)
                            Text("关闭灯效").tag(false)
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }

                    if store.preferences.ambientEnabled {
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
                    AmbientStateRuleCard(
                        rank: rank + 1,
                        total: lighting.priorityOrder.count,
                        stateKey: key,
                        inactiveLabel: lighting.inactiveLightBarLabel,
                        rule: lighting.rule(for: key),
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
                HStack(spacing: 8) {
                    transitionPresetPill(index: 0, title: "立即", detail: "0s")
                    transitionPresetPill(index: 1, title: "轻快", detail: "0.35s")
                    transitionPresetPill(index: 2, title: "柔和", detail: "0.85s")
                    transitionPresetPill(index: 3, title: "极柔", detail: "1.40s")
                }

                if showFineTransition {
                    StudioDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        sliderRow(
                            title: "切换时长",
                            value: Binding(
                                get: { lighting.transitionSeconds },
                                set: { value in stageLighting { $0.transitionSeconds = value } }
                            ),
                            range: 0.0...2.0,
                            step: 0.05,
                            readout: String(format: "%.2fs", lighting.transitionSeconds)
                        )
                        sliderRow(
                            title: "切入闪烁时长",
                            value: Binding(
                                get: { lighting.urgentTransitionSeconds },
                                set: { value in stageLighting { $0.urgentTransitionSeconds = value } }
                            ),
                            range: 0.0...0.5,
                            step: 0.02,
                            readout: String(format: "%.2fs", lighting.urgentTransitionSeconds)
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

    private func transitionPresetPill(index: Int, title: String, detail: String) -> some View {
        let active = transitionPresetIndex == index
        return Button {
            applyTransitionPreset(index)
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
            .padding(.vertical, 8)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .fill(active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65))
                    if active {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                Group {
                    if active {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(DeckPalette.accent, lineWidth: 1.35)
                    } else {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(DeckPalette.border, lineWidth: 0.85)
                    }
                }
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
    }

    private var transitionPresetIndex: Int {
        if lighting.transitionCurve == .none || lighting.transitionSeconds < 0.05 { return 0 }
        if lighting.transitionSeconds < 0.6 { return 1 }
        if lighting.transitionSeconds < 1.15 { return 2 }
        return 3
    }

    private func applyTransitionPreset(_ idx: Int) {
        mutateLighting { cfg in
            switch idx {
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
                cfg.urgentTransitionSeconds = 0.25
                cfg.transitionCurve = .smootherstep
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
        let effective = lighting.effectiveKeyColors(overrides: store.preferences.colors)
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
                    // Compact live swatch strip showing all states at a glance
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

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, readout: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(DeckPalette.textSecondary)
                .frame(width: 96, alignment: .leading)
            Slider(value: value, in: range, step: step) { editing in
                if !editing { flushLightingDraft() }
            }
            Text(readout)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(DeckPalette.textPrimary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private func mutateLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        lightingSaveTask?.cancel()
        lightingSaveTask = nil
        var next = lighting
        transform(&next)
        let normalized = next.normalized()
        draftLighting = nil
        store.edit(.updateLighting(normalized))
    }

    private func stageLighting(_ transform: (inout AmbientLightingConfig) -> Void) {
        var next = lighting
        transform(&next)
        let normalized = next.normalized()
        draftLighting = normalized
        lightingSaveTask?.cancel()
        lightingSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            flushLightingDraft()
        }
    }

    private func flushLightingDraft() {
        lightingSaveTask?.cancel()
        lightingSaveTask = nil
        guard let pending = draftLighting else { return }
        draftLighting = nil
        if pending != store.preferences.lighting {
            store.edit(.updateLighting(pending))
        }
    }

    private func triggerPreview(_ request: AmbientPreviewRequest) {
        flushLightingDraft()
        if !store.preferences.ambientEnabled {
            store.edit(.ambientEnabled(true))
        }
        // Always animate immediately on the local optical preview stage
        localPreview.trigger(request, config: lighting)
        // Mirror to physical MADE90 hardware when enabled
        if store.preferences.nativeAmbient {
            store.previewAmbient(request)
        }
    }
}

/// Shared MADE90 97-key matrix status light card used by both `LightingView` and `SettingsWindowView`.
struct Made90KeyMatrixSectionCard: View {
    static let backgroundPresets: [(title: String, hex: String)] = [
        ("纯黑", "000000"),
        ("深灰", "0E1117"),
        ("深蓝", "0B1320"),
        ("暖灰", "171412")
    ]

    @Binding var isEnabled: Bool
    let backgroundColorHex: String
    let boundKeyCount: Int
    let onSelectPresetHex: (String) -> Void
    let onPickCustomHex: (String) -> Void

    var body: some View {
        StudioSectionCard(
            "按键背光",
            subtitle: "关闭按键背光控制或退出应用后，恢复原厂背光。",
            icon: "keyboard.fill",
            trailing: {
                QuietStatusLabel(
                    title: isEnabled ? "已绑定 \(boundKeyCount) 个按键" : "原厂背光",
                    dotColor: isEnabled ? DeckPalette.signalGreen : DeckPalette.textTertiary.opacity(0.45),
                    textColor: DeckPalette.textSecondary
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(DeckPalette.surfaceRecessed, in: Capsule())
                .overlay(Capsule().strokeBorder(DeckPalette.border, lineWidth: 0.75))
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StudioToggleRow(
                    title: "用按键显示状态",
                    subtitle: "已绑定的按键显示对应状态，其余按键使用下方底色。",
                    isOn: $isEnabled
                )

                StudioDivider()

                HStack(spacing: 10) {
                    Text("其他按键底色")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeckPalette.textSecondary)

                    ForEach(Self.backgroundPresets, id: \.hex) { preset in
                        let active = backgroundColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                        Button {
                            onSelectPresetHex(preset.hex)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color(deckHex: preset.hex))
                                    .frame(width: 8, height: 8)
                                    .overlay(Circle().strokeBorder(DeckPalette.borderStrong, lineWidth: 0.75))
                                Text(preset.title)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5)
                            .background(
                                active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(active ? DeckPalette.accent : DeckPalette.border, lineWidth: active ? 1.2 : 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    ColorPicker("", selection: Binding(
                        get: { Color(deckHex: backgroundColorHex) },
                        set: { value in onPickCustomHex(value.deckHex) }
                    ), supportsOpacity: false)
                    .labelsHidden()

                    Text("#\(backgroundColorHex)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
            }
        }
    }
}

// MARK: - Studio Per-State Rule Card

private struct AmbientStateRuleCard: View {
    @Environment(\.colorScheme) private var scheme
    let rank: Int
    let total: Int
    let stateKey: AmbientStateKey
    let inactiveLabel: String
    let rule: AmbientStateRule
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onChange: (AmbientStateRule) -> Void
    let onStageChange: (AmbientStateRule) -> Void
    let onCommitChange: () -> Void
    let onPreview: () -> Void
    @State private var expanded = false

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

    private var accentBarColor: Color {
        if rule.style == .releaseNative || !rule.enabled {
            return DeckPalette.textTertiary.opacity(0.35)
        }
        let (r, g, b) = Color.deckRGBComponents(rule.color)
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if lum > 0.82 && scheme == .light {
            return Color(red: 0.65, green: 0.71, blue: 0.80)
        }
        return Color(deckHex: rule.color)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // Left Vertical LED Accent Bar with micro glow
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(accentBarColor)
                    .frame(width: 3, height: 28)
                    .shadow(color: rule.enabled && rule.style != .releaseNative ? accentBarColor.opacity(0.45) : .clear, radius: 3, x: 0, y: 0)

                // Rank & Reorder controls
                HStack(spacing: 4) {
                    Text("\(rank)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .frame(width: 20, height: 20)
                        .background(DeckPalette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(DeckPalette.border, lineWidth: 0.75))

                    VStack(spacing: 2) {
                        Button(action: onMoveUp) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(rank == 1 ? DeckPalette.textTertiary.opacity(0.35) : DeckPalette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(rank == 1)

                        Button(action: onMoveDown) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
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

                VStack(alignment: .leading, spacing: 1) {
                    Text(stateKey.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(1)
                    if rule.style != .releaseNative {
                        Text("#\(rule.color)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(DeckPalette.textTertiary)
                    }
                }
                .frame(width: 118, alignment: .leading)

                if rule.style != .releaseNative {
                    ColorPicker("", selection: Binding(
                        get: { Color(deckHex: rule.color) },
                        set: { var next = rule; next.color = $0.deckHex; onStageChange(next) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 30)
                } else {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .frame(width: 30)
                }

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
                    ForEach(AmbientMotionStyle.options(for: stateKey)) { style in
                        Text(style == .releaseNative ? inactiveLabel : style.title).tag(style)
                    }
                }
                .labelsHidden()
                .frame(width: 128)

                quickControl

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button(action: onPreview) {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9))
                            Text("预览")
                        }
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(!rule.enabled)

                    if rule.enabled && rule.style != .releaseNative {
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                expanded.toggle()
                            }
                        } label: {
                            Image(systemName: expanded ? "chevron.up" : "slider.horizontal.3")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(expanded ? DeckPalette.accent : DeckPalette.textSecondary)
                                .frame(width: 26, height: 26)
                                .background(
                                    expanded ? DeckPalette.accentSoft : DeckPalette.surface,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(expanded ? DeckPalette.accent.opacity(0.4) : DeckPalette.border, lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("调整灯效参数")
                    }
                }
            }

            if expanded && rule.enabled && rule.style != .releaseNative {
                StudioDivider()
                fineControls
                    .padding(.leading, 14)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .opacity(rule.enabled ? 1.0 : 0.56)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.72 : 0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var quickControl: some View {
        if !rule.enabled || rule.style == .steady || rule.style == .releaseNative {
            EmptyView()
        } else if rule.style == .flash {
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    Button {
                        if rule.flashCount > 1 {
                            var next = rule; next.flashCount -= 1; onChange(next)
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(rule.flashCount <= 1)

                    Text("\(rule.flashCount) 次")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .frame(minWidth: 34)

                    Button {
                        if rule.flashCount < 10 {
                            var next = rule; next.flashCount += 1; onChange(next)
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(rule.flashCount >= 10)
                }
                .padding(.horizontal, 2)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))

                Text(String(format: "%.2fs / %.2fs", rule.flashOnSeconds, rule.flashGapSeconds))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
            }
        } else {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    speedPill(tag: 0, label: "慢")
                    speedPill(tag: 1, label: "中")
                    speedPill(tag: 2, label: "快")
                }
                .padding(2)
                .background(DeckPalette.surface, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.75))

                Text(String(format: "%.1fs", rule.periodSeconds))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DeckPalette.textTertiary)
                    .frame(width: 30, alignment: .trailing)
            }
        }
    }

    private func speedPill(tag: Int, label: String) -> some View {
        let active = activeSpeedTag == tag
        return Button {
            var next = rule
            let p = speedPresets
            next.periodSeconds = tag == 0 ? p.slow : tag == 1 ? p.medium : p.fast
            onChange(next)
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                .frame(width: 28, height: 20)
                .background(
                    active ? DeckPalette.surfaceElevated : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                )
                .shadow(color: active ? Color.black.opacity(scheme == .dark ? 0.25 : 0.08) : .clear, radius: 1, x: 0, y: 0.5)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var fineControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rule.style.usesPeriod {
                fineSlider(
                    title: "完整周期",
                    value: Binding(
                        get: { rule.periodSeconds },
                        set: { var next = rule; next.periodSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.4...6.0,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.periodSeconds)
                )
            }
            if rule.style == .flash {
                fineSlider(
                    title: "亮灯时长",
                    value: Binding(
                        get: { rule.flashOnSeconds },
                        set: { var next = rule; next.flashOnSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.10...1.50,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.flashOnSeconds)
                )
                fineSlider(
                    title: "灭灯间隔",
                    value: Binding(
                        get: { rule.flashGapSeconds },
                        set: { var next = rule; next.flashGapSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.10...1.00,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.flashGapSeconds)
                )
            }
            if rule.style.usesPeriod {
                fineSlider(
                    title: "最低亮度",
                    value: Binding(
                        get: { rule.minBrightness },
                        set: { var next = rule; next.minBrightness = $0; onStageChange(next) }
                    ),
                    range: 0.05...0.70,
                    step: 0.05,
                    readout: "\(Int((rule.minBrightness * 100).rounded()))%"
                )
            }
            fineSlider(
                title: rule.style == .steady ? "常亮亮度" : "最高亮度",
                value: Binding(
                    get: { rule.maxBrightness },
                    set: { var next = rule; next.maxBrightness = $0; onStageChange(next) }
                ),
                range: 0.20...1.00,
                step: 0.05,
                readout: "\(Int((rule.maxBrightness * 100).rounded()))%"
            )
        }
    }

    private func fineSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, readout: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(DeckPalette.textSecondary)
                .frame(width: 72, alignment: .leading)
            Slider(value: value, in: range, step: step) { editing in
                if !editing { onCommitChange() }
            }
            Text(readout)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(DeckPalette.textPrimary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: - Hardware-Synchronized + Live Software-Simulated 201-LED Preview Strip

private struct AmbientLivePreviewHeader: View {
    @ObservedObject var live: AmbientLiveState
    let localActive: Bool
    let onDemo: () -> Void
    let onReset: () -> Void
    let canDemo: Bool

    private var mirrorsKeyboard: Bool { live.hardwareActive && live.hasHardwareFrame }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                StatusLEDOrb(
                    hex: mirrorsKeyboard ? "22C55E" : (localActive ? "4C8DFF" : "9BA2AD"),
                    size: 7.5,
                    active: mirrorsKeyboard || localActive,
                    pulse: mirrorsKeyboard
                )
                .frame(width: 12, height: 12)

                Text("MADE90 灯带")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)

                Text(mirrorsKeyboard ? live.label : (localActive ? "本地预览" : "已关闭"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }

            Spacer()

            Button(action: onDemo) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("预览过渡")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10.5)
                .padding(.vertical, 5.5)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(DeckPalette.accent.opacity(canDemo ? 1.0 : 0.35))
                        if canDemo {
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.18), Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(canDemo ? 0.28 : 0.10), lineWidth: 0.8)
                )
            }
            .buttonStyle(TactilePadStyle(scale: 0.96))
            .disabled(!canDemo)
            .help("演示状态间的过渡。同步开启时，键盘灯带也会变化。")

            Button(action: onReset) {
                Text("重置灯光")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                    )
            }
            .buttonStyle(TactilePadStyle(scale: 0.96))
        }
    }
}

/// Renders the exact 201-LED (3 rows: 68 + 65 + 68) optical diffuser lightbar.
/// Observes only low-frequency `AmbientLiveState` status at the shell level and delegates
/// 25 Hz RGB updates to a dedicated child canvas, avoiding eager local simulator allocation
/// when hardware mirroring or an injected `localPreview` is already active.
struct AmbientLightBarView: View {
    @Environment(\.deckWindowVisible) private var windowVisible
    @ObservedObject var live: AmbientLiveState
    let snapshot: DeckSurfaceSnapshot
    var lightingOverride: AmbientLightingConfig? = nil
    var localPreview: LocalAmbientPreviewModel? = nil
    var height: CGFloat = 22
    var showFallbackLabel: Bool = false
    var showBezel: Bool = true
    var ambientGlow: Bool = false

    private var cornerRadius: CGFloat {
        height > 20 ? 9 : (height > 12 ? 6.5 : 5)
    }

    private var frameInterval: Double {
        height > 20 ? (1.0 / 30.0) : (1.0 / 20.0)
    }

    var body: some View {
        let ambientEnabled = snapshot.ambientEnabled
        let fallbackHex = snapshot.macroColorHex
        let config = lightingOverride ?? snapshot.lighting
        let activity = snapshot.ambientActivity

        Group {
            if live.hasHardwareFrame {
                HardwareAmbientLightBarCanvas(
                    frame: live.frame,
                    fallbackLabel: config.inactiveLightBarLabel,
                    height: height,
                    cornerRadius: cornerRadius,
                    showFallbackLabel: showFallbackLabel,
                    showBezel: showBezel,
                    ambientGlow: ambientGlow
                )
            } else if !windowVisible, ambientEnabled, let fallbackHex {
                AmbientLightBarOpticalCanvas(
                    rgb: AmbientLightBarOpticalCanvas.solidRGB(fallbackHex),
                    overlayLabel: nil,
                    height: height,
                    cornerRadius: cornerRadius,
                    showFallbackLabel: showFallbackLabel,
                    showBezel: showBezel,
                    ambientGlow: ambientGlow
                )
            } else if ambientEnabled {
                if let localPreview {
                    LocalSimulatedLightBarView(
                        simulator: localPreview,
                        activity: activity,
                        config: config,
                        fallbackHex: fallbackHex,
                        windowVisible: windowVisible,
                        frameInterval: frameInterval,
                        height: height,
                        cornerRadius: cornerRadius,
                        showFallbackLabel: showFallbackLabel,
                        showBezel: showBezel,
                        ambientGlow: ambientGlow
                    )
                } else {
                    OwnedLocalSimulatedLightBarView(
                        activity: activity,
                        config: config,
                        fallbackHex: fallbackHex,
                        windowVisible: windowVisible,
                        frameInterval: frameInterval,
                        height: height,
                        cornerRadius: cornerRadius,
                        showFallbackLabel: showFallbackLabel,
                        showBezel: showBezel,
                        ambientGlow: ambientGlow
                    )
                }
            } else {
                AmbientLightBarNativeFallback(
                    label: config.inactiveLightBarLabel,
                    height: height,
                    cornerRadius: cornerRadius,
                    showFallbackLabel: showFallbackLabel,
                    showBezel: showBezel
                )
            }
        }
        .accessibilityLabel("灯带状态 \(live.label)")
    }
}

private struct HardwareAmbientLightBarCanvas: View {
    @ObservedObject var frame: AmbientLiveFrameState
    let fallbackLabel: String
    let height: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool
    let ambientGlow: Bool

    var body: some View {
        if let rgb = frame.rgb, rgb.count == Made90Geometry.ambientLampCount * 3 {
            AmbientLightBarOpticalCanvas(
                rgb: rgb,
                overlayLabel: nil,
                height: height,
                cornerRadius: cornerRadius,
                showFallbackLabel: showFallbackLabel,
                showBezel: showBezel,
                ambientGlow: ambientGlow
            )
        } else {
            AmbientLightBarNativeFallback(
                label: fallbackLabel,
                height: height,
                cornerRadius: cornerRadius,
                showFallbackLabel: showFallbackLabel,
                showBezel: showBezel
            )
        }
    }
}

/// Only instantiated when software preview is active without an injected `localPreview`.
private struct OwnedLocalSimulatedLightBarView: View {
    @StateObject private var simulator = LocalAmbientPreviewModel()
    let activity: AmbientActivity
    let config: AmbientLightingConfig
    let fallbackHex: String?
    let windowVisible: Bool
    let frameInterval: Double
    let height: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool
    let ambientGlow: Bool

    var body: some View {
        LocalSimulatedLightBarView(
            simulator: simulator,
            activity: activity,
            config: config,
            fallbackHex: fallbackHex,
            windowVisible: windowVisible,
            frameInterval: frameInterval,
            height: height,
            cornerRadius: cornerRadius,
            showFallbackLabel: showFallbackLabel,
            showBezel: showBezel,
            ambientGlow: ambientGlow
        )
    }
}

private struct LocalSimulatedLightBarView: View {
    @ObservedObject var simulator: LocalAmbientPreviewModel
    let activity: AmbientActivity
    let config: AmbientLightingConfig
    let fallbackHex: String?
    let windowVisible: Bool
    let frameInterval: Double
    let height: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool
    let ambientGlow: Bool

    var body: some View {
        Group {
            if !simulator.hasRendered {
                if let fallbackHex {
                    AmbientLightBarOpticalCanvas(
                        rgb: AmbientLightBarOpticalCanvas.solidRGB(fallbackHex),
                        overlayLabel: nil,
                        height: height,
                        cornerRadius: cornerRadius,
                        showFallbackLabel: showFallbackLabel,
                        showBezel: showBezel,
                        ambientGlow: ambientGlow
                    )
                } else {
                    AmbientLightBarNativeFallback(
                        label: config.inactiveLightBarLabel,
                        height: height,
                        cornerRadius: cornerRadius,
                        showFallbackLabel: showFallbackLabel,
                        showBezel: showBezel
                    )
                }
            } else {
                switch simulator.renderedOutput {
                case .frame(_, _, let rgb):
                    if !simulator.isAnimating, AmbientLightBarOpticalCanvas.isNearlyBlack(rgb), let fallbackHex {
                        AmbientLightBarOpticalCanvas(
                            rgb: AmbientLightBarOpticalCanvas.solidRGB(fallbackHex),
                            overlayLabel: nil,
                            height: height,
                            cornerRadius: cornerRadius,
                            showFallbackLabel: showFallbackLabel,
                            showBezel: showBezel,
                            ambientGlow: ambientGlow
                        )
                    } else {
                        AmbientLightBarOpticalCanvas(
                            rgb: rgb,
                            overlayLabel: nil,
                            height: height,
                            cornerRadius: cornerRadius,
                            showFallbackLabel: showFallbackLabel,
                            showBezel: showBezel,
                            ambientGlow: ambientGlow
                        )
                    }
                case .releaseNative:
                    AmbientLightBarNativeFallback(
                        label: config.inactiveLightBarLabel,
                        height: height,
                        cornerRadius: cornerRadius,
                        showFallbackLabel: showFallbackLabel,
                        showBezel: showBezel
                    )
                }
            }
        }
        .onAppear {
            simulator.configure(
                activity: activity,
                config: config,
                visible: windowVisible,
                frameInterval: frameInterval
            )
        }
        .onChange(of: activity) { _, nextActivity in
            simulator.configure(
                activity: nextActivity,
                config: config,
                visible: windowVisible,
                frameInterval: frameInterval
            )
        }
        .onChange(of: config) { _, nextConfig in
            simulator.configure(
                activity: activity,
                config: nextConfig,
                visible: windowVisible,
                frameInterval: frameInterval
            )
        }
        .onChange(of: windowVisible) { _, visible in
            simulator.setVisible(visible)
        }
        .onDisappear {
            simulator.setVisible(false)
        }
    }
}

private struct AmbientLightBarOpticalCanvas: View {
    let rgb: [UInt8]
    let overlayLabel: String?
    let height: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool
    let ambientGlow: Bool

    var body: some View {
        let uniform = Self.uniformColor(rgb)
        let bloomColor = uniform ?? Self.averageColor(rgb)
        let inner = ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(red: 0.05, green: 0.06, blue: 0.09))

            // Fast path: uniform modes (breath / steady / flash / solid) fill a single shape;
            // spatial modes (pingPong / flowRight / hardware per-LED) upload a 68x3 RGBA texture
            // rendered via GPU bilinear interpolation (zero offscreen blur & 1 draw call).
            if let uniform {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(uniform)
            } else if let image = Self.makeOpticalImage(rgb: rgb) {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .interpolation(.medium)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }

            // Frosted acrylic specular sheen across top edge
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color.white.opacity(0.06),
                            Color.clear,
                            Color.black.opacity(0.22)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.30), Color.white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )

            if let overlayLabel, showFallbackLabel {
                Text(overlayLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(height: height)
        .shadow(
            color: ambientGlow ? bloomColor.opacity(height > 18 ? 0.42 : 0.34) : .clear,
            radius: height > 18 ? 14 : 6,
            x: 0,
            y: height > 18 ? 4 : 2
        )

        Group {
            if showBezel {
                inner
                    .padding(3)
                    .background(DeckPalette.hardwareStage, in: RoundedRectangle(cornerRadius: cornerRadius + 3, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius + 3, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.black.opacity(0.40), Color.white.opacity(0.14)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
            } else {
                inner
            }
        }
    }

    static func solidRGB(_ hex: String) -> [UInt8] {
        (try? Made90AmbientFrame.solid(hex: hex).rgbBytes)
            ?? Made90AmbientFrame.solid(Made90Color(r: 0x51, g: 0x56, b: 0x5F)).rgbBytes
    }

    private static let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func isNearlyBlack(_ rgb: [UInt8]) -> Bool {
        guard !rgb.isEmpty else { return true }
        var maxChannel: UInt8 = 0
        for byte in rgb {
            if byte > maxChannel { maxChannel = byte }
            if maxChannel >= 18 { return false }
        }
        return true
    }

    private static func uniformColor(_ rgb: [UInt8]) -> Color? {
        guard rgb.count >= 3 else { return nil }
        let r = rgb[0], g = rgb[1], b = rgb[2]
        var i = 3
        while i + 2 < rgb.count {
            if rgb[i] != r || rgb[i + 1] != g || rgb[i + 2] != b { return nil }
            i += 3
        }
        return Color(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0)
    }

    private static func averageColor(_ rgb: [UInt8]) -> Color {
        guard rgb.count >= 3 else { return .clear }
        let count = rgb.count / 3
        var rSum = 0, gSum = 0, bSum = 0
        var idx = 0
        while idx + 2 < rgb.count {
            rSum += Int(rgb[idx])
            gSum += Int(rgb[idx + 1])
            bSum += Int(rgb[idx + 2])
            idx += 3
        }
        return Color(
            red: Double(rSum) / (Double(count) * 255.0),
            green: Double(gSum) / (Double(count) * 255.0),
            blue: Double(bSum) / (Double(count) * 255.0)
        )
    }

    private static func makeOpticalImage(rgb: [UInt8]) -> CGImage? {
        guard rgb.count == Made90Geometry.ambientLampCount * 3 else { return nil }
        let cols = 68, rows = 3
        var data = Data(count: cols * rows * 4)
        data.withUnsafeMutableBytes { raw in
            guard let pixels = raw.bindMemory(to: UInt8.self).baseAddress else { return }

            @inline(__always)
            func writePixel(row: Int, col: Int, r: UInt8, g: UInt8, b: UInt8) {
                let dst = (row * cols + col) * 4
                pixels[dst] = r
                pixels[dst + 1] = g
                pixels[dst + 2] = b
                pixels[dst + 3] = 255
            }

            // Row 0: 68 LEDs (0..<68)
            for col in 0..<68 {
                let src = col * 3
                writePixel(row: 0, col: col, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }

            // Row 1: col 0 (index 68), bridged cols 1...3, cols 4..<68 (indices 69..<133)
            let bL = 68 * 3
            let bR = 69 * 3
            writePixel(row: 1, col: 0, r: rgb[bL], g: rgb[bL + 1], b: rgb[bL + 2])
            for col in 1...3 {
                let t = Double(col) / 4.0
                let r = UInt8((Double(rgb[bL]) * (1 - t) + Double(rgb[bR]) * t).rounded())
                let g = UInt8((Double(rgb[bL + 1]) * (1 - t) + Double(rgb[bR + 1]) * t).rounded())
                let b = UInt8((Double(rgb[bL + 2]) * (1 - t) + Double(rgb[bR + 2]) * t).rounded())
                writePixel(row: 1, col: col, r: r, g: g, b: b)
            }
            for i in 1..<65 {
                let src = (68 + i) * 3
                writePixel(row: 1, col: i + 3, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }

            // Row 2: 68 LEDs (133..<201)
            for col in 0..<68 {
                let src = (133 + col) * 3
                writePixel(row: 2, col: col, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }
        }

        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        return CGImage(
            width: cols,
            height: rows,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: cols * 4,
            space: srgbColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

private struct AmbientLightBarNativeFallback: View {
    let label: String
    let height: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool

    var body: some View {
        let inner = ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.11, green: 0.13, blue: 0.18),
                            Color(red: 0.08, green: 0.10, blue: 0.14)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            if showFallbackLabel {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 11))
                    Text(label)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .frame(height: height)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
        )

        Group {
            if showBezel {
                inner
                    .padding(3.5)
                    .background(DeckPalette.hardwareStage, in: RoundedRectangle(cornerRadius: cornerRadius + 3.5, style: .continuous))
            } else {
                inner
            }
        }
    }
}
