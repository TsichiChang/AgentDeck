import Foundation

private func thread(_ id: String, status: String, pending: Int? = nil) -> T3Thread {
    T3Thread(threadId: id, projectId: "project", title: "Thread \(id)", link: nil, status: status, model: "test-model", providerInstanceId: nil, updatedAt: "2026-01-01T00:00:00Z", pinned: false, settled: nil, blockedOnThreadWait: false, pendingRequestCount: pending, archived: false)
}

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ condition: Bool, _ description: String) throws {
    guard condition else { throw Failure(description: description) }
    print("PASS: \(description)")
}

@main struct AgentDeckTests {
    @MainActor static func main() async {
        do { try await run(); print("All checks passed.") }
        catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func run() async throws {
        let project = DeckProject(path: "/tmp/project")
        try check(DeckSession(thread: thread("a", status: "running", pending: 1), project: project).state == .waiting, "Pending requests override running state")
        try check(DeckSession(thread: thread("b", status: "unrecognized"), project: project).state == .unknown, "Unrecognized status remains unknown")
        var sessions = [DeckSession(thread: thread("a", status: "running"), project: project), DeckSession(thread: thread("b", status: "completed"), project: project)]
        var board = SessionBoard(); board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Initial running session ordered first")
        sessions[1].thread = thread("b", status: "running", pending: 1)
        board.selectSlot(1); board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0?.id } == ["a", "b"] && board.selection?.id == "b", "Poll preserves physical slots and selection")
        board.prioritize(favorites: []); try check(board.slots.compactMap { $0?.id } == ["b", "a"], "Explicit priority promotes waiting session")
        board.prioritize(favorites: ["a"]); try check(board.slots.compactMap { $0?.id } == ["a", "b"], "Favorite takes priority")
        let second = DeckProject(path: "/tmp/b")
        sessions = (0..<8).map { i in DeckSession(thread: thread("\(i)", status: "running"), project: i < 5 ? project : second) }
        board.replace(sessions, favorites: [])
        try check(board.slots.compactMap { $0 }.count == 6, "Six visible slots")
        board.movePage(1); try check(board.slots.compactMap { $0 }.count == 2 && board.selection != nil, "Overflow appears on page two with valid selection")
        board.setFilter(project.id); try check(board.slots.compactMap { $0 }.count == 5 && board.page == 0, "Project filter resets page")
        board.removeProject(project.id); try check(board.filter == nil && board.slots.compactMap { $0 }.count == 3, "Removing filtered project resets board")
        var cached = sessions[0]; cached.stale = true
        board.replace([cached, sessions[0]], favorites: [])
        try check(board.sessions.count == 1 && board.selection?.stale == false, "Duplicate cached data cannot shadow fresh session")
        board.replace([cached], favorites: [])
        try check(board.frame(follow: 0, colors: [:]).slots[0].state == "unknown", "Stale cached session emits unknown light")
        let frame = DeckFrame.make([sessions[0], nil], follow: 0, colors: ["running": "010203"])
        try check(frame.slots[0].color == "010203" && frame.ambient == "010203", "Custom color and ambient follow")
        try check(DeckFrame.make([sessions[0]], follow: -1, colors: [:]).ambient == nil, "Ambient can be disabled")
        let syncClient = SyncFake()
        let synchronizer = SessionSynchronizer(client: syncClient)
        var syncBoard = SessionBoard()
        let firstRefresh = try await synchronizer.refresh(projects: [project], previous: syncBoard, favorites: [])
        syncBoard.replace(firstRefresh.sessions, favorites: [])
        let firstCalls = await syncClient.takeCalls()
        let visibleIDs = Set(syncBoard.slots.compactMap { $0?.id })
        try check(firstCalls.count == 12 && visibleIDs.isSubset(of: Set(firstCalls)), "Refresh prioritizes all six visible sessions within 12-detail budget")
        _ = try await synchronizer.refresh(projects: [project], previous: syncBoard, favorites: [])
        let secondCalls = await syncClient.takeCalls()
        try check(Set(firstCalls).subtracting(visibleIDs) != Set(secondCalls).subtracting(visibleIDs), "Background detail budget rotates across active sessions")
        let peak = await syncClient.peak
        try check(peak <= 4, "Refresh caps parallel detail subprocesses")
        try check(firstRefresh.detailFailures == 1 && firstRefresh.sessions.first(where: { $0.id == "00" })?.thread.pendingRequestCount == nil, "Mismatched detail response never updates another session")
        var transitions = SessionTransitions()
        let running = DeckSession(thread: thread("transition", status: "running", pending: 0), project: project)
        let waiting = DeckSession(thread: thread("transition", status: "running", pending: 1), project: project)
        let ambiguous = DeckSession(thread: thread("transition", status: "running"), project: project)
        let done = DeckSession(thread: thread("transition", status: "completed"), project: project)
        var disconnected = waiting; disconnected.stale = true
        try check(transitions.observe([running]).isEmpty, "First observation does not notify")
        try check(transitions.observe([waiting]).map(\.state) == [.waiting], "Verified waiting transition notifies once")
        try check(transitions.observe([ambiguous]).isEmpty && transitions.observe([waiting]).isEmpty, "Missing detail cannot repeat waiting notification")
        try check(transitions.observe([disconnected]).isEmpty && transitions.observe([waiting]).isEmpty, "Disconnected session retains notification baseline")
        try check(transitions.observe([running]).isEmpty && transitions.observe([waiting]).map(\.state) == [.waiting], "A verified new waiting transition can notify again")
        try check(transitions.observe([done]).map(\.state) == [.done], "Completion from a list observation notifies")
        _ = transitions.observe([])
        try check(transitions.observe([waiting]).isEmpty, "Rediscovered session establishes new baseline")
        transitions.discardProject(project.id)
        try check(transitions.observe([done]).isEmpty, "Removing a project clears its notification history")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefsStore = PreferenceStore(url: dir.appendingPathComponent("preferences.json"))
        let initial = prefsStore.load(defaultProject: project.path)
        try check(initial.warning == nil, "Missing preferences start with defaults")
        var prefs = try prefsStore.apply(.hotkeys(true), to: initial.value)
        prefs = try prefsStore.apply(.toggleFavorite("a"), to: prefs)
        let result = prefsStore.load(defaultProject: nil).value
        try check(result.projects.first?.path == project.path && result.favorites == ["a"] && result.globalHotkeys && result.commands.count == 7, "Preferences persist and round-trip")
        let commandID = prefs.commands[0].id
        prefs = try prefsStore.apply(.commandTitle(commandID, "My command"), to: prefs)
        prefs = try prefsStore.apply(.color(.running, "#abcdef"), to: prefs)
        prefs = try prefsStore.apply(.followSlot(3), to: prefs)
        prefs = try prefsStore.apply(.saveProfile("  Work  "), to: prefs)
        prefs = try prefsStore.apply(.resetCommands, to: prefs)
        do { _ = try prefsStore.apply(.commandTitle(commandID, "Obsolete"), to: prefs); throw Failure(description: "Obsolete command edited") }
        catch is PreferenceStore.Rejection { try check(true, "Replaced command IDs reject stale edits") }
        prefs = try prefsStore.apply(.applyProfile(prefs.profiles[0].id), to: prefs)
        try check(prefs.commands[0].title == "My command" && prefs.colors["running"] == "ABCDEF" && prefs.followSlot == 3 && prefs.profiles[0].name == "Work" && prefs.globalHotkeys, "Profile restores only saved fields")
        for invalid: PreferenceEdit in [.refreshInterval(0), .followSlot(6), .color(.running, "bad"), .saveProfile("  ")] {
            do { _ = try prefsStore.apply(invalid, to: prefs); throw Failure(description: "Invalid setting accepted") }
            catch is PreferenceStore.Rejection {}
        }
        try check(prefsStore.load(defaultProject: nil).value.followSlot == 3, "Invalid settings cannot modify persisted preferences")
        let broken = PreferenceStore(url: dir.appendingPathComponent("broken.json"))
        let malformed = Data("not json".utf8)
        try malformed.write(to: broken.url)
        let fallback = broken.load(defaultProject: nil)
        try check(fallback.warning != nil, "Corrupt preferences report a warning")
        do { _ = try broken.apply(.hotkeys(true), to: fallback.value); throw Failure(description: "Corrupt file overwritten") }
        catch is PreferenceStore.Rejection { let bytes = try Data(contentsOf: broken.url); try check(bytes == malformed, "Corrupt preferences remain intact on edit") }
        let legacy = PreferenceStore(url: dir.appendingPathComponent("legacy.json"))
        try Data("{\"followSlot\":99,\"refreshSeconds\":0,\"commands\":[],\"colors\":{\"running\":\"#abcDEF\",\"error\":\"bad\"}}".utf8).write(to: legacy.url)
        let migrated = legacy.load(defaultProject: nil)
        try check(migrated.warning == nil && migrated.value.commands.count == 7 && migrated.value.followSlot == 0 && migrated.value.refreshSeconds == 5 && migrated.value.colors == ["running": "ABCDEF"], "Legacy settings normalize missing and invalid values")
        var gate = CommandGate()
        let row = DeckSession(thread: thread("gate", status: "running"), project: project)
        try gate.prepareSend(selection: row, prompt: "first")
        let firstToken = gate.intent!.id
        gate.cancel()
        try gate.prepareSend(selection: row, prompt: "second")
        let secondToken = gate.intent!.id
        let obsolete = try gate.confirm(firstToken, sessions: [row], projects: [project])
        try check(obsolete == nil && gate.intent?.id == secondToken, "Canceled confirmation cannot consume a newer draft")
        let approved = try gate.confirm(secondToken, sessions: [row], projects: [project])
        let duplicate = try gate.confirm(secondToken, sessions: [row], projects: [project])
        try check(approved?.prompt == "second" && duplicate == nil && gate.isSending, "Confirmation is single-use")
        gate.finish(firstToken); try check(gate.isSending, "Stale completion cannot clear active operation")
        gate.finish(secondToken)
        try gate.prepareSend(selection: row, prompt: "removed")
        do { _ = try gate.confirm(gate.intent!.id, sessions: [row], projects: []); throw Failure(description: "Removed project accepted") }
        catch is CommandGate.Rejection { try check(gate.intent == nil && !gate.isSending, "Removed project invalidates captured confirmation") }
        let client = FakeT3()
        let store = DeckStore(client: client, persistence: prefsStore, defaultProject: project.path)
        await store.refresh()
        store.input(.slot(0)); store.prepareSend("Review the code")
        guard let intent = store.intent else { throw Failure(description: "No intent") }
        store.input(.slot(1)); store.confirm(intent)
        for _ in 0..<50 where store.isSending { try await Task.sleep(for: .milliseconds(20)) }
        let sent = await client.sent
        try check(sent.count == 1, "Only one explicitly confirmed command is sent")
        if case .existing(let id, _, _) = sent[0].target { try check(id == "a", "Selection change cannot retarget confirmation") }
        else { throw Failure(description: "Wrong target") }
        await client.failReads()
        await store.refresh()
        try check(store.sessions.allSatisfy(\.stale), "Read failure marks cached sessions stale")
        store.prepareSend("Should not send")
        try check(store.intent == nil, "Stale session cannot prepare a command")
        // Exercise the real Process adapter with an inert executable, never the real T3 writer.
        let fakeCLI = dir.appendingPathComponent("fake t3")
        let script = """
        #!/bin/sh
        set -eu
        [ "$1" = thread ] && [ "$3" = --json ] && [ "$5" = - ]
        case "$2" in
          send) [ "$4" = thread-id ] ;;
          start) [ "$4" = '/tmp/project with spaces' ] ;;
          *) exit 2 ;;
        esac
        input=$(/bin/cat)
        [ "$input" = 'hello ; $(not a shell expression)' ]
        printf '{}'
        """
        try Data(script.utf8).write(to: fakeCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
        let adapter = T3Client(executable: fakeCLI.path)
        let command = "hello ; $(not a shell expression)"
        try await adapter.perform(ActionIntent(target: .existing(threadID: "thread-id", title: "Test", project: project), prompt: command))
        try await adapter.perform(ActionIntent(target: .new(project: DeckProject(path: "/tmp/project with spaces")), prompt: command))
        try check(true, "Real CLI adapter preserves exact argv and literal stdin for send/start")
        let slowCLI = dir.appendingPathComponent("slow t3")
        try Data("#!/bin/sh\nexec /bin/sleep 10\n".utf8).write(to: slowCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowCLI.path)
        let started = Date()
        let readTask = Task { try await T3Client(executable: slowCLI.path).list(project: project) }
        try await Task.sleep(for: .milliseconds(100)); readTask.cancel()
        do { _ = try await readTask.value; throw Failure(description: "Canceled process returned success") }
        catch is CancellationError { try check(Date().timeIntervalSince(started) < 2, "CLI cancellation terminates an in-flight read promptly") }
    }
}

private actor SyncFake: T3Serving {
    private var calls: [String] = []
    private var active = 0
    private(set) var peak = 0
    func takeCalls() -> [String] { defer { calls = [] }; return calls }
    func list(project: DeckProject) async throws -> [T3Thread] { (0..<20).map { thread(String(format: "%02d", $0), status: "running") } }
    func detail(id: String) async throws -> T3Thread {
        calls.append(id); active += 1; peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        return thread(id == "00" ? "wrong" : id, status: "running", pending: 0)
    }
    func perform(_ intent: ActionIntent) async throws {}
    func openProject(_ project: DeckProject) async throws {}
}

private actor FakeT3: T3Serving {
    var sent: [ActionIntent] = []
    var fails = false
    func failReads() { fails = true }
    func list(project: DeckProject) async throws -> [T3Thread] {
        if fails { throw Failure(description: "Offline") }
        return [thread("a", status: "running"), thread("b", status: "completed")]
    }
    func detail(id: String) async throws -> T3Thread { thread(id, status: id == "a" ? "running" : "completed", pending: 0) }
    func perform(_ intent: ActionIntent) async throws { sent.append(intent) }
    func openProject(_ project: DeckProject) async throws {}
}
