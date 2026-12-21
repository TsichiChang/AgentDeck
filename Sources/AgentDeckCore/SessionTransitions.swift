import Foundation

/// Deduplicates canonical 6-state transitions across Harnesses so initial baseline snapshots,
/// `stale` hiccups, and terminal exits (`exited` / `cancelled`) never spam notifications.
public struct SessionTransitions: Sendable {
    private var known: [String: DeckState] = [:]

    public init() {}

    public mutating func observe(_ sessions: [DeckSession]) -> [DeckSession] {
        let activeIDs = Set(sessions.map(\.id))
        known = known.filter { activeIDs.contains($0.key) }

        var changes: [DeckSession] = []
        for session in sessions {
            let state = session.state
            if state == .stale {
                // Keep previous non-stale baseline intact so waiting_input -> stale -> waiting_input never spams.
                continue
            }
            let previous = known[session.id]
            known[session.id] = state
            guard let previous, previous != state else {
                continue
            }
            switch state {
            case .waitingInput:
                changes.append(session)
            case .error where session.hasUnseenError:
                changes.append(session)
            case .finished where session.isAlive && session.reason != "exited" && session.reason != "cancelled":
                changes.append(session)
            default:
                break
            }
        }
        return changes
    }
}
