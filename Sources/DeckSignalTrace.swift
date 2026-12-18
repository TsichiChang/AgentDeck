import Foundation

/// Local fixture formats, deliberately distinct from vendor HID data.
/// The HIVE tester format transcribes UI rows, not a vendor API or device report.
struct DeckSignalTrace {
    static let format = "agentdeck.logical.v1"
    static let testerFormat = "agentdeck.hive-keyboard-tester.v1"
    static let codexCandidateFormat = "agentdeck.made90-firmware-codex-synthetic.v1"

    private struct CodexCandidatePayload: Decodable { let messages: [String] }
    let sourceFormat: String
    let signals: [Made90Simulator.Signal]

    private struct Header: Decodable { let format: String }
    private struct TesterPayload: Decodable {
        struct Event: Decodable {
            enum Status: String, Decodable { case press, release }
            let keyCode: String
            let status: Status
        }
        let events: [Event]
    }

    private struct Payload: Decodable {
        struct Event: Decodable {
            enum Kind: String, Decodable { case connect, disconnect, down, up }
            let kind: Kind
            let key: String?

            func signal(atRow row: Int) throws -> Made90Simulator.Signal {
                switch kind {
                case .connect, .disconnect:
                    guard key == nil else { break }
                    return kind == .connect ? .connected : .disconnected
                case .down, .up:
                    guard let label = key, let logicalKey = DeckSignalTrace.key(label) else { break }
                    return kind == .down ? .keyDown(logicalKey) : .keyUp(logicalKey)
                }
                throw InvalidTrace(message: "Invalid key for signal event \(row).")
            }
        }
        let format: String
        let events: [Event]
    }

    struct InvalidTrace: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        let source = try decoder.decode(Header.self, from: data).format
        if source == codexCandidateFormat {
            let payload = try decoder.decode(CodexCandidatePayload.self, from: data)
            let signals: [Made90Simulator.Signal] = try payload.messages.enumerated().map { index, message in
                guard let signal = Made90CodexEvent.decode(Data(message.utf8)) else {
                    throw InvalidTrace(message: "Unsupported Codex candidate event at row \(index + 1).")
                }
                return signal
            }
            return Self(sourceFormat: source, signals: [.connected] + signals + [.disconnected])
        }
        if source == testerFormat {
            let payload = try decoder.decode(TesterPayload.self, from: data)
            let signals: [Made90Simulator.Signal] = try payload.events.enumerated().map { index, event in
                // HIVE's displayed ordinary top-row key codes, observed in its public tester.
                // Never interpret navigation keys or these records as native Agent reports.
                guard let slot = ["0x1e", "0x1f", "0x20", "0x21", "0x22", "0x23"].firstIndex(of: event.keyCode.lowercased()) else {
                    throw InvalidTrace(message: "Unsupported HIVE tester key code at row \(index + 1).")
                }
                return event.status == .press ? .keyDown(.agent(slot)) : .keyUp(.agent(slot))
            }
            // The tester does not report device lifecycle; these boundaries are synthetic.
            return Self(sourceFormat: source, signals: [.connected] + signals + [.disconnected])
        }
        guard source == format else { throw InvalidTrace(message: "Unsupported signal format; expected \(format), \(testerFormat) or \(codexCandidateFormat).") }
        let payload = try decoder.decode(Payload.self, from: data)
        // Validate the whole fixture before delivering any signal.
        let signals = try payload.events.enumerated().map { index, event in
            try event.signal(atRow: index + 1)
        }
        return Self(sourceFormat: source, signals: signals)
    }

    private static func key(_ label: String) -> Made90Simulator.Key? {
        for index in 0..<SessionBoard.size where label == "A\(index + 1)" { return .agent(index) }
        for index in DeckCommand.defaults.indices where label == "C\(index + 1)" { return .command(index) }
        switch label {
        case "previousPage": return .previousPage
        case "nextPage": return .nextPage
        case "refresh": return .refresh
        default: return nil
        }
    }
}

/// Adapter used by CLI replay to prevent real T3 writes even if the replay changes.
struct ReplayReadOnlyT3: T3Serving {
    let base: any T3Serving
    func prepareRefresh(force: Bool) async { await base.prepareRefresh(force: force) }
    func listProjects() async -> [DeckProject] { await base.listProjects() }
    func list(project: DeckProject) async throws -> [T3Thread] { try await base.list(project: project) }
    func detail(id: String) async throws -> T3Thread { try await base.detail(id: id) }
    func perform(_ intent: ActionIntent) async throws { throw T3Failure(message: "Signal replay is read-only.") }
    func openProject(_ project: DeckProject) async throws { throw T3Failure(message: "Signal replay cannot open projects.") }
}

/// Deterministic dry-run replay. Records semantic actions and resulting lights;
/// never confirms a draft or executes a command, regardless of fixture contents.
@MainActor enum DeckSignalReplay {
    struct Step: Encodable {
        let event: Int
        let acceptedInput: String?
        let connected: Bool
        let selectedSlot: Int?
        let page: Int
        let draftPrepared: Bool
        let framesDelivered: Int
        let lights: DeckFrame?
        // Offline report count, not a transmission or device acknowledgement.
        let made90AmbientPreviewReportCount: Int?
    }

    static func run(_ trace: DeckSignalTrace, store: DeckStore) async -> [Step] {
        var device = Made90Simulator()
        var steps: [Step] = []
        steps.reserveCapacity(trace.signals.count)
        for (index, signal) in trace.signals.enumerated() {
            let input = device.handle(signal, frame: store.frame)
            if input == .refresh { await store.refresh() }
            else if let input { store.input(input) }
            device.receive(frame: store.frame)
            let previewCount = device.displayedFrame.flatMap { frame in
                try? Made90LightingPreview.reports(for: frame, zone: .ambientOnly).count
            }
            steps.append(.init(event: index + 1, acceptedInput: input.map(label), connected: device.isConnected,
                               selectedSlot: store.selectedSlotNumber, page: store.page + 1, draftPrepared: store.intent != nil,
                               framesDelivered: device.framesDelivered, lights: device.displayedFrame,
                               made90AmbientPreviewReportCount: previewCount))
        }
        return steps
    }

    private static func label(_ input: DeckInput) -> String {
        switch input {
        case .slot(let index): return "A\(index + 1)"
        case .command(let index): return "C\(index + 1)"
        case .previousPage: return "previousPage"
        case .nextPage: return "nextPage"
        case .refresh: return "refresh"
        }
    }
}
