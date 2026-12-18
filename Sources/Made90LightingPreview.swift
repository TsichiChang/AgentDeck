import Foundation

/// Conservative identity filter for the MADE90 Raw HID lighting interface
/// (`0xFF60 / 0x61`, 64-byte input/output). Distinguishes wired USB Codex mode
/// (`0x303A:0x8360`, MelGeek) from 2.4GHz dongle (`0x3854:0x0303`).
struct Made90AmbientIdentity {
    let vendorID: Int
    let productID: Int
    let manufacturer: String
    let product: String
    let transport: String
    let hasRawLightingCollection: Bool

    init(vendorID: Int, productID: Int, manufacturer: String = "", product: String,
         transport: String = "", hasRawLightingCollection: Bool) {
        self.vendorID = vendorID
        self.productID = productID
        self.manufacturer = manufacturer
        self.product = product
        self.transport = transport
        self.hasRawLightingCollection = hasRawLightingCollection
    }

    var matchesManufacturer: Bool {
        manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains("melgeek")
    }

    var matchesModel: Bool {
        let name = product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["made90", "made 90", "melgeek made90", "melgeek made 90"].contains { model in
            name == model || name.hasPrefix(model + " ") || name.hasPrefix(model + "-")
        }
    }

    var target: Made90LightingPreview.Target {
        if (vendorID == 0x3854 && productID == 0x0303) || product.lowercased().contains("2.4g") {
            return .wireless24G
        }
        return .wired
    }

    var rejectionReasons: [String] {
        var reasons: [String] = []
        if !Made90HardwareIdentity.candidateVendors.contains(vendorID) {
            reasons.append("unsupportedVendorID")
        } else if vendorID == Made90HardwareIdentity.codexUSBVendor {
            if productID != Made90HardwareIdentity.codexUSBProduct { reasons.append("unsupportedProductID") }
            if !matchesManufacturer { reasons.append("manufacturerMismatch") }
        }
        if productID <= 0 { reasons.append("missingProductID") }
        if !matchesModel { reasons.append("productNameMismatch") }
        if !hasRawLightingCollection { reasons.append("missingRawLightingCollection") }
        return reasons
    }

    var matches: Bool { rejectionReasons.isEmpty }
}

/// MelGeek 0x0F Raw HID lighting codec (`0xFF60 / 0x61`, 64-byte reports).
/// Supports wired USB (`target = 0x00`, verified on MADE90 PW-USB) and 2.4GHz
/// receiver (`target = 0x01`, corroborated by dsh-aura and made90-lighting-studio).
enum Made90LightingPreview {
    enum Zone { case ambientOnly, fullPreview }
    enum Target: UInt8, Equatable, Sendable {
        case wired = 0x00
        case wireless24G = 0x01
        var label: String { self == .wired ? "有线 USB" : "2.4G 无线" }
    }
    enum AckStatus: Equatable, Sendable {
        case ignore
        case ok
        case rejected(UInt32)
    }
    enum InvalidFrame: Error { case color, slot }

    static let rawUsagePage = 0xFF60
    static let rawUsage = 0x61
    static let cmdSetZones: UInt8 = 0x83
    static let cmdTakeover: UInt8 = 0x85
    static let cmdRGBChunk: UInt8 = 0x86
    static let agentLampIDs = [82, 83, 84, 64, 65, 66]
    static let ambientStart = 97
    static let lampCount = 298
    static let ambientLampCount = lampCount - ambientStart

    static func controlPacket(command: UInt8, payload: [UInt8], target: Target) -> Data {
        let crc = crc16(payload)
        var report: [UInt8] = [0x0f, command, UInt8(payload.count), 0, target.rawValue, 0,
                               UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
        report += payload
        report += Array(repeating: 0, count: max(0, 64 - report.count))
        return Data(report.prefix(64))
    }

    static func takeover(_ enabled: Bool, target: Target) -> Data {
        controlPacket(command: cmdTakeover, payload: [enabled ? 0x01 : 0x00], target: target)
    }

    static func setZones(keys: Bool, ambient: Bool, target: Target) -> Data {
        let mask: UInt8 = (keys ? 0x01 : 0x00) | (ambient ? 0x02 : 0x00)
        return controlPacket(command: cmdSetZones, payload: [mask == 0 ? 0x02 : mask], target: target)
    }

    static func parseAck(_ report: Data, command: UInt8, target: Target) -> AckStatus {
        let bytes = Array(report)
        guard bytes.count >= 12,
              bytes[0] == 0x0f,
              bytes[1] == (command & 0x7f),
              bytes[4] == target.rawValue else { return .ignore }
        let size = Int(bytes[2]) | (Int(bytes[3]) << 8)
        guard size >= 4, 8 + size <= bytes.count else { return .ignore }
        let body = Array(bytes[8..<(8 + size)])
        let expectedCRC = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        guard crc16(body) == expectedCRC else { return .ignore }
        let status = UInt32(body[0]) | (UInt32(body[1]) << 8) | (UInt32(body[2]) << 16) | (UInt32(body[3]) << 24)
        return status == 0 ? .ok : .rejected(status)
    }

    static func ambientReports(colorHex: String, target: Target) throws -> [Data] {
        let color = try parse(colorHex)
        var rgb: [UInt8] = []
        rgb.reserveCapacity(ambientLampCount * 3)
        for _ in 0..<ambientLampCount { rgb += color }
        return try ambientReports(rgb: rgb, target: target)
    }

    static func ambientReports(rgb: [UInt8], target: Target) throws -> [Data] {
        guard rgb.count == ambientLampCount * 3 else { throw InvalidFrame.color }
        return chunkPackets(start: ambientStart, rgb: rgb, target: target)
    }

    /// Report ID zero is separate from these 64-byte report payloads.
    /// Full preview sets non-Agent key LEDs to black; it is not an overlay.
    static func reports(for frame: DeckFrame, zone: Zone, target: Target = .wireless24G) throws -> [Data] {
        let start = zone == .ambientOnly ? ambientStart : 0
        var rgb = Array(repeating: UInt8(0), count: (lampCount - start) * 3)
        var seen = Set<Int>()
        for light in frame.slots {
            guard (1...agentLampIDs.count).contains(light.slot), seen.insert(light.slot).inserted else {
                throw InvalidFrame.slot
            }
            let color = try parse(light.color)
            if zone == .fullPreview {
                let offset = agentLampIDs[light.slot - 1] * 3
                rgb.replaceSubrange(offset..<(offset + 3), with: color)
            }
        }
        if let ambient = frame.ambient {
            let color = try parse(ambient)
            for id in ambientStart..<lampCount {
                let offset = (id - start) * 3
                rgb.replaceSubrange(offset..<(offset + 3), with: color)
            }
        }
        return chunkPackets(start: start, rgb: rgb, target: target)
    }

    private static func chunkPackets(start: Int, rgb: [UInt8], target: Target) -> [Data] {
        stride(from: start, to: lampCount, by: 17).map { id in
            let count = min(17, lampCount - id)
            let offset = (id - start) * 3
            let payload: [UInt8] = [id + count == lampCount ? 1 : 0, UInt8(count), 0,
                                    UInt8(truncatingIfNeeded: id), UInt8(id >> 8)]
                + rgb[offset..<(offset + count * 3)]
            return controlPacket(command: cmdRGBChunk, payload: payload, target: target)
        }
    }

    private static func parse(_ hex: String) throws -> [UInt8] {
        guard let value = DeckFrame.rgbValue(hex) else { throw InvalidFrame.color }
        return [UInt8(value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    private static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) == 0 ? crc << 1 : (crc << 1) ^ 0x1021
            }
        }
        return crc
    }
}
