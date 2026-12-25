import AgentDeckDomain
import Foundation

/// Anchor metadata derived in a single pass for surface snapshots:
/// physical key indicator states plus matched anchor labels per session ID.
public struct AnchorSurfaceMetadata: Equatable, Sendable {
    public let indicators: [DeckKeyCode: DeckKeyIndicator]
    public let labelsBySessionID: [String: [String]]

    public init(
        indicators: [DeckKeyCode: DeckKeyIndicator] = [:],
        labelsBySessionID: [String: [String]] = [:]
    ) {
        self.indicators = indicators
        self.labelsBySessionID = labelsBySessionID
    }
}

/// Activation decision produced by `AnchorCoordinator` when a user triggers a Spatial Anchor.
public enum AnchorActivationPlan: Equatable, Sendable {
    /// Select, acknowledge, and jump to the highest-priority live matching session.
    case jumpToSession(DeckSession)
    /// Launch a new session in the anchor's empty workspace via its preferred host.
    case openWorkspace(path: String, preferredHost: DeckHostKind)
    /// Pinned session anchor has no active session — display offline feedback.
    case offlineSession(message: String)
}

/// Coordinates Spatial Anchor matching, urgency ranking, physical indicator derivation,
/// and anchor activation policy independently of `DeckStore`.
public struct AnchorCoordinator: Sendable {
    public init() {}

    public static func urgencyTier(for session: DeckSession) -> Int {
        switch session.effectiveAttentionState {
        case .waitingInput: 0
        case .error: 1
        case .finished: 2
        case .working: 3
        case .idle: 4
        case .stale: 5
        }
    }

    public static func isEarlier(_ lhs: DeckSession, _ rhs: DeckSession) -> Bool {
        let lTier = urgencyTier(for: lhs)
        let rTier = urgencyTier(for: rhs)
        if lTier != rTier { return lTier < rTier }
        if lhs.host.supportsJump != rhs.host.supportsJump { return lhs.host.supportsJump }
        if lhs.pendingBlockers.count != rhs.pendingBlockers.count {
            return lhs.pendingBlockers.count > rhs.pendingBlockers.count
        }
        let cmp = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        return cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
    }

    public static func sortForPriority(_ sessions: [DeckSession]) -> [DeckSession] {
        sessions.sorted(by: isEarlier)
    }

    public func anchors(matching session: DeckSession, in anchors: [DeckAnchor]) -> [DeckAnchor] {
        let matcher = DeckAnchorMatcher()
        return anchors.filter { matcher.matches($0, session) }
    }

    public func matchingSessions(for anchor: DeckAnchor, in sessions: [DeckSession]) -> [DeckSession] {
        let matcher = DeckAnchorMatcher()
        return Self.sortForPriority(sessions.filter { !$0.isStale && matcher.matches(anchor, $0) })
    }

    public func primarySession(for anchor: DeckAnchor, in sessions: [DeckSession]) -> DeckSession? {
        let matcher = DeckAnchorMatcher()
        return sessions.lazy
            .filter { !$0.isStale && matcher.matches(anchor, $0) }
            .min(by: Self.isEarlier)
    }

    public func activationPlan(for anchor: DeckAnchor, in sessions: [DeckSession]) -> AnchorActivationPlan {
        let matches = matchingSessions(for: anchor, in: sessions)
        if !matches.isEmpty {
            let chosen = matches.first(where: { $0.host.supportsJump }) ?? matches[0]
            return .jumpToSession(chosen)
        }
        switch anchor.target {
        case .workspace(let path, let preferredHost):
            return .openWorkspace(path: path, preferredHost: preferredHost)
        case .session(let sessionId, let titleHint):
            let display = titleHint?.nonEmptyTrimmed ?? sessionId
            return .offlineSession(message: "快捷入口「\(anchor.label)」对应的会话「\(display)」已离线。")
        }
    }

    /// Computes both physical key indicators (for bound anchors + attention trigger key)
    /// and matched anchor labels per session in a single pass using one shared `DeckAnchorMatcher`.
    public func surfaceMetadata(
        anchors: [DeckAnchor],
        attentionIndicatorKey: DeckKeyCode?,
        sessions: [DeckSession],
        attentionQueue: [DeckSession]
    ) -> AnchorSurfaceMetadata {
        var indicators: [DeckKeyCode: DeckKeyIndicator] = [:]
        var labelsBySessionID: [String: [String]] = [:]

        func mergeState(_ candidate: DeckState, for key: DeckKeyCode) {
            if case .state(let existing)? = indicators[key],
               existing.priority <= candidate.priority {
                return
            }
            indicators[key] = .state(candidate)
        }

        if !anchors.isEmpty && !sessions.isEmpty {
            let matcher = DeckAnchorMatcher()
            labelsBySessionID.reserveCapacity(sessions.count)
            for anchor in anchors {
                let physicalKey = anchor.resolvedKeyCode
                var bestForAnchor: DeckSession?
                for session in sessions {
                    guard matcher.matches(anchor, session) else { continue }
                    labelsBySessionID[session.id, default: []].append(anchor.label)
                    if physicalKey != nil, !session.isStale {
                        if let existingBest = bestForAnchor {
                            if Self.isEarlier(session, existingBest) {
                                bestForAnchor = session
                            }
                        } else {
                            bestForAnchor = session
                        }
                    }
                }
                if let physicalKey, let top = bestForAnchor {
                    mergeState(top.effectiveAttentionState, for: physicalKey)
                }
            }
        }

        if let attentionKey = attentionIndicatorKey,
           let topPending = attentionQueue.first {
            mergeState(topPending.effectiveAttentionState, for: attentionKey)
        }

        return AnchorSurfaceMetadata(
            indicators: indicators,
            labelsBySessionID: labelsBySessionID
        )
    }
}
