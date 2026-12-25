import Combine
import Foundation
import Made90Lighting

@MainActor
public final class DeckStore: ObservableObject {
    private struct RegisteredDisplaySurface {
        let id: String
        weak var surface: (any DisplaySurface)?
    }

    @Published public private(set) var preferences: DeckPreferences
    @Published public private(set) var t3Availability: T3AvailabilitySnapshot
    @Published public private(set) var discoveredProjects: [DeckProject] = []
    @Published public private(set) var boardState: SessionBoardState = .empty
    @Published public private(set) var surfaceSnapshot: DeckSurfaceSnapshot = .empty
    public let dashboardSurface = DashboardSurfaceModel()
    public private(set) var keyIndicators: [Made90Key: DeckKeyIndicator] = [:]

    public var filter: UUID? {
        get { boardState.projectFilter }
        set { setProjectFilter(newValue) }
    }
    public var hostFilter: DeckHostKind? {
        get { boardState.hostFilter }
        set { setHostFilter(newValue) }
    }
    public var harnessFilter: DeckHarness? {
        get { boardState.harnessFilter }
        set { setHarnessFilter(newValue) }
    }

    public func setProjectFilter(_ projectID: UUID?) {
        applyBoardMutation(engine.setProjectFilter(projectID))
    }

    public func setHostFilter(_ hostKind: DeckHostKind?) {
        applyBoardMutation(engine.setHostFilter(hostKind))
    }

    public func setHarnessFilter(_ harness: DeckHarness?) {
        applyBoardMutation(engine.setHarnessFilter(harness))
    }

    public var selectedID: String? { boardState.selectedSessionID }
    public var sessions: [DeckSession] { boardState.sessions }
    @Published public private(set) var isMonitorConnected = false
    @Published private var commands = CommandGate()
    public var isSending: Bool { commands.isSending }
    public var intent: ActionIntent? { commands.intent }
    @Published public private(set) var errors: [String] = []
    @Published public private(set) var lastRefresh: Date?
    @Published public var message: String?
    @Published public var hotkeyMessage: String?
    @Published public var ambientMessage = "灯带同步已关闭。"
    public let ambientLive = AmbientLiveState()

    private let monitor: any AgentMonitorStreaming
    private let t3Host: T3HostAdapter
    private let hostResolver: any SessionHostResolving
    private let hostRouter: any HostRouting
    private let persistence: PreferenceStore
    private var engine: SessionStateEngine
    private var monitorTask: Task<Void, Never>?
    private var hostVisitTask: Task<Void, Never>?
    private var discoveredProjectsTask: Task<Void, Never>?
    private var monitorTaskGeneration: UInt64 = 0
    private var discoveredProjectsGeneration: UInt64 = 0
    private var monitoringRequested = false
    private var ambientHardwareCancellable: AnyCancellable?
    private var lastDesktopWarning: String?
    private var surfaces: [RegisteredDisplaySurface] = []
    private var attentionCycleSnapshotIDs: Set<String> = []
    private var nextAttentionSuccessorIDs: [String] = []

    public var isWindowVisible: () -> Bool = { true }
    public var didUpdate: (() -> Void)?
    public var didTransition: ((DeckSession) -> Void)?
    public var preferencesChanged: (() -> Void)?
    public var ambientPreviewRequested: ((AmbientPreviewRequest) -> Void)?
    var discoverProjectsOverride: (@Sendable () async -> [DeckProject])?

    public init(
        monitor: any AgentMonitorStreaming = NoopAgentMonitorStream(),
        t3Host: T3HostAdapter = .noop(),
        persistence: PreferenceStore,
        defaultProject: String?,
        hostResolver: any SessionHostResolving = PassthroughHostResolver(),
        hostRouter: any HostRouting = NoopHostRouter(),
        readStateStore: (any SessionReadStateStoring)? = nil,
        harnessCatalog: HarnessCatalog = .bundledDefault
    ) {
        self.monitor = monitor
        self.t3Host = t3Host
        self.persistence = persistence
        self.hostResolver = hostResolver
        self.hostRouter = hostRouter
        self.t3Availability = t3Host.detectAvailability()
        let loaded = persistence.load(defaultProject: defaultProject)
        preferences = loaded.value
        message = loaded.warning
        self.engine = SessionStateEngine(
            readStateStore: readStateStore ?? FileSessionReadStateStore(preferencesURL: persistence.url),
            favorites: loaded.value.favorites,
            harnessCatalog: harnessCatalog
        )
        self.boardState = engine.state
        surfaceSnapshot = buildSurfaceSnapshot(ambientHardwareActive: false)
        dashboardSurface.render(board: boardState, snapshot: surfaceSnapshot)
        registerSurface(dashboardSurface)

        hostResolver.setWorkspaceProbeUpdatedHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.reapplyEngineContext(reResolveHosts: true)
            }
        }

        ambientHardwareCancellable = ambientLive.$snapshot
            .map(\.hardwareActive)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] active in
                guard let self else { return }
                self.refreshSurfaceSnapshot(
                    broadcast: true,
                    ambientHardwareActiveOverride: (self.preferences.nativeAmbient || self.preferences.lighting.keyMatrixEnabled) && active
                )
            }
    }

    // MARK: - DisplaySurface Registration & Broadcast

    public var registeredSurfaceIDs: [String] {
        surfaces.compactMap { $0.surface != nil ? $0.id : nil }
    }

    public func registerSurface(_ surface: any DisplaySurface) {
        let id = surface.surfaceID
        surfaces.removeAll { $0.surface == nil || $0.id == id }
        surfaces.append(RegisteredDisplaySurface(id: id, surface: surface))
        surface.render(snapshot: surfaceSnapshot)
    }

    public func unregisterSurface(id: String) {
        surfaces.removeAll { $0.surface == nil || $0.id == id }
    }

    func unregisterSurface(_ surface: any DisplaySurface) {
        surfaces.removeAll { $0.surface == nil || $0.surface === surface }
    }

    public func setKeyIndicators(_ indicators: [Made90Key: DeckKeyIndicator]) {
        guard keyIndicators != indicators else { return }
        keyIndicators = indicators
        publishBoardUpdate()
    }

    public func setKeyIndicatorStates(_ states: [Made90Key: DeckState]) {
        var mapped: [Made90Key: DeckKeyIndicator] = [:]
        mapped.reserveCapacity(states.count)
        for (key, state) in states {
            mapped[key] = .state(state)
        }
        setKeyIndicators(mapped)
    }

    public func computeBoundKeyIndicators(
        sessions: [DeckSession],
        attentionQueue: [DeckSession]
    ) -> [Made90Key: DeckKeyIndicator] {
        computeAnchorMetadata(sessions: sessions, attentionQueue: attentionQueue).indicators
    }

    private func computeAnchorMetadata(
        sessions: [DeckSession],
        attentionQueue: [DeckSession]
    ) -> (indicators: [Made90Key: DeckKeyIndicator], labelsBySessionID: [String: [String]]) {
        var indicators: [Made90Key: DeckKeyIndicator] = [:]
        var labelsBySessionID: [String: [String]] = [:]

        func mergeState(_ candidate: DeckState, for key: Made90Key) {
            if case .state(let existing)? = indicators[key],
               existing.priority <= candidate.priority {
                return
            }
            indicators[key] = .state(candidate)
        }

        if !preferences.anchors.isEmpty && !sessions.isEmpty {
            let matcher = DeckAnchorMatcher()
            labelsBySessionID.reserveCapacity(sessions.count)
            for anchor in preferences.anchors {
                let physicalKey = anchor.resolvedMade90Key
                var bestForAnchor: DeckSession?
                for session in sessions {
                    guard matcher.matches(anchor, session) else { continue }
                    labelsBySessionID[session.id, default: []].append(anchor.label)
                    if physicalKey != nil, !session.isStale {
                        if let existingBest = bestForAnchor {
                            if Self.anchorEarlier(session, existingBest) {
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

        if let attentionKey = preferences.hotkeyBindings.resolvedAttentionIndicatorKey,
           let topPending = attentionQueue.first {
            mergeState(topPending.effectiveAttentionState, for: attentionKey)
        }

        return (indicators, labelsBySessionID)
    }

    private func buildSurfaceSnapshot(ambientHardwareActive: Bool? = nil) -> DeckSurfaceSnapshot {
        let currentSessions = boardState.sessions
        let currentAttention = boardState.attentionQueue
        let anchorMetadata = computeAnchorMetadata(sessions: currentSessions, attentionQueue: currentAttention)
        var effectiveIndicators = anchorMetadata.indicators
        for (key, indicator) in keyIndicators {
            effectiveIndicators[key] = indicator
        }
        return DeckSurfaceSnapshot(
            sessions: currentSessions,
            attentionQueue: currentAttention,
            waitingInputCount: boardState.pendingCount,
            unseenErrorCount: boardState.errorCount,
            workingCount: boardState.runningCount,
            unseenFinishedCount: boardState.finishedCount,
            isMonitorConnected: isMonitorConnected,
            monitorErrors: errors,
            menuBarStyle: preferences.menuBarStyle,
            ambientEnabled: preferences.ambientEnabled,
            nativeAmbientEnabled: preferences.nativeAmbient,
            ambientHardwareActive: ambientHardwareActive ?? isAmbientHardwareActive,
            lighting: preferences.lighting,
            menuBarLighting: preferences.menuBarLighting,
            colorOverrides: preferences.colors,
            keyIndicators: effectiveIndicators,
            harnessCatalog: engine.harnessCatalog,
            anchorLabelsBySessionID: anchorMetadata.labelsBySessionID,
            favoriteSessionIDs: preferences.favorites,
            sourceSessionsRevision: boardState.sessionsRevision
        )
    }

    @discardableResult
    private func updateSurfaceSnapshot(ambientHardwareActiveOverride: Bool? = nil) -> Bool {
        let next = buildSurfaceSnapshot(ambientHardwareActive: ambientHardwareActiveOverride)
        guard next != surfaceSnapshot else { return false }
        surfaceSnapshot = next
        return true
    }

    private func broadcastSurfaceSnapshot(excludingSurfaceID: String? = nil) {
        surfaces.removeAll { $0.surface == nil }
        let activeSurfaces = surfaces.compactMap(\.surface)
        for surface in activeSurfaces where surface.surfaceID != excludingSurfaceID {
            surface.render(snapshot: surfaceSnapshot)
        }
    }

    private func refreshSurfaceSnapshot(
        broadcast: Bool,
        ambientHardwareActiveOverride: Bool? = nil
    ) {
        let changed = updateSurfaceSnapshot(ambientHardwareActiveOverride: ambientHardwareActiveOverride)
        guard broadcast && changed else { return }
        broadcastSurfaceSnapshot()
    }

    public var isT3Enabled: Bool {
        preferences.isT3Enabled(detectedAvailable: t3Availability.isAvailable)
    }

    public var availableTabs: [DeckTab] {
        DeckTab.availableTabs(t3Enabled: isT3Enabled)
    }

    public var enabledActionHosts: Set<DeckHostKind> {
        isT3Enabled ? [.t3] : []
    }

    public var canCreateNewT3Session: Bool {
        enabledActionHosts.contains(.t3)
    }

    public func canSendHostAction(to session: DeckSession?) -> Bool {
        guard let session, !session.isStale else { return false }
        return enabledActionHosts.contains(session.host.kind) && session.host.supportsSessionHostAction
    }

    public var canUseQuickCommandsOnSelection: Bool {
        canSendHostAction(to: selection)
    }

    public func refreshT3Availability() {
        let previousEnabled = isT3Enabled
        let next = t3Host.detectAvailability()
        guard t3Availability != next else { return }
        t3Availability = next
        let currentEnabled = isT3Enabled
        if !currentEnabled {
            commands.cancel()
        }
        let resolvedHosts = engine.lastSnapshot.map { hostResolver.resolveHosts(for: $0, t3Enabled: currentEnabled) }
        let update = engine.reapplyContext(
            hosts: resolvedHosts,
            projects: configuredProjects,
            favorites: preferences.favorites,
            t3Enabled: currentEnabled,
            autoSort: true
        )
        applyEngineReadErrorAndTransitions(update, updateLastRefresh: engine.hasIngestedSnapshot)
        publishBoardUpdate()
        if previousEnabled != currentEnabled || (currentEnabled && preferences.watchAllT3Projects) {
            scheduleRefreshDiscoveredProjects()
        }
        preferencesChanged?()
    }

    private func publishBoardUpdate() {
        updateHostVisitMonitoring()
        let snapshotChanged = updateSurfaceSnapshot()
        dashboardSurface.render(board: boardState, snapshot: surfaceSnapshot)
        if snapshotChanged {
            broadcastSurfaceSnapshot(excludingSurfaceID: dashboardSurface.surfaceID)
        }
        didUpdate?()
    }

    private var configuredProjects: [DeckProject] {
        var result = preferences.projects
        var seen = Set(result.map(\.path))
        if isT3Enabled && preferences.watchAllT3Projects {
            for project in discoveredProjects where seen.insert(project.path).inserted {
                result.append(project)
            }
        }
        return result
    }

    public var allProjects: [DeckProject] {
        var result = configuredProjects
        var seen = Set(result.map(\.path))
        for session in sessions where seen.insert(session.project.path).inserted {
            result.append(session.project)
        }
        return result
    }

    public var visible: [DeckSession] { boardState.visibleSessions }
    public var activeHostKinds: [DeckHostKind] { boardState.activeHostKinds }
    public var activeHarnesses: [DeckHarness] { boardState.activeHarnesses }
    public var workspaceCounts: [UUID: Int] { boardState.workspaceCounts }
    public var hostCounts: [DeckHostKind: Int] { boardState.hostCounts }
    public var harnessCounts: [DeckHarness: Int] { boardState.harnessCounts }
    public var selection: DeckSession? { boardState.selection }
    public func previewAmbient(_ request: AmbientPreviewRequest) {
        ambientPreviewRequested?(request)
    }
    public var pendingCount: Int { boardState.pendingCount }
    public var runningCount: Int { boardState.runningCount }
    public var finishedCount: Int { boardState.finishedCount }
    public var errorCount: Int { boardState.errorCount }
    public var isAmbientHardwareActive: Bool {
        (preferences.nativeAmbient || preferences.lighting.keyMatrixEnabled) && ambientLive.snapshot.hardwareActive
    }

    /// Ordered Attention Queue (`waiting_input` > unseen `error` > unseen `finished`).
    public var attentionQueue: [DeckSession] { boardState.attentionQueue }

    public func startMonitoring() {
        monitoringRequested = true
        updateHostVisitMonitoring()
        guard monitorTask == nil else { return }
        monitorTaskGeneration &+= 1
        let generation = monitorTaskGeneration
        scheduleRefreshDiscoveredProjects()
        let stream = monitor.events()
        monitorTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleStreamEvent(event)
            }
            guard let self, self.monitorTaskGeneration == generation else { return }
            self.monitorTask = nil
        }
    }

    public func restartMonitoring() {
        stopMonitoring(synchronously: false)
        if !errors.isEmpty {
            errors = []
            publishBoardUpdate()
        }
        startMonitoring()
    }

    public func stopMonitoring(synchronously: Bool = false) {
        monitoringRequested = false
        updateHostVisitMonitoring()
        discoveredProjectsGeneration &+= 1
        discoveredProjectsTask?.cancel()
        discoveredProjectsTask = nil
        monitorTaskGeneration &+= 1
        monitorTask?.cancel()
        monitorTask = nil
        if synchronously {
            monitor.stopSynchronously(timeoutMilliseconds: 300)
        } else {
            monitor.stop()
        }
        if isMonitorConnected {
            isMonitorConnected = false
            refreshSurfaceSnapshot(broadcast: true)
        }
    }

    private func scheduleRefreshDiscoveredProjects() {
        discoveredProjectsTask?.cancel()
        discoveredProjectsGeneration &+= 1
        let generation = discoveredProjectsGeneration
        discoveredProjectsTask = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshDiscoveredProjects(generation: generation)
            if self.discoveredProjectsGeneration == generation {
                self.discoveredProjectsTask = nil
            }
        }
    }

    public func refreshDiscoveredProjects() async {
        discoveredProjectsTask?.cancel()
        discoveredProjectsTask = nil
        discoveredProjectsGeneration &+= 1
        let generation = discoveredProjectsGeneration
        await performRefreshDiscoveredProjects(generation: generation)
    }

    private func performRefreshDiscoveredProjects(generation: UInt64) async {
        if isT3Enabled && preferences.watchAllT3Projects {
            let found: [DeckProject]
            if let override = discoverProjectsOverride {
                found = await override()
            } else {
                found = await t3Host.listProjects()
            }
            guard !Task.isCancelled,
                  discoveredProjectsGeneration == generation,
                  isT3Enabled && preferences.watchAllT3Projects else { return }
            if discoveredProjects != found {
                discoveredProjects = found
                reapplyEngineContext(reResolveHosts: false)
            }
        } else if !discoveredProjects.isEmpty {
            guard discoveredProjectsGeneration == generation else { return }
            discoveredProjects = []
            reapplyEngineContext(reResolveHosts: false)
        }
    }

    private func handleStreamEvent(_ event: AgentMonitorStreamEvent) {
        switch event {
        case .connected:
            let changed = !isMonitorConnected || !errors.isEmpty
            isMonitorConnected = true
            if !errors.isEmpty { errors = [] }
            if changed { publishBoardUpdate() }
        case .snapshot(let snapshot):
            if !isMonitorConnected { isMonitorConnected = true }
            if !errors.isEmpty { errors = [] }
            ingestSnapshot(snapshot)
        case .disconnected(let reason):
            isMonitorConnected = false
            if let reason, !reason.isEmpty {
                let next = [reason]
                if errors != next { errors = next }
            }
            publishBoardUpdate()
        }
    }

    public func ingestSnapshot(_ snapshot: MonitorSnapshot) {
        let isFirstSnapshot = !engine.hasIngestedSnapshot
        let hosts = hostResolver.resolveHosts(for: snapshot, t3Enabled: isT3Enabled)
        let update = engine.ingest(
            snapshot: snapshot,
            hosts: hosts,
            projects: configuredProjects,
            favorites: preferences.favorites,
            autoSort: true
        )
        handleIngestionUpdate(update, isFirstSnapshot: isFirstSnapshot)
    }

    private func reapplyEngineContext(reResolveHosts: Bool) {
        guard engine.hasIngestedSnapshot else { return }
        let hosts: ResolvedSnapshotHosts? = reResolveHosts
            ? engine.lastSnapshot.map { hostResolver.resolveHosts(for: $0, t3Enabled: isT3Enabled) }
            : nil
        let update = engine.reapplyContext(
            hosts: hosts,
            projects: configuredProjects,
            favorites: preferences.favorites,
            t3Enabled: isT3Enabled,
            autoSort: true
        )
        handleIngestionUpdate(update, isFirstSnapshot: false)
    }

    private func applyEngineReadErrorAndTransitions(
        _ update: SessionStateUpdate,
        updateLastRefresh: Bool,
        forceRefreshTimestamp: Bool = false
    ) {
        if update.readStateSaveError != nil {
            message = "已读记录保存失败，重启后可能再次提醒。"
        }
        if update.boardChanged {
            boardState = update.state
        }
        if updateLastRefresh && (update.boardChanged || forceRefreshTimestamp || lastRefresh == nil) {
            lastRefresh = Date()
        }
        for transitioned in update.transitionedSessions {
            didTransition?(transitioned)
        }
    }

    private func handleIngestionUpdate(_ update: SessionStateUpdate, isFirstSnapshot: Bool) {
        applyEngineReadErrorAndTransitions(
            update,
            updateLastRefresh: true,
            forceRefreshTimestamp: isFirstSnapshot
        )
        if update.boardChanged || isFirstSnapshot
            || surfaceSnapshot.isMonitorConnected != isMonitorConnected
            || surfaceSnapshot.monitorErrors != errors {
            publishBoardUpdate()
        }
    }

    private func applyBoardMutation(_ update: SessionStateUpdate) {
        if update.readStateSaveError != nil {
            message = "已读记录保存失败，重启后可能再次提醒。"
        }
        guard update.boardChanged else { return }
        boardState = update.state
        if boardState.sessionsRevision != 0 && boardState.sessionsRevision == surfaceSnapshot.sourceSessionsRevision {
            dashboardSurface.render(board: boardState, snapshot: nil)
            didUpdate?()
        } else {
            publishBoardUpdate()
        }
    }

    // A host with local read-state (T3 Code or Codex Desktop) may mark a result read
    // while the monitor stream is quiet. Also watch T3 fallback-classified sessions
    // (`host.kind == .t3` before `provider_threads` lands).
    private func updateHostVisitMonitoring() {
        let shouldMonitorVisits = attentionQueue.contains {
            $0.hasUnseenFinished && (
                $0.hasPersistentHostEntry
                || (isT3Enabled && $0.host.kind == .t3)
                || $0.host.kind == .codexDesktop
            )
        }
        guard monitoringRequested, shouldMonitorVisits else {
            hostVisitTask?.cancel()
            hostVisitTask = nil
            return
        }
        guard hostVisitTask == nil else { return }
        hostVisitTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.hostResolver.hasVisitChanges, self.engine.hasIngestedSnapshot {
                    self.reapplyEngineContext(reResolveHosts: true)
                }
            }
        }
    }

    public func acknowledgeSession(_ id: String) {
        applyBoardMutation(engine.acknowledge(sessionID: id))
    }

    @discardableResult
    public func activateNextAttentionSession() -> DeckSession? {
        let queue = attentionQueue
        guard !queue.isEmpty else {
            attentionCycleSnapshotIDs.removeAll()
            nextAttentionSuccessorIDs.removeAll()
            return nil
        }
        let routable = queue.filter { $0.host.supportsJump }
        let candidates = routable.isEmpty ? queue : routable

        let chosenIndex: Int
        if !attentionCycleSnapshotIDs.contains(candidates[0].id) {
            chosenIndex = 0
        } else if let nextMatch = nextAttentionSuccessorIDs.lazy.compactMap({ succID in
            candidates.firstIndex(where: { $0.id == succID })
        }).first {
            chosenIndex = nextMatch
        } else {
            chosenIndex = 0
        }

        let chosen = candidates[chosenIndex]
        attentionCycleSnapshotIDs = Set(candidates.map(\.id))
        if chosenIndex + 1 < candidates.count {
            nextAttentionSuccessorIDs = Array(candidates[(chosenIndex + 1)...].map(\.id))
        } else {
            nextAttentionSuccessorIDs = []
        }

        selectSession(chosen.id)
        Task { await openInHost(session: chosen) }
        return chosen
    }

    public func input(_ input: DeckInput) {
        switch input {
        case .command(let index):
            guard canUseQuickCommandsOnSelection else { return }
            if preferences.commands.indices.contains(index) {
                prepareSend(preferences.commands[index].prompt)
            }
        case .refresh:
            refreshT3Availability()
            if !errors.isEmpty || (monitoringRequested && (!isMonitorConnected || monitorTask == nil)) {
                restartMonitoring()
            } else {
                scheduleRefreshDiscoveredProjects()
            }
        }
    }

    public func prioritize() {
        applyBoardMutation(engine.prioritize(favorites: preferences.favorites))
    }

    public func selectSession(_ id: String, acknowledge: Bool = true) {
        applyBoardMutation(engine.select(sessionID: id, acknowledge: acknowledge))
    }

    @discardableResult
    public func selectNextSession(matching predicate: (DeckSession) -> Bool) -> DeckSession? {
        let matches = sessions.filter(predicate)
        guard !matches.isEmpty else { return nil }
        let next: DeckSession
        if let currentID = selectedID,
           let idx = matches.firstIndex(where: { $0.id == currentID }) {
            next = matches[(idx + 1) % matches.count]
        } else {
            next = matches[0]
        }
        selectSession(next.id, acknowledge: false)
        return next
    }

    public func toggleFavorite(_ session: DeckSession) { edit(.toggleFavorite(session.id)) }
    @discardableResult
    public func addProject(_ path: String) -> Bool { edit(.addProject(path)) }
    public func removeProject(_ id: UUID) { edit(.removeProject(id)) }

    @discardableResult
    public func edit(_ edit: PreferenceEdit) -> Bool {
        let previous = preferences
        do { preferences = try persistence.apply(edit, to: previous) }
        catch { message = "配置未保存：\(error.localizedDescription)"; return false }
        let activeIDs = Set(preferences.projects.map(\.id))
        let removed = Set(previous.projects.map(\.id)).subtracting(activeIDs)
        let previousT3Enabled = previous.isT3Enabled(detectedAvailable: t3Availability.isAvailable)
        let currentT3Enabled = isT3Enabled
        if !currentT3Enabled {
            commands.cancel()
        }

        var engineChanged = false
        let needsContextReapply = !removed.isEmpty
            || previous.favorites != preferences.favorites
            || previous.projects != preferences.projects
            || previousT3Enabled != currentT3Enabled
        if needsContextReapply {
            let resolvedHosts: ResolvedSnapshotHosts? = (previousT3Enabled != currentT3Enabled)
                ? engine.lastSnapshot.map { hostResolver.resolveHosts(for: $0, t3Enabled: currentT3Enabled) }
                : nil
            let update = engine.reapplyContext(
                hosts: resolvedHosts,
                projects: configuredProjects,
                favorites: preferences.favorites,
                removedProjectIDs: removed,
                t3Enabled: currentT3Enabled,
                autoSort: true
            )
            applyEngineReadErrorAndTransitions(update, updateLastRefresh: engine.hasIngestedSnapshot)
            engineChanged = update.boardChanged
        }

        if engineChanged
            || !removed.isEmpty
            || previousT3Enabled != currentT3Enabled
            || previous.t3IntegrationEnabled != preferences.t3IntegrationEnabled
            || previous.hotkeyBindings != preferences.hotkeyBindings
            || previous.anchors != preferences.anchors
            || previous.favorites != preferences.favorites
            || previous.ambientEnabled != preferences.ambientEnabled
            || previous.nativeAmbient != preferences.nativeAmbient
            || previous.menuBarStyle != preferences.menuBarStyle
            || previous.lighting != preferences.lighting
            || previous.menuBarLighting != preferences.menuBarLighting
            || previous.colors != preferences.colors {
            publishBoardUpdate()
        }
        if previous.watchAllT3Projects != preferences.watchAllT3Projects || previousT3Enabled != currentT3Enabled {
            scheduleRefreshDiscoveredProjects()
        }
        preferencesChanged?()
        return true
    }

    public func prepareSend(_ prompt: String) {
        do {
            try commands.prepareSend(
                selection: selection,
                prompt: prompt,
                enabledActionHosts: enabledActionHosts
            )
        } catch {
            message = error.localizedDescription
        }
    }

    public func prepareNew(project: DeckProject, prompt: String, hostKind: DeckHostKind = .t3) {
        do {
            try commands.prepareNew(
                project: project,
                prompt: prompt,
                projects: allProjects,
                hostKind: hostKind,
                enabledActionHosts: enabledActionHosts
            )
        } catch {
            message = error.localizedDescription
        }
    }

    public func cancelIntent() { commands.cancel() }

    private var activeT3EnvironmentId: String? {
        if let env = t3Availability.environmentId {
            return env
        }
        for session in sessions {
            if case .t3(let identity) = session.host, let env = identity.environmentId {
                return env
            }
        }
        return nil
    }

    public func confirm(_ pending: ActionIntent) {
        do {
            guard let confirmed = try commands.confirm(
                pending.id,
                sessions: sessions,
                projects: allProjects,
                enabledActionHosts: enabledActionHosts
            ) else { return }
            let envId = activeT3EnvironmentId
            Task {
                defer { commands.finish(confirmed.id) }
                do {
                    let receipt = try await t3Host.perform(confirmed)
                    let targetThreadId: String?
                    let fallbackWorkspace: String
                    switch confirmed.target {
                    case .existing(let sessionID, _, let project):
                        targetThreadId = receipt.threadId ?? sessionID
                        fallbackWorkspace = project.path
                    case .new(let project):
                        targetThreadId = receipt.threadId
                        fallbackWorkspace = project.path
                    }
                    message = "操作已发送。"
                    if let targetThreadId {
                        _ = await hostRouter.jumpToT3Thread(
                            threadId: targetThreadId,
                            environmentId: envId,
                            fallbackWorkspacePath: fallbackWorkspace,
                            t3Enabled: isT3Enabled
                        )
                    } else {
                        _ = await openNewSessionInHost(workspacePath: fallbackWorkspace, preferredHost: confirmed.hostKind)
                    }
                } catch {
                    message = "操作未确认成功：\(error.localizedDescription)"
                }
            }
        } catch { message = error.localizedDescription }
    }

    // MARK: - Variable 0…N Spatial Anchors & T3 Shortcuts

    public func anchors(matching session: DeckSession) -> [DeckAnchor] {
        let matcher = DeckAnchorMatcher()
        return preferences.anchors.filter { matcher.matches($0, session) }
    }

    public static func anchorUrgencyTier(for session: DeckSession) -> Int {
        switch session.effectiveAttentionState {
        case .waitingInput:
            return 0
        case .error:
            return 1
        case .finished:
            return 2
        case .working:
            return 3
        case .idle:
            return 4
        case .stale:
            return 5
        }
    }

    private static func anchorEarlier(_ lhs: DeckSession, _ rhs: DeckSession) -> Bool {
        let lTier = anchorUrgencyTier(for: lhs)
        let rTier = anchorUrgencyTier(for: rhs)
        if lTier != rTier { return lTier < rTier }
        if lhs.host.supportsJump != rhs.host.supportsJump { return lhs.host.supportsJump }
        if lhs.pendingBlockers.count != rhs.pendingBlockers.count {
            return lhs.pendingBlockers.count > rhs.pendingBlockers.count
        }
        let cmp = DeckSession.compareUpdatedAtDescending(lhs, rhs)
        return cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
    }

    public static func sortForAnchorPriority(_ sessions: [DeckSession]) -> [DeckSession] {
        sessions.sorted { anchorEarlier($0, $1) }
    }

    public func matchingSessions(for anchor: DeckAnchor) -> [DeckSession] {
        let matcher = DeckAnchorMatcher()
        return Self.sortForAnchorPriority(sessions.filter { !$0.isStale && matcher.matches(anchor, $0) })
    }

    private static func primarySession(for anchor: DeckAnchor, in sessions: [DeckSession], matcher: DeckAnchorMatcher) -> DeckSession? {
        sessions.lazy.filter { !$0.isStale && matcher.matches(anchor, $0) }
            .min { anchorEarlier($0, $1) }
    }

    public func primarySession(for anchor: DeckAnchor) -> DeckSession? {
        Self.primarySession(for: anchor, in: sessions, matcher: DeckAnchorMatcher())
    }

    @discardableResult
    public func activateAnchor(_ anchor: DeckAnchor) async -> HostJumpOutcome? {
        let matches = matchingSessions(for: anchor)
        if !matches.isEmpty {
            let chosen = matches.first(where: { $0.host.supportsJump }) ?? matches[0]
            selectSession(chosen.id, acknowledge: true)
            return await openInHost(session: chosen)
        }

        switch anchor.target {
        case .workspace(let path, let preferredHost):
            return await openNewSessionInHost(workspacePath: path, preferredHost: preferredHost)
        case .session(let sessionId, let titleHint):
            let display = titleHint?.nonEmptyTrimmed ?? sessionId
            message = "快捷入口「\(anchor.label)」对应的会话「\(display)」已离线。"
            return nil
        }
    }

    public func triggerAnchor(id: UUID) {
        guard let anchor = preferences.anchors.first(where: { $0.id == id }) else { return }
        Task {
            _ = await activateAnchor(anchor)
        }
    }

    public func triggerT3SidebarShortcut(_ digit: Int) {
        guard isT3Enabled, (1...9).contains(digit) else { return }
        Task {
            if let warning = await t3Host.activateAndSelectShortcut(digit) {
                lastDesktopWarning = warning
                message = warning
            } else if let lastDesktopWarning, message == lastDesktopWarning {
                self.lastDesktopWarning = nil
                message = nil
            }
        }
    }

    @discardableResult
    public func triggerT3HostCommandShortcut(id: UUID) -> Bool {
        guard isT3Enabled,
              let command = preferences.commands.first(where: { $0.id == id }) else {
            return false
        }
        if intent != nil || isSending {
            message = "请先完成或取消当前指令。"
            return false
        }
        let targetSession: DeckSession?
        if let current = selection, canSendHostAction(to: current) {
            targetSession = current
        } else {
            targetSession = attentionQueue.first(where: { canSendHostAction(to: $0) })
                ?? sessions.first(where: { canSendHostAction(to: $0) })
        }
        guard let targetSession else {
            message = "没有可接收命令的 T3 会话。"
            return false
        }
        if selectedID != targetSession.id {
            selectSession(targetSession.id, acknowledge: false)
        }
        let previousIntentID = intent?.id
        prepareSend(command.prompt)
        guard let activeIntent = intent, activeIntent.id != previousIntentID else {
            return false
        }
        return true
    }

    /// Confirmation-free workspace opener for empty-workspace new-session launch (Ticket #5 & Ticket #6 Anchors).
    @discardableResult
    public func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind? = nil
    ) async -> HostJumpOutcome {
        let targetHost = preferredHost ?? (isT3Enabled ? .t3 : .codexDesktop)
        let outcome = await hostRouter.openNewSessionInHost(
            workspacePath: workspacePath,
            preferredHost: targetHost,
            t3Enabled: isT3Enabled
        )
        if let msg = outcome.userMessage {
            message = msg
        }
        return outcome
    }

    @discardableResult
    private func openInHost(session: DeckSession) async -> HostJumpOutcome {
        let outcome = await hostRouter.jump(to: session, t3Enabled: isT3Enabled)
        if let msg = outcome.userMessage {
            message = msg
        }
        return outcome
    }

    @discardableResult
    public func jumpSilently(to session: DeckSession) async -> HostJumpOutcome {
        acknowledgeSession(session.id)
        return await openInHost(session: session)
    }

    public func openSession(_ session: DeckSession) {
        acknowledgeSession(session.id)
        Task { await openInHost(session: session) }
    }

    public func openSelection() {
        guard let session = selection else { return }
        openSession(session)
    }
}
