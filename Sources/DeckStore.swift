import AppKit
import Combine
import Foundation

@MainActor final class DeckStore: ObservableObject {
    @Published private(set) var preferences: DeckPreferences
    @Published private var board = SessionBoard()
    var filter: UUID? { get { board.filter } set { board.setFilter(newValue); didUpdate?() } }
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
    @Published var ambientMessage = "顶部氛围灯接入未启用。"
    private let client: any T3Serving
    private let synchronizer: SessionSynchronizer
    private let persistence: PreferenceStore
    private var polling: Task<Void, Never>?
    private var refreshRequested = false
    private var transitions = SessionTransitions()
    var didUpdate: (() -> Void)?
    var didTransition: ((DeckSession) -> Void)?
    var preferencesChanged: (() -> Void)?

    init(client: any T3Serving, persistence: PreferenceStore, defaultProject: String?) {
        self.client = client; self.persistence = persistence
        synchronizer = SessionSynchronizer(client: client)
        let loaded = persistence.load(defaultProject: defaultProject)
        preferences = loaded.value
        message = loaded.warning
    }
    var visible: [DeckSession] { board.visible }
    var pageCount: Int { board.pageCount }
    var slots: [DeckSession?] { board.slots }
    var selection: DeckSession? { board.selection }
    var selectedSlotNumber: Int? {
        guard let selectedID, let index = slots.firstIndex(where: { $0?.id == selectedID }) else { return nil }
        return index + 1
    }
    var frame: DeckFrame { board.frame(follow: preferences.followSlot, colors: preferences.colors) }
    var pendingCount: Int { board.pendingCount }
    var runningCount: Int { board.runningCount }

    func startPolling() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.preferences.refreshSeconds else { return }
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(interval)) }
                catch { return }
            }
        }
    }
    func stopPolling() { polling?.cancel(); polling = nil; refreshRequested = false }
    func refresh() async {
        guard !isRefreshing else { refreshRequested = true; return }
        isRefreshing = true
        defer {
            isRefreshing = false; didUpdate?()
            let shouldRefresh = refreshRequested && !Task.isCancelled
            refreshRequested = false
            if shouldRefresh { Task { await refresh() } }
        }
        let projects = preferences.projects
        do {
            let result = try await synchronizer.refresh(projects: projects, previous: board, favorites: preferences.favorites)
            guard !Task.isCancelled else { return }
            // Preserve user selection/page changes made while the I/O was in flight.
            let stillConfigured = Set(preferences.projects.map(\.id))
            let next = result.sessions.filter { stillConfigured.contains($0.project.id) }
            board.replace(next, favorites: preferences.favorites)
            errors = preferences.projects.compactMap { result.projectErrors[$0.id] }
            if result.detailFailures > 0 { errors.append("\(result.detailFailures) 个会话的请求详情暂未获取") }
            lastRefresh = Date()
            for session in transitions.observe(board.sessions) { didTransition?(session) }
        } catch is CancellationError { return }
        catch { errors = [error.localizedDescription] }
    }
    func input(_ input: DeckInput) {
        switch input {
        case .slot(let index): board.selectSlot(index); didUpdate?()
        case .nextPage: board.movePage(1); didUpdate?()
        case .previousPage: board.movePage(-1); didUpdate?()
        case .command(let index): if preferences.commands.indices.contains(index) { prepareSend(preferences.commands[index].prompt) }
        case .refresh: Task { await refresh() }
        }
    }
    func prioritize() { board.prioritize(favorites: preferences.favorites); didUpdate?() }
    func toggleFavorite(_ session: DeckSession) { edit(.toggleFavorite(session.id)) }
    @discardableResult
    func addProject(_ path: String) -> Bool { edit(.addProject(path)) }
    func removeProject(_ id: UUID) { edit(.removeProject(id)) }
    @discardableResult
    func edit(_ edit: PreferenceEdit) -> Bool {
        let previous = preferences
        do { preferences = try persistence.apply(edit, to: previous) }
        catch { message = "配置未保存：\(error.localizedDescription)"; return false }
        let removed = Set(previous.projects.map(\.id)).subtracting(preferences.projects.map(\.id))
        for id in removed { board.removeProject(id); transitions.discardProject(id) }
        if !removed.isEmpty { didUpdate?() }
        if previous.projects != preferences.projects { Task { await refresh() } }
        preferencesChanged?()
        return true
    }
    func prepareSend(_ prompt: String) {
        do { try commands.prepareSend(selection: selection, prompt: prompt) }
        catch { message = error.localizedDescription }
    }
    func prepareNew(project: DeckProject, prompt: String) {
        do { try commands.prepareNew(project: project, prompt: prompt, projects: preferences.projects) }
        catch { message = error.localizedDescription }
    }
    func cancelIntent() { commands.cancel() }
    func confirm(_ pending: ActionIntent) {
        do {
            guard let confirmed = try commands.confirm(pending.id, sessions: sessions, projects: preferences.projects) else { return }
            Task {
                defer { commands.finish(confirmed.id) }
                do { try await client.perform(confirmed); message = "T3 已接受操作。若会话正在运行，消息可能进入下一轮。"; await refresh() }
                catch { message = "操作未确认成功：\(error.localizedDescription)" }
            }
        } catch { message = error.localizedDescription }
    }
    func openSelection() {
        guard let session = selection else { return }
        if let raw = session.thread.link, let url = URL(string: raw), url.scheme == "https", url.host == "app.t3.codes" {
            NSWorkspace.shared.open(url)
        } else {
            Task { do { try await client.openProject(session.project) } catch { message = error.localizedDescription } }
        }
    }
}
