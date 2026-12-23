import AgentDeckCore
import Foundation
import XCTest

@MainActor
final class MonitorLifecycleTests: XCTestCase {
    private func makeService(script: String, executable: String = "/bin/sh") throws -> SupervisedAgentMonitorService {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        for dir in ["bin", "src/setup", "node_modules"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for path in ["package.json", "bin/agent-monitor.js", "src/validators.cjs", "src/core.js", "src/harnesses.json", "src/setup/index.js"] {
            try Data().write(to: source.appendingPathComponent(path))
        }
        // Run this fixture in place of Node. The supervisor still creates the actual pipes and child process.
        try script.write(to: source.appendingPathComponent("agentdeck-monitor-host.mjs"), atomically: true, encoding: .utf8)
        return SupervisedAgentMonitorService(configuration: .init(
            runtimeSync: .init(sourceDirectory: source, destinationDirectory: root.appendingPathComponent("runtime")),
            homeDir: root.path, watchedHarnesses: [], initialRestartBackoff: .seconds(10),
            nodeOverride: .init(executablePath: executable, majorVersion: 24, versionString: "v24", mergedPathEnv: "/bin:/usr/bin"),
            probeLoginShellPath: false
        ))
    }

    private func collect(_ events: AsyncStream<AgentMonitorStreamEvent>, untilDisconnect: Bool) async throws -> [AgentMonitorStreamEvent] {
        try await withThrowingTaskGroup(of: [AgentMonitorStreamEvent].self) { group in
            group.addTask {
                var seen = [AgentMonitorStreamEvent]()
                for await event in events {
                    seen.append(event)
                    if case .disconnected = event { break }
                    if !untilDisconnect, case .snapshot = event { break }
                }
                return seen
            }
            group.addTask {
                try await Task.sleep(for: .seconds(4))
                throw StreamTimeout()
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
    }

    private struct StreamTimeout: Error {}

    func testConcurrentSetupAndMonitoringInstallOneRuntime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("runtime")
        let results = try await withThrowingTaskGroup(of: AgentMonitorRuntimeSync.SyncResult.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try AgentMonitorRuntimeSync(destinationDirectory: destination).syncIfNeeded()
                }
            }
            var copies: [AgentMonitorRuntimeSync.SyncResult] = []
            for try await result in group { copies.append(result) }
            return copies
        }
        XCTAssertEqual(results.filter(\.didCopyFiles).count, 1)
        XCTAssertEqual(Set(results.map(\.stamp)).count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["runtime"])
    }

    func testSplitUTF8AndFinalUnterminatedSnapshotAreDeliveredInOrderBeforeExit() async throws {
        let service = try makeService(script: #"""
        printf 'invalid JSON\n\n{"schema_version":"1.0","captured_at":"\344'
        sleep 0.02
        printf '\270\255","sessions":[]}\r\n'
        printf '{"schema_version":"1.0","captured_at":"second","sessions":[]}\n'
        printf '{"schema_version":"1.0","captured_at":"last","sessions":[]}'
        echo 'fixture stopped' >&2
        exit 2
        """#)
        defer { service.stop() }
        let seen = try await collect(service.events(), untilDisconnect: true)
        XCTAssertEqual(seen, [
            .connected,
            .snapshot(.init(capturedAt: "中", sessions: [])),
            .snapshot(.init(capturedAt: "second", sessions: [])),
            .snapshot(.init(capturedAt: "last", sessions: [])),
            .disconnected(reason: "agent-monitor 观测流中断：fixture stopped")
        ])
    }

    func testLaunchFailureReportsErrorWithoutAttachingAChild() async throws {
        let service = try makeService(script: "", executable: "/missing-" + UUID().uuidString)
        defer { service.stop() }
        let seen = try await collect(service.events(), untilDisconnect: true)
        XCTAssertEqual(seen.count, 1)
        guard case .disconnected(let reason) = seen.first else { return XCTFail("Expected an error") }
        XCTAssertTrue(reason?.contains("无法启动 agent-monitor") == true)
        XCTAssertNil(service.currentChildPID())
    }

    func testLargeSnapshotAndStderrAreDrainedBeforeReportingAnOccupiedSocket() async throws {
        let service = try makeService(script: #"""
        printf '{"schema_version":"1.0","captured_at":"large","sessions":[],"padding":"'
        printf '%0250000d' 0
        printf '"}\n'
        printf '%0250000d' 0 >&2
        exit 75
        """#)
        defer { service.stop() }
        let seen = try await collect(service.events(), untilDisconnect: true)
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen.first, .connected)
        XCTAssertEqual(seen.dropFirst().first, .snapshot(.init(capturedAt: "large", sessions: [])))
        guard case .disconnected(let reason) = seen.last else { return XCTFail("Expected a disconnect") }
        XCTAssertTrue(reason?.contains("EADDRINUSE") == true)
    }

    func testReplacingStreamStopsOnlyItsPreviousChild() async throws {
        let service = try makeService(script: #"""
        printf '{"schema_version":"1.0","captured_at":"%d","sessions":[]}\n' "$$"
        read line
        printf '{"schema_version":"1.0","captured_at":"obsolete","sessions":[]}\n'
        """#)
        defer { service.stop() }
        var stream = service.events()
        for _ in 0..<4 {
            let seen = try await collect(stream, untilDisconnect: false)
            let pid = try XCTUnwrap(service.currentChildPID())
            XCTAssertEqual(seen, [.connected, .snapshot(.init(capturedAt: String(pid), sessions: []))])
            stream = service.events()
            XCTAssertEqual(kill(pid, 0), -1, "Replacing a stream must reap the old daemon")
        }
        service.stopSynchronously()
        XCTAssertNil(service.currentChildPID())
    }
}
