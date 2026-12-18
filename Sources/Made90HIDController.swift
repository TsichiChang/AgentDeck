import Foundation
@preconcurrency import IOKit.hid
@preconcurrency import IOKit

/// Opt-in IOKit transport. Opens only a single positively identified MADE90
/// Codex collection, never seizes devices or listens for ordinary key reports.
/// Physical transport remains unverified until tested on an actual keyboard.
@MainActor final class Made90HIDController {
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
    private var session = Made90HardwareSession()
    private var blockedDevice: IOHIDDevice?
    private var generation = 0
    private var writing = false
    private var closing = false
    /// Stop prevents subsequent reports in an in-flight batch. The current
    /// synchronous IOKit call may finish; closing remains serialized behind it.
    private final class WriteCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    private var writeCancellation = WriteCancellation()
    private var pending: [Data] = []
    private let writes = DispatchQueue(label: "AgentDeck.MADE90.HID")
    private var frameProvider: (() -> DeckFrame)?
    private var inputSink: ((DeckInput) -> Void)?
    private var statusSink: ((String) -> Void)?
    private var actionBindings: [String: Int] = [:]
    private var requestedPermission = false
    private var statusLights = true
    private var statusMessage = "实体键盘接入未启用。"
    private var slotPressCounts: [Int: Int] = [:]
    private var acceptedInputCount = 0
    private var lastProbeWriteError: Int32?
    private var malformedReportCount = 0
    private var outputBatchesAccepted = 0
    private var outputFailures = 0
    private var candidateCount = 0

    struct Snapshot: Encodable {
        let candidateCount: Int
        let version: String?
        let lastReportedVersion: String?
        let outputLayout: String?
        let ready: Bool
        let selectedSlots: [Int]
        let slotPressCounts: [Int: Int]
        let allSixKeysRepeated: Bool
        let inputMonitoringGranted: Bool
        let lastProbeWriteError: Int32?
        let acceptedInputCount: Int
        let malformedReportCount: Int
        let outputBatchesAccepted: Int
        let outputFailures: Int
        let statusLightsEnabled: Bool
        let message: String
        let physicalLightingVerified = false
    }

    func snapshot() -> Snapshot {
        Snapshot(candidateCount: candidateCount, version: session.version,
                 lastReportedVersion: session.lastReportedVersion,
                 outputLayout: session.state == .ready ? session.layout.rawValue : nil,
                 ready: session.state == .ready, selectedSlots: slotPressCounts.keys.sorted(),
                 slotPressCounts: slotPressCounts, allSixKeysRepeated: (1...6).allSatisfy { slotPressCounts[$0, default: 0] >= 2 },
                 inputMonitoringGranted: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
                 lastProbeWriteError: lastProbeWriteError,
                 acceptedInputCount: acceptedInputCount, malformedReportCount: malformedReportCount,
                 outputBatchesAccepted: outputBatchesAccepted, outputFailures: outputFailures,
                 statusLightsEnabled: statusLights, message: statusMessage)
    }

    func start(store: DeckStore, bindActions: Bool) {
        start(frame: { [weak store] in store?.frame ?? DeckFrame.make(Array(repeating: nil, count: 6), follow: -1, colors: [:]) },
              input: { [weak store] input in
                  if case .slot(let index) = input { store?.activateSlot(index) }
                  else { store?.input(input) }
              },
              status: { [weak store] in store?.hardwareMessage = $0 }, bindActions: bindActions, statusLights: true)
    }

    /// Both the app and the first-arrival diagnostic use exactly this transport.
    /// The diagnostic can disable all lighting writes while still testing keys.
    func start(frame: @escaping () -> DeckFrame, input: @escaping (DeckInput) -> Void,
               status: @escaping (String) -> Void, bindActions: Bool = false, statusLights: Bool = false) {
        stop()
        session = Made90HardwareSession()
        frameProvider = frame; inputSink = input; statusSink = status
        self.statusLights = statusLights
        slotPressCounts.removeAll(); acceptedInputCount = 0; malformedReportCount = 0; lastProbeWriteError = nil
        outputBatchesAccepted = 0; outputFailures = 0; candidateCount = 0
        actionBindings = bindActions ? Made90CodexEvent.commandKeyIndices : [:]
        let next = Self.discoveryManager()
        // Do not IOHIDManagerOpen: that would open all matched keyboard devices.
        IOHIDManagerScheduleWithRunLoop(next, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        manager = next
        requestedPermission = false
        tick()
    }

    private func updateTimer(interval: TimeInterval?) {
        if timerInterval == interval { return }
        timer?.invalidate()
        timer = nil
        timerInterval = interval
        guard let interval else { return }
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        next.tolerance = interval * 0.2
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    func syncNow() {
        tick()
    }

    func stop() {
        updateTimer(interval: nil)
        closeDevice()
        if let manager { IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        manager = nil; blockedDevice = nil
        publish("实体键盘接入未启用。")
        frameProvider = nil; inputSink = nil; statusSink = nil
    }

    /// Give the serial writer time to close during an explicit CLI check.
    /// A stuck driver call must not make the diagnostic wait indefinitely.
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
        guard let manager, let frameProvider, !closing else { return }
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        if let blockedDevice, !devices.contains(blockedDevice) { self.blockedDevice = nil }
        if let device {
            guard devices.contains(device) else {
                candidateCount = 0
                closeDevice(); publish("MADE90 已断开，等待重新接入。")
                updateTimer(interval: 1.5)
                return
            }
            updateTimer(interval: session.state == .probing ? 0.5 : 2.0)
            guard !writing && pending.isEmpty else { return }
            do {
                let reports = try session.tick(now: .now, frame: frameProvider())
                if session.state == .failed {
                    if session.lastReportedVersion != nil {
                        fail("设备响应的 Codex 版本不受当前驱动支持。请运行 --made90-check 获取版本诊断。")
                    } else if let error = lastProbeWriteError {
                        fail("MADE90 版本查询写入失败（\(error)），请关闭其他 HID 程序后重试。")
                    } else {
                        fail("未收到 MADE90 Codex 版本响应。请确认已切换 Codex 模式，关闭占用设备的 HIVE/Codex 后重试。")
                    }
                    updateTimer(interval: 1.5)
                } else {
                    send(reports)
                    updateTimer(interval: session.state == .probing ? 0.5 : 2.0)
                }
            } catch {
                fail("生成 MADE90 状态报告失败。")
                updateTimer(interval: 1.5)
            }
            return
        }
        let candidates = devices.filter { Self.identity($0).matches }
        candidateCount = candidates.count
        updateTimer(interval: 1.5)
        guard !candidates.isEmpty else {
            publish("等待 MADE90 Codex 接口（请先在 HIVE 切换 Codex 模式）。"); return
        }
        guard candidates.count == 1, let candidate = candidates.first else {
            publish("检测到多个 MADE90 Codex 接口；请只连接一把键盘。"); return
        }
        guard candidate != blockedDevice else { return }
        open(candidate)
        if device != nil {
            updateTimer(interval: session.state == .probing ? 0.5 : 2.0)
        }
    }

    private static func discoveryManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let filters = Made90HardwareIdentity.candidateVendors.map { [kIOHIDVendorIDKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, filters as CFArray)
        return manager
    }

    /// Diagnostic uses the same identity filter as live discovery, without
    /// permission prompts, opening devices, input callbacks or writes.
    static func diagnostic() throws -> Data {
        struct Candidate: Encodable {
            let interface: HIDInventory.Interface
            let hasCodexCollection: Bool
            let hasRawLightingCollection: Bool
            let matches: Bool
            let matchesAmbient: Bool
            let rejectionReasons: [String]
        }
        struct Diagnostic: Encodable {
            let candidateCount: Int
            let ambientCandidateCount: Int
            let inputMonitoringGranted: Bool
            let interfaces: [Candidate]
            let openedDevices = 0
        }
        // Include recognizable model names even under an unknown VID so an
        // unexpected production identity can be diagnosed without opening it.
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let interfaces = devices.compactMap { device -> Candidate? in
            let info = HIDInventory.Interface(device)
            let vendor = info.vendorID ?? 0
            let model = Made90HardwareIdentity(vendorID: vendor, productID: info.productID ?? 0,
                                               manufacturer: info.manufacturer ?? "",
                                               product: info.product ?? "", hasCodexCollection: false)
            guard model.matchesModel || Made90HardwareIdentity.melgeekVendors.contains(vendor) else { return nil }
            let match = identity(device)
            let ambientMatch = Made90AmbientController.identity(device)
            return Candidate(interface: info, hasCodexCollection: match.hasCodexCollection,
                             hasRawLightingCollection: ambientMatch.hasRawLightingCollection,
                             matches: match.matches, matchesAmbient: ambientMatch.matches,
                             rejectionReasons: match.rejectionReasons)
        }
        let report = Diagnostic(candidateCount: interfaces.filter(\.matches).count,
                                ambientCandidateCount: interfaces.filter(\.matchesAmbient).count,
                                inputMonitoringGranted: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
                                interfaces: interfaces)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }

    private static func identity(_ device: IOHIDDevice) -> Made90HardwareIdentity {
        func number(_ key: String) -> Int { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0 }
        let manufacturer = IOHIDDeviceGetProperty(device, kIOHIDManufacturerKey as CFString) as? String ?? ""
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? ""
        // A keyboard HID object may contain secondary vendor collections. Check
        // report elements and the firmware's exact collection descriptor.
        let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        let codexElements = elements.filter { IOHIDElementGetUsagePage($0) == 0xff00 && IOHIDElementGetReportID($0) == 6 }
        let hasCollection = codexElements.contains { IOHIDElementGetUsage($0) == 2 && IOHIDElementGetType($0) == kIOHIDElementTypeInput_Misc }
            && codexElements.contains { IOHIDElementGetUsage($0) == 3 && IOHIDElementGetType($0) == kIOHIDElementTypeOutput }
        let descriptor = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data
        let known = Data([0x06,0x00,0xff,0x09,0x01,0xa1,0x01,0x85,0x06,0x09,0x02,0x15,0x00,0x26,0xff,0x00,0x75,0x08,0x95,0x3f,0x81,0x02,0x09,0x03,0x15,0x00,0x26,0xff,0x00,0x75,0x08,0x95,0x3f,0x91,0x02,0x09,0x04,0x15,0x00,0x26,0xff,0x00,0x75,0x08,0x95,0x3f,0xb1,0x02,0xc0])
        return Made90HardwareIdentity(vendorID: number(kIOHIDVendorIDKey), productID: number(kIOHIDProductIDKey),
                                      manufacturer: manufacturer, product: product,
                                      hasCodexCollection: hasCollection || descriptor?.range(of: known) != nil)
    }

    private func open(_ candidate: IOHIDDevice) {
        guard frameProvider != nil else { return }
        let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            if result == kIOReturnNotPermitted {
                if !requestedPermission {
                    requestedPermission = true
                    _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                }
                publish("请在系统设置 → 隐私与安全性 → 输入监控授权 AgentDeck，必要时重启应用。")
                return
            }
            blockedDevice = candidate
            publish("无法打开 MADE90 Codex 接口（\(result)）。请关闭其他灯控程序并重新启用接入。")
            return
        }
        device = candidate
        slotPressCounts.removeAll(); acceptedInputCount = 0; malformedReportCount = 0; lastProbeWriteError = nil
        outputBatchesAccepted = 0; outputFailures = 0
        let maxReport = (IOHIDDeviceGetProperty(candidate, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 64
        guard (1...4096).contains(maxReport) else { fail("MADE90 输入报告大小不受支持。"); return }
        let newBuffer = InputBuffer(count: max(64, maxReport))
        buffer = newBuffer
        IOHIDDeviceRegisterInputReportCallback(candidate, newBuffer.bytes, newBuffer.count, { context, result, _, type, reportID, bytes, length in
            // Do not copy or log ordinary keyboard reports. Only events from the
            // selected device's vendor-defined report 6 reach the decoder.
            guard let context, result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                  reportID == 6 else { return }
            let owner = Unmanaged<Made90HIDController>.fromOpaque(context).takeUnretainedValue()
            let report = (length == 63 || length == 64) ? Data(bytes: bytes, count: length) : Data()
            // This device is scheduled on the main CFRunLoop.
            MainActor.assumeIsolated { owner.receive(report) }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(candidate, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let maxOut = (IOHIDDeviceGetProperty(candidate, kIOHIDMaxOutputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 64
        let layout: Made90CodexWire.Layout = maxOut >= 64 ? .prefixed : .bare
        publish("已发现 MADE90，正在只读验证 Codex 版本…")
        do {
            send(try session.start(preferredLayout: layout, nonce: Int.random(in: 1000...1_000_000), now: .now, actionBindings: actionBindings, statusLights: statusLights))
        } catch { fail("无法生成 MADE90 版本查询。") }
    }

    private func receive(_ bytes: Data) {
        guard device != nil, let frameProvider else { return }
        do {
            let before = session.state
            let result = try session.receive(reportID: 6, bytes: bytes, frame: frameProvider())
            if before != .ready && session.state == .ready {
                publish("MADE90 Codex 已连接（\(session.version ?? "")）；" + (statusLights ? "状态灯发送等待 OS 结果。" : "只读按键测试。"))
            }
            for input in result.inputs {
                acceptedInputCount += 1
                if case .slot(let index) = input { slotPressCounts[index + 1, default: 0] += 1 }
                inputSink?(input)
            }
            send(result.reports)
        } catch {
            // Dropped malformed reports do not turn into input or confirmations.
            malformedReportCount += 1
        }
    }

    private func send(_ reports: [Data]) {
        guard !reports.isEmpty, let device else { return }
        if writing { pending += reports; return }
        writing = true
        let token = generation
        let phase = session.state
        let cancellation = writeCancellation
        // Serialize writes away from the UI. Closing the device is enqueued
        // behind outstanding writes, and stale completions are ignored.
        writes.async { [weak self] in
            var result: IOReturn = kIOReturnSuccess
            for report in reports {
                guard !cancellation.isCancelled else { return }
                result = report.withUnsafeBytes { raw in
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 6, raw.bindMemory(to: UInt8.self).baseAddress!, report.count)
                }
                if result != kIOReturnSuccess { break }
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.writing = false
                if phase == .probing {
                    self.lastProbeWriteError = result == kIOReturnSuccess ? nil : result
                }
                if phase == .ready && result != kIOReturnSuccess {
                    self.outputFailures += 1
                    self.publish("MADE90 按键已连接；灯光报告发送失败（\(result)）。可重新启用接入后重试。")
                }
                if phase == .ready && result == kIOReturnSuccess {
                    self.outputBatchesAccepted += 1
                    self.publish("MADE90 Codex 已连接（\(self.session.version ?? "")）；状态报告已交给系统，实体灯效待观察。")
                }
                let next = self.pending; self.pending = []
                self.send(next)
            }
        }
    }

    private func fail(_ message: String) {
        blockedDevice = device
        closeDevice()
        publish(message)
    }

    private func closeDevice() {
        writeCancellation.cancel()
        writeCancellation = WriteCancellation()
        generation += 1; writing = false; pending = []; session.disconnect()
        guard let device else { return }
        self.device = nil
        let oldBuffer = buffer
        buffer = nil
        if let oldBuffer {
            IOHIDDeviceRegisterInputReportCallback(device, oldBuffer.bytes, oldBuffer.count, nil, nil)
        }
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        closing = true
        writes.async { [weak self] in
            withExtendedLifetime(oldBuffer) { _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
            Task { @MainActor [weak self] in self?.closing = false }
        }
    }
}
