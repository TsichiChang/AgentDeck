import Combine
import Foundation

enum AmbientStateKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case error
    case waiting
    case running
    case idle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .error: "失败"
        case .waiting: "等待审批 / 回答"
        case .running: "工作中"
        case .idle: "空闲 / 无活跃会话"
        }
    }

    var shortTitle: String {
        switch self {
        case .error: "失败"
        case .waiting: "等待审批"
        case .running: "工作中"
        case .idle: "空闲"
        }
    }

    var deckState: DeckState {
        switch self {
        case .error: .error
        case .waiting: .waiting
        case .running: .running
        case .idle: .idle
        }
    }
}

enum AmbientMotionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case breath
    case pingPong
    case flowRight
    case steady
    case flash
    case releaseNative

    var id: String { rawValue }

    var title: String {
        switch self {
        case .breath: "全条呼吸"
        case .pingPong: "左右往返呼吸"
        case .flowRight: "左→右流光"
        case .steady: "常亮"
        case .flash: "闪烁 N 次"
        case .releaseNative: "交还原生灯效"
        }
    }

    var usesPeriod: Bool {
        self == .breath || self == .pingPong || self == .flowRight
    }

    static func options(for state: AmbientStateKey) -> [AmbientMotionStyle] {
        switch state {
        case .idle:
            return [.breath, .steady, .pingPong, .flowRight, .releaseNative]
        case .error:
            return [.flash, .breath, .steady, .pingPong, .flowRight]
        case .waiting, .running:
            return [.breath, .pingPong, .flowRight, .steady, .flash]
        }
    }
}

enum TransitionCurve: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case linear
    case smoothstep
    case smootherstep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "无过渡（立即切）"
        case .linear: "线性渐变"
        case .smoothstep: "三次缓动"
        case .smootherstep: "超柔五次缓动"
        }
    }

    func evaluate(_ raw: Double) -> Double {
        let t = min(1.0, max(0.0, raw))
        switch self {
        case .none: return 1.0
        case .linear: return t
        case .smoothstep: return t * t * (3.0 - 2.0 * t)
        case .smootherstep: return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
        }
    }
}

struct AmbientStateRule: Codable, Equatable, Sendable {
    var enabled: Bool
    var color: String
    var style: AmbientMotionStyle
    var periodSeconds: Double
    var minBrightness: Double
    var maxBrightness: Double
    var flashCount: Int
    var flashOnSeconds: Double
    var flashGapSeconds: Double

    var flashCycleSeconds: Double { flashOnSeconds + flashGapSeconds }
    var flashBurstDuration: Double { Double(flashCount) * flashCycleSeconds }
    var flashEdgeSeconds: Double { min(0.06, flashOnSeconds * 0.2) }

    func normalized(fallback: AmbientStateRule, state: AmbientStateKey) -> AmbientStateRule {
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

    static func validHex(_ raw: String) -> String? {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && (utf8[start] == 0x23 || utf8[start] == 0x20) {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x23 || utf8[prev] == 0x20 { end = prev } else { break }
        }
        guard utf8.distance(from: start, to: end) == 6 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        var cursor = start
        while cursor < end {
            var b = utf8[cursor]
            if b >= 97 && b <= 102 { b -= 32 } // a-f -> A-F
            guard (48...57).contains(b) || (65...70).contains(b) else { return nil }
            bytes.append(b)
            cursor = utf8.index(after: cursor)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

struct AmbientLightingConfig: Codable, Equatable, Sendable {
    var brightness: Double = 1.0
    var priorityOrder: [AmbientStateKey] = [.error, .waiting, .running, .idle]
    var rules: [String: AmbientStateRule] = Self.defaultRules
    var transitionSeconds: Double = 0.85
    var urgentTransitionSeconds: Double = 0.18
    var transitionCurve: TransitionCurve = .smootherstep
    var syncKeyColors: Bool = true

    static let defaultRules: [String: AmbientStateRule] = [
        AmbientStateKey.error.rawValue: AmbientStateRule(
            enabled: true, color: "FF1E28", style: .flash,
            periodSeconds: 0.8, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 5, flashOnSeconds: 0.50, flashGapSeconds: 0.25
        ),
        AmbientStateKey.waiting.rawValue: AmbientStateRule(
            enabled: true, color: "FFB800", style: .breath,
            periodSeconds: 0.95, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 3, flashOnSeconds: 0.35, flashGapSeconds: 0.20
        ),
        AmbientStateKey.running.rawValue: AmbientStateRule(
            enabled: true, color: "2484FF", style: .pingPong,
            periodSeconds: 3.4, minBrightness: 0.16, maxBrightness: 1.0,
            flashCount: 3, flashOnSeconds: 0.35, flashGapSeconds: 0.20
        ),
        AmbientStateKey.idle.rawValue: AmbientStateRule(
            enabled: true, color: "F5F8FF", style: .breath,
            periodSeconds: 4.4, minBrightness: 0.15, maxBrightness: 0.70,
            flashCount: 2, flashOnSeconds: 0.40, flashGapSeconds: 0.25
        )
    ]

    /// Standard dynamic preset: Red 5x flash > Yellow fast breath > Blue ping-pong > White slow breath.
    static let standard = AmbientLightingConfig()

    /// Focus preset: yields back to keyboard onboard lighting when idle; softer brightness and extra-smooth transitions.
    static let focus: AmbientLightingConfig = {
        var config = AmbientLightingConfig.standard
        config.brightness = 0.80
        config.transitionSeconds = 1.15
        config.transitionCurve = .smootherstep
        var idle = config.rule(for: .idle)
        idle.style = .releaseNative
        config.setRule(idle, for: .idle)
        return config
    }()

    /// Minimal preset: steady solid colors for running/waiting/idle with clean 0.45s crossfade; 3x red flash on failure.
    static let minimal: AmbientLightingConfig = {
        var config = AmbientLightingConfig.standard
        config.transitionSeconds = 0.45
        config.transitionCurve = .smoothstep
        for key in [AmbientStateKey.waiting, .running, .idle] {
            var r = config.rule(for: key)
            r.style = .steady
            config.setRule(r, for: key)
        }
        var err = config.rule(for: .error)
        err.flashCount = 3
        config.setRule(err, for: .error)
        return config
    }()

    init(brightness: Double = 1.0,
         priorityOrder: [AmbientStateKey] = [.error, .waiting, .running, .idle],
         rules: [String: AmbientStateRule] = Self.defaultRules,
         transitionSeconds: Double = 0.85,
         urgentTransitionSeconds: Double = 0.18,
         transitionCurve: TransitionCurve = .smootherstep,
         syncKeyColors: Bool = true) {
        self.brightness = brightness
        self.priorityOrder = priorityOrder
        self.rules = rules
        self.transitionSeconds = transitionSeconds
        self.urgentTransitionSeconds = urgentTransitionSeconds
        self.transitionCurve = transitionCurve
        self.syncKeyColors = syncKeyColors
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
        priorityOrder = try values.decodeIfPresent([AmbientStateKey].self, forKey: .priorityOrder) ?? [.error, .waiting, .running, .idle]
        rules = try values.decodeIfPresent([String: AmbientStateRule].self, forKey: .rules) ?? Self.defaultRules
        transitionSeconds = try values.decodeIfPresent(Double.self, forKey: .transitionSeconds) ?? 0.85
        urgentTransitionSeconds = try values.decodeIfPresent(Double.self, forKey: .urgentTransitionSeconds) ?? 0.18
        transitionCurve = try values.decodeIfPresent(TransitionCurve.self, forKey: .transitionCurve) ?? .smootherstep
        syncKeyColors = try values.decodeIfPresent(Bool.self, forKey: .syncKeyColors) ?? true
    }

    func rule(for key: AmbientStateKey) -> AmbientStateRule {
        let fallback = Self.defaultRules[key.rawValue]!
        return (rules[key.rawValue] ?? fallback).normalized(fallback: fallback, state: key)
    }

    mutating func setRule(_ rule: AmbientStateRule, for key: AmbientStateKey) {
        let fallback = Self.defaultRules[key.rawValue]!
        rules[key.rawValue] = rule.normalized(fallback: fallback, state: key)
    }

    mutating func movePriority(_ key: AmbientStateKey, by delta: Int) {
        var order = normalizedOrder(priorityOrder)
        guard let current = order.firstIndex(of: key) else { return }
        let target = min(order.count - 1, max(0, current + delta))
        guard target != current else { return }
        order.remove(at: current)
        order.insert(key, at: target)
        priorityOrder = order
    }

    func normalized() -> AmbientLightingConfig {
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
        return next
    }

    func effectiveKeyColors(overrides: [String: String]) -> [String: String] {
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

enum AmbientPreviewRequest: Equatable, Sendable {
    case state(AmbientStateKey, id: UUID = UUID())
    case transitionDemo(id: UUID = UUID())
}

struct AmbientLiveSnapshot: Equatable, Sendable {
    /// Exact 201-LED RGB buffer (603 bytes) currently sent to the MADE90 top light bar,
    /// or nil when hardware ambient control is disabled, disconnected, or released to onboard lighting.
    var rgb: [UInt8]?
    var label: String
    var hardwareActive: Bool

    static let inactive = AmbientLiveSnapshot(rgb: nil, label: "顶部氛围灯未启用", hardwareActive: false)
}

/// Separate ObservableObject so hardware frame mirroring only redraws
/// the small ambient preview bar without triggering full-window SwiftUI redraws.
@MainActor final class AmbientLiveState: ObservableObject {
    @Published var snapshot: AmbientLiveSnapshot = .inactive

    func update(_ next: AmbientLiveSnapshot) {
        guard snapshot != next else { return }
        snapshot = next
    }
}
