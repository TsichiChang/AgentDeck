import Foundation
import Made90Lighting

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
    private var statusMessage = "顶部氛围灯接入未启用。"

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
        statusMessage = "顶部氛围灯接入未启用。"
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
            let reason = lighting == .off ? "氛围灯跟随已关闭" : "颜色格式无效"
            let state = snap.active ? "正在交还键盘原生灯效" : "使用键盘原生灯效"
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
            let modeText = lastFrame?.label ?? "交还原生灯效"
            publishStatus("顶部氛围灯（\(targetText) · \(modeText)）。")
            publishLive(
                AmbientLiveSnapshot(rgb: nil, label: modeText, hardwareActive: false),
                force: true
            )
            return
        }

        if snap.candidateCount > 1 {
            publishStatus("检测到多个 MADE90 氛围灯接口；请只连接一把键盘。")
        } else if snap.writeFailures > 0 {
            publishStatus("顶部氛围灯发送失败，等待重试。")
        } else {
            publishStatus("等待 MADE90 顶部氛围灯接口（0xFF60，需有线或 2.4G）。")
        }
        publishLive(
            AmbientLiveSnapshot(rgb: nil, label: "等待 MADE90 接入", hardwareActive: false),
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

/// Standalone CLI self-check for MADE90's 201-LED top ambient lightbox (`0xFF60 / 0x61`),
/// powered by `Made90LightingAdapter` + `Made90LightingController`.
public enum Made90AmbientCheck {
    public struct Options: Equatable, Sendable {
        public let seconds: Int

        public init?(arguments: [String]) {
            var seconds = 8
            var seen = Set<String>()
            var index = 0
            while index < arguments.count {
                let arg = arguments[index]
                index += 1
                guard seen.insert(arg).inserted else { return nil }
                switch arg {
                case "--made90-ambient-check":
                    break
                case "--seconds":
                    guard index < arguments.count,
                          let count = Int(arguments[index]),
                          (1...20).contains(count) else {
                        return nil
                    }
                    seconds = count
                    index += 1
                default:
                    return nil
                }
            }
            guard seen.contains("--made90-ambient-check") else { return nil }
            self.seconds = seconds
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func demoSession(id: String, state: DeckState) -> DeckSession {
        DeckSession(
            sessionId: "claude:\(id)",
            harness: .claude,
            state: state,
            title: id,
            project: DeckProject(path: "/tmp/demo")
        )
    }

    @MainActor
    public static func run(
        _ options: Options,
        transport: any Made90HIDTransport = IOKitMade90HIDTransport(),
        nowProvider: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        stepSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> Int32 {
        let controller = Made90LightingAdapter(transport: transport, nowProvider: nowProvider)
        var sessions: [DeckSession] = []
        log("MADE90 顶部 201 颗氛围灯动效验证（\(options.seconds) 秒）：白色慢呼吸 → 蓝色左右往返呼吸 → 黄色快呼吸 → 红色闪烁 5 次（亮 0.5s/停 0.25s），结束后自动恢复原灯效。")
        controller.start(
            source: { .dynamic(sessions: sessions, config: .standard) },
            status: { log($0) }
        )
        let stepMs = max(350, (options.seconds * 1000) / 4)

        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(stepMs))

        sessions = [demoSession(id: "run-1", state: .working)]
        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(stepMs))

        sessions = [
            demoSession(id: "run-1", state: .working),
            demoSession(id: "wait-1", state: .waitingInput)
        ]
        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(stepMs))

        sessions = [
            demoSession(id: "run-1", state: .working),
            demoSession(id: "wait-1", state: .waitingInput),
            demoSession(id: "err-1", state: .error)
        ]
        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(max(4400, stepMs)))

        let result = controller.snapshot()
        let closed = await controller.stopAndWait()
        let passed = result.active
            && closed
            && result.writeFailures == 0
            && result.ackRejectedCount == 0
            && result.ackFrameCount > 0

        struct Output: Encodable {
            let passed: Bool
            let closed: Bool
            let result: Made90LightingAdapter.Snapshot
        }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            FileHandle.standardOutput.write(
                try encoder.encode(Output(passed: passed, closed: closed, result: result))
            )
            print()
            return passed ? 0 : 1
        } catch {
            log("无法生成顶部氛围灯诊断结果：\(error.localizedDescription)")
            return 1
        }
    }
}

public enum AgentDeckCLI {
    public enum Action: Equatable, Sendable {
        case launchApp
        case ambientCheck(Made90AmbientCheck.Options)
        case made90Doctor
        case listHID
        case invalidUsage(String)
    }

    public static func parseAction(arguments: [String]) -> Action {
        let userArgs = Array(arguments.dropFirst())
        if userArgs.isEmpty {
            return .launchApp
        }

        if userArgs.contains("--made90-ambient-check") {
            guard let options = Made90AmbientCheck.Options(arguments: userArgs) else {
                return .invalidUsage("Usage: AgentDeck --made90-ambient-check [--seconds 1...20]")
            }
            return .ambientCheck(options)
        }

        if userArgs == ["--made90-doctor"] {
            return .made90Doctor
        }

        if userArgs == ["--list-hid"] {
            return .listHID
        }

        // Allow GUI launch flags (--project <path> and macOS Finder/AppKit single-dash system flags),
        // while rejecting any unknown or retired `--*` CLI flags so headless invocations never enter NSApplication.run().
        var index = 0
        while index < userArgs.count {
            let arg = userArgs[index]
            if arg == "--project" {
                guard index + 1 < userArgs.count, !userArgs[index + 1].hasPrefix("--") else {
                    return .invalidUsage("Usage: AgentDeck [--project <project-path>]")
                }
                index += 2
            } else if arg.hasPrefix("--") {
                return .invalidUsage(
                    "Unknown or retired option: \(arg)\nSupported CLI flags: --made90-doctor | --list-hid | --made90-ambient-check [--seconds 1...20] | --project <path>"
                )
            } else {
                index += 1
            }
        }
        return .launchApp
    }
}
