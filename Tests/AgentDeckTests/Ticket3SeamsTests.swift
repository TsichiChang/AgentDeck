import AgentDeckCore
import Foundation
import XCTest

final class Ticket3SeamsTests: XCTestCase {
    // MARK: - Seam 1: MonitorSnapshot NDJSON Decoding, Native Session Identity & Lifecycle Filtering

    func testMonitorSnapshotDecodesAllFourHarnessesExtractsNativeIDsAndFiltersEndedTerminalSessions() throws {
        let ndjsonLine = """
        {"schema_version":"1.0","captured_at":"2026-12-21T05:10:00.000Z","sessions":[
          {
            "session_id":"claude:sess-alpha-01",
            "harness":"claude",
            "root_instance_id":"claude:sess-alpha-01",
            "group_id":null,
            "aggregated_state":"finished",
            "root_state":"finished",
            "root_reason":"turn_completed",
            "has_degraded_nodes":false,
            "counts_by_state":{"idle":0,"working":0,"waiting_input":0,"finished":1,"error":0,"stale":0},
            "attention_instances":[],
            "archived":false,
            "updated_at":"2026-12-21T05:09:50.000Z",
            "eviction_scheduled_at":null,
            "instances":[{
              "instance_id":"claude:sess-alpha-01",
              "session_id":"claude:sess-alpha-01",
              "harness":"claude",
              "primary_state":"finished",
              "reason":"turn_completed",
              "lifecycle":"alive",
              "state_since":"2026-12-21T05:09:50.000Z",
              "last_seen_at":"2026-12-21T05:09:55.000Z",
              "turn_generation":2,
              "pending_blockers":[],
              "background_task_count":0,
              "background_tasks":[],
              "confidence":"authoritative",
              "blind_spots":[],
              "participation":"participant",
              "parent_instance_id":null,
              "group_id":null,
              "parent_lost":false,
              "process":{"pid":41002,"started_at":"2026-12-21T04:00:00.000Z","shared":false},
              "metadata":{"cwd":"/Users/test/Repos/Alpha","title":"Implement feature alpha","model":"claude-opus-4-6"}
            }]
          },
          {
            "session_id":"codex:thr-ended-term",
            "harness":"codex",
            "root_instance_id":"codex:thr-ended-term",
            "group_id":null,
            "aggregated_state":"finished",
            "root_state":"finished",
            "root_reason":"exited",
            "has_degraded_nodes":false,
            "counts_by_state":{"idle":0,"working":0,"waiting_input":0,"finished":1,"error":0,"stale":0},
            "attention_instances":[],
            "archived":false,
            "updated_at":"2026-12-21T05:08:00.000Z",
            "eviction_scheduled_at":"2026-12-21T05:23:00.000Z",
            "instances":[{
              "instance_id":"codex:thr-ended-term",
              "session_id":"codex:thr-ended-term",
              "harness":"codex",
              "primary_state":"finished",
              "reason":"exited",
              "lifecycle":"ended",
              "state_since":"2026-12-21T05:08:00.000Z",
              "last_seen_at":"2026-12-21T05:08:00.000Z",
              "turn_generation":1,
              "pending_blockers":[],
              "background_task_count":0,
              "background_tasks":[],
              "confidence":"authoritative",
              "blind_spots":[],
              "participation":"participant",
              "parent_instance_id":null,
              "group_id":null,
              "parent_lost":false,
              "process":null,
              "metadata":{"cwd":"/Users/test/Repos/Beta","title":"Terminal codex exited"}
            }]
          },
          {
            "session_id":"codex:thr-ended-t3-hosted",
            "harness":"codex",
            "root_instance_id":"codex:thr-ended-t3-hosted",
            "group_id":null,
            "aggregated_state":"error",
            "root_state":"error",
            "root_reason":"runtime_error",
            "has_degraded_nodes":true,
            "counts_by_state":{"idle":0,"working":0,"waiting_input":0,"finished":0,"error":1,"stale":0},
            "attention_instances":["codex:thr-ended-t3-hosted"],
            "archived":false,
            "updated_at":"2026-12-21T05:09:00.000Z",
            "eviction_scheduled_at":"2026-12-21T05:24:00.000Z",
            "instances":[{
              "instance_id":"codex:thr-ended-t3-hosted",
              "session_id":"codex:thr-ended-t3-hosted",
              "harness":"codex",
              "primary_state":"error",
              "reason":"runtime_error",
              "lifecycle":"ended",
              "state_since":"2026-12-21T05:09:00.000Z",
              "last_seen_at":"2026-12-21T05:09:00.000Z",
              "turn_generation":1,
              "pending_blockers":[],
              "background_task_count":0,
              "background_tasks":[],
              "confidence":"authoritative",
              "blind_spots":[],
              "participation":"participant",
              "parent_instance_id":null,
              "group_id":null,
              "parent_lost":false,
              "process":null,
              "metadata":{"cwd":"/Users/test/Repos/Beta","title":"T3 hosted codex failed"},
              "error_message":"Process crashed"
            }]
          },
          {
            "session_id":"pi:55120:pi-sess-77",
            "harness":"pi",
            "root_instance_id":"pi:55120:pi-sess-77",
            "group_id":null,
            "aggregated_state":"waiting_input",
            "root_state":"waiting_input",
            "root_reason":"permission_approval",
            "has_degraded_nodes":false,
            "counts_by_state":{"idle":0,"working":0,"waiting_input":1,"finished":0,"error":0,"stale":0},
            "attention_instances":["pi:55120:pi-sess-77"],
            "archived":false,
            "updated_at":"2026-12-21T05:09:59.000Z",
            "eviction_scheduled_at":null,
            "instances":[{
              "instance_id":"pi:55120:pi-sess-77",
              "session_id":"pi:55120:pi-sess-77",
              "harness":"pi",
              "primary_state":"waiting_input",
              "reason":"permission_approval",
              "lifecycle":"alive",
              "state_since":"2026-12-21T05:09:59.000Z",
              "last_seen_at":"2026-12-21T05:09:59.000Z",
              "turn_generation":4,
              "pending_blockers":[{"blocker_id":"blk-1","kind":"permission_approval","summary":"Approve bash rm","tool_name":"bash"}],
              "background_task_count":0,
              "background_tasks":[],
              "confidence":"authoritative",
              "blind_spots":[],
              "participation":"participant",
              "parent_instance_id":null,
              "group_id":null,
              "parent_lost":false,
              "process":{"pid":55120,"started_at":"2026-12-21T05:00:00.000Z"},
              "metadata":{"cwd":"/Users/test/Repos/Gamma/sub","workspace_root":"/Users/test/Repos/Gamma","title":"Pi refactor"}
            }]
          },
          {
            "session_id":"agy:conv-archived-99",
            "harness":"agy",
            "root_instance_id":"agy:conv-archived-99",
            "group_id":null,
            "aggregated_state":"finished",
            "root_state":"finished",
            "root_reason":"exited",
            "has_degraded_nodes":false,
            "counts_by_state":{"idle":0,"working":0,"waiting_input":0,"finished":1,"error":0,"stale":0},
            "attention_instances":[],
            "archived":true,
            "updated_at":"2026-12-21T04:00:00.000Z",
            "eviction_scheduled_at":"2026-12-21T04:15:00.000Z",
            "instances":[{
              "instance_id":"agy:conv-archived-99",
              "session_id":"agy:conv-archived-99",
              "harness":"agy",
              "primary_state":"finished",
              "reason":"exited",
              "lifecycle":"ended",
              "state_since":"2026-12-21T04:00:00.000Z",
              "last_seen_at":"2026-12-21T04:00:00.000Z",
              "turn_generation":1,
              "pending_blockers":[],
              "background_task_count":0,
              "background_tasks":[],
              "confidence":"authoritative",
              "blind_spots":[],
              "participation":"participant",
              "parent_instance_id":null,
              "group_id":null,
              "parent_lost":false,
              "process":null,
              "metadata":{"workspace_root":"/Users/test/Repos/Delta"}
            }]
          }
        ]}
        """.replacingOccurrences(of: "\n", with: "")

        let snapshot = try XCTUnwrap(MonitorSnapshot.decodeNDJSONLine(ndjsonLine))
        XCTAssertEqual(snapshot.schemaVersion, "1.0")
        XCTAssertEqual(snapshot.sessions.count, 5)
        XCTAssertNil(try MonitorSnapshot.decodeNDJSONLine("   \r\n"))

        XCTAssertEqual(
            MonitorSessionProjector.extractNativeSessionID(from: "claude:sess-alpha-01", harness: .claude),
            "sess-alpha-01"
        )
        XCTAssertEqual(
            MonitorSessionProjector.extractNativeSessionID(from: "codex:thr-ended-term", harness: .codex),
            "thr-ended-term"
        )
        XCTAssertEqual(
            MonitorSessionProjector.extractNativeSessionID(from: "agy:conv-archived-99", harness: .agy),
            "conv-archived-99"
        )
        XCTAssertEqual(
            MonitorSessionProjector.extractNativeSessionID(from: "pi:55120:pi-sess-77", harness: .pi),
            "pi-sess-77"
        )
        XCTAssertEqual(
            MonitorSessionProjector.extractNativeSessionID(from: "group:claude:team-lead-1", harness: .claude),
            "team-lead-1"
        )

        // Ended pure-terminal session ("codex:thr-ended-term", archived == false during 15m window)
        // and archived session ("agy:conv-archived-99") MUST be excluded, while alive turn_completed
        // ("claude:sess-alpha-01"), ended persistent-host ("codex:thr-ended-t3-hosted"), and alive pi
        // ("pi:55120:pi-sess-77") MUST be retained.
        let active = MonitorSessionProjector.filterActiveAggregates(
            from: snapshot,
            persistentHostSessionIDs: ["codex:thr-ended-t3-hosted"]
        )
        XCTAssertEqual(
            active.map(\.sessionId),
            ["claude:sess-alpha-01", "codex:thr-ended-t3-hosted", "pi:55120:pi-sess-77"]
        )
    }

    // MARK: - Seam 2: Canonical 6-State DeckStore Stream, Ordered Attention Queue & Seen-State Clearing

    @MainActor
    func testDeckStoreConsumesMonitorStreamOrdersAttentionQueueClearsSeenWatermarksAndRecoversFromDisconnect() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t3-seam2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeStream = ControlledMonitorStream()
        let prefs = PreferenceStore(url: tempDir.appendingPathComponent("preferences.json"))
        let store = DeckStore(monitor: fakeStream, persistence: prefs, defaultProject: nil)
        store.startMonitoring()
        defer { store.stopMonitoring() }

        let initialSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T06:00:00.000Z",
            sessions: [
                Self.singleInstanceAggregate(
                    id: "claude:work-1", harness: .claude, state: .working, reason: "running",
                    lifecycle: .alive, cwd: "/tmp/repo-a", title: "Working task",
                    stateSince: "2026-12-21T05:55:00.000Z", updatedAt: "2026-12-21T05:59:59.000Z", turnGeneration: 1
                ),
                Self.singleInstanceAggregate(
                    id: "agy:fin-1", harness: .agy, state: .finished, reason: "turn_completed",
                    lifecycle: .alive, cwd: "/tmp/repo-b", title: "Finished turn awaiting review",
                    stateSince: "2026-12-21T05:58:00.000Z", updatedAt: "2026-12-21T05:59:50.000Z", turnGeneration: 2
                ),
                Self.singleInstanceAggregate(
                    id: "codex:err-1", harness: .codex, state: .error, reason: "api_error",
                    lifecycle: .alive, cwd: "/tmp/repo-c", title: "Rate limit failed",
                    stateSince: "2026-12-21T05:57:00.000Z", updatedAt: "2026-12-21T05:59:40.000Z", turnGeneration: 3,
                    errorMessage: "429 rateLimitExceeded"
                ),
                Self.singleInstanceAggregate(
                    id: "pi:8812:wait-1", harness: .pi, state: .waitingInput, reason: "permission_approval",
                    lifecycle: .alive, cwd: "/tmp/repo-d", title: "Needs bash approval",
                    stateSince: "2026-12-21T05:56:00.000Z", updatedAt: "2026-12-21T05:59:30.000Z", turnGeneration: 1,
                    blockers: [MonitorPendingBlocker(blockerId: "b1", kind: "permission_approval", summary: "Run deploy.sh")]
                ),
                Self.singleInstanceAggregate(
                    id: "claude:idle-1", harness: .claude, state: .idle, reason: "initialized",
                    lifecycle: .alive, cwd: "/tmp/repo-a", title: "Idle prompt",
                    stateSince: "2026-12-21T05:50:00.000Z", updatedAt: "2026-12-21T05:50:00.000Z", turnGeneration: 0
                ),
                Self.singleInstanceAggregate(
                    id: "codex:stale-1", harness: .codex, state: .stale, reason: "heartbeat_timeout",
                    lifecycle: .alive, cwd: "/tmp/repo-c", title: "Stale poller",
                    stateSince: "2026-12-21T05:52:00.000Z", updatedAt: "2026-12-21T05:52:00.000Z", turnGeneration: 1
                ),
                Self.singleInstanceAggregate(
                    id: "claude:ended-term-1", harness: .claude, state: .finished, reason: "exited",
                    lifecycle: .ended, cwd: "/tmp/repo-a", title: "Closed terminal",
                    stateSince: "2026-12-21T05:59:58.000Z", updatedAt: "2026-12-21T05:59:58.000Z", turnGeneration: 1
                )
            ]
        )

        fakeStream.emit(.connected)
        fakeStream.emit(.snapshot(initialSnapshot))
        await Self.waitUntil { store.sessions.count == 6 }

        // 1. Ended pure-terminal session is excluded; all 6 canonical live states are preserved
        XCTAssertTrue(store.isMonitorConnected)
        XCTAssertFalse(store.sessions.contains { $0.id == "claude:ended-term-1" })
        let piSession = try XCTUnwrap(store.sessions.first { $0.id == "pi:8812:wait-1" })
        XCTAssertEqual(piSession.nativeSessionId, "wait-1")
        XCTAssertEqual(piSession.summary, "Run deploy.sh")

        // 2. Attention Queue strictly orders: waiting_input > unseen error > unseen finished
        //    (background ingestion must NOT auto-acknowledge any session!)
        XCTAssertEqual(
            store.attentionQueue.map(\.id),
            ["pi:8812:wait-1", "codex:err-1", "agy:fin-1"]
        )

        // 3. Viewing/acknowledging error & finished clears their unseen flags (and MADE90 red error trigger),
        //    while viewing waiting_input keeps it in Attention Queue until its blocker resolves!
        var ambient = Made90AmbientEngine()
        ambient.observe(sessions: store.sessions, now: 1.0)
        XCTAssertEqual(ambient.activeState(at: 1.0, config: .standard), .error)

        store.acknowledgeSession("pi:8812:wait-1")
        XCTAssertEqual(
            store.attentionQueue.map(\.id),
            ["pi:8812:wait-1", "codex:err-1", "agy:fin-1"],
            "waiting_input remains in Attention Queue until agent-monitor reports blocker resolved"
        )

        store.acknowledgeSession("codex:err-1")
        XCTAssertEqual(store.attentionQueue.map(\.id), ["pi:8812:wait-1", "agy:fin-1"])
        ambient.observe(sessions: store.sessions, now: 1.5)
        XCTAssertEqual(
            ambient.activeState(at: 1.5, config: .standard),
            .waitingInput,
            "Acknowledging unseen error clears red ambient priority immediately"
        )

        store.selectSession("agy:fin-1", acknowledge: true)
        XCTAssertEqual(store.attentionQueue.map(\.id), ["pi:8812:wait-1"])

        // 4. Subsequent heartbeat snapshot with unchanged (state, stateSince, turnGeneration) preserves seen watermarks,
        //    while a new failure turn on codex:err-1 re-surfaces in Attention Queue!
        let nextTurnSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T06:02:00.000Z",
            sessions: [
                Self.singleInstanceAggregate(
                    id: "agy:fin-1", harness: .agy, state: .finished, reason: "turn_completed",
                    lifecycle: .alive, cwd: "/tmp/repo-b", title: "Finished turn awaiting review",
                    stateSince: "2026-12-21T05:58:00.000Z", updatedAt: "2026-12-21T06:01:50.000Z", turnGeneration: 2
                ),
                Self.singleInstanceAggregate(
                    id: "codex:err-1", harness: .codex, state: .error, reason: "runtime_error",
                    lifecycle: .alive, cwd: "/tmp/repo-c", title: "Rate limit failed",
                    stateSince: "2026-12-21T06:01:55.000Z", updatedAt: "2026-12-21T06:01:55.000Z", turnGeneration: 4,
                    errorMessage: "New failure in turn 4"
                )
            ]
        )
        fakeStream.emit(.disconnected(reason: "agent-monitor stream dropped"))
        await Self.waitUntil { !store.isMonitorConnected }
        XCTAssertEqual(store.errors, ["agent-monitor stream dropped"])

        fakeStream.emit(.connected)
        fakeStream.emit(.snapshot(nextTurnSnapshot))
        await Self.waitUntil { store.isMonitorConnected && store.sessions.count == 2 }
        XCTAssertTrue(store.errors.isEmpty)
        XCTAssertEqual(
            store.attentionQueue.map(\.id),
            ["codex:err-1"],
            "Unchanged agy:fin-1 stays acknowledged across reconnect, while new turn-4 error re-enters Attention Queue"
        )

        // A replacement stream can resume directly with an identical snapshot.
        fakeStream.emit(.disconnected(reason: "reconnecting"))
        await Self.waitUntil { !store.surfaceSnapshot.isMonitorConnected }
        fakeStream.emit(.snapshot(nextTurnSnapshot))
        await Self.waitUntil { store.isMonitorConnected }
        XCTAssertTrue(store.surfaceSnapshot.isMonitorConnected)
        XCTAssertTrue(store.surfaceSnapshot.monitorErrors.isEmpty)
        XCTAssertTrue(store.dashboardSurface.snapshot.isMonitorConnected)
    }

    // MARK: - Seam 3: Cross-Harness Notification Deduplication (SessionStateEngine)

    func testSessionTransitionsEstablishesSilentBaselineDeduplicatesStaleOscillationAndSuppressesExitedSpam() {
        let project = DeckProject(path: "/tmp/repo")
        var engine = SessionStateEngine()

        func ingest(
            _ aggregates: [MonitorSessionAggregate],
            hosts: ResolvedSnapshotHosts = .init()
        ) -> [DeckSession] {
            engine.ingest(
                snapshot: MonitorSnapshot(capturedAt: "2026-12-21T06:00:00.000Z", sessions: aggregates),
                hosts: hosts,
                projects: [project]
            ).transitionedSessions
        }

        let working = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .working, reason: "running",
            lifecycle: .alive, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:55:00.000Z", updatedAt: "2026-12-21T05:55:00.000Z", turnGeneration: 1
        )
        let waiting = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .waitingInput, reason: "permission_approval",
            lifecycle: .alive, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:56:00.000Z", updatedAt: "2026-12-21T05:56:00.000Z", turnGeneration: 1
        )
        let stale = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .stale, reason: "heartbeat_timeout",
            lifecycle: .alive, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:56:30.000Z", updatedAt: "2026-12-21T05:56:30.000Z", turnGeneration: 1
        )
        let turnDone = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .finished, reason: "turn_completed",
            lifecycle: .alive, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:57:00.000Z", updatedAt: "2026-12-21T05:57:00.000Z", turnGeneration: 1
        )
        var completionReadDone = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .finished, reason: "turn_completed",
            lifecycle: .alive, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:58:00.000Z", updatedAt: "2026-12-21T05:58:00.000Z", turnGeneration: 2
        )
        completionReadDone.instances[0].metadata.completionRead = true
        let exited = Self.singleInstanceAggregate(
            id: "claude:s1", harness: .claude, state: .finished, reason: "exited",
            lifecycle: .ended, cwd: project.path, title: "S1",
            stateSince: "2026-12-21T05:59:00.000Z", updatedAt: "2026-12-21T05:59:00.000Z", turnGeneration: 3
        )
        let s2Working = Self.singleInstanceAggregate(
            id: "claude:s2", harness: .claude, state: .working, reason: "running",
            lifecycle: .alive, cwd: project.path, title: "S2",
            stateSince: "2026-12-21T05:55:00.000Z", updatedAt: "2026-12-21T05:55:00.000Z", turnGeneration: 1
        )
        let crashed = Self.singleInstanceAggregate(
            id: "claude:s2", harness: .claude, state: .error, reason: "runtime_error",
            lifecycle: .alive, cwd: project.path, title: "S2",
            stateSince: "2026-12-21T05:59:30.000Z", updatedAt: "2026-12-21T05:59:30.000Z", turnGeneration: 1
        )

        // 1. Cold-start baseline never fires notifications
        XCTAssertTrue(ingest([working, s2Working]).isEmpty)

        // 2. Verified transition working -> waiting_input fires once
        XCTAssertEqual(ingest([waiting, s2Working]).map(\.id), ["claude:s1"])
        XCTAssertTrue(ingest([waiting, s2Working]).isEmpty)

        // 3. Flicker waiting_input -> stale -> waiting_input must NOT repeat notification
        XCTAssertTrue(ingest([stale, s2Working]).isEmpty)
        XCTAssertTrue(ingest([waiting, s2Working]).isEmpty)

        // 4. Live turn completion (working -> finished / turn_completed) fires once
        XCTAssertTrue(ingest([working, s2Working]).isEmpty)
        XCTAssertEqual(ingest([turnDone, s2Working]).map(\.state), [.finished])
        XCTAssertTrue(ingest([turnDone, s2Working]).isEmpty)

        // 5. Already-read completion (completionRead == true) NEVER fires a false notification
        XCTAssertTrue(ingest([working, s2Working]).isEmpty)
        XCTAssertTrue(ingest([completionReadDone, s2Working]).isEmpty)

        // 6. Normal terminal exit (working -> finished / exited) NEVER fires a false completion notification,
        //    even when retained by a persistent Host entry!
        XCTAssertTrue(ingest([working, s2Working]).isEmpty)
        XCTAssertTrue(ingest([exited, s2Working], hosts: ResolvedSnapshotHosts(persistentHostSessionIDs: ["claude:s1"])).isEmpty)

        // 7. Error transition (working -> error) fires once
        XCTAssertEqual(ingest([crashed]).map(\.id), ["claude:s2"])
        XCTAssertTrue(ingest([crashed]).isEmpty)
    }

    // MARK: - Seam 4: Node Resolution, Runtime Sync & Supervised Daemon Lifeline + Reconnect

    func testNodeRuntimeResolverPrefersNode24AndNeverPersistsEphemeralFnmMultishellPaths() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-node-seam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        func writeFakeNode(at url: URL, version: String) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let script = """
            #!/bin/sh
            if [ "$1" = "--version" ] || [ "$1" = "-v" ]; then
              printf '%s\\n' '\(version)'
              exit 0
            fi
            exit 0
            """
            try Data(script.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let node18 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v18.20.8/installation/bin/node")
        let node22 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v22.22.2/installation/bin/node")
        let node24 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v24.22.3/installation/bin/node")
        let ephemeralMultishellNode = fakeHome.appendingPathComponent(".local/state/fnm_multishells/99999_123456/bin/node")

        try writeFakeNode(at: node18, version: "v18.20.8")
        try writeFakeNode(at: node22, version: "v22.22.2")
        try writeFakeNode(at: node24, version: "v24.22.3")
        // Even if an actual binary (not a symlink) sits inside fnm_multishells and leads PATH, it must be rejected!
        try writeFakeNode(at: ephemeralMultishellNode, version: "v25.0.0")

        let resolved = try XCTUnwrap(
            NodeRuntimeResolver.resolve(
                homeDir: fakeHome.path,
                environment: ["PATH": ephemeralMultishellNode.deletingLastPathComponent().path],
                probeLoginShellPath: false
            )
        )
        XCTAssertFalse(resolved.executablePath.contains("fnm_multishells"))
        XCTAssertEqual(resolved.majorVersion, 24)
        XCTAssertEqual(
            URL(fileURLWithPath: resolved.executablePath).resolvingSymlinksInPath().path,
            node24.resolvingSymlinksInPath().path
        )
        XCTAssertFalse(resolved.requiresNoWarningsFlag)
    }

    @MainActor
    func testEmbeddedRuntimeSyncAndSupervisedDaemonStreamIngestAutoReconnectAndCleanTeardown() async throws {
        // Short /tmp path (< 104 bytes Darwin sun_path limit) with 0700 permissions for isolated UDS socket
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let sandbox = URL(fileURLWithPath: "/tmp/ad-s4-\(shortID)", isDirectory: true)
        let socketDir = sandbox.appendingPathComponent("sock", isDirectory: true)
        let syncedDir = sandbox.appendingPathComponent("app-support/agent-monitor", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: socketDir.path)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Sync bundled runtime into isolated Application Support directory idempotently
        let runtimeSync = AgentMonitorRuntimeSync(destinationDirectory: syncedDir)
        let firstSync = try runtimeSync.syncIfNeeded()
        XCTAssertTrue(firstSync.didCopyFiles)
        XCTAssertTrue(FileManager.default.fileExists(atPath: syncedDir.appendingPathComponent("src/validators.cjs").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: syncedDir.appendingPathComponent("node_modules/ajv/package.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: syncedDir.appendingPathComponent("agentdeck-monitor-host.mjs").path))

        let secondSync = try runtimeSync.syncIfNeeded()
        XCTAssertFalse(secondSync.didCopyFiles, "Unchanged stamp must be an instant no-op on subsequent launches")
        XCTAssertEqual(firstSync.stamp, secondSync.stamp)

        // 2. Start supervised single-process daemon against isolated socket (zero host CLI scanning)
        let socketPath = socketDir.appendingPathComponent("ingest.sock").path
        let realNode = try XCTUnwrap(NodeRuntimeResolver.resolve())
        let service = SupervisedAgentMonitorService(
            configuration: .init(
                runtimeSync: runtimeSync,
                homeDir: fakeHome.path,
                socketPath: socketPath,
                watchedHarnesses: [],
                initialRestartBackoff: .milliseconds(120),
                maxRestartBackoff: .milliseconds(400),
                nodeOverride: realNode,
                probeLoginShellPath: false
            )
        )

        let prefs = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(monitor: service, persistence: prefs, defaultProject: nil)
        store.startMonitoring()

        await Self.waitUntil(timeout: .seconds(4)) {
            store.isMonitorConnected && FileManager.default.fileExists(atPath: socketPath)
        }
        XCTAssertTrue(store.isMonitorConnected)
        let firstPID = try XCTUnwrap(service.currentChildPID())
        XCTAssertGreaterThan(firstPID, 0)

        // 3. Invoke the real synced `bin/agent-monitor.js hook claude` against the supervised socket!
        try Self.runRealClaudeHook(
            nodePath: realNode.executablePath,
            runtimeDir: syncedDir,
            socketPath: socketPath,
            payload: """
            {"hook_event_name":"UserPromptSubmit","session_id":"live-claude-1","cwd":"/tmp/live-proj","prompt":"Build feature"}
            """
        )
        await Self.waitUntil(timeout: .seconds(4)) {
            store.sessions.contains { $0.id == "claude:live-claude-1" && $0.state == .working }
        }
        XCTAssertEqual(store.sessions.first?.nativeSessionId, "live-claude-1")

        // 4. Simulate unexpected daemon crash (SIGKILL) and verify automatic restart + fresh ingestion
        _ = Darwin.kill(firstPID, SIGKILL)
        await Self.waitUntil(timeout: .seconds(5)) {
            if let nextPID = service.currentChildPID(), nextPID != firstPID, store.isMonitorConnected {
                return FileManager.default.fileExists(atPath: socketPath)
            }
            return false
        }
        let secondPID = try XCTUnwrap(service.currentChildPID())
        XCTAssertNotEqual(firstPID, secondPID)

        try Self.runRealClaudeHook(
            nodePath: realNode.executablePath,
            runtimeDir: syncedDir,
            socketPath: socketPath,
            payload: """
            {"hook_event_name":"PermissionRequest","session_id":"live-claude-2","cwd":"/tmp/live-proj","tool_name":"Bash"}
            """
        )
        await Self.waitUntil(timeout: .seconds(4)) {
            store.attentionQueue.map(\.id) == ["claude:live-claude-2"]
        }

        // 5. Synchronous applicationWillTerminate teardown kills child and unlinks ingest.sock with zero orphans
        store.stopMonitoring(synchronously: true)
        XCTAssertNil(service.currentChildPID())
        let childStillAlive = (Darwin.kill(secondPID, 0) == 0)
        XCTAssertFalse(childStillAlive, "Managed agent-monitor child process must exit cleanly on synchronous stop")
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath), "ingest.sock must be unlinked on clean shutdown")
    }

    private static func runRealClaudeHook(
        nodePath: String,
        runtimeDir: URL,
        socketPath: String,
        payload: String
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodePath)
        proc.arguments = [
            runtimeDir.appendingPathComponent("bin/agent-monitor.js").path,
            "hook",
            "claude"
        ]
        var env = ProcessInfo.processInfo.environment
        env["AGENT_MONITOR_SOCKET"] = socketPath
        env["AGENT_MONITOR_DISABLED"] = nil
        proc.environment = env
        let inPipe = Pipe()
        inPipe.fileHandleForWriting.write(Data(payload.utf8))
        try? inPipe.fileHandleForWriting.close()
        proc.standardInput = inPipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
    }

    // MARK: - Seam 5: Isolated 4-Harness Health Check, Preview, Backup, Setup, Uninstall & Settings Search

    @MainActor
    func testManagedHarnessSetupBridgeInspectsPreviewsBacksUpAppliesAndUninstallsInIsolatedTempHome() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t3-seam5-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let fakeBin = sandbox.appendingPathComponent("bin", isDirectory: true)
        let syncedDir = sandbox.appendingPathComponent("app-support/agent-monitor", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // Stub fake claude & codex binaries in fakeBin so executable detection is verified deterministically
        for cli in ["claude", "codex"] {
            let binURL = fakeBin.appendingPathComponent(cli)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
        }

        // Pre-populate an existing user ~/.claude/settings.json with custom theme + user PreToolUse hook
        // to prove automatic backup creation AND non-destructive merge/uninstall!
        let claudeDir = fakeHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let claudeSettingsURL = claudeDir.appendingPathComponent("settings.json")
        let originalClaudeJSON = """
        {
          "theme": "dark-daltonized",
          "hooks": {
            "PreToolUse": [
              {
                "matcher": "Bash",
                "hooks": [
                  {
                    "type": "command",
                    "command": "/usr/local/bin/my-custom-guard"
                  }
                ]
              }
            ]
          }
        }
        """
        try Data(originalClaudeJSON.utf8).write(to: claudeSettingsURL)

        let realNode = try XCTUnwrap(NodeRuntimeResolver.resolve())
        let setupService = AgentMonitorSetupService(
            configuration: .init(
                runtimeSync: AgentMonitorRuntimeSync(destinationDirectory: syncedDir),
                homeDir: fakeHome.path,
                isolateEnvironment: true,
                pathEnvOverride: fakeBin.path,
                nodeOverride: realNode,
                probeLoginShellPath: false
            )
        )

        // 1. Initial health inspection across all managed tools
        let dsh = try XCTUnwrap(DeckHarness(rawValue: "dsh"))
        let dshPatch = fakeHome.appendingPathComponent(".dsh/profiles/web/cordis.patch.yml")
        let desktop = try XCTUnwrap(DeckHarness(rawValue: "dsh-desktop"))
        let desktopPatch = fakeHome.appendingPathComponent(".dsh/profiles/desktop/cordis.patch.yml")
        let initialReport = try await setupService.inspect()
        XCTAssertEqual(initialReport.repo.status, "ready")
        XCTAssertEqual(initialReport.harnesses.map(\.harness), [.claude, .codex, .agy, .pi, dsh, desktop])
        XCTAssertEqual(initialReport.harnesses.first { $0.harness == desktop }?.usesCLI, false)
        XCTAssertTrue(initialReport.harnesses.allSatisfy { $0.status == .notInstalled })
        XCTAssertNotNil(initialReport.harnesses.first { $0.harness == .claude }?.executablePath)
        XCTAssertNotNil(initialReport.harnesses.first { $0.harness == .codex }?.executablePath)
        XCTAssertNil(initialReport.harnesses.first { $0.harness == .agy }?.executablePath)

        // 2. Dry-run change preview (zero filesystem writes before user confirms!)
        let setupPlan = try await setupService.planSetup()
        XCTAssertEqual(setupPlan.operation, "setup")
        XCTAssertTrue(setupPlan.hasChanges)
        XCTAssertTrue(setupPlan.needsBackup, "Updating existing ~/.claude/settings.json must require backup")
        XCTAssertTrue(setupPlan.backupDir.hasPrefix(fakeHome.appendingPathComponent(".agent-monitor/backups").path))
        let claudePlanned = try XCTUnwrap(setupPlan.files.first { $0.harness == .claude })
        XCTAssertEqual(claudePlanned.action, .update)
        XCTAssertTrue(claudePlanned.content?.contains(syncedDir.path) == true)
        XCTAssertFalse(claudePlanned.content?.contains("fnm_multishells") == true)
        // Confirm dry-run plan did NOT mutate ~/.claude/settings.json or create ~/.codex/hooks.json yet
        XCTAssertEqual(try String(contentsOf: claudeSettingsURL, encoding: .utf8), originalClaudeJSON)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".codex/hooks.json").path))

        // 3. One-click Setup via HarnessOnboardingController
        let controller = HarnessOnboardingController(service: setupService)
        await controller.refresh()
        XCTAssertEqual(controller.report?.harnesses.count, initialReport.harnesses.count)
        await controller.previewSetup(for: [dsh])
        XCTAssertEqual(controller.activePreviewPlan?.files.map(\.action), [.create])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dshPatch.path))
        await controller.confirmActivePreview()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.report?.harnesses.count, initialReport.harnesses.count)
        XCTAssertEqual(controller.installedCount, 1)
        let pluginConfig = try String(contentsOf: dshPatch, encoding: .utf8)
        XCTAssertTrue(pluginConfig.contains(syncedDir.appendingPathComponent("src/adapters/dsh.js").path))
        await controller.applySetup(for: [dsh])
        XCTAssertNil(controller.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: desktopPatch.path))
        await controller.previewSetup(for: [desktop])
        XCTAssertEqual(controller.activePreviewPlan?.files.map(\.path), [desktopPatch.path])
        await controller.confirmActivePreview()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.installedCount, 2)
        let desktopConfig = try String(contentsOf: desktopPatch, encoding: .utf8)
        XCTAssertTrue(desktopConfig.contains("src/adapters/dsh.js"))
        XCTAssertEqual(try String(contentsOf: dshPatch, encoding: .utf8), pluginConfig)
        await controller.applyUninstall(for: [dsh])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dshPatch.path))
        XCTAssertEqual(try String(contentsOf: desktopPatch, encoding: .utf8), desktopConfig)
        XCTAssertEqual(controller.report?.harnesses.first { $0.harness == desktop }?.status, .installed)
        await controller.applyUninstall(for: [desktop])
        XCTAssertFalse(FileManager.default.fileExists(atPath: desktopPatch.path))
        XCTAssertEqual(controller.installedCount, 0)

        await controller.previewSetup()
        XCTAssertNotNil(controller.activePreviewPlan)

        await controller.applySetup()
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.activePreviewPlan)
        let backupDir = try XCTUnwrap(controller.lastBackupDirectory)
        XCTAssertTrue(backupDir.hasPrefix(fakeHome.path))
        XCTAssertEqual(controller.lastBackups.count, 1)
        let backedUpClaude = try String(contentsOfFile: controller.lastBackups[0].backupPath, encoding: .utf8)
        XCTAssertEqual(backedUpClaude, originalClaudeJSON, "Backup must be a byte-for-byte copy of original user config")

        let postInstallReport = try XCTUnwrap(controller.report)
        XCTAssertTrue(postInstallReport.harnesses.allSatisfy { $0.status == .installed })
        let mergedClaudeText = try String(contentsOf: claudeSettingsURL, encoding: .utf8)
        XCTAssertTrue(mergedClaudeText.contains("\"dark-daltonized\""))
        XCTAssertTrue(mergedClaudeText.contains("/usr/local/bin/my-custom-guard"))

        // 4. Precision One-Click Uninstall removes managed hooks/extensions while preserving custom user settings
        await controller.previewUninstall()
        XCTAssertEqual(controller.activePreviewPlan?.operation, "uninstall")
        await controller.applyUninstall()
        XCTAssertNil(controller.errorMessage)
        let postUninstallReport = try XCTUnwrap(controller.report)
        XCTAssertTrue(postUninstallReport.harnesses.allSatisfy { $0.status == .notInstalled })
        XCTAssertFalse(FileManager.default.fileExists(atPath: dshPatch.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: desktopPatch.path))
        let restoredClaudeObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: claudeSettingsURL)) as? [String: Any]
        )
        XCTAssertEqual(restoredClaudeObj["theme"] as? String, "dark-daltonized")
        let restoredClaudeText = try String(contentsOf: claudeSettingsURL, encoding: .utf8)
        XCTAssertTrue(restoredClaudeText.contains("/usr/local/bin/my-custom-guard"))
        XCTAssertFalse(restoredClaudeText.contains("agent-monitor.js"))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fakeHome.appendingPathComponent(".pi/agent/extensions/agent-monitor.js").path)
        )

        // 5. Settings search index exposes onboarding and retires obsolete T3 polling interval
        for query in ["claude", "codex", "agy", "pi", "dsh", "harness"] {
            XCTAssertTrue(
                SettingsSearchIndex.search(query).contains { $0.pane == .harnesses },
                "SettingsSearchIndex must locate .harnesses pane for query '\(query)'"
            )
        }
        XCTAssertFalse(SettingsSearchIndex.all.contains { $0.id == "refresh-interval" })
    }

    // MARK: - Helpers

    private static func singleInstanceAggregate(
        id: String,
        harness: DeckHarness,
        state: DeckState,
        reason: String,
        lifecycle: MonitorLifecycle,
        cwd: String,
        title: String,
        stateSince: String,
        updatedAt: String,
        turnGeneration: Int,
        blockers: [MonitorPendingBlocker] = [],
        errorMessage: String? = nil
    ) -> MonitorSessionAggregate {
        let inst = MonitorInstanceState(
            instanceId: id,
            sessionId: id,
            harness: harness,
            primaryState: state,
            reason: reason,
            lifecycle: lifecycle,
            stateSince: stateSince,
            lastSeenAt: updatedAt,
            turnGeneration: turnGeneration,
            pendingBlockers: blockers,
            metadata: MonitorInstanceMetadata(cwd: cwd, title: title),
            errorMessage: errorMessage
        )
        return MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: state,
            rootState: state,
            rootReason: reason,
            updatedAt: updatedAt,
            instances: [inst]
        )
    }

    @MainActor
    static func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class ControlledMonitorStream: AgentMonitorStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<AgentMonitorStreamEvent>.Continuation?

    func events() -> AsyncStream<AgentMonitorStreamEvent> {
        AsyncStream { cont in
            lock.withLock { continuation = cont }
        }
    }

    func emit(_ event: AgentMonitorStreamEvent) {
        let cont = lock.withLock { continuation }
        cont?.yield(event)
    }

    func stop() {
        let cont: AsyncStream<AgentMonitorStreamEvent>.Continuation? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        cont?.finish()
    }

    func stopSynchronously(timeoutMilliseconds: Int) {
        stop()
    }
}
