/// Software-only MADE90 logical device. Key names represent intended AgentDeck
/// functions, not verified physical key codes or HID reports.
struct Made90Simulator {
    enum Key: Hashable {
        case agent(Int), command(Int), previousPage, nextPage, refresh

        fileprivate var input: DeckInput? {
            switch self {
            case .agent(let index): return (0..<SessionBoard.size).contains(index) ? .slot(index) : nil
            case .command(let index): return DeckCommand.defaults.indices.contains(index) ? .command(index) : nil
            case .previousPage: return .previousPage
            case .nextPage: return .nextPage
            case .refresh: return .refresh
            }
        }
    }

    enum Signal: Equatable {
        case connected, disconnected, keyDown(Key), keyUp(Key)
    }

    /// Shared ingress for interactive simulation and deterministic fixture replay.
    mutating func handle(_ signal: Signal, frame: DeckFrame) -> DeckInput? {
        switch signal {
        case .connected: connect(frame: frame)
        case .disconnected: disconnect()
        case .keyDown(let key): return keyDown(key)
        case .keyUp(let key): keyUp(key)
        }
        return nil
    }

    private(set) var isConnected = false
    private(set) var displayedFrame: DeckFrame?
    private(set) var framesDelivered = 0
    private var heldKeys: Set<Key> = []

    mutating func connect(frame: DeckFrame) {
        isConnected = true
        receive(frame: frame)
    }

    mutating func disconnect() {
        isConnected = false
        heldKeys.removeAll()
        displayedFrame = nil
    }

    /// A repeated key-down while the key is held must not produce another action.
    mutating func keyDown(_ key: Key) -> DeckInput? {
        guard isConnected, let input = key.input, heldKeys.insert(key).inserted else { return nil }
        return input
    }

    mutating func keyUp(_ key: Key) { heldKeys.remove(key) }

    /// Only changed frames are delivered; reconnect delivers a complete fresh frame.
    mutating func receive(frame: DeckFrame) {
        guard isConnected, displayedFrame != frame else { return }
        displayedFrame = frame
        framesDelivered += 1
    }
}
