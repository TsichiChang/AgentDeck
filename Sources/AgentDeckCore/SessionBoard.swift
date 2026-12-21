import Foundation

/// Owns the six-slot board invariant: unique sessions, stable order across polling,
/// a valid page and a selection that always belongs to that page. No I/O.
public struct SessionBoard: Equatable, Sendable {
    public static let size = 6
    public static let dynamicAmbient = -3
    public static let followSelected = -2
    private(set) var sessions: [DeckSession] = []
    private(set) var filter: UUID?
    private(set) var page = 0
    private(set) var selectedID: String?
    private(set) var slotProjects: [Int: UUID] = [:]
    private var favorites: Set<String> = []

    // Cached projections updated on every mutation so SwiftUI renders and frame queries stay O(1).
    private(set) var visible: [DeckSession] = []
    private(set) var pageCount = 1
    private(set) var slots: [DeckSession?] = Array(repeating: nil, count: SessionBoard.size)
    private(set) var selection: DeckSession?
    private(set) var selectedSlotIndex: Int?
    private(set) var pendingCount = 0
    private(set) var runningCount = 0
    private(set) var errorCount = 0

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessions == rhs.sessions
            && lhs.filter == rhs.filter
            && lhs.page == rhs.page
            && lhs.selectedID == rhs.selectedID
            && lhs.slotProjects == rhs.slotProjects
            && lhs.favorites == rhs.favorites
    }

    mutating func replace(_ incoming: [DeckSession], favorites: Set<String>, autoSort: Bool = false) {
        self.favorites = favorites
        // Prefer fresh data to a cached duplicate, then preserve caller's deterministic project order.
        let byID = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, second in first.stale && !second.stale ? second : first })
        if autoSort {
            sessions = byID.values.sorted { Self.sidebarEarlier($0, $1, favorites: favorites) }
        } else {
            let old = sessions.compactMap { byID[$0.id] }
            let known = Set(old.map(\.id))
            sessions = old + byID.values.filter { !known.contains($0.id) }.sorted { Self.earlier($0, $1, favorites: favorites) }
        }
        rebuildAll()
    }
    mutating func setSlotProjects(_ bindings: [Int: UUID]) {
        let filtered = bindings.filter { (0..<Self.size).contains($0.key) }
        guard slotProjects != filtered else { return }
        slotProjects = filtered
        rebuildPageAndSlots()
    }
    mutating func setFavorites(_ favorites: Set<String>, autoSort: Bool = false) {
        guard self.favorites != favorites else { return }
        self.favorites = favorites
        if autoSort {
            sessions.sort { Self.sidebarEarlier($0, $1, favorites: favorites) }
        }
        rebuildVisibleAndSlots()
    }
    mutating func prioritize(favorites: Set<String>) {
        self.favorites = favorites
        sessions.sort { Self.earlier($0, $1, favorites: favorites) }
        page = 0
        rebuildVisibleAndSlots()
    }
    mutating func setFilter(_ project: UUID?) {
        filter = project
        page = 0
        rebuildVisibleAndSlots()
    }
    mutating func movePage(_ amount: Int) {
        page = min(pageCount - 1, max(0, page + amount))
        rebuildPageAndSlots()
    }
    mutating func selectSlot(_ index: Int) {
        if slots.indices.contains(index), let session = slots[index] {
            selectedID = session.id
            selection = session
            selectedSlotIndex = index
        }
    }
    mutating func selectSession(_ id: String) {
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
    func bestSession(forProject projectID: UUID, favorites: Set<String>) -> DeckSession? {
        var best: DeckSession?
        for session in sessions where session.project.id == projectID && !session.stale {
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
    mutating func removeProject(_ id: UUID) {
        sessions.removeAll { $0.project.id == id }
        slotProjects = slotProjects.filter { $0.value != id }
        if filter == id { filter = nil; page = 0 }
        rebuildAll()
    }
    func frame(follow: Int, colors: [String: String]) -> DeckFrame {
        if follow == Self.dynamicAmbient {
            var built = DeckFrame.make(slots, follow: -1, colors: colors)
            if errorCount > 0 {
                built.ambient = colors[DeckState.error.rawValue] ?? "FF1E28"
            } else if pendingCount > 0 {
                built.ambient = colors[DeckState.waiting.rawValue] ?? "FFB800"
            } else if runningCount > 0 {
                built.ambient = colors[DeckState.running.rawValue] ?? "2484FF"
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
        var running = 0
        var errors = 0
        for session in sessions where !session.stale {
            switch session.state {
            case .waiting: pending += 1
            case .running: running += 1
            case .error where session.hasUnseenError: errors += 1
            default: break
            }
        }
        pendingCount = pending
        runningCount = running
        errorCount = errors
        rebuildVisibleAndSlots()
    }

    private mutating func rebuildVisibleAndSlots() {
        if let filter {
            visible = sessions.filter { $0.project.id == filter }
        } else {
            visible = sessions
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
    /// Matches T3 Code's left sidebar (`sidebarWorkingShelfEnabled` + `updated_at` desc):
    /// pinned/favorites first, then currently working/waiting threads, then strictly newest updatedAt.
    private static func sidebarEarlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id) || lhs.thread.pinned == true
        let r = favorites.contains(rhs.id) || rhs.thread.pinned == true
        if l != r { return l }
        if lhs.stale != rhs.stale { return !lhs.stale }
        let lActive = lhs.state == .waiting ? 0 : (lhs.state == .running ? 1 : 2)
        let rActive = rhs.state == .waiting ? 0 : (rhs.state == .running ? 1 : 2)
        if lActive != rActive { return lActive < rActive }
        if lhs.thread.updatedAt != rhs.thread.updatedAt { return (lhs.thread.updatedAt ?? "") > (rhs.thread.updatedAt ?? "") }
        return lhs.id < rhs.id
    }

    private static func earlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id) || lhs.thread.pinned == true
        let r = favorites.contains(rhs.id) || rhs.thread.pinned == true
        if l != r { return l }
        if lhs.stale != rhs.stale { return !lhs.stale }
        if lhs.state.priority != rhs.state.priority { return lhs.state.priority < rhs.state.priority }
        if lhs.thread.updatedAt != rhs.thread.updatedAt { return (lhs.thread.updatedAt ?? "") > (rhs.thread.updatedAt ?? "") }
        return lhs.id < rhs.id
    }
}
