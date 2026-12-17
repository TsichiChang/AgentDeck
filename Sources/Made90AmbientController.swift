import Foundation
@preconcurrency import IOKit
@preconcurrency import IOKit.hid

/// Opt-in IOKit transport for the MADE90 201-LED top ambient light bar over
/// MelGeek's Raw HID interface (`UsagePage 0xFF60 / Usage 0x61`).
/// Only claims the ambient zone (`0x02`) so Codex A1-A6 key LEDs and ordinary
/// key backlights remain untouched. Always releases takeover (`0x85 0x00`)
/// when disabled, stopped, or when ambient follow is turned off.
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
    private var blockedDevice: IOHIDDevice?
    private var generation = 0
    private var writing = false
    private var closing = false
    private var takenOver = false
    private var target: Made90LightingPreview.Target = .wired
    private var lastColor: String?
    private var lastWriteAt: ContinuousClock.Instant?
    private final class WriteCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    private var writeCancellation = WriteCancellation()
    private let writes = DispatchQueue(label: "AgentDeck.MADE90.Ambient")
    private var colorProvider: (() -> String?)?
    private var statusSink: ((String) -> Void)?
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
        let currentColor: String?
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
                 target: device != nil ? target.label : nil, currentColor: lastColor,
                 ackTakeoverCount: ackTakeoverCount, ackZonesCount: ackZonesCount,
                 ackFrameCount: ackFrameCount, ackRejectedCount: ackRejectedCount,
                 framesSent: framesSent, writeFailures: writeFailures, message: statusMessage)
    }

    func start(store: DeckStore) {
        start(color: { [weak store] in store?.frame.ambient },
              status: { [weak store] in store?.ambientMessage = $0 })
    }

    func start(color: @escaping () -> String?, status: @escaping (String) -> Void) {
        stop()
        colorProvider = color
        statusSink = status
        candidateCount = 0; ackTakeoverCount = 0; ackZonesCount = 0; ackFrameCount = 0
        ackRejectedCount = 0; framesSent = 0; writeFailures = 0
        let next = Self.discoveryManager()
        IOHIDManagerScheduleWithRunLoop(next, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        manager = next
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    func syncNow() {
        tick()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        closeDevice(releaseLighting: true, waitSynchronously: false)
        if let manager { IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        manager = nil; blockedDevice = nil
        publish("顶部氛围灯接入未启用。")
        colorProvider = nil; statusSink = nil
    }

    /// Best-effort synchronous release for application termination so the
    /// keyboard immediately returns to its onboard ambient lighting.
    func stopSynchronously() {
        timer?.invalidate(); timer = nil
        closeDevice(releaseLighting: true, waitSynchronously: true)
        if let manager { IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        manager = nil; blockedDevice = nil
        colorProvider = nil; statusSink = nil
    }

    func stopAndWait() async -> Bool {
        stop()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while closing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !closing
    }

    private func publish(_ message: String) {
        guard message != statusMessage else { return }
        statusMessage = message
        statusSink?(message)
    }

    private func tick() {
        guard let manager, let colorProvider, !closing else { return }
        let desiredColor = colorProvider()
        guard let desiredColor else {
            if device != nil {
                closeDevice(releaseLighting: true, waitSynchronously: false)
                publish("氛围灯跟随已关闭；已交还键盘原生灯效。")
            } else {
                publish("氛围灯跟随已关闭；已保持键盘原生灯效。")
            }
            return
        }
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let candidates = devices.filter { Self.identity($0).matches }
        candidateCount = candidates.count
        if let blockedDevice, !devices.contains(blockedDevice) { self.blockedDevice = nil }

        if let device {
            guard devices.contains(device) else {
                closeDevice(releaseLighting: false, waitSynchronously: false)
                publish("MADE90 顶部氛围灯已断开，等待重新接入。")
                return
            }
            guard !writing else { return }
            let needsKeepalive = lastWriteAt.map { $0.duration(to: .now) >= .milliseconds(550) } ?? true
            if !takenOver || lastColor != desiredColor || needsKeepalive {
                render(colorHex: desiredColor)
            }
            return
        }

        guard !candidates.isEmpty else {
            publish("等待 MADE90 顶部氛围灯接口（0xFF60，需有线或 2.4G）。")
            return
        }
        guard candidates.count == 1, let candidate = candidates.first else {
            publish("检测到多个 MADE90 氛围灯接口；请只连接一把键盘。")
            return
        }
        guard candidate != blockedDevice else { return }
        open(candidate, initialColor: desiredColor)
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

    private func open(_ candidate: IOHIDDevice, initialColor: String) {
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
        lastColor = nil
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
        render(colorHex: initialColor)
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
        let colorText = lastColor.map { "#\($0.uppercased())" } ?? "—"
        let ackNote = ackFrameCount > 0 ? "固件已应答" : "已交给系统"
        publish("顶部 201 颗氛围灯已接管（\(target.label) · \(colorText) · \(ackNote)）。")
    }

    private func render(colorHex: String) {
        guard let device, !writing else { return }
        let packets: [Data]
        let activating = !takenOver
        do {
            var batch: [Data] = []
            if activating {
                batch.append(Made90LightingPreview.takeover(true, target: target))
                batch.append(Made90LightingPreview.setZones(keys: false, ambient: true, target: target))
            }
            batch += try Made90LightingPreview.ambientReports(colorHex: colorHex, target: target)
            packets = batch
        } catch {
            publish("生成 MADE90 顶部氛围灯数据失败。")
            return
        }

        writing = true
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
                    if activating { self.takenOver = true }
                    self.lastColor = colorHex
                    self.lastWriteAt = .now
                    self.framesSent += 1
                    self.updateConnectedStatus()
                    let latest = self.colorProvider?()
                    if latest == nil {
                        self.tick()
                    } else if let latest, latest != self.lastColor {
                        self.render(colorHex: latest)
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
        takenOver = false; lastColor = nil; lastWriteAt = nil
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
}

/// Standalone CLI check for the 201-LED top ambient light bar (`0xFF60 / 0x61`).
/// Takes over ambient-only, shows blue then amber, checks firmware ACKs, and
/// cleanly releases back to onboard lighting.
@MainActor enum Made90AmbientCheck {
    struct Options {
        let seconds: Int
        init?(arguments: [String]) {
            var seconds = 4, seen = Set<String>()
            var index = 0
            while index < arguments.count {
                let arg = arguments[index]; index += 1
                guard seen.insert(arg).inserted else { return nil }
                switch arg {
                case "--made90-ambient-check": break
                case "--seconds":
                    guard index < arguments.count, let count = Int(arguments[index]), (1...15).contains(count) else { return nil }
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

    static func run(_ options: Options) async -> Int32 {
        let controller = Made90AmbientController()
        var color = "58A7FF"
        log("MADE90 顶部 201 颗氛围灯验证（\(options.seconds) 秒）：先亮蓝色，再切琥珀色，结束后自动恢复原灯效。")
        controller.start(color: { color }, status: { log($0) })
        let half = max(1, options.seconds / 2)
        try? await Task.sleep(for: .seconds(half))
        color = "FFBF58"
        controller.syncNow()
        try? await Task.sleep(for: .seconds(max(1, options.seconds - half)))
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
