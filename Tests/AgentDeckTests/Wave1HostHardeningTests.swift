@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Darwin
import Foundation
import SQLite3
import XCTest

final class Wave1HostHardeningTests: XCTestCase {

    // MARK: - 1. Coalescing Monitor Stream Backpressure

    func testCoalescingMonitorEventStreamDropsSupersededSnapshotsWhilePreservingLifecycleEvents() async {
        let channel = CoalescingMonitorEventStream(maxBufferedSnapshots: 1)
        let stream = channel.makeStream()

        // Producer bursts while consumer has not started reading yet.
        channel.yield(.connected)
        for idx in 1...25 {
            channel.yield(.snapshot(MonitorSnapshot(capturedAt: "snap-\(idx)", sessions: [])))
        }
        channel.yield(.disconnected(reason: "eof"))
        channel.finish()

        var received: [AgentMonitorStreamEvent] = []
        for await event in stream {
            received.append(event)
        }

        XCTAssertEqual(received, [
            .connected,
            .snapshot(MonitorSnapshot(capturedAt: "snap-25", sessions: [])),
            .disconnected(reason: "eof")
        ])
        XCTAssertEqual(channel.coalescedSnapshotCount, 24)
    }

    func testCoalescingMonitorEventStreamRespectsWindowSizeAndPreservesMultiReconnectLifecycle() async {
        let channel = CoalescingMonitorEventStream(maxBufferedSnapshots: 2)
        let stream = channel.makeStream()

        channel.yield(.connected)
        channel.yield(.snapshot(MonitorSnapshot(capturedAt: "s1", sessions: [])))
        channel.yield(.snapshot(MonitorSnapshot(capturedAt: "s2", sessions: [])))
        channel.yield(.snapshot(MonitorSnapshot(capturedAt: "s3", sessions: [])))
        channel.yield(.disconnected(reason: "drop"))
        channel.yield(.connected)
        channel.yield(.snapshot(MonitorSnapshot(capturedAt: "s4", sessions: [])))
        channel.finish()

        var received: [AgentMonitorStreamEvent] = []
        for await event in stream {
            received.append(event)
        }

        XCTAssertEqual(received, [
            .connected,
            .snapshot(MonitorSnapshot(capturedAt: "s3", sessions: [])),
            .disconnected(reason: "drop"),
            .connected,
            .snapshot(MonitorSnapshot(capturedAt: "s4", sessions: []))
        ])
        XCTAssertEqual(channel.coalescedSnapshotCount, 2)
    }

    // MARK: - 2. MonitorDaemon Structured Stderr Parsing, Oversized Line Cap & Decode Diagnostics

    func testMonitorDaemonParsesStructuredJSONStderrMessages() {
        let eaddrInUse = Data(#"{"agentdeck_error":"EADDRINUSE","message":"listen EADDRINUSE"}"#.utf8)
        XCTAssertEqual(
            MonitorDaemon.parseDisconnectReason(exitStatus: 75, stderrData: eaddrInUse),
            "agent-monitor 观测端口已被外部进程占用（EADDRINUSE），等待重连。"
        )
        XCTAssertEqual(
            MonitorDaemon.parseDisconnectReason(exitStatus: 1, stderrData: eaddrInUse),
            "agent-monitor 观测端口已被外部进程占用（EADDRINUSE），等待重连。"
        )

        let listenFailed = Data(#"{"agentdeck_error":"LISTEN_FAILED","message":"Use a private directory (0700)"}"#.utf8)
        XCTAssertEqual(
            MonitorDaemon.parseDisconnectReason(exitStatus: 1, stderrData: listenFailed),
            "agent-monitor 观测流中断：Use a private directory (0700)"
        )

        let customCode = Data("warning line\n{\"agentdeck_error\":\"EACCES\",\"message\":\"permission denied\"}\n".utf8)
        XCTAssertEqual(
            MonitorDaemon.parseDisconnectReason(exitStatus: 1, stderrData: customCode),
            "agent-monitor 观测流中断（EACCES）：permission denied"
        )

        let plain = Data("fixture stopped\n".utf8)
        XCTAssertEqual(
            MonitorDaemon.parseDisconnectReason(exitStatus: 2, stderrData: plain),
            "agent-monitor 观测流中断：fixture stopped"
        )
    }

    func testMonitorDaemonDiscardsOversizedFramesTracksDecodeErrorsAndContinuesStreaming() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-daemon-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source")
        for dir in ["bin", "src/setup", "node_modules"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["package.json", "bin/agent-monitor.js", "src/validators.cjs", "src/core.js", "src/harnesses.json", "src/setup/index.js"] {
            try Data().write(to: source.appendingPathComponent(path))
        }
        // Emit: 1) invalid snapshot JSON, 2) oversized line (> 4 KiB cap), 3) snapshot with 1 bad session + 0 good sessions
        try #"""
        printf 'not-json\n'
        printf '{"schema_version":"1.0","captured_at":"huge","sessions":[],"pad":"'
        printf '%06000d' 0
        printf '"}\n'
        printf '{"schema_version":"1.0","captured_at":"after-cap","sessions":[{"session_id":"bad-session"}]}\n'
        printf '{"agentdeck_error":"LISTEN_FAILED","message":"clean shutdown"}\n' >&2
        exit 1
        """#.write(to: source.appendingPathComponent("agentdeck-monitor-host.mjs"), atomically: true, encoding: .utf8)

        let channel = CoalescingMonitorEventStream(maxBufferedSnapshots: 4)
        let stream = channel.makeStream()
        let daemon = MonitorDaemon(
            homeDir: root.path,
            options: .init(watchedHarnesses: []),
            node: .init(executablePath: "/bin/sh", majorVersion: 24, versionString: "v24", mergedPathEnv: "/bin:/usr/bin"),
            runtimeDirectory: source,
            maxLineBytes: 4096,
            emitEvent: { channel.yield($0) }
        )
        try daemon.start()
        let exit = await daemon.waitForExit()
        channel.yield(.disconnected(reason: exit.reason))
        channel.finish()

        var seen: [AgentMonitorStreamEvent] = []
        for await event in stream { seen.append(event) }

        XCTAssertEqual(seen, [
            .connected,
            .snapshot(MonitorSnapshot(capturedAt: "after-cap", sessions: [])),
            .disconnected(reason: "agent-monitor 观测流中断：clean shutdown")
        ])
        let diag = daemon.diagnostics
        XCTAssertEqual(diag.droppedSnapshotDecodeCount, 1)
        XCTAssertEqual(diag.oversizedFrameCount, 1)
        XCTAssertEqual(diag.droppedSessionDecodeCount, 1)
    }

    // MARK: - 3. MonitorSubscription Initial Prepare Retry & Non-Blocking Stop

    func testSupervisedMonitorRetriesInitialPrepareFailureWithBackoffAndRecovers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-retry-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source")
        for dir in ["bin", "src/setup", "node_modules"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["package.json", "bin/agent-monitor.js", "src/validators.cjs", "src/core.js", "src/harnesses.json", "src/setup/index.js"] {
            try Data().write(to: source.appendingPathComponent(path))
        }
        try #"""
        printf '{"schema_version":"1.0","captured_at":"recovered","sessions":[]}\n'
        sleep 30
        """#.write(to: source.appendingPathComponent("agentdeck-monitor-host.mjs"), atomically: true, encoding: .utf8)

        final class AttemptBox: @unchecked Sendable {
            private let lock = NSLock()
            private var attempts = 0
            func next() -> Int {
                lock.withLock {
                    attempts += 1
                    return attempts
                }
            }
        }
        let attempts = AttemptBox()
        let fakeNode = ResolvedNodeRuntime(executablePath: "/bin/sh", majorVersion: 24, versionString: "v24", mergedPathEnv: "/bin:/usr/bin")

        let runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: .init(sourceDirectory: source, destinationDirectory: root.appendingPathComponent("runtime")),
                homeDir: root.path,
                probeLoginShellPath: false
            ),
            nodeResolver: { _, _, _, _ in
                // Fail first prepare attempt (simulating missing Node), succeed on second attempt.
                return attempts.next() >= 2 ? fakeNode : nil
            }
        )
        let service = runtime.makeMonitorService(options: .init(
            watchedHarnesses: [],
            initialRestartBackoff: .milliseconds(40),
            maxRestartBackoff: .milliseconds(100)
        ))
        defer { service.stopSynchronously(timeoutMilliseconds: 300) }

        let stream = service.events()
        var sawInitialDisconnect = false
        var sawRecoveredSnapshot = false
        for await event in stream {
            switch event {
            case .disconnected:
                sawInitialDisconnect = true
            case .snapshot(let snap) where snap.capturedAt == "recovered":
                sawRecoveredSnapshot = true
            default:
                break
            }
            if sawRecoveredSnapshot { break }
        }
        XCTAssertTrue(sawInitialDisconnect, "Initial prepare failure must emit disconnected before retrying")
        XCTAssertTrue(sawRecoveredSnapshot, "Supervisor must retry prepare() and connect once runtime becomes available")
    }

    func testSupervisedMonitorStopIsNonBlocking() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-stop-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source")
        for dir in ["bin", "src/setup", "node_modules"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["package.json", "bin/agent-monitor.js", "src/validators.cjs", "src/core.js", "src/harnesses.json", "src/setup/index.js"] {
            try Data().write(to: source.appendingPathComponent(path))
        }
        // Ignore SIGTERM so synchronous stop would block for the full 250ms timeout.
        try #"""
        trap '' TERM
        printf '{"schema_version":"1.0","captured_at":"trapped","sessions":[]}\n'
        sleep 30
        """#.write(to: source.appendingPathComponent("agentdeck-monitor-host.mjs"), atomically: true, encoding: .utf8)

        let service = SupervisedAgentMonitorService(configuration: .init(
            runtimeSync: .init(sourceDirectory: source, destinationDirectory: root.appendingPathComponent("runtime")),
            homeDir: root.path,
            watchedHarnesses: [],
            nodeOverride: .init(executablePath: "/bin/sh", majorVersion: 24, versionString: "v24", mergedPathEnv: "/bin:/usr/bin"),
            probeLoginShellPath: false
        ))
        defer { service.stopSynchronously(timeoutMilliseconds: 400) }

        let stream = service.events()
        for await event in stream {
            if case .snapshot = event { break }
        }
        let childPID = try XCTUnwrap(service.currentChildPID())

        let start = ContinuousClock.now
        service.stop()
        let elapsed = start.duration(to: ContinuousClock.now)

        XCTAssertLessThan(elapsed, .milliseconds(120), "Async stop() must return immediately instead of waiting for SIGTERM grace timeout")
        XCTAssertNil(service.currentChildPID())

        // Background SIGKILL escalation must still reap the trapped child shortly after 250ms.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while Darwin.kill(childPID, 0) == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotEqual(Darwin.kill(childPID, 0), 0, "Background SIGKILL fallback must terminate SIGTERM-ignoring child")
    }

    // MARK: - 4. SubprocessRunner PATH Fix, Async Cancellation & Process-Group Isolation

    func testSubprocessRunnerPreservesUserPathPrecedenceAndRespectsNilBaseEnvironment() throws {
        let customPath = "/custom/nvm/v24/bin:/custom/tools/bin"
        let merged = SubprocessRunner.buildEnvironment(
            baseEnvironment: ["PATH": customPath],
            environmentOverrides: [:],
            homeDirectory: "/Users/tester"
        )
        let pathValue = try XCTUnwrap(merged["PATH"])
        XCTAssertTrue(
            pathValue.hasPrefix(customPath + ":"),
            "Explicit user PATH entries must stay ahead of canonical fallback defaults, got: \(pathValue)"
        )

        let isolated = SubprocessRunner.buildEnvironment(
            baseEnvironment: nil,
            environmentOverrides: ["FOO": "bar"],
            homeDirectory: "/Users/tester"
        )
        XCTAssertNil(isolated["PATH"], "nil baseEnvironment must not unexpectedly inject host PATH")
        XCTAssertEqual(isolated["FOO"], "bar")
    }

    func testSubprocessRunnerAsyncCancellationKillsIsolatedProcessGroupGrandchildren() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-pgid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let childPIDFile = sandbox.appendingPathComponent("grandchild.pid")
        let script = """
        /bin/sleep 30 &
        echo $! > '\(childPIDFile.path)'
        wait
        """

        let task = Task {
            try await SubprocessRunner.runAsync(
                executable: "/bin/sh",
                arguments: ["-c", script],
                timeout: 15.0,
                gracePeriod: 0.10,
                isolateProcessGroup: true
            )
        }

        // Wait until the grandchild sleep process has written its PID.
        let waitDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        var grandchildPID: pid_t?
        while ContinuousClock.now < waitDeadline {
            if let text = try? String(contentsOf: childPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int32(text), parsed > 1 {
                grandchildPID = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = try XCTUnwrap(grandchildPID, "Grandchild sleep process should have started")

        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        let killDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while Darwin.kill(pid, 0) == 0 && ContinuousClock.now < killDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(Darwin.kill(pid, 0), 0, "Cancelling an isolated process group must terminate grandchild processes too")
    }

    // MARK: - 5. AgentMonitorSetupService Cancellation & Tolerant Enum Decoding

    func testAgentMonitorSetupServiceCancellationKillsInFlightSubprocess() async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-setup-cancel-\(UUID().uuidString)")
        let source = sandbox.appendingPathComponent("source")
        for dir in ["bin", "src/setup", "node_modules"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: sandbox) }
        for path in ["package.json", "bin/agent-monitor.js", "src/validators.cjs", "src/core.js", "src/harnesses.json", "src/setup/index.js"] {
            try Data().write(to: source.appendingPathComponent(path))
        }

        let pidFile = sandbox.appendingPathComponent("rpc.pid")
        try """
        echo $$ > '\(pidFile.path)'
        sleep 30
        """.write(to: source.appendingPathComponent("agentdeck-monitor-host.mjs"), atomically: true, encoding: .utf8)

        let service = AgentMonitorSetupService(configuration: .init(
            runtimeSync: .init(sourceDirectory: source, destinationDirectory: sandbox.appendingPathComponent("runtime")),
            homeDir: sandbox.path,
            isolateEnvironment: true,
            pathEnvOverride: "/bin:/usr/bin",
            nodeOverride: .init(executablePath: "/bin/sh", majorVersion: 24, versionString: "v24", mergedPathEnv: "/bin:/usr/bin"),
            probeLoginShellPath: false
        ))

        let rpcTask = Task {
            try await service.inspect(harnesses: [])
        }

        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var rpcPID: pid_t?
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int32(text), parsed > 1 {
                rpcPID = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let childPID = try XCTUnwrap(rpcPID, "Setup RPC child should have launched")

        rpcTask.cancel()
        do {
            _ = try await rpcTask.value
            XCTFail("Expected CancellationError when setup RPC task is cancelled")
        } catch is CancellationError {
            // Expected
        }

        let killDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while Darwin.kill(childPID, 0) == 0 && ContinuousClock.now < killDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(Darwin.kill(childPID, 0), 0, "Cancelled setup-rpc subprocess must be terminated promptly")
    }

    func testSetupStatusAndFileActionDecodeUnknownFutureValuesTolerantly() throws {
        let decoder = JSONDecoder()

        let knownStatus = try decoder.decode(HarnessHealthStatus.self, from: Data(#""installed""#.utf8))
        XCTAssertEqual(knownStatus, .installed)

        let futureStatus = try decoder.decode(HarnessHealthStatus.self, from: Data(#""needs_migration_v2""#.utf8))
        XCTAssertEqual(futureStatus, .outdated)

        let knownAction = try decoder.decode(HarnessFileAction.self, from: Data(#""create""#.utf8))
        XCTAssertEqual(knownAction, .create)

        let futureAction = try decoder.decode(HarnessFileAction.self, from: Data(#""symlink""#.utf8))
        XCTAssertEqual(futureAction, .skip)
    }

    // MARK: - 6. Upward Vendor Runtime Discovery & NodeRuntimeResolver Short-Circuit

    func testFindVendorRuntimeDirectoryWalksUpwardFromArbitraryNestingDepth() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-walk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let vendorDir = sandbox.appendingPathComponent("Vendor/agent-monitor", isDirectory: true)
        try FileManager.default.createDirectory(at: vendorDir, withIntermediateDirectories: true)
        try Data().write(to: vendorDir.appendingPathComponent("agentdeck-monitor-host.mjs"))

        let deepFile = sandbox
            .appendingPathComponent("Sources/AgentDeckRuntime/Observation/Bridge/Nested/AgentMonitorRuntime.swift")
        try FileManager.default.createDirectory(at: deepFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: deepFile)

        let resolved = try XCTUnwrap(AgentMonitorRuntimeSync.findVendorRuntimeDirectory(startingFrom: deepFile.path))
        XCTAssertEqual(
            resolved.resolvingSymlinksInPath().path,
            vendorDir.resolvingSymlinksInPath().path
        )

        let emptySandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-nowalk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: emptySandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptySandbox) }
        XCTAssertNil(AgentMonitorRuntimeSync.findVendorRuntimeDirectory(startingFrom: emptySandbox.appendingPathComponent("File.swift").path))
    }

    func testNodeRuntimeResolverShortCircuitsOverrideAndBundledNodeWithoutShellOrVersionManagerProbes() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-node-fast-\(UUID().uuidString)")
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let runtimeDir = sandbox.appendingPathComponent("runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let shellCanary = sandbox.appendingPathComponent("shell-was-called")
        let fakeShell = sandbox.appendingPathComponent("canary-shell.sh")
        try """
        #!/bin/sh
        touch '\(shellCanary.path)'
        printf '__AGENTDECK_PATH__/usr/bin__END__'
        """.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)

        let vmCanary = sandbox.appendingPathComponent("vm-node-was-called")
        let fakeFnmNode = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v24.9.0/installation/bin/node")
        try FileManager.default.createDirectory(at: fakeFnmNode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        touch '\(vmCanary.path)'
        echo 'v24.9.0'
        """.write(to: fakeFnmNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFnmNode.path)

        let bundledNode = runtimeDir.appendingPathComponent("runtime/bin/node")
        try FileManager.default.createDirectory(at: bundledNode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        echo 'v22.22.2'
        """.write(to: bundledNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledNode.path)

        // 1. Bundled node short-circuits even when probeLoginShellPath == true
        let resolvedBundled = try XCTUnwrap(
            NodeRuntimeResolver.resolve(
                runtimeDirectory: runtimeDir,
                bundledRuntimeDirectory: runtimeDir,
                homeDir: fakeHome.path,
                environment: ["SHELL": fakeShell.path, "PATH": "/usr/bin:/bin"],
                probeLoginShellPath: true
            )
        )
        XCTAssertEqual(
            URL(fileURLWithPath: resolvedBundled.executablePath).resolvingSymlinksInPath().path,
            bundledNode.resolvingSymlinksInPath().path
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: shellCanary.path), "Bundled Node must skip login shell probe")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vmCanary.path), "Bundled Node must skip version-manager node scans")

        // 2. Explicit AGENTDECK_NODE override short-circuits even before bundled node
        let overrideNode = sandbox.appendingPathComponent("override-node")
        try "#!/bin/sh\necho 'v24.1.0'\n".write(to: overrideNode, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: overrideNode.path)

        let resolvedOverride = try XCTUnwrap(
            NodeRuntimeResolver.resolve(
                runtimeDirectory: runtimeDir,
                bundledRuntimeDirectory: runtimeDir,
                homeDir: fakeHome.path,
                environment: ["AGENTDECK_NODE": overrideNode.path, "SHELL": fakeShell.path, "PATH": "/usr/bin:/bin"],
                probeLoginShellPath: true
            )
        )
        XCTAssertEqual(
            URL(fileURLWithPath: resolvedOverride.executablePath).resolvingSymlinksInPath().path,
            overrideNode.resolvingSymlinksInPath().path
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: shellCanary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vmCanary.path))
    }

    // MARK: - 7. SystemWorkspaceHostProbe Ancestor Memoization & Codex Single-Load Per Snapshot

    func testSystemWorkspaceHostProbeMemoizesSharedAncestorsWithinARefreshCycle() {
        final class CountingProcessInspector: ProcessInspecting, @unchecked Sendable {
            private let lock = NSLock()
            private let table: [Int: ProcessEnvironmentSnapshot]
            private var counts: [Int: Int] = [:]

            init(table: [Int: ProcessEnvironmentSnapshot]) {
                self.table = table
            }

            func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
                lock.withLock { counts[pid, default: 0] += 1 }
                return table[pid]
            }

            func callCount(for pid: Int) -> Int {
                lock.withLock { counts[pid] ?? 0 }
            }
        }

        // 5 leaf worker processes sharing the exact same shell (pid 50) -> Cursor (pid 10) ancestry.
        var table: [Int: ProcessEnvironmentSnapshot] = [
            10: ProcessEnvironmentSnapshot(pid: 10, ppid: 1, bundleIdentifier: "com.todesktop.230313mzl4w4u92", localizedAppName: "Cursor"),
            50: ProcessEnvironmentSnapshot(pid: 50, ppid: 10, routingEnv: ["TERM_PROGRAM": "vscode"]),
        ]
        var cwds: [(pid: Int, cwd: String)] = []
        for leaf in 101...105 {
            table[leaf] = ProcessEnvironmentSnapshot(pid: leaf, ppid: 50)
            cwds.append((pid: leaf, cwd: "/tmp/shared-workspace"))
        }

        let snapshotCWDs = cwds
        let inspector = CountingProcessInspector(table: table)
        let probe = SystemWorkspaceHostProbe(
            processInspector: inspector,
            synchronousRefresh: true,
            listProcessCWDs: { snapshotCWDs },
            listMultiplexerEntries: { [] }
        )

        let resolved = probe.resolveHost(forWorkspacePath: "/tmp/shared-workspace")
        XCTAssertEqual(resolved, .cursor(workspacePath: "/tmp/shared-workspace"))
        XCTAssertEqual(inspector.callCount(for: 50), 1, "Shared shell ancestor must be inspected once per refresh cycle")
        XCTAssertEqual(inspector.callCount(for: 10), 1, "Shared app ancestor must be inspected once per refresh cycle")
        for leaf in 101...105 {
            XCTAssertEqual(inspector.callCount(for: leaf), 1)
        }
    }

    func testCodexOriginatorReaderLoadsOncePerResolveHostsSnapshotAcrossMultipleSessions() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-w1-codex-once-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let dbURL = sandbox.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE threads (id TEXT PRIMARY KEY, originator TEXT);
        INSERT INTO threads VALUES ('cx-1', 'Codex Desktop');
        INSERT INTO threads VALUES ('cx-2', 'Codex Desktop');
        INSERT INTO threads VALUES ('cx-3', 'codex_work_desktop');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let reader = CodexSQLiteOriginatorReader(codexHome: sandbox)
        let resolver = HostResolver(t3Host: .unavailable(), codexOriginatorReader: reader)
        let codex = try XCTUnwrap(DeckHarness(rawValue: "codex"))
        let sessions = (1...3).map { idx in
            let id = "codex:cx-\(idx)"
            return MonitorSessionAggregate(
                sessionId: id,
                harness: codex,
                rootInstanceId: id,
                aggregatedState: .working,
                rootState: .working,
                rootReason: "running",
                instances: [
                    MonitorInstanceState(
                        instanceId: id,
                        sessionId: id,
                        harness: codex,
                        primaryState: .working,
                        reason: "running",
                        lifecycle: .alive,
                        metadata: .init(cwd: "/tmp/proj-\(idx)")
                    )
                ]
            )
        }
        let snapshot = MonitorSnapshot(capturedAt: "2026-12-25T00:00:00Z", sessions: sessions)
        let resolved = resolver.resolveHosts(for: snapshot, t3Enabled: false)

        XCTAssertEqual(reader.databaseOpenCount, 1)
        for idx in 1...3 {
            XCTAssertEqual(
                resolved.hostsBySessionID["codex:cx-\(idx)"],
                .codexDesktop(nativeSessionId: "cx-\(idx)", workspacePath: "/tmp/proj-\(idx)")
            )
        }
    }
}
