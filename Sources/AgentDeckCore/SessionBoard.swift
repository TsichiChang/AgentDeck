import Foundation

public struct SessionBoard: Equatable, Sendable {
    public private(set) var sessions: [DeckSession] = []
    public private(set) var filter: UUID?
    public private(set) var hostFilter: DeckHostKind?
    public private(set) var harnessFilter: DeckHarness?
    public private(set) var selectedID: String?
    private var favorites: Set<String> = []

    public private(set) var visible: [DeckSession] = []
    private(set) var attentionQueue: [DeckSession] = []
    public private(set) var selection: DeckSession?
    public private(set) var pendingCount = 0
    public private(set) var runningCount = 0
    public private(set) var finishedCount = 0
    public private(set) var errorCount = 0

    public init() {}

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessions == rhs.sessions
            && lhs.filter == rhs.filter
            && lhs.hostFilter == rhs.hostFilter
            && lhs.harnessFilter == rhs.harnessFilter
            && lhs.selectedID == rhs.selectedID
            && lhs.favorites == rhs.favorites
    }

    public mutating func replace(_ incoming: [DeckSession], favorites: Set<String>, autoSort: Bool = false) {
        self.favorites = favorites
        let byID = Dictionary(
            incoming.map { ($0.id, $0) },
            uniquingKeysWith: { first, second in first.isStale && !second.isStale ? second : first }
        )
        if autoSort {
            sessions = byID.values.sorted { Self.sidebarEarlier($0, $1, favorites: favorites) }
        } else {
            let old = sessions.compactMap { byID[$0.id] }
            let known = Set(old.map(\.id))
            sessions = old + byID.values.filter { !known.contains($0.id) }.sorted { Self.earlier($0, $1, favorites: favorites) }
        }
        if let harnessFilter, !sessions.contains(where: { $0.harness == harnessFilter }) {
            self.harnessFilter = nil
        }
        rebuildAll()
    }

    public mutating func setFavorites(_ favorites: Set<String>, autoSort: Bool = false) {
        guard self.favorites != favorites else { return }
        self.favorites = favorites
        if autoSort {
            sessions.sort { Self.sidebarEarlier($0, $1, favorites: favorites) }
        }
        rebuildVisibleAndSelection()
    }

    public mutating func prioritize(favorites: Set<String>) {
        self.favorites = favorites
        sessions.sort { Self.earlier($0, $1, favorites: favorites) }
        rebuildVisibleAndSelection()
    }

    public mutating func setFilter(_ project: UUID?) {
        filter = project
        rebuildVisibleAndSelection()
    }

    public mutating func setHostFilter(_ host: DeckHostKind?) {
        hostFilter = host
        rebuildVisibleAndSelection()
    }

    public mutating func setHarnessFilter(_ harness: DeckHarness?) {
        harnessFilter = harness
        rebuildVisibleAndSelection()
    }

    public mutating func selectVisible(at index: Int) {
        guard visible.indices.contains(index) else { return }
        let target = visible[index]
        selectedID = target.id
        selection = target
    }

    public mutating func selectSession(_ id: String) {
        if let match = visible.first(where: { $0.id == id }) {
            selectedID = id
            selection = match
            return
        }
        if let match = sessions.first(where: { $0.id == id }) {
            if let filter, filter != match.project.id {
                self.filter = nil
            }
            if let hostFilter, hostFilter != match.host.kind {
                self.hostFilter = nil
            }
            if let harnessFilter, harnessFilter != match.harness {
                self.harnessFilter = nil
            }
            selectedID = match.id
            rebuildVisibleAndSelection()
        }
    }

    /// The sidebar order depends on the canonical state, which acknowledgment leaves intact.
    mutating func acknowledge(_ id: String) -> SessionStateWatermark? {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].hasUnseenError || sessions[index].hasUnseenFinished else { return nil }
        sessions[index].hasUnseenError = false
        sessions[index].hasUnseenFinished = false
        rebuildAll()
        return sessions[index].watermark
    }

    public func bestSession(forProject projectID: UUID, favorites: Set<String>) -> DeckSession? {
        var best: DeckSession?
        for session in sessions where session.project.id == projectID && !session.isStale {
            if let current = best {
                if Self.earlier(session, current, favorites: favorites) {
                    best = session
                }
            } else {
                best = session
            }
        }
        return best
    }

    public mutating func removeProject(_ id: UUID) {
        guard filter == id else { return }
        setFilter(nil)
    }

    private mutating func rebuildAll() {
        var pending = 0
        var working = 0
        var finished = 0
        var errors = 0
        var queue: [DeckSession] = []
        for session in sessions where !session.isStale {
            switch session.effectiveAttentionState {
            case .waitingInput:
                pending += 1
            case .working:
                working += 1
            case .finished:
                finished += 1
            case .error:
                errors += 1
            case .idle, .stale:
                continue
            }
            if session.requiresAttention { queue.append(session) }
        }
        attentionQueue = queue.sorted(by: Self.attentionEarlier)
        pendingCount = pending
        runningCount = working
        finishedCount = finished
        errorCount = errors
        rebuildVisibleAndSelection()
    }

    private mutating func rebuildVisibleAndSelection() {
        if filter == nil && hostFilter == nil && harnessFilter == nil {
            visible = sessions
        } else {
            visible = sessions.filter { session in
                let projectOK = (filter == nil || session.project.id == filter)
                let hostOK = (hostFilter == nil || session.host.kind == hostFilter)
                let harnessOK = (harnessFilter == nil || session.harness == harnessFilter)
                return projectOK && hostOK && harnessOK
            }
        }

        if let selectedID, let existing = visible.first(where: { $0.id == selectedID }) {
            selection = existing
        } else if let first = visible.first {
            selectedID = first.id
            selection = first
        } else {
            selectedID = nil
            selection = nil
        }
    }

    // The Attention Queue is global. Sidebar filters and favorites never reorder it.
    private static func attentionEarlier(_ lhs: DeckSession, _ rhs: DeckSession) -> Bool {
        if lhs.state != rhs.state { return lhs.state.priority < rhs.state.priority }
        if lhs.state == .waitingInput && lhs.pendingBlockers.count != rhs.pendingBlockers.count {
            return lhs.pendingBlockers.count > rhs.pendingBlockers.count
        }
        let order = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private static func sidebarEarlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id)
        let r = favorites.contains(rhs.id)
        if l != r { return l }
        if lhs.isStale != rhs.isStale { return !lhs.isStale }
        let lActive = lhs.state == .waitingInput ? 0 : (lhs.state == .working ? 1 : 2)
        let rActive = rhs.state == .waitingInput ? 0 : (rhs.state == .working ? 1 : 2)
        if lActive != rActive { return lActive < rActive }
        let cmp = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.id < rhs.id
    }

    private static func earlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id)
        let r = favorites.contains(rhs.id)
        if l != r { return l }
        if lhs.isStale != rhs.isStale { return !lhs.isStale }
        if lhs.state.priority != rhs.state.priority { return lhs.state.priority < rhs.state.priority }
        let cmp = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.id < rhs.id
    }
}
