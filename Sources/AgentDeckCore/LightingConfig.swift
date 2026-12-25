import Combine
import Foundation
import Made90Lighting

public enum AmbientStateKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case error = "error"
    case waitingInput = "waiting_input"
    case working = "working"
    case finished = "finished"
    case idle = "idle"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let canonical = Self(rawValue: raw) {
            self = canonical
            return
        }
        switch raw {
        case "waiting": self = .waitingInput
        case "running": self = .working
        case "done": self = .finished
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown AmbientStateKey: \(raw)"
            )
        }
    }

    public var title: String {
        switch self {
        case .error: "异常"
        case .waitingInput: "等待输入或审批"
        case .working: "工作中"
        case .finished: "待验收"
        case .idle: "空闲"
        }
    }

    public var shortTitle: String {
        switch self {
        case .error: "异常"
        case .waitingInput: "等待输入"
        case .working: "工作中"
        case .finished: "待验收"
        case .idle: "空闲"
        }
    }

    public var deckState: DeckState {
        switch self {
        case .error: .error
        case .waitingInput: .waitingInput
        case .working: .working
        case .finished: .finished
        case .idle: .idle
        }
    }
}

public enum AmbientMotionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case breath
    case pingPong
    case flowRight
    case steady
    case flash
    case releaseNative

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .breath: "呼吸"
        case .pingPong: "左右往返"
        case .flowRight: "向右流动"
        case .steady: "常亮"
        case .flash: "闪烁"
        case .releaseNative: "原厂灯效"
        }
    }

    public var usesPeriod: Bool {
        self == .breath || self == .pingPong || self == .flowRight
    }

    public static func options(for state: AmbientStateKey) -> [AmbientMotionStyle] {
        switch state {
        case .idle:
            return [.breath, .steady, .pingPong, .flowRight, .releaseNative]
        case .error:
            return [.flash, .breath, .steady, .pingPong, .flowRight]
        case .waitingInput, .working, .finished:
            return [.breath, .pingPong, .flowRight, .steady, .flash]
        }
    }
}

public enum TransitionCurve: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case linear
    case smoothstep
    case smootherstep

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: "无过渡"
        case .linear: "匀速"
        case .smoothstep: "平滑"
        case .smootherstep: "更平滑"
        }
    }

    public func evaluate(_ raw: Double) -> Double {
        let t = min(1.0, max(0.0, raw))
        switch self {
        case .none: return 1.0
        case .linear: return t
        case .smoothstep: return t * t * (3.0 - 2.0 * t)
        case .smootherstep: return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
        }
    }
}

public struct AmbientStateRule: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var color: String
    public var style: AmbientMotionStyle
    public var periodSeconds: Double
    public var minBrightness: Double
    public var maxBrightness: Double
    public var flashCount: Int
    public var flashOnSeconds: Double
    public var flashGapSeconds: Double

    public init(
        enabled: Bool,
        color: String,
        style: AmbientMotionStyle,
        periodSeconds: Double,
        minBrightness: Double,
        maxBrightness: Double,
        flashCount: Int,
        flashOnSeconds: Double,
        flashGapSeconds: Double
    ) {
        self.enabled = enabled
        self.color = color
        self.style = style
        self.periodSeconds = periodSeconds
        self.minBrightness = minBrightness
        self.maxBrightness = maxBrightness
        self.flashCount = flashCount
        self.flashOnSeconds = flashOnSeconds
        self.flashGapSeconds = flashGapSeconds
    }

    public var flashCycleSeconds: Double { flashOnSeconds + flashGapSeconds }
    public var flashBurstDuration: Double { Double(flashCount) * flashCycleSeconds }
    public var flashEdgeSeconds: Double { min(0.06, flashOnSeconds * 0.2) }

    public func normalized(fallback: AmbientStateRule, state: AmbientStateKey) -> AmbientStateRule {
        let cleanColor = Self.validHex(color) ?? fallback.color
        let allowed = AmbientMotionStyle.options(for: state)
        let validStyle = allowed.contains(style) ? style : fallback.style
        let minB = min(0.95, max(0.05, minBrightness.isFinite ? minBrightness : fallback.minBrightness))
        let maxB = min(1.0, max(max(0.15, minB + 0.05), maxBrightness.isFinite ? maxBrightness : fallback.maxBrightness))
        return AmbientStateRule(
            enabled: enabled,
            color: cleanColor,
            style: validStyle,
            periodSeconds: min(8.0, max(0.35, periodSeconds.isFinite ? periodSeconds : fallback.periodSeconds)),
            minBrightness: minB,
            maxBrightness: maxB,
            flashCount: min(10, max(1, flashCount)),
            flashOnSeconds: min(1.5, max(0.10, flashOnSeconds.isFinite ? flashOnSeconds : fallback.flashOnSeconds)),
            flashGapSeconds: min(1.0, max(0.10, flashGapSeconds.isFinite ? flashGapSeconds : fallback.flashGapSeconds))
        )
    }

    public static func validHex(_ raw: String) -> String? {
        DeckColorHex.normalizedHex(raw)
    }
}

public struct AmbientLightingConfig: Codable, Equatable, Sendable {
    public static let defaultPriorityOrder: [AmbientStateKey] = [.error, .waitingInput, .finished, .working, .idle]
    public static let defaultKeyMatrixBackgroundColor = "0E1117"

    public var brightness: Double = 1.0
    public var priorityOrder: [AmbientStateKey] = Self.defaultPriorityOrder
    public var rules: [String: AmbientStateRule] = Self.defaultRules
    public var transitionSeconds: Double = 0.85
    public var urgentTransitionSeconds: Double = 0.18
    public var transitionCurve: TransitionCurve = .smootherstep
    public var syncKeyColors: Bool = true
    public var keyMatrixEnabled: Bool = false
    public var keyMatrixBackgroundColor: String = Self.defaultKeyMatrixBackgroundColor

    var inactiveLightBarLabel: String { keyMatrixEnabled ? "灯带熄灭" : "原厂灯效" }

    var lightBarSyncHint: String {
        keyMatrixEnabled
            ? "按键背光开启时，关闭同步会让灯带熄灭。退出应用可恢复原厂灯效。"
            : "关闭同步或退出应用后，灯带恢复原厂灯效。"
    }

    // A light bar preset leaves the separate key backlight settings untouched.
    func applyingPreset(_ preset: Self) -> Self {
        var result = preset
        result.keyMatrixEnabled = keyMatrixEnabled
        result.keyMatrixBackgroundColor = keyMatrixBackgroundColor
        return result
    }

    func matchesPreset(_ preset: Self) -> Bool {
        self == applyingPreset(preset)
    }

    public var resolvedKeyMatrixBackgroundColor: Made90Color {
        DeckColorHex.made90Color(
            keyMatrixBackgroundColor,
            fallback: Made90Color(r: 0x0E, g: 0x11, b: 0x17)
        )
    }

    public static let defaultRules: [String: AmbientStateRule] = [
        AmbientStateKey.error.rawValue: AmbientStateRule(
            enabled: true, color: "FF1E28", style: .flash,
            periodSeconds: 0.8, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 5, flashOnSeconds: 0.50, flashGapSeconds: 0.25
        ),
        AmbientStateKey.waitingInput.rawValue: AmbientStateRule(
            enabled: true, color: "FFB800", style: .breath,
            periodSeconds: 0.95, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 3, flashOnSeconds: 0.35, flashGapSeconds: 0.20
        ),
        AmbientStateKey.working.rawValue: AmbientStateRule(
            enabled: true, color: "2484FF", style: .pingPong,
            periodSeconds: 3.4, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 3, flashOnSeconds: 0.35, flashGapSeconds: 0.20
        ),
        AmbientStateKey.finished.rawValue: AmbientStateRule(
            enabled: true, color: "30D158", style: .breath,
            periodSeconds: 2.2, minBrightness: 0.16, maxBrightness: 0.90,
            flashCount: 2, flashOnSeconds: 0.40, flashGapSeconds: 0.22
        ),
        AmbientStateKey.idle.rawValue: AmbientStateRule(
            enabled: true, color: "F5F8FF", style: .breath,
            periodSeconds: 4.4, minBrightness: 0.15, maxBrightness: 0.70,
            flashCount: 2, flashOnSeconds: 0.40, flashGapSeconds: 0.25
        )
    ]

    public static let standard = AmbientLightingConfig()

    public static let focus: AmbientLightingConfig = {
        var config = AmbientLightingConfig.standard
        config.brightness = 0.80
        config.transitionSeconds = 1.15
        config.transitionCurve = .smootherstep
        var idle = config.rule(for: .idle)
        idle.style = .releaseNative
        config.setRule(idle, for: .idle)
        return config
    }()

    public static let minimal: AmbientLightingConfig = {
        var config = AmbientLightingConfig.standard
        config.transitionSeconds = 0.45
        config.transitionCurve = .smoothstep
        for key in [AmbientStateKey.waitingInput, .working, .finished, .idle] {
            var r = config.rule(for: key)
            r.style = .steady
            config.setRule(r, for: key)
        }
        var err = config.rule(for: .error)
        err.flashCount = 3
        config.setRule(err, for: .error)
        return config
    }()

    public static let menuBarSoft: AmbientLightingConfig = {
        var config = AmbientLightingConfig.standard
        config.brightness = 0.72
        config.transitionSeconds = 1.15
        config.transitionCurve = .smootherstep
        for key in [AmbientStateKey.waitingInput, .working, .finished] {
            var r = config.rule(for: key)
            r.style = .breath
            config.setRule(r, for: key)
        }
        return config
    }()

    public static let menuBarActiveStates: [AmbientStateKey] = [.error, .waitingInput, .finished, .working]

    public func applyingMenuBarPreset(_ preset: Self) -> Self {
        var result = self
        result.brightness = preset.brightness
        result.transitionSeconds = preset.transitionSeconds
        result.urgentTransitionSeconds = preset.urgentTransitionSeconds
        result.transitionCurve = preset.transitionCurve
        for key in Self.menuBarActiveStates {
            result.setRule(preset.rule(for: key), for: key)
        }
        return result.normalized()
    }

    public func matchesMenuBarPreset(_ preset: Self) -> Bool {
        let lhs = normalized()
        let rhs = preset.normalized()
        guard abs(lhs.brightness - rhs.brightness) < 0.001,
              abs(lhs.transitionSeconds - rhs.transitionSeconds) < 0.001,
              abs(lhs.urgentTransitionSeconds - rhs.urgentTransitionSeconds) < 0.001,
              lhs.transitionCurve == rhs.transitionCurve else { return false }
        return Self.menuBarActiveStates.allSatisfy { lhs.rule(for: $0) == rhs.rule(for: $0) }
    }

    public init(
        brightness: Double = 1.0,
        priorityOrder: [AmbientStateKey] = AmbientLightingConfig.defaultPriorityOrder,
        rules: [String: AmbientStateRule] = Self.defaultRules,
        transitionSeconds: Double = 0.85,
        urgentTransitionSeconds: Double = 0.18,
        transitionCurve: TransitionCurve = .smootherstep,
        syncKeyColors: Bool = true,
        keyMatrixEnabled: Bool = false,
        keyMatrixBackgroundColor: String = AmbientLightingConfig.defaultKeyMatrixBackgroundColor
    ) {
        self.brightness = brightness
        self.priorityOrder = priorityOrder
        self.rules = rules
        self.transitionSeconds = transitionSeconds
        self.urgentTransitionSeconds = urgentTransitionSeconds
        self.transitionCurve = transitionCurve
        self.syncKeyColors = syncKeyColors
        self.keyMatrixEnabled = keyMatrixEnabled
        self.keyMatrixBackgroundColor = keyMatrixBackgroundColor
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
        priorityOrder = try values.decodeIfPresent([AmbientStateKey].self, forKey: .priorityOrder) ?? Self.defaultPriorityOrder
        let rawRules = try values.decodeIfPresent([String: AmbientStateRule].self, forKey: .rules) ?? Self.defaultRules
        var migratedRules: [String: AmbientStateRule] = [:]
        for (k, v) in rawRules {
            let mappedKey: String
            switch k {
            case "waiting": mappedKey = AmbientStateKey.waitingInput.rawValue
            case "running": mappedKey = AmbientStateKey.working.rawValue
            case "done": mappedKey = AmbientStateKey.finished.rawValue
            default: mappedKey = k
            }
            if k == mappedKey || migratedRules[mappedKey] == nil {
                migratedRules[mappedKey] = v
            }
        }
        rules = migratedRules
        transitionSeconds = try values.decodeIfPresent(Double.self, forKey: .transitionSeconds) ?? 0.85
        urgentTransitionSeconds = try values.decodeIfPresent(Double.self, forKey: .urgentTransitionSeconds) ?? 0.18
        transitionCurve = try values.decodeIfPresent(TransitionCurve.self, forKey: .transitionCurve) ?? .smootherstep
        syncKeyColors = try values.decodeIfPresent(Bool.self, forKey: .syncKeyColors) ?? true
        keyMatrixEnabled = try values.decodeIfPresent(Bool.self, forKey: .keyMatrixEnabled) ?? false
        keyMatrixBackgroundColor = try values.decodeIfPresent(String.self, forKey: .keyMatrixBackgroundColor)
            ?? Self.defaultKeyMatrixBackgroundColor
    }

    public func rule(for key: AmbientStateKey) -> AmbientStateRule {
        let fallback = Self.defaultRules[key.rawValue]!
        return (rules[key.rawValue] ?? fallback).normalized(fallback: fallback, state: key)
    }

    public mutating func setRule(_ rule: AmbientStateRule, for key: AmbientStateKey) {
        let fallback = Self.defaultRules[key.rawValue]!
        rules[key.rawValue] = rule.normalized(fallback: fallback, state: key)
    }

    public mutating func movePriority(_ key: AmbientStateKey, by delta: Int) {
        var order = normalizedOrder(priorityOrder)
        guard let current = order.firstIndex(of: key) else { return }
        let target = min(order.count - 1, max(0, current + delta))
        guard target != current else { return }
        order.remove(at: current)
        order.insert(key, at: target)
        priorityOrder = order
    }

    public func normalized() -> AmbientLightingConfig {
        var next = self
        next.brightness = min(1.0, max(0.20, brightness.isFinite ? brightness : 1.0))
        next.priorityOrder = normalizedOrder(priorityOrder)
        var cleanRules: [String: AmbientStateRule] = [:]
        for key in AmbientStateKey.allCases {
            cleanRules[key.rawValue] = rule(for: key)
        }
        next.rules = cleanRules
        next.transitionSeconds = min(2.0, max(0.0, transitionSeconds.isFinite ? transitionSeconds : 0.85))
        next.urgentTransitionSeconds = min(0.5, max(0.0, urgentTransitionSeconds.isFinite ? urgentTransitionSeconds : 0.18))
        next.keyMatrixBackgroundColor = DeckColorHex.normalizedHex(keyMatrixBackgroundColor)
            ?? Self.defaultKeyMatrixBackgroundColor
        return next
    }

    public func effectiveKeyColors(overrides: [String: String]) -> [String: String] {
        guard syncKeyColors else { return overrides }
        var merged = overrides
        for key in AmbientStateKey.allCases {
            merged[key.deckState.rawValue] = rule(for: key).color
        }
        return merged
    }

    private func normalizedOrder(_ raw: [AmbientStateKey]) -> [AmbientStateKey] {
        var result: [AmbientStateKey] = []
        for item in raw where !result.contains(item) { result.append(item) }
        for item in AmbientStateKey.allCases where !result.contains(item) { result.append(item) }
        return result
    }
}

public enum AmbientPreviewRequest: Equatable, Sendable {
    case state(AmbientStateKey, id: UUID = UUID())
    case transitionDemo(id: UUID = UUID())
}

public struct AmbientLiveSnapshot: Equatable, Sendable {
    public var rgb: [UInt8]?
    public var label: String
    public var hardwareActive: Bool

    public init(rgb: [UInt8]?, label: String, hardwareActive: Bool) {
        self.rgb = rgb
        self.label = label
        self.hardwareActive = hardwareActive
    }

    public static let inactive = AmbientLiveSnapshot(rgb: nil, label: "灯带同步已关闭", hardwareActive: false)
}

/// Combines a readable value with a Combine `CurrentValueSubject` projection (`$value`)
/// without triggering the enclosing `ObservableObject`'s `objectWillChange`.
@MainActor
@propertyWrapper
public struct NonNotifyingPublished<Value> {
    private let subject: CurrentValueSubject<Value, Never>

    public var wrappedValue: Value {
        get { subject.value }
        set { subject.send(newValue) }
    }

    public var projectedValue: CurrentValueSubject<Value, Never> {
        subject
    }

    public init(wrappedValue: Value) {
        self.subject = CurrentValueSubject(wrappedValue)
    }
}

/// High-frequency (up to 25 Hz) hardware RGB frame buffer isolated from low-frequency
/// status metadata so SwiftUI headers and controls do not redraw on every animation frame.
@MainActor public final class AmbientLiveFrameState: ObservableObject {
    @Published public private(set) var rgb: [UInt8]?

    public init(rgb: [UInt8]? = nil) {
        self.rgb = rgb
    }

    public func update(_ next: [UInt8]?) {
        guard rgb != next else { return }
        rgb = next
    }
}

public struct AmbientLiveStatus: Equatable, Sendable {
    public var label: String
    public var hardwareActive: Bool
    public var hasHardwareFrame: Bool

    public init(label: String, hardwareActive: Bool, hasHardwareFrame: Bool) {
        self.label = label
        self.hardwareActive = hardwareActive
        self.hasHardwareFrame = hasHardwareFrame
    }

    public static let inactive = AmbientLiveStatus(
        label: AmbientLiveSnapshot.inactive.label,
        hardwareActive: AmbientLiveSnapshot.inactive.hardwareActive,
        hasHardwareFrame: AmbientLiveSnapshot.inactive.rgb != nil
    )
}

@MainActor public final class AmbientLiveState: ObservableObject {
    /// High-frequency RGB buffer observed strictly by the lightbar pixel canvas.
    public let frame = AmbientLiveFrameState()

    /// Low-frequency status observed by headers and surface chrome.
    /// Does not emit `objectWillChange` on RGB-only animation ticks.
    @Published public private(set) var status: AmbientLiveStatus = .inactive

    /// Backwards-compatible snapshot storage and `$snapshot` publisher (e.g. for `DeckStore`)
    /// that intentionally avoids firing `AmbientLiveState.objectWillChange` on 25 Hz RGB frames.
    @NonNotifyingPublished public var snapshot: AmbientLiveSnapshot = .inactive

    public var label: String { status.label }
    public var hardwareActive: Bool { status.hardwareActive }
    public var hasHardwareFrame: Bool { status.hasHardwareFrame }
    public var rgb: [UInt8]? { frame.rgb }

    public init() {}

    public func update(_ next: AmbientLiveSnapshot) {
        let nextStatus = AmbientLiveStatus(
            label: next.label,
            hardwareActive: next.hardwareActive,
            hasHardwareFrame: next.rgb != nil
        )
        let statusChanged = (status != nextStatus)
        let rgbChanged = (frame.rgb != next.rgb)
        guard statusChanged || rgbChanged else { return }
        if statusChanged {
            status = nextStatus
        }
        if rgbChanged {
            frame.update(next.rgb)
        }
        snapshot = next
    }
}
