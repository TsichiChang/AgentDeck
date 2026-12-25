import Foundation

/// Local-substitutable persistence seam for acknowledged session watermarks,
/// stored separately from user preferences.
public protocol SessionReadStateStoring: Sendable {
    func load() -> [String: SessionStateWatermark]
    func save(_ watermarks: [String: SessionStateWatermark]) throws
}

/// File-backed read-state store writing `<preferences>.read-state.json` atomically.
public struct FileSessionReadStateStore: SessionReadStateStoring {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public init(preferencesURL: URL) {
        self.url = preferencesURL.deletingPathExtension().appendingPathExtension("read-state.json")
    }

    public func load() -> [String: SessionStateWatermark] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([String: SessionStateWatermark].self, from: data) else {
            return [:]
        }
        return saved
    }

    public func save(_ watermarks: [String: SessionStateWatermark]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(watermarks).write(to: url, options: .atomic)
    }
}

/// In-memory read-state store for fast, deterministic, zero-disk-I/O testing.
public final class InMemorySessionReadStateStore: SessionReadStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: SessionStateWatermark]
    private var saveFailure: (any Error)?

    public init(
        initial: [String: SessionStateWatermark] = [:],
        saveFailure: (any Error)? = nil
    ) {
        self.storage = initial
        self.saveFailure = saveFailure
    }

    public var watermarks: [String: SessionStateWatermark] {
        lock.withLock { storage }
    }

    public func setSaveFailure(_ error: (any Error)?) {
        lock.withLock { saveFailure = error }
    }

    public func load() -> [String: SessionStateWatermark] {
        lock.withLock { storage }
    }

    public func save(_ watermarks: [String: SessionStateWatermark]) throws {
        try lock.withLock {
            if let saveFailure { throw saveFailure }
            storage = watermarks
        }
    }
}

/// Serialized asynchronous background writer for acknowledged session watermarks.
/// Coalesces superseding snapshots while a write is in flight so rapid acknowledgements
/// never block `@MainActor` or reorder on disk, and supports synchronous `flush()` on shutdown/tests.
public final class SerializedReadStateWriter: @unchecked Sendable {
    private let store: any SessionReadStateStoring
    private let queue = DispatchQueue(label: "AgentDeck.readstate.writer", qos: .utility)
    private let lock = NSLock()
    private var pendingWatermarks: [String: SessionStateWatermark]?
    private var scheduled = false
    private var onErrorHandler: (@Sendable (any Error) -> Void)?
    private var unconsumedError: (any Error)?

    public init(
        store: any SessionReadStateStoring,
        onError: (@Sendable (any Error) -> Void)? = nil
    ) {
        self.store = store
        self.onErrorHandler = onError
    }

    public func setErrorHandler(_ handler: (@Sendable (any Error) -> Void)?) {
        lock.withLock { onErrorHandler = handler }
    }

    public func scheduleSave(_ watermarks: [String: SessionStateWatermark]) {
        let shouldDispatch: Bool = lock.withLock {
            pendingWatermarks = watermarks
            if scheduled {
                return false
            }
            scheduled = true
            return true
        }
        guard shouldDispatch else { return }
        queue.async { [self] in
            self.drainLoop()
        }
    }

    /// Synchronously drains any pending or in-flight watermark writes onto the backing store.
    public func flush() {
        queue.sync {
            self.drainLoop()
        }
    }

    /// Consumes and returns the latest background save error (if any) since the previous call.
    public func takeLatestError() -> (any Error)? {
        lock.withLock {
            defer { unconsumedError = nil }
            return unconsumedError
        }
    }

    private func drainLoop() {
        while true {
            let next: ([String: SessionStateWatermark], (@Sendable (any Error) -> Void)?)? = lock.withLock {
                guard let payload = pendingWatermarks else {
                    scheduled = false
                    return nil
                }
                pendingWatermarks = nil
                return (payload, onErrorHandler)
            }
            guard let (payload, errorHandler) = next else {
                return
            }
            do {
                try store.save(payload)
            } catch {
                lock.withLock { unconsumedError = error }
                errorHandler?(error)
            }
        }
    }
}

private enum SessionBoardRevision {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var counter: UInt64 = 0

    static func next() -> UInt64 {
        lock.withLock {
            counter &+= 1
            if counter == 0 { counter = 1 }
            return counter
        }
    }
}

/// Immutable, Equatable, Sendable snapshot of the authoritative Session board computed
/// by `SessionStateEngine` and consumed read-only by `DeckStore` and `DashboardSurfaceModel`.
public struct SessionBoardState: Equatable, Sendable {
    public let sessions: [DeckSession]
    public let attentionQueue: [DeckSession]
    public let visibleSessions: [DeckSession]
    public let visibleAttentionQueue: [DeckSession]
    public let selectedSessionID: String?
    public let selection: DeckSession?
    public let projectFilter: UUID?
    public let hostFilter: DeckHostKind?
    public let harnessFilter: DeckHarness?
    public let activeHarnesses: [DeckHarness]
    public let activeHostKinds: [DeckHostKind]
    public let workspaceCounts: [UUID: Int]
    public let hostCounts: [DeckHostKind: Int]
    public let harnessCounts: [DeckHarness: Int]
    public let pendingCount: Int
    public let runningCount: Int
    public let finishedCount: Int
    public let errorCount: Int
    public let favorites: Set<String>
    package let revision: UInt64
    package let sessionsRevision: UInt64

    public static let empty = SessionBoardState(
        sessions: [],
        attentionQueue: [],
        visibleSessions: [],
        visibleAttentionQueue: [],
        selectedSessionID: nil,
        selection: nil,
        projectFilter: nil,
        hostFilter: nil,
        harnessFilter: nil,
        activeHarnesses: [],
        activeHostKinds: [],
        workspaceCounts: [:],
        hostCounts: [:],
        harnessCounts: [:],
        pendingCount: 0,
        runningCount: 0,
        finishedCount: 0,
        errorCount: 0,
        favorites: [],
        revision: 0,
        sessionsRevision: 0
    )

    func stamped(revision: UInt64, sessionsRevision: UInt64) -> Self {
        SessionBoardState(
            sessions: sessions,
            attentionQueue: attentionQueue,
            visibleSessions: visibleSessions,
            visibleAttentionQueue: visibleAttentionQueue,
            selectedSessionID: selectedSessionID,
            selection: selection,
            projectFilter: projectFilter,
            hostFilter: hostFilter,
            harnessFilter: harnessFilter,
            activeHarnesses: activeHarnesses,
            activeHostKinds: activeHostKinds,
            workspaceCounts: workspaceCounts,
            hostCounts: hostCounts,
            harnessCounts: harnessCounts,
            pendingCount: pendingCount,
            runningCount: runningCount,
            finishedCount: finishedCount,
            errorCount: errorCount,
            favorites: favorites,
            revision: revision,
            sessionsRevision: sessionsRevision
        )
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.revision != 0 && lhs.revision == rhs.revision {
            return true
        }
        guard lhs.projectFilter == rhs.projectFilter,
              lhs.hostFilter == rhs.hostFilter,
              lhs.harnessFilter == rhs.harnessFilter,
              lhs.selectedSessionID == rhs.selectedSessionID,
              lhs.favorites == rhs.favorites else {
            return false
        }
        if lhs.sessionsRevision != 0 && lhs.sessionsRevision == rhs.sessionsRevision {
            return true
        }
        return lhs.sessions == rhs.sessions
    }
}

/// Result returned by pure mutating `SessionStateEngine` operations.
public struct SessionStateUpdate: Sendable {
    public let state: SessionBoardState
    public let boardChanged: Bool
    public let transitionedSessions: [DeckSession]
    /// Non-nil when acknowledged watermarks changed during this operation and should be persisted
    /// asynchronously by the caller (such as `DeckStore`). `SessionStateEngine` itself performs zero disk I/O.
    public let dirtyWatermarks: [String: SessionStateWatermark]?
    public let readStateSaveError: (any Error)?

    public init(
        state: SessionBoardState,
        boardChanged: Bool,
        transitionedSessions: [DeckSession] = [],
        dirtyWatermarks: [String: SessionStateWatermark]? = nil,
        readStateSaveError: (any Error)? = nil
    ) {
        self.state = state
        self.boardChanged = boardChanged
        self.transitionedSessions = transitionedSessions
        self.dirtyWatermarks = dirtyWatermarks
        self.readStateSaveError = readStateSaveError
    }
}

/// Single deep, pure, non-UI engine owning the full Session pipeline:
/// snapshot projection -> persisted/host-visit/root-completionRead reconciliation ->
/// pure watermark dirty-intent emission -> transition deduplication -> global Attention Queue ->
/// filtered visible board, selection synchronization, and workspace/host/harness counts.
public struct SessionStateEngine: Sendable {
    public static let watermarkRetentionLimit = 2048

    public private(set) var state: SessionBoardState = .empty
    public private(set) var harnessCatalog: HarnessCatalog
    public private(set) var lastSnapshot: MonitorSnapshot?

    private var watermarks: [String: SessionStateWatermark]
    private var knownStates: [String: DeckState] = [:]
    private var lastHosts: ResolvedSnapshotHosts = .init()
    private var configuredProjects: [DeckProject] = []

    public init(
        initialWatermarks: [String: SessionStateWatermark] = [:],
        favorites: Set<String> = [],
        harnessCatalog: HarnessCatalog = .bundledDefault
    ) {
        self.watermarks = initialWatermarks
        self.harnessCatalog = harnessCatalog
        if !favorites.isEmpty {
            let initial = Self.buildBoardState(
                sessions: [],
                projectFilter: nil,
                hostFilter: nil,
                harnessFilter: nil,
                selectedSessionID: nil,
                favorites: favorites
            )
            self.state = initial.stamped(
                revision: SessionBoardRevision.next(),
                sessionsRevision: SessionBoardRevision.next()
            )
        }
    }

    public init(
        readStateStore: any SessionReadStateStoring,
        favorites: Set<String> = [],
        harnessCatalog: HarnessCatalog = .bundledDefault
    ) {
        self.init(
            initialWatermarks: readStateStore.load(),
            favorites: favorites,
            harnessCatalog: harnessCatalog
        )
    }

    public init(
        preferencesURL: URL,
        favorites: Set<String> = [],
        harnessCatalog: HarnessCatalog = .bundledDefault
    ) {
        self.init(
            readStateStore: FileSessionReadStateStore(preferencesURL: preferencesURL),
            favorites: favorites,
            harnessCatalog: harnessCatalog
        )
    }

    // MARK: - Read-Only Accessors

    public var hasIngestedSnapshot: Bool { lastSnapshot != nil }
    public var sessions: [DeckSession] { state.sessions }
    public var attentionQueue: [DeckSession] { state.attentionQueue }
    public var visibleSessions: [DeckSession] { state.visibleSessions }
    public var visibleAttentionQueue: [DeckSession] { state.visibleAttentionQueue }
    public var selectedSessionID: String? { state.selectedSessionID }
    public var selection: DeckSession? { state.selection }
    public var projectFilter: UUID? { state.projectFilter }
    public var hostFilter: DeckHostKind? { state.hostFilter }
    public var harnessFilter: DeckHarness? { state.harnessFilter }
    public var activeHarnesses: [DeckHarness] { state.activeHarnesses }
    public var activeHostKinds: [DeckHostKind] { state.activeHostKinds }
    public var workspaceCounts: [UUID: Int] { state.workspaceCounts }
    public var hostCounts: [DeckHostKind: Int] { state.hostCounts }
    public var harnessCounts: [DeckHarness: Int] { state.harnessCounts }
    public var pendingCount: Int { state.pendingCount }
    public var runningCount: Int { state.runningCount }
    public var finishedCount: Int { state.finishedCount }
    public var errorCount: Int { state.errorCount }
    public var acknowledgedWatermarks: [String: SessionStateWatermark] { watermarks }

    // MARK: - Explicit Actions

    /// Single-pass atomic ingestion:
    /// 1. Projects active non-archived sessions (deduplicating stale shadows & matching projects/hosts).
    /// 2. Reconciles persisted watermarks, T3/host `lastVisitedAt`, and root `metadata.completionRead == true`
    ///    before finalizing `hasUnseenFinished` / `hasUnseenError` and persisting updated watermarks.
    /// 3. Emits deduplicated transitions only after read/visit reconciliation.
    /// 4. Computes the global `Attention Queue`, filtered `visibleSessions`, `selectedSessionID`
    ///    (without auto-acknowledging unread state), and workspace/host/harness counts.
    @discardableResult
    public mutating func ingest(
        snapshot: MonitorSnapshot,
        hosts: ResolvedSnapshotHosts = .init(),
        projects: [DeckProject]? = nil,
        favorites: Set<String>? = nil,
        harnessCatalog: HarnessCatalog? = nil,
        autoSort: Bool = true
    ) -> SessionStateUpdate {
        lastSnapshot = snapshot
        lastHosts = hosts
        if let projects {
            configuredProjects = projects
        }
        if let harnessCatalog {
            self.harnessCatalog = harnessCatalog
        }
        let activeFavorites = favorites ?? state.favorites
        return runIngestionPipeline(
            snapshot: snapshot,
            hosts: hosts,
            projects: configuredProjects,
            favorites: activeFavorites,
            harnessCatalog: self.harnessCatalog,
            projectFilter: state.projectFilter,
            hostFilter: state.hostFilter,
            harnessFilter: state.harnessFilter,
            selectedSessionID: state.selectedSessionID,
            autoSort: autoSort
        )
    }

    /// Re-runs projection and board state when preferences, configured projects, favorites,
    /// T3 availability, or host metadata change without a new `MonitorSnapshot` arriving.
    @discardableResult
    public mutating func reapplyContext(
        hosts: ResolvedSnapshotHosts? = nil,
        projects: [DeckProject]? = nil,
        favorites: Set<String>? = nil,
        harnessCatalog: HarnessCatalog? = nil,
        removedProjectIDs: Set<UUID> = [],
        t3Enabled: Bool? = nil,
        autoSort: Bool = true
    ) -> SessionStateUpdate {
        if let hosts {
            lastHosts = hosts
        }
        if let projects {
            configuredProjects = projects
        }
        if let harnessCatalog {
            self.harnessCatalog = harnessCatalog
        }
        let activeFavorites = favorites ?? state.favorites
        var nextProjectFilter = state.projectFilter
        if let pf = nextProjectFilter, removedProjectIDs.contains(pf) {
            nextProjectFilter = nil
        }
        var nextHostFilter = state.hostFilter
        if t3Enabled == false && nextHostFilter == .t3 {
            nextHostFilter = nil
        }

        if let snapshot = lastSnapshot {
            return runIngestionPipeline(
                snapshot: snapshot,
                hosts: lastHosts,
                projects: configuredProjects,
                favorites: activeFavorites,
                harnessCatalog: self.harnessCatalog,
                projectFilter: nextProjectFilter,
                hostFilter: nextHostFilter,
                harnessFilter: state.harnessFilter,
                selectedSessionID: state.selectedSessionID,
                autoSort: autoSort
            )
        }

        var nextSessions = state.sessions
        if autoSort && activeFavorites != state.favorites {
            nextSessions.sort { Self.sidebarEarlier($0, $1, favorites: activeFavorites) }
        }
        let nextState = Self.buildBoardState(
            sessions: nextSessions,
            projectFilter: nextProjectFilter,
            hostFilter: nextHostFilter,
            harnessFilter: state.harnessFilter,
            selectedSessionID: state.selectedSessionID,
            favorites: activeFavorites
        )
        let changed = commitBoardState(nextState)
        return SessionStateUpdate(state: state, boardChanged: changed)
    }

    /// Marks an unseen `error` or `finished` Session as read and returns dirty watermarks for async persistence.
    /// `waiting_input` sessions remain in the `Attention Queue` until the monitor resolves the blocker.
    @discardableResult
    public mutating func acknowledge(sessionID: String) -> SessionStateUpdate {
        guard let index = state.sessions.firstIndex(where: { $0.id == sessionID }),
              state.sessions[index].hasUnseenError || state.sessions[index].hasUnseenFinished else {
            return SessionStateUpdate(state: state, boardChanged: false)
        }
        var nextSessions = state.sessions
        nextSessions[index].hasUnseenError = false
        nextSessions[index].hasUnseenFinished = false
        let watermark = nextSessions[index].watermark
        let dirtyWatermarks = mergeAndPruneWatermarks([sessionID: watermark], activeSessions: nextSessions)
        let nextState = Self.buildBoardState(
            sessions: nextSessions,
            projectFilter: state.projectFilter,
            hostFilter: state.hostFilter,
            harnessFilter: state.harnessFilter,
            selectedSessionID: state.selectedSessionID,
            favorites: state.favorites
        )
        state = nextState.stamped(
            revision: SessionBoardRevision.next(),
            sessionsRevision: SessionBoardRevision.next()
        )
        return SessionStateUpdate(
            state: state,
            boardChanged: true,
            transitionedSessions: [],
            dirtyWatermarks: dirtyWatermarks
        )
    }

    /// Selects a Session by ID, clearing only active filters that would hide it,
    /// and optionally acknowledging unseen `error`/`finished` state in the same atomic update.
    @discardableResult
    public mutating func select(sessionID: String, acknowledge: Bool = true) -> SessionStateUpdate {
        guard let index = state.sessions.firstIndex(where: { $0.id == sessionID }) else {
            return SessionStateUpdate(state: state, boardChanged: false)
        }

        var nextSessions = state.sessions
        var nextProjectFilter = state.projectFilter
        var nextHostFilter = state.hostFilter
        var nextHarnessFilter = state.harnessFilter

        let match = nextSessions[index]
        if !Self.matchesFilters(
            match,
            projectFilter: nextProjectFilter,
            hostFilter: nextHostFilter,
            harnessFilter: nextHarnessFilter
        ) {
            if let pf = nextProjectFilter, pf != match.project.id {
                nextProjectFilter = nil
            }
            if let hf = nextHostFilter, hf != match.host.kind {
                nextHostFilter = nil
            }
            if let har = nextHarnessFilter, har != match.harness {
                nextHarnessFilter = nil
            }
        }

        var dirtyWatermarks: [String: SessionStateWatermark]?
        var didAcknowledge = false
        if acknowledge && (nextSessions[index].hasUnseenError || nextSessions[index].hasUnseenFinished) {
            nextSessions[index].hasUnseenError = false
            nextSessions[index].hasUnseenFinished = false
            didAcknowledge = true
            dirtyWatermarks = mergeAndPruneWatermarks([sessionID: nextSessions[index].watermark], activeSessions: nextSessions)
        }

        let nextState = Self.buildBoardState(
            sessions: nextSessions,
            projectFilter: nextProjectFilter,
            hostFilter: nextHostFilter,
            harnessFilter: nextHarnessFilter,
            selectedSessionID: sessionID,
            favorites: state.favorites,
            sessionsRevision: didAcknowledge ? 0 : state.sessionsRevision
        )
        let changed = commitBoardState(nextState, sessionsUnchanged: !didAcknowledge)
        return SessionStateUpdate(
            state: state,
            boardChanged: changed,
            transitionedSessions: [],
            dirtyWatermarks: dirtyWatermarks
        )
    }

    /// Selects a currently visible Session by index without clearing filters or auto-acknowledging.
    @discardableResult
    public mutating func selectVisible(at index: Int, acknowledge: Bool = false) -> SessionStateUpdate {
        guard state.visibleSessions.indices.contains(index) else {
            return SessionStateUpdate(state: state, boardChanged: false)
        }
        return select(sessionID: state.visibleSessions[index].id, acknowledge: acknowledge)
    }

    @discardableResult
    public mutating func setProjectFilter(_ projectID: UUID?) -> SessionStateUpdate {
        applyFilterChange(
            projectFilter: projectID,
            hostFilter: state.hostFilter,
            harnessFilter: state.harnessFilter
        )
    }

    @discardableResult
    public mutating func setHostFilter(_ hostKind: DeckHostKind?) -> SessionStateUpdate {
        applyFilterChange(
            projectFilter: state.projectFilter,
            hostFilter: hostKind,
            harnessFilter: state.harnessFilter
        )
    }

    @discardableResult
    public mutating func setHarnessFilter(_ harness: DeckHarness?) -> SessionStateUpdate {
        applyFilterChange(
            projectFilter: state.projectFilter,
            hostFilter: state.hostFilter,
            harnessFilter: harness
        )
    }

    /// Explicitly re-sorts the sidebar board by favorites, non-stale, canonical state priority, and recency.
    @discardableResult
    public mutating func prioritize(favorites: Set<String>? = nil) -> SessionStateUpdate {
        let activeFavorites = favorites ?? state.favorites
        var sorted = state.sessions
        sorted.sort { Self.earlier($0, $1, favorites: activeFavorites) }
        let nextState = Self.buildBoardState(
            sessions: sorted,
            projectFilter: state.projectFilter,
            hostFilter: state.hostFilter,
            harnessFilter: state.harnessFilter,
            selectedSessionID: state.selectedSessionID,
            favorites: activeFavorites
        )
        let changed = commitBoardState(nextState)
        return SessionStateUpdate(state: state, boardChanged: changed)
    }

    private mutating func commitBoardState(
        _ candidate: SessionBoardState,
        sessionsUnchanged: Bool = false
    ) -> Bool {
        guard candidate != state else { return false }
        let nextSessionsRev: UInt64
        if sessionsUnchanged {
            nextSessionsRev = state.sessionsRevision != 0 ? state.sessionsRevision : SessionBoardRevision.next()
        } else if state.sessionsRevision != 0 && candidate.sessions == state.sessions {
            nextSessionsRev = state.sessionsRevision
        } else {
            nextSessionsRev = SessionBoardRevision.next()
        }
        state = candidate.stamped(
            revision: SessionBoardRevision.next(),
            sessionsRevision: nextSessionsRev
        )
        return true
    }

    // MARK: - Single-Pass Pipeline Internals

    private mutating func runIngestionPipeline(
        snapshot: MonitorSnapshot,
        hosts: ResolvedSnapshotHosts,
        projects: [DeckProject],
        favorites: Set<String>,
        harnessCatalog: HarnessCatalog,
        projectFilter: UUID?,
        hostFilter: DeckHostKind?,
        harnessFilter: DeckHarness?,
        selectedSessionID: String?,
        autoSort: Bool
    ) -> SessionStateUpdate {
        let persistent = hosts.persistentHostSessionIDs
        let projectIndex = DeckProjectIndex(projects)

        var projected: [DeckSession] = []
        projected.reserveCapacity(snapshot.sessions.count)
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(snapshot.sessions.count)
        var newlyReconciledWatermarks: [String: SessionStateWatermark] = [:]

        // Pass 1+2 combined: active filtering, stale-shadow dedup, projection, and read/visit reconciliation.
        for aggregate in snapshot.sessions {
            guard !aggregate.archived && (aggregate.isAlive || aggregate.hasPersistentHost(in: persistent)) else {
                continue
            }
            let id = aggregate.sessionId
            let existingIndex = indexByID[id]
            if let existingIndex, !(projected[existingIndex].isStale && aggregate.aggregatedState != .stale) {
                continue
            }
            let usesProcessHost = harnessCatalog[aggregate.harness]?.processHost ?? aggregate.harness.usesProcessHost
            let host = hosts.hostsBySessionID[id] ?? .statusOnly(kind: usesProcessHost ? .unknownTerminal : .observer)
            let (session, reconciledWatermark) = Self.projectAndReconcile(
                aggregate: aggregate,
                projectIndex: projectIndex,
                persistedWatermark: watermarks[id],
                hostVisitedAt: hosts.lastVisitedAtBySessionID[id],
                host: host,
                hasPersistentHostEntry: aggregate.hasPersistentHost(in: persistent),
                externalLink: hosts.externalLinksBySessionID[id]
            )
            if let existingIndex {
                projected[existingIndex] = session
            } else {
                indexByID[id] = projected.count
                projected.append(session)
            }
            if let reconciledWatermark {
                newlyReconciledWatermarks[id] = reconciledWatermark
            }
        }

        let orderedSessions: [DeckSession]
        if autoSort {
            projected.sort { Self.sidebarEarlier($0, $1, favorites: favorites) }
            orderedSessions = projected
        } else {
            var old: [DeckSession] = []
            old.reserveCapacity(min(state.sessions.count, projected.count))
            var keptIDs = Set<String>()
            keptIDs.reserveCapacity(old.capacity)
            for previous in state.sessions {
                if let idx = indexByID[previous.id] {
                    old.append(projected[idx])
                    keptIDs.insert(previous.id)
                }
            }
            var added = projected.filter { !keptIDs.contains($0.id) }
            added.sort { Self.earlier($0, $1, favorites: favorites) }
            orderedSessions = old + added
        }

        let dirtyWatermarks: [String: SessionStateWatermark]? = newlyReconciledWatermarks.isEmpty
            ? nil
            : mergeAndPruneWatermarks(newlyReconciledWatermarks, activeSessions: orderedSessions)

        // Pass 3: Transition detection runs strictly AFTER read/visit reconciliation.
        let transitions = detectTransitions(in: orderedSessions)

        // Pass 4: Auto-clear missing harness filter, build Attention Queue, filtered visible board,
        // selection sync (never auto-acknowledging), and workspace/host/harness counts.
        let effectiveHarnessFilter: DeckHarness?
        if let harnessFilter, !orderedSessions.contains(where: { $0.harness == harnessFilter }) {
            effectiveHarnessFilter = nil
        } else {
            effectiveHarnessFilter = harnessFilter
        }

        let nextState = Self.buildBoardState(
            sessions: orderedSessions,
            projectFilter: projectFilter,
            hostFilter: hostFilter,
            harnessFilter: effectiveHarnessFilter,
            selectedSessionID: selectedSessionID,
            favorites: favorites
        )
        let changed = commitBoardState(nextState)
        return SessionStateUpdate(
            state: state,
            boardChanged: changed,
            transitionedSessions: transitions,
            dirtyWatermarks: dirtyWatermarks
        )
    }

    private mutating func applyFilterChange(
        projectFilter: UUID?,
        hostFilter: DeckHostKind?,
        harnessFilter: DeckHarness?
    ) -> SessionStateUpdate {
        let unfiltered = (projectFilter == nil && hostFilter == nil && harnessFilter == nil)
        let nextVisible: [DeckSession]
        let nextVisibleAttention: [DeckSession]
        if unfiltered {
            nextVisible = state.sessions
            nextVisibleAttention = state.attentionQueue
        } else {
            nextVisible = state.sessions.filter {
                Self.matchesFilters($0, projectFilter: projectFilter, hostFilter: hostFilter, harnessFilter: harnessFilter)
            }
            nextVisibleAttention = state.attentionQueue.filter {
                Self.matchesFilters($0, projectFilter: projectFilter, hostFilter: hostFilter, harnessFilter: harnessFilter)
            }
        }

        let (nextSelectedID, nextSelection) = Self.resolveSelection(
            currentSelectedID: state.selectedSessionID,
            in: nextVisible
        )

        let nextState = SessionBoardState(
            sessions: state.sessions,
            attentionQueue: state.attentionQueue,
            visibleSessions: nextVisible,
            visibleAttentionQueue: nextVisibleAttention,
            selectedSessionID: nextSelectedID,
            selection: nextSelection,
            projectFilter: projectFilter,
            hostFilter: hostFilter,
            harnessFilter: harnessFilter,
            activeHarnesses: state.activeHarnesses,
            activeHostKinds: state.activeHostKinds,
            workspaceCounts: state.workspaceCounts,
            hostCounts: state.hostCounts,
            harnessCounts: state.harnessCounts,
            pendingCount: state.pendingCount,
            runningCount: state.runningCount,
            finishedCount: state.finishedCount,
            errorCount: state.errorCount,
            favorites: state.favorites,
            revision: 0,
            sessionsRevision: state.sessionsRevision
        )
        let changed = commitBoardState(nextState, sessionsUnchanged: true)
        return SessionStateUpdate(state: state, boardChanged: changed)
    }

    private mutating func mergeAndPruneWatermarks(
        _ changes: [String: SessionStateWatermark],
        activeSessions: [DeckSession]
    ) -> [String: SessionStateWatermark]? {
        guard !changes.isEmpty else { return nil }
        watermarks.merge(changes) { _, new in new }

        // A startup snapshot can be empty or partial. Only prune inactive history under pressure.
        if watermarks.count > Self.watermarkRetentionLimit {
            let active = Set(activeSessions.map(\.id))
            let inactive = watermarks.filter { !active.contains($0.key) }.sorted {
                DeckSession.compareTimestampsDescending($0.value.stateSince, $1.value.stateSince) == .orderedDescending
            }
            for entry in inactive.prefix(watermarks.count - Self.watermarkRetentionLimit) {
                watermarks.removeValue(forKey: entry.key)
            }
        }

        return watermarks
    }

    private mutating func detectTransitions(in sessions: [DeckSession]) -> [DeckSession] {
        var nextKnown: [String: DeckState] = [:]
        nextKnown.reserveCapacity(sessions.count)
        var changes: [DeckSession] = []

        for session in sessions {
            let current = session.state
            if current == .stale {
                // Keep previous non-stale baseline intact so waiting_input -> stale -> waiting_input never spams.
                if let previous = knownStates[session.id] {
                    nextKnown[session.id] = previous
                }
                continue
            }
            let previous = knownStates[session.id]
            nextKnown[session.id] = current
            guard let previous, previous != current else {
                continue
            }
            switch current {
            case .waitingInput:
                changes.append(session)
            case .error where session.hasUnseenError:
                changes.append(session)
            case .finished where session.isAlive && !session.isTerminalExitReason && session.hasUnseenFinished:
                changes.append(session)
            default:
                break
            }
        }

        knownStates = nextKnown
        return changes
    }

    // MARK: - Single-Pass Projection & Reconciliation

    static func projectAndReconcile(
        aggregate: MonitorSessionAggregate,
        projectIndex: DeckProjectIndex,
        persistedWatermark: SessionStateWatermark?,
        hostVisitedAt: Date?,
        host: DeckHost,
        hasPersistentHostEntry: Bool,
        externalLink: String?
    ) -> (session: DeckSession, reconciledWatermark: SessionStateWatermark?) {
        let rootInstance = aggregate.rootInstance
        let state = aggregate.aggregatedState
        let matchingStateInstances = aggregate.instances.filter { $0.primaryState == state }
        let representative = (rootInstance?.primaryState == state ? rootInstance : nil)
            ?? matchingStateInstances.first
            ?? rootInstance

        let reason = aggregate.effectiveReason

        let cwd = rootInstance?.metadata.cwd?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.cwd?.nonEmptyTrimmed }.first
        let workspaceRoot = rootInstance?.metadata.workspaceRoot?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.workspaceRoot?.nonEmptyTrimmed }.first
        let project = projectIndex.resolve(workspaceRoot ?? cwd)

        let rawTitle = rootInstance?.metadata.title?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.title?.nonEmptyTrimmed }.first
            ?? rootInstance?.activitySummary?.nonEmptyTrimmed

        let model = rootInstance?.metadata.model?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.model?.nonEmptyTrimmed }.first
        let harnessVersion = rootInstance?.metadata.harnessVersion?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.harnessVersion?.nonEmptyTrimmed }.first

        let aliveBlockers = aggregate.aliveBlockers

        let summary: String? = {
            switch state {
            case .waitingInput:
                return aliveBlockers.lazy.compactMap { $0.summary?.nonEmptyTrimmed }.first
                    ?? representative?.activitySummary?.nonEmptyTrimmed
            case .error:
                return matchingStateInstances.lazy.compactMap {
                    $0.errorMessage?.nonEmptyTrimmed ?? $0.errorCode?.nonEmptyTrimmed
                }.first ?? representative?.activitySummary?.nonEmptyTrimmed
            default:
                return rootInstance?.activitySummary?.nonEmptyTrimmed
                    ?? representative?.activitySummary?.nonEmptyTrimmed
            }
        }()

        let stateSince = aggregate.effectiveStateSince
        let turnGeneration = rootInstance?.turnGeneration
            ?? matchingStateInstances.map(\.turnGeneration).max()
            ?? 0
        let process = aggregate.activeProcessFingerprint

        let watermark = SessionStateWatermark(
            state: state,
            stateSince: stateSince,
            turnGeneration: turnGeneration
        )
        let matchedPersisted = watermark.matchesAcknowledgement(persistedWatermark)
        let terminalExit = DeckSession.isTerminalExitReason(reason)
        let hasUnseenError = (state == .error) && !matchedPersisted

        let hasUnseenFinished: Bool
        let reconciledWatermark: SessionStateWatermark?
        if state == .finished && !terminalExit && !matchedPersisted {
            let rootID = aggregate.rootInstanceId ?? aggregate.sessionId
            let confirmedByRoot = aggregate.instances.contains {
                $0.instanceId == rootID
                    && $0.primaryState == .finished
                    && $0.metadata.completionRead == true
            }
            let confirmedByHostVisit: Bool
            if confirmedByRoot {
                confirmedByHostVisit = false
            } else if let hostVisitedAt,
                      let completed = RFC3339DateParser.parse(stateSince),
                      hostVisitedAt >= completed {
                confirmedByHostVisit = true
            } else {
                confirmedByHostVisit = false
            }

            if confirmedByRoot || confirmedByHostVisit {
                hasUnseenFinished = false
                reconciledWatermark = watermark
            } else {
                hasUnseenFinished = true
                reconciledWatermark = nil
            }
        } else {
            hasUnseenFinished = false
            reconciledWatermark = nil
        }

        let nativeID = aggregate.nativeSessionID
        let session = DeckSession(
            projectedSessionId: aggregate.sessionId,
            nativeSessionId: nativeID,
            harness: aggregate.harness,
            state: state,
            lifecycle: aggregate.isAlive ? .alive : .ended,
            reason: reason,
            title: DeckSession.resolveTitle(host: host, title: rawTitle, project: project, nativeID: nativeID),
            summary: summary,
            cwd: cwd,
            workspaceRoot: workspaceRoot,
            project: project,
            model: model,
            harnessVersion: harnessVersion,
            updatedAt: aggregate.updatedAt,
            stateSince: stateSince,
            turnGeneration: turnGeneration,
            rootInstanceId: aggregate.rootInstanceId,
            groupId: aggregate.groupId,
            hasDegradedNodes: aggregate.hasDegradedNodes,
            countsByState: aggregate.countsByState,
            attentionInstances: aggregate.attentionInstances,
            pendingBlockers: aliveBlockers,
            process: process,
            instances: aggregate.instances,
            host: host,
            hasPersistentHostEntry: hasPersistentHostEntry,
            hasUnseenError: hasUnseenError,
            hasUnseenFinished: hasUnseenFinished,
            externalLink: externalLink ?? host.deepLink
        )
        return (session, reconciledWatermark)
    }

    // MARK: - Board Projection & Ordering

    package static func boardState(from snapshot: DeckSurfaceSnapshot) -> SessionBoardState {
        buildBoardState(
            sessions: snapshot.sessions,
            projectFilter: nil,
            hostFilter: nil,
            harnessFilter: nil,
            selectedSessionID: nil,
            favorites: []
        )
    }

    private static func buildBoardState(
        sessions: [DeckSession],
        projectFilter: UUID?,
        hostFilter: DeckHostKind?,
        harnessFilter: DeckHarness?,
        selectedSessionID: String?,
        favorites: Set<String>,
        sessionsRevision: UInt64 = 0
    ) -> SessionBoardState {
        let unfiltered = (projectFilter == nil && hostFilter == nil && harnessFilter == nil)
        var pending = 0
        var working = 0
        var finished = 0
        var errors = 0
        var attention: [DeckSession] = []
        var visible: [DeckSession] = []
        if !unfiltered {
            visible.reserveCapacity(sessions.count)
        }
        var workspaceCounts: [UUID: Int] = [:]
        var hostCounts: [DeckHostKind: Int] = [:]
        var harnessCounts: [DeckHarness: Int] = [:]

        for session in sessions {
            workspaceCounts[session.project.id, default: 0] += 1
            hostCounts[session.host.kind, default: 0] += 1
            harnessCounts[session.harness, default: 0] += 1

            if !session.isStale {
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
                    break
                }
                if session.requiresAttention {
                    attention.append(session)
                }
            }

            if !unfiltered && matchesFilters(
                session,
                projectFilter: projectFilter,
                hostFilter: hostFilter,
                harnessFilter: harnessFilter
            ) {
                visible.append(session)
            }
        }

        attention.sort(by: Self.attentionEarlier)

        let visibleSessions = unfiltered ? sessions : visible
        let visibleAttentionQueue = unfiltered
            ? attention
            : attention.filter {
                matchesFilters($0, projectFilter: projectFilter, hostFilter: hostFilter, harnessFilter: harnessFilter)
            }

        let activeHarnesses = harnessCounts.keys.sorted { $0.rawValue < $1.rawValue }
        let activeHostKinds = DeckHostKind.allCases.filter { hostCounts[$0] != nil }
        let (resolvedSelectedID, resolvedSelection) = resolveSelection(
            currentSelectedID: selectedSessionID,
            in: visibleSessions
        )

        return SessionBoardState(
            sessions: sessions,
            attentionQueue: attention,
            visibleSessions: visibleSessions,
            visibleAttentionQueue: visibleAttentionQueue,
            selectedSessionID: resolvedSelectedID,
            selection: resolvedSelection,
            projectFilter: projectFilter,
            hostFilter: hostFilter,
            harnessFilter: harnessFilter,
            activeHarnesses: activeHarnesses,
            activeHostKinds: activeHostKinds,
            workspaceCounts: workspaceCounts,
            hostCounts: hostCounts,
            harnessCounts: harnessCounts,
            pendingCount: pending,
            runningCount: working,
            finishedCount: finished,
            errorCount: errors,
            favorites: favorites,
            revision: 0,
            sessionsRevision: sessionsRevision
        )
    }

    private static func matchesFilters(
        _ session: DeckSession,
        projectFilter: UUID?,
        hostFilter: DeckHostKind?,
        harnessFilter: DeckHarness?
    ) -> Bool {
        if let projectFilter, session.project.id != projectFilter {
            return false
        }
        if let hostFilter, session.host.kind != hostFilter {
            return false
        }
        if let harnessFilter, session.harness != harnessFilter {
            return false
        }
        return true
    }

    private static func resolveSelection(
        currentSelectedID: String?,
        in visible: [DeckSession]
    ) -> (String?, DeckSession?) {
        if let currentSelectedID,
           let existing = visible.first(where: { $0.id == currentSelectedID }) {
            return (existing.id, existing)
        }
        if let first = visible.first {
            return (first.id, first)
        }
        return (nil, nil)
    }

    // The Attention Queue is global. Sidebar filters and favorites never reorder it.
    private static func attentionEarlier(_ lhs: DeckSession, _ rhs: DeckSession) -> Bool {
        AttentionQueueNavigator.isEarlier(lhs, rhs)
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

extension DeckSession {
    public init(
        aggregate: MonitorSessionAggregate,
        projects: [DeckProject],
        acknowledged: SessionStateWatermark? = nil,
        host: DeckHost = .statusOnly(kind: .unknownTerminal),
        hasPersistentHostEntry: Bool = false,
        externalLink: String? = nil
    ) {
        self = SessionStateEngine.projectAndReconcile(
            aggregate: aggregate,
            projectIndex: DeckProjectIndex(projects),
            persistedWatermark: acknowledged,
            hostVisitedAt: nil,
            host: host,
            hasPersistentHostEntry: hasPersistentHostEntry,
            externalLink: externalLink
        ).session
    }
}
