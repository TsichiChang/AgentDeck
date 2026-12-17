import Foundation

/// Owns the six-slot board invariant: unique sessions, stable order across polling,
/// a valid page and a selection that always belongs to that page. No I/O.
struct SessionBoard: Sendable {
    static let size = 6
    static let followSelected = -2
    private(set) var sessions: [DeckSession] = []
    private(set) var filter: UUID?
    private(set) var page = 0
    private(set) var selectedID: String?

    var visible: [DeckSession] { sessions.filter { filter == nil || $0.project.id == filter } }
    var pageCount: Int { max(1, (visible.count + Self.size - 1) / Self.size) }
    var slots: [DeckSession?] {
        let rows = visible, start = page * Self.size
        return (0..<Self.size).map { start + $0 < rows.count ? rows[start + $0] : nil }
    }
    var selection: DeckSession? { slots.compactMap { $0 }.first { $0.id == selectedID } }
    var pendingCount: Int { sessions.filter { !$0.stale && $0.state == .waiting }.count }
    var runningCount: Int { sessions.filter { !$0.stale && $0.state == .running }.count }

    mutating func replace(_ incoming: [DeckSession], favorites: Set<String>) {
        // Prefer fresh data to a cached duplicate, then preserve caller's deterministic project order.
        let byID = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, second in first.stale && !second.stale ? second : first })
        let old = sessions.compactMap { byID[$0.id] }
        let known = Set(old.map(\.id))
        sessions = old + byID.values.filter { !known.contains($0.id) }.sorted { Self.earlier($0, $1, favorites: favorites) }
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
    mutating func removeProject(_ id: UUID) {
        sessions.removeAll { $0.project.id == id }
        if filter == id { filter = nil; page = 0 }
        normalize()
    }
    func frame(follow: Int, colors: [String: String]) -> DeckFrame {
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
    private static func earlier(_ lhs: DeckSession, _ rhs: DeckSession, favorites: Set<String>) -> Bool {
        let l = favorites.contains(lhs.id), r = favorites.contains(rhs.id)
        if l != r { return l }
        if lhs.stale != rhs.stale { return !lhs.stale }
        if lhs.state.priority != rhs.state.priority { return lhs.state.priority < rhs.state.priority }
        if lhs.thread.updatedAt != rhs.thread.updatedAt { return (lhs.thread.updatedAt ?? "") > (rhs.thread.updatedAt ?? "") }
        return lhs.id < rhs.id
    }
}
