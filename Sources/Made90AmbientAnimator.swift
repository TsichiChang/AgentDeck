import Foundation

enum Made90AmbientOutput: Equatable, Sendable {
    case releaseNative(state: AmbientStateKey?)
    case frame(state: AmbientStateKey, style: AmbientMotionStyle, rgb: [UInt8])

    var statusLabel: String {
        switch self {
        case .releaseNative(let state):
            if let state { return "\(state.shortTitle) · 交还原生灯效" }
            return "交还原生灯效"
        case .frame(let state, let style, _):
            return "\(state.shortTitle) · \(style.title)"
        }
    }
}

/// Pure, deterministic animation engine for MADE90's 201 top ambient LEDs
/// (lamp IDs 97...297, arranged across 3 vertically aligned rows: 68 + 65 + 68).
struct Made90AmbientEngine: Sendable {
    /// Normalized horizontal positions u in [0, 1] for each of the 201 ambient LEDs
    /// (lamp IDs 97...297), matching MelGeek MADE90's physical 3-row top light matrix:
    /// - Row 0 (68 LEDs, IDs 97...164): cols 0...67
    /// - Row 1 (65 LEDs, IDs 165...229): col 0, then cols 4...67
    /// - Row 2 (68 LEDs, IDs 230...297): cols 0...67
    static let horizontalPositions: [Double] = {
        var u: [Double] = []
        u.reserveCapacity(Made90LightingPreview.ambientLampCount)
        for col in 0..<68 { u.append(Double(col) / 67.0) }
        u.append(0.0)
        for col in 4..<68 { u.append(Double(col) / 67.0) }
        for col in 0..<68 { u.append(Double(col) / 67.0) }
        return u
    }()

    private struct PreviewState: Sendable {
        enum Kind: Sendable {
            case single(AmbientStateKey, duration: Double)
            case transitionDemo(errorDuration: Double)
        }
        let kind: Kind
        let startedAt: Double
    }

    private var seenErrorIDs: Set<String> = []
    private var seenWaitingIDs: Set<String> = []
    private var seenRunningIDs: Set<String> = []
    private var burstStarts: [AmbientStateKey: Double] = [:]
    private var hasActiveError = false
    private var hasWaiting = false
    private var hasRunning = false
    private var preview: PreviewState?

    private var displayedState: AmbientStateKey?
    private var outgoingState: AmbientStateKey?
    private var outgoingFrozenRGB: [UInt8]?
    private var lastRenderedRGB: [UInt8]?
    private var transitionStart: Double?
    private var transitionDuration: Double = AmbientLightingConfig.standard.transitionSeconds
    private var transitionCurve: TransitionCurve = .smootherstep

    mutating func reset() {
        seenErrorIDs.removeAll()
        seenWaitingIDs.removeAll()
        seenRunningIDs.removeAll()
        burstStarts.removeAll()
        hasActiveError = false
        hasWaiting = false
        hasRunning = false
        preview = nil
        displayedState = nil
        outgoingState = nil
        outgoingFrozenRGB = nil
        lastRenderedRGB = nil
        transitionStart = nil
    }

    /// Observes the latest session list and records newly triggered states.
    /// Ignores settled historical failures so old errors do not flash on startup.
    mutating func observe(sessions: [DeckSession], now: Double) {
        let active = sessions.filter { !$0.stale }
        let currentErrors = Set(active.filter { $0.state == .error && $0.thread.settled != true }.map(\.id))
        let currentWaiting = Set(active.filter { $0.state == .waiting }.map(\.id))
        let currentRunning = Set(active.filter { $0.state == .running }.map(\.id))

        if !currentErrors.subtracting(seenErrorIDs).isEmpty { burstStarts[.error] = now }
        if !currentWaiting.subtracting(seenWaitingIDs).isEmpty { burstStarts[.waiting] = now }
        if !currentRunning.subtracting(seenRunningIDs).isEmpty { burstStarts[.running] = now }

        seenErrorIDs = currentErrors
        seenWaitingIDs = currentWaiting
        seenRunningIDs = currentRunning
        hasActiveError = !currentErrors.isEmpty
        hasWaiting = !currentWaiting.isEmpty
        hasRunning = !currentRunning.isEmpty
    }

    mutating func startPreview(_ request: AmbientPreviewRequest, at now: Double, config: AmbientLightingConfig) {
        switch request {
        case .state(let key, _):
            let rule = config.rule(for: key)
            let duration = rule.style == .flash ? max(1.5, rule.flashBurstDuration + 0.4) : 3.5
            preview = PreviewState(kind: .single(key, duration: duration), startedAt: now)
        case .transitionDemo:
            let errRule = config.rule(for: .error)
            let errDur = errRule.style == .flash ? min(4.2, max(1.5, errRule.flashBurstDuration)) : 1.8
            preview = PreviewState(kind: .transitionDemo(errorDuration: errDur), startedAt: now)
        }
    }

    mutating func clearPreview() {
        preview = nil
    }

    var isPreviewActive: Bool { preview != nil }

    private func previewState(at now: Double) -> (state: AmbientStateKey, burstElapsed: Double)? {
        guard let preview else { return nil }
        let elapsed = max(0, now - preview.startedAt)
        switch preview.kind {
        case .single(let key, let duration):
            guard elapsed < duration else { return nil }
            return (key, elapsed)
        case .transitionDemo(let errorDuration):
            let t1 = 1.4
            let t2 = t1 + 1.8
            let t3 = t2 + 1.8
            let t4 = t3 + errorDuration
            let t5 = t4 + 1.2
            if elapsed < t1 { return (.idle, elapsed) }
            if elapsed < t2 { return (.running, elapsed - t1) }
            if elapsed < t3 { return (.waiting, elapsed - t2) }
            if elapsed < t4 { return (.error, elapsed - t3) }
            if elapsed < t5 { return (.idle, elapsed - t4) }
            return nil
        }
    }

    func activeState(at now: Double, config: AmbientLightingConfig = .standard) -> AmbientStateKey? {
        if let activePreview = previewState(at: now) {
            return activePreview.state
        }
        let normalized = config.normalized()
        for key in normalized.priorityOrder {
            let rule = normalized.rule(for: key)
            guard rule.enabled else { continue }
            switch key {
            case .error:
                if rule.style == .flash {
                    if let start = burstStarts[.error], now >= start, (now - start) < rule.flashBurstDuration {
                        return .error
                    }
                } else if hasActiveError {
                    return .error
                }
            case .waiting:
                if rule.style == .flash {
                    if let start = burstStarts[.waiting], now >= start, (now - start) < rule.flashBurstDuration {
                        return .waiting
                    }
                } else if hasWaiting {
                    return .waiting
                }
            case .running:
                if rule.style == .flash {
                    if let start = burstStarts[.running], now >= start, (now - start) < rule.flashBurstDuration {
                        return .running
                    }
                } else if hasRunning {
                    return .running
                }
            case .idle:
                return .idle
            }
        }
        return nil
    }

    /// Renders either a 201-LED RGB frame or `.releaseNative` when the active state hands
    /// lighting back to the keyboard's onboard effects. Smoothly crossfades across all 201 LEDs.
    mutating func render(at now: Double, config: AmbientLightingConfig = .standard) -> Made90AmbientOutput {
        let cfg = config.normalized()
        let activePreview = previewState(at: now)
        if preview != nil && activePreview == nil {
            preview = nil
        }

        guard let state = activeState(at: now, config: cfg) else {
            displayedState = nil
            outgoingState = nil
            outgoingFrozenRGB = nil
            lastRenderedRGB = nil
            transitionStart = nil
            return .releaseNative(state: nil)
        }

        let rule = cfg.rule(for: state)
        if rule.style == .releaseNative {
            displayedState = state
            outgoingState = nil
            outgoingFrozenRGB = nil
            lastRenderedRGB = nil
            transitionStart = nil
            return .releaseNative(state: state)
        }

        let burstElapsed: Double
        if let activePreview, activePreview.state == state {
            burstElapsed = activePreview.burstElapsed
        } else {
            burstElapsed = burstStarts[state].map { max(0, now - $0) } ?? 0
        }

        if let current = displayedState {
            if current != state {
                let wasMidTransition = transitionStart.map { now >= $0 && (now - $0) < transitionDuration } ?? false
                let prevRule = cfg.rule(for: current)
                if prevRule.style == .releaseNative {
                    // Coming back from keyboard onboard lighting: gentle fade up from black/current.
                    outgoingFrozenRGB = Array(repeating: 0, count: Made90LightingPreview.ambientLampCount * 3)
                    outgoingState = nil
                } else if wasMidTransition, let snapshot = lastRenderedRGB {
                    outgoingFrozenRGB = snapshot
                    outgoingState = nil
                } else {
                    outgoingFrozenRGB = nil
                    outgoingState = current
                }
                displayedState = state
                transitionStart = now
                transitionDuration = (rule.style == .flash) ? cfg.urgentTransitionSeconds : cfg.transitionSeconds
                transitionCurve = cfg.transitionCurve
            }
        } else {
            displayedState = state
        }

        let targetRGB = renderRule(rule, now: now, burstElapsed: burstElapsed, masterBrightness: cfg.brightness)

        if let start = transitionStart, transitionDuration > 0.001, transitionCurve != .none {
            let age = max(0, now - start)
            if age < transitionDuration {
                let blend = transitionCurve.evaluate(age / transitionDuration)
                let fromRGB: [UInt8]
                if let frozen = outgoingFrozenRGB {
                    fromRGB = frozen
                } else if let outgoing = outgoingState {
                    let outRule = cfg.rule(for: outgoing)
                    let outBurst = burstStarts[outgoing].map { max(0, now - $0) } ?? outRule.flashBurstDuration
                    fromRGB = renderRule(outRule, now: now, burstElapsed: outBurst, masterBrightness: cfg.brightness)
                } else {
                    fromRGB = targetRGB
                }
                var mixed = [UInt8]()
                mixed.reserveCapacity(targetRGB.count)
                let inv = 1.0 - blend
                for i in 0..<targetRGB.count {
                    let v = Double(fromRGB[i]) * inv + Double(targetRGB[i]) * blend
                    mixed.append(UInt8(min(255.0, max(0.0, v.rounded()))))
                }
                lastRenderedRGB = mixed
                return .frame(state: state, style: rule.style, rgb: mixed)
            } else {
                outgoingState = nil
                outgoingFrozenRGB = nil
                transitionStart = nil
            }
        } else if transitionStart != nil {
            outgoingState = nil
            outgoingFrozenRGB = nil
            transitionStart = nil
        }

        lastRenderedRGB = targetRGB
        return .frame(state: state, style: rule.style, rgb: targetRGB)
    }

    /// Direct stateless rule renderer (also used by UI preview strip and unit tests).
    func renderRule(_ rule: AmbientStateRule, now: Double, burstElapsed: Double = 0, masterBrightness: Double = 1.0) -> [UInt8] {
        let base = Self.rgbBytes(rule.color)
        let gain = min(1.0, max(0.0, masterBrightness))
        let minL = rule.minBrightness
        let span = max(0.0, rule.maxBrightness - rule.minBrightness)

        switch rule.style {
        case .releaseNative:
            return Array(repeating: 0, count: Made90LightingPreview.ambientLampCount * 3)

        case .steady:
            return Self.uniform(base, scale: rule.maxBrightness * gain)

        case .flash:
            let level: Double
            if burstElapsed < 0 || burstElapsed >= rule.flashBurstDuration {
                level = 0
            } else {
                let cycle = rule.flashCycleSeconds
                let cycleElapsed = burstElapsed.truncatingRemainder(dividingBy: cycle)
                if cycleElapsed < rule.flashOnSeconds {
                    let edge = rule.flashEdgeSeconds
                    if edge > 0.001 && cycleElapsed < edge {
                        level = TransitionCurve.smootherstep.evaluate(cycleElapsed / edge)
                    } else if edge > 0.001 && cycleElapsed > rule.flashOnSeconds - edge {
                        level = TransitionCurve.smootherstep.evaluate((rule.flashOnSeconds - cycleElapsed) / edge)
                    } else {
                        level = 1.0
                    }
                } else {
                    level = 0.0
                }
            }
            return Self.uniform(base, scale: level * rule.maxBrightness * gain)

        case .breath:
            let wave = 0.5 - 0.5 * cos(2.0 * .pi * now / rule.periodSeconds)
            let level = (minL + span * pow(wave, 1.32)) * gain
            return Self.uniform(base, scale: level)

        case .pingPong:
            let center = 0.5 - 0.48 * cos(2.0 * .pi * now / rule.periodSeconds)
            return Self.spatialGaussian(base: base, center: center, sigma: 0.22, minL: minL, span: span, gain: gain)

        case .flowRight:
            var phase = (now / rule.periodSeconds).truncatingRemainder(dividingBy: 1.0)
            if phase < 0 { phase += 1.0 }
            let center = -0.22 + 1.44 * phase
            return Self.spatialGaussian(base: base, center: center, sigma: 0.22, minL: minL, span: span, gain: gain)
        }
    }

    private static func spatialGaussian(base: (UInt8, UInt8, UInt8), center: Double, sigma: Double,
                                        minL: Double, span: Double, gain: Double) -> [UInt8] {
        let twoSigmaSq = 2.0 * sigma * sigma
        var out = [UInt8]()
        out.reserveCapacity(Made90LightingPreview.ambientLampCount * 3)
        for u in Self.horizontalPositions {
            let dist = u - center
            let gaussian = exp(-(dist * dist) / twoSigmaSq)
            let level = (minL + span * pow(gaussian, 1.15)) * gain
            out.append(Self.scaled(base.0, level))
            out.append(Self.scaled(base.1, level))
            out.append(Self.scaled(base.2, level))
        }
        return out
    }

    private static func uniform(_ rgb: (UInt8, UInt8, UInt8), scale: Double) -> [UInt8] {
        let r = scaled(rgb.0, scale)
        let g = scaled(rgb.1, scale)
        let b = scaled(rgb.2, scale)
        var out = [UInt8]()
        out.reserveCapacity(Made90LightingPreview.ambientLampCount * 3)
        for _ in 0..<Made90LightingPreview.ambientLampCount {
            out.append(r); out.append(g); out.append(b)
        }
        return out
    }

    private static func scaled(_ channel: UInt8, _ factor: Double) -> UInt8 {
        let clamped = min(1.0, max(0.0, factor))
        return UInt8((Double(channel) * clamped).rounded())
    }

    private static func rgbBytes(_ hex: String) -> (UInt8, UInt8, UInt8) {
        guard let value = DeckFrame.rgbValue(hex) else { return (255, 255, 255) }
        return (UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff))
    }
}
