import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import Combine
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI

// MARK: - MADE90 201-LED Lightbar Row Geometry (68 + 65 + 68)

/// Pure row-mapping geometry for the MelGeek MADE90 3-row 201-LED top diffuser lightbar:
/// - Row 0: 68 LEDs (`0..<68`)
/// - Row 1: 65 LEDs (`68..<133`), with col 0 = LED 68, cols `1...3` optically bridged between
///   LED 68 and LED 69 across the physical USB/mode notch gap, and cols `4..<68` = LEDs `69..<133`
/// - Row 2: 68 LEDs (`133..<201`)
enum Made90LightbarRowGeometry: Sendable {
    static let columns = 68
    static let rows = 3
    static let row0Count = 68
    static let row1Count = 65
    static let row2Count = 68
    static let totalLEDs = row0Count + row1Count + row2Count
    static let row1GapColumns = 1...3
    static let row1RightStartColumn = row1GapColumns.upperBound + 1 // 4

    enum PixelSource: Equatable, Sendable {
        case led(Int)
        case bridged(leftLED: Int, rightLED: Int, fraction: Double)
    }

    static func source(row: Int, column: Int) -> PixelSource? {
        guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
        switch row {
        case 0:
            return .led(column)
        case 1:
            if column == 0 {
                return .led(row0Count)
            }
            if row1GapColumns.contains(column) {
                let steps = Double(row1GapColumns.count + 1)
                return .bridged(
                    leftLED: row0Count,
                    rightLED: row0Count + 1,
                    fraction: Double(column) / steps
                )
            }
            return .led(row0Count + (column - row1GapColumns.count))
        case 2:
            return .led(row0Count + row1Count + column)
        default:
            return nil
        }
    }

    /// Converts a 201-LED RGB byte stream (`603` bytes) into a `68x3` 32-bit RGBA (`816` bytes)
    /// texture suitable for single-draw-call GPU bilinear sampling.
    static func makeRGBAPixels(from rgb: [UInt8]) -> Data? {
        guard rgb.count == totalLEDs * 3 else { return nil }
        var data = Data(count: columns * rows * 4)
        data.withUnsafeMutableBytes { raw in
            guard let pixels = raw.bindMemory(to: UInt8.self).baseAddress else { return }

            @inline(__always)
            func writePixel(row: Int, col: Int, r: UInt8, g: UInt8, b: UInt8) {
                let dst = (row * columns + col) * 4
                pixels[dst] = r
                pixels[dst + 1] = g
                pixels[dst + 2] = b
                pixels[dst + 3] = 255
            }

            // Row 0: 68 LEDs (0..<68)
            for col in 0..<row0Count {
                let src = col * 3
                writePixel(row: 0, col: col, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }

            // Row 1: col 0 (index 68), bridged cols 1...3, cols 4..<68 (indices 69..<133)
            let leftOffset = row0Count * 3
            let rightOffset = (row0Count + 1) * 3
            writePixel(row: 1, col: 0, r: rgb[leftOffset], g: rgb[leftOffset + 1], b: rgb[leftOffset + 2])
            let bridgeSteps = Double(row1GapColumns.count + 1)
            for col in row1GapColumns {
                let t = Double(col) / bridgeSteps
                let r = UInt8((Double(rgb[leftOffset]) * (1 - t) + Double(rgb[rightOffset]) * t).rounded())
                let g = UInt8((Double(rgb[leftOffset + 1]) * (1 - t) + Double(rgb[rightOffset + 1]) * t).rounded())
                let b = UInt8((Double(rgb[leftOffset + 2]) * (1 - t) + Double(rgb[rightOffset + 2]) * t).rounded())
                writePixel(row: 1, col: col, r: r, g: g, b: b)
            }
            for i in 1..<row1Count {
                let src = (row0Count + i) * 3
                writePixel(row: 1, col: i + row1GapColumns.count, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }

            // Row 2: 68 LEDs (133..<201)
            let row2Base = row0Count + row1Count
            for col in 0..<row2Count {
                let src = (row2Base + col) * 3
                writePixel(row: 2, col: col, r: rgb[src], g: rgb[src + 1], b: rgb[src + 2])
            }
        }
        return data
    }
}

// MARK: - Local Software Preview Model

/// Local software preview model that mirrors `Made90AmbientEngine` for exact multi-state
/// transition demos (`previewOnly = true`) and direct unit-test simulation (`previewOnly = false`).
/// Streams frames through `frameSubject` so `OpticalLightBarNSView` updates its `CALayer`
/// directly without triggering SwiftUI `body` evaluation or layout passes.
@MainActor
final class LocalAmbientPreviewModel: ObservableObject {
    private var engine = Made90AmbientEngine()
    private let origin: Date
    private var currentActivity: AmbientActivity = .empty
    private var currentConfig: AmbientLightingConfig = .standard
    private var isVisible = false
    private var previewOnly = false
    private var frameInterval: TimeInterval = 1.0 / 30.0
    private var activeTimerInterval: TimeInterval?
    nonisolated(unsafe) private var animationTimer: Timer?

    private(set) var renderedOutput: Made90AmbientOutput = .releaseNative(state: nil)
    private(set) var hasRendered = false
    private(set) var isAnimating = false

    let frameSubject = CurrentValueSubject<Made90AmbientOutput, Never>(.releaseNative(state: nil))
    let previewActiveSubject = CurrentValueSubject<Bool, Never>(false)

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
        frameInterval: TimeInterval,
        previewOnly: Bool = false
    ) {
        currentActivity = activity
        currentConfig = config
        isVisible = visible
        self.frameInterval = frameInterval
        self.previewOnly = previewOnly

        let now = elapsedSeconds()
        engine.observe(activity, now: now)
        if !previewOnly || engine.isPreviewActive {
            let output = engine.render(at: now, config: config)
            let nextAnimating = engine.needsAnimation(at: now, config: config)
            applyRendered(output: output, animating: nextAnimating)
        } else {
            syncPreviewActiveSubject()
        }
        syncTimer()
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            if !previewOnly || engine.isPreviewActive {
                stepNow()
            } else {
                stopTimer()
            }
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
            frameSubject.send(output)
        }
        if isAnimating != animating {
            isAnimating = animating
        }
        syncPreviewActiveSubject()
    }

    private func syncPreviewActiveSubject() {
        let active = engine.isPreviewActive
        if previewActiveSubject.value != active {
            previewActiveSubject.send(active)
        }
    }

    private func syncTimer() {
        let shouldTick = isVisible && isAnimating && (!previewOnly || engine.isPreviewActive)
        guard shouldTick else {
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

// MARK: - Hardware-Synchronized + Live GPU Core Animation Preview Strip

struct AmbientLivePreviewHeader: View {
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

/// Narrow surface-observing wrapper so parent views (`LightingView`, `SettingsHardwarePane`)
/// do not need to observe broad `DeckStore` or `DashboardSurfaceModel` just to feed live
/// session activity into `AmbientLightBarView`.
struct SurfaceDrivenAmbientLightBar: View {
    @ObservedObject var surface: DashboardSurfaceModel
    let live: AmbientLiveState
    var lightingOverride: AmbientLightingConfig? = nil
    var localPreview: LocalAmbientPreviewModel? = nil
    var height: CGFloat = 22
    var showFallbackLabel: Bool = false
    var showBezel: Bool = true
    var ambientGlow: Bool = false

    var body: some View {
        AmbientLightBarView(
            live: live,
            snapshot: surface.snapshot,
            lightingOverride: lightingOverride,
            localPreview: localPreview,
            height: height,
            showFallbackLabel: showFallbackLabel,
            showBezel: showBezel,
            ambientGlow: ambientGlow
        )
    }
}

/// Renders the exact 201-LED (3 rows: 68 + 65 + 68) optical diffuser lightbar on a pure
/// Core Animation `CALayer` host (`OpticalLightBarNSView`).
///
/// - Steady-state local animations (`.breath`, `.pingPong`, `.flowRight`, `.flash`, `.steady`)
///   run purely on the GPU via `CAAnimation` with zero app-side timers and zero SwiftUI layout
///   passes.
/// - Hardware 25 Hz RGB mirroring (`live.frame.$rgb`) and explicit `LightingView` transition
///   demos (`localPreview`) update the `CALayer` directly via Combine without invalidating
///   SwiftUI's view graph.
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

    private var bezelPadding: CGFloat {
        showBezel ? 3.0 : 0.0
    }

    private var totalHeight: CGFloat {
        height + bezelPadding * 2
    }

    var body: some View {
        let config = (lightingOverride ?? snapshot.lighting).normalized()
        OpticalLightBarLayerView(
            live: live,
            hasHardwareFrame: live.hasHardwareFrame,
            activity: snapshot.ambientActivity,
            config: config,
            ambientEnabled: snapshot.ambientEnabled,
            fallbackHex: snapshot.macroColorHex,
            localPreview: localPreview,
            windowVisible: windowVisible,
            barHeight: height,
            cornerRadius: cornerRadius,
            showFallbackLabel: showFallbackLabel,
            showBezel: showBezel,
            ambientGlow: ambientGlow
        )
        .frame(height: totalHeight)
        .accessibilityLabel("灯带状态 \(live.label)")
    }
}

// MARK: - Pure CALayer Optical Lightbar Host

private struct OpticalLightBarLayerView: NSViewRepresentable {
    let live: AmbientLiveState
    let hasHardwareFrame: Bool
    let activity: AmbientActivity
    let config: AmbientLightingConfig
    let ambientEnabled: Bool
    let fallbackHex: String?
    let localPreview: LocalAmbientPreviewModel?
    let windowVisible: Bool
    let barHeight: CGFloat
    let cornerRadius: CGFloat
    let showFallbackLabel: Bool
    let showBezel: Bool
    let ambientGlow: Bool

    func makeNSView(context: Context) -> OpticalLightBarNSView {
        let view = OpticalLightBarNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: OpticalLightBarNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: OpticalLightBarNSView) {
        view.configure(
            live: live,
            hasHardwareFrame: hasHardwareFrame,
            activity: activity,
            config: config,
            ambientEnabled: ambientEnabled,
            fallbackHex: fallbackHex,
            localPreview: localPreview,
            windowVisible: windowVisible,
            barHeight: barHeight,
            cornerRadius: cornerRadius,
            showFallbackLabel: showFallbackLabel,
            showBezel: showBezel,
            ambientGlow: ambientGlow
        )
    }
}

@MainActor
final class OpticalLightBarNSView: NSView {
    enum RenderMode: Equatable {
        case hardwareFrames
        case localPreviewDemo
        case gpuAmbient
        case hiddenStatic
        case nativeFallback
    }

    private struct GPUVisualKey: Equatable {
        let state: AmbientStateKey
        let rule: AmbientStateRule
        let brightness: Double
        let burstStart: CFTimeInterval?
        let trackWidth: CGFloat
        let ambientGlow: Bool
        let barHeight: CGFloat
    }

    private static let disabledActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "backgroundColor": NSNull(),
        "contents": NSNull(),
        "opacity": NSNull(),
        "hidden": NSNull(),
        "shadowColor": NSNull(),
        "shadowOpacity": NSNull(),
        "shadowOffset": NSNull(),
        "shadowRadius": NSNull(),
        "shadowPath": NSNull(),
        "path": NSNull(),
        "colors": NSNull(),
        "locations": NSNull(),
        "cornerRadius": NSNull()
    ]

    private static let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let hardwareStageCGColor = CGColor(srgbRed: 0.085, green: 0.088, blue: 0.098, alpha: 1.0)
    private static let trackDarkBaseCGColor = CGColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
    private static let gaussianStopPositions: [Double] = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
    private static let gaussianStopLocations: [NSNumber] = gaussianStopPositions.map { NSNumber(value: $0) }
    private static let gaussianStopWeights: [Double] = {
        let sigma = 0.22
        let invDenom = -1.15 / (2.0 * sigma * sigma)
        return gaussianStopPositions.enumerated().map { idx, s in
            if idx == 0 || idx == gaussianStopPositions.count - 1 { return 0.0 }
            let d = (s - 0.5) * 1.1
            return exp(d * d * invDenom)
        }
    }()

    private let bezelLayer = CALayer()
    private let bezelRimGradient = CAGradientLayer()
    private let bezelRimMask = CAShapeLayer()
    private let glowLayer = CALayer()
    private let trackClipLayer = CALayer()
    private let gpuSolidLayer = CALayer()
    private let gpuSpatialBaseLayer = CALayer()
    private let gpuSpatialBeamLayer = CAGradientLayer()
    private let pixelFrameLayer = CALayer()
    private let fallbackGradientLayer = CAGradientLayer()
    private let sheenLayer = CAGradientLayer()
    private let innerRimGradient = CAGradientLayer()
    private let innerRimMask = CAShapeLayer()
    private let fallbackLabelContainer = NSStackView()
    private let fallbackIconView = NSImageView()
    private let fallbackTextField = NSTextField(labelWithString: "")

    private weak var observedLive: AmbientLiveState?
    private weak var observedLocalPreview: LocalAmbientPreviewModel?
    private var hardwareFrameCancellable: AnyCancellable?
    private var localPreviewFrameCancellable: AnyCancellable?
    private var localPreviewActiveCancellable: AnyCancellable?

    private var hasHardwareFrame = false
    private var currentActivity: AmbientActivity = .empty
    private var lastObservedActivity: AmbientActivity?
    private var burstStarts: [AmbientStateKey: CFTimeInterval] = [:]
    nonisolated(unsafe) private var flashExpiryTask: Task<Void, Never>?
    private var currentConfig: AmbientLightingConfig = .standard
    private var ambientEnabled = true
    private var fallbackHex: String?
    private var windowVisible = true
    private var barHeight: CGFloat = 22
    private var cornerRadius: CGFloat = 9
    private var showFallbackLabel = false
    private var showBezel = true
    private var ambientGlow = false

    private(set) var activeRenderMode: RenderMode = .nativeFallback
    private var lastGPUVisualKey: GPUVisualKey?
    private var lastDisplayedGPUState: AmbientStateKey?
    private var lastLaidOutBounds: CGRect = .zero

    var hasActiveGPUAnimation: Bool {
        !(gpuSolidLayer.animationKeys()?.isEmpty ?? true)
            || !(gpuSpatialBeamLayer.animationKeys()?.isEmpty ?? true)
    }

    var hasHardwareFrameSubscription: Bool {
        hardwareFrameCancellable != nil
    }

    var hasLocalPreviewSubscription: Bool {
        localPreviewFrameCancellable != nil
    }

    override var intrinsicContentSize: NSSize {
        let padding: CGFloat = showBezel ? 3.0 : 0.0
        return NSSize(width: NSView.noIntrinsicMetric, height: barHeight + padding * 2)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.actions = Self.disabledActions
        setupLayers()
        setupFallbackLabel()
        syncBackingScale()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        flashExpiryTask?.cancel()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncBackingScale()
    }

    private func syncBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.contentsScale = scale
        bezelLayer.contentsScale = scale
        bezelRimGradient.contentsScale = scale
        bezelRimMask.contentsScale = scale
        glowLayer.contentsScale = scale
        trackClipLayer.contentsScale = scale
        gpuSolidLayer.contentsScale = scale
        gpuSpatialBaseLayer.contentsScale = scale
        gpuSpatialBeamLayer.contentsScale = scale
        fallbackGradientLayer.contentsScale = scale
        sheenLayer.contentsScale = scale
        innerRimGradient.contentsScale = scale
        innerRimMask.contentsScale = scale
    }

    private func setupLayers() {
        guard let root = layer else { return }

        bezelLayer.actions = Self.disabledActions
        bezelLayer.backgroundColor = Self.hardwareStageCGColor
        bezelLayer.cornerCurve = .continuous

        bezelRimGradient.actions = Self.disabledActions
        bezelRimGradient.startPoint = CGPoint(x: 0.5, y: 1)
        bezelRimGradient.endPoint = CGPoint(x: 0.5, y: 0)
        bezelRimGradient.colors = [
            CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.40),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
        ]
        bezelRimMask.actions = Self.disabledActions
        bezelRimMask.fillColor = nil
        bezelRimMask.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        bezelRimMask.lineWidth = 0.85
        bezelRimGradient.mask = bezelRimMask
        bezelLayer.addSublayer(bezelRimGradient)
        root.addSublayer(bezelLayer)

        glowLayer.actions = Self.disabledActions
        glowLayer.masksToBounds = false
        root.addSublayer(glowLayer)

        trackClipLayer.actions = Self.disabledActions
        trackClipLayer.masksToBounds = true
        trackClipLayer.cornerCurve = .continuous
        trackClipLayer.backgroundColor = Self.trackDarkBaseCGColor
        root.addSublayer(trackClipLayer)

        gpuSolidLayer.actions = Self.disabledActions
        trackClipLayer.addSublayer(gpuSolidLayer)

        gpuSpatialBaseLayer.actions = Self.disabledActions
        trackClipLayer.addSublayer(gpuSpatialBaseLayer)

        gpuSpatialBeamLayer.actions = Self.disabledActions
        gpuSpatialBeamLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gpuSpatialBeamLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gpuSpatialBeamLayer.locations = Self.gaussianStopLocations
        trackClipLayer.addSublayer(gpuSpatialBeamLayer)

        pixelFrameLayer.actions = Self.disabledActions
        pixelFrameLayer.magnificationFilter = .linear
        pixelFrameLayer.minificationFilter = .linear
        pixelFrameLayer.contentsGravity = .resize
        trackClipLayer.addSublayer(pixelFrameLayer)

        fallbackGradientLayer.actions = Self.disabledActions
        fallbackGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fallbackGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fallbackGradientLayer.colors = [
            CGColor(srgbRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
            CGColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1.0)
        ]
        trackClipLayer.addSublayer(fallbackGradientLayer)

        sheenLayer.actions = Self.disabledActions
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 1)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 0)
        sheenLayer.locations = [0, 0.35, 0.65, 1]
        sheenLayer.colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
            CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)
        ]
        trackClipLayer.addSublayer(sheenLayer)

        innerRimGradient.actions = Self.disabledActions
        innerRimGradient.startPoint = CGPoint(x: 0.5, y: 1)
        innerRimGradient.endPoint = CGPoint(x: 0.5, y: 0)
        innerRimMask.actions = Self.disabledActions
        innerRimMask.fillColor = nil
        innerRimMask.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        innerRimMask.lineWidth = 0.75
        innerRimGradient.mask = innerRimMask
        trackClipLayer.addSublayer(innerRimGradient)
    }

    private func setupFallbackLabel() {
        fallbackIconView.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        fallbackIconView.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        fallbackIconView.setContentHuggingPriority(.required, for: .horizontal)

        fallbackTextField.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        fallbackTextField.textColor = NSColor.white.withAlphaComponent(0.55)
        fallbackTextField.lineBreakMode = .byTruncatingTail
        fallbackTextField.backgroundColor = .clear
        fallbackTextField.isBezeled = false
        fallbackTextField.isEditable = false
        fallbackTextField.isSelectable = false

        fallbackLabelContainer.orientation = .horizontal
        fallbackLabelContainer.alignment = .centerY
        fallbackLabelContainer.spacing = 6
        fallbackLabelContainer.addArrangedSubview(fallbackIconView)
        fallbackLabelContainer.addArrangedSubview(fallbackTextField)
        fallbackLabelContainer.translatesAutoresizingMaskIntoConstraints = false
        fallbackLabelContainer.isHidden = true
        addSubview(fallbackLabelContainer)

        NSLayoutConstraint.activate([
            fallbackLabelContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            fallbackLabelContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            fallbackLabelContainer.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            fallbackLabelContainer.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
    }

    func configure(
        live: AmbientLiveState,
        hasHardwareFrame: Bool,
        activity: AmbientActivity,
        config: AmbientLightingConfig,
        ambientEnabled: Bool,
        fallbackHex: String?,
        localPreview: LocalAmbientPreviewModel?,
        windowVisible: Bool,
        barHeight: CGFloat,
        cornerRadius: CGFloat,
        showFallbackLabel: Bool,
        showBezel: Bool,
        ambientGlow: Bool
    ) {
        let sizeChanged = self.barHeight != barHeight || self.showBezel != showBezel || self.cornerRadius != cornerRadius
        self.hasHardwareFrame = hasHardwareFrame
        self.currentActivity = activity
        self.currentConfig = config
        self.ambientEnabled = ambientEnabled
        self.fallbackHex = fallbackHex
        self.windowVisible = windowVisible
        self.barHeight = barHeight
        self.cornerRadius = cornerRadius
        self.showFallbackLabel = showFallbackLabel
        self.showBezel = showBezel
        self.ambientGlow = ambientGlow

        observeActivityBursts(activity)
        syncSubscriptions(live: live, localPreview: localPreview)

        if let localPreview {
            let interval = barHeight > 20 ? (1.0 / 30.0) : (1.0 / 20.0)
            localPreview.configure(
                activity: activity,
                config: config,
                visible: windowVisible && !hasHardwareFrame && ambientEnabled,
                frameInterval: interval,
                previewOnly: true
            )
        }

        if sizeChanged {
            invalidateIntrinsicContentSize()
            syncLayerGeometry()
        }
        syncRenderState(allowTransition: true)
    }

    override func layout() {
        super.layout()
        guard bounds != lastLaidOutBounds else { return }
        lastLaidOutBounds = bounds
        syncLayerGeometry()
        if activeRenderMode == .gpuAmbient {
            syncRenderState(allowTransition: false)
        }
    }

    private func observeActivityBursts(_ next: AmbientActivity) {
        guard lastObservedActivity !== next else { return }
        let previous = lastObservedActivity
        lastObservedActivity = next
        guard previous != next else { return }
        let now = CACurrentMediaTime()
        for key in AmbientStateKey.allCases where key != .idle {
            if !next.contains(key) {
                burstStarts[key] = nil
            } else if next.hasNewOccurrence(of: key, since: previous) {
                burstStarts[key] = now
            }
        }
    }

    private func syncSubscriptions(live: AmbientLiveState, localPreview: LocalAmbientPreviewModel?) {
        let wantsHardwareSub = hasHardwareFrame && windowVisible
        if wantsHardwareSub {
            if observedLive !== live || hardwareFrameCancellable == nil {
                observedLive = live
                hardwareFrameCancellable = live.frame.$rgb.sink { [weak self] rgb in
                    self?.handleHardwareRGBFrame(rgb)
                }
            }
        } else {
            hardwareFrameCancellable?.cancel()
            hardwareFrameCancellable = nil
            observedLive = live
        }

        if observedLocalPreview !== localPreview {
            localPreviewActiveCancellable?.cancel()
            localPreviewActiveCancellable = nil
            localPreviewFrameCancellable?.cancel()
            localPreviewFrameCancellable = nil
            observedLocalPreview = localPreview

            if let localPreview {
                localPreviewActiveCancellable = localPreview.previewActiveSubject
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        self?.syncRenderState(allowTransition: false)
                    }
            }
        }

        let wantsLocalPreviewFrames = !hasHardwareFrame && ambientEnabled && windowVisible && (observedLocalPreview?.isPreviewActive == true)
        if wantsLocalPreviewFrames, let localPreview = observedLocalPreview {
            if localPreviewFrameCancellable == nil {
                localPreviewFrameCancellable = localPreview.frameSubject.sink { [weak self] output in
                    self?.handleLocalPreviewOutput(output)
                }
            }
        } else {
            localPreviewFrameCancellable?.cancel()
            localPreviewFrameCancellable = nil
        }
    }

    private func syncLayerGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let padding: CGFloat = showBezel ? 3.0 : 0.0
        let innerRect = bounds.insetBy(dx: padding, dy: padding)
        let safeInner = CGRect(
            x: innerRect.origin.x,
            y: innerRect.origin.y,
            width: max(0, innerRect.width),
            height: max(0, innerRect.height)
        )

        bezelLayer.isHidden = !showBezel
        if showBezel {
            let outerRadius = cornerRadius + padding
            bezelLayer.frame = bounds
            bezelLayer.cornerRadius = outerRadius
            bezelRimGradient.frame = bezelLayer.bounds
            bezelRimMask.frame = bezelLayer.bounds
            let bezelStrokeRect = bezelLayer.bounds.insetBy(dx: 0.425, dy: 0.425)
            if bezelStrokeRect.width > 0 && bezelStrokeRect.height > 0 {
                let r = min(outerRadius, min(bezelStrokeRect.width, bezelStrokeRect.height) * 0.5)
                bezelRimMask.path = CGPath(roundedRect: bezelStrokeRect, cornerWidth: r, cornerHeight: r, transform: nil)
            } else {
                bezelRimMask.path = nil
            }
        }

        glowLayer.frame = safeInner
        if safeInner.width > 0 && safeInner.height > 0 {
            let r = min(cornerRadius, min(safeInner.width, safeInner.height) * 0.5)
            glowLayer.shadowPath = CGPath(roundedRect: glowLayer.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        } else {
            glowLayer.shadowPath = nil
        }
        glowLayer.shadowRadius = barHeight > 18 ? 14 : 6
        glowLayer.shadowOffset = CGSize(width: 0, height: -(barHeight > 18 ? 4 : 2))

        trackClipLayer.frame = safeInner
        trackClipLayer.cornerRadius = cornerRadius

        let trackBounds = trackClipLayer.bounds
        gpuSolidLayer.frame = trackBounds
        gpuSpatialBaseLayer.frame = trackBounds
        pixelFrameLayer.frame = trackBounds
        fallbackGradientLayer.frame = trackBounds
        sheenLayer.frame = trackBounds
        innerRimGradient.frame = trackBounds
        innerRimMask.frame = trackBounds
        let innerStrokeRect = trackBounds.insetBy(dx: 0.375, dy: 0.375)
        if innerStrokeRect.width > 0 && innerStrokeRect.height > 0 {
            let r = min(cornerRadius, min(innerStrokeRect.width, innerStrokeRect.height) * 0.5)
            innerRimMask.path = CGPath(roundedRect: innerStrokeRect, cornerWidth: r, cornerHeight: r, transform: nil)
        } else {
            innerRimMask.path = nil
        }
    }

    private func syncRenderState(allowTransition: Bool) {
        if let live = observedLive {
            syncSubscriptions(live: live, localPreview: observedLocalPreview)
        }

        let targetMode: RenderMode
        if hasHardwareFrame {
            targetMode = .hardwareFrames
        } else if !ambientEnabled {
            targetMode = .nativeFallback
        } else if !windowVisible {
            targetMode = fallbackHex != nil ? .hiddenStatic : .nativeFallback
        } else if observedLocalPreview?.isPreviewActive == true {
            targetMode = .localPreviewDemo
        } else {
            targetMode = .gpuAmbient
        }

        let previousMode = activeRenderMode
        activeRenderMode = targetMode

        if targetMode != .gpuAmbient {
            cancelFlashExpiry()
            lastGPUVisualKey = nil
            lastDisplayedGPUState = nil
            clearGPUAnimations()
        }

        switch targetMode {
        case .hardwareFrames:
            handleHardwareRGBFrame(observedLive?.frame.rgb)

        case .localPreviewDemo:
            if let output = observedLocalPreview?.frameSubject.value {
                handleLocalPreviewOutput(output)
            }

        case .hiddenStatic:
            if let fallbackHex, let (r, g, b) = DeckColorHex.rgbBytes(fallbackHex) {
                let color = CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
                applyStaticActiveColor(color)
            } else {
                applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
            }

        case .nativeFallback:
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)

        case .gpuAmbient:
            applyGPUAmbient(allowTransition: allowTransition && previousMode == .gpuAmbient)
        }
    }

    private func handleHardwareRGBFrame(_ rgb: [UInt8]?) {
        guard activeRenderMode == .hardwareFrames else { return }
        if let rgb, rgb.count == Made90LightbarRowGeometry.totalLEDs * 3 {
            applyPixelRGBFrame(rgb)
        } else {
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
        }
    }

    private func handleLocalPreviewOutput(_ output: Made90AmbientOutput) {
        guard activeRenderMode == .localPreviewDemo else { return }
        switch output {
        case .frame(_, _, let rgb):
            if observedLocalPreview?.isAnimating == false, Self.isNearlyBlack(rgb), let fallbackHex,
               let (r, g, b) = DeckColorHex.rgbBytes(fallbackHex) {
                let color = CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
                applyStaticActiveColor(color)
            } else {
                applyPixelRGBFrame(rgb)
            }
        case .releaseNative:
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
        }
    }

    private func applyGPUAmbient(allowTransition: Bool) {
        let now = CACurrentMediaTime()
        let activeState = currentActivity.highestPriority(in: currentConfig) { [burstStarts] key, duration in
            guard let start = burstStarts[key] else { return false }
            return now >= start && (now - start) < duration
        }

        guard let state = activeState else {
            cancelFlashExpiry()
            lastGPUVisualKey = nil
            lastDisplayedGPUState = nil
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
            return
        }

        let rule = currentConfig.rule(for: state)
        guard rule.enabled, rule.style != .releaseNative else {
            cancelFlashExpiry()
            lastGPUVisualKey = nil
            lastDisplayedGPUState = nil
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
            return
        }

        let burstStart = (rule.style == .flash) ? burstStarts[state] : nil
        let trackWidth = max(1, trackClipLayer.bounds.width)
        let visualKey = GPUVisualKey(
            state: state,
            rule: rule,
            brightness: currentConfig.brightness,
            burstStart: burstStart,
            trackWidth: (rule.style == .pingPong || rule.style == .flowRight) ? trackWidth : 0,
            ambientGlow: ambientGlow,
            barHeight: barHeight
        )
        guard visualKey != lastGPUVisualKey else { return }

        let previousState = lastDisplayedGPUState
        lastGPUVisualKey = visualKey
        lastDisplayedGPUState = state

        let (rByte, gByte, bByte) = DeckColorHex.rgbBytes(rule.color) ?? (255, 255, 255)
        let r = CGFloat(rByte) / 255.0
        let g = CGFloat(gByte) / 255.0
        let b = CGFloat(bByte) / 255.0
        let gain = min(1.0, max(0.0, currentConfig.brightness))
        let baseColor = CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        let glowOpacity: Float = ambientGlow ? Float(barHeight > 18 ? 0.42 : 0.34) : 0.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        fallbackGradientLayer.isHidden = true
        fallbackLabelContainer.isHidden = true
        pixelFrameLayer.isHidden = true
        pixelFrameLayer.contents = nil
        sheenLayer.isHidden = false
        setActiveRimColors()

        gpuSolidLayer.removeAllAnimations()
        gpuSpatialBeamLayer.removeAllAnimations()
        glowLayer.removeAllAnimations()

        glowLayer.isHidden = !ambientGlow
        glowLayer.shadowColor = baseColor
        glowLayer.shadowOpacity = glowOpacity
        glowLayer.opacity = 1.0

        switch rule.style {
        case .steady:
            cancelFlashExpiry()
            gpuSpatialBaseLayer.isHidden = true
            gpuSpatialBeamLayer.isHidden = true
            gpuSolidLayer.isHidden = false
            let scale = CGFloat(rule.maxBrightness * gain)
            gpuSolidLayer.backgroundColor = CGColor(srgbRed: r * scale, green: g * scale, blue: b * scale, alpha: 1.0)
            gpuSolidLayer.opacity = 1.0

        case .breath:
            cancelFlashExpiry()
            gpuSpatialBaseLayer.isHidden = true
            gpuSpatialBeamLayer.isHidden = true
            gpuSolidLayer.isHidden = false
            gpuSolidLayer.backgroundColor = baseColor
            let low = Float(min(1.0, max(0.0, rule.minBrightness * gain)))
            let high = Float(min(1.0, max(Double(low), rule.maxBrightness * gain)))
            gpuSolidLayer.opacity = high

            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = low
            pulse.toValue = high
            pulse.duration = max(0.25, rule.periodSeconds / 2.0)
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.isRemovedOnCompletion = false
            gpuSolidLayer.add(pulse, forKey: "gpuBreath")

            if ambientGlow {
                let glowPulse = CABasicAnimation(keyPath: "opacity")
                glowPulse.fromValue = max(0.35, low)
                glowPulse.toValue = high
                glowPulse.duration = pulse.duration
                glowPulse.timingFunction = pulse.timingFunction
                glowPulse.autoreverses = true
                glowPulse.repeatCount = .infinity
                glowPulse.isRemovedOnCompletion = false
                glowLayer.add(glowPulse, forKey: "gpuGlowBreath")
            }

        case .pingPong, .flowRight:
            cancelFlashExpiry()
            gpuSolidLayer.isHidden = true
            gpuSpatialBaseLayer.isHidden = false
            gpuSpatialBeamLayer.isHidden = false

            let baseLevel = min(0.99, max(0.0, rule.minBrightness * gain))
            let peakLevel = min(1.0, max(baseLevel, rule.maxBrightness * gain))
            let baseScale = CGFloat(baseLevel)
            gpuSpatialBaseLayer.backgroundColor = CGColor(
                srgbRed: r * baseScale,
                green: g * baseScale,
                blue: b * baseScale,
                alpha: 1.0
            )
            let peakAlpha = (peakLevel - baseLevel) / max(0.001, 1.0 - baseLevel)
            gpuSpatialBeamLayer.colors = Self.gaussianStopWeights.map { weight in
                CGColor(srgbRed: r, green: g, blue: b, alpha: CGFloat(min(1.0, max(0.0, peakAlpha * weight))))
            }

            let trackBounds = trackClipLayer.bounds
            let beamWidth = max(4, trackBounds.width * 1.1)
            gpuSpatialBeamLayer.bounds = CGRect(x: 0, y: 0, width: beamWidth, height: trackBounds.height)
            let midY = trackBounds.midY

            let sweep = CABasicAnimation(keyPath: "position.x")
            if rule.style == .pingPong {
                let startX = trackBounds.width * 0.02
                let endX = trackBounds.width * 0.98
                gpuSpatialBeamLayer.position = CGPoint(x: startX, y: midY)
                sweep.fromValue = startX
                sweep.toValue = endX
                sweep.duration = max(0.25, rule.periodSeconds / 2.0)
                sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sweep.autoreverses = true
            } else {
                let startX = trackBounds.width * -0.22
                let endX = trackBounds.width * 1.22
                gpuSpatialBeamLayer.position = CGPoint(x: startX, y: midY)
                sweep.fromValue = startX
                sweep.toValue = endX
                sweep.duration = max(0.35, rule.periodSeconds)
                sweep.timingFunction = CAMediaTimingFunction(name: .linear)
                sweep.autoreverses = false
            }
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false
            gpuSpatialBeamLayer.add(sweep, forKey: "gpuSpatialSweep")

        case .flash:
            gpuSpatialBaseLayer.isHidden = true
            gpuSpatialBeamLayer.isHidden = true
            gpuSolidLayer.isHidden = false
            gpuSolidLayer.backgroundColor = baseColor

            let peak = Float(min(1.0, max(0.0, rule.maxBrightness * gain)))
            let cycle = max(0.1, rule.flashCycleSeconds)
            let onFraction = min(1.0, max(0.05, rule.flashOnSeconds / cycle))
            let edgeFraction = min(onFraction * 0.45, max(0.01, rule.flashEdgeSeconds / cycle))

            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = [0.0, peak, peak, 0.0, 0.0]
            anim.keyTimes = [
                0.0,
                NSNumber(value: edgeFraction),
                NSNumber(value: max(edgeFraction, onFraction - edgeFraction)),
                NSNumber(value: onFraction),
                1.0
            ]
            anim.duration = cycle
            anim.repeatCount = Float(max(1, rule.flashCount))
            anim.fillMode = .forwards
            anim.isRemovedOnCompletion = false
            if let burstStart {
                let elapsed = max(0, now - burstStart)
                anim.beginTime = CACurrentMediaTime() - elapsed
                let remaining = max(0.02, rule.flashBurstDuration - elapsed)
                scheduleFlashExpiry(after: remaining)
            } else {
                scheduleFlashExpiry(after: rule.flashBurstDuration)
            }
            gpuSolidLayer.opacity = 0.0
            gpuSolidLayer.add(anim, forKey: "gpuFlash")

        case .releaseNative:
            cancelFlashExpiry()
            applyNativeFallback(label: currentConfig.inactiveLightBarLabel)
            CATransaction.commit()
            return
        }

        if allowTransition,
           let previousState,
           previousState != state,
           currentConfig.transitionCurve != .none {
            let duration = (rule.style == .flash)
                ? currentConfig.urgentTransitionSeconds
                : currentConfig.transitionSeconds
            if duration > 0.01 {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = duration
                fade.timingFunction = CAMediaTimingFunction(
                    name: currentConfig.transitionCurve == .linear ? .linear : .easeInEaseOut
                )
                trackClipLayer.add(fade, forKey: "gpuStateTransition")
            }
        }

        CATransaction.commit()
    }

    private func applyPixelRGBFrame(_ rgb: [UInt8]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        fallbackGradientLayer.isHidden = true
        fallbackLabelContainer.isHidden = true
        gpuSolidLayer.isHidden = true
        gpuSpatialBaseLayer.isHidden = true
        gpuSpatialBeamLayer.isHidden = true
        pixelFrameLayer.isHidden = false
        sheenLayer.isHidden = false
        setActiveRimColors()

        let glowColor: CGColor
        if let uniform = Self.uniformCGColor(rgb) {
            pixelFrameLayer.contents = nil
            pixelFrameLayer.backgroundColor = uniform
            glowColor = uniform
        } else {
            pixelFrameLayer.backgroundColor = nil
            pixelFrameLayer.contents = Self.makeOpticalImage(rgb: rgb)
            glowColor = Self.averageCGColor(rgb)
        }

        glowLayer.isHidden = !ambientGlow
        if ambientGlow {
            glowLayer.shadowColor = glowColor
            glowLayer.shadowOpacity = Float(barHeight > 18 ? 0.42 : 0.34)
            glowLayer.opacity = 1.0
        }
    }

    private func applyStaticActiveColor(_ color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        fallbackGradientLayer.isHidden = true
        fallbackLabelContainer.isHidden = true
        gpuSpatialBaseLayer.isHidden = true
        gpuSpatialBeamLayer.isHidden = true
        pixelFrameLayer.isHidden = true
        pixelFrameLayer.contents = nil
        gpuSolidLayer.isHidden = false
        gpuSolidLayer.removeAllAnimations()
        gpuSolidLayer.backgroundColor = color
        gpuSolidLayer.opacity = 1.0
        sheenLayer.isHidden = false
        setActiveRimColors()

        glowLayer.isHidden = !ambientGlow
        if ambientGlow {
            glowLayer.removeAllAnimations()
            glowLayer.shadowColor = color
            glowLayer.shadowOpacity = Float(barHeight > 18 ? 0.42 : 0.34)
            glowLayer.opacity = 1.0
        }
    }

    private func applyNativeFallback(label: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        clearGPUAnimations()
        gpuSolidLayer.isHidden = true
        gpuSpatialBaseLayer.isHidden = true
        gpuSpatialBeamLayer.isHidden = true
        pixelFrameLayer.isHidden = true
        pixelFrameLayer.contents = nil
        sheenLayer.isHidden = true
        glowLayer.isHidden = true
        fallbackGradientLayer.isHidden = false

        innerRimGradient.colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10)
        ]

        fallbackTextField.stringValue = label
        fallbackLabelContainer.isHidden = !showFallbackLabel
    }

    private func setActiveRimColors() {
        innerRimGradient.colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.30),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
        ]
    }

    private func clearGPUAnimations() {
        gpuSolidLayer.removeAllAnimations()
        gpuSpatialBeamLayer.removeAllAnimations()
        glowLayer.removeAllAnimations()
        trackClipLayer.removeAnimation(forKey: "gpuStateTransition")
    }

    private func scheduleFlashExpiry(after delay: TimeInterval) {
        cancelFlashExpiry()
        let seconds = max(0.02, delay)
        flashExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.flashExpiryTask = nil
            self.lastGPUVisualKey = nil
            self.syncRenderState(allowTransition: true)
        }
    }

    private func cancelFlashExpiry() {
        flashExpiryTask?.cancel()
        flashExpiryTask = nil
    }

    // MARK: - Pixel Helpers

    static func isNearlyBlack(_ rgb: [UInt8]) -> Bool {
        guard !rgb.isEmpty else { return true }
        var maxChannel: UInt8 = 0
        for byte in rgb {
            if byte > maxChannel { maxChannel = byte }
            if maxChannel >= 18 { return false }
        }
        return true
    }

    private static func uniformCGColor(_ rgb: [UInt8]) -> CGColor? {
        guard rgb.count >= 3 else { return nil }
        let r = rgb[0], g = rgb[1], b = rgb[2]
        var i = 3
        while i + 2 < rgb.count {
            if rgb[i] != r || rgb[i + 1] != g || rgb[i + 2] != b { return nil }
            i += 3
        }
        return CGColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
    }

    private static func averageCGColor(_ rgb: [UInt8]) -> CGColor {
        guard rgb.count >= 3 else { return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0) }
        let count = rgb.count / 3
        var rSum = 0, gSum = 0, bSum = 0
        var idx = 0
        while idx + 2 < rgb.count {
            rSum += Int(rgb[idx])
            gSum += Int(rgb[idx + 1])
            bSum += Int(rgb[idx + 2])
            idx += 3
        }
        return CGColor(
            srgbRed: CGFloat(rSum) / (CGFloat(count) * 255.0),
            green: CGFloat(gSum) / (CGFloat(count) * 255.0),
            blue: CGFloat(bSum) / (CGFloat(count) * 255.0),
            alpha: 1.0
        )
    }

    private static func makeOpticalImage(rgb: [UInt8]) -> CGImage? {
        guard let data = Made90LightbarRowGeometry.makeRGBAPixels(from: rgb),
              let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        let cols = Made90LightbarRowGeometry.columns
        let rows = Made90LightbarRowGeometry.rows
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
