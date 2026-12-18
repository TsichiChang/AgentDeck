import AppKit
import Combine
import Foundation

@MainActor final class DeckStore: ObservableObject {
    @Published private(set) var preferences: DeckPreferences
    @Published private(set) var discoveredProjects: [DeckProject] = []
    @Published private var board = SessionBoard()
    var filter: UUID? { get { board.filter } set { board.setFilter(newValue); publishBoardUpdate() } }
    var page: Int { board.page }
    var selectedID: String? { board.selectedID }
    var sessions: [DeckSession] { board.sessions }
    @Published private(set) var isRefreshing = false
    @Published private var commands = CommandGate()
    var isSending: Bool { commands.isSending }
    var intent: ActionIntent? { commands.intent }
    @Published private(set) var errors: [String] = []
    @Published private(set) var lastRefresh: Date?
    @Published var message: String?
    @Published var hotkeyMessage: String?
    @Published var hardwareMessage = "实体键盘接入未启用。"
    @Published private(set) var hardwareConnected = false
    @Published var ambientMessage = "顶部氛围灯接入未启用。"
    let ambientLive = AmbientLiveState()
    private let client: any T3Serving
    private let desktop: any T3DesktopControlling
    private let synchronizer: SessionSynchronizer
    private let persistence: PreferenceStore
    private var polling: Task<Void, Never>?
    private var refreshInFlight = false
    private var refreshRequested = false
    private var refreshForcePending = false
    private var hasPublishedInitialBoard = false
    private var transitions = SessionTransitions()
    private var lastDesktopWarning: String?
    var isWindowVisible: () -> Bool = { true }
    var didUpdate: (() -> Void)?
    var didTransition: ((DeckSession) -> Void)?
    var preferencesChanged: (() -> Void)?
    var ambientPreviewRequested: ((AmbientPreviewRequest) -> Void)?

    init(client: any T3Serving, persistence: PreferenceStore, defaultProject: String?,
         desktop: any T3DesktopControlling = NoopT3DesktopController()) {
        self.client = client; self.persistence = persistence; self.desktop = desktop
        synchronizer = SessionSynchronizer(client: client)
        let loaded = persistence.load(defaultProject: defaultProject)
        preferences = loaded.value
        message = loaded.warning
        board.setFavorites(preferences.favorites)
        board.setSlotProjects(preferences.indexedSlotProjects)
    }

    private func publishBoardUpdate() {
        didUpdate?()
    }
    var allProjects: [DeckProject] {
        var result = preferences.projects
        guard preferences.watchAllT3Projects else { return result }
        var seen = Set(result.map(\.path))
        for project in discoveredProjects where seen.insert(project.path).inserted {
            result.append(project)
        }
        return result
    }
    var visible: [DeckSession] { board.visible }
    var pageCount: Int { board.pageCount }
    var slots: [DeckSession?] { board.slots }
    var selection: DeckSession? { board.selection }
    var selectedSlotNumber: Int? {
        board.selectedSlotIndex.map { $0 + 1 }
    }
    var frame: DeckFrame {
        let effectiveColors = preferences.lighting.effectiveKeyColors(overrides: preferences.colors)
        return board.frame(follow: preferences.followSlot, colors: effectiveColors)
    }
    func previewAmbient(_ request: AmbientPreviewRequest) {
        ambientPreviewRequested?(request)
    }
    var pendingCount: Int { board.pendingCount }
    var runningCount: Int { board.runningCount }
    var errorCount: Int { board.errorCount }
    var isHardwareConnected: Bool {
        preferences.nativeKeyboard && hardwareConnected
    }
    func setHardwareConnected(_ connected: Bool) {
        guard hardwareConnected != connected else { return }
        hardwareConnected = connected
        publishBoardUpdate()
    }
    var isAmbientHardwareActive: Bool {
        preferences.nativeAmbient && ambientLive.snapshot.hardwareActive
    }
    var attentionSessions: [DeckSession] {
        sessions.filter { !$0.stale && ($0.hasUnseenError || $0.state == .waiting) }
            .sorted { lhs, rhs in
                if lhs.hasUnseenError != rhs.hasUnseenError { return lhs.hasUnseenError }
                let lPending = lhs.thread.pendingRequestCount ?? 0
                let rPending = rhs.thread.pendingRequestCount ?? 0
                if lPending != rPending { return lPending > rPending }
                return (lhs.thread.updatedAt ?? "") > (rhs.thread.updatedAt ?? "")
            }
    }

    func startPolling() {
        guard polling == nil else { return }
        launchPollingLoop(delayFirstTick: false)
    }
    private func reschedulePolling() {
        guard polling != nil else { return }
        polling?.cancel()
        launchPollingLoop(delayFirstTick: true)
    }
    private func launchPollingLoop(delayFirstTick: Bool) {
        polling = Task { [weak self] in
            var waitFirst = delayFirstTick
            while !Task.isCancelled {
                guard let interval = self?.preferences.refreshSeconds else { return }
                if waitFirst {
                    waitFirst = false
                    do { try await Task.sleep(for: .seconds(interval)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                }
                await self?.refresh(force: false)
                guard let nextInterval = self?.preferences.refreshSeconds else { return }
                do { try await Task.sleep(for: .seconds(nextInterval)) }
                catch { return }
            }
        }
    }
    func stopPolling() { polling?.cancel(); polling = nil; refreshRequested = false; refreshForcePending = false }
    func refresh(force: Bool = false) async {
        guard !refreshInFlight else {
            refreshRequested = true
            if force { refreshForcePending = true }
            return
        }
        refreshInFlight = true
        var spinnerTask: Task<Void, Never>?
        if force || lastRefresh == nil {
            isRefreshing = true
        } else {
            // Avoid UI spinner flicker and redundant view redraws on instant (<180ms) cache-hit polls.
            spinnerTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self, self.refreshInFlight else { return }
                self.isRefreshing = true
            }
        }
        var boardChanged = false
        defer {
            spinnerTask?.cancel()
            refreshInFlight = false
            if isRefreshing { isRefreshing = false }
            if boardChanged || force || !hasPublishedInitialBoard {
                hasPublishedInitialBoard = true
                publishBoardUpdate()
            }
            let shouldRefresh = refreshRequested && !Task.isCancelled
            let nextForce = refreshForcePending
            refreshRequested = false
            refreshForcePending = false
            if shouldRefresh { Task { await refresh(force: nextForce) } }
        }
        await client.prepareRefresh(force: force)
        guard !Task.isCancelled else { return }
        if preferences.watchAllT3Projects {
            let found = await client.listProjects()
            guard !Task.isCancelled else { return }
            if discoveredProjects != found { discoveredProjects = found }
        } else if !discoveredProjects.isEmpty {
            discoveredProjects = []
        }
        let projects = allProjects
        do {
            let result = try await synchronizer.refresh(projects: projects, previous: board, favorites: preferences.favorites, autoSort: preferences.liveSlotOrder)
            guard !Task.isCancelled else { return }
            // Preserve user selection/page changes made while the I/O was in flight.
            let stillConfigured = Set(allProjects.map(\.id))
            let next = result.sessions.filter { stillConfigured.contains($0.project.id) }
            var nextBoard = board
            nextBoard.replace(next, favorites: preferences.favorites, autoSort: preferences.liveSlotOrder)
            if nextBoard != board {
                board = nextBoard
                boardChanged = true
            }
            var nextErrors = allProjects.compactMap { result.projectErrors[$0.id] }
            if result.detailFailures > 0 { nextErrors.append("\(result.detailFailures) 个会话的请求详情暂未获取") }
            if errors != nextErrors { errors = nextErrors }
            if boardChanged || force || lastRefresh == nil || isWindowVisible() {
                lastRefresh = Date()
            }
            for session in transitions.observe(board.sessions) { didTransition?(session) }
        } catch is CancellationError { return }
        catch {
            let nextErrors = [error.localizedDescription]
            if errors != nextErrors { errors = nextErrors }
        }
    }
    func input(_ input: DeckInput) {
        switch input {
        case .slot(let index): board.selectSlot(index); publishBoardUpdate()
        case .nextPage: board.movePage(1); publishBoardUpdate()
        case .previousPage: board.movePage(-1); publishBoardUpdate()
        case .command(let index): if preferences.commands.indices.contains(index) { prepareSend(preferences.commands[index].prompt) }
        case .refresh: Task { await refresh(force: true) }
        }
    }
    func prioritize() { board.prioritize(favorites: preferences.favorites); publishBoardUpdate() }
    func selectSession(_ id: String) { board.selectSession(id); publishBoardUpdate() }
    @discardableResult
    func selectNextSession(matching predicate: (DeckSession) -> Bool) -> DeckSession? {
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
        board.selectSession(next.id)
        publishBoardUpdate()
        return next
    }
    func toggleFavorite(_ session: DeckSession) { edit(.toggleFavorite(session.id)) }
    @discardableResult
    func addProject(_ path: String) -> Bool { edit(.addProject(path)) }
    func removeProject(_ id: UUID) { edit(.removeProject(id)) }
    func bindSlot(_ index: Int, to project: DeckProject?) {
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
    func edit(_ edit: PreferenceEdit) -> Bool {
        let previous = preferences
        do { preferences = try persistence.apply(edit, to: previous) }
        catch { message = "配置未保存：\(error.localizedDescription)"; return false }
        let activeIDs = Set(allProjects.map(\.id))
        let removed = Set(previous.projects.map(\.id)).subtracting(activeIDs)
        for id in removed { board.removeProject(id); transitions.discardProject(id) }
        if previous.favorites != preferences.favorites {
            board.setFavorites(preferences.favorites, autoSort: preferences.liveSlotOrder)
        }
        let nextSlots = preferences.indexedSlotProjects
        if board.slotProjects != nextSlots {
            board.setSlotProjects(nextSlots)
        }
        if !removed.isEmpty
            || previous.slotProjects != preferences.slotProjects
            || previous.favorites != preferences.favorites
            || previous.followSlot != preferences.followSlot
            || previous.lighting != preferences.lighting
            || previous.colors != preferences.colors {
            publishBoardUpdate()
        }
        if previous.refreshSeconds != preferences.refreshSeconds {
            reschedulePolling()
        }
        if previous.projects != preferences.projects || previous.watchAllT3Projects != preferences.watchAllT3Projects || previous.liveSlotOrder != preferences.liveSlotOrder {
            Task { await refresh() }
        }
        preferencesChanged?()
        return true
    }
    func prepareSend(_ prompt: String) {
        do { try commands.prepareSend(selection: selection, prompt: prompt) }
        catch { message = error.localizedDescription }
    }
    func prepareNew(project: DeckProject, prompt: String) {
        do { try commands.prepareNew(project: project, prompt: prompt, projects: allProjects) }
        catch { message = error.localizedDescription }
    }
    func cancelIntent() { commands.cancel() }
    func confirm(_ pending: ActionIntent) {
        do {
            guard let confirmed = try commands.confirm(pending.id, sessions: sessions, projects: allProjects) else { return }
            Task {
                defer { commands.finish(confirmed.id) }
                do { try await client.perform(confirmed); message = "T3 已接受操作。若会话正在运行，消息可能进入下一轮。"; await refresh(force: true) }
                catch { message = "操作未确认成功：\(error.localizedDescription)" }
            }
        } catch { message = error.localizedDescription }
    }
    /// Activates physical/direct slot A1–A6:
    /// - Bound project: jump directly to that project's session in T3, or open
    ///   that project in T3 to create a new session when none exist yet.
    /// - Unbound slot: always bring T3 Code to the foreground and trigger T3's
    ///   native Cmd+1..Cmd+6 shortcut so pressing 1..6 stays 100% consistent
    ///   with Cmd+1..Cmd+6 regardless of slot occupancy, pagination, filters, or
    ///   polling state.
    func activateSlot(_ index: Int) {
        guard (0..<SessionBoard.size).contains(index) else { return }
        guard let project = preferences.slotProject(at: index) else {
            board.selectSlot(index)
            publishBoardUpdate()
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
            board.selectSession(existing.id)
            publishBoardUpdate()
            Task { await openInT3(session: existing) }
            return
        }
        Task {
            do {
                let live = try await client.list(project: project)
                    .filter(\.isDisplayable)
                    .map { DeckSession(thread: $0, project: project) }
                var probe = SessionBoard()
                probe.replace(live, favorites: preferences.favorites)
                if let existing = probe.bestSession(forProject: project.id, favorites: preferences.favorites) {
                    await openInT3(session: existing)
                } else {
                    try await client.openProject(project)
                    _ = await desktop.activateApp()
                    message = "「\(project.name)」暂无会话，已在 T3 打开该项目准备新建会话。"
                }
                await refresh(force: true)
            } catch {
                do {
                    try await client.openProject(project)
                    _ = await desktop.activateApp()
                    message = "「\(project.name)」会话列表暂不可读，已直接在 T3 打开该项目。"
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }

    private func openInT3(session: DeckSession) async {
        if await desktop.openThread(session) { return }
        do {
            try await client.openProject(session.project)
            _ = await desktop.activateApp()
        } catch {
            message = error.localizedDescription
        }
    }

    func openSession(_ session: DeckSession) {
        Task { await openInT3(session: session) }
    }

    func openSelection() {
        guard let session = selection else { return }
        openSession(session)
    }
}
