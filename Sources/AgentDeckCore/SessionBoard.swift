import Foundation

public struct SessionBoard: Equatable, Sendable {
    public static let size = 6
    public static let dynamicAmbient = -3
    public static let followSelected = -2
    public private(set) var sessions: [DeckSession] = []
    public private(set) var filter: UUID?
    public private(set) var hostFilter: DeckHostKind?
    public private(set) var page = 0
    public private(set) var selectedID: String?
    public private(set) var slotProjects: [Int: UUID] = [:]
    private var favorites: Set<String> = []

    public private(set) var visible: [DeckSession] = []
    public private(set) var pageCount = 1
    public private(set) var slots: [DeckSession?] = Array(repeating: nil, count: SessionBoard.size)
    public private(set) var selection: DeckSession?
    public private(set) var selectedSlotIndex: Int?
    public private(set) var pendingCount = 0
    public private(set) var runningCount = 0
    public private(set) var finishedCount = 0
    public private(set) var errorCount = 0

    public init() {}

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessions == rhs.sessions
            && lhs.filter == rhs.filter
            && lhs.hostFilter == rhs.hostFilter
            && lhs.page == rhs.page
            && lhs.selectedID == rhs.selectedID
            && lhs.slotProjects == rhs.slotProjects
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
        rebuildAll()
    }

    public mutating func setSlotProjects(_ bindings: [Int: UUID]) {
        let filtered = bindings.filter { (0..<Self.size).contains($0.key) }
        guard slotProjects != filtered else { return }
        slotProjects = filtered
        rebuildPageAndSlots()
    }

    public mutating func setFavorites(_ favorites: Set<String>, autoSort: Bool = false) {
        guard self.favorites != favorites else { return }
        self.favorites = favorites
        if autoSort {
            sessions.sort { Self.sidebarEarlier($0, $1, favorites: favorites) }
        }
        rebuildVisibleAndSlots()
    }

    public mutating func prioritize(favorites: Set<String>) {
        self.favorites = favorites
        sessions.sort { Self.earlier($0, $1, favorites: favorites) }
        page = 0
        rebuildVisibleAndSlots()
    }

    public mutating func setFilter(_ project: UUID?) {
        filter = project
        page = 0
        rebuildVisibleAndSlots()
    }

    public mutating func setHostFilter(_ host: DeckHostKind?) {
        hostFilter = host
        page = 0
        rebuildVisibleAndSlots()
    }

    public mutating func movePage(_ amount: Int) {
        page = min(pageCount - 1, max(0, page + amount))
        rebuildPageAndSlots()
    }

    public mutating func selectSlot(_ index: Int) {
        if slots.indices.contains(index), let session = slots[index] {
            selectedID = session.id
            selection = session
            selectedSlotIndex = index
        }
    }

    public mutating func selectSession(_ id: String) {
        if let index = slots.firstIndex(where: { $0?.id == id }), let session = slots[index] {
            selectedID = id
            selection = session
            selectedSlotIndex = index
            return
        }
        if let position = visible.firstIndex(where: { $0.id == id }) {
            page = position / Self.size
            selectedID = id
            rebuildPageAndSlots()
        }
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
        slotProjects = slotProjects.filter { $0.value != id }
        if filter == id { filter = nil; page = 0 }
        rebuildAll()
    }

    public func frame(follow: Int, colors: [String: String]) -> DeckFrame {
        if follow == Self.dynamicAmbient {
            var built = DeckFrame.make(slots, follow: -1, colors: colors)
            if errorCount > 0 {
                built.ambient = colors[DeckState.error.rawValue] ?? "FF1E28"
            } else if pendingCount > 0 {
                built.ambient = colors[DeckState.waitingInput.rawValue] ?? "FFB800"
            } else if runningCount > 0 {
                built.ambient = colors[DeckState.working.rawValue] ?? "2484FF"
            } else if finishedCount > 0 {
                built.ambient = colors[DeckState.finished.rawValue] ?? "30D158"
            } else {
                built.ambient = colors[DeckState.idle.rawValue] ?? "F5F8FF"
            }
            return built
        }
        let resolved: Int
        if follow == Self.followSelected {
            resolved = selectedSlotIndex ?? 0
        } else {
            resolved = follow
        }
        return .make(slots, follow: resolved, colors: colors)
    }

    private mutating func rebuildAll() {
        var pending = 0
        var working = 0
        var finished = 0
        var errors = 0
        for session in sessions where !session.isStale {
            switch session.state {
            case .waitingInput:
                pending += 1
            case .working:
                working += 1
            case .finished where session.hasUnseenFinished:
                finished += 1
            case .error where session.hasUnseenError:
                errors += 1
            default:
                break
            }
        }
        pendingCount = pending
        runningCount = working
        finishedCount = finished
        errorCount = errors
        rebuildVisibleAndSlots()
    }

    private mutating func rebuildVisibleAndSlots() {
        if filter == nil && hostFilter == nil {
            visible = sessions
        } else {
            visible = sessions.filter { session in
                let projectOK = (filter == nil || session.project.id == filter)
                let hostOK = (hostFilter == nil || session.host.kind == hostFilter)
                return projectOK && hostOK
            }
        }
        pageCount = max(1, (visible.count + Self.size - 1) / Self.size)
        rebuildPageAndSlots()
    }

    private mutating func rebuildPageAndSlots() {
        page = min(max(0, page), pageCount - 1)
        let rows = visible
        var built: [DeckSession?] = Array(repeating: nil, count: Self.size)
        if page == 0, !slotProjects.isEmpty {
            var assignedIDs = Set<String>()
            assignedIDs.reserveCapacity(Self.size)
            for index in 0..<Self.size {
                guard let projectID = slotProjects[index] else { continue }
                var best: DeckSession?
                for candidate in rows where candidate.project.id == projectID && !assignedIDs.contains(candidate.id) {
                    if let current = best {
                        if Self.earlier(candidate, current, favorites: favorites) {
                            best = candidate
                        }
                    } else {
                        best = candidate
                    }
                }
                if let match = best {
                    built[index] = match
                    assignedIDs.insert(match.id)
                }
            }
            var rowIndex = 0
            for index in 0..<Self.size where slotProjects[index] == nil {
                while rowIndex < rows.count && assignedIDs.contains(rows[rowIndex].id) {
                    rowIndex += 1
                }
                if rowIndex < rows.count {
                    built[index] = rows[rowIndex]
                    rowIndex += 1
                }
            }
        } else {
            let start = page * Self.size
            for offset in 0..<Self.size where start + offset < rows.count {
                built[offset] = rows[start + offset]
            }
        }
        slots = built

        if let selectedID, let idx = built.firstIndex(where: { $0?.id == selectedID }) {
            selection = built[idx]
            selectedSlotIndex = idx
        } else if let idx = built.firstIndex(where: { $0 != nil }) {
            let first = built[idx]!
            selectedID = first.id
            selection = first
            selectedSlotIndex = idx
        } else {
            selectedID = nil
            selection = nil
            selectedSlotIndex = nil
        }
    }

    private static func sidebarEarlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id)
        let r = favorites.contains(rhs.id)
        if l != r { return l }
        if lhs.isStale != rhs.isStale { return !lhs.isStale }
        let lActive = lhs.state == .waitingInput ? 0 : (lhs.state == .working ? 1 : 2)
        let rActive = rhs.state == .waitingInput ? 0 : (rhs.state == .working ? 1 : 2)
        if lActive != rActive { return lActive < rActive }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id < rhs.id
    }

    private static func earlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id)
        let r = favorites.contains(rhs.id)
        if l != r { return l }
        if lhs.isStale != rhs.isStale { return !lhs.isStale }
        if lhs.state.priority != rhs.state.priority { return lhs.state.priority < rhs.state.priority }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id < rhs.id
    }
}
