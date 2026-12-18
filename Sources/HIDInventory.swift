import Foundation
@preconcurrency import IOKit.hid

/// Shared IOKit buffer, cancellation token, and lifecycle helpers used by both
/// MADE90 Codex (`0xFF00`) and Raw HID ambient (`0xFF60`) transport controllers.
final class HIDInputBuffer: @unchecked Sendable {
    let bytes: UnsafeMutablePointer<UInt8>
    let count: Int
    init(count: Int) { self.count = count; bytes = .allocate(capacity: count) }
    deinit { bytes.deallocate() }
}

final class HIDWriteCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    var isCancelled: Bool { lock.withLock { cancelled } }
}

@MainActor final class HIDCloseTracker {
    private var pendingCount = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    var isClosing: Bool { pendingCount > 0 }

    func beginClose() {
        pendingCount += 1
    }

    /// Returns `true` when all outstanding closes have completed.
    @discardableResult
    func finishClose() -> Bool {
        pendingCount = max(0, pendingCount - 1)
        guard pendingCount == 0 else { return false }
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume()
        }
        return true
    }

    func waitUntilClosed(timeout: Duration) async -> Bool {
        guard pendingCount > 0 else { return true }
        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, let index = self.waiters.firstIndex(where: { $0.id == waiterID }) else { return }
            let entry = self.waiters.remove(at: index)
            entry.continuation.resume()
        }
        await withCheckedContinuation { continuation in
            if pendingCount == 0 {
                continuation.resume()
            } else {
                waiters.append((id: waiterID, continuation: continuation))
            }
        }
        timeoutTask.cancel()
        return pendingCount == 0
    }
}

enum Made90HIDDiscovery {
    static func makeManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let filters = Made90HardwareIdentity.candidateVendors.map { [kIOHIDVendorIDKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, filters as CFArray)
        return manager
    }

    static func stringProperty(_ device: IOHIDDevice, key: String) -> String {
        IOHIDDeviceGetProperty(device, key as CFString) as? String ?? ""
    }

    static func intProperty(_ device: IOHIDDevice, key: String) -> Int? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }
}

/// Read-only enumeration of HID interfaces. Does not open devices, capture input,
/// send reports, or assume any device implements the MADE90 protocol.
enum HIDInventory {
    struct Interface: Encodable {
        let product: String?
        let manufacturer: String?
        let transport: String?
        let vendorID: Int?
        let productID: Int?
        let usagePage: Int?
        let usage: Int?
        let maxInputReportSize: Int?
        let maxOutputReportSize: Int?
        let maxFeatureReportSize: Int?

        init(_ device: IOHIDDevice) {
            func text(_ key: String) -> String? { IOHIDDeviceGetProperty(device, key as CFString) as? String }
            func number(_ key: String) -> Int? { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue }
            product = text(kIOHIDProductKey)
            manufacturer = text(kIOHIDManufacturerKey)
            transport = text(kIOHIDTransportKey)
            vendorID = number(kIOHIDVendorIDKey)
            productID = number(kIOHIDProductIDKey)
            usagePage = number(kIOHIDPrimaryUsagePageKey)
            usage = number(kIOHIDPrimaryUsageKey)
            maxInputReportSize = number(kIOHIDMaxInputReportSizeKey)
            maxOutputReportSize = number(kIOHIDMaxOutputReportSizeKey)
            maxFeatureReportSize = number(kIOHIDMaxFeatureReportSizeKey)
        }
    }

    static func snapshot() -> [Interface] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return devices.map(Interface.init).sorted {
            [$0.vendorID ?? -1, $0.productID ?? -1, $0.usagePage ?? -1, $0.usage ?? -1]
                .lexicographicallyPrecedes([$1.vendorID ?? -1, $1.productID ?? -1, $1.usagePage ?? -1, $1.usage ?? -1])
        }
    }

    static func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot())
    }
}
