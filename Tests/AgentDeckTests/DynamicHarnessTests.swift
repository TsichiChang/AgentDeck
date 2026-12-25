@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Foundation
import SQLite3
import XCTest

@MainActor
final class DynamicHarnessTests: XCTestCase {
    private func sample(_ slug: String) throws -> MonitorSessionAggregate? {
        let session = TestSupport.aggregate(
            id: "codex:collision", harness: .codex, state: .waitingInput,
            reason: "user_question", cwd: "/tmp/shared", title: "Review"
        )
        let snapshot = MonitorSnapshot(capturedAt: session.updatedAt, sessions: [session])
        let data = try JSONEncoder().encode(snapshot)
        let line = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "codex", with: slug)
        return try MonitorSnapshot.decodeNDJSONLine(line)?.sessions.first
    }

    func testUnregisteredHarnessRetainsIdentityAndAppearsInFiltersAndAttentionQueue() throws {
        let row = try XCTUnwrap(sample("future-agent_2"))
        XCTAssertEqual(row.harness.rawValue, "future-agent_2")
        XCTAssertEqual(row.harness.displayName, "future-agent_2")
        XCTAssertEqual(row.nativeSessionID, "collision")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(row.harness), as: UTF8.self), "\"future-agent_2\"")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil)
        store.ingestSnapshot(.init(capturedAt: row.updatedAt, sessions: [row, try XCTUnwrap(sample("claude"))]))
        XCTAssertEqual(Set(store.dashboardSurface.activeHarnesses.map(\.rawValue)), ["future-agent_2", "claude"])
        store.harnessFilter = row.harness
        XCTAssertEqual(store.dashboardSurface.harnessFilter, row.harness)
        XCTAssertEqual(store.dashboardSurface.attentionItems.map(\.session.id), [row.sessionId])
        store.ingestSnapshot(.init(capturedAt: row.updatedAt, sessions: [try XCTUnwrap(sample("claude"))]))
        XCTAssertNil(store.harnessFilter)
        XCTAssertNil(store.dashboardSurface.harnessFilter)
        XCTAssertEqual(store.selection?.harness, .claude)
        for invalid in ["", "../foo", "Bad", "two words", "1foo", String(repeating: "a", count: 33)] {
            XCTAssertNil(try sample(invalid))
        }
    }

    func testHarnessSwitchSelectsVisibleSessionWithoutReadingResults() throws {
        let web = TestSupport.aggregate(
            id: "dsh:shared", harness: try XCTUnwrap(DeckHarness(rawValue: "dsh")),
            state: .finished, reason: "turn_completed", cwd: "/tmp/web", title: "Web"
        )
        let desktop = TestSupport.aggregate(
            id: "dsh-desktop:shared", harness: try XCTUnwrap(DeckHarness(rawValue: "dsh-desktop")),
            state: .error, reason: "agent_error", cwd: "/tmp/desktop", title: "Desktop"
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil)
        let snapshot = MonitorSnapshot(capturedAt: web.updatedAt, sessions: [web, desktop])
        store.ingestSnapshot(snapshot)
        for row in [web, desktop, web] {
            store.harnessFilter = row.harness
            XCTAssertEqual(store.visible.map(\.id), [row.sessionId])
            XCTAssertEqual(store.selection?.id, row.sessionId)
            XCTAssertEqual(store.selectedID, store.dashboardSurface.items.first?.id)
            XCTAssertEqual(store.dashboardSurface.selectedSessionID, row.sessionId)
            XCTAssertEqual(store.attentionQueue.map(\.id), [desktop.sessionId, web.sessionId])
        }

        store.harnessFilter = nil
        XCTAssertEqual(store.selection?.id, web.sessionId)
        store.filter = try XCTUnwrap(store.selection?.project.id)
        store.harnessFilter = desktop.harness
        XCTAssertTrue(store.dashboardSurface.items.isEmpty)
        XCTAssertNil(store.selection)
        XCTAssertNil(store.selectedID)
        XCTAssertNil(store.dashboardSurface.selectedSessionID)
        store.filter = nil
        XCTAssertEqual(store.selection?.id, desktop.sessionId)
        XCTAssertEqual(store.attentionQueue.count, 2)
    }

    func testSnapshotKeepsSelectionWithinHarnessWhenSessionDisappears() throws {
        let desktop = try XCTUnwrap(sample("dsh-desktop"))
        let web = try XCTUnwrap(sample("dsh"))
        let other = TestSupport.aggregate(
            id: "dsh:other", harness: web.harness, state: .idle, cwd: "/tmp/shared", title: "Other"
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil)
        store.ingestSnapshot(.init(capturedAt: web.updatedAt, sessions: [web, desktop, other]))
        store.selectSession(web.sessionId)
        store.harnessFilter = web.harness
        store.ingestSnapshot(.init(capturedAt: web.updatedAt, sessions: [desktop, other]))
        XCTAssertEqual(store.selection?.id, other.sessionId)
        XCTAssertEqual(store.harnessFilter, web.harness)
        XCTAssertEqual(store.dashboardSurface.harnessFilter, web.harness)
        store.selectSession(desktop.sessionId)
        XCTAssertNil(store.harnessFilter)
        XCTAssertNil(store.dashboardSurface.harnessFilter)
        XCTAssertEqual(store.selection?.id, desktop.sessionId)
    }

    func testPluginCommandUsesSyncedPatchWithQuotedPath() throws {
        let plugin = try XCTUnwrap(HarnessDefinition.catalog.first { $0.id.rawValue == "dsh" })
        XCTAssertEqual(plugin.launchCommand(runtime: "/Users/O'Brien/Application Support/runtime"),
                       #"dsh web --patch '/Users/O'\''Brien/Application Support/runtime/src/adapters/dsh.patch.yml'"#)
        let root = AgentMonitorRuntimeSync.defaultBundledRuntimeDirectory()
        for definition in HarnessDefinition.catalog {
            guard let file = definition.launch?.last else { continue }
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path))
        }
    }

    func testOnlyTheProcessSessionCanMatchADriverlessThreadWithTheSameID() throws {
        let dsh = try XCTUnwrap(sample("dsh"))
        let codex = try XCTUnwrap(sample("codex"))
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try Self.createDriverlessCollisionT3DB(in: sandbox)
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: sandbox.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: HostResolver(t3Host: t3Host)
        )
        store.ingestSnapshot(.init(capturedAt: dsh.updatedAt, sessions: [dsh, codex]))
        let plugin = try XCTUnwrap(store.sessions.first { $0.id == dsh.sessionId })
        let thread = try XCTUnwrap(store.sessions.first { $0.id == codex.sessionId })
        XCTAssertEqual(plugin.host.kind, .observer)
        XCTAssertFalse(store.canSendHostAction(to: plugin))
        XCTAssertFalse(plugin.hasPersistentHostEntry)
        XCTAssertEqual(thread.host.t3ThreadId, "native-thread")
        XCTAssertEqual(store.attentionQueue.count, 2)
    }

    func testPluginSessionsBypassT3AndWorkspaceInferenceEvenWithSameNativeID() throws {
        let dsh = try XCTUnwrap(sample("dsh"))
        let desktop = try XCTUnwrap(sample("dsh-desktop"))
        let unknown = try XCTUnwrap(sample("another"))
        XCTAssertEqual(dsh.harness.shortLabel, "DSH Web")
        XCTAssertEqual(desktop.harness.shortLabel, "DSH Desktop")
        XCTAssertEqual(desktop.nativeSessionID, dsh.nativeSessionID)
        XCTAssertNotEqual(desktop.sessionId, dsh.sessionId)
        XCTAssertNil(desktop.harness.definition?.launch)
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try Self.createDriverlessCollisionT3DB(in: sandbox)
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: sandbox.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let resolver = HostResolver(t3Host: t3Host, workspaceHostProbe: UnexpectedWorkspace())
        let snapshot = MonitorSnapshot(capturedAt: dsh.updatedAt, sessions: [dsh, desktop, unknown])
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.attentionQueue.count, 3)
        for row in [dsh, desktop] {
            store.harnessFilter = row.harness
            XCTAssertEqual(store.dashboardSurface.attentionItems.map(\.session.id), [row.sessionId])
        }
        for enabled in [true, false] {
            let result = resolver.resolveHosts(for: snapshot, t3Enabled: enabled)
            XCTAssertTrue(result.persistentHostSessionIDs.isEmpty)
            for row in snapshot.sessions {
                let host = try XCTUnwrap(result.hostsBySessionID[row.sessionId])
                XCTAssertFalse(host.supportsJump)
                XCTAssertFalse(host.supportsHostActions)
                XCTAssertNil(host.t3ThreadId)
            }
        }
        XCTAssertEqual(t3Host.databaseOpenCount, 0, "Unrelated observer sessions must not open T3 statev2.sqlite")
    }

    func testRuntimeInjectedCatalogOverlaysAgentDeckHostMetadataAndSupportsDynamicHarnesses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let json = """
        [
          { "id": "claude", "displayName": "Claude Code", "shortLabel": "Claude", "setup": true, "scan": true },
          { "id": "codex", "displayName": "Codex", "setup": true, "scan": true },
          { "id": "pi", "displayName": "Pi", "setup": true },
          { "id": "future-plugin", "displayName": "Future Plugin", "shortLabel": "Future", "setup": true, "setupHint": "Reload to activate", "launch": ["future", "--patch", "src/adapters/future.yml"] }
        ]
        """
        try Data(json.utf8).write(to: srcDir.appendingPathComponent("harnesses.json"))

        let catalog = HarnessCatalog.load(fromRuntimeDirectory: root)
        let claude = try XCTUnwrap(catalog[.claude])
        XCTAssertTrue(claude.processHost)
        XCTAssertEqual(claude.nativeIDRule, .firstSegment)
        XCTAssertEqual(claude.driverAliases, ["claudeagent"])
        XCTAssertNil(claude.desktopHost)

        let codex = try XCTUnwrap(catalog[.codex])
        XCTAssertTrue(codex.processHost)
        XCTAssertEqual(codex.desktopHost, .codexDesktop)

        let pi = try XCTUnwrap(catalog[.pi])
        XCTAssertTrue(pi.processHost)
        XCTAssertEqual(pi.nativeIDRule, .omitPID)

        let dynamicID = try XCTUnwrap(DeckHarness(rawValue: "future-plugin"))
        let dynamicDef = try XCTUnwrap(catalog[dynamicID])
        XCTAssertEqual(catalog.displayName(for: dynamicID), "Future Plugin")
        XCTAssertEqual(catalog.shortLabel(for: dynamicID), "Future")
        XCTAssertEqual(dynamicDef.setupHint, "Reload to activate")
        XCTAssertFalse(dynamicDef.processHost, "Unknown dynamic harnesses must default to observer-only")
        XCTAssertEqual(dynamicDef.nativeIDRule, .fullRemainder)
        XCTAssertEqual(dynamicDef.driverAliases, [])
        XCTAssertNil(dynamicDef.desktopHost)
        XCTAssertEqual(
            dynamicDef.launchCommand(runtime: "/opt/runtime"),
            "future --patch /opt/runtime/src/adapters/future.yml"
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("Future Plugin", catalog: catalog).contains { $0.id == "harness-onboarding" }
        )
    }
    private static func createDriverlessCollisionT3DB(in userdataDir: URL) throws {
        try "local\n".write(to: userdataDir.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            XCTFail("Failed to create temp T3 DB")
            return
        }
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE projection_projects (
            project_id TEXT PRIMARY KEY,
            workspace_root TEXT,
            updated_at TEXT,
            archived_at TEXT,
            deleted_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT PRIMARY KEY,
            project_id TEXT,
            title TEXT,
            payload_json TEXT,
            archived_at TEXT,
            deleted_at TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            thread_id TEXT,
            provider_session_id TEXT,
            driver TEXT,
            payload_json TEXT,
            updated_at TEXT,
            last_run_ordinal INTEGER
        );
        INSERT INTO orchestration_v2_projection_threads VALUES
            ('native-thread', NULL, 'Driverless Match', '{}', NULL, NULL);
        INSERT INTO orchestration_v2_projection_provider_threads VALUES
            ('native-thread', 'collision', NULL, '{}', '2026-12-21T07:00:00Z', 1);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }
}

private struct UnexpectedWorkspace: WorkspaceHostProbing {
    func resolveHost(forWorkspacePath path: String) -> DeckHost? {
        XCTFail("Do not route a server session to its launcher")
        return .vscode(workspacePath: path)
    }
}
