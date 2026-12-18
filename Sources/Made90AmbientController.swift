import Foundation
@preconcurrency import IOKit
@preconcurrency import IOKit.hid

enum Made90AmbientSource {
    case off
    case solid(String)
    case dynamic(sessions: [DeckSession], config: AmbientLightingConfig)
}

/// Opt-in IOKit transport for the MADE90 201-LED top ambient light bar over
/// MelGeek's Raw HID interface (`UsagePage 0xFF60 / Usage 0x61`).
/// Only claims the ambient zone (`0x02`) so Codex A1-A6 key LEDs and ordinary
/// key backlights remain untouched. Always releases takeover (`0x85 0x00`)
/// when disabled, stopped, when ambient follow is off, or when an active state
/// is configured to `.releaseNative`.
@MainActor final class Made90AmbientController {
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private final class InputBuffer: @unchecked Sendable {
        let bytes: UnsafeMutablePointer<UInt8>
        let count: Int
        init(count: Int) { self.count = count; bytes = .allocate(capacity: count) }
        deinit { bytes.deallocate() }
    }
    private var buffer: InputBuffer?
    private var timer: Timer?
    private var timerInterval: TimeInterval?
    private var blockedDevice: IOHIDDevice?
    private var generation = 0
    private var writing = false
    private var closing = false
    private var takenOver = false
    private var target: Made90LightingPreview.Target = .wired
    private var lastSolidColor: String?
    private var lastSentRGB: [UInt8]?
    private var lastDynamicState: AmbientStateKey?
    private var lastDisplayLabel: String?
    private var lastFrameStart: ContinuousClock.Instant?
    private var lastWriteAt: ContinuousClock.Instant?
    private var lastDiscoveryCheck: ContinuousClock.Instant?
    private var lastLiveMirrorAt: ContinuousClock.Instant?
    private var animationOrigin = ContinuousClock.now
    private var engine = Made90AmbientEngine()
    private struct ObservedSession: Equatable {
        let id: String
        let state: DeckState
        let stale: Bool
        let settled: Bool
    }
    private var lastObservedSessions: [ObservedSession] = []
    private var hasObservedSessions = false
    private final class WriteCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    private var writeCancellation = WriteCancellation()
    private let writes = DispatchQueue(label: "AgentDeck.MADE90.Ambient")
    private var sourceProvider: (() -> Made90AmbientSource)?
    private var statusSink: ((String) -> Void)?
    private var liveSink: ((AmbientLiveSnapshot) -> Void)?
    private var windowVisibleProvider: (() -> Bool)?
    private var statusMessage = "顶部氛围灯接入未启用。"
    private var candidateCount = 0
    private var ackTakeoverCount = 0
    private var ackZonesCount = 0
    private var ackFrameCount = 0
    private var ackRejectedCount = 0
    private var framesSent = 0
    private var writeFailures = 0

    struct Snapshot: Encodable {
        let candidateCount: Int
        let active: Bool
        let target: String?
        let currentMode: String?
        let ackTakeoverCount: Int
        let ackZonesCount: Int
        let ackFrameCount: Int
        let ackRejectedCount: Int
        let framesSent: Int
        let writeFailures: Int
        let message: String
    }

    func snapshot() -> Snapshot {
        Snapshot(candidateCount: candidateCount, active: device != nil && takenOver,
                 target: device != nil ? target.label : nil, currentMode: lastDisplayLabel,
                 ackTakeoverCount: ackTakeoverCount, ackZonesCount: ackZonesCount,
                 ackFrameCount: ackFrameCount, ackRejectedCount: ackRejectedCount,
                 framesSent: framesSent, writeFailures: writeFailures, message: statusMessage)
    }

    func start(store: DeckStore, isWindowVisible: @escaping () -> Bool = { true }) {
        start(source: { [weak store] in
            guard let store else { return .off }
            let follow = store.preferences.followSlot
            if follow == -1 { return .off }
            if follow == SessionBoard.dynamicAmbient {
                return .dynamic(sessions: store.sessions, config: store.preferences.lighting)
            }
            return store.frame.ambient.map { .solid($0) } ?? .off
        }, status: { [weak store] in store?.ambientMessage = $0 },
        live: { [weak store] snapshot in store?.ambientLive.update(snapshot) },
        isWindowVisible: isWindowVisible)
    }

    func start(color: @escaping () -> String?, status: @escaping (String) -> Void) {
        start(source: { color().map { .solid($0) } ?? .off }, status: status, live: nil)
    }

    func start(source: @escaping () -> Made90AmbientSource, status: @escaping (String) -> Void,
               live: ((AmbientLiveSnapshot) -> Void)? = nil,
               isWindowVisible: (() -> Bool)? = nil) {
        stop()
        sourceProvider = source
        statusSink = status
        liveSink = live
        windowVisibleProvider = isWindowVisible
        engine.reset()
        lastObservedSessions.removeAll()
        hasObservedSessions = false
        animationOrigin = .now
        lastDiscoveryCheck = nil
        lastLiveMirrorAt = nil
        candidateCount = 0; ackTakeoverCount = 0; ackZonesCount = 0; ackFrameCount = 0
        ackRejectedCount = 0; framesSent = 0; writeFailures = 0
        let next = Self.discoveryManager()
        IOHIDManagerScheduleWithRunLoop(next, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        manager = next
        tick(forceDiscovery: true)
    }

    private func updateTimer(interval: TimeInterval?) {
        if timerInterval == interval { return }
        timer?.invalidate()
        timer = nil
        timerInterval = interval
        guard let interval else { return }
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(forceDiscovery: false) }
        }
        next.tolerance = interval >= 0.5 ? interval * 0.2 : 0.002
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func observeIfNeeded(_ sessions: [DeckSession], now: Double) {
        var changed = !hasObservedSessions || sessions.count != lastObservedSessions.count
        if !changed {
            for (index, session) in sessions.enumerated() {
                let prev = lastObservedSessions[index]
                if prev.id != session.id
                    || prev.state != session.state
                    || prev.stale != session.stale
                    || prev.settled != (session.thread.settled ?? false) {
                    changed = true
                    break
                }
            }
        }
        guard changed else { return }
        hasObservedSessions = true
        lastObservedSessions = sessions.map {
            ObservedSession(id: $0.id, state: $0.state, stale: $0.stale, settled: $0.thread.settled ?? false)
        }
        engine.observe(sessions: sessions, now: now)
    }

    private func publishLive(_ snapshot: AmbientLiveSnapshot, force: Bool = false) {
        guard let liveSink else { return }
        let visible = windowVisibleProvider?() ?? true
        if !visible {
            // Keep hardwareActive / label accurate for badges without pushing 603-byte RGB frames to a hidden window.
            liveSink(AmbientLiveSnapshot(rgb: nil, label: snapshot.label, hardwareActive: snapshot.hardwareActive))
            return
        }
        if !force, snapshot.rgb != nil, let last = lastLiveMirrorAt, last.duration(to: .now) < .milliseconds(40) {
            return
        }
        if snapshot.rgb != nil { lastLiveMirrorAt = .now }
        liveSink(snapshot)
    }

    func triggerPreview(_ request: AmbientPreviewRequest, config: AmbientLightingConfig) {
        let now = elapsedSeconds()
        engine.startPreview(request, at: now, config: config)
        tick(forceDiscovery: true)
    }

    func syncNow() {
        tick(forceDiscovery: true)
    }

    func stop() {
        updateTimer(interval: nil)
        closeDevice(releaseLighting: true, waitSynchronously: false)
        if let manager { IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        manager = nil; blockedDevice = nil
        engine.reset()
        lastObservedSessions.removeAll()
        hasObservedSessions = false
        publish("顶部氛围灯接入未启用。")
        liveSink?(.inactive)
        sourceProvider = nil; statusSink = nil; liveSink = nil; windowVisibleProvider = nil
    }

    /// Best-effort synchronous release for application termination so the
    /// keyboard immediately returns to its onboard ambient lighting.
    func stopSynchronously() {
        updateTimer(interval: nil)
        closeDevice(releaseLighting: true, waitSynchronously: true)
        if let manager { IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        manager = nil; blockedDevice = nil
        engine.reset()
        lastObservedSessions.removeAll()
        hasObservedSessions = false
        sourceProvider = nil; statusSink = nil; liveSink = nil; windowVisibleProvider = nil
    }

    func stopAndWait() async -> Bool {
        stop()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while closing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !closing
    }

    private func elapsedSeconds() -> Double {
        let d = animationOrigin.duration(to: .now)
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private func publish(_ message: String) {
        guard message != statusMessage else { return }
        statusMessage = message
        statusSink?(message)
    }

    private func desiredTimerInterval(source: Made90AmbientSource, now: Double) -> TimeInterval? {
        switch source {
        case .off:
            return nil
        case .solid:
            guard device != nil else { return 1.5 }
            return 0.55
        case .dynamic(_, let config):
            guard device != nil else { return 1.5 }
            if engine.needsAnimation(at: now, config: config) {
                return target == .wired ? 0.022 : 0.065
            }
            if let state = engine.activeState(at: now, config: config),
               config.rule(for: state).style == .releaseNative {
                return 2.0
            }
            return 0.70
        }
    }

    private func tick(forceDiscovery: Bool) {
        guard let manager, let sourceProvider, !closing else { return }
        let source = sourceProvider()
        if case .off = source {
            if device != nil {
                closeDevice(releaseLighting: true, waitSynchronously: false)
                publish("氛围灯跟随已关闭；已交还键盘原生灯效。")
            } else {
                publish("氛围灯跟随已关闭；已保持键盘原生灯效。")
            }
            publishLive(AmbientLiveSnapshot(rgb: nil, label: "已关闭 · 键盘原生灯效", hardwareActive: false), force: true)
            updateTimer(interval: nil)
            return
        }

        let now = elapsedSeconds()
        if case .dynamic(let sessions, _) = source {
            observeIfNeeded(sessions, now: now)
        }

        let discoveryInterval: Duration = device == nil ? .milliseconds(1400) : .milliseconds(2000)
        let shouldCheckDevices = forceDiscovery
            || (lastDiscoveryCheck.map { $0.duration(to: .now) >= discoveryInterval } ?? true)
        if shouldCheckDevices {
            lastDiscoveryCheck = .now
            let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
            if let blockedDevice, !devices.contains(blockedDevice) { self.blockedDevice = nil }

            if let device {
                if !devices.contains(device) {
                    candidateCount = 0
                    closeDevice(releaseLighting: false, waitSynchronously: false)
                    publish("MADE90 顶部氛围灯已断开，等待重新接入。")
                    publishLive(AmbientLiveSnapshot(rgb: nil, label: "键盘已断开", hardwareActive: false), force: true)
                    updateTimer(interval: 1.5)
                    return
                }
            } else {
                let candidates = devices.filter { Self.identity($0).matches }
                candidateCount = candidates.count
                guard !candidates.isEmpty else {
                    publish("等待 MADE90 顶部氛围灯接口（0xFF60，需有线或 2.4G）。")
                    publishLive(AmbientLiveSnapshot(rgb: nil, label: "等待 MADE90 接入", hardwareActive: false), force: true)
                    updateTimer(interval: 1.5)
                    return
                }
                guard candidates.count == 1, let candidate = candidates.first else {
                    publish("检测到多个 MADE90 氛围灯接口；请只连接一把键盘。")
                    updateTimer(interval: 1.5)
                    return
                }
                guard candidate != blockedDevice else {
                    updateTimer(interval: 1.5)
                    return
                }
                open(candidate, source: source, now: now)
                updateTimer(interval: desiredTimerInterval(source: source, now: now))
                return
            }
        }

        updateTimer(interval: desiredTimerInterval(source: source, now: now))
        guard device != nil, !writing else { return }
        renderIfNeeded(source: source, now: now)
    }

    private func renderIfNeeded(source: Made90AmbientSource, now: Double) {
        switch source {
        case .off:
            return
        case .solid(let colorHex):
            let needsKeepalive = lastWriteAt.map { $0.duration(to: .now) >= .milliseconds(550) } ?? true
            guard !takenOver || lastSolidColor != colorHex || lastDynamicState != nil || needsKeepalive else {
                if let rgb = lastSentRGB, let label = lastDisplayLabel {
                    publishLive(AmbientLiveSnapshot(rgb: rgb, label: label, hardwareActive: true), force: false)
                }
                return
            }
            do {
                let rgb = Self.solidRGBBytes(colorHex)
                let packets = try Made90LightingPreview.ambientReports(colorHex: colorHex, target: target)
                sendFrame(rgbPackets: packets, solidColor: colorHex, rgb: rgb, state: nil, displayLabel: "单色跟随 #\(colorHex.uppercased())")
            } catch {
                publish("生成 MADE90 顶部氛围灯数据失败。")
            }
        case .dynamic(_, let config):
            let currentState = engine.activeState(at: now, config: config)
            let frameInterval: Duration = target == .wired ? .milliseconds(18) : .milliseconds(65)
            let due = lastFrameStart.map { $0.duration(to: .now) >= frameInterval } ?? true
            guard !takenOver || lastDynamicState != currentState || due else { return }
            let output = engine.render(at: now, config: config)
            switch output {
            case .releaseNative:
                lastDynamicState = currentState
                lastDisplayLabel = output.statusLabel
                if takenOver {
                    releaseTakeoverKeepingOpen(label: output.statusLabel)
                } else {
                    publish("顶部氛围灯（\(target.label) · \(output.statusLabel)）。")
                    publishLive(AmbientLiveSnapshot(rgb: nil, label: output.statusLabel, hardwareActive: false), force: true)
                }
            case .frame(let state, _, let rgb):
                let keepaliveDue = lastWriteAt.map { $0.duration(to: .now) >= .milliseconds(700) } ?? true
                if takenOver && lastDynamicState == state && lastSentRGB == rgb && !keepaliveDue {
                    let label = engine.isPreviewActive ? "预览 · \(output.statusLabel)" : output.statusLabel
                    publishLive(AmbientLiveSnapshot(rgb: rgb, label: label, hardwareActive: true), force: false)
                    return
                }
                do {
                    let packets = try Made90LightingPreview.ambientReports(rgb: rgb, target: target)
                    let label = engine.isPreviewActive ? "预览 · \(output.statusLabel)" : output.statusLabel
                    sendFrame(rgbPackets: packets, solidColor: nil, rgb: rgb, state: state, displayLabel: label)
                } catch {
                    publish("生成 MADE90 顶部氛围灯动效失败。")
                }
            }
        }
    }

    private func releaseTakeoverKeepingOpen(label: String) {
        guard let device, takenOver, !writing else { return }
        writing = true
        let token = generation
        let cancellation = writeCancellation
        let releasePacket = Made90LightingPreview.takeover(false, target: target)
        writes.async { [weak self] in
            guard !cancellation.isCancelled else { return }
            let result = releasePacket.withUnsafeBytes { raw in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, raw.bindMemory(to: UInt8.self).baseAddress!, releasePacket.count)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.writing = false
                if result == kIOReturnSuccess {
                    self.takenOver = false
                    self.lastSentRGB = nil
                    self.lastSolidColor = nil
                    self.lastWriteAt = nil
                    self.publish("顶部氛围灯（\(self.target.label) · \(label)）。")
                    self.publishLive(AmbientLiveSnapshot(rgb: nil, label: label, hardwareActive: false), force: true)
                }
            }
        }
    }

    private static func discoveryManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let filters = Made90HardwareIdentity.candidateVendors.map { [kIOHIDVendorIDKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, filters as CFArray)
        return manager
    }

    static func hasRawLightingCollection(_ device: IOHIDDevice) -> Bool {
        func number(_ key: String) -> Int { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0 }
        return number(kIOHIDPrimaryUsagePageKey) == Made90LightingPreview.rawUsagePage
            && number(kIOHIDPrimaryUsageKey) == Made90LightingPreview.rawUsage
            && number(kIOHIDMaxOutputReportSizeKey) >= 64
            && number(kIOHIDMaxInputReportSizeKey) >= 64
    }

    static func identity(_ device: IOHIDDevice) -> Made90AmbientIdentity {
        func number(_ key: String) -> Int { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0 }
        func text(_ key: String) -> String { IOHIDDeviceGetProperty(device, key as CFString) as? String ?? "" }
        return Made90AmbientIdentity(vendorID: number(kIOHIDVendorIDKey),
                                     productID: number(kIOHIDProductIDKey),
                                     manufacturer: text(kIOHIDManufacturerKey),
                                     product: text(kIOHIDProductKey),
                                     transport: text(kIOHIDTransportKey),
                                     hasRawLightingCollection: hasRawLightingCollection(device))
    }

    private func open(_ candidate: IOHIDDevice, source: Made90AmbientSource, now: Double) {
        let id = Self.identity(candidate)
        let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            blockedDevice = candidate
            publish("无法打开 MADE90 顶部氛围灯接口（\(result)）。请关闭 HIVE 等灯控程序后重试。")
            return
        }
        device = candidate
        target = id.target
        takenOver = false
        lastSolidColor = nil
        lastSentRGB = nil
        lastDynamicState = nil
        lastDisplayLabel = nil
        lastFrameStart = nil
        lastWriteAt = nil
        let maxReport = (IOHIDDeviceGetProperty(candidate, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 64
        let newBuffer = InputBuffer(count: max(64, maxReport))
        buffer = newBuffer
        IOHIDDeviceRegisterInputReportCallback(candidate, newBuffer.bytes, newBuffer.count, { context, result, _, type, _, bytes, length in
            guard let context, result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                  length >= 12 else { return }
            let owner = Unmanaged<Made90AmbientController>.fromOpaque(context).takeUnretainedValue()
            let report = Data(bytes: bytes, count: length)
            MainActor.assumeIsolated { owner.receiveAck(report) }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(candidate, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        publish("已发现 MADE90 顶部氛围灯（\(target.label)），正在接管顶部光幕…")
        renderIfNeeded(source: source, now: now)
    }

    private func receiveAck(_ report: Data) {
        guard device != nil else { return }
        switch Made90LightingPreview.parseAck(report, command: Made90LightingPreview.cmdTakeover, target: target) {
        case .ok: ackTakeoverCount += 1; updateConnectedStatus(); return
        case .rejected: ackRejectedCount += 1; return
        case .ignore: break
        }
        switch Made90LightingPreview.parseAck(report, command: Made90LightingPreview.cmdSetZones, target: target) {
        case .ok: ackZonesCount += 1; updateConnectedStatus(); return
        case .rejected: ackRejectedCount += 1; return
        case .ignore: break
        }
        switch Made90LightingPreview.parseAck(report, command: Made90LightingPreview.cmdRGBChunk, target: target) {
        case .ok: ackFrameCount += 1; updateConnectedStatus(); return
        case .rejected: ackRejectedCount += 1; return
        case .ignore: break
        }
    }

    private func updateConnectedStatus() {
        guard device != nil, takenOver else { return }
        let modeText = lastDisplayLabel ?? "—"
        let ackNote = ackFrameCount > 0 ? "固件已应答" : "已交给系统"
        publish("顶部 201 颗氛围灯已接管（\(target.label) · \(modeText) · \(ackNote)）。")
    }

    private func sendFrame(rgbPackets: [Data], solidColor: String?, rgb: [UInt8]?, state: AmbientStateKey?, displayLabel: String) {
        guard let device, !writing else { return }
        let activating = !takenOver
        var packets: [Data] = []
        if activating {
            packets.append(Made90LightingPreview.takeover(true, target: target))
            packets.append(Made90LightingPreview.setZones(keys: false, ambient: true, target: target))
        }
        packets += rgbPackets

        writing = true
        lastFrameStart = .now
        let token = generation
        let cancellation = writeCancellation
        let activeTarget = target
        writes.async { [weak self] in
            var result: IOReturn = kIOReturnSuccess
            var sentTakeover = false
            for (index, packet) in packets.enumerated() {
                guard !cancellation.isCancelled else { return }
                result = packet.withUnsafeBytes { raw in
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, raw.bindMemory(to: UInt8.self).baseAddress!, packet.count)
                }
                if activating && index == 0 && result == kIOReturnSuccess { sentTakeover = true }
                if result != kIOReturnSuccess { break }
            }
            if activating && sentTakeover && result != kIOReturnSuccess && !cancellation.isCancelled {
                let release = Made90LightingPreview.takeover(false, target: activeTarget)
                _ = release.withUnsafeBytes { raw in
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, raw.bindMemory(to: UInt8.self).baseAddress!, release.count)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.writing = false
                if result == kIOReturnSuccess {
                    let stateChanged = activating || self.lastDisplayLabel != displayLabel
                    if activating { self.takenOver = true }
                    self.lastSolidColor = solidColor
                    self.lastSentRGB = rgb
                    self.lastDynamicState = state
                    self.lastDisplayLabel = displayLabel
                    self.lastWriteAt = .now
                    self.framesSent += 1
                    self.updateConnectedStatus()
                    self.publishLive(AmbientLiveSnapshot(rgb: rgb, label: displayLabel, hardwareActive: true), force: stateChanged)
                    if let source = self.sourceProvider?(), case .off = source {
                        self.tick(forceDiscovery: false)
                    }
                } else {
                    self.writeFailures += 1
                    self.publish("顶部氛围灯发送失败（\(result)），等待重试。")
                    if self.writeFailures >= 3 {
                        self.blockedDevice = self.device
                        self.closeDevice(releaseLighting: false, waitSynchronously: false)
                    }
                }
            }
        }
    }

    private func closeDevice(releaseLighting: Bool, waitSynchronously: Bool) {
        writeCancellation.cancel()
        writeCancellation = WriteCancellation()
        generation += 1; writing = false
        let shouldRelease = releaseLighting && takenOver
        let activeTarget = target
        takenOver = false; lastSolidColor = nil; lastSentRGB = nil; lastDynamicState = nil; lastDisplayLabel = nil; lastFrameStart = nil; lastWriteAt = nil
        guard let device else { return }
        self.device = nil
        let oldBuffer = buffer
        buffer = nil
        if let oldBuffer {
            IOHIDDeviceRegisterInputReportCallback(device, oldBuffer.bytes, oldBuffer.count, nil, nil)
        }
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        closing = true
        let releasePacket = shouldRelease ? Made90LightingPreview.takeover(false, target: activeTarget) : nil
        let done = waitSynchronously ? DispatchSemaphore(value: 0) : nil
        writes.async { [weak self] in
            withExtendedLifetime(oldBuffer) {
                if let releasePacket {
                    _ = releasePacket.withUnsafeBytes { raw in
                        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, raw.bindMemory(to: UInt8.self).baseAddress!, releasePacket.count)
                    }
                }
                _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            done?.signal()
            Task { @MainActor [weak self] in self?.closing = false }
        }
        if let done {
            _ = done.wait(timeout: .now() + .milliseconds(400))
        }
    }

    private static func solidRGBBytes(_ hex: String) -> [UInt8]? {
        guard let value = DeckFrame.rgbValue(hex) else { return nil }
        let r = UInt8((value >> 16) & 0xff), g = UInt8((value >> 8) & 0xff), b = UInt8(value & 0xff)
        var out = [UInt8]()
        out.reserveCapacity(Made90LightingPreview.ambientLampCount * 3)
        for _ in 0..<Made90LightingPreview.ambientLampCount {
            out.append(r); out.append(g); out.append(b)
        }
        return out
    }
}

/// Standalone CLI check for the 201-LED top ambient light bar (`0xFF60 / 0x61`).
/// Demos all 4 priority animations (white slow breath -> blue ping-pong ->
/// yellow fast breath -> red 5x flash), verifies firmware ACKs, and cleanly
/// releases back to onboard lighting.
@MainActor enum Made90AmbientCheck {
    struct Options {
        let seconds: Int
        init?(arguments: [String]) {
            var seconds = 8, seen = Set<String>()
            var index = 0
            while index < arguments.count {
                let arg = arguments[index]; index += 1
                guard seen.insert(arg).inserted else { return nil }
                switch arg {
                case "--made90-ambient-check": break
                case "--seconds":
                    guard index < arguments.count, let count = Int(arguments[index]), (1...20).contains(count) else { return nil }
                    seconds = count; index += 1
                default: return nil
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
            thread: T3Thread(threadId: id, projectId: "demo", title: id, link: nil, status: status,
                             model: nil, providerInstanceId: nil, updatedAt: nil, pinned: false,
                             settled: false, blockedOnThreadWait: false, pendingRequestCount: pending, archived: false),
            project: DeckProject(path: "/tmp/demo")
        )
    }

    static func run(_ options: Options) async -> Int32 {
        let controller = Made90AmbientController()
        var sessions: [DeckSession] = []
        log("MADE90 顶部 201 颗氛围灯动效验证（\(options.seconds) 秒）：白色慢呼吸 → 蓝色左右往返呼吸 → 黄色快呼吸 → 红色闪烁 5 次（亮 0.5s/停 0.25s），结束后自动恢复原灯效。")
        controller.start(source: { .dynamic(sessions: sessions, config: .standard) }, status: { log($0) })
        let stepMs = max(350, (options.seconds * 1000) / 4)
        try? await Task.sleep(for: .milliseconds(stepMs))
        sessions = [demoSession(id: "run-1", status: "running", pending: 0)]
        controller.syncNow()
        try? await Task.sleep(for: .milliseconds(stepMs))
        sessions = [demoSession(id: "run-1", status: "running", pending: 0),
                    demoSession(id: "wait-1", status: "running", pending: 1)]
        controller.syncNow()
        try? await Task.sleep(for: .milliseconds(stepMs))
        sessions = [demoSession(id: "run-1", status: "running", pending: 0),
                    demoSession(id: "wait-1", status: "running", pending: 1),
                    demoSession(id: "err-1", status: "failed", pending: 0)]
        controller.syncNow()
        try? await Task.sleep(for: .milliseconds(max(4400, stepMs)))
        let result = controller.snapshot()
        let closed = await controller.stopAndWait()
        let passed = result.active && closed && result.writeFailures == 0 && result.ackRejectedCount == 0 && result.ackFrameCount > 0
        struct Output: Encodable {
            let passed: Bool
            let closed: Bool
            let result: Made90AmbientController.Snapshot
        }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(Output(passed: passed, closed: closed, result: result)))
            print()
            return passed ? 0 : 1
        } catch {
            log("无法生成顶部氛围灯诊断结果：\(error.localizedDescription)")
            return 1
        }
    }
}
