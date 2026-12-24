@testable import AgentDeckCore
import Foundation
import XCTest

@MainActor
final class DynamicHarnessTests: XCTestCase {
    private func sample(_ slug: String) throws -> MonitorSessionAggregate? {
        let session = Ticket4SeamsTests.aggregate(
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
        store.dashboardSurface.selectedHarness = row.harness
        XCTAssertEqual(store.dashboardSurface.attentionItems.map(\.session.id), [row.sessionId])
        store.ingestSnapshot(.init(capturedAt: row.updatedAt, sessions: [try XCTUnwrap(sample("claude"))]))
        XCTAssertNil(store.dashboardSurface.selectedHarness)
        XCTAssertEqual(store.selection?.harness, .claude)
        for invalid in ["", "../foo", "Bad", "two words", "1foo", String(repeating: "a", count: 33)] {
            XCTAssertNil(try sample(invalid))
        }
    }

    func testHarnessSwitchSelectsVisibleSessionWithoutReadingResults() throws {
        let web = Ticket4SeamsTests.aggregate(
            id: "dsh:shared", harness: try XCTUnwrap(DeckHarness(rawValue: "dsh")),
            state: .finished, reason: "turn_completed", cwd: "/tmp/web", title: "Web"
        )
        let desktop = Ticket4SeamsTests.aggregate(
            id: "dsh-desktop:shared", harness: try XCTUnwrap(DeckHarness(rawValue: "dsh-desktop")),
            state: .error, reason: "agent_error", cwd: "/tmp/desktop", title: "Desktop"
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil)
        let snapshot = MonitorSnapshot(capturedAt: web.updatedAt, sessions: [web, desktop])
        store.ingestSnapshot(snapshot)
        for row in [web, desktop, web] {
            store.dashboardSurface.selectedHarness = row.harness
            XCTAssertEqual(store.visible.map(\.id), [row.sessionId])
            XCTAssertEqual(store.selection?.id, row.sessionId)
            XCTAssertEqual(store.selectedID, store.dashboardSurface.items.first?.id)
            XCTAssertEqual(store.attentionQueue.map(\.id), [desktop.sessionId, web.sessionId])
        }

        store.dashboardSurface.selectedHarness = nil
        XCTAssertEqual(store.selection?.id, web.sessionId)
        store.filter = try XCTUnwrap(store.selection?.project.id)
        store.dashboardSurface.selectedHarness = desktop.harness
        XCTAssertTrue(store.dashboardSurface.items.isEmpty)
        XCTAssertNil(store.selection)
        XCTAssertNil(store.selectedID)
        store.filter = nil
        XCTAssertEqual(store.selection?.id, desktop.sessionId)
        XCTAssertEqual(store.attentionQueue.count, 2)
    }

    func testSnapshotKeepsSelectionWithinHarnessWhenSessionDisappears() throws {
        let desktop = try XCTUnwrap(sample("dsh-desktop"))
        let web = try XCTUnwrap(sample("dsh"))
        let other = Ticket4SeamsTests.aggregate(
            id: "dsh:other", harness: web.harness, state: .idle, cwd: "/tmp/shared", title: "Other"
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil)
        store.ingestSnapshot(.init(capturedAt: web.updatedAt, sessions: [web, desktop, other]))
        store.selectSession(web.sessionId)
        store.dashboardSurface.selectedHarness = web.harness
        store.ingestSnapshot(.init(capturedAt: web.updatedAt, sessions: [desktop, other]))
        XCTAssertEqual(store.selection?.id, other.sessionId)
        XCTAssertEqual(store.dashboardSurface.selectedHarness, web.harness)
        store.selectSession(desktop.sessionId)
        XCTAssertNil(store.dashboardSurface.selectedHarness)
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
        let reader = MatchingReader()
        let store = DeckStore(persistence: PreferenceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                              defaultProject: nil, hostResolver: HostResolver(t3Reader: reader))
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
        let resolver = HostResolver(t3Reader: UnexpectedReader(), workspaceHostProbe: UnexpectedWorkspace())
        let snapshot = MonitorSnapshot(capturedAt: dsh.updatedAt, sessions: [dsh, desktop, unknown])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DeckStore(persistence: PreferenceStore(url: url), defaultProject: nil, hostResolver: resolver)
        store.ingestSnapshot(snapshot)
        XCTAssertEqual(store.attentionQueue.count, 3)
        for row in [dsh, desktop] {
            store.dashboardSurface.selectedHarness = row.harness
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
    }
}

private struct MatchingReader: T3IdentityReading {
    func snapshot() -> T3IdentityCatalog {
        .init(environmentId: "local", matches: [
            .init(nativeId: "collision", identity: .init(threadId: "native-thread", environmentId: "local"))
        ])
    }
}

private struct UnexpectedReader: T3IdentityReading {
    func snapshot() -> T3IdentityCatalog { XCTFail("Unrelated sessions must not open T3"); return .empty }
}

private struct UnexpectedWorkspace: WorkspaceHostProbing {
    func resolveHost(forWorkspacePath path: String) -> DeckHost? {
        XCTFail("Do not route a server session to its launcher")
        return .vscode(workspacePath: path)
    }
}
