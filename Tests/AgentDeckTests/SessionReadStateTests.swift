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
        original.flushPersistence()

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
        store.flushPersistence()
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
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let resolver = HostResolver(t3Host: t3Host)
        let store = DeckStore(t3Host: t3Host, persistence: preferences, defaultProject: nil, hostResolver: resolver)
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
        store.flushPersistence()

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
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: HostResolver(t3Host: t3Host)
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
        let catalog = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        ).identityCatalog()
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

        let t3Host = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: HostResolver(t3Host: t3Host)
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

    func testDSHCompletionReadRequiresRootInstanceAndSuppressesFalseTransition() throws {
        let dsh = try XCTUnwrap(DeckHarness(rawValue: "dsh"))
        let readStore = InMemorySessionReadStateStore()
        var engine = SessionStateEngine(readStateStore: readStore)

        let rootWorking = session("dsh:root", dsh, state: .working)
        let base = engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [rootWorking]))
        XCTAssertTrue(base.transitionedSessions.isEmpty)

        // Child instance completionRead == true must NOT suppress unread status or transition for root.
        var childRead = session("dsh:root", dsh, state: .finished)
        var childInstance = childRead.instances[0]
        childInstance.instanceId = "dsh:subagent-1"
        childInstance.metadata.completionRead = true
        childRead.instances.append(childInstance)
        let childUpdate = engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [childRead]))
        XCTAssertEqual(childUpdate.transitionedSessions.map(\.id), ["dsh:root"])
        XCTAssertEqual(engine.finishedCount, 1)
        XCTAssertNil(childUpdate.dirtyWatermarks)
        XCTAssertTrue(readStore.watermarks.isEmpty)

        // Root instance completionRead == true on a new working -> finished transition reconciles in single pass with ZERO notification.
        engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [rootWorking]))
        var rootRead = session("dsh:root", dsh, state: .finished)
        rootRead.instances[0].turnGeneration = 2
        rootRead.instances[0].metadata.completionRead = true
        let rootUpdate = engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [rootRead]))
        XCTAssertTrue(rootUpdate.transitionedSessions.isEmpty)
        XCTAssertEqual(engine.finishedCount, 0)
        XCTAssertEqual(rootUpdate.dirtyWatermarks?["dsh:root"]?.turnGeneration, 2)
        XCTAssertTrue(readStore.watermarks.isEmpty, "Pure SessionStateEngine must hand off dirty watermarks without synchronous writes")
    }

    func testSessionStateEnginePrunesOldestInactiveWatermarksAndSurfacesSaveError() throws {
        struct DiskFullError: Error {}

        var initial: [String: SessionStateWatermark] = [:]
        for idx in 0..<(SessionStateEngine.watermarkRetentionLimit + 4) {
            let minute = String(format: "%02d", idx % 60)
            let hour = String(format: "%02d", (idx / 60) % 24)
            let day = String(format: "%02d", 1 + (idx / 1440))
            initial["codex:old-\(idx)"] = SessionStateWatermark(
                state: .finished,
                stateSince: "2026-12-\(day)T\(hour):\(minute):00.000Z",
                turnGeneration: 1
            )
        }
        let readStore = InMemorySessionReadStateStore(initial: initial)
        let writer = SerializedReadStateWriter(store: readStore)
        var engine = SessionStateEngine(readStateStore: readStore)

        let active = session("codex:active", .codex, state: .finished)
        engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [active]))
        let ack = engine.acknowledge(sessionID: active.sessionId)
        XCTAssertTrue(ack.boardChanged)
        let prunedWatermarks = try XCTUnwrap(ack.dirtyWatermarks)
        XCTAssertEqual(prunedWatermarks.count, SessionStateEngine.watermarkRetentionLimit)
        XCTAssertNotNil(prunedWatermarks[active.sessionId])
        XCTAssertNil(prunedWatermarks["codex:old-0"], "Oldest inactive watermark must be pruned first")
        XCTAssertNotNil(prunedWatermarks["codex:old-\(SessionStateEngine.watermarkRetentionLimit + 3)"])

        writer.scheduleSave(prunedWatermarks)
        writer.flush()
        XCTAssertNil(writer.takeLatestError())
        XCTAssertEqual(readStore.watermarks.count, SessionStateEngine.watermarkRetentionLimit)
        XCTAssertNotNil(readStore.watermarks[active.sessionId])

        // When persistence fails, in-memory acknowledgement still clears unread state while surfacing the error via writer.
        readStore.setSaveFailure(DiskFullError())
        let another = session("claude:err", .claude, state: .error)
        engine.ingest(snapshot: MonitorSnapshot(capturedAt: finishedAt, sessions: [active, another]))
        let failedSave = engine.acknowledge(sessionID: another.sessionId)
        XCTAssertTrue(failedSave.boardChanged)
        writer.scheduleSave(try XCTUnwrap(failedSave.dirtyWatermarks))
        writer.flush()
        XCTAssertNotNil(writer.takeLatestError())
        XCTAssertEqual(engine.errorCount, 0)
        XCTAssertTrue(engine.attentionQueue.isEmpty)
    }

    func testT3OpenedAtClearsFinishedWhenLastVisitedAtClampsBehindCodexStateSince() async throws {
        let root = try fixture()
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, completed_at TEXT);
            INSERT INTO orchestration_v2_projection_runs VALUES
                ('t3-codex-persisted', 1, '2026-12-21T07:00:00.500Z');
            """, nil, nil, nil), SQLITE_OK)

        let t3Host = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: HostResolver(t3Host: t3Host)
        )
        store.startMonitoring()
        defer { store.stopMonitoring() }

        // Codex rollout/hook stamped completion 300ms after T3's run completed_at.
        var codexFinished = session("codex:native-codex-ended-active", .codex, state: .finished)
        codexFinished.instances[0].stateSince = "2026-12-21T07:00:00.800Z"
        let working = session("agy:native-agy-child", .agy, state: .working)
        let snapshot = MonitorSnapshot(capturedAt: "2026-12-21T07:00:01.000Z", sessions: [codexFinished, working])

        // 1. Subagent-style copied opens.openedAt without lastVisitedAt must NOT falsely acknowledge.
        let futureClickMs = Int64(try XCTUnwrap(DeckSession.parseISO8601("2026-12-21T07:00:05.000Z")).timeIntervalSince1970 * 1000)
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads
            SET payload_json = '{"opens":{"openedAt":\(futureClickMs)}}'
            WHERE thread_id = 't3-codex-persisted'
            """, nil, nil, nil), SQLITE_OK)
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.finishedCount, 1)
        XCTAssertEqual(store.surfaceSnapshot.macroState, .finished, "Default priority alerts finished (green) over working (blue)")
        XCTAssertEqual(StatusBarIconSurface.tone(for: MenuBarStatusSignature(snapshot: store.surfaceSnapshot)), .finished)

        // 2. An in-flight click BEFORE run.completed_at must NOT acknowledge even with both fields set.
        let beforeCompleteMs = Int64(try XCTUnwrap(DeckSession.parseISO8601("2026-12-21T07:00:00.200Z")).timeIntervalSince1970 * 1000)
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads
            SET payload_json = '{"lastVisitedAt":"2026-12-21T07:00:00.200Z","opens":{"openedAt":\(beforeCompleteMs)}}'
            WHERE thread_id = 't3-codex-persisted'
            """, nil, nil, nil), SQLITE_OK)
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.finishedCount, 1)

        // 3. User clicks the thread in T3 at 07:00:05Z: T3 clamps lastVisitedAt to 07:00:00.500Z (< stateSince 07:00:00.800Z)
        // while writing the real click time into opens.openedAt. AgentDeck clears finished and falls back to working (blue).
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_threads
            SET payload_json = '{"lastVisitedAt":"2026-12-21T07:00:00.500Z","opens":{"openedAt":\(futureClickMs)}}'
            WHERE thread_id = 't3-codex-persisted'
            """, nil, nil, nil), SQLITE_OK)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 0 }
        XCTAssertTrue(store.attentionQueue.isEmpty)
        XCTAssertEqual(store.surfaceSnapshot.macroState, .working)
        XCTAssertEqual(StatusBarIconSurface.tone(for: MenuBarStatusSignature(snapshot: store.surfaceSnapshot)), .running)
    }

    func testT3FallbackClassifiedFinishedSessionStartsVisitMonitoringAndClearsWhenSQLiteCatchesUp() async throws {
        let root = try fixture()
        let path = root.appendingPathComponent("statev2.sqlite").path
        try Ticket5SeamsTests.createT3StateV2Fixture(at: path)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil), SQLITE_OK)

        struct FakeT3ProcessInspector: ProcessInspecting {
            func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
                if pid == 9001 {
                    return ProcessEnvironmentSnapshot(
                        pid: 9001,
                        ppid: 9000,
                        routingEnv: [:],
                        bundleIdentifier: nil,
                        localizedAppName: "codex"
                    )
                }
                if pid == 9000 {
                    return ProcessEnvironmentSnapshot(
                        pid: 9000,
                        ppid: 1,
                        routingEnv: [:],
                        bundleIdentifier: "com.t3tools.t3code.beta",
                        localizedAppName: "T3 Code (Beta)"
                    )
                }
                return nil
            }
        }

        let t3Host = T3HostAdapter(
            userdataDirectoryPath: root.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let resolver = HostResolver(
            t3Host: t3Host,
            processInspector: FakeT3ProcessInspector()
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        store.startMonitoring()
        defer { store.stopMonitoring() }

        // Initial snapshot arrives before provider_threads contains `native-codex-late`, so HostResolver
        // classifies it via T3 process ancestry (`host = .t3(threadId: nil)`, `hasPersistentHostEntry = false`).
        var late = session("codex:native-codex-late", .codex, state: .finished)
        late.instances[0].process = MonitorProcessFingerprint(pid: 9001, startedAt: finishedAt, shared: true)
        store.ingestSnapshot(MonitorSnapshot(capturedAt: finishedAt, sessions: [late]))
        XCTAssertEqual(store.finishedCount, 1)
        let initial = try XCTUnwrap(store.sessions.first)
        XCTAssertEqual(initial.host.kind, .t3)
        XCTAssertNil(initial.host.t3ThreadId)
        XCTAssertFalse(initial.hasPersistentHostEntry)

        // Subsequently T3 flushes both the thread mapping and the user's visit into statev2.sqlite.
        // Without any new agent-monitor snapshot, hostVisitTask must detect the WAL change and clear unread.
        let sql = """
        INSERT INTO orchestration_v2_projection_threads (
            thread_id, project_id, title, default_provider, created_at, updated_at, archived_at, deleted_at, payload_json
        ) VALUES (
            't3-late-codex', 'proj-1', 'Late Codex', 'codex', '2026-12-21T06:59:00.000Z', '2026-12-21T07:00:05.000Z', NULL, NULL,
            '{"lastVisitedAt":"2026-12-21T07:00:05.000Z"}'
        );
        INSERT INTO orchestration_v2_projection_provider_threads (
            provider_thread_id, thread_id, provider, provider_session_id, status, last_run_ordinal, updated_at, payload_json, driver
        ) VALUES (
            'pt-late', 't3-late-codex', 'codex', 'native-codex-late', 'idle', 1, '2026-12-21T07:00:05.000Z',
            '{"nativeThreadRef":{"driver":"codex","nativeId":"native-codex-late"}}', 'codex'
        );
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 0 }
        XCTAssertEqual(store.sessions.first?.host.t3ThreadId, "t3-late-codex")
        XCTAssertTrue(store.sessions.first?.hasPersistentHostEntry == true)
    }

    // MARK: - Codex Desktop Read-State Synchronization

    private func createCodexDesktopFixture(
        in codexHome: URL,
        originators: [(id: String, originator: String)] = [],
        automationRuns: [(threadId: String, status: String, readAtMs: Int64?)] = [],
        inboxItems: [(id: String, threadId: String, readAtMs: Int64?)] = [],
        globalReadStateJSON: String? = nil
    ) throws -> (stateDBPath: String, desktopDBPath: String, globalStateDBPath: String) {
        let fm = FileManager.default
        let sqliteDir = codexHome.appendingPathComponent("sqlite", isDirectory: true)
        try fm.createDirectory(at: sqliteDir, withIntermediateDirectories: true)

        let stateDBPath = codexHome.appendingPathComponent("state_5.sqlite").path
        var stateDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(stateDBPath, &stateDB), SQLITE_OK)
        defer { sqlite3_close(stateDB) }
        XCTAssertEqual(sqlite3_exec(stateDB, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE threads (id TEXT PRIMARY KEY, originator TEXT);
            """, nil, nil, nil), SQLITE_OK)
        for entry in originators {
            XCTAssertEqual(
                sqlite3_exec(
                    stateDB,
                    "INSERT INTO threads (id, originator) VALUES ('\(entry.id)', '\(entry.originator)');",
                    nil, nil, nil
                ),
                SQLITE_OK
            )
        }

        let desktopDBPath = sqliteDir.appendingPathComponent("codex.db").path
        if !automationRuns.isEmpty || !inboxItems.isEmpty {
            var desktopDB: OpaquePointer?
            XCTAssertEqual(sqlite3_open(desktopDBPath, &desktopDB), SQLITE_OK)
            defer { sqlite3_close(desktopDB) }
            XCTAssertEqual(sqlite3_exec(desktopDB, """
                PRAGMA journal_mode=WAL;
                CREATE TABLE automation_runs (
                    thread_id TEXT PRIMARY KEY,
                    automation_id TEXT NOT NULL,
                    status TEXT NOT NULL,
                    read_at INTEGER,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE inbox_items (
                    id TEXT PRIMARY KEY,
                    thread_id TEXT,
                    read_at INTEGER
                );
                """, nil, nil, nil), SQLITE_OK)
            for run in automationRuns {
                let readLiteral = run.readAtMs.map(String.init) ?? "NULL"
                XCTAssertEqual(
                    sqlite3_exec(
                        desktopDB,
                        "INSERT INTO automation_runs (thread_id, automation_id, status, read_at, updated_at) VALUES ('\(run.threadId)', 'auto-1', '\(run.status)', \(readLiteral), 1798168403879);",
                        nil, nil, nil
                    ),
                    SQLITE_OK
                )
            }
            for item in inboxItems {
                let readLiteral = item.readAtMs.map(String.init) ?? "NULL"
                XCTAssertEqual(
                    sqlite3_exec(
                        desktopDB,
                        "INSERT INTO inbox_items (id, thread_id, read_at) VALUES ('\(item.id)', '\(item.threadId)', \(readLiteral));",
                        nil, nil, nil
                    ),
                    SQLITE_OK
                )
            }
        }

        let globalStateDBPath = codexHome.appendingPathComponent(".codex-global-state.sqlite").path
        if let globalReadStateJSON {
            var globalDB: OpaquePointer?
            XCTAssertEqual(sqlite3_open(globalStateDBPath, &globalDB), SQLITE_OK)
            defer { sqlite3_close(globalDB) }
            XCTAssertEqual(sqlite3_exec(globalDB, """
                CREATE TABLE settings (
                    scope TEXT NOT NULL,
                    key TEXT NOT NULL,
                    value TEXT NOT NULL,
                    PRIMARY KEY (scope, key)
                ) WITHOUT ROWID;
                """, nil, nil, nil), SQLITE_OK)
            var stmt: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(
                    globalDB,
                    "INSERT INTO settings (scope, key, value) VALUES ('global', 'electron-thread-read-state-v1', ?);",
                    -1, &stmt, nil
                ),
                SQLITE_OK
            )
            defer { sqlite3_finalize(stmt) }
            XCTAssertEqual(
                sqlite3_bind_text(stmt, 1, globalReadStateJSON, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)),
                SQLITE_OK
            )
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        return (stateDBPath, desktopDBPath, globalStateDBPath)
    }

    func testCodexDesktopAutomationReadAtAndInboxReadAtSyncAndWatchWALChanges() async throws {
        let root = try fixture()
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        let completedDate = try XCTUnwrap(DeckSession.parseISO8601("2026-12-25T03:13:23.000Z"))
        let readAfterMs = Int64((completedDate.timeIntervalSince1970 + 3.0) * 1000)

        // Include `auto-read` in stale `electron-thread-read-state-v1` to verify `automation_runs.read_at` takes precedence.
        let globalJSON = """
        {"version":1,"unreadByIdentity":{"acct-1":{"local:host-a":["auto-read"]}}}
        """
        let paths = try createCodexDesktopFixture(
            in: codexHome,
            originators: [
                ("auto-read", "Codex Desktop"),
                ("auto-unread", "Codex Desktop"),
                ("auto-accepted", "Codex Desktop"),
                ("inbox-read", "Codex Desktop"),
                ("tui-thread", "codex-tui")
            ],
            automationRuns: [
                ("auto-read", "PENDING_REVIEW", readAfterMs),
                ("auto-unread", "PENDING_REVIEW", nil),
                ("auto-accepted", "ACCEPTED", readAfterMs)
            ],
            inboxItems: [
                ("inbox-1", "inbox-read", readAfterMs)
            ],
            globalReadStateJSON: globalJSON
        )

        let reader = CodexSQLiteOriginatorReader(codexHome: codexHome)
        let resolver = HostResolver(t3Host: .unavailable(), codexOriginatorReader: reader)
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        var transitions: [String] = []
        store.didTransition = { transitions.append($0.id) }
        store.startMonitoring()
        defer { store.stopMonitoring() }

        func finishedCodex(_ nativeId: String, stateSince: String = "2026-12-25T03:13:23.000Z") -> MonitorSessionAggregate {
            var agg = session("codex:\(nativeId)", .codex, state: .finished)
            agg.updatedAt = stateSince
            agg.instances[0].stateSince = stateSince
            return agg
        }

        let initial = MonitorSnapshot(
            capturedAt: "2026-12-25T03:13:30.000Z",
            sessions: [
                finishedCodex("auto-read"),
                finishedCodex("auto-unread"),
                finishedCodex("auto-accepted"),
                finishedCodex("inbox-read"),
                finishedCodex("tui-thread")
            ]
        )
        store.ingestSnapshot(initial)

        // `auto-read`, `auto-accepted`, and `inbox-read` reconcile immediately via `codex.db`.
        // `auto-unread` stays unread (`read_at IS NULL` even though absent from `electron-thread-read-state-v1`).
        // `tui-thread` is not Codex Desktop and stays unread.
        XCTAssertEqual(Set(store.attentionQueue.map(\.id)), ["codex:auto-unread", "codex:tui-thread"])
        XCTAssertEqual(store.finishedCount, 2)
        XCTAssertTrue(transitions.isEmpty)

        // User reads `auto-unread` in Codex Desktop -> writes `read_at` into `codex.db-wal`.
        // Without a new monitor snapshot, `hostVisitTask` detects the WAL update and clears it.
        var desktopDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(paths.desktopDBPath, &desktopDB), SQLITE_OK)
        defer { sqlite3_close(desktopDB) }
        XCTAssertEqual(
            sqlite3_exec(
                desktopDB,
                "UPDATE automation_runs SET read_at = \(readAfterMs + 5000) WHERE thread_id = 'auto-unread';",
                nil, nil, nil
            ),
            SQLITE_OK
        )
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 1 }
        XCTAssertEqual(store.attentionQueue.map(\.id), ["codex:tui-thread"])

        // A follow-up turn on `auto-read` AFTER its original `read_at` must NOT be falsely acknowledged by the old `read_at`.
        var followUp = initial
        followUp.sessions[0] = finishedCodex("auto-read", stateSince: "2026-12-25T03:20:00.000Z")
        store.ingestSnapshot(followUp)
        XCTAssertTrue(store.attentionQueue.contains { $0.id == "codex:auto-read" })
    }

    func testCodexDesktopGlobalReadStateClearsUnreadAndProtectsCompletionRaceWindow() async throws {
        let root = try fixture()
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        let t0 = try XCTUnwrap(DeckSession.parseISO8601("2026-12-25T04:00:00.000Z"))

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ initial: Date) { self.value = initial }
            var now: Date { lock.withLock { value } }
            func set(_ next: Date) { lock.withLock { value = next } }
        }
        let clock = ClockBox(t0.addingTimeInterval(0.2)) // 200ms after turn completion (inside 3s grace window)

        let paths = try createCodexDesktopFixture(
            in: codexHome,
            originators: [
                ("chat-unread", "Codex Desktop"),
                ("chat-race", "Codex Desktop"),
                ("chat-foreground", "Codex Desktop")
            ],
            globalReadStateJSON: """
            {"version":1,"unreadByIdentity":{"acct-1":{"local:host-1":["chat-unread"],"durable:cloud-1":["chat-foreground"]}}}
            """
        )

        func setGlobalReadState(_ json: String) {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(paths.globalStateDBPath, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(
                    db,
                    "UPDATE settings SET value = ? WHERE scope = 'global' AND key = 'electron-thread-read-state-v1';",
                    -1, &stmt, nil
                ),
                SQLITE_OK
            )
            defer { sqlite3_finalize(stmt) }
            XCTAssertEqual(
                sqlite3_bind_text(stmt, 1, json, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)),
                SQLITE_OK
            )
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        let reader = CodexSQLiteOriginatorReader(codexHome: codexHome)
        let resolver = HostResolver(
            t3Host: .unavailable(),
            codexOriginatorReader: reader,
            nowProvider: { clock.now },
            codexReadStateGraceInterval: 3.0
        )
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        store.startMonitoring()
        defer { store.stopMonitoring() }

        func finished(_ nativeId: String) -> MonitorSessionAggregate {
            var agg = session("codex:\(nativeId)", .codex, state: .finished)
            agg.updatedAt = "2026-12-25T04:00:00.000Z"
            agg.instances[0].stateSince = "2026-12-25T04:00:00.000Z"
            return agg
        }

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T04:00:00.200Z",
            sessions: [finished("chat-unread"), finished("chat-race"), finished("chat-foreground")]
        )
        store.ingestSnapshot(snapshot)

        // Within the 3s grace window: `chat-unread` is explicitly unread; `chat-race` and `chat-foreground`
        // are held back so we never prematurely clear a background completion before Codex Desktop flushes.
        XCTAssertEqual(store.finishedCount, 3)

        // 1. Codex Desktop flushes `chat-race` into `unreadByIdentity` and marks `chat-unread` read (user clicked it).
        // Even while still inside the 3s grace window (t0 + 0.5s), `chat-unread` clears immediately because
        // we observed the unread -> read transition, while `chat-race` stays unread!
        clock.set(t0.addingTimeInterval(0.5))
        setGlobalReadState("""
        {"version":1,"unreadByIdentity":{"acct-1":{"local:host-1":["chat-race"],"durable:cloud-1":["chat-foreground"]}}}
        """)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) {
            !store.attentionQueue.contains { $0.id == "codex:chat-unread" }
        }
        XCTAssertEqual(Set(store.attentionQueue.map(\.id)), ["codex:chat-race", "codex:chat-foreground"])

        // 2. Grace window elapses (t0 + 3.5s): `chat-foreground` was never marked unread in local host
        // (even though `durable:cloud-1` has an unrelated entry), so `hasVisitChanges` wakes up and clears it,
        // while `chat-race` remains unread!
        clock.set(t0.addingTimeInterval(3.5))
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 1 }
        XCTAssertEqual(store.attentionQueue.map(\.id), ["codex:chat-race"])

        // 3. Finally the user reads `chat-race` in Codex Desktop -> cleared automatically within ~1s.
        setGlobalReadState("""
        {"version":1,"unreadByIdentity":{"acct-1":{"local:host-1":[]}}}
        """)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) { store.finishedCount == 0 }
        XCTAssertTrue(store.attentionQueue.isEmpty)
        XCTAssertEqual(MenuBarStatusSignature(snapshot: store.surfaceSnapshot).finished, 0)
    }

    func testCodexDesktopMissingOrInvalidGlobalReadStateNeverFalselyAcknowledges() throws {
        let root = try fixture()
        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        _ = try createCodexDesktopFixture(
            in: codexHome,
            originators: [("chat-1", "Codex Desktop")],
            globalReadStateJSON: "{\"version\":99,\"unreadByIdentity\":{}}"
        )

        let reader = CodexSQLiteOriginatorReader(codexHome: codexHome)
        let resolver = HostResolver(t3Host: .unavailable(), codexOriginatorReader: reader)
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: PreferenceStore(url: root.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        store.ingestSnapshot(MonitorSnapshot(capturedAt: finishedAt, sessions: [session("codex:chat-1", .codex)]))
        XCTAssertEqual(store.finishedCount, 1)
    }
}
