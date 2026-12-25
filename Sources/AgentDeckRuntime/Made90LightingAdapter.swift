import AgentDeckDomain
import Foundation
import Made90Lighting

// MARK: - Domain <-> Made90Lighting Hardware Bridges

public extension DeckColor {
    var made90Color: Made90Color {
        Made90Color(r: r, g: g, b: b)
    }

    init(_ color: Made90Color) {
        self.init(r: color.r, g: color.g, b: color.b)
    }
}

public extension DeckColorHex {
    static func made90Color(_ hex: String, fallback: Made90Color = .black) -> Made90Color {
        guard let (r, g, b) = rgbBytes(hex) else { return fallback }
        return Made90Color(r: r, g: g, b: b)
    }
}

public extension DeckKeyCode {
    var made90Key: Made90Key? {
        Made90Key(rawValue: rawValue)
    }

    var made90LEDIndex: Int? {
        made90Key?.ledIndex
    }

    init(_ key: Made90Key) {
        guard let code = DeckKeyCode(rawValue: key.rawValue) else {
            preconditionFailure("Unmapped Made90Key rawValue: \(key.rawValue)")
        }
        self = code
    }
}

public extension Made90Key {
    var deckKeyCode: DeckKeyCode {
        DeckKeyCode(self)
    }
}

public extension HotkeyShortcut {
    var inferredMade90Key: Made90Key? {
        inferredKeyCode?.made90Key
    }
}

public extension DeckAnchor {
    var resolvedMade90Key: Made90Key? {
        resolvedKeyCode?.made90Key
    }
}

public enum Made90AmbientSource: Equatable, Sendable {
    case off
    case solid(String)
    case dynamic(sessions: [DeckSession], config: AmbientLightingConfig)
    case surface(DeckSurfaceSnapshot)
}

/// AgentDeck's MADE90 `0xFF60` Display Surface adapter.
/// Bridges `DeckSurfaceSnapshot` & `Made90AmbientEngine` spatial waveforms into `Made90LightingController`.
@MainActor
public final class Made90LightingAdapter: DisplaySurface {
    public let surfaceID: String = "made90-lighting"

    public struct Snapshot: Equatable, Encodable, Sendable {
        public let candidateCount: Int
        public let connected: Bool
        public let active: Bool
        public let target: String?
        public let activeZone: Made90LightingZone?
        public let currentMode: String?
        public let ackTakeoverCount: Int
        public let ackZonesCount: Int
        public let ackFrameCount: Int
        public let ackRejectedCount: Int
        public let framesSent: Int
        public let writeFailures: Int
        public let message: String
    }

    private let nowProvider: @Sendable () -> ContinuousClock.Instant
    private var controller: Made90LightingController!
    private var engine = Made90AmbientEngine()
    private var animationTimer: Timer?
    private var animationTimerInterval: TimeInterval?
    private var animationOrigin: ContinuousClock.Instant

    private var lighting: Made90SurfaceLighting?
    private var lastFrame: Made90SurfaceLighting.Frame?
    private var lastLiveMirrorAt: ContinuousClock.Instant?
    private var statusMessage = "灯带同步已关闭。"

    private struct SurfaceCallbacks {
        var statusSink: ((String) -> Void)?
        var liveSink: ((AmbientLiveSnapshot) -> Void)?
        var windowVisibleProvider: (() -> Bool)?
    }

    private var sourceProvider: (() -> Made90AmbientSource)?
    private var activeCallbacks = SurfaceCallbacks()

    private weak var boundStore: DeckStore?

    public init(
        transport: any Made90HIDTransport = IOKitMade90HIDTransport(),
        keepaliveInterval: Duration = .milliseconds(600),
        nowProvider: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.nowProvider = nowProvider
        self.animationOrigin = nowProvider()
        self.controller = Made90LightingController(
            transport: transport,
            keepaliveInterval: keepaliveInterval,
            nowProvider: nowProvider,
            onSnapshotChange: { [weak self] snap in
                self?.refresh(from: snap, forceLive: false)
            }
        )
    }

    public func snapshot() -> Snapshot {
        let raw = controller.snapshot()
        return Snapshot(
            candidateCount: raw.candidateCount,
            connected: raw.connected,
            active: raw.active,
            target: Self.localizedTargetLabel(raw.target),
            activeZone: raw.activeZone,
            currentMode: lastFrame?.label,
            ackTakeoverCount: raw.ackTakeoverCount,
            ackZonesCount: raw.ackZonesCount,
            ackFrameCount: raw.ackFrameCount,
            ackRejectedCount: raw.ackRejectedCount,
            framesSent: raw.framesSent,
            writeFailures: raw.writeFailures,
            message: statusMessage
        )
    }

    /// Registers this adapter as a `DisplaySurface` on `DeckStore` and reacts automatically to `DeckSurfaceSnapshot` broadcasts.
    public func bind(to store: DeckStore, isWindowVisible: @escaping () -> Bool = { true }) {
        if boundStore !== store, lighting != nil || boundStore != nil { stop() }
        boundStore = store
        activeCallbacks = SurfaceCallbacks(
            statusSink: { [weak store] in store?.ambientMessage = $0 },
            liveSink: { [weak store] snap in store?.ambientLive.update(snap) },
            windowVisibleProvider: isWindowVisible
        )
        store.registerSurface(self)
    }

    public func render(snapshot: DeckSurfaceSnapshot) {
        guard boundStore != nil else { return }
        guard snapshot.nativeAmbientEnabled || snapshot.keyMatrixEnabled else {
            if lighting != nil {
                resetRuntimeState(clearBinding: false)
                controller.stop()
            }
            return
        }
        let next = Made90SurfaceLighting(.surface(snapshot))
        // The controller itself can cause a broadcast when hardwareActive changes.
        guard next != lighting else { return }
        if lighting == nil {
            begin(next)
        } else {
            lighting = next
            syncNow()
        }
    }

    public func start(
        source: @escaping () -> Made90AmbientSource,
        status: @escaping (String) -> Void,
        live: ((AmbientLiveSnapshot) -> Void)? = nil,
        isWindowVisible: (() -> Bool)? = nil
    ) {
        if lighting != nil || boundStore != nil { stop() }
        sourceProvider = source
        activeCallbacks = SurfaceCallbacks(
            statusSink: status,
            liveSink: live,
            windowVisibleProvider: isWindowVisible
        )
        begin(Made90SurfaceLighting(source()))
    }

    private func begin(_ input: Made90SurfaceLighting) {
        animationOrigin = nowProvider()
        lighting = input
        let frame = input.render(at: 0, using: &engine)
        lastFrame = frame
        controller.start(initialOutput: frame.output)
        refresh(from: controller.snapshot(), forceLive: true)
    }

    public func triggerPreview(_ request: AmbientPreviewRequest, config: AmbientLightingConfig) {
        guard lighting != nil else { return }
        engine.startPreview(request, at: elapsedSeconds(), config: config)
        syncNow()
    }

    public func syncNow() {
        let previous = lastFrame
        guard let frame = renderCurrentFrame() else { return }
        let state = controller.snapshot()
        // Native preview steps advance on the clock without polling for a keyboard.
        if state.active || frame.output != .releaseNative || previous?.output != .releaseNative {
            controller.apply(frame.output)
        }
        refresh(from: state, forceLive: !frame.needsAnimation || previous?.label != frame.label)
    }

    /// Evaluates the current source and waits for any due HID reports.
    public func syncAndSendNow() async {
        guard let frame = renderCurrentFrame() else { return }
        await controller.send(frame.output)
        refresh(from: controller.snapshot(), forceLive: true)
    }

    public func stop() {
        resetRuntimeState(clearBinding: true)
        controller.stop()
    }

    /// Synchronously flushes release and device close on application termination.
    public func stopSynchronously(timeoutMilliseconds: Int = 400) {
        resetRuntimeState(clearBinding: true)
        controller.stopSynchronously(timeoutMilliseconds: timeoutMilliseconds)
    }

    public func stopAndWait(timeout: Duration = .seconds(2)) async -> Bool {
        resetRuntimeState(clearBinding: true)
        return await controller.stopAndWait(timeout: timeout)
    }

    private func resetRuntimeState(clearBinding: Bool) {
        let callbacks = activeCallbacks
        lighting = nil
        sourceProvider = nil
        updateTimer(interval: nil)
        engine.reset()
        lastFrame = nil
        lastLiveMirrorAt = nil
        if clearBinding {
            boundStore?.unregisterSurface(self)
            boundStore = nil
            activeCallbacks = SurfaceCallbacks()
        }
        statusMessage = "灯带同步已关闭。"
        callbacks.statusSink?(statusMessage)
        callbacks.liveSink?(.inactive)
    }

    private func renderCurrentFrame() -> Made90SurfaceLighting.Frame? {
        if let sourceProvider {
            lighting = Made90SurfaceLighting(sourceProvider())
        }
        guard let lighting else { return nil }
        let frame = lighting.render(at: elapsedSeconds(), using: &engine)
        lastFrame = frame
        return frame
    }

    private func refresh(from snap: Made90LightingController.Snapshot, forceLive: Bool) {
        guard lighting != nil else { return }
        refreshStatusAndLiveMirror(from: snap, forceLive: forceLive)
        updateAnimationTimer(snap)
    }

    private func refreshStatusAndLiveMirror(from snap: Made90LightingController.Snapshot, forceLive: Bool) {
        if lighting == .off || lighting == .invalidColor {
            let reason = lighting == .off ? "灯效已关闭" : "颜色格式无效"
            let state = snap.active ? "正在恢复原厂灯效" : "使用原厂灯效"
            publishStatus("\(reason)，\(state)。")
            publishLive(
                AmbientLiveSnapshot(rgb: nil, label: lastFrame?.label ?? reason, hardwareActive: snap.active),
                force: true
            )
            return
        }

        if snap.active {
            let targetText = Self.localizedTargetLabel(snap.target) ?? "有线 USB"
            let modeText = lastFrame?.label ?? "—"
            let ackText = snap.ackFrameCount > 0 ? "固件已应答" : "已交给系统"
            let zonePrefix = snap.activeZone == .full
                ? "顶部 201 颗氛围灯 + 97 键状态灯已接管"
                : "顶部 201 颗氛围灯已接管"
            publishStatus("\(zonePrefix)（\(targetText) · \(modeText) · \(ackText)）。")
            publishLive(
                AmbientLiveSnapshot(rgb: lastFrame?.rgb, label: modeText, hardwareActive: true),
                force: forceLive
            )
            return
        }

        if snap.connected {
            let targetText = Self.localizedTargetLabel(snap.target) ?? "有线 USB"
            let modeText = lastFrame?.label ?? "原厂灯效"
            publishStatus("顶部氛围灯（\(targetText) · \(modeText)）。")
            publishLive(
                AmbientLiveSnapshot(rgb: nil, label: modeText, hardwareActive: false),
                force: true
            )
            return
        }

        if snap.candidateCount > 1 {
            publishStatus("检测到多台 MADE90，请只连接一台。")
        } else if snap.writeFailures > 0 {
            publishStatus("键盘灯同步失败，正在重试。")
        } else {
            publishStatus("请用 USB 或 2.4 GHz 接收器连接 MADE90。")
        }
        publishLive(
            AmbientLiveSnapshot(rgb: nil, label: "等待连接 MADE90", hardwareActive: false),
            force: true
        )
    }

    private func updateAnimationTimer(_ snapshot: Made90LightingController.Snapshot) {
        // A delayed ACK must not stop the timer before a transition's final frame.
        guard let frame = lastFrame, frame.needsAnimation else {
            updateTimer(interval: nil)
            return
        }
        if frame.output == .releaseNative {
            // The demo starts with idle, which may keep the device unopened.
            updateTimer(interval: 0.1)
        } else if snapshot.connected {
            updateTimer(interval: snapshot.target == .wireless24G ? 0.065 : 0.022)
        } else {
            updateTimer(interval: nil)
        }
    }

    private func updateTimer(interval: TimeInterval?) {
        if animationTimerInterval == interval { return }
        animationTimer?.invalidate()
        animationTimer = nil
        animationTimerInterval = interval
        guard let interval else { return }
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                self.syncNow()
            }
        }
        next.tolerance = 0.003
        animationTimer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func publishStatus(_ next: String) {
        guard statusMessage != next else { return }
        statusMessage = next
        activeCallbacks.statusSink?(next)
    }

    private func publishLive(_ snapshot: AmbientLiveSnapshot, force: Bool) {
        guard let liveSink = activeCallbacks.liveSink else { return }
        let visible = activeCallbacks.windowVisibleProvider?() ?? true
        if !visible {
            lastLiveMirrorAt = nil
            liveSink(AmbientLiveSnapshot(rgb: nil, label: snapshot.label, hardwareActive: snapshot.hardwareActive))
            return
        }
        let now = nowProvider()
        if !force,
           snapshot.rgb != nil,
           let last = lastLiveMirrorAt,
           last.duration(to: now) < .milliseconds(40) {
            return
        }
        lastLiveMirrorAt = snapshot.rgb == nil ? nil : now
        liveSink(snapshot)
    }

    private func elapsedSeconds() -> Double {
        let d = animationOrigin.duration(to: nowProvider())
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private static func localizedTargetLabel(_ target: Made90TransportTarget?) -> String? {
        switch target {
        case .wired: "有线 USB"
        case .wireless24G: "2.4G 无线"
        case nil: nil
        }
    }
}
