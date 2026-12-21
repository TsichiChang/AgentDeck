import Foundation
import Made90Lighting

public enum Made90AmbientSource: Equatable, Sendable {
    case off
    case solid(String)
    case dynamic(sessions: [DeckSession], config: AmbientLightingConfig)
}

/// AgentDeck's MADE90 `0xFF60` top lightbox adapter.
/// Bridges `DeckSession` state & `Made90AmbientEngine` spatial waveforms into `Made90LightingController`,
/// claiming only the 201-LED top ambient zone (`0x02`) and releasing takeover (`0x85(0)`) when idle
/// under `.releaseNative`, when disabled, or synchronously (`400ms`) on application exit.
@MainActor
public final class Made90LightingAdapter {
    public struct Snapshot: Equatable, Encodable, Sendable {
        public let candidateCount: Int
        public let connected: Bool
        public let active: Bool
        public let target: String?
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

    private var running = false
    private var currentSourceIsOff = false
    private var hadActiveHardwareBeforeOff = false
    private var lastDisplayLabel: String?
    private var lastRenderedRGB: [UInt8]?
    private var lastLiveMirrorAt: ContinuousClock.Instant?
    private var statusMessage = "顶部氛围灯接入未启用。"

    private var sourceProvider: (() -> Made90AmbientSource)?
    private var statusSink: ((String) -> Void)?
    private var liveSink: ((AmbientLiveSnapshot) -> Void)?
    private var windowVisibleProvider: (() -> Bool)?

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
                self?.handleControllerSnapshot(snap)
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
            currentMode: lastDisplayLabel,
            ackTakeoverCount: raw.ackTakeoverCount,
            ackZonesCount: raw.ackZonesCount,
            ackFrameCount: raw.ackFrameCount,
            ackRejectedCount: raw.ackRejectedCount,
            framesSent: raw.framesSent,
            writeFailures: raw.writeFailures,
            message: statusMessage
        )
    }

    func start(store: DeckStore, isWindowVisible: @escaping () -> Bool = { true }) {
        start(
            source: { [weak store] in
                guard let store else { return .off }
                let follow = store.preferences.followSlot
                if follow == -1 { return .off }
                if follow == SessionBoard.dynamicAmbient {
                    return .dynamic(sessions: store.sessions, config: store.preferences.lighting)
                }
                return store.frame.ambient.map { .solid($0) } ?? .off
            },
            status: { [weak store] in store?.ambientMessage = $0 },
            live: { [weak store] snapshot in store?.ambientLive.update(snapshot) },
            isWindowVisible: isWindowVisible
        )
    }

    public func start(
        source: @escaping () -> Made90AmbientSource,
        status: @escaping (String) -> Void,
        live: ((AmbientLiveSnapshot) -> Void)? = nil,
        isWindowVisible: (() -> Bool)? = nil
    ) {
        if running {
            stop()
        }
        sourceProvider = source
        statusSink = status
        liveSink = live
        windowVisibleProvider = isWindowVisible
        engine.reset()
        animationOrigin = nowProvider()
        lastLiveMirrorAt = nil
        lastDisplayLabel = nil
        lastRenderedRGB = nil
        currentSourceIsOff = false
        hadActiveHardwareBeforeOff = false
        running = true

        let evaluated = evaluateCurrentSource()
        controller.start(initialOutput: evaluated.output)
        updateAnimationTimer(source: evaluated.source, now: evaluated.now, controllerSnapshot: controller.snapshot())
    }

    public func triggerPreview(_ request: AmbientPreviewRequest, config: AmbientLightingConfig) {
        guard running else { return }
        let now = elapsedSeconds()
        engine.startPreview(request, at: now, config: config)
        syncNow()
    }

    public func syncNow() {
        guard running else { return }
        let evaluated = evaluateCurrentSource()
        controller.apply(evaluated.output)
        let snap = controller.snapshot()
        refreshStatusAndLiveMirror(from: snap, forceLive: evaluated.labelChanged)
        updateAnimationTimer(source: evaluated.source, now: evaluated.now, controllerSnapshot: snap)
    }

    /// Evaluates the current ambient source, transmits any due HID packets immediately, and updates status/live mirrors.
    public func syncAndSendNow() async {
        guard running else { return }
        let evaluated = evaluateCurrentSource()
        await controller.send(evaluated.output)
        let snap = controller.snapshot()
        refreshStatusAndLiveMirror(from: snap, forceLive: true)
        updateAnimationTimer(source: evaluated.source, now: evaluated.now, controllerSnapshot: snap)
    }

    public func stop() {
        running = false
        updateTimer(interval: nil)
        controller.stop()
        engine.reset()
        lastDisplayLabel = nil
        lastRenderedRGB = nil
        lastLiveMirrorAt = nil
        currentSourceIsOff = false
        hadActiveHardwareBeforeOff = false
        publishStatus("顶部氛围灯接入未启用。")
        liveSink?(.inactive)
        sourceProvider = nil
        statusSink = nil
        liveSink = nil
        windowVisibleProvider = nil
    }

    /// Synchronously flushes `0x85(0)` release and `IOHIDDeviceClose` within `timeoutMilliseconds` (`400ms` default).
    public func stopSynchronously(timeoutMilliseconds: Int = 400) {
        running = false
        updateTimer(interval: nil)
        controller.stopSynchronously(timeoutMilliseconds: timeoutMilliseconds)
        engine.reset()
        lastDisplayLabel = nil
        lastRenderedRGB = nil
        lastLiveMirrorAt = nil
        currentSourceIsOff = false
        hadActiveHardwareBeforeOff = false
        sourceProvider = nil
        statusSink = nil
        liveSink = nil
        windowVisibleProvider = nil
    }

    public func stopAndWait(timeout: Duration = .seconds(2)) async -> Bool {
        running = false
        updateTimer(interval: nil)
        let closed = await controller.stopAndWait(timeout: timeout)
        engine.reset()
        lastDisplayLabel = nil
        lastRenderedRGB = nil
        lastLiveMirrorAt = nil
        currentSourceIsOff = false
        hadActiveHardwareBeforeOff = false
        publishStatus("顶部氛围灯接入未启用。")
        liveSink?(.inactive)
        sourceProvider = nil
        statusSink = nil
        liveSink = nil
        windowVisibleProvider = nil
        return closed
    }

    // MARK: - Internal Coordination

    private struct EvaluatedOutput {
        let source: Made90AmbientSource
        let now: Double
        let output: Made90LightingOutput
        let labelChanged: Bool
    }

    private func evaluateCurrentSource() -> EvaluatedOutput {
        let source = sourceProvider?() ?? .off
        let now = elapsedSeconds()
        let previousLabel = lastDisplayLabel

        switch source {
        case .off:
            if !currentSourceIsOff {
                hadActiveHardwareBeforeOff = controller.snapshot().active || controller.snapshot().connected
            }
            currentSourceIsOff = true
            lastDisplayLabel = "已关闭 · 键盘原生灯效"
            lastRenderedRGB = nil
            return EvaluatedOutput(
                source: source,
                now: now,
                output: .releaseNative,
                labelChanged: previousLabel != lastDisplayLabel
            )

        case .solid(let rawHex):
            currentSourceIsOff = false
            guard let cleanHex = DeckFrame.normalizedHex(rawHex),
                  let frame = try? Made90AmbientFrame.solid(hex: cleanHex) else {
                lastDisplayLabel = "颜色格式无效"
                lastRenderedRGB = nil
                return EvaluatedOutput(
                    source: source,
                    now: now,
                    output: .releaseNative,
                    labelChanged: previousLabel != lastDisplayLabel
                )
            }
            let label = "单色跟随 #\(cleanHex)"
            lastDisplayLabel = label
            lastRenderedRGB = frame.rgbBytes
            return EvaluatedOutput(
                source: source,
                now: now,
                output: .ambient(frame),
                labelChanged: previousLabel != label
            )

        case .dynamic(let sessions, let config):
            currentSourceIsOff = false
            engine.observeIfChanged(sessions: sessions, now: now)
            let rendered = engine.render(at: now, config: config)
            switch rendered {
            case .releaseNative:
                lastDisplayLabel = rendered.statusLabel
                lastRenderedRGB = nil
                return EvaluatedOutput(
                    source: source,
                    now: now,
                    output: .releaseNative,
                    labelChanged: previousLabel != rendered.statusLabel
                )

            case .frame(_, _, let rgb):
                let label = engine.isPreviewActive ? "预览 · \(rendered.statusLabel)" : rendered.statusLabel
                lastDisplayLabel = label
                lastRenderedRGB = rgb
                guard let frame = try? Made90AmbientFrame(rgbBytes: rgb) else {
                    return EvaluatedOutput(
                        source: source,
                        now: now,
                        output: .releaseNative,
                        labelChanged: previousLabel != label
                    )
                }
                return EvaluatedOutput(
                    source: source,
                    now: now,
                    output: .ambient(frame),
                    labelChanged: previousLabel != label
                )
            }
        }
    }

    private func handleControllerSnapshot(_ snap: Made90LightingController.Snapshot) {
        guard running else { return }
        refreshStatusAndLiveMirror(from: snap, forceLive: true)
        if let source = sourceProvider?() {
            updateAnimationTimer(source: source, now: elapsedSeconds(), controllerSnapshot: snap)
        }
    }

    private func refreshStatusAndLiveMirror(from snap: Made90LightingController.Snapshot, forceLive: Bool) {
        guard running else { return }

        if currentSourceIsOff {
            let msg = hadActiveHardwareBeforeOff
                ? "氛围灯跟随已关闭；已交还键盘原生灯效。"
                : "氛围灯跟随已关闭；已保持键盘原生灯效。"
            publishStatus(msg)
            publishLive(
                AmbientLiveSnapshot(rgb: nil, label: "已关闭 · 键盘原生灯效", hardwareActive: false),
                force: true
            )
            return
        }

        if snap.active {
            let targetText = Self.localizedTargetLabel(snap.target) ?? "有线 USB"
            let modeText = lastDisplayLabel ?? "—"
            let ackText = snap.ackFrameCount > 0 ? "固件已应答" : "已交给系统"
            publishStatus("顶部 201 颗氛围灯已接管（\(targetText) · \(modeText) · \(ackText)）。")
            publishLive(
                AmbientLiveSnapshot(rgb: lastRenderedRGB, label: modeText, hardwareActive: true),
                force: forceLive
            )
            return
        }

        if snap.connected {
            let targetText = Self.localizedTargetLabel(snap.target) ?? "有线 USB"
            let modeText = lastDisplayLabel ?? "交还原生灯效"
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

    private func updateAnimationTimer(
        source: Made90AmbientSource,
        now: Double,
        controllerSnapshot: Made90LightingController.Snapshot
    ) {
        guard running, controllerSnapshot.connected else {
            updateTimer(interval: nil)
            return
        }
        switch source {
        case .off, .solid:
            updateTimer(interval: nil)
        case .dynamic(_, let config):
            if engine.needsAnimation(at: now, config: config) {
                let interval: TimeInterval = controllerSnapshot.target == .wireless24G ? 0.065 : 0.022
                updateTimer(interval: interval)
            } else {
                updateTimer(interval: nil)
            }
        }
    }

    private func updateTimer(interval: TimeInterval?) {
        if animationTimerInterval == interval { return }
        animationTimer?.invalidate()
        animationTimer = nil
        animationTimerInterval = interval
        guard let interval else { return }
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncNow()
            }
        }
        next.tolerance = 0.003
        animationTimer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func publishStatus(_ next: String) {
        guard statusMessage != next else { return }
        statusMessage = next
        statusSink?(next)
    }

    private func publishLive(_ snapshot: AmbientLiveSnapshot, force: Bool) {
        guard let liveSink else { return }
        let visible = windowVisibleProvider?() ?? true
        if !visible {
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
        if snapshot.rgb != nil {
            lastLiveMirrorAt = now
        }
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

    private static func demoSession(id: String, status: String, pending: Int? = nil) -> DeckSession {
        DeckSession(
            thread: T3Thread(
                threadId: id,
                projectId: "demo",
                title: id,
                link: nil,
                status: status,
                model: nil,
                providerInstanceId: nil,
                updatedAt: nil,
                pinned: false,
                settled: false,
                blockedOnThreadWait: false,
                pendingRequestCount: pending,
                archived: false
            ),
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

        sessions = [demoSession(id: "run-1", status: "running", pending: 0)]
        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(stepMs))

        sessions = [
            demoSession(id: "run-1", status: "running", pending: 0),
            demoSession(id: "wait-1", status: "running", pending: 1)
        ]
        await controller.syncAndSendNow()
        await stepSleep(.milliseconds(stepMs))

        sessions = [
            demoSession(id: "run-1", status: "running", pending: 0),
            demoSession(id: "wait-1", status: "running", pending: 1),
            demoSession(id: "err-1", status: "failed", pending: 0)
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

/// Read-only HID diagnostics delegated completely to `Made90HIDDiagnostics` (`openedDevices == 0`).
public enum AgentDeckDiagnostics {
    public static func made90DoctorJSON(interfaces: [Made90HIDInterfaceInfo]? = nil) throws -> Data {
        try Made90HIDDiagnostics.diagnoseJSON(interfaces: interfaces)
    }

    public static func listHIDJSON() throws -> Data {
        try Made90HIDDiagnostics.listInterfacesJSON()
    }
}

public enum AgentDeckCLI {
    public enum Action: Equatable, Sendable {
        case launchApp
        case ambientCheck(Made90AmbientCheck.Options)
        case made90Doctor
        case listHID
        case probe(projectPath: String)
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

        if let probeIndex = userArgs.firstIndex(of: "--probe") {
            guard userArgs.count == 2, probeIndex == 0 else {
                return .invalidUsage("Usage: AgentDeck --probe <project-path>")
            }
            return .probe(projectPath: userArgs[1])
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
                    "Unknown or retired option: \(arg)\nSupported CLI flags: --made90-doctor | --list-hid | --made90-ambient-check [--seconds 1...20] | --probe <path> | --project <path>"
                )
            } else {
                index += 1
            }
        }
        return .launchApp
    }
}
