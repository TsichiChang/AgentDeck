@testable import AgentDeckDomain
@testable import AgentDeckRuntime
import Foundation
import SQLite3
import XCTest

final class PerformanceOptimizationsTests: XCTestCase {
    // MARK: - 1. T3SQLiteStore Materialized Lineage CTE Correctness & Performance

    func testT3SQLiteStoreMaterializedLineagePreservesHierarchyForksCyclesAndPerformance() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-perf-t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let dbPath = sandbox.appendingPathComponent("statev2.sqlite").path
        let envPath = sandbox.appendingPathComponent("environment-id").path
        try Data("env-perf-1\n".utf8).write(to: URL(fileURLWithPath: envPath))

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE projection_projects (
          project_id TEXT PRIMARY KEY,
          workspace_root TEXT NOT NULL,
          archived_at TEXT,
          deleted_at TEXT,
          updated_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_threads (
          thread_id TEXT PRIMARY KEY,
          project_id TEXT NOT NULL,
          title TEXT,
          archived_at TEXT,
          deleted_at TEXT,
          payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
          thread_id TEXT NOT NULL,
          driver TEXT,
          provider_session_id TEXT,
          last_run_ordinal INTEGER,
          updated_at TEXT,
          payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_runs (
          thread_id TEXT NOT NULL,
          ordinal INTEGER NOT NULL,
          completed_at TEXT
        );
        INSERT INTO projection_projects VALUES ('proj-1', '/tmp/perf-workspace', NULL, NULL, '2026-12-26T00:00:00Z');
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        // Insert 260 threads: 100 roots, 150 multi-level subagents, 6 forks, 2 cyclic subagents, 2 malformed JSON rows.
        XCTAssertEqual(sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil), SQLITE_OK)
        let filler = String(repeating: "x", count: 800)
        for i in 0..<100 {
            let tid = "root-\(i)"
            let payload = #"{"lastVisitedAt":"2026-12-26T10:00:00Z","filler":"\#(filler)"}"#
            let ptPayload = #"{"nativeThreadRef":{"driver":"codex","nativeId":"native-root-\#(i)"}}"#
            XCTAssertEqual(sqlite3_exec(db, """
                INSERT INTO orchestration_v2_projection_threads VALUES ('\(tid)', 'proj-1', 'Root \(i)', NULL, NULL, '\(payload)');
                INSERT INTO orchestration_v2_projection_provider_threads VALUES ('\(tid)', 'codex', 'native-root-\(i)', 1, '2026-12-26T09:59:00Z', '\(ptPayload)');
                INSERT INTO orchestration_v2_projection_runs VALUES ('\(tid)', 1, '2026-12-26T09:59:00Z');
                """, nil, nil, nil), SQLITE_OK)
        }
        // 100 level-1 subagents + 50 level-2 subagents
        for i in 0..<100 {
            let tid = "sub1-\(i)"
            let parent = "root-\(i)"
            let payload = #"{"lineage":{"relationshipToParent":"subagent","parentThreadId":"\#(parent)","rootThreadId":"\#(parent)"},"filler":"\#(filler)"}"#
            let ptPayload = #"{"nativeThreadRef":{"driver":"codex","nativeId":"native-sub1-\#(i)"}}"#
            XCTAssertEqual(sqlite3_exec(db, """
                INSERT INTO orchestration_v2_projection_threads VALUES ('\(tid)', 'proj-1', 'Sub1 \(i)', NULL, NULL, '\(payload)');
                INSERT INTO orchestration_v2_projection_provider_threads VALUES ('\(tid)', 'codex', 'native-sub1-\(i)', 1, '2026-12-26T09:59:00Z', '\(ptPayload)');
                """, nil, nil, nil), SQLITE_OK)
        }
        for i in 0..<50 {
            let tid = "sub2-\(i)"
            let parent = "sub1-\(i)"
            let payload = #"{"lineage":{"relationshipToParent":"subagent","parentThreadId":"\#(parent)","rootThreadId":"root-\#(i)"},"filler":"\#(filler)"}"#
            let ptPayload = #"{"nativeThreadRef":{"driver":"codex","nativeId":"native-sub2-\#(i)"}}"#
            XCTAssertEqual(sqlite3_exec(db, """
                INSERT INTO orchestration_v2_projection_threads VALUES ('\(tid)', 'proj-1', 'Sub2 \(i)', NULL, NULL, '\(payload)');
                INSERT INTO orchestration_v2_projection_provider_threads VALUES ('\(tid)', 'codex', 'native-sub2-\(i)', 1, '2026-12-26T09:59:00Z', '\(ptPayload)');
                """, nil, nil, nil), SQLITE_OK)
        }
        // Fork thread + subagent under fork
        let forkPayload = #"{"lineage":{"relationshipToParent":"fork","parentThreadId":"root-0"},"lastVisitedAt":"2026-12-26T10:05:00Z"}"#
        let forkChildPayload = #"{"lineage":{"relationshipToParent":"subagent","parentThreadId":"fork-0","rootThreadId":"root-0"}}"#
        XCTAssertEqual(sqlite3_exec(db, """
            INSERT INTO orchestration_v2_projection_threads VALUES ('fork-0', 'proj-1', 'Fork 0', NULL, NULL, '\(forkPayload)');
            INSERT INTO orchestration_v2_projection_provider_threads VALUES ('fork-0', 'codex', 'native-fork-0', 1, '2026-12-26T10:00:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-fork-0"}}');
            INSERT INTO orchestration_v2_projection_threads VALUES ('fork-sub-0', 'proj-1', 'Fork Sub', NULL, NULL, '\(forkChildPayload)');
            INSERT INTO orchestration_v2_projection_provider_threads VALUES ('fork-sub-0', 'codex', 'native-fork-sub-0', 1, '2026-12-26T10:00:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-fork-sub-0"}}');
            INSERT INTO orchestration_v2_projection_threads VALUES ('cyc-a', 'proj-1', 'Cyc A', NULL, NULL, '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"cyc-b"}}');
            INSERT INTO orchestration_v2_projection_threads VALUES ('cyc-b', 'proj-1', 'Cyc B', NULL, NULL, '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"cyc-a"}}');
            INSERT INTO orchestration_v2_projection_threads VALUES ('bad-json', 'proj-1', 'Bad JSON', NULL, NULL, '{not valid json');
            INSERT INTO orchestration_v2_projection_provider_threads VALUES ('bad-json', 'codex', 'native-bad-json', 1, '2026-12-26T10:00:00Z', '{bad');
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "COMMIT;", nil, nil, nil), SQLITE_OK)

        let store = T3SQLiteStore(databasePath: dbPath, environmentIdPath: envPath)
        let start = ContinuousClock.now
        let catalog = store.identityCatalog()
        let elapsed = start.duration(to: .now)

        // Multi-level subagent resolves to root owner
        let sub2Match = try XCTUnwrap(catalog.match(harness: .codex, nativeSessionIDs: ["native-sub2-12"]))
        XCTAssertEqual(sub2Match.identity.threadId, "root-12")
        XCTAssertEqual(sub2Match.identity.sourceThreadId, "sub2-12")

        // Fork owns itself and its subagents, preserving forkedFrom metadata
        let forkMatch = try XCTUnwrap(catalog.match(harness: .codex, nativeSessionIDs: ["native-fork-0"]))
        XCTAssertEqual(forkMatch.identity.threadId, "fork-0")
        XCTAssertEqual(forkMatch.identity.forkedFromThreadId, "root-0")
        XCTAssertEqual(forkMatch.identity.forkedFromTitle, "Root 0")

        let forkSubMatch = try XCTUnwrap(catalog.match(harness: .codex, nativeSessionIDs: ["native-fork-sub-0"]))
        XCTAssertEqual(forkSubMatch.identity.threadId, "fork-0")
        XCTAssertEqual(forkSubMatch.identity.forkedFromThreadId, "root-0")

        // Malformed JSON rows degrade safely via fallback provider_session_id
        let badMatch = try XCTUnwrap(catalog.match(harness: .codex, nativeSessionIDs: ["native-bad-json"]))
        XCTAssertEqual(badMatch.identity.threadId, "bad-json")

        // Materialized CTE should finish far below the old O(N^2) runtime (~200-350ms)
        XCTAssertLessThan(elapsed, .milliseconds(150), "Materialized T3 identity query unexpectedly slow: \(elapsed)")
    }

    // MARK: - 2. DeckStore hostVisitTask Adaptive Backoff Under Noisy WAL Writes

    @MainActor
    func testHostVisitMonitoringBacksOffOnNoOpChangesAndClearsImmediatelyWhenVisitArrives() async throws {
        final class NoisyVisitResolver: SessionHostResolving, @unchecked Sendable {
            private let lock = NSLock()
            private var _resolveCount = 0
            private var _visitDate: Date?

            var hasVisitChanges: Bool { true }
            func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind> { [.t3] }

            var resolveCount: Int { lock.withLock { _resolveCount } }

            func setVisitDate(_ date: Date?) {
                lock.withLock { _visitDate = date }
            }

            func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
                let visitDate: Date? = lock.withLock {
                    _resolveCount += 1
                    return _visitDate
                }
                var hosts: [String: DeckHost] = [:]
                var persistent = Set<String>()
                var visits: [String: Date] = [:]
                for s in snapshot.sessions {
                    hosts[s.sessionId] = .t3(T3ThreadIdentity(threadId: "t3-1", workspaceRoot: "/tmp/repo"))
                    persistent.insert(s.sessionId)
                    if let visitDate {
                        visits[s.sessionId] = visitDate
                    }
                }
                return ResolvedSnapshotHosts(
                    hostsBySessionID: hosts,
                    persistentHostSessionIDs: persistent,
                    externalLinksBySessionID: [:],
                    lastVisitedAtBySessionID: visits
                )
            }
        }

        let resolver = NoisyVisitResolver()
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil,
            hostResolver: resolver
        )
        store.hostVisitPollBaseInterval = .milliseconds(50)
        store.startMonitoring()
        defer { store.stopMonitoring(synchronously: false) }

        let finished = TestSupport.aggregate(
            id: "codex:noisy-1",
            harness: .codex,
            state: .finished,
            cwd: "/tmp/repo",
            title: "Noisy 1",
            updatedAt: "2026-12-26T10:00:00.000Z"
        )
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-26T10:00:00.000Z", sessions: [finished]))
        XCTAssertEqual(store.finishedCount, 1)
        let baselineResolves = resolver.resolveCount

        // Over 450 ms with 50 ms base interval:
        // - Without backoff: ~9 reloads
        // - With 1x (50ms) -> 2x (100ms) -> 4x (200ms) backoff: ~3 reloads
        try await Task.sleep(for: .milliseconds(450))
        let noOpReloads = resolver.resolveCount - baselineResolves
        XCTAssertGreaterThanOrEqual(noOpReloads, 2, "Visit polling must still run under noisy WAL activity")
        XCTAssertLessThanOrEqual(noOpReloads, 5, "Visit polling must back off when WAL changes produce no board changes (got \(noOpReloads))")

        // Once a real visit timestamp arrives, the next wake clears unread state and stops hostVisitTask.
        resolver.setVisitDate(DeckSession.parseISO8601("2026-12-26T10:00:05.000Z"))
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            store.finishedCount == 0
        }
        XCTAssertTrue(store.attentionQueue.isEmpty)
    }

    // MARK: - 3. AgentMonitorRuntimeSync Bundled Node Symlink Deduplication

    func testAgentMonitorRuntimeSyncSymlinksBundledNodeAndUpgradesExistingDuplicateCopy() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-perf-sync-\(UUID().uuidString)", isDirectory: true)
        let source = sandbox.appendingPathComponent("AgentDeck.app/Contents/Resources/agent-monitor", isDirectory: true)
        let dest = sandbox.appendingPathComponent("Support/agent-monitor", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let fm = FileManager.default
        for rel in [
            "package.json",
            "bin/agent-monitor.js",
            "src/validators.cjs",
            "src/core.js",
            "src/harnesses.json",
            "src/setup/index.js",
            "agentdeck-monitor-host.mjs",
            "node_modules/yaml/package.json"
        ] {
            let url = source.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("ok\n".utf8).write(to: url)
        }
        let sourceNode = source.appendingPathComponent("runtime/bin/node")
        try fm.createDirectory(at: sourceNode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho v24.1.0\n".utf8).write(to: sourceNode)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sourceNode.path)

        // Guardrails for ephemeral mount / Gatekeeper translocation paths
        XCTAssertTrue(AgentMonitorRuntimeSync.shouldSymlinkBundledNode(sourceNodePath: "/Applications/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node"))
        XCTAssertFalse(AgentMonitorRuntimeSync.shouldSymlinkBundledNode(sourceNodePath: "/Volumes/AgentDeck/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node"))
        XCTAssertFalse(AgentMonitorRuntimeSync.shouldSymlinkBundledNode(sourceNodePath: "/private/var/folders/xx/AppTranslocation/1234/d/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node"))

        let sync = AgentMonitorRuntimeSync(sourceDirectory: source, destinationDirectory: dest)
        let first = try sync.syncIfNeeded()
        XCTAssertTrue(first.didCopyFiles)

        let destNode = dest.appendingPathComponent("runtime/bin/node")
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: destNode.path)
        XCTAssertEqual(
            URL(fileURLWithPath: linkTarget).resolvingSymlinksInPath().standardizedFileURL.path,
            sourceNode.resolvingSymlinksInPath().standardizedFileURL.path
        )
        XCTAssertTrue(fm.isExecutableFile(atPath: destNode.path))

        // Second sync hits cache without recopying
        let second = try sync.syncIfNeeded()
        XCTAssertFalse(second.didCopyFiles)

        // Simulate an older v0.3.0 install where destination runtime/bin/node is a duplicated regular file:
        // syncIfNeeded must automatically detect and replace it with a symlink.
        try fm.removeItem(at: destNode)
        try fm.copyItem(at: sourceNode, to: destNode)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: destNode.path))

        let upgraded = try sync.syncIfNeeded()
        XCTAssertTrue(upgraded.didCopyFiles, "Existing duplicated regular-file node binary must be upgraded to a symlink")
        XCTAssertEqual(
            URL(fileURLWithPath: try fm.destinationOfSymbolicLink(atPath: destNode.path)).resolvingSymlinksInPath().standardizedFileURL.path,
            sourceNode.resolvingSymlinksInPath().standardizedFileURL.path
        )
    }
}
