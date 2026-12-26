import AgentDeckDomain
import Combine
import Foundation

@MainActor
public final class DeckStore: ObservableObject {
    private struct RegisteredDisplaySurface {
        let id: String
        weak var surface: (any DisplaySurface)?
    }

    private final class AsyncPreferenceErrorBox: @unchecked Sendable {
        private let lock = NSLock()
        private var latestError: (any Error)?

        func store(_ error: any Error) {
            lock.withLock { latestError = error }
        }

        func take() -> (any Error)? {
            lock.withLock {
                defer { latestError = nil }
                return latestError
            }
        }
    }

    @Published public private(set) var preferences: DeckPreferences
    @Published public private(set) var t3Availability: T3AvailabilitySnapshot
    @Published public private(set) var discoveredProjects: [DeckProject] = []
    @Published public private(set) var boardState: SessionBoardState = .empty
    @Published public private(set) var surfaceSnapshot: DeckSurfaceSnapshot = .empty
    public let dashboardSurface = DashboardSurfaceModel()
    public let preferencesSlice: DeckPreferencesSlice
    public let commandGateSlice: CommandGateSlice
    public let feedbackBannerSlice: FeedbackBannerSlice
    public let monitorStatusSlice: MonitorStatusSlice
    public private(set) var keyIndicators: [DeckKeyCode: DeckKeyIndicator] = [:]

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
    public var isSending: Bool { hostActionCoordinator.isSending }
    public var intent: ActionIntent? { hostActionCoordinator.intent }
    @Published public private(set) var errors: [String] = []
    @Published public private(set) var lastRefresh: Date?
    @Published public var message: String? {
        didSet { feedbackBannerSlice.update(message: message) }
    }
    @Published public var hotkeyMessage: String? {
        didSet { feedbackBannerSlice.update(hotkeyMessage: hotkeyMessage) }
    }
    @Published public var ambientMessage = "灯带同步已关闭。" {
        didSet { feedbackBannerSlice.update(ambientMessage: ambientMessage) }
    }
    public let ambientLive = AmbientLiveState()

    private let monitor: any AgentMonitorStreaming
    private let t3Host: T3HostAdapter
    private let hostResolver: any SessionHostResolving
    private let hostRouter: any HostRouting
    private let persistence: any PreferenceStoring
    private let readStateWriter: SerializedReadStateWriter
    private let preferenceWriteErrors = AsyncPreferenceErrorBox()
    private let harnessCatalogProvider: (@Sendable () -> HarnessCatalog)?
    private let anchorCoordinator = AnchorCoordinator()
    private let hostActionCoordinator: HostActionCoordinator
    private var attentionNavigator = AttentionQueueNavigator()
    private var engine: SessionStateEngine
    private var monitorTask: Task<Void, Never>?
    private var hostResolutionTask: Task<Void, Never>?
    private var contextReapplyTask: Task<Bool, Never>?
    private var hostVisitTask: Task<Void, Never>?
    private var discoveredProjectsTask: Task<Void, Never>?
    private var t3AvailabilityTask: Task<Void, Never>?
    private var monitorTaskGeneration: UInt64 = 0
    private var hostResolutionGeneration: UInt64 = 0
    private var discoveredProjectsGeneration: UInt64 = 0
    private var t3AvailabilityGeneration: UInt64 = 0
    private var monitoringRequested = false
    private var ambientHardwareCancellable: AnyCancellable?
    private var lastDesktopWarning: String?
    private var surfaces: [RegisteredDisplaySurface] = []

    public var isWindowVisible: () -> Bool = { true }
    public var didUpdate: (() -> Void)?
    public var didTransition: ((DeckSession) -> Void)?
    public var preferencesChanged: (() -> Void)?
    public var ambientPreviewRequested: ((AmbientPreviewRequest) -> Void)?
    var discoverProjectsOverride: (@Sendable () async -> [DeckProject])?
    var hostVisitPollBaseInterval: Duration = .seconds(1)

    public init(
        monitor: any AgentMonitorStreaming = NoopAgentMonitorStream(),
        t3Host: T3HostAdapter = .noop(),
        persistence: any PreferenceStoring,
        defaultProject: String?,
        hostResolver: any SessionHostResolving = PassthroughHostResolver(),
        hostRouter: any HostRouting = NoopHostRouter(),
        readStateStore: (any SessionReadStateStoring)? = nil,
        harnessCatalog: HarnessCatalog = .bundledDefault,
        actionPerformers: [any HostActionPerforming]? = nil,
        harnessCatalogProvider: (@Sendable () -> HarnessCatalog)? = nil
    ) {
        self.monitor = monitor
        self.t3Host = t3Host
        let performers = actionPerformers ?? [t3Host]
        self.hostActionCoordinator = HostActionCoordinator(
            actionPerformers: performers,
            hostRouter: hostRouter,
            t3Host: t3Host
        )
        self.persistence = persistence
        self.hostResolver = hostResolver
        self.hostRouter = hostRouter
        self.harnessCatalogProvider = harnessCatalogProvider
        let initialT3Availability = t3Host.detectAvailability()
        self.t3Availability = initialT3Availability
        let loaded = persistence.load(defaultProject: defaultProject)
        let initialPreferences = loaded.value
        let resolvedReadStateStore: any SessionReadStateStoring = readStateStore
            ?? persistence.storageURL.map { FileSessionReadStateStore(preferencesURL: $0) }
            ?? InMemorySessionReadStateStore()
        self.readStateWriter = SerializedReadStateWriter(store: resolvedReadStateStore)

        let initialT3Enabled = initialPreferences.isT3Enabled(detectedAvailable: initialT3Availability.isAvailable)
        let initialAvailableHosts = Self.computeAvailableHosts(t3Enabled: initialT3Enabled)
        self.preferencesSlice = DeckPreferencesSlice(
            preferences: initialPreferences,
            availableHosts: initialAvailableHosts,
            t3Availability: initialT3Availability,
            discoveredProjects: []
        )
        self.commandGateSlice = CommandGateSlice()
        self.feedbackBannerSlice = FeedbackBannerSlice(
            message: loaded.warning,
            hotkeyMessage: nil,
            ambientMessage: "灯带同步已关闭。"
        )
        self.monitorStatusSlice = MonitorStatusSlice()

        self.preferences = initialPreferences
        self.message = loaded.warning
        self.engine = SessionStateEngine(
            readStateStore: resolvedReadStateStore,
            favorites: initialPreferences.favorites,
            harnessCatalog: harnessCatalog
        )
        self.boardState = engine.state
        hostActionCoordinator.onWillChange = { [weak self] in
            self?.objectWillChange.send()
        }
        hostActionCoordinator.onDidChange = { [weak self] in
            self?.syncCommandGateSlice()
        }
        syncCommandGateSlice()
        surfaceSnapshot = buildSurfaceSnapshot(ambientHardwareActive: false)
        dashboardSurface.render(board: boardState, snapshot: surfaceSnapshot)
        registerSurface(dashboardSurface)

        readStateWriter.setErrorHandler { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.consumePendingPersistenceErrors()
            }
        }
        persistence.setAsyncWriteErrorHandler { [weak self, preferenceWriteErrors] error in
            preferenceWriteErrors.store(error)
            Task { @MainActor [weak self] in
                self?.consumePendingPersistenceErrors()
            }
        }

        hostResolver.setWorkspaceProbeUpdatedHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.reapplyEngineContextAsync(reResolveHosts: true)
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

    private static func computeAvailableHosts(t3Enabled: Bool) -> [DeckHostKind] {
        DeckHostKind.allCases.filter { kind in
            kind.supportsEmptyWorkspaceLaunch && (kind != .t3 || t3Enabled)
        }
    }

    private func syncPreferencesSlice() {
        preferencesSlice.update(
            preferences: preferences,
            availableHosts: Self.computeAvailableHosts(t3Enabled: isT3Enabled),
            t3Availability: t3Availability,
            discoveredProjects: discoveredProjects
        )
    }

    private func syncCommandGateSlice() {
        commandGateSlice.update(
            intent: hostActionCoordinator.intent,
            isSending: hostActionCoordinator.isSending,
            enabledActionHosts: enabledActionHosts,
            canUseQuickCommandsOnSelection: canUseQuickCommandsOnSelection,
            recentActions: hostActionCoordinator.recentActions
        )
    }

    private func syncMonitorStatusSlice() {
        let state: MonitorConnectionState
        if isMonitorConnected {
            state = .connected
        } else if let firstError = errors.first {
            state = .error(firstError)
        } else if monitoringRequested {
            state = .connecting
        } else {
            state = .disconnected
        }
        monitorStatusSlice.update(
            connectionState: state,
            lastRefresh: lastRefresh,
            errors: errors
        )
    }

    private func consumePendingPersistenceErrors() {
        if readStateWriter.takeLatestError() != nil {
            message = "已读记录保存失败，重启后可能再次提醒。"
        }
        if let prefError = preferenceWriteErrors.take() {
            message = "配置未保存：\(prefError.localizedDescription)"
        }
    }

    /// Synchronously drains pending serialized preference and read-state watermark writes.
    /// Called on app shutdown (`stopMonitoring(synchronously: true)`) and deterministic tests.
    public func flushPersistence() {
        persistence.flush()
        readStateWriter.flush()
        consumePendingPersistenceErrors()
    }

    /// Propagates an updated `HarnessCatalog` (for example after `AgentMonitorRuntime.prepareAsync()`
    /// finishes syncing `Vendor/agent-monitor`) into `SessionStateEngine` and all `DisplaySurface`s.
    public func updateHarnessCatalog(_ catalog: HarnessCatalog) {
        guard catalog != engine.harnessCatalog else { return }
        let update = engine.reapplyContext(
            harnessCatalog: catalog,
            autoSort: true
        )
        applyEngineReadErrorAndTransitions(update, updateLastRefresh: false)
        publishBoardUpdate()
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

    public func setKeyIndicators(_ indicators: [DeckKeyCode: DeckKeyIndicator]) {
        guard keyIndicators != indicators else { return }
        keyIndicators = indicators
        publishBoardUpdate()
    }

    public func setKeyIndicatorStates(_ states: [DeckKeyCode: DeckState]) {
        var mapped: [DeckKeyCode: DeckKeyIndicator] = [:]
        mapped.reserveCapacity(states.count)
        for (key, state) in states {
            mapped[key] = .state(state)
        }
        setKeyIndicators(mapped)
    }

    public func computeBoundKeyIndicators(
        sessions: [DeckSession],
        attentionQueue: [DeckSession]
    ) -> [DeckKeyCode: DeckKeyIndicator] {
        anchorCoordinator.surfaceMetadata(
            anchors: preferences.anchors,
            attentionIndicatorKey: preferences.hotkeyBindings.resolvedAttentionIndicatorKey,
            sessions: sessions,
            attentionQueue: attentionQueue
        ).indicators
    }

    private func buildSurfaceSnapshot(ambientHardwareActive: Bool? = nil) -> DeckSurfaceSnapshot {
        let currentSessions = boardState.sessions
        let currentAttention = boardState.attentionQueue
        let anchorMetadata = anchorCoordinator.surfaceMetadata(
            anchors: preferences.anchors,
            attentionIndicatorKey: preferences.hotkeyBindings.resolvedAttentionIndicatorKey,
            sessions: currentSessions,
            attentionQueue: currentAttention
        )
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
            menuBarIconEnabled: preferences.menuBarIconEnabled,
            menuBarStyle: preferences.menuBarStyle,
            menuBarLightEnabled: preferences.menuBarLightEnabled,
            menuBarLightDisplayTarget: preferences.menuBarLightDisplayTarget,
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

    public var enabledActionHosts: Set<DeckHostKind> {
        hostActionCoordinator.enabledActionHosts(preferences: preferences, isT3Enabled: isT3Enabled)
    }

    public var canCreateNewT3Session: Bool {
        enabledActionHosts.contains(.t3)
    }

    public func canSendHostAction(to session: DeckSession?) -> Bool {
        hostActionCoordinator.canSendHostAction(
            to: session,
            preferences: preferences,
            isT3Enabled: isT3Enabled
        )
    }

    public var canUseQuickCommandsOnSelection: Bool {
        canSendHostAction(to: selection)
    }

    /// Re-probes local T3 installation availability asynchronously off `@MainActor`
    /// and updates store/slice/board state once complete.
    public func refreshT3Availability() {
        t3AvailabilityTask?.cancel()
        t3AvailabilityGeneration &+= 1
        let generation = t3AvailabilityGeneration
        t3AvailabilityTask = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshT3Availability(generation: generation)
            if self.t3AvailabilityGeneration == generation {
                self.t3AvailabilityTask = nil
            }
        }
    }

    /// Awaits an off-`@MainActor` refresh of T3 installation availability and any resulting
    /// off-`@MainActor` host re-resolution before committing on `@MainActor`.
    public func refreshT3AvailabilityAsync() async {
        t3AvailabilityTask?.cancel()
        t3AvailabilityTask = nil
        t3AvailabilityGeneration &+= 1
        let generation = t3AvailabilityGeneration
        await performRefreshT3Availability(generation: generation)
    }

    private func performRefreshT3Availability(generation: UInt64) async {
        let adapter = t3Host
        guard let next = await HostBackgroundExecutor.run({
            adapter.detectAvailability()
        }) else {
            return
        }
        guard !Task.isCancelled, t3AvailabilityGeneration == generation else { return }
        guard t3Availability != next else { return }

        var resolvedHosts: ResolvedSnapshotHosts?
        while let snapshot = engine.lastSnapshot {
            let capturedResGen = hostResolutionGeneration
            let targetEnabled = preferences.isT3Enabled(detectedAvailable: next.isAvailable)
            let resolver = hostResolver
            let candidate = await HostBackgroundExecutor.run {
                resolver.resolveHosts(for: snapshot, t3Enabled: targetEnabled)
            }
            guard !Task.isCancelled, t3AvailabilityGeneration == generation else { return }
            guard t3Availability != next else { return }
            if hostResolutionGeneration == capturedResGen
                && preferences.isT3Enabled(detectedAvailable: next.isAvailable) == targetEnabled {
                resolvedHosts = candidate
                break
            }
        }

        guard !Task.isCancelled, t3AvailabilityGeneration == generation else { return }
        guard t3Availability != next else { return }

        let previousEnabled = isT3Enabled
        t3Availability = next
        let currentEnabled = isT3Enabled
        if !currentEnabled {
            hostActionCoordinator.cancel()
        }
        if resolvedHosts != nil {
            hostResolutionTask?.cancel()
            hostResolutionTask = nil
            contextReapplyTask?.cancel()
            contextReapplyTask = nil
            hostResolutionGeneration &+= 1
        }
        syncPreferencesSlice()
        syncCommandGateSlice()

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
        syncCommandGateSlice()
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
        syncMonitorStatusSlice()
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
            syncMonitorStatusSlice()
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
        t3AvailabilityGeneration &+= 1
        t3AvailabilityTask?.cancel()
        t3AvailabilityTask = nil
        hostResolutionGeneration &+= 1
        hostResolutionTask?.cancel()
        hostResolutionTask = nil
        contextReapplyTask?.cancel()
        contextReapplyTask = nil
        monitorTaskGeneration &+= 1
        monitorTask?.cancel()
        monitorTask = nil
        if synchronously {
            monitor.stopSynchronously(timeoutMilliseconds: 300)
            flushPersistence()
        } else {
            monitor.stop()
        }
        if isMonitorConnected {
            isMonitorConnected = false
            syncMonitorStatusSlice()
            refreshSurfaceSnapshot(broadcast: true)
        } else {
            syncMonitorStatusSlice()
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
                syncPreferencesSlice()
                reapplyEngineContext(reResolveHosts: false)
            }
        } else if !discoveredProjects.isEmpty {
            guard discoveredProjectsGeneration == generation else { return }
            discoveredProjects = []
            syncPreferencesSlice()
            reapplyEngineContext(reResolveHosts: false)
        }
    }

    private func handleStreamEvent(_ event: AgentMonitorStreamEvent) {
        switch event {
        case .connected:
            if let latestCatalog = harnessCatalogProvider?(), latestCatalog != engine.harnessCatalog {
                updateHarnessCatalog(latestCatalog)
            }
            let changed = !isMonitorConnected || !errors.isEmpty
            isMonitorConnected = true
            if !errors.isEmpty { errors = [] }
            syncMonitorStatusSlice()
            if changed { publishBoardUpdate() }
        case .snapshot(let snapshot):
            if !isMonitorConnected { isMonitorConnected = true }
            if !errors.isEmpty { errors = [] }
            syncMonitorStatusSlice()
            scheduleAsyncSnapshotIngestion(snapshot)
        case .disconnected(let reason):
            isMonitorConnected = false
            if let reason, !reason.isEmpty {
                let next = [reason]
                if errors != next { errors = next }
            }
            syncMonitorStatusSlice()
            publishBoardUpdate()
        }
    }

    /// Synchronous snapshot ingestion preserved for direct unit tests and `ProjectionPerformanceTests`.
    /// Cancels any older in-flight async host resolution via generation bump so out-of-order commits cannot occur.
    public func ingestSnapshot(_ snapshot: MonitorSnapshot) {
        hostResolutionTask?.cancel()
        hostResolutionTask = nil
        contextReapplyTask?.cancel()
        contextReapplyTask = nil
        hostResolutionGeneration &+= 1
        let hosts = hostResolver.resolveHosts(for: snapshot, t3Enabled: isT3Enabled)
        commitResolvedSnapshot(snapshot, hosts: hosts)
    }

    /// Resolves host metadata off `@MainActor` (on a dedicated utility executor) before committing
    /// the snapshot on `@MainActor`, dropping stale out-of-order resolutions via generation counter.
    public func ingestSnapshotAsync(_ snapshot: MonitorSnapshot) async {
        hostResolutionTask?.cancel()
        hostResolutionTask = nil
        contextReapplyTask?.cancel()
        contextReapplyTask = nil
        hostResolutionGeneration &+= 1
        let generation = hostResolutionGeneration
        let t3Enabled = isT3Enabled
        let resolver = hostResolver
        guard let hosts = await HostBackgroundExecutor.run({
            resolver.resolveHosts(for: snapshot, t3Enabled: t3Enabled)
        }) else {
            return
        }
        guard !Task.isCancelled, hostResolutionGeneration == generation else { return }
        commitResolvedSnapshot(snapshot, hosts: hosts)
    }

    private func scheduleAsyncSnapshotIngestion(_ snapshot: MonitorSnapshot) {
        hostResolutionTask?.cancel()
        contextReapplyTask?.cancel()
        contextReapplyTask = nil
        hostResolutionGeneration &+= 1
        let generation = hostResolutionGeneration
        let t3Enabled = isT3Enabled
        let resolver = hostResolver
        hostResolutionTask = Task { [weak self] in
            guard let hosts = await HostBackgroundExecutor.run({
                resolver.resolveHosts(for: snapshot, t3Enabled: t3Enabled)
            }) else {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.hostResolutionGeneration == generation else {
                return
            }
            self.hostResolutionTask = nil
            self.commitResolvedSnapshot(snapshot, hosts: hosts)
        }
    }

    private func commitResolvedSnapshot(_ snapshot: MonitorSnapshot, hosts: ResolvedSnapshotHosts) {
        let isFirstSnapshot = !engine.hasIngestedSnapshot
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
        if reResolveHosts {
            hostResolutionTask?.cancel()
            hostResolutionTask = nil
            contextReapplyTask?.cancel()
            contextReapplyTask = nil
            hostResolutionGeneration &+= 1
        }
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

    @discardableResult
    private func reapplyEngineContextAsync(reResolveHosts: Bool) async -> Bool {
        guard engine.hasIngestedSnapshot else { return false }
        guard reResolveHosts else {
            let beforeRevision = boardState.sessionsRevision
            reapplyEngineContext(reResolveHosts: false)
            return boardState.sessionsRevision != beforeRevision
        }
        // If a newer live snapshot resolution is already in flight, let it pick up the latest host state.
        guard hostResolutionTask == nil, let snapshot = engine.lastSnapshot else { return false }
        contextReapplyTask?.cancel()
        hostResolutionGeneration &+= 1
        let generation = hostResolutionGeneration
        let t3Enabled = isT3Enabled
        let resolver = hostResolver
        let task = Task<Bool, Never> { [weak self] in
            guard let hosts = await HostBackgroundExecutor.run({
                resolver.resolveHosts(for: snapshot, t3Enabled: t3Enabled)
            }) else {
                return false
            }
            guard !Task.isCancelled,
                  let self,
                  self.hostResolutionGeneration == generation else {
                return false
            }
            self.contextReapplyTask = nil
            let update = self.engine.reapplyContext(
                hosts: hosts,
                projects: self.configuredProjects,
                favorites: self.preferences.favorites,
                t3Enabled: self.isT3Enabled,
                autoSort: true
            )
            self.handleIngestionUpdate(update, isFirstSnapshot: false)
            return update.boardChanged
        }
        contextReapplyTask = task
        return await task.value
    }

    private func scheduleWatermarkPersistenceIfNeeded(_ update: SessionStateUpdate) {
        if let dirtyWatermarks = update.dirtyWatermarks {
            readStateWriter.scheduleSave(dirtyWatermarks)
        }
        if update.readStateSaveError != nil {
            message = "已读记录保存失败，重启后可能再次提醒。"
        }
    }

    private func applyEngineReadErrorAndTransitions(
        _ update: SessionStateUpdate,
        updateLastRefresh: Bool,
        forceRefreshTimestamp: Bool = false
    ) {
        scheduleWatermarkPersistenceIfNeeded(update)
        if update.boardChanged {
            boardState = update.state
        }
        if updateLastRefresh && (update.boardChanged || forceRefreshTimestamp || lastRefresh == nil) {
            lastRefresh = Date()
            syncMonitorStatusSlice()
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
        scheduleWatermarkPersistenceIfNeeded(update)
        guard update.boardChanged else { return }
        boardState = update.state
        syncCommandGateSlice()
        if boardState.sessionsRevision != 0 && boardState.sessionsRevision == surfaceSnapshot.sourceSessionsRevision {
            dashboardSurface.render(board: boardState, snapshot: nil)
            didUpdate?()
        } else {
            publishBoardUpdate()
        }
    }

    // Hosts conforming to `HostReadStateProvider` (e.g. T3 Code, Codex Desktop) may mark a result read
    // while the monitor stream is quiet. Poll `hasVisitChanges` and re-resolve hosts off `@MainActor`,
    // backing off (1x -> 2x -> 4x) when unrelated WAL writes produce no board/visit changes.
    private func updateHostVisitMonitoring() {
        let monitoredKinds = hostResolver.monitoredReadStateHostKinds(t3Enabled: isT3Enabled)
        let shouldMonitorVisits = attentionQueue.contains {
            $0.hasUnseenFinished && (
                $0.hasPersistentHostEntry
                || monitoredKinds.contains($0.host.kind)
            )
        }
        guard monitoringRequested, shouldMonitorVisits else {
            hostVisitTask?.cancel()
            hostVisitTask = nil
            return
        }
        guard hostVisitTask == nil else { return }
        let baseInterval = hostVisitPollBaseInterval
        hostVisitTask = Task { [weak self] in
            var consecutiveNoOpReloads = 0
            while !Task.isCancelled {
                let multiplier: Int = switch consecutiveNoOpReloads {
                case 0: 1
                case 1: 2
                default: 4
                }
                do { try await Task.sleep(for: baseInterval * multiplier) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let hasChanges = await self.hostResolver.checkHasVisitChangesAsync()
                guard !Task.isCancelled else { return }
                if !hasChanges || !self.engine.hasIngestedSnapshot {
                    consecutiveNoOpReloads = 0
                    continue
                }
                let boardChanged = await self.reapplyEngineContextAsync(reResolveHosts: true)
                if boardChanged {
                    consecutiveNoOpReloads = 0
                } else {
                    consecutiveNoOpReloads = min(consecutiveNoOpReloads + 1, 2)
                }
            }
        }
    }

    public func acknowledgeSession(_ id: String) {
        applyBoardMutation(engine.acknowledge(sessionID: id))
    }

    @discardableResult
    public func activateNextAttentionSession() -> DeckSession? {
        guard let chosen = attentionNavigator.nextSession(from: attentionQueue) else {
            return nil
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
        guard let next = AttentionQueueNavigator.nextMatchingSession(
            in: sessions,
            currentSelectedID: selectedID,
            matching: predicate
        ) else {
            return nil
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
            hostActionCoordinator.cancel()
        }
        syncPreferencesSlice()
        syncCommandGateSlice()

        var engineChanged = false
        let needsContextReapply = !removed.isEmpty
            || previous.favorites != preferences.favorites
            || previous.projects != preferences.projects
            || previousT3Enabled != currentT3Enabled
        if needsContextReapply {
            if previousT3Enabled != currentT3Enabled {
                hostResolutionTask?.cancel()
                hostResolutionTask = nil
                contextReapplyTask?.cancel()
                contextReapplyTask = nil
                hostResolutionGeneration &+= 1
            }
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
            || previous.menuBarIconEnabled != preferences.menuBarIconEnabled
            || previous.menuBarStyle != preferences.menuBarStyle
            || previous.menuBarLightEnabled != preferences.menuBarLightEnabled
            || previous.menuBarLightDisplayTarget != preferences.menuBarLightDisplayTarget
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
            try hostActionCoordinator.prepareSend(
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
            try hostActionCoordinator.prepareNew(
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

    public func cancelIntent() {
        hostActionCoordinator.cancel()
    }

    public func confirm(_ pending: ActionIntent) {
        hostActionCoordinator.confirm(
            pending,
            contextProvider: { [weak self] in
                guard let self else {
                    return HostActionCoordinator.ExecutionContext(
                        sessions: [],
                        allProjects: [],
                        preferences: DeckPreferences(projects: []),
                        t3Availability: .unavailable,
                        isT3Enabled: false
                    )
                }
                return HostActionCoordinator.ExecutionContext(
                    sessions: self.sessions,
                    allProjects: self.allProjects,
                    preferences: self.preferences,
                    t3Availability: self.t3Availability,
                    isT3Enabled: self.isT3Enabled
                )
            },
            onMessage: { [weak self] nextMessage in
                self?.message = nextMessage
            }
        )
    }

    // MARK: - Variable 0…N Spatial Anchors & T3 Shortcuts

    public func anchors(matching session: DeckSession) -> [DeckAnchor] {
        anchorCoordinator.anchors(matching: session, in: preferences.anchors)
    }

    public static func anchorUrgencyTier(for session: DeckSession) -> Int {
        AnchorCoordinator.urgencyTier(for: session)
    }

    public static func sortForAnchorPriority(_ sessions: [DeckSession]) -> [DeckSession] {
        AnchorCoordinator.sortForPriority(sessions)
    }

    public func matchingSessions(for anchor: DeckAnchor) -> [DeckSession] {
        anchorCoordinator.matchingSessions(for: anchor, in: sessions)
    }

    public func primarySession(for anchor: DeckAnchor) -> DeckSession? {
        anchorCoordinator.primarySession(for: anchor, in: sessions)
    }

    @discardableResult
    public func activateAnchor(_ anchor: DeckAnchor) async -> HostJumpOutcome? {
        switch anchorCoordinator.activationPlan(for: anchor, in: sessions) {
        case .jumpToSession(let chosen):
            selectSession(chosen.id, acknowledge: true)
            return await openInHost(session: chosen)
        case .openWorkspace(let path, let preferredHost):
            return await openNewSessionInHost(workspacePath: path, preferredHost: preferredHost)
        case .offlineSession(let offlineMessage):
            message = offlineMessage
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
        guard let targetSession = hostActionCoordinator.resolveShortcutTarget(
            selection: selection,
            attentionQueue: attentionQueue,
            sessions: sessions,
            preferences: preferences,
            isT3Enabled: isT3Enabled
        ) else {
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
