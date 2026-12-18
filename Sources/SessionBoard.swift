import Foundation

/// Owns the six-slot board invariant: unique sessions, stable order across polling,
/// a valid page and a selection that always belongs to that page. No I/O.
struct SessionBoard: Equatable, Sendable {
    static let size = 6
    static let dynamicAmbient = -3
    static let followSelected = -2
    private(set) var sessions: [DeckSession] = []
    private(set) var filter: UUID?
    private(set) var page = 0
    private(set) var selectedID: String?
    private(set) var slotProjects: [Int: UUID] = [:]

    var visible: [DeckSession] { sessions.filter { filter == nil || $0.project.id == filter } }
    var pageCount: Int { max(1, (visible.count + Self.size - 1) / Self.size) }
    var slots: [DeckSession?] {
        let rows = visible
        if page == 0, !slotProjects.isEmpty {
            var result: [DeckSession?] = Array(repeating: nil, count: Self.size)
            var assignedIDs = Set<String>()
            for index in 0..<Self.size {
                if let projectID = slotProjects[index],
                   let match = rows.filter({ $0.project.id == projectID && !assignedIDs.contains($0.id) })
                       .sorted(by: { Self.earlier($0, $1, favorites: []) }).first {
                    result[index] = match
                    assignedIDs.insert(match.id)
                }
            }
            var remaining = rows.filter { !assignedIDs.contains($0.id) }.makeIterator()
            for index in 0..<Self.size where slotProjects[index] == nil {
                result[index] = remaining.next()
            }
            return result
        }
        let start = page * Self.size
        return (0..<Self.size).map { start + $0 < rows.count ? rows[start + $0] : nil }
    }
    var selection: DeckSession? { slots.compactMap { $0 }.first { $0.id == selectedID } }
    var pendingCount: Int { sessions.filter { !$0.stale && $0.state == .waiting }.count }
    var runningCount: Int { sessions.filter { !$0.stale && $0.state == .running }.count }
    var errorCount: Int { sessions.filter { !$0.stale && $0.state == .error }.count }

    mutating func replace(_ incoming: [DeckSession], favorites: Set<String>, autoSort: Bool = false) {
        // Prefer fresh data to a cached duplicate, then preserve caller's deterministic project order.
        let byID = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, second in first.stale && !second.stale ? second : first })
        if autoSort {
            sessions = byID.values.sorted { Self.sidebarEarlier($0, $1, favorites: favorites) }
        } else {
            let old = sessions.compactMap { byID[$0.id] }
            let known = Set(old.map(\.id))
            sessions = old + byID.values.filter { !known.contains($0.id) }.sorted { Self.earlier($0, $1, favorites: favorites) }
        }
        normalize()
    }
    mutating func setSlotProjects(_ bindings: [Int: UUID]) {
        slotProjects = bindings.filter { (0..<Self.size).contains($0.key) }
        normalize()
    }
    mutating func prioritize(favorites: Set<String>) {
        sessions.sort { Self.earlier($0, $1, favorites: favorites) }
        page = 0; normalize()
    }
    mutating func setFilter(_ project: UUID?) { filter = project; page = 0; normalize() }
    mutating func movePage(_ amount: Int) { page = min(pageCount - 1, max(0, page + amount)); normalize() }
    mutating func selectSlot(_ index: Int) {
        let pageSlots = slots
        if pageSlots.indices.contains(index), let session = pageSlots[index] { selectedID = session.id }
    }
    mutating func selectSession(_ id: String) {
        if slots.compactMap({ $0 }).contains(where: { $0.id == id }) {
            selectedID = id
            return
        }
        if let position = visible.firstIndex(where: { $0.id == id }) {
            page = position / Self.size
            selectedID = id
            normalize()
        }
    }
    func bestSession(forProject projectID: UUID, favorites: Set<String>) -> DeckSession? {
        sessions
            .filter { $0.project.id == projectID && !$0.stale }
            .sorted { Self.earlier($0, $1, favorites: favorites) }
            .first
    }
    mutating func removeProject(_ id: UUID) {
        sessions.removeAll { $0.project.id == id }
        slotProjects = slotProjects.filter { $0.value != id }
        if filter == id { filter = nil; page = 0 }
        normalize()
    }
    func frame(follow: Int, colors: [String: String]) -> DeckFrame {
        if follow == Self.dynamicAmbient {
            var built = DeckFrame.make(slots, follow: -1, colors: colors)
            let active = sessions.filter { !$0.stale }
            if active.contains(where: { $0.state == .error && $0.thread.settled != true }) {
                built.ambient = colors[DeckState.error.rawValue] ?? "FF1E28"
            } else if active.contains(where: { $0.state == .waiting }) {
                built.ambient = colors[DeckState.waiting.rawValue] ?? "FFB800"
            } else if active.contains(where: { $0.state == .running }) {
                built.ambient = colors[DeckState.running.rawValue] ?? "2484FF"
            } else {
                built.ambient = colors[DeckState.idle.rawValue] ?? "F5F8FF"
            }
            return built
        }
        let resolved: Int
        if follow == Self.followSelected {
            resolved = selectedID.flatMap { id in slots.firstIndex(where: { $0?.id == id }) } ?? 0
        } else {
            resolved = follow
        }
        return .make(slots, follow: resolved, colors: colors)
    }

    private mutating func normalize() {
        page = min(max(0, page), pageCount - 1)
        let current = slots.compactMap { $0 }
        if !current.contains(where: { $0.id == selectedID }) { selectedID = current.first?.id }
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
