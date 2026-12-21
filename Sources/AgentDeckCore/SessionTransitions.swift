import Foundation

/// Tracks observed state independently of the display board. A missing detail must
/// not turn a known waiting session into a running -> waiting notification loop.
struct SessionTransitions {
    private var known: [String: Observation] = [:]
    private struct Observation {
        let projectID: UUID
        let state: DeckState
    }

    mutating func discardProject(_ id: UUID) {
        known = known.filter { $0.value.projectID != id }
    }

    /// First observations establish a baseline; stale and ambiguous rows do not
    /// modify it. Missing sessions are forgotten, so rediscovery is not an alert.
    mutating func observe(_ sessions: [DeckSession]) -> [DeckSession] {
        let ids = Set(sessions.map(\.id))
        known = known.filter { ids.contains($0.key) }
        var changes: [DeckSession] = []
        for session in sessions where !session.stale {
            let state = session.state
            if state == .unknown || state == .empty { continue }
            // A running list row without request details may actually be waiting.
            if state == .running && session.thread.pendingRequestCount == nil { continue }
            let old = known[session.id]
            known[session.id] = Observation(projectID: session.project.id, state: state)
            if let old, old.projectID == session.project.id, old.state != state,
               [.waiting, .done, .error].contains(state) {
                changes.append(session)
            }
        }
        return changes
    }
}
