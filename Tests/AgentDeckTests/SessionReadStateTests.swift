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

    func testDSHForksKeepSeparateUnreadResultsAcrossProfilesAndTurns() throws {
        let root = try fixture()
        let store = DeckStore(persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")), defaultProject: nil)
        var rows: [MonitorSessionAggregate] = []
        for profile in ["dsh", "dsh-desktop"] {
            let harness = try XCTUnwrap(DeckHarness(rawValue: profile))
            let original = session(profile + ":original", harness)
            var branch = session(profile + ":branch", harness)
            branch.instances[0].role = "fork"
            var nested = session(profile + ":nested", harness)
            nested.instances[0].forkedFrom = branch.sessionId
            rows += [original, branch, nested]
        }
        store.ingestSnapshot(.init(capturedAt: finishedAt, sessions: rows))
        let items = store.dashboardSurface.items
        XCTAssertEqual(items.filter { $0.subtitle?.hasPrefix("分支") == true }.count, 4)
        XCTAssertEqual(items.filter { $0.subtitle?.hasPrefix("分支 · 来自 branch") == true }.count, 2)
        rows[1].instances[0].metadata.completionRead = true
        let encoded = try JSONEncoder().encode(MonitorSnapshot(capturedAt: finishedAt, sessions: rows))
        let line = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(line.contains("\"completion_read\":true"))
        store.ingestSnapshot(try XCTUnwrap(MonitorSnapshot.decodeNDJSONLine(line)))
        XCTAssertEqual(store.finishedCount, 5)
        store.selectSession("dsh-desktop:nested")
        XCTAssertEqual(Set(store.attentionQueue.map(\.id)), ["dsh:original", "dsh:nested", "dsh-desktop:original", "dsh-desktop:branch"])
        rows[1].instances[0].metadata.completionRead = false
        store.ingestSnapshot(.init(capturedAt: finishedAt, sessions: rows))
        XCTAssertEqual(store.finishedCount, 4)
        rows[1].instances[0].turnGeneration += 1
        store.ingestSnapshot(.init(capturedAt: finishedAt, sessions: rows))
        XCTAssertEqual(store.finishedCount, 5)
        XCTAssertTrue(store.attentionQueue.contains { $0.id == "dsh:branch" })
    }

    func testT3ForkVisitClearsItsOwnResultsWithoutReadingTheOriginalThread() async throws {
        let root = try fixture()
        try "env-test".write(to: root.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode=WAL;
        UPDATE orchestration_v2_projection_threads SET payload_json =
            '{"lineage":{"relationshipToParent":"fork","parentThreadId":"t3-top-claude","rootThreadId":"t3-top-claude"}}'
            WHERE thread_id='t3-codex-persisted';
        UPDATE orchestration_v2_projection_threads SET payload_json =
            '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"t3-codex-persisted","rootThreadId":"t3-top-claude"}}'
            WHERE thread_id='thread:subagent:child-1';
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let store = DeckStore(
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")), defaultProject: nil,
            hostResolver: HostResolver(t3Reader: T3SQLiteIdentityReader(userdataDirectoryPath: root.path))
        )
        let original = session("claude:native-claude-top", .claude)
        let fork = session("codex:native-codex-ended-active", .codex)
        let child = session("agy:native-agy-child", .agy)
        let snapshot = MonitorSnapshot(capturedAt: finishedAt, sessions: [original, fork, child])
        store.startMonitoring()
        defer { store.stopMonitoring() }
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.finishedCount, 3)
        XCTAssertEqual(store.sessions.first { $0.id == fork.sessionId }?.host.t3ThreadId, "t3-codex-persisted")
        XCTAssertEqual(store.sessions.first { $0.id == child.sessionId }?.host.t3ThreadId, "t3-codex-persisted")
        let items = store.dashboardSurface.items
        XCTAssertTrue(items.first { $0.id == fork.sessionId }?.subtitle?.hasPrefix("分支 · 来自 Claude Top Thread") == true)
        XCTAssertTrue(items.first { $0.id == child.sessionId }?.subtitle?.hasPrefix("分支子代理") == true)
        for id in [fork.sessionId, child.sessionId] {
            let row = try XCTUnwrap(store.sessions.first { $0.id == id })
            XCTAssertEqual(row.title, "Codex Persisted")
            XCTAssertEqual(row.externalLink, "t3code://threads/env-test/t3-codex-persisted")
        }

        // Visiting the fork in T3 does not emit a monitor snapshot.
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads SET payload_json =
                json_set(payload_json, '$.lastVisitedAt', '2026-12-21T07:00:01Z')
            WHERE thread_id='t3-codex-persisted'
            """, nil, nil, nil), SQLITE_OK)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 1 }
        XCTAssertEqual(store.attentionQueue.map(\.id), [original.sessionId])
        XCTAssertEqual(MenuBarStatusSignature(snapshot: store.surfaceSnapshot).finished, 1)

        // A later visit to the original must not read a new result in the fork.
        var next = snapshot
        next.sessions[1].instances[0].stateSince = "2026-12-21T07:00:02Z"
        next.sessions[1].instances[0].turnGeneration += 1
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads SET payload_json =
                json_set(payload_json, '$.lastVisitedAt', '2026-12-21T07:00:03Z')
            WHERE thread_id='t3-top-claude'
            """, nil, nil, nil), SQLITE_OK)
        store.ingestSnapshot(next)
        XCTAssertEqual(store.attentionQueue.map(\.id), [fork.sessionId])
    }

    func testNestedForkKeepsItsOwnTargetEvenWhenOriginalIsArchived() throws {
        let root = try fixture()
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        UPDATE orchestration_v2_projection_threads SET payload_json =
          '{"lineage":{"relationshipToParent":"fork","parentThreadId":"t3-codex-archived","rootThreadId":"t3-codex-archived"},"lastVisitedAt":"2026-12-21T07:01:00Z"}'
          WHERE thread_id='t3-top-claude';
        UPDATE orchestration_v2_projection_threads SET payload_json =
          '{"lineage":{"relationshipToParent":"fork","parentThreadId":"t3-top-claude","rootThreadId":"t3-codex-archived"}}'
          WHERE thread_id='t3-codex-persisted';
        UPDATE orchestration_v2_projection_threads SET payload_json =
          '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"t3-codex-persisted","rootThreadId":"t3-codex-archived"}}'
          WHERE thread_id='t3-root-agy';
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let catalog = T3SQLiteIdentityReader(userdataDirectoryPath: root.path).snapshot()
        let first = try XCTUnwrap(catalog.match(harness: .claude, nativeSessionIDs: ["native-claude-top"]))
        XCTAssertTrue(first.isActive)
        XCTAssertNotNil(first.lastVisitedAt)
        XCTAssertNil(first.identity.forkedFromTitle)
        for (harness, id) in [(DeckHarness.codex, "native-codex-ended-active"), (.agy, "native-agy-child")] {
            let match = try XCTUnwrap(catalog.match(harness: harness, nativeSessionIDs: [id]))
            XCTAssertTrue(match.isActive)
            XCTAssertEqual(match.identity.threadId, "t3-codex-persisted")
            XCTAssertEqual(match.identity.forkedFromThreadId, "t3-top-claude")
            XCTAssertNil(match.lastVisitedAt)
        }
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
