import AgentDeckDomain
import Combine
import Foundation

/// Built-in graphical Display Surface backing the Main Dashboard's unbounded concurrent active Session stage.
/// Purely read-only snapshot view model: all filtering, selection, Attention Queue ordering, and counts
/// are computed authoritatively by `SessionStateEngine` and pushed one-way from `DeckStore`.
@MainActor
public final class DashboardSurfaceModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "main-dashboard"
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public private(set) var board: SessionBoardState = .empty
    public private(set) var items: [DeckSurfaceSessionItem] = []
    public private(set) var attentionItems: [DeckSurfaceSessionItem] = []
    private var hasBoardProjection = false

    public init() {}

    public func render(snapshot: DeckSurfaceSnapshot) {
        guard self.snapshot != snapshot else { return }
        self.snapshot = snapshot
        if !hasBoardProjection {
            self.board = SessionStateEngine.boardState(from: snapshot)
            self.items = snapshot.projectedItems
            self.attentionItems = snapshot.projectedAttentionItems
        } else {
            recomputeProjectedItems()
        }
    }

    public func render(board: SessionBoardState, snapshot: DeckSurfaceSnapshot? = nil) {
        hasBoardProjection = true
        var changed = false
        if self.board != board {
            self.board = board
            changed = true
        }
        if let snapshot, self.snapshot != snapshot {
            self.snapshot = snapshot
            changed = true
        }
        if changed {
            recomputeProjectedItems()
        }
    }

    private func recomputeProjectedItems() {
        let sameSessions = board.sessionsRevision != 0 && snapshot.sourceSessionsRevision == board.sessionsRevision
        let unfiltered = board.projectFilter == nil && board.hostFilter == nil && board.harnessFilter == nil
        if sameSessions && unfiltered {
            items = snapshot.projectedItems
            attentionItems = snapshot.projectedAttentionItems
            return
        }
        if sameSessions {
            items = board.visibleSessions.map { snapshot.projectedItemForMatchingRevision(session: $0) }
            attentionItems = board.visibleAttentionQueue.map { snapshot.projectedItemForMatchingRevision(session: $0) }
            return
        }
        items = board.visibleSessions.map { snapshot.projectedItem(for: $0) }
        attentionItems = board.visibleAttentionQueue.map { snapshot.projectedItem(for: $0) }
    }

    public var visibleSessions: [DeckSession] { board.visibleSessions }
    public var visibleAttentionQueue: [DeckSession] { board.visibleAttentionQueue }
    public var selectedSessionID: String? { board.selectedSessionID }
    public var projectFilter: UUID? { board.projectFilter }
    public var hostFilter: DeckHostKind? { board.hostFilter }
    public var harnessFilter: DeckHarness? { board.harnessFilter }
    public var activeHarnesses: [DeckHarness] { board.activeHarnesses }
    public var activeHostKinds: [DeckHostKind] { board.activeHostKinds }
    public var workspaceCounts: [UUID: Int] { board.workspaceCounts }
    public var hostCounts: [DeckHostKind: Int] { board.hostCounts }
    public var harnessCounts: [DeckHarness: Int] { board.harnessCounts }
    public var pendingCount: Int { board.pendingCount }
    public var runningCount: Int { board.runningCount }
    public var finishedCount: Int { board.finishedCount }
    public var errorCount: Int { board.errorCount }
}
