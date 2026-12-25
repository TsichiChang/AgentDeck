import Foundation

/// The lightbox only needs the current occurrences of each state. Share one
/// immutable value across the snapshot, hardware and local preview timelines.
package final class AmbientActivity: Equatable, Sendable {
    private struct Occurrence: Hashable, Sendable {
        let id: String
        let watermark: SessionStateWatermark
    }

    package static let empty = AmbientActivity([])

    private let groups: [AmbientStateKey: Set<Occurrence>]

    package init(_ sessions: [DeckSession]) {
        var groups: [AmbientStateKey: Set<Occurrence>] = [:]
        for session in sessions {
            let state = session.effectiveAttentionState
            guard state != .idle, let key = AmbientStateKey(rawValue: state.rawValue) else { continue }
            groups[key, default: []].insert(Occurrence(id: session.id, watermark: session.watermark))
        }
        self.groups = groups
    }

    package static func == (lhs: AmbientActivity, rhs: AmbientActivity) -> Bool {
        lhs === rhs || lhs.groups == rhs.groups
    }

    package func contains(_ state: AmbientStateKey) -> Bool {
        state == .idle || groups[state] != nil
    }

    package func hasNewOccurrence(of state: AmbientStateKey, since previous: AmbientActivity?) -> Bool {
        guard let current = groups[state] else { return false }
        guard let prior = previous?.groups[state] else { return true }
        return !current.isSubset(of: prior)
    }

    /// Both projections use the same priorities. The timed projection can
    /// additionally skip a flash whose burst has already ended.
    package func highestPriority(
        in normalized: AmbientLightingConfig,
        flashActive: (AmbientStateKey, Double) -> Bool = { _, _ in true }
    ) -> AmbientStateKey? {
        Self.highestPriority(
            in: normalized,
            includeIdle: true,
            requireEnabled: true,
            isActive: { self.contains($0) },
            flashActive: flashActive
        )
    }

    /// Shared macro-state priority distiller for all single-state surfaces
    /// (MADE90 ambient lightbar and macOS menu bar indicator/light strip).
    package static func highestPriority(
        in normalized: AmbientLightingConfig,
        includeIdle: Bool = true,
        requireEnabled: Bool = true,
        isActive: (AmbientStateKey) -> Bool,
        flashActive: (AmbientStateKey, Double) -> Bool = { _, _ in true }
    ) -> AmbientStateKey? {
        normalized.priorityOrder.first { key in
            if !includeIdle && key == .idle { return false }
            guard isActive(key), let rule = normalized.rules[key.rawValue] else { return false }
            if requireEnabled && !rule.enabled { return false }
            return !requireEnabled || rule.style != .flash || flashActive(key, rule.flashBurstDuration)
        }
    }
}
