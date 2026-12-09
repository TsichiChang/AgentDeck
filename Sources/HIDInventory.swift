import Foundation
import IOKit.hid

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
