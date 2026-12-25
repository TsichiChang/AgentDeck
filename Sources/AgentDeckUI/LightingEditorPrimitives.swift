import AgentDeckDomain
import AgentDeckRuntime
import Combine
import SwiftUI

// MARK: - Debounced Preference Draft State Machine

/// Reusable debounced draft-editing & persistence state machine for preference editors
/// (sliders, color pickers, and text fields).
///
/// Built strictly on `Combine`/`ObservableObject` (no `@Observable` macros) so it stays
/// CLT-safe under Swift 6.
///
/// Guarantees:
/// - Rapid edits via `stage(_:)` coalesce into a single `onCommit` after `debounceInterval`.
/// - External store updates via `syncExternal(_:)` never clobber an active user edit, while
///   still tracking the latest committed baseline so a subsequent edit or flush stays accurate.
/// - `flush()` cancels any pending debounce task and persists immediately (e.g. on `onDisappear`
///   or slider drag completion), with idempotent no-op behavior if already clean.
/// - `deinit` cancels any in-flight debounce task without firing `onCommit` (task captures `weak self`).
@MainActor
public final class DebouncedPreferenceDraft<Value: Equatable>: ObservableObject {
    @Published public private(set) var value: Value
    @Published public private(set) var isDirty: Bool = false

    public let debounceInterval: Duration
    public var onCommit: (Value) -> Void

    private var baseline: Value
    private let normalize: (Value) -> Value
    nonisolated(unsafe) private var saveTask: Task<Void, Never>?

    /// `true` while a debounced save task is currently scheduled.
    public var hasPendingSave: Bool { saveTask != nil }

    public init(
        initialValue: Value,
        debounceInterval: Duration = .milliseconds(220),
        normalize: @escaping (Value) -> Value = { $0 },
        onCommit: @escaping (Value) -> Void
    ) {
        let initial = normalize(initialValue)
        self.value = initial
        self.baseline = initial
        self.debounceInterval = debounceInterval
        self.normalize = normalize
        self.onCommit = onCommit
    }

    deinit {
        saveTask?.cancel()
    }

    /// Stages a new draft value and schedules (or resets) the debounced commit timer.
    /// Staging back to the committed baseline cancels any pending save and clears `isDirty`.
    public func stage(_ next: Value) {
        let normalized = normalize(next)
        if normalized == baseline {
            cancelPendingSave()
            if value != normalized {
                value = normalized
            }
            if isDirty {
                isDirty = false
            }
            return
        }
        guard normalized != value || saveTask == nil else { return }
        if value != normalized {
            value = normalized
        }
        if !isDirty {
            isDirty = true
        }
        scheduleSave()
    }

    /// Stages an in-place mutation of the current draft value.
    public func stage(_ mutate: (inout Value) -> Void) {
        var next = value
        mutate(&next)
        stage(next)
    }

    /// Cancels any pending debounced save and immediately commits `next` if it differs from baseline.
    public func commit(_ next: Value) {
        cancelPendingSave()
        let normalized = normalize(next)
        if value != normalized {
            value = normalized
        }
        if isDirty {
            isDirty = false
        }
        guard normalized != baseline else { return }
        baseline = normalized
        onCommit(normalized)
    }

    /// Applies an immediate mutation on top of the current draft value and commits it at once.
    public func commit(_ mutate: (inout Value) -> Void) {
        var next = value
        mutate(&next)
        commit(next)
    }

    /// Synchronously flushes any dirty draft to `onCommit` and cancels the pending debounce timer.
    /// Returns `true` if a commit was dispatched, `false` if the draft already matched baseline.
    @discardableResult
    public func flush() -> Bool {
        cancelPendingSave()
        guard value != baseline else {
            if isDirty {
                isDirty = false
            }
            return false
        }
        let committed = value
        baseline = committed
        if isDirty {
            isDirty = false
        }
        onCommit(committed)
        return true
    }

    /// Cancels any pending save and reverts the draft to the last committed baseline.
    public func discard() {
        cancelPendingSave()
        if value != baseline {
            value = baseline
        }
        if isDirty {
            isDirty = false
        }
    }

    /// Cancels any pending save and unconditionally resets both draft and baseline to `external`
    /// (used after explicit actions like applying a preset or clicking Reset).
    public func reset(to external: Value) {
        cancelPendingSave()
        let normalized = normalize(external)
        baseline = normalized
        if value != normalized {
            value = normalized
        }
        if isDirty {
            isDirty = false
        }
    }

    /// Reconciles an external store update without clobbering active user edits.
    /// - If idle (`!isDirty && !hasPendingSave`), adopts `external` immediately.
    /// - If editing and `external` already equals the staged `value`, clears the pending save and dirty state.
    /// - If editing and `external` differs, preserves the active draft and pending save while advancing
    ///   `baseline` so flushing still persists the user's edit over the external value.
    public func syncExternal(_ external: Value) {
        let normalized = normalize(external)
        if !isDirty && saveTask == nil {
            baseline = normalized
            if value != normalized {
                value = normalized
            }
            return
        }
        if normalized == value {
            cancelPendingSave()
            baseline = normalized
            if isDirty {
                isDirty = false
            }
            return
        }
        baseline = normalized
    }

    /// Creates a SwiftUI `Binding` to a field of `value` that stages edits via the debounce timer.
    public func stagedBinding<Field>(
        _ keyPath: WritableKeyPath<Value, Field>
    ) -> Binding<Field> {
        Binding(
            get: { self.value[keyPath: keyPath] },
            set: { newField in
                self.stage { $0[keyPath: keyPath] = newField }
            }
        )
    }

    /// Creates a SwiftUI `Binding` to a field of `value` that commits edits immediately.
    public func committedBinding<Field>(
        _ keyPath: WritableKeyPath<Value, Field>
    ) -> Binding<Field> {
        Binding(
            get: { self.value[keyPath: keyPath] },
            set: { newField in
                self.commit { $0[keyPath: keyPath] = newField }
            }
        )
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = debounceInterval
        saveTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            self.flush()
        }
    }

    private func cancelPendingSave() {
        saveTask?.cancel()
        saveTask = nil
    }
}

// MARK: - Canonical Lighting Transition Presets

/// Unified transition timing & easing presets shared by MADE90 (`LightingView`) and
/// Mac Menu Bar Light Strip (`SettingsMenuBarLightPane`).
///
/// Resolves the former `0.25s` vs `0.26s` `urgentTransitionSeconds` drift on `.extraSoft`:
/// `0.26s` is canonical because it aligns to the `0.02s` fine-tuning slider step grid
/// (`0.00`, `0.10`, `0.18` matching `AmbientLightingConfig.standard`, `0.26`).
public enum LightingTransitionPreset: String, CaseIterable, Identifiable, Sendable, Equatable {
    case instant
    case brisk
    case soft
    case extraSoft

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .instant: "立即"
        case .brisk: "轻快"
        case .soft: "柔和"
        case .extraSoft: "极柔"
        }
    }

    public var detail: String {
        switch self {
        case .instant: "0s"
        case .brisk: "0.35s"
        case .soft: "0.85s"
        case .extraSoft: "1.40s"
        }
    }

    public var transitionSeconds: Double {
        switch self {
        case .instant: 0.0
        case .brisk: 0.35
        case .soft: 0.85
        case .extraSoft: 1.40
        }
    }

    public var urgentTransitionSeconds: Double {
        switch self {
        case .instant: 0.0
        case .brisk: 0.10
        case .soft: 0.18
        case .extraSoft: 0.26
        }
    }

    public var transitionCurve: TransitionCurve {
        switch self {
        case .instant: .none
        case .brisk: .smoothstep
        case .soft: .smootherstep
        case .extraSoft: .smootherstep
        }
    }

    public func apply(to config: inout AmbientLightingConfig) {
        config.transitionSeconds = transitionSeconds
        config.urgentTransitionSeconds = urgentTransitionSeconds
        config.transitionCurve = transitionCurve
    }

    public func applying(to config: AmbientLightingConfig) -> AmbientLightingConfig {
        var next = config
        apply(to: &next)
        return next.normalized()
    }

    public func matchesExactly(_ config: AmbientLightingConfig) -> Bool {
        let normalized = config.normalized()
        return abs(normalized.transitionSeconds - transitionSeconds) < 0.001
            && abs(normalized.urgentTransitionSeconds - urgentTransitionSeconds) < 0.001
            && normalized.transitionCurve == transitionCurve
    }

    /// Maps any lighting config (including custom fine-tuned durations or scenario presets)
    /// to its active pill bucket.
    public static func matching(_ config: AmbientLightingConfig) -> LightingTransitionPreset {
        if config.transitionCurve == .none || config.transitionSeconds < 0.05 {
            return .instant
        }
        if config.transitionSeconds < 0.6 {
            return .brisk
        }
        if config.transitionSeconds < 1.15 {
            return .soft
        }
        return .extraSoft
    }
}

// MARK: - Canonical Ambient Speed Presets

/// Unified animation speed quantization and labels shared across MADE90 and Mac Menu Bar
/// lighting rule editors.
public enum AmbientSpeedPreset: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case slow = 0
    case medium = 1
    case fast = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .slow: "慢"
        case .medium: "中"
        case .fast: "快"
        }
    }

    public func periodSeconds(for style: AmbientMotionStyle) -> Double {
        switch style {
        case .pingPong, .flowRight:
            switch self {
            case .slow: 4.6
            case .medium: 3.4
            case .fast: 1.8
            }
        default:
            switch self {
            case .slow: 4.4
            case .medium: 2.2
            case .fast: 0.95
            }
        }
    }

    public func apply(to rule: inout AmbientStateRule) {
        rule.periodSeconds = periodSeconds(for: rule.style)
    }

    public func applying(to rule: AmbientStateRule) -> AmbientStateRule {
        var next = rule
        apply(to: &next)
        return next
    }

    /// Clamps a rule's period into the smooth sweep window when switching into spatial styles.
    public static func adjustedPeriod(_ periodSeconds: Double, for style: AmbientMotionStyle) -> Double {
        if style == .pingPong || style == .flowRight {
            return max(1.4, min(5.0, periodSeconds))
        }
        return periodSeconds
    }

    /// Quantizes `periodSeconds` to the nearest preset for `style` (ties favor faster presets).
    public static func matching(periodSeconds: Double, style: AmbientMotionStyle) -> AmbientSpeedPreset {
        let dSlow = abs(periodSeconds - AmbientSpeedPreset.slow.periodSeconds(for: style))
        let dMed = abs(periodSeconds - AmbientSpeedPreset.medium.periodSeconds(for: style))
        let dFast = abs(periodSeconds - AmbientSpeedPreset.fast.periodSeconds(for: style))
        let epsilon = 1e-9
        if dFast <= dMed + epsilon && dFast <= dSlow + epsilon { return .fast }
        if dMed <= dSlow + epsilon { return .medium }
        return .slow
    }

    public static func matching(rule: AmbientStateRule) -> AmbientSpeedPreset {
        matching(periodSeconds: rule.periodSeconds, style: rule.style)
    }
}

// MARK: - Shared Transition Preset Picker

struct LightingTransitionPresetPicker: View {
    enum Style: Equatable, Sendable {
        case studio
        case compact
    }

    @Environment(\.colorScheme) private var scheme
    let selected: LightingTransitionPreset
    var style: Style = .studio
    let onSelect: (LightingTransitionPreset) -> Void

    private var cornerRadius: CGFloat { style == .studio ? 9.5 : 9 }
    private var verticalPadding: CGFloat { style == .studio ? 8 : 7.5 }
    private var inactiveBorderWidth: CGFloat { style == .studio ? 0.85 : 0.8 }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(LightingTransitionPreset.allCases) { preset in
                pill(for: preset)
            }
        }
    }

    private func pill(for preset: LightingTransitionPreset) -> some View {
        let active = selected == preset
        return Button {
            onSelect(preset)
        } label: {
            VStack(spacing: 2) {
                Text(preset.title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                Text(preset.detail)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(active ? DeckPalette.textSecondary : DeckPalette.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, verticalPadding)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(active ? DeckPalette.surfaceElevated : DeckPalette.surfaceRecessed.opacity(0.65))
                    if active && style == .studio {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(DeckPalette.surfaceSheen(for: scheme, elevated: true))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        active ? DeckPalette.accent : DeckPalette.border,
                        lineWidth: active ? 1.35 : inactiveBorderWidth
                    )
            )
        }
        .buttonStyle(TactilePadStyle(scale: 0.98))
    }
}

// MARK: - Shared Lighting Slider Row

struct LightingSliderRow: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let readout: String
    var titleWidth: CGFloat = 72
    var titleFontSize: CGFloat = 11.5
    var readoutWidth: CGFloat = 44
    var readoutFontSize: CGFloat = 11
    var readoutWeight: Font.Weight = .semibold
    var readoutColor: Color = DeckPalette.textPrimary
    var spacing: CGFloat = 10
    let onCommit: () -> Void

    var body: some View {
        HStack(spacing: spacing) {
            Text(title)
                .font(.system(size: titleFontSize))
                .foregroundStyle(DeckPalette.textSecondary)
                .frame(width: titleWidth, alignment: .leading)
            Slider(value: value, in: range, step: step) { editing in
                if !editing { onCommit() }
            }
            Text(readout)
                .font(.system(size: readoutFontSize, weight: readoutWeight, design: .monospaced))
                .foregroundStyle(readoutColor)
                .frame(width: readoutWidth, alignment: .trailing)
        }
    }
}

// MARK: - Shared Ambient State Rule Editor Row

enum AmbientStateRuleRowLayout: Equatable, Sendable {
    /// Wide Lighting Studio row (MADE90 201-LED): full state title + hex subtitle,
    /// allows `.releaseNative`, inline speed/flash quick controls, and full fine-tuning sliders.
    case studio(inactiveLabel: String)

    /// Compact Settings column row (Mac Menu Bar Light Strip): short state title,
    /// excludes `.releaseNative`, icon-only preview button, and compact expanded controls.
    case compact
}

/// Configurable per-state lighting rule editor shared by `LightingView` and `SettingsMenuBarLightPane`.
struct AmbientStateRuleEditorRow: View {
    @Environment(\.colorScheme) private var scheme
    let rank: Int
    let total: Int
    let stateKey: AmbientStateKey
    let rule: AmbientStateRule
    let layout: AmbientStateRuleRowLayout
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onChange: (AmbientStateRule) -> Void
    let onStageChange: (AmbientStateRule) -> Void
    let onCommitChange: () -> Void
    let onPreview: () -> Void
    @State private var expanded = false

    private var isStudio: Bool {
        if case .studio = layout { return true }
        return false
    }

    private var inactiveLabel: String {
        switch layout {
        case .studio(let label): return label
        case .compact: return AmbientMotionStyle.releaseNative.title
        }
    }

    private var motionOptions: [AmbientMotionStyle] {
        let base = AmbientMotionStyle.options(for: stateKey)
        return isStudio ? base : base.filter { $0 != .releaseNative }
    }

    private var activeSpeedPreset: AmbientSpeedPreset {
        AmbientSpeedPreset.matching(rule: rule)
    }

    private var canExpandFineControls: Bool {
        rule.enabled && (!isStudio || rule.style != .releaseNative)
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
        VStack(alignment: .leading, spacing: isStudio ? 10 : 8) {
            HStack(spacing: isStudio ? 10 : 8) {
                accentBar
                rankControls
                enableSwitch
                stateTitleView
                colorControl
                stylePicker

                if isStudio {
                    studioQuickControl
                }

                Spacer(minLength: 4)

                trailingActions
            }

            if expanded && canExpandFineControls {
                StudioDivider()
                expandedControls
                    .padding(.leading, isStudio ? 14 : 12)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, isStudio ? 12 : 10)
        .padding(.vertical, isStudio ? 10 : 8.5)
        .opacity(rule.enabled ? 1.0 : (isStudio ? 0.56 : 0.55))
        .background(
            RoundedRectangle(cornerRadius: isStudio ? 11 : 10, style: .continuous)
                .fill(DeckPalette.surfaceRecessed.opacity(scheme == .dark ? 0.72 : 0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: isStudio ? 11 : 10, style: .continuous)
                .strokeBorder(DeckPalette.border, lineWidth: isStudio ? 1 : 0.9)
        )
    }

    // MARK: - Row Header Components

    private var accentBar: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(accentBarColor)
            .frame(width: 3, height: isStudio ? 28 : 24)
            .shadow(
                color: isStudio && rule.enabled && rule.style != .releaseNative ? accentBarColor.opacity(0.45) : .clear,
                radius: 3,
                x: 0,
                y: 0
            )
    }

    private var rankControls: some View {
        HStack(spacing: isStudio ? 4 : 3) {
            Text("\(rank)")
                .font(.system(size: isStudio ? 11 : 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(DeckPalette.textSecondary)
                .frame(width: isStudio ? 20 : 18, height: isStudio ? 20 : 18)
                .background(DeckPalette.surface, in: Circle())
                .overlay(Circle().strokeBorder(DeckPalette.border, lineWidth: 0.75))

            VStack(spacing: isStudio ? 2 : 1) {
                Button(action: onMoveUp) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: isStudio ? 8.5 : 8, weight: .bold))
                        .foregroundStyle(rank == 1 ? DeckPalette.textTertiary.opacity(0.35) : DeckPalette.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(rank == 1)

                Button(action: onMoveDown) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: isStudio ? 8.5 : 8, weight: .bold))
                        .foregroundStyle(rank == total ? DeckPalette.textTertiary.opacity(0.35) : DeckPalette.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(rank == total)
            }
        }
    }

    private var enableSwitch: some View {
        StudioSwitch(
            isOn: Binding(
                get: { rule.enabled },
                set: { var next = rule; next.enabled = $0; onChange(next) }
            ),
            mini: true
        )
    }

    @ViewBuilder
    private var stateTitleView: some View {
        if isStudio {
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
        } else {
            Text(stateKey.shortTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DeckPalette.textPrimary)
                .frame(width: 68, alignment: .leading)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var colorControl: some View {
        if isStudio && rule.style == .releaseNative {
            Image(systemName: "keyboard")
                .font(.system(size: 13))
                .foregroundStyle(DeckPalette.textTertiary)
                .frame(width: 30)
        } else {
            ColorPicker("", selection: Binding(
                get: { Color(deckHex: rule.color) },
                set: { var next = rule; next.color = $0.deckHex; onStageChange(next) }
            ), supportsOpacity: false)
            .labelsHidden()
            .frame(width: isStudio ? 30 : 28)
        }
    }

    private var stylePicker: some View {
        Picker("", selection: Binding(
            get: { rule.style },
            set: { style in
                var next = rule
                next.style = style
                next.periodSeconds = AmbientSpeedPreset.adjustedPeriod(next.periodSeconds, for: style)
                onChange(next)
            }
        )) {
            ForEach(motionOptions) { style in
                Text(style == .releaseNative ? inactiveLabel : style.title).tag(style)
            }
        }
        .labelsHidden()
        .frame(width: isStudio ? 128 : 108)
    }

    private var trailingActions: some View {
        HStack(spacing: isStudio ? 6 : 8) {
            if isStudio {
                Button(action: onPreview) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9))
                        Text("预览")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!rule.enabled)
            } else {
                Button(action: onPreview) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!rule.enabled)
                .help("在顶部预览栏查看此状态")
            }

            if canExpandFineControls {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        expanded.toggle()
                    }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "slider.horizontal.3")
                        .font(.system(size: isStudio ? 10.5 : 10, weight: .semibold))
                        .foregroundStyle(expanded ? DeckPalette.accent : DeckPalette.textSecondary)
                        .frame(width: isStudio ? 26 : 24, height: isStudio ? 26 : 24)
                        .background(
                            expanded ? DeckPalette.accentSoft : DeckPalette.surface,
                            in: RoundedRectangle(cornerRadius: isStudio ? 7 : 6.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: isStudio ? 7 : 6.5, style: .continuous)
                                .strokeBorder(expanded ? DeckPalette.accent.opacity(0.4) : DeckPalette.border, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .help(isStudio ? "调整灯效参数" : "微调速度与亮度")
            }
        }
    }

    // MARK: - Studio Inline Quick Control

    @ViewBuilder
    private var studioQuickControl: some View {
        if !rule.enabled || rule.style == .steady || rule.style == .releaseNative {
            EmptyView()
        } else if rule.style == .flash {
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    Button {
                        if rule.flashCount > 1 {
                            var next = rule
                            next.flashCount -= 1
                            onChange(next)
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
                            var next = rule
                            next.flashCount += 1
                            onChange(next)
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
                    ForEach(AmbientSpeedPreset.allCases) { preset in
                        studioSpeedPill(preset)
                    }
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

    private func studioSpeedPill(_ preset: AmbientSpeedPreset) -> some View {
        let active = activeSpeedPreset == preset
        return Button {
            onChange(preset.applying(to: rule))
        } label: {
            Text(preset.title)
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

    // MARK: - Expanded Fine Controls

    @ViewBuilder
    private var expandedControls: some View {
        if isStudio {
            studioFineControls
        } else {
            compactFineControls
        }
    }

    private var studioFineControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rule.style.usesPeriod {
                LightingSliderRow(
                    title: "完整周期",
                    value: Binding(
                        get: { rule.periodSeconds },
                        set: { var next = rule; next.periodSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.4...6.0,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.periodSeconds),
                    onCommit: onCommitChange
                )
            }
            if rule.style == .flash {
                LightingSliderRow(
                    title: "亮灯时长",
                    value: Binding(
                        get: { rule.flashOnSeconds },
                        set: { var next = rule; next.flashOnSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.10...1.50,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.flashOnSeconds),
                    onCommit: onCommitChange
                )
                LightingSliderRow(
                    title: "灭灯间隔",
                    value: Binding(
                        get: { rule.flashGapSeconds },
                        set: { var next = rule; next.flashGapSeconds = $0; onStageChange(next) }
                    ),
                    range: 0.10...1.00,
                    step: 0.05,
                    readout: String(format: "%.2fs", rule.flashGapSeconds),
                    onCommit: onCommitChange
                )
            }
            if rule.style.usesPeriod {
                LightingSliderRow(
                    title: "最低亮度",
                    value: Binding(
                        get: { rule.minBrightness },
                        set: { var next = rule; next.minBrightness = $0; onStageChange(next) }
                    ),
                    range: 0.05...0.70,
                    step: 0.05,
                    readout: "\(Int((rule.minBrightness * 100).rounded()))%",
                    onCommit: onCommitChange
                )
            }
            LightingSliderRow(
                title: rule.style == .steady ? "常亮亮度" : "最高亮度",
                value: Binding(
                    get: { rule.maxBrightness },
                    set: { var next = rule; next.maxBrightness = $0; onStageChange(next) }
                ),
                range: 0.20...1.00,
                step: 0.05,
                readout: "\(Int((rule.maxBrightness * 100).rounded()))%",
                onCommit: onCommitChange
            )
        }
    }

    private var compactFineControls: some View {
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
                        ForEach(AmbientSpeedPreset.allCases) { preset in
                            compactSpeedChip(preset)
                        }
                    }
                }
            }

            LightingSliderRow(
                title: "最高亮度",
                value: Binding(
                    get: { rule.maxBrightness },
                    set: { var next = rule; next.maxBrightness = $0; onStageChange(next) }
                ),
                range: 0.20...1.0,
                step: 0.05,
                readout: "\(Int((rule.maxBrightness * 100).rounded()))%",
                titleWidth: 64,
                readoutWidth: 34,
                readoutWeight: .regular,
                readoutColor: DeckPalette.textSecondary,
                spacing: 8,
                onCommit: onCommitChange
            )
        }
    }

    private func compactSpeedChip(_ preset: AmbientSpeedPreset) -> some View {
        let active = activeSpeedPreset == preset
        return Button(preset.title) {
            onChange(preset.applying(to: rule))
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
