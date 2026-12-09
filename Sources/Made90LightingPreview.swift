import Foundation

/// Offline lighting encoder, not a device driver. Format corroborated by
/// dsh-aura and made90-lighting-studio (see docs/made90-raw-lighting.md).
/// This does not decode Codex inputs, open HID interfaces or send reports.
enum Made90LightingPreview {
    enum Zone { case ambientOnly, fullPreview }
    enum InvalidFrame: Error { case color, slot }

    static let agentLampIDs = [82, 83, 84, 64, 65, 66]
    static let ambientStart = 97
    static let lampCount = 298

    /// Report ID zero is separate from these 64-byte report payloads.
    /// Full preview sets non-Agent key LEDs to black; it is not an overlay.
    static func reports(for frame: DeckFrame, zone: Zone) throws -> [Data] {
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
        return stride(from: start, to: lampCount, by: 17).map { id in
            let count = min(17, lampCount - id)
            let offset = (id - start) * 3
            let payload: [UInt8] = [id + count == lampCount ? 1 : 0, UInt8(count), 0,
                                    UInt8(truncatingIfNeeded: id), UInt8(id >> 8)]
                + rgb[offset..<(offset + count * 3)]
            let crc = crc16(payload)
            var report: [UInt8] = [0x0f, 0x86, UInt8(payload.count), 0, 1, 0,
                                   UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
            report += payload
            report += Array(repeating: 0, count: 64 - report.count)
            return Data(report)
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
