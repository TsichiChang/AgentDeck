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

    var matchesManufacturer: Bool { Made90HardwareIdentity.matchesManufacturer(manufacturer) }
    var matchesModel: Bool { Made90HardwareIdentity.matchesModel(product) }

    var target: Made90LightingPreview.Target {
        if (vendorID == 0x3854 && productID == 0x0303) || product.lowercased().contains("2.4g") {
            return .wireless24G
        }
        return .wired
    }

    var rejectionReasons: [String] {
        var reasons = Made90HardwareIdentity.commonRejectionReasons(
            vendorID: vendorID, productID: productID, manufacturer: manufacturer, product: product
        )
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

    private static let crc16Table: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 256)
        for index in 0..<256 {
            var crc = UInt16(index) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) == 0 ? (crc << 1) : ((crc << 1) ^ 0x1021)
            }
            table[index] = crc
        }
        return table
    }()

    static func controlPacket(command: UInt8, payload: [UInt8], target: Target) -> Data {
        let payloadLen = min(payload.count, 56)
        let crc = payload.withUnsafeBytes { raw in
            crc16(UnsafeRawBufferPointer(rebasing: raw.prefix(payloadLen)))
        }
        var data = Data(count: 64)
        data.withUnsafeMutableBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            ptr[0] = 0x0f
            ptr[1] = command
            ptr[2] = UInt8(payloadLen)
            ptr[3] = 0
            ptr[4] = target.rawValue
            ptr[5] = 0
            ptr[6] = UInt8(truncatingIfNeeded: crc)
            ptr[7] = UInt8(crc >> 8)
            for i in 0..<payloadLen {
                ptr[8 + i] = payload[i]
            }
        }
        return data
    }

    static func takeover(_ enabled: Bool, target: Target) -> Data {
        controlPacket(command: cmdTakeover, payload: [enabled ? 0x01 : 0x00], target: target)
    }

    static func setZones(keys: Bool, ambient: Bool, target: Target) -> Data {
        let mask: UInt8 = (keys ? 0x01 : 0x00) | (ambient ? 0x02 : 0x00)
        return controlPacket(command: cmdSetZones, payload: [mask == 0 ? 0x02 : mask], target: target)
    }

    static func parseAck(_ report: Data, command: UInt8, target: Target) -> AckStatus {
        report.withUnsafeBytes { bytes in
            guard bytes.count >= 12,
                  bytes[0] == 0x0f,
                  bytes[1] == (command & 0x7f),
                  bytes[4] == target.rawValue else { return .ignore }
            let size = Int(bytes[2]) | (Int(bytes[3]) << 8)
            guard size >= 4, 8 + size <= bytes.count else { return .ignore }
            let body = UnsafeRawBufferPointer(rebasing: bytes[8..<(8 + size)])
            let expectedCRC = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
            guard crc16(body) == expectedCRC else { return .ignore }
            let status = UInt32(body[0]) | (UInt32(body[1]) << 8) | (UInt32(body[2]) << 16) | (UInt32(body[3]) << 24)
            return status == 0 ? .ok : .rejected(status)
        }
    }

    static func solidAmbientRGB(hex: String) -> [UInt8]? {
        guard let (r, g, b) = DeckFrame.rgbBytes(hex) else { return nil }
        return solidAmbientRGB(r: r, g: g, b: b)
    }

    static func solidAmbientRGB(r: UInt8, g: UInt8, b: UInt8) -> [UInt8] {
        var rgb = [UInt8](repeating: 0, count: ambientLampCount * 3)
        var offset = 0
        for _ in 0..<ambientLampCount {
            rgb[offset] = r
            rgb[offset + 1] = g
            rgb[offset + 2] = b
            offset += 3
        }
        return rgb
    }

    static func ambientReports(colorHex: String, target: Target) throws -> [Data] {
        guard let rgb = solidAmbientRGB(hex: colorHex) else { throw InvalidFrame.color }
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
        var rgb = [UInt8](repeating: 0, count: (lampCount - start) * 3)
        var seenMask: UInt8 = 0
        for light in frame.slots {
            guard (1...agentLampIDs.count).contains(light.slot) else { throw InvalidFrame.slot }
            let bit: UInt8 = 1 << (light.slot - 1)
            guard (seenMask & bit) == 0 else { throw InvalidFrame.slot }
            seenMask |= bit
            let (r, g, b) = try parse(light.color)
            if zone == .fullPreview {
                let offset = agentLampIDs[light.slot - 1] * 3
                rgb[offset] = r; rgb[offset + 1] = g; rgb[offset + 2] = b
            }
        }
        if let ambient = frame.ambient {
            let (r, g, b) = try parse(ambient)
            for id in ambientStart..<lampCount {
                let offset = (id - start) * 3
                rgb[offset] = r; rgb[offset + 1] = g; rgb[offset + 2] = b
            }
        }
        return chunkPackets(start: start, rgb: rgb, target: target)
    }

    private static func chunkPackets(start: Int, rgb: [UInt8], target: Target) -> [Data] {
        let totalChunks = (lampCount - start + 16) / 17
        var packets: [Data] = []
        packets.reserveCapacity(totalChunks)
        rgb.withUnsafeBytes { rgbBytes in
            guard let srcBase = rgbBytes.baseAddress else { return }
            var id = start
            while id < lampCount {
                let count = min(17, lampCount - id)
                let rgbByteCount = count * 3
                let payloadLen = 5 + rgbByteCount
                let srcOffset = (id - start) * 3
                var packet = Data(count: 64)
                packet.withUnsafeMutableBytes { raw in
                    guard let dst = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    dst[8] = (id + count == lampCount) ? 1 : 0
                    dst[9] = UInt8(count)
                    dst[10] = 0
                    dst[11] = UInt8(truncatingIfNeeded: id)
                    dst[12] = UInt8(id >> 8)
                    memcpy(dst.advanced(by: 13), srcBase.advanced(by: srcOffset), rgbByteCount)
                    let crc = crc16(UnsafeRawBufferPointer(start: dst.advanced(by: 8), count: payloadLen))
                    dst[0] = 0x0f
                    dst[1] = cmdRGBChunk
                    dst[2] = UInt8(payloadLen)
                    dst[3] = 0
                    dst[4] = target.rawValue
                    dst[5] = 0
                    dst[6] = UInt8(truncatingIfNeeded: crc)
                    dst[7] = UInt8(crc >> 8)
                }
                packets.append(packet)
                id += count
            }
        }
        return packets
    }

    private static func parse(_ hex: String) throws -> (UInt8, UInt8, UInt8) {
        guard let rgb = DeckFrame.rgbBytes(hex) else { throw InvalidFrame.color }
        return rgb
    }

    static func crc16(_ bytes: UnsafeRawBufferPointer) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in bytes {
            let idx = Int(((crc >> 8) ^ UInt16(byte)) & 0xff)
            crc = (crc << 8) ^ crc16Table[idx]
        }
        return crc
    }
}
