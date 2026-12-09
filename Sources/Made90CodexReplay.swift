import Foundation

/// Local scenario format containing synthetic HID report payloads, not physical
/// captures. No device identity, virtual HID or production app is involved.
struct Made90CodexScenario: Decodable {
    static let format = "agentdeck.made90-codex-wire-synthetic.v1"
    struct Event: Decodable {
        enum Kind: String, Decodable { case connect, disconnect, report, refresh }
        let kind: Kind
        let layout: Made90CodexWire.Layout?
        let reportID: Int?
        let bytes: Data? // base64 in JSON
    }
    let format: String
    let events: [Event]
    enum InvalidScenario: Error { case invalidFormat, invalidEvent }

    static func decode(_ data: Data) throws -> Self {
        let scenario = try JSONDecoder().decode(Self.self, from: data)
        guard scenario.format == Self.format, scenario.events.count <= 4096 else { throw InvalidScenario.invalidFormat }
        for event in scenario.events {
            switch event.kind {
            case .connect:
                guard event.layout != nil, event.reportID == nil, event.bytes == nil else { throw InvalidScenario.invalidEvent }
            case .report:
                guard event.layout == nil, let id = event.reportID, (0...255).contains(id),
                      let bytes = event.bytes, bytes.count <= 64 else { throw InvalidScenario.invalidEvent }
            case .disconnect, .refresh:
                guard event.layout == nil, event.reportID == nil, event.bytes == nil else { throw InvalidScenario.invalidEvent }
            }
        }
        return scenario
    }
}

/// A local simulated receiving device. Independently checks status report
/// framing and the entire six-slot payload; its display is a mock, not an ACK.
struct Made90CodexLocalDisplay {
    private(set) var entries: [Made90CodexStatus.Entry] = []
    private(set) var updates = 0
    enum InvalidDisplay: Error { case invalidReports }

    mutating func receive(_ reports: [Data], layout: Made90CodexWire.Layout) throws {
        guard !reports.isEmpty else { return }
        var assembled = Data()
        for report in reports {
            let bytes = Array(report)
            let offset = layout == .prefixed ? 1 : 0
            guard bytes.count == 63 + offset, offset == 0 || bytes[0] == 6,
                  bytes[offset] == 2 else { throw InvalidDisplay.invalidReports }
            let count = Int(bytes[offset + 1])
            guard (1...61).contains(count) else { throw InvalidDisplay.invalidReports }
            let end = offset + 2 + count
            guard bytes[end...].allSatisfy({ $0 == 0 }) else { throw InvalidDisplay.invalidReports }
            assembled.append(contentsOf: bytes[(offset + 2)..<end])
        }
        guard assembled.suffix(2) == Data([13, 10]) else { throw InvalidDisplay.invalidReports }
        let payload = try JSONDecoder().decode(Made90CodexStatus.Message.self, from: assembled.dropLast(2))
        guard payload.m == "v.oai.thstatus", payload.p.map(\.id) == Array(0..<6),
              payload.p.allSatisfy({ $0.c <= 0xffffff && $0.b == 1 && $0.e == 1 && $0.s == 0 }) else {
            throw InvalidDisplay.invalidReports
        }
        entries = payload.p
        updates += 1
    }

    mutating func disconnect() { entries = [] }
}

@MainActor enum Made90CodexReplay {
    struct Step: Encodable {
        let event: Int
        let kind: String
        let acceptedInputs: [String]
        let selectedSlot: Int?
        let connected: Bool
        let partialMessage: Bool
        let rejectedReport: Bool
        let outputReports: Int
        let displayedColors: [UInt32]
        let displayUpdates: Int
    }

    static func run(_ scenario: Made90CodexScenario, store: DeckStore) async throws -> [Step] {
        var adapter = Made90CodexAdapter()
        var display = Made90CodexLocalDisplay()
        var layout: Made90CodexWire.Layout = .bare
        var steps: [Step] = []
        steps.reserveCapacity(scenario.events.count)
        for (index, event) in scenario.events.enumerated() {
            var inputs: [DeckInput] = []
            var output: [Data] = []
            var rejected = false
            switch event.kind {
            case .connect:
                guard let next = event.layout else { throw Made90CodexScenario.InvalidScenario.invalidEvent }
                layout = next
                display.disconnect()
                output = try adapter.connect(layout: layout, frame: store.frame)
            case .disconnect:
                adapter.disconnect(); display.disconnect()
            case .refresh:
                await store.refresh()
            case .report:
                guard let id = event.reportID, let bytes = event.bytes else { throw Made90CodexScenario.InvalidScenario.invalidEvent }
                do { inputs = try adapter.receive(reportID: id, bytes: bytes) }
                catch { rejected = true }
                for input in inputs { store.input(input) }
            }
            output += try adapter.update(frame: store.frame)
            try display.receive(output, layout: layout)
            let slotLabels = inputs.compactMap { input -> String? in
                guard case .slot(let index) = input else { return nil }
                return "A\(index + 1)"
            }
            steps.append(.init(event: index + 1, kind: event.kind.rawValue, acceptedInputs: slotLabels,
                               selectedSlot: store.selectedSlotNumber, connected: adapter.connected,
                               partialMessage: adapter.hasPartialMessage, rejectedReport: rejected,
                               outputReports: output.count, displayedColors: display.entries.map(\.c),
                               displayUpdates: display.updates))
        }
        return steps
    }
}
