import AppKit
import Combine
import Foundation

@MainActor
public final class DeckStore: ObservableObject {
    @Published public private(set) var preferences: DeckPreferences
    @Published public private(set) var t3Availability: T3AvailabilitySnapshot
    @Published public private(set) var discoveredProjects: [DeckProject] = []
    @Published private var board = SessionBoard()
    public var filter: UUID? {
        get { board.filter }
        set { board.setFilter(newValue); publishBoardUpdate() }
    }
    public var hostFilter: DeckHostKind? {
        get { board.hostFilter }
        set { board.setHostFilter(newValue); publishBoardUpdate() }
    }
    public var page: Int { board.page }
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
    private let hostResolver: any SessionHostResolving
    private let hostRouter: any HostRouting
    private let t3AvailabilityDetector: any T3AvailabilityDetecting
    private let persistence: PreferenceStore
    private var monitorTask: Task<Void, Never>?
    private var latestSnapshot: MonitorSnapshot?
    private var acknowledgedWatermarks: [String: SessionStateWatermark] = [:]
    private var manualPersistentHostSessionIDs: Set<String> = []
    private var manualExternalLinksBySessionID: [String: String] = [:]
    private var transitions = SessionTransitions()
    private var lastDesktopWarning: String?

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
        desktop: any T3DesktopControlling = NoopT3DesktopController(),
        hostResolver: any SessionHostResolving = PassthroughHostResolver(),
        hostRouter: any HostRouting = NoopHostRouter(),
        t3AvailabilityDetector: any T3AvailabilityDetecting = StaticT3AvailabilityDetector(.available())
    ) {
        self.monitor = monitor
        self.client = client
        self.persistence = persistence
        self.desktop = desktop
        self.hostResolver = hostResolver
        self.hostRouter = hostRouter
        self.t3AvailabilityDetector = t3AvailabilityDetector
        self.t3Availability = t3AvailabilityDetector.detect()
        let loaded = persistence.load(defaultProject: defaultProject)
        preferences = loaded.value
        message = loaded.warning
        board.setFavorites(preferences.favorites)
        board.setSlotProjects(preferences.indexedSlotProjects)
    }

    public var isT3Enabled: Bool {
        preferences.isT3Enabled(detectedAvailable: t3Availability.isAvailable)
    }

    public var availableTabs: [DeckTab] {
        DeckTab.availableTabs(t3Enabled: isT3Enabled)
    }

    public var canCreateNewT3Session: Bool {
        isT3Enabled
    }

    public func canSendHostAction(to session: DeckSession?) -> Bool {
        guard isT3Enabled, let session, !session.isStale else { return false }
        return session.host.canSendT3Prompt
    }

    public var canUseQuickCommandsOnSelection: Bool {
        canSendHostAction(to: selection)
    }

    public func refreshT3Availability() {
        let next = t3AvailabilityDetector.detect()
        if t3Availability != next {
            t3Availability = next
            if let latestSnapshot {
                ingestSnapshot(latestSnapshot)
            }
            publishBoardUpdate()
        }
    }

    private func publishBoardUpdate() {
        didUpdate?()
    }

    public var allProjects: [DeckProject] {
        var result = preferences.projects
        var seen = Set(result.map(\.path))
        if isT3Enabled && preferences.watchAllT3Projects {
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
    public var activeHostKinds: [DeckHostKind] {
        let present = Set(sessions.map { $0.host.kind })
        return DeckHostKind.allCases.filter { present.contains($0) }
    }
    public var pageCount: Int { board.pageCount }
    public var slots: [DeckSession?] { board.slots }
    public var selection: DeckSession? { board.selection }
    public var selectedSlotNumber: Int? {
        board.selectedSlotIndex.map { $0 + 1 }
    }
    public var frame: DeckFrame {
        let effectiveColors = preferences.lighting.effectiveKeyColors(overrides: preferences.colors)
        return board.frame(follow: preferences.followSlot, colors: effectiveColors)
    }
    public func previewAmbient(_ request: AmbientPreviewRequest) {
        ambientPreviewRequested?(request)
    }
    public var pendingCount: Int { board.pendingCount }
    public var runningCount: Int { board.runningCount }
    public var finishedCount: Int { board.finishedCount }
    public var errorCount: Int { board.errorCount }
    public var isAmbientHardwareActive: Bool {
        preferences.nativeAmbient && ambientLive.snapshot.hardwareActive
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
        guard manualPersistentHostSessionIDs != sessionIDs || manualExternalLinksBySessionID != externalLinks else { return }
        manualPersistentHostSessionIDs = sessionIDs
        manualExternalLinksBySessionID = externalLinks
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
        isMonitorConnected = false
    }

    public func refreshDiscoveredProjects() async {
        if isT3Enabled && preferences.watchAllT3Projects {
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
            isMonitorConnected = true
            if !errors.isEmpty { errors = [] }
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
        if isT3Enabled && preferences.watchAllT3Projects {
            var seenPaths = Set(configuredProjects.map(\.path))
            for project in discoveredProjects where seenPaths.insert(project.path).inserted {
                configuredProjects.append(project)
            }
        }

        let resolvedHosts = hostResolver.resolveHosts(for: snapshot, t3Enabled: isT3Enabled)
        let effectivePersistentIDs = manualPersistentHostSessionIDs.union(resolvedHosts.persistentHostSessionIDs)

        let activeAggregates = MonitorSessionProjector.filterActiveAggregates(
            from: snapshot,
            persistentHostSessionIDs: effectivePersistentIDs
        )
        let projected: [DeckSession] = activeAggregates.map { aggregate in
            let nativeID = MonitorSessionProjector.extractNativeSessionID(
                from: aggregate.rootInstanceId ?? aggregate.sessionId,
                harness: aggregate.harness
            )
            let isPersistent = effectivePersistentIDs.contains(aggregate.sessionId)
                || effectivePersistentIDs.contains(nativeID)
            let resolvedHost = resolvedHosts.hostsBySessionID[aggregate.sessionId]
                ?? .statusOnly(kind: .unknownTerminal)
            let link = resolvedHosts.externalLinksBySessionID[aggregate.sessionId]
                ?? manualExternalLinksBySessionID[aggregate.sessionId]
                ?? manualExternalLinksBySessionID[nativeID]
                ?? resolvedHost.deepLink
            return DeckSession(
                aggregate: aggregate,
                projects: configuredProjects,
                acknowledged: acknowledgedWatermarks[aggregate.sessionId],
                host: resolvedHost,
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
            board.selectSlot(index)
            if let selected = board.selection {
                acknowledgeSession(selected.id)
            }
            publishBoardUpdate()
        case .nextPage:
            board.movePage(1)
            publishBoardUpdate()
        case .previousPage:
            board.movePage(-1)
            publishBoardUpdate()
        case .command(let index):
            guard canUseQuickCommandsOnSelection else { return }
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
        }
        if let activeHostFilter = board.hostFilter, activeHostFilter != next.host.kind {
            board.setHostFilter(nil)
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
        for id in removed { board.removeProject(id) }
        if previous.favorites != preferences.favorites {
            board.setFavorites(preferences.favorites, autoSort: preferences.liveSlotOrder)
        }
        let nextSlots = preferences.indexedSlotProjects
        if board.slotProjects != nextSlots {
            board.setSlotProjects(nextSlots)
        }
        let previousT3Enabled = previous.isT3Enabled(detectedAvailable: t3Availability.isAvailable)
        let currentT3Enabled = isT3Enabled
        if !currentT3Enabled {
            if board.hostFilter == .t3 {
                board.setHostFilter(nil)
            }
            commands.cancel()
        }
        if previous.projects != preferences.projects
            || previous.liveSlotOrder != preferences.liveSlotOrder
            || previousT3Enabled != currentT3Enabled,
           let latestSnapshot {
            ingestSnapshot(latestSnapshot)
        }
        if !removed.isEmpty
            || previousT3Enabled != currentT3Enabled
            || previous.t3IntegrationEnabled != preferences.t3IntegrationEnabled
            || previous.slotProjects != preferences.slotProjects
            || previous.favorites != preferences.favorites
            || previous.followSlot != preferences.followSlot
            || previous.lighting != preferences.lighting
            || previous.colors != preferences.colors {
            publishBoardUpdate()
        }
        if previous.watchAllT3Projects != preferences.watchAllT3Projects || previousT3Enabled != currentT3Enabled {
            Task { await refreshDiscoveredProjects() }
        }
        preferencesChanged?()
        return true
    }

    public func prepareSend(_ prompt: String) {
        do {
            try commands.prepareSend(
                selection: selection,
                prompt: prompt,
                t3Enabled: isT3Enabled,
                requireT3Host: true
            )
        } catch {
            message = error.localizedDescription
        }
    }

    public func prepareNew(project: DeckProject, prompt: String) {
        do {
            try commands.prepareNew(
                project: project,
                prompt: prompt,
                projects: allProjects,
                t3Enabled: isT3Enabled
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
        guard isT3Enabled else {
            commands.cancel()
            message = "T3 集成未启用，已取消该操作。"
            return
        }
        do {
            guard let confirmed = try commands.confirm(pending.id, sessions: sessions, projects: allProjects) else { return }
            let envId = activeT3EnvironmentId
            Task {
                defer { commands.finish(confirmed.id) }
                do {
                    let receipt = try await client.perform(confirmed)
                    let targetThreadId: String?
                    let fallbackWorkspace: String
                    switch confirmed.target {
                    case .existing(let threadID, _, let project):
                        targetThreadId = receipt.threadId ?? threadID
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
                        _ = await openNewSessionInHost(workspacePath: fallbackWorkspace, preferredHost: .t3)
                    }
                } catch {
                    message = "操作未确认成功：\(error.localizedDescription)"
                }
            }
        } catch { message = error.localizedDescription }
    }

    public func activateSlot(_ index: Int) {
        guard (0..<SessionBoard.size).contains(index) else { return }
        guard let project = preferences.slotProject(at: index) else {
            board.selectSlot(index)
            if let selected = board.selection {
                acknowledgeSession(selected.id)
                if !isT3Enabled || selected.host.kind != .t3 {
                    publishBoardUpdate()
                    Task { await openInHost(session: selected) }
                    return
                }
            }
            publishBoardUpdate()
            guard isT3Enabled else { return }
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
        guard isT3Enabled else {
            message = "「\(project.name)」暂无活跃会话（T3 集成未启用）。"
            return
        }
        Task {
            let outcome = await openNewSessionInHost(workspacePath: project.path, preferredHost: .t3)
            if outcome.didJump {
                message = "「\(project.name)」暂无活跃会话，已在 T3 打开该项目准备新建会话。"
            }
        }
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

    public func openSession(_ session: DeckSession) {
        acknowledgeSession(session.id)
        Task { await openInHost(session: session) }
    }

    public func openSelection() {
        guard let session = selection else { return }
        openSession(session)
    }
}
