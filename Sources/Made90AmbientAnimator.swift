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
    private static let columnPositions: [Double] = (0..<68).map { Double($0) / 67.0 }

    /// Normalized horizontal positions u in [0, 1] for each of the 201 ambient LEDs
    /// (lamp IDs 97...297), matching MelGeek MADE90's physical 3-row top light matrix:
    /// - Row 0 (68 LEDs, IDs 97...164): cols 0...67
    /// - Row 1 (65 LEDs, IDs 165...229): col 0, then cols 4...67
    /// - Row 2 (68 LEDs, IDs 230...297): cols 0...67
    static let horizontalPositions: [Double] = {
        var u: [Double] = []
        u.reserveCapacity(Made90LightingPreview.ambientLampCount)
        u.append(contentsOf: columnPositions)
        u.append(columnPositions[0])
        u.append(contentsOf: columnPositions[4..<68])
        u.append(contentsOf: columnPositions)
        return u
    }()

    private struct ObservedSignature: Equatable, Sendable {
        let id: String
        let state: DeckState
        let stale: Bool
        let hasUnseenError: Bool
    }

    private struct PreviewState: Sendable {
        enum Kind: Sendable {
            case single(AmbientStateKey, duration: Double)
            case transitionDemo(errorDuration: Double)
        }
        let kind: Kind
        let startedAt: Double
    }

    private var lastObserved: [ObservedSignature] = []
    private var hasObserved = false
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
    private var cachedRawConfig: AmbientLightingConfig?
    private var cachedNormalizedConfig: AmbientLightingConfig?

    mutating func reset() {
        lastObserved.removeAll()
        hasObserved = false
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

    /// Diff-gated observation shared by hardware & local preview renderers.
    /// Tracks `hasUnseenError` explicitly so viewing a failed thread in T3 clears red ambient lighting immediately.
    @discardableResult
    mutating func observeIfChanged(sessions: [DeckSession], now: Double) -> Bool {
        var changed = !hasObserved || sessions.count != lastObserved.count
        if !changed {
            for (index, session) in sessions.enumerated() {
                let prev = lastObserved[index]
                let state = session.state
                let unseenErr = (!session.stale && state == .error) ? session.hasUnseenError : false
                if prev.id != session.id
                    || prev.state != state
                    || prev.stale != session.stale
                    || prev.hasUnseenError != unseenErr {
                    changed = true
                    break
                }
            }
        }
        guard changed else { return false }
        hasObserved = true
        lastObserved.removeAll(keepingCapacity: true)
        lastObserved.reserveCapacity(sessions.count)
        for session in sessions {
            let state = session.state
            let unseenErr = (!session.stale && state == .error) ? session.hasUnseenError : false
            lastObserved.append(ObservedSignature(id: session.id, state: state, stale: session.stale, hasUnseenError: unseenErr))
        }
        observe(sessions: sessions, now: now)
        return true
    }

    /// Observes the latest session list and records newly triggered states.
    /// Ignores settled or already-visited failures so old errors do not flash on startup.
    mutating func observe(sessions: [DeckSession], now: Double) {
        var currentErrors = Set<String>()
        var currentWaiting = Set<String>()
        var currentRunning = Set<String>()
        for session in sessions where !session.stale {
            switch session.state {
            case .error where session.hasUnseenError:
                currentErrors.insert(session.id)
            case .waiting:
                currentWaiting.insert(session.id)
            case .running:
                currentRunning.insert(session.id)
            default:
                break
            }
        }

        if currentErrors.isEmpty {
            burstStarts.removeValue(forKey: .error)
        } else if !currentErrors.isSubset(of: seenErrorIDs) {
            burstStarts[.error] = now
        }
        if currentWaiting.isEmpty {
            burstStarts.removeValue(forKey: .waiting)
        } else if !currentWaiting.isSubset(of: seenWaitingIDs) {
            burstStarts[.waiting] = now
        }
        if currentRunning.isEmpty {
            burstStarts.removeValue(forKey: .running)
        } else if !currentRunning.isSubset(of: seenRunningIDs) {
            burstStarts[.running] = now
        }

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

    private mutating func resolveConfig(_ config: AmbientLightingConfig) -> AmbientLightingConfig {
        if let raw = cachedRawConfig, raw == config, let cached = cachedNormalizedConfig {
            return cached
        }
        let normalized = config.normalized()
        cachedRawConfig = config
        cachedNormalizedConfig = normalized
        return normalized
    }

    private func normalizedConfig(_ config: AmbientLightingConfig) -> AmbientLightingConfig {
        if let raw = cachedRawConfig, raw == config, let cached = cachedNormalizedConfig {
            return cached
        }
        return config.normalized()
    }

    func activeState(at now: Double, config: AmbientLightingConfig = .standard) -> AmbientStateKey? {
        activeState(at: now, normalized: normalizedConfig(config))
    }

    private func activeState(at now: Double, normalized: AmbientLightingConfig) -> AmbientStateKey? {
        if let activePreview = previewState(at: now) {
            return activePreview.state
        }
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

    /// Returns whether the ambient output will visually change over time at `now`.
    /// False for static styles (`.steady` / `.releaseNative`) when no preview or crossfade is active.
    func needsAnimation(at now: Double, config: AmbientLightingConfig = .standard) -> Bool {
        if previewState(at: now) != nil { return true }
        let cfg = normalizedConfig(config)
        let state = activeState(at: now, normalized: cfg)
        if let start = transitionStart, transitionDuration > 0.001, transitionCurve != .none,
           now >= start, (now - start) < transitionDuration {
            return true
        }
        if let displayedState, let state, displayedState != state,
           cfg.transitionCurve != .none {
            let rule = cfg.rule(for: state)
            let duration = rule.style == .flash ? cfg.urgentTransitionSeconds : cfg.transitionSeconds
            if rule.style != .releaseNative && duration > 0.001 {
                return true
            }
        }
        guard let state else { return false }
        switch cfg.rule(for: state).style {
        case .releaseNative, .steady:
            return false
        case .breath, .pingPong, .flowRight, .flash:
            return true
        }
    }

    /// Renders either a 201-LED RGB frame or `.releaseNative` when the active state hands
    /// lighting back to the keyboard's onboard effects. Smoothly crossfades across all 201 LEDs.
    mutating func render(at now: Double, config: AmbientLightingConfig = .standard) -> Made90AmbientOutput {
        let cfg = resolveConfig(config)
        let activePreview = previewState(at: now)
        if preview != nil && activePreview == nil {
            preview = nil
        }

        guard let state = activeState(at: now, normalized: cfg) else {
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
        // pow(exp(-d^2 / 2s^2), 1.15) == exp(-1.15 * d^2 / 2s^2).
        // Compute the 68 distinct horizontal columns once and mirror across the 3 physical rows (68 + 65 + 68).
        let invDenom = -1.15 / (2.0 * sigma * sigma)
        var colRGB = [UInt8](repeating: 0, count: 68 * 3)
        for col in 0..<68 {
            let u = columnPositions[col]
            let dist = u - center
            let shaped = exp(dist * dist * invDenom)
            let level = (minL + span * shaped) * gain
            let idx = col * 3
            colRGB[idx] = Self.scaled(base.0, level)
            colRGB[idx + 1] = Self.scaled(base.1, level)
            colRGB[idx + 2] = Self.scaled(base.2, level)
        }
        var out = [UInt8]()
        out.reserveCapacity(Made90LightingPreview.ambientLampCount * 3)
        // Row 0: cols 0..<68
        out.append(contentsOf: colRGB)
        // Row 1: col 0, then cols 4..<68
        out.append(colRGB[0]); out.append(colRGB[1]); out.append(colRGB[2])
        out.append(contentsOf: colRGB[(4 * 3)...])
        // Row 2: cols 0..<68
        out.append(contentsOf: colRGB)
        return out
    }

    private static func uniform(_ rgb: (UInt8, UInt8, UInt8), scale: Double) -> [UInt8] {
        let r = scaled(rgb.0, scale)
        let g = scaled(rgb.1, scale)
        let b = scaled(rgb.2, scale)
        return Made90LightingPreview.solidAmbientRGB(r: r, g: g, b: b)
    }

    private static func scaled(_ channel: UInt8, _ factor: Double) -> UInt8 {
        let clamped = min(1.0, max(0.0, factor))
        return UInt8((Double(channel) * clamped).rounded())
    }

    private static func rgbBytes(_ hex: String) -> (UInt8, UInt8, UInt8) {
        DeckFrame.rgbBytes(hex) ?? (255, 255, 255)
    }
}
