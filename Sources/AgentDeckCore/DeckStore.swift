import AppKit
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
    @Published public private(set) var discoveredProjects: [DeckProject] = []
    @Published private var board = SessionBoard()
    @Published public private(set) var surfaceSnapshot: DeckSurfaceSnapshot = .empty
    public let dashboardSurface = DashboardSurfaceModel()
    public private(set) var keyIndicators: [Made90Key: DeckKeyIndicator] = [:]
    public var keyIndicatorProvider: (([DeckSession], [DeckSession]) -> [Made90Key: DeckKeyIndicator])?

    public var filter: UUID? {
        get { board.filter }
        set {
            board.setFilter(newValue)
            if dashboardSurface.selectedProjectID != newValue {
                dashboardSurface.selectedProjectID = newValue
            }
            publishBoardUpdate()
        }
    }
    public var selectedID: String? { board.selectedID }
    public var sessions: [DeckSession] { board.sessions }
    @Published public private(set) var isRefreshing = false
    @Published public private(set) var isMonitorConnected = false
    @Published private var commands = CommandGate()
    public var isSending: Bool { commands.isSending }
    public var intent: ActionIntent? { commands.intent }
    @Published public private(set) var errors: [String] = []
    @Published public private(set) var lastRefresh: Date?
    @Published public var message: String?
    @Published public var hotkeyMessage: String?
    @Published public var ambientMessage = "顶部氛围灯接入未启用。"
    public let ambientLive = AmbientLiveState()

    private let monitor: any AgentMonitorStreaming
    private let client: any T3Serving
    private let desktop: any T3DesktopControlling
    private let persistence: PreferenceStore
    private var monitorTask: Task<Void, Never>?
    private var ambientHardwareCancellable: AnyCancellable?
    private var latestSnapshot: MonitorSnapshot?
    private var acknowledgedWatermarks: [String: SessionStateWatermark] = [:]
    private var persistentHostSessionIDs: Set<String> = []
    private var externalLinksBySessionID: [String: String] = [:]
    private var transitions = SessionTransitions()
    private var lastDesktopWarning: String?
    private var surfaces: [RegisteredDisplaySurface] = []

    public var isWindowVisible: () -> Bool = { true }
    public var didUpdate: (() -> Void)?
    public var didTransition: ((DeckSession) -> Void)?
    public var preferencesChanged: (() -> Void)?
    public var ambientPreviewRequested: ((AmbientPreviewRequest) -> Void)?

    public init(
        monitor: any AgentMonitorStreaming = NoopAgentMonitorStream(),
        client: any T3Serving = NoopT3Client(),
        persistence: PreferenceStore,
        defaultProject: String?,
        desktop: any T3DesktopControlling = NoopT3DesktopController()
    ) {
        self.monitor = monitor
        self.client = client
        self.persistence = persistence
        self.desktop = desktop
        let loaded = persistence.load(defaultProject: defaultProject)
        preferences = loaded.value
        message = loaded.warning
        board.setFavorites(preferences.favorites)
        surfaceSnapshot = buildSurfaceSnapshot(ambientHardwareActive: false)
        registerSurface(dashboardSurface)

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

    private func buildSurfaceSnapshot(ambientHardwareActive: Bool? = nil) -> DeckSurfaceSnapshot {
        let currentSessions = board.sessions
        let currentAttention = attentionQueue
        var effectiveIndicators = keyIndicatorProvider?(currentSessions, currentAttention) ?? [:]
        for (key, indicator) in keyIndicators {
            effectiveIndicators[key] = indicator
        }
        return DeckSurfaceSnapshot(
            sessions: currentSessions,
            attentionQueue: currentAttention,
            waitingInputCount: board.pendingCount,
            unseenErrorCount: board.errorCount,
            workingCount: board.runningCount,
            unseenFinishedCount: board.finishedCount,
            isMonitorConnected: isMonitorConnected,
            monitorErrors: errors,
            menuBarStyle: preferences.menuBarStyle,
            ambientEnabled: preferences.ambientEnabled,
            nativeAmbientEnabled: preferences.nativeAmbient,
            ambientHardwareActive: ambientHardwareActive ?? isAmbientHardwareActive,
            lighting: preferences.lighting,
            colorOverrides: preferences.colors,
            keyIndicators: effectiveIndicators
        )
    }

    private func refreshSurfaceSnapshot(
        broadcast: Bool,
        ambientHardwareActiveOverride: Bool? = nil
    ) {
        let next = buildSurfaceSnapshot(ambientHardwareActive: ambientHardwareActiveOverride)
        let changed = (next != surfaceSnapshot)
        if changed {
            surfaceSnapshot = next
        }
        guard broadcast && changed else { return }
        surfaces.removeAll { $0.surface == nil }
        let activeSurfaces = surfaces.compactMap(\.surface)
        for surface in activeSurfaces {
            surface.render(snapshot: next)
        }
    }

    private func publishBoardUpdate() {
        refreshSurfaceSnapshot(broadcast: true)
        didUpdate?()
    }

    public var allProjects: [DeckProject] {
        var result = preferences.projects
        var seen = Set(result.map(\.path))
        if preferences.watchAllT3Projects {
            for project in discoveredProjects where seen.insert(project.path).inserted {
                result.append(project)
            }
        }
        for session in sessions where seen.insert(session.project.path).inserted {
            result.append(session.project)
        }
        return result
    }

    public var visible: [DeckSession] { board.visible }
    public var selection: DeckSession? { board.selection }
    public func previewAmbient(_ request: AmbientPreviewRequest) {
        ambientPreviewRequested?(request)
    }
    public var pendingCount: Int { board.pendingCount }
    public var runningCount: Int { board.runningCount }
    public var finishedCount: Int { board.finishedCount }
    public var errorCount: Int { board.errorCount }
    public var isAmbientHardwareActive: Bool {
        (preferences.nativeAmbient || preferences.lighting.keyMatrixEnabled) && ambientLive.snapshot.hardwareActive
    }

    /// Ordered Attention Queue (`waiting_input` > unseen `error` > unseen `finished`).
    public var attentionQueue: [DeckSession] {
        sessions
            .filter { session in
                guard !session.isStale else { return false }
                switch session.state {
                case .waitingInput:
                    return true
                case .error:
                    return session.hasUnseenError
                case .finished:
                    return session.hasUnseenFinished
                case .idle, .working, .stale:
                    return false
                }
            }
            .sorted { lhs, rhs in
                let lTier = Self.attentionTier(for: lhs)
                let rTier = Self.attentionTier(for: rhs)
                if lTier != rTier { return lTier < rTier }
                if lTier == 0 && lhs.pendingBlockers.count != rhs.pendingBlockers.count {
                    return lhs.pendingBlockers.count > rhs.pendingBlockers.count
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id < rhs.id
            }
    }

    private static func attentionTier(for session: DeckSession) -> Int {
        switch session.state {
        case .waitingInput: 0
        case .error: 1
        case .finished: 2
        default: 3
        }
    }

    public var attentionSessions: [DeckSession] { attentionQueue }

    public func setPersistentHostEntries(
        sessionIDs: Set<String>,
        externalLinks: [String: String] = [:]
    ) {
        guard persistentHostSessionIDs != sessionIDs || externalLinksBySessionID != externalLinks else { return }
        persistentHostSessionIDs = sessionIDs
        externalLinksBySessionID = externalLinks
        if let latestSnapshot {
            ingestSnapshot(latestSnapshot)
        }
    }

    public func startMonitoring() {
        guard monitorTask == nil else { return }
        Task { await refreshDiscoveredProjects() }
        let stream = monitor.events()
        monitorTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleStreamEvent(event)
            }
        }
    }

    public func stopMonitoring(synchronously: Bool = false) {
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

    public func refreshDiscoveredProjects() async {
        if preferences.watchAllT3Projects {
            let found = await client.listProjects()
            guard !Task.isCancelled else { return }
            if discoveredProjects != found {
                discoveredProjects = found
                if let latestSnapshot {
                    ingestSnapshot(latestSnapshot)
                }
            }
        } else if !discoveredProjects.isEmpty {
            discoveredProjects = []
            if let latestSnapshot {
                ingestSnapshot(latestSnapshot)
            }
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
            isMonitorConnected = true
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
        let isFirstSnapshot = (latestSnapshot == nil)
        latestSnapshot = snapshot

        let snapshotIDs = Set(snapshot.sessions.map(\.sessionId))
        if !acknowledgedWatermarks.isEmpty {
            acknowledgedWatermarks = acknowledgedWatermarks.filter { snapshotIDs.contains($0.key) }
        }

        var configuredProjects = preferences.projects
        if preferences.watchAllT3Projects {
            var seenPaths = Set(configuredProjects.map(\.path))
            for project in discoveredProjects where seenPaths.insert(project.path).inserted {
                configuredProjects.append(project)
            }
        }

        let activeAggregates = MonitorSessionProjector.filterActiveAggregates(
            from: snapshot,
            persistentHostSessionIDs: persistentHostSessionIDs
        )
        let projected: [DeckSession] = activeAggregates.map { aggregate in
            let nativeID = MonitorSessionProjector.extractNativeSessionID(
                from: aggregate.rootInstanceId ?? aggregate.sessionId,
                harness: aggregate.harness
            )
            let isPersistent = persistentHostSessionIDs.contains(aggregate.sessionId)
                || persistentHostSessionIDs.contains(nativeID)
            let link = externalLinksBySessionID[aggregate.sessionId]
                ?? externalLinksBySessionID[nativeID]
            return DeckSession(
                aggregate: aggregate,
                projects: configuredProjects,
                acknowledged: acknowledgedWatermarks[aggregate.sessionId],
                hasPersistentHostEntry: isPersistent,
                externalLink: link
            )
        }

        var nextBoard = board
        nextBoard.replace(projected, favorites: preferences.favorites, autoSort: preferences.liveSlotOrder)
        let boardChanged = (nextBoard != board)
        if boardChanged {
            board = nextBoard
        }
        if boardChanged || isFirstSnapshot || isWindowVisible() {
            lastRefresh = Date()
        }
        for transitioned in transitions.observe(board.sessions) {
            didTransition?(transitioned)
        }
        if boardChanged || isFirstSnapshot {
            publishBoardUpdate()
        }
    }

    public func acknowledgeSession(_ id: String) {
        guard let target = board.sessions.first(where: { $0.id == id }) else { return }
        guard target.state == .error || target.state == .finished else { return }
        acknowledgedWatermarks[id] = target.watermark
        guard target.hasUnseenError || target.hasUnseenFinished else { return }
        let updated = board.sessions.map { session -> DeckSession in
            guard session.id == id else { return session }
            var copy = session
            copy.hasUnseenError = false
            copy.hasUnseenFinished = false
            return copy
        }
        var nextBoard = board
        nextBoard.replace(updated, favorites: preferences.favorites, autoSort: preferences.liveSlotOrder)
        if nextBoard != board {
            board = nextBoard
            publishBoardUpdate()
        }
    }

    @discardableResult
    public func activateNextAttentionSession() -> DeckSession? {
        guard let next = attentionQueue.first else { return nil }
        selectSession(next.id, acknowledge: true)
        openSession(next)
        return next
    }

    public func input(_ input: DeckInput) {
        switch input {
        case .slot(let index):
            board.selectVisible(at: index)
            if let selected = board.selection {
                acknowledgeSession(selected.id)
            }
            publishBoardUpdate()
        case .command(let index):
            if preferences.commands.indices.contains(index) {
                prepareSend(preferences.commands[index].prompt)
            }
        case .refresh:
            Task { await refreshDiscoveredProjects() }
        }
    }

    public func prioritize() {
        board.prioritize(favorites: preferences.favorites)
        publishBoardUpdate()
    }

    public func selectSession(_ id: String, acknowledge: Bool = true) {
        board.selectSession(id)
        if acknowledge {
            acknowledgeSession(id)
        }
        publishBoardUpdate()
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
        if let activeFilter = board.filter, activeFilter != next.project.id {
            board.setFilter(nil)
            dashboardSurface.selectedProjectID = nil
        }
        board.selectSession(next.id)
        publishBoardUpdate()
        return next
    }

    public func toggleFavorite(_ session: DeckSession) { edit(.toggleFavorite(session.id)) }
    @discardableResult
    public func addProject(_ path: String) -> Bool { edit(.addProject(path)) }
    public func removeProject(_ id: UUID) { edit(.removeProject(id)) }

    public func bindSlot(_ index: Int, to project: DeckProject?) {
        guard let project else { _ = edit(.bindSlotProject(index, nil)); return }
        if let existing = preferences.projects.first(where: { $0.path == project.path }) {
            _ = edit(.bindSlotProject(index, existing.id))
            return
        }
        guard edit(.addProject(project.path)),
              let added = preferences.projects.first(where: { $0.path == project.path }) else { return }
        _ = edit(.bindSlotProject(index, added.id))
    }

    @discardableResult
    public func edit(_ edit: PreferenceEdit) -> Bool {
        let previous = preferences
        do { preferences = try persistence.apply(edit, to: previous) }
        catch { message = "配置未保存：\(error.localizedDescription)"; return false }
        let activeIDs = Set(preferences.projects.map(\.id))
        let removed = Set(previous.projects.map(\.id)).subtracting(activeIDs)
        for id in removed {
            board.removeProject(id)
            if dashboardSurface.selectedProjectID == id {
                dashboardSurface.selectedProjectID = nil
            }
        }
        if previous.favorites != preferences.favorites {
            board.setFavorites(preferences.favorites, autoSort: preferences.liveSlotOrder)
        }
        if previous.projects != preferences.projects || previous.liveSlotOrder != preferences.liveSlotOrder,
           let latestSnapshot {
            ingestSnapshot(latestSnapshot)
        }
        if !removed.isEmpty
            || previous.slotProjects != preferences.slotProjects
            || previous.favorites != preferences.favorites
            || previous.ambientEnabled != preferences.ambientEnabled
            || previous.nativeAmbient != preferences.nativeAmbient
            || previous.menuBarStyle != preferences.menuBarStyle
            || previous.lighting != preferences.lighting
            || previous.colors != preferences.colors {
            publishBoardUpdate()
        }
        if previous.watchAllT3Projects != preferences.watchAllT3Projects {
            Task { await refreshDiscoveredProjects() }
        }
        preferencesChanged?()
        return true
    }

    public func prepareSend(_ prompt: String) {
        do { try commands.prepareSend(selection: selection, prompt: prompt) }
        catch { message = error.localizedDescription }
    }

    public func prepareNew(project: DeckProject, prompt: String) {
        do { try commands.prepareNew(project: project, prompt: prompt, projects: allProjects) }
        catch { message = error.localizedDescription }
    }

    public func cancelIntent() { commands.cancel() }

    public func confirm(_ pending: ActionIntent) {
        do {
            guard let confirmed = try commands.confirm(pending.id, sessions: sessions, projects: allProjects) else { return }
            Task {
                defer { commands.finish(confirmed.id) }
                do {
                    try await client.perform(confirmed)
                    message = "操作已发送。"
                } catch {
                    message = "操作未确认成功：\(error.localizedDescription)"
                }
            }
        } catch { message = error.localizedDescription }
    }

    public func activateSlot(_ index: Int) {
        guard index >= 0 else { return }
        guard let project = preferences.slotProject(at: index) else {
            board.selectVisible(at: index)
            if let selected = board.selection {
                acknowledgeSession(selected.id)
            }
            publishBoardUpdate()
            guard index < 6 else { return }
            Task {
                if let warning = await desktop.activateAndSelectShortcut(index + 1) {
                    lastDesktopWarning = warning
                    message = warning
                } else if let lastDesktopWarning, message == lastDesktopWarning {
                    self.lastDesktopWarning = nil
                    message = nil
                }
            }
            return
        }
        if let existing = board.bestSession(forProject: project.id, favorites: preferences.favorites) {
            selectSession(existing.id, acknowledge: true)
            Task { await openInHost(session: existing) }
            return
        }
        Task {
            do {
                try await client.openProject(project)
                _ = await desktop.activateApp()
                message = "「\(project.name)」暂无活跃会话，已打开该项目准备新建会话。"
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func openInHost(session: DeckSession) async {
        if await desktop.openThread(session) { return }
        do {
            try await client.openProject(session.project)
            _ = await desktop.activateApp()
        } catch {
            message = error.localizedDescription
        }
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
