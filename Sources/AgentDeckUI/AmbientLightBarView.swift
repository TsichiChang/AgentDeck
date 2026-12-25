import AgentDeckDomain
import AgentDeckRuntime
import CoreGraphics
import Foundation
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

// MARK: - Hardware-Synchronized + Live Software-Simulated 201-LED Preview Strip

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
        if let rgb = frame.rgb, rgb.count == Made90LightbarRowGeometry.totalLEDs * 3 {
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
        let (r, g, b) = DeckColorHex.rgbBytes(hex) ?? (0x51, 0x56, 0x5F)
        let count = Made90LightbarRowGeometry.totalLEDs
        var bytes = [UInt8](repeating: 0, count: count * 3)
        for index in 0..<count {
            let offset = index * 3
            bytes[offset] = r
            bytes[offset + 1] = g
            bytes[offset + 2] = b
        }
        return bytes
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
