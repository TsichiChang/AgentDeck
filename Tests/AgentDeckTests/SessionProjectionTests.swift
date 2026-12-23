import AgentDeckCore
import Foundation
import XCTest

final class SessionProjectionTests: XCTestCase {
    @MainActor
    func testSelectingAnErrorOutsideFiltersRevealsAndAcknowledgesItInOneUpdate() throws {
        let store = DeckStore(
            persistence: PreferenceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaultProject: nil,
            hostResolver: TestHosts()
        )
        let working = Ticket4SeamsTests.aggregate(
            id: "claude:work", harness: .claude, state: .working, cwd: "/tmp/a", title: "Work"
        )
        let error = Ticket4SeamsTests.aggregate(
            id: "codex:err", harness: .codex, state: .error, cwd: "/tmp/b", title: "Fail"
        )
        let snapshot = MonitorSnapshot(capturedAt: working.updatedAt, sessions: [working, error])
        store.ingestSnapshot(snapshot)
        store.filter = try XCTUnwrap(store.sessions.first { $0.id == working.sessionId }).project.id
        store.hostFilter = .tmux
        store.dashboardSurface.selectedHarness = .claude
        XCTAssertEqual(store.dashboardSurface.items.map(\.id), [working.sessionId])
        XCTAssertEqual(store.attentionQueue.map(\.id), [error.sessionId])
        XCTAssertEqual(store.surfaceSnapshot.macroState, .error)

        var updates = 0
        store.didUpdate = { updates += 1 }
        store.selectSession(error.sessionId)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(store.selection?.id, error.sessionId)
        XCTAssertNil(store.filter)
        XCTAssertNil(store.hostFilter)
        XCTAssertTrue(store.dashboardSurface.items.contains { $0.id == error.sessionId })
        XCTAssertTrue(store.attentionQueue.isEmpty)
        XCTAssertEqual(store.surfaceSnapshot.unseenErrorCount, 0)
        XCTAssertEqual(store.surfaceSnapshot.macroState, .working)

        store.ingestSnapshot(snapshot)
        XCTAssertEqual(updates, 1)
        XCTAssertTrue(store.attentionQueue.isEmpty)
        var later = error
        later.instances[0].turnGeneration += 1
        store.ingestSnapshot(MonitorSnapshot(capturedAt: working.updatedAt, sessions: [working, later]))
        XCTAssertEqual(store.surfaceSnapshot.attentionQueue.map(\.id), [error.sessionId])
        XCTAssertEqual(store.surfaceSnapshot.unseenErrorCount, 1)
        XCTAssertEqual(store.surfaceSnapshot.macroState, .error)
    }

    func testProjectResolutionUsesNearestNormalizedAncestorAndDoesNotMatchSiblings() {
        let root = DeckProject(path: "/")
        let parent = DeckProject(path: "/tmp/demo/really-long-component/..")
        let nested = DeckProject(path: "/tmp/demo/api")
        let alias = DeckProject(path: "/tmp/demo/api/.")
        let projects = [root, parent, nested, alias]
        XCTAssertEqual(DeckSession.resolveProject(workspacePath: "/tmp/demo/api/src", projects: projects), nested)
        XCTAssertEqual(DeckSession.resolveProject(workspacePath: "/tmp/demo/api", projects: projects), nested)
        XCTAssertEqual(DeckSession.resolveProject(workspacePath: "/tmp/demo/api2", projects: projects), parent)
        XCTAssertEqual(DeckSession.resolveProject(workspacePath: "/tmp/demo-other", projects: projects).path, "/tmp/demo-other")
        XCTAssertEqual(DeckSession.resolveProject(workspacePath: "/", projects: projects), root)
    }

    func testGroupedErrorUsesLatestInstantAcrossTimeZonesEvenWhenOnlyAChildChanges() {
        var group = Ticket4SeamsTests.aggregate(
            id: "claude:root", harness: .claude, state: .error, cwd: "/tmp/app", title: "Parent",
            updatedAt: "2026-12-21T10:00:00+08:00"
        )
        var child = group.instances[0]
        child.instanceId = "claude:child"
        child.stateSince = "2026-12-21T03:00:00Z"
        group.instances.append(child)
        let first = DeckSession(aggregate: group, projects: [])
        XCTAssertEqual(first.stateSince, child.stateSince)
        group.instances[1].stateSince = "2026-12-21T04:00:00Z"
        let second = DeckSession(aggregate: group, projects: [], acknowledged: first.watermark)
        XCTAssertTrue(second.hasUnseenError)
    }

    func testFlashTracksNewOccurrencesAndIgnoresOrderingAndHeartbeatChanges() {
        var engine = Made90AmbientEngine()
        let working = DeckSession(sessionId: "claude:work", state: .working)
        var error = DeckSession(sessionId: "codex:err", harness: .codex, state: .error)
        engine.observe(sessions: [error, working], now: 0)
        let end = AmbientLightingConfig.standard.rule(for: .error).flashBurstDuration
        XCTAssertEqual(engine.activeState(at: 0), .error)
        XCTAssertEqual(engine.activeState(at: end), .working)

        error.updatedAt = "2026-12-23T01:00:00Z"
        engine.observe(sessions: [working, error], now: end)
        XCTAssertEqual(engine.activeState(at: end), .working)
        error.turnGeneration += 1
        engine.observe(sessions: [working, error], now: end + 1)
        XCTAssertEqual(engine.activeState(at: end + 1), .error)
        error.hasUnseenError = false
        engine.observe(sessions: [working, error], now: end + 2)
        XCTAssertEqual(engine.activeState(at: end + 2), .working)
    }
}

private struct TestHosts: SessionHostResolving {
    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts(hostsBySessionID: [
            "claude:work": .tmux(paneId: "%7", socketPath: nil, outerAppBundleId: nil)
        ])
    }
}
