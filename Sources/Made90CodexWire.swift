import Foundation

/// Candidate wire framing: original Codex Micro observations match the MADE90
/// firmware's report ID and sizes. Actual MADE90 framing is not yet captured.
/// These functions never access a physical or system-level virtual device.
struct Made90CodexWire {
    enum Layout: String, Codable { case bare, prefixed }
    enum WireError: Error { case invalidMessage, invalidReport, messageTooLarge }
    static let reportID = 6
    static let payloadSize = 63
    static let chunkSize = 61
    static let maxMessageSize = 4096
    private static let terminator = Data([13, 10])
    private var buffer = Data()
    var hasPartialMessage: Bool { !buffer.isEmpty }

    static func encode(_ message: Data, layout: Layout) throws -> [Data] {
        guard !message.isEmpty, message.count <= maxMessageSize,
              !message.contains(10), !message.contains(13) else { throw WireError.invalidMessage }
        let bytes = Array(message + terminator)
        return stride(from: 0, to: bytes.count, by: chunkSize).map { offset in
            let end = min(offset + chunkSize, bytes.count)
            var report: [UInt8] = layout == .prefixed ? [UInt8(reportID)] : []
            report += [2, UInt8(end - offset)]
            report += bytes[offset..<end]
            report += Array(repeating: 0, count: chunkSize - (end - offset))
            return Data(report)
        }
    }

    /// Ignore unrelated report IDs without disturbing the current stream.
    /// A malformed report on our channel discards the partial message.
    mutating func feed(reportID: Int, bytes: Data, layout: Layout) throws -> [Data] {
        guard reportID == Self.reportID else { return [] }
        let raw = Array(bytes)
        let start = layout == .prefixed ? 1 : 0
        guard raw.count == Self.payloadSize + start,
              start == 0 || raw[0] == UInt8(Self.reportID),
              raw[start] == 2, (1...Self.chunkSize).contains(Int(raw[start + 1])) else {
            reset(); throw WireError.invalidReport
        }
        let count = Int(raw[start + 1])
        buffer.append(contentsOf: raw[(start + 2)..<(start + 2 + count)])
        var messages: [Data] = []
        while let end = buffer.firstIndex(of: 10) {
            var line = Data(buffer[..<end])
            if line.last == 13 { line.removeLast() }
            guard line.count <= Self.maxMessageSize else { reset(); throw WireError.messageTooLarge }
            buffer.removeSubrange(...end)
            if !line.isEmpty { messages.append(line) }
        }
        guard buffer.count <= Self.maxMessageSize + 1 else { reset(); throw WireError.messageTooLarge }
        return messages
    }

    mutating func reset() { buffer = Data() }
}

/// Candidate v.oai.thstatus message, using the original Micro's documented
/// per-Agent fields. No persisted rgbcfg, firmware settings or device writes.
enum Made90CodexStatus {
    enum InvalidStatus: Error { case slots, color }
    struct Entry: Codable, Equatable {
        let id: Int
        let c: UInt32
        let b: Double
        let e: Int
        let s: Double
    }
    struct Message: Codable, Equatable {
        let m: String
        let p: [Entry]
    }

    static func message(for frame: DeckFrame) throws -> Data {
        guard frame.slots.count == 6, Set(frame.slots.map(\.slot)) == Set(1...6) else { throw InvalidStatus.slots }
        let entries = try frame.slots.sorted { $0.slot < $1.slot }.map { light in
            guard let rgb = DeckFrame.rgbValue(light.color) else { throw InvalidStatus.color }
            return Entry(id: light.slot - 1, c: rgb, b: 1, e: 1, s: 0)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Message(m: "v.oai.thstatus", p: entries))
    }
}

/// Stateful report session for a single simulated connection. Explicit close
/// resets both partial reports and held keys; no hardware is opened here.
struct Made90CodexAdapter {
    private var wire = Made90CodexWire()
    private var logical = Made90Simulator()
    private var layout: Made90CodexWire.Layout = .bare
    private var lastStatus: Data?
    private let actionBindings: [String: Int]

    init(actionBindings: [String: Int] = [:]) { self.actionBindings = actionBindings }

    var connected: Bool { logical.isConnected }
    var hasPartialMessage: Bool { wire.hasPartialMessage }

    mutating func connect(layout: Made90CodexWire.Layout, frame: DeckFrame) throws -> [Data] {
        disconnect()
        self.layout = layout
        let output = try Made90CodexStatus.message(for: frame)
        let reports = try Made90CodexWire.encode(output, layout: layout)
        logical.connect(frame: frame)
        lastStatus = output
        return reports
    }

    mutating func disconnect() {
        wire.reset(); logical.disconnect(); lastStatus = nil
    }

    mutating func receive(reportID: Int, bytes: Data, incomingLayout: Made90CodexWire.Layout? = nil) throws -> [DeckInput] {
        guard connected else { return [] }
        let messages = try wire.feed(reportID: reportID, bytes: bytes, layout: incomingLayout ?? layout)
        return messages.compactMap { message in
            guard let signal = Made90CodexEvent.decode(message, actionBindings: actionBindings) else { return nil }
            switch signal {
            case .keyDown(let key): return logical.keyDown(key)
            case .keyUp(let key): logical.keyUp(key); return nil
            default: return nil
            }
        }
    }

    /// Generates a changed status message once. Delivery is simulated: report
    /// generation is not evidence of a physical ACK or status LED appearance.
    mutating func update(frame: DeckFrame) throws -> [Data] {
        guard connected else { return [] }
        let message = try Made90CodexStatus.message(for: frame)
        guard lastStatus != message else { return [] }
        let reports = try Made90CodexWire.encode(message, layout: layout)
        lastStatus = message
        logical.receive(frame: frame)
        return reports
    }
}
