import AgentDeckDomain
import AgentDeckRuntime
import Foundation

public enum PopoverFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case attention
    case running

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "全部"
        case .attention: "待处理"
        case .running: "工作中"
        }
    }

    public var next: PopoverFilter {
        switch self {
        case .all: .attention
        case .attention: .running
        case .running: .all
        }
    }
}

@MainActor
public final class PopoverInteractionModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "menubar-popover"
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public var filter: PopoverFilter = .all {
        didSet { if oldValue != filter { cachedPartition = nil } }
    }
    @Published public var selectedProjectID: UUID? = nil {
        didSet { if oldValue != selectedProjectID { cachedPartition = nil } }
    }
    @Published public var selectedHostKind: DeckHostKind? = nil {
        didSet { if oldValue != selectedHostKind { cachedPartition = nil } }
    }
    @Published public var focusedSessionID: String? = nil
    @Published public var quickCommandSessionID: String? = nil
    @Published public var quickPromptText: String = ""
    @Published public var isPinned: Bool = false

    private struct CachedPartition {
        let snapshotVersion: UInt64
        let usedStoreFallback: Bool
        let fallbackSnapshot: DeckSurfaceSnapshot?
        let filter: PopoverFilter
        let effectiveProjectID: UUID?
        let selectedHostKind: DeckHostKind?
        let attention: [DeckSurfaceSessionItem]
        let secondary: [DeckSurfaceSessionItem]
    }

    private var hasRenderedSnapshot = false
    private var snapshotVersion: UInt64 = 0
    private var cachedPartition: CachedPartition?
    private(set) var partitionRebuildCount: Int = 0

    public init() {}

    public func render(snapshot: DeckSurfaceSnapshot) {
        if hasRenderedSnapshot && self.snapshot == snapshot {
            return
        }
        hasRenderedSnapshot = true
        snapshotVersion &+= 1
        cachedPartition = nil
        self.snapshot = snapshot
        if let focused = focusedSessionID,
           !snapshot.sessions.contains(where: { $0.id == focused }) {
            focusedSessionID = nil
        }
        if let cmdID = quickCommandSessionID,
           !snapshot.sessions.contains(where: { $0.id == cmdID }) {
            quickCommandSessionID = nil
            quickPromptText = ""
        }
    }

    public func resetTransientOnClose() {
        quickCommandSessionID = nil
        quickPromptText = ""
        focusedSessionID = nil
    }

    public func toggleFilter(_ target: PopoverFilter) {
        filter = (filter == target) ? .all : target
        quickCommandSessionID = nil
    }

    public func toggleQuickCommands(for sessionID: String) {
        if quickCommandSessionID == sessionID {
            quickCommandSessionID = nil
            quickPromptText = ""
        } else {
            focusedSessionID = sessionID
            quickCommandSessionID = sessionID
            quickPromptText = ""
        }
    }

    /// Returns `true` if Escape cleared an inner state; `false` if the popover should dismiss.
    public func handleEscape() -> Bool {
        if quickCommandSessionID != nil {
            quickCommandSessionID = nil
            quickPromptText = ""
            return true
        }
        if filter != .all || selectedProjectID != nil || selectedHostKind != nil {
            filter = .all
            selectedProjectID = nil
            selectedHostKind = nil
            return true
        }
        return false
    }

    public func effectiveProjectID(in store: DeckStore) -> UUID? {
        guard let selectedProjectID else { return nil }
        return store.allProjects.contains(where: { $0.id == selectedProjectID }) ? selectedProjectID : nil
    }

    public func partitionItems(in store: DeckStore? = nil) -> (attention: [DeckSurfaceSessionItem], secondary: [DeckSurfaceSessionItem]) {
        let usedStoreFallback: Bool
        let sourceSnapshot: DeckSurfaceSnapshot
        if hasRenderedSnapshot {
            usedStoreFallback = false
            sourceSnapshot = snapshot
        } else if let store {
            usedStoreFallback = true
            sourceSnapshot = store.surfaceSnapshot
        } else {
            usedStoreFallback = false
            sourceSnapshot = snapshot
        }
        let activeProjectID = store.map { effectiveProjectID(in: $0) } ?? selectedProjectID
        let activeHost = selectedHostKind

        if let cached = cachedPartition,
           cached.snapshotVersion == snapshotVersion,
           cached.usedStoreFallback == usedStoreFallback,
           cached.filter == filter,
           cached.effectiveProjectID == activeProjectID,
           cached.selectedHostKind == activeHost,
           (!usedStoreFallback || cached.fallbackSnapshot == sourceSnapshot) {
            return (cached.attention, cached.secondary)
        }

        func matches(_ item: DeckSurfaceSessionItem) -> Bool {
            let projectOK = (activeProjectID == nil || item.session.project.id == activeProjectID)
            let hostOK = (activeHost == nil || item.session.host.kind == activeHost)
            return projectOK && hostOK
        }
        let attentionItems: [DeckSurfaceSessionItem] = filter == .running
            ? []
            : sourceSnapshot.projectedAttentionItems.filter(matches)
        let secondaryItems: [DeckSurfaceSessionItem]
        switch filter {
        case .attention:
            secondaryItems = []
        case .running:
            secondaryItems = sourceSnapshot.projectedItems.filter { $0.state == .working && matches($0) }
        case .all:
            let attentionIDs = Set(attentionItems.map(\.id))
            secondaryItems = sourceSnapshot.projectedItems.filter { !attentionIDs.contains($0.id) && matches($0) }
        }

        partitionRebuildCount += 1
        cachedPartition = CachedPartition(
            snapshotVersion: snapshotVersion,
            usedStoreFallback: usedStoreFallback,
            fallbackSnapshot: usedStoreFallback ? sourceSnapshot : nil,
            filter: filter,
            effectiveProjectID: activeProjectID,
            selectedHostKind: activeHost,
            attention: attentionItems,
            secondary: secondaryItems
        )
        return (attentionItems, secondaryItems)
    }

    public func partitionSessions(in store: DeckStore) -> (attention: [DeckSession], secondary: [DeckSession]) {
        let parts = partitionItems(in: store)
        return (parts.attention.map(\.session), parts.secondary.map(\.session))
    }

    public var visibleItems: [DeckSurfaceSessionItem] {
        let parts = partitionItems()
        return parts.attention + parts.secondary
    }

    public func visibleSessions(in store: DeckStore) -> [DeckSession] {
        let parts = partitionSessions(in: store)
        return parts.attention + parts.secondary
    }

    public func moveFocus(by delta: Int, store: DeckStore? = nil) {
        let parts = partitionItems(in: store)
        let list = parts.attention + parts.secondary
        guard !list.isEmpty else {
            focusedSessionID = nil
            return
        }
        guard let currentID = focusedSessionID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            focusedSessionID = delta >= 0 ? list.first?.id : list.last?.id
            return
        }
        let nextIndex = (idx + delta + list.count) % list.count
        focusedSessionID = list[nextIndex].id
    }

    public func focusedSession(in store: DeckStore? = nil) -> DeckSession? {
        let parts = partitionItems(in: store)
        let list = parts.attention + parts.secondary
        if let id = focusedSessionID, let found = list.first(where: { $0.id == id }) {
            return found.session
        }
        return list.first?.session
    }
}
