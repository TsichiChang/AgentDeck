import Foundation

/// Pure state machine owning Attention Queue ordering, jump-candidate prioritization,
/// round-robin cycling, and successor tracking across dynamic queue updates.
public struct AttentionQueueNavigator: Equatable, Sendable {
    public private(set) var cycleSnapshotIDs: Set<String> = []
    public private(set) var nextSuccessorIDs: [String] = []

    public init() {}

    /// Canonical global Attention Queue ordering:
    /// `waiting_input` > unseen `error` > unseen `finished`, then pending blocker count
    /// for `waiting_input`, newest `updatedAt`, and deterministic session ID tie-break.
    /// Sidebar filters and favorites never reorder the Attention Queue.
    public static func isEarlier(_ lhs: DeckSession, _ rhs: DeckSession) -> Bool {
        if lhs.state != rhs.state { return lhs.state.priority < rhs.state.priority }
        if lhs.state == .waitingInput && lhs.pendingBlockers.count != rhs.pendingBlockers.count {
            return lhs.pendingBlockers.count > rhs.pendingBlockers.count
        }
        let order = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    /// Filters and sorts sessions into canonical global Attention Queue order.
    public static func orderedQueue(from sessions: [DeckSession]) -> [DeckSession] {
        sessions.filter(\.requiresAttention).sorted(by: isEarlier)
    }

    /// Prefers jump-capable sessions when any exist in `queue`, falling back to the full queue otherwise.
    public static func navigationCandidates(from queue: [DeckSession]) -> [DeckSession] {
        let routable = queue.filter { $0.host.supportsJump }
        return routable.isEmpty ? queue : routable
    }

    /// Chooses the next Attention Queue session to activate:
    /// - Jumps straight to index `0` whenever a new top-priority session enters the queue.
    /// - Otherwise follows the first surviving successor recorded after the previous pick,
    ///   wrapping back to index `0` once the cycle completes.
    @discardableResult
    public mutating func nextSession(from queue: [DeckSession]) -> DeckSession? {
        guard !queue.isEmpty else {
            reset()
            return nil
        }
        let candidates = Self.navigationCandidates(from: queue)

        let chosenIndex: Int
        if !cycleSnapshotIDs.contains(candidates[0].id) {
            chosenIndex = 0
        } else if let nextMatch = nextSuccessorIDs.lazy.compactMap({ succID in
            candidates.firstIndex(where: { $0.id == succID })
        }).first {
            chosenIndex = nextMatch
        } else {
            chosenIndex = 0
        }

        let chosen = candidates[chosenIndex]
        cycleSnapshotIDs = Set(candidates.map(\.id))
        if chosenIndex + 1 < candidates.count {
            nextSuccessorIDs = Array(candidates[(chosenIndex + 1)...].map(\.id))
        } else {
            nextSuccessorIDs = []
        }
        return chosen
    }

    /// Cycles through sessions matching `predicate` starting after `currentSelectedID`.
    public static func nextMatchingSession(
        in sessions: [DeckSession],
        currentSelectedID: String?,
        matching predicate: (DeckSession) -> Bool
    ) -> DeckSession? {
        let matches = sessions.filter(predicate)
        guard !matches.isEmpty else { return nil }
        if let currentSelectedID,
           let idx = matches.firstIndex(where: { $0.id == currentSelectedID }) {
            return matches[(idx + 1) % matches.count]
        }
        return matches[0]
    }

    public mutating func reset() {
        cycleSnapshotIDs.removeAll()
        nextSuccessorIDs.removeAll()
    }
}
