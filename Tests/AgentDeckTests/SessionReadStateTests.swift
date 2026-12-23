import AgentDeckCore
import Foundation
import SQLite3
import XCTest

@MainActor
final class SessionReadStateTests: XCTestCase {
    private let finishedAt = "2026-12-21T07:00:00.000Z"

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func session(_ id: String, _ harness: DeckHarness, state: DeckState = .finished) -> MonitorSessionAggregate {
        Ticket4SeamsTests.aggregate(
            id: id, harness: harness, state: state, reason: state == .finished ? "turn_completed" : "running",
            cwd: "/tmp/alpha", title: "Private task", updatedAt: finishedAt
        )
    }

    func testLocalAcknowledgementsSurviveEmptyStartupAndMonitorRestartButNotAnotherTurn() throws {
        let root = try fixture()
        let preferences = PreferenceStore(url: root.appendingPathComponent("preferences.json"))
        let finished = session("codex:completed", .codex)
        let failure = session("claude:failed", .claude, state: .error)
        let unread = session("agy:other", .agy)
        var snapshot = MonitorSnapshot(capturedAt: finishedAt, sessions: [finished, failure, unread])
        let empty = MonitorSnapshot(capturedAt: finishedAt, sessions: [])
        let original = DeckStore(persistence: preferences, defaultProject: nil)
        original.ingestSnapshot(snapshot)
        original.selectSession(finished.sessionId)
        original.acknowledgeSession(failure.sessionId)
        original.ingestSnapshot(empty)
        original.ingestSnapshot(snapshot)
        XCTAssertEqual(original.attentionQueue.map(\.id), [unread.sessionId])

        let reopened = DeckStore(persistence: preferences, defaultProject: nil)
        reopened.ingestSnapshot(empty)
        snapshot.sessions[0].updatedAt = "2026-12-23T06:10:00Z"
        reopened.ingestSnapshot(snapshot)
        XCTAssertEqual(reopened.attentionQueue.map(\.id), [unread.sessionId])
        // Cold scans replay the original completion time without a live turn counter.
        snapshot.sessions[0].instances[0].turnGeneration = 0
        reopened.ingestSnapshot(snapshot)
        XCTAssertEqual(reopened.attentionQueue.map(\.id), [unread.sessionId])

        snapshot.sessions[0].instances[0].stateSince = "2026-12-23T06:11:00Z"
        snapshot.sessions[1].instances[0].turnGeneration += 1
        reopened.ingestSnapshot(snapshot)
        XCTAssertEqual(reopened.finishedCount, 2)
        XCTAssertEqual(reopened.errorCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preferences.url.path))
    }

    func testDamagedReadStateKeepsUnreadResultsAndDoesNotOverwritePreferences() throws {
        let root = try fixture()
        let preferences = PreferenceStore(url: root.appendingPathComponent("preferences.json"))
        let settings = try JSONEncoder().encode(DeckPreferences(projects: []))
        try settings.write(to: preferences.url)
        let readFile = root.appendingPathComponent("preferences.read-state.json")
        try Data("invalid".utf8).write(to: readFile)
        let row = session("codex:completed", .codex)
        let snapshot = MonitorSnapshot(capturedAt: finishedAt, sessions: [row])
        let store = DeckStore(persistence: preferences, defaultProject: nil)
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.finishedCount, 1)
        store.acknowledgeSession(row.sessionId)
        XCTAssertEqual(try Data(contentsOf: preferences.url), settings)
        let records = try JSONDecoder().decode([String: SessionStateWatermark].self, from: Data(contentsOf: readFile))
        XCTAssertEqual(records, [row.sessionId: try XCTUnwrap(store.sessions.first).watermark])
    }

    func testT3RootVisitOnlyAcknowledgesMatchingCompletionAndSurvivesRelaunchWithoutT3() async throws {
        let root = try fixture()
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil), SQLITE_OK)
        func visit(_ thread: String, _ time: String) {
            let sql = """
            UPDATE orchestration_v2_projection_threads
            SET payload_json = json_set(payload_json, '$.lastVisitedAt', '\(time)') WHERE thread_id = '\(thread)'
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
        let preferences = PreferenceStore(url: root.appendingPathComponent("preferences.json"))
        let resolver = HostResolver(t3Reader: T3SQLiteIdentityReader(userdataDirectoryPath: root.path))
        let store = DeckStore(persistence: preferences, defaultProject: nil, hostResolver: resolver)
        store.startMonitoring()
        defer { store.stopMonitoring() }
        let agy = session("agy:native-agy-child", .agy)
        let claude = session("claude:native-claude-top", .claude)
        let snapshot = MonitorSnapshot(capturedAt: finishedAt, sessions: [agy, claude])

        visit("t3-root-agy", "2026-12-21T14:59:59.999+08:00")
        visit("t3-top-claude", "invalid")
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.finishedCount, 2)

        visit("t3-root-agy", "2026-12-21T15:00:01+08:00")
        // Reading a finished reply in T3 doesn't itself generate an agent-monitor event.
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 1 }
        XCTAssertEqual(store.attentionQueue.map(\.id), [claude.sessionId])
        XCTAssertEqual(store.surfaceSnapshot.unseenFinishedCount, 1)
        let read = try XCTUnwrap(store.sessions.first { $0.id == agy.sessionId })
        XCTAssertEqual(read.state, .finished)
        XCTAssertEqual(read.effectiveAttentionState, .idle)

        let reopened = DeckStore(persistence: preferences, defaultProject: nil)
        reopened.ingestSnapshot(snapshot)
        XCTAssertEqual(reopened.attentionQueue.map(\.id), [claude.sessionId])

        visit("t3-top-claude", finishedAt)
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.attentionQueue.map(\.id), [claude.sessionId])
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(true)))
        XCTAssertTrue(store.attentionQueue.isEmpty)
        XCTAssertEqual(MenuBarStatusSignature(snapshot: store.surfaceSnapshot).finished, 0)

        var next = snapshot
        next.sessions[0].instances[0].stateSince = "2026-12-21T07:00:02Z"
        store.ingestSnapshot(next)
        XCTAssertEqual(store.attentionQueue.map(\.id), [agy.sessionId])
    }

    func testAlreadyVisitedCompletionDoesNotNotifyOrClearBlockersOrErrors() throws {
        let root = try fixture()
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, completed_at TEXT);
        INSERT INTO orchestration_v2_projection_runs VALUES
            ('t3-codex-persisted', 1, '2026-12-21T07:00:00.850Z');
        UPDATE orchestration_v2_projection_threads
        SET payload_json = json_set(payload_json, '$.lastVisitedAt', '2026-12-21T07:00:00.100Z')
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)

        let store = DeckStore(
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")), defaultProject: nil,
            hostResolver: HostResolver(t3Reader: T3SQLiteIdentityReader(userdataDirectoryPath: root.path))
        )
        var notifications: [DeckState] = []
        store.didTransition = { notifications.append($0.state) }
        func report(_ state: DeckState) {
            let row = session("codex:native-codex-ended-active", .codex, state: state)
            store.ingestSnapshot(MonitorSnapshot(capturedAt: finishedAt, sessions: [row]))
        }
        // Codex disk scans can round the completion time down to the start of the second.
        report(.finished)
        XCTAssertEqual(store.finishedCount, 1)
        report(.working)
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads
            SET payload_json = json_set(payload_json, '$.lastVisitedAt', '2026-12-21T07:00:00.860Z')
            """, nil, nil, nil), SQLITE_OK)
        report(.finished)
        XCTAssertTrue(notifications.isEmpty)
        XCTAssertEqual(store.finishedCount, 0)
        report(.waitingInput)
        XCTAssertEqual(store.pendingCount, 1)
        report(.error)
        XCTAssertEqual(store.errorCount, 1)
        XCTAssertEqual(notifications, [.waitingInput, .error])
    }
}
