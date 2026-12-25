import AgentDeckDomain
import AgentDeckRuntime
import AgentDeckUI
import Foundation
import XCTest

final class ProjectionPerformanceTests: XCTestCase {
    /// Run with swift test -c release --filter ProjectionPerformanceTests.
    /// Measure the main-actor update only, excluding Node, network and physical HID I/O.
    @MainActor
    func testReplayManySessionsAcrossNestedWorkspaces() throws {
        let projects = (0..<64).map { DeckProject(path: "/tmp/benchmark/repo-\($0)") }
        var preferences = DeckPreferences(projects: projects)
        preferences.anchors = (0..<12).map {
            DeckAnchor(label: String($0), target: .workspace(path: projects[$0].path, preferredHost: .t3),
                       indicatorKey: .numpad1)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(preferences).write(to: file)
        let store = DeckStore(persistence: PreferenceStore(url: file), defaultProject: nil)
        var snapshot = MonitorSnapshot(capturedAt: "2026-12-23T06:00:00Z", sessions: (0..<160).map { index in
            TestSupport.aggregate(
                id: "claude:\(index)", harness: .claude,
                state: index.isMultiple(of: 3) ? .waitingInput : .working,
                cwd: projects[index % projects.count].path + "/subdir", title: "Thread \(index)"
            )
        })

        store.ingestSnapshot(snapshot)
        var elapsed: [Duration] = []
        for tick in 1...30 {
            snapshot.sessions[0].updatedAt = "2026-12-23T06:00:00.\(100 + tick)Z"
            let start = ContinuousClock.now
            store.ingestSnapshot(snapshot)
            elapsed.append(start.duration(to: .now))
        }
        // CPU and build settings vary. Report timing, assert only on observable behavior.
        elapsed.sort()
        print("Median DeckStore.ingestSnapshot over 30 updates: \((elapsed[14] + elapsed[15]) / 2)")
        XCTAssertEqual(store.sessions.count, 160)
        XCTAssertEqual(store.attentionQueue.count, 54)
        XCTAssertEqual(store.attentionQueue.first?.project.id, projects[0].id)
        XCTAssertEqual(store.surfaceSnapshot.keyIndicators[.numpad1], .state(.waitingInput))
    }
}
