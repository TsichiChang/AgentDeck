import AgentDeckCore
import Carbon.HIToolbox
import Darwin
import Foundation
import Made90Lighting
import SQLite3
import XCTest

final class CodeReviewFixesTests: XCTestCase {
    // MARK: - Group 2 (A2 + C7): Bundled Node Priority & Full Recursive Runtime Stamp

    func testBundledNodeRuntimePreferredBeforeSystemFallbackAndFullRecursiveRuntimeStampDetectsNestedAdapterEdits() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-runtime-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let sourceBundleDir = sandbox.appendingPathComponent("bundle/agent-monitor", isDirectory: true)
        let destSupportDir = fakeHome.appendingPathComponent("Library/Application Support/AgentDeck/agent-monitor", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // Build a lightweight synthetic agent-monitor source tree with nested files + embedded runtime/bin/node
        try Self.writeSyntheticAgentMonitorBundle(at: sourceBundleDir, bundledNodeVersion: "v22.22.2")

        // Also install a newer system Node 24 in fakeHome's fnm directory to prove bundled runtime/bin/node STILL wins!
        let systemNode24 = fakeHome.appendingPathComponent(".local/share/fnm/node-versions/v24.9.0/installation/bin/node")
        try Self.writeFakeNodeExecutable(at: systemNode24, version: "v24.9.0")

        let sync = AgentMonitorRuntimeSync(
            sourceDirectory: sourceBundleDir,
            destinationDirectory: destSupportDir
        )
        let firstSync = try sync.syncIfNeeded()
        XCTAssertTrue(firstSync.didCopyFiles)

        let syncedBundledNode = destSupportDir.appendingPathComponent("runtime/bin/node")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: syncedBundledNode.path))

        // 1. NodeRuntimeResolver prefers synced/bundled runtime/bin/node over system Node 24
        let resolvedWithBundled = try XCTUnwrap(
            NodeRuntimeResolver.resolve(
                runtimeDirectory: destSupportDir,
                bundledRuntimeDirectory: sourceBundleDir,
                homeDir: fakeHome.path,
                environment: ["PATH": "/usr/bin:/bin"],
                probeLoginShellPath: false
            )
        )
        XCTAssertEqual(
            URL(fileURLWithPath: resolvedWithBundled.executablePath).resolvingSymlinksInPath().path,
            syncedBundledNode.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(resolvedWithBundled.versionString, "v22.22.2")

        // 2. When no bundled runtime/bin/node exists, NodeRuntimeResolver falls back cleanly to system Node >= 22.5
        try FileManager.default.removeItem(at: syncedBundledNode)
        try FileManager.default.removeItem(at: sourceBundleDir.appendingPathComponent("runtime"))
        let resolvedSystemFallback = try XCTUnwrap(
            NodeRuntimeResolver.resolve(
                runtimeDirectory: destSupportDir,
                bundledRuntimeDirectory: sourceBundleDir,
                homeDir: fakeHome.path,
                environment: ["PATH": "/usr/bin:/bin"],
                probeLoginShellPath: false
            )
        )
        XCTAssertEqual(
            URL(fileURLWithPath: resolvedSystemFallback.executablePath).resolvingSymlinksInPath().path,
            systemNode24.resolvingSymlinksInPath().path
        )

        // 3. Re-sync after removing runtime/ updates destination, then modifying a nested adapter file
        //    (`src/adapters/codex/scan.js`) and schema (`schemas/v1/common.schema.json`) MUST invalidate the stamp!
        let baseSync = try sync.syncIfNeeded()
        let nestedAdapterURL = sourceBundleDir.appendingPathComponent("src/adapters/codex/scan.js")
        try Data("export async function scan() { return ['v2'] }\n".utf8).write(to: nestedAdapterURL)

        let afterNestedAdapterEdit = try sync.syncIfNeeded()
        XCTAssertTrue(
            afterNestedAdapterEdit.didCopyFiles,
            "Editing nested src/adapters/codex/scan.js must change recursive runtime stamp and trigger resync"
        )
        XCTAssertNotEqual(baseSync.stamp, afterNestedAdapterEdit.stamp)
        let syncedNestedContent = try String(
            contentsOf: destSupportDir.appendingPathComponent("src/adapters/codex/scan.js"),
            encoding: .utf8
        )
        XCTAssertTrue(syncedNestedContent.contains("['v2']"))

        let nestedSchemaURL = sourceBundleDir.appendingPathComponent("schemas/v1/common.schema.json")
        try Data("{\"$id\":\"v2\"}\n".utf8).write(to: nestedSchemaURL)
        let afterSchemaEdit = try sync.syncIfNeeded()
        XCTAssertTrue(
            afterSchemaEdit.didCopyFiles,
            "Editing nested schemas/v1/common.schema.json must change recursive runtime stamp and trigger resync"
        )
        XCTAssertNotEqual(afterNestedAdapterEdit.stamp, afterSchemaEdit.stamp)

        // A matching stamp cannot vouch for a missing module in the installed copy.
        for path in ["src/serve.js", "src/adapters/codex/scan.js"] {
            let missing = destSupportDir.appendingPathComponent(path)
            try FileManager.default.removeItem(at: missing)
            let repaired = try sync.syncIfNeeded()
            XCTAssertTrue(repaired.didCopyFiles)
            XCTAssertEqual(repaired.stamp, afterSchemaEdit.stamp)
            XCTAssertTrue(FileManager.default.fileExists(atPath: missing.path))
        }
    }

    // MARK: - Group 2 (A2 + C1): python3-Free Codex lsof Lock Probe & flock(2) Writer PID

    func testCodexScanUsesLsofWithoutPython3AndResolvesFlockWriterPID() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-codex-lsof-\(UUID().uuidString)", isDirectory: true)
        let codexHome = sandbox.appendingPathComponent(".codex", isDirectory: true)
        let locksDir = codexHome.appendingPathComponent("thread-writer-locks", isDirectory: true)
        try FileManager.default.createDirectory(at: locksDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let activeThreadId = "019a0000-1111-7222-8333-444455556666"
        let readOnlyThreadId = "019a0000-9999-7222-8333-444455556666"
        let closedThreadId = "019a0000-cccc-7222-8333-444455556666"

        let activeLockPath = locksDir.appendingPathComponent("\(activeThreadId).lock").path
        // T3 may keep a transient writer open without ever adding it to state_5.sqlite.
        let transientLockPath = locksDir.appendingPathComponent("t3-transient.lock").path
        let readOnlyLockPath = locksDir.appendingPathComponent("\(readOnlyThreadId).lock").path
        let closedLockPath = locksDir.appendingPathComponent("\(closedThreadId).lock").path
        FileManager.default.createFile(atPath: activeLockPath, contents: Data())
        FileManager.default.createFile(atPath: readOnlyLockPath, contents: Data())
        FileManager.default.createFile(atPath: closedLockPath, contents: Data())

        let rolloutURL = codexHome.appendingPathComponent("rollout-\(activeThreadId).jsonl")
        let rolloutLines = [
            #"{"timestamp":"2026-12-21T07:00:00.000Z","type":"session_meta","payload":{"id":"\#(activeThreadId)"}}"#,
            #"{"timestamp":"2026-12-21T07:00:02.000Z","type":"event_msg","payload":{"type":"turn_started","turn_id":"turn-1","started_at":"2026-12-21T07:00:02.000Z"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(rolloutLines.utf8).write(to: rolloutURL)

        let stateDBPath = codexHome.appendingPathComponent("state_5.sqlite").path
        try Self.createMinimalCodexState5DB(
            at: stateDBPath,
            threads: [
                (id: activeThreadId, rolloutPath: rolloutURL.path, cwd: "/tmp/codex-flock-repo"),
                (id: readOnlyThreadId, rolloutPath: rolloutURL.path, cwd: "/tmp/codex-ro-repo"),
                (id: closedThreadId, rolloutPath: rolloutURL.path, cwd: "/tmp/codex-closed-repo")
            ]
        )

        // Hold an exclusive flock(2) write lock in a helper process (and a read-only FD on readOnlyLockPath)
        let realNode = try XCTUnwrap(NodeRuntimeResolver.resolve())
        let lockHolder = Process()
        lockHolder.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        lockHolder.arguments = [
            "-MFcntl=:flock",
            "-e",
            """
            open(my $w, "+<", $ARGV[0]) or die $!;
            flock($w, LOCK_EX) or die $!;
            open(my $r, "<", $ARGV[1]) or die $!;
            open(my $transient, "+>", $ARGV[2]) or die $!;
            flock($transient, LOCK_EX) or die $!;
            $| = 1;
            print "READY\\n";
            sleep 30;
            """,
            activeLockPath,
            readOnlyLockPath,
            transientLockPath
        ]
        let readyPipe = Pipe()
        lockHolder.standardOutput = readyPipe
        lockHolder.standardError = FileHandle.nullDevice
        try lockHolder.run()
        defer {
            if lockHolder.isRunning {
                lockHolder.terminate()
                _ = Darwin.kill(lockHolder.processIdentifier, SIGKILL)
            }
        }

        // Wait for perl helper to acquire flock(LOCK_EX)
        let readyByte = readyPipe.fileHandleForReading.readData(ofLength: 6)
        XCTAssertEqual(String(decoding: readyByte, as: UTF8.self), "READY\n")
        let holderPID = Int(lockHolder.processIdentifier)

        // Run Vendor/agent-monitor/src/adapters/codex/scan.js with PATH="/nonexistent" so python3 CANNOT be found!
        let vendorDir = AgentMonitorRuntimeSync.defaultBundledRuntimeDirectory()
        let scanProc = Process()
        scanProc.executableURL = URL(fileURLWithPath: realNode.executablePath)
        var nodeArgs: [String] = []
        if realNode.requiresNoWarningsFlag {
            nodeArgs.append("--no-warnings")
        }
        let scanModulePath = vendorDir.appendingPathComponent("src/adapters/codex/scan.js").path
        nodeArgs.append(contentsOf: [
            "--input-type=module",
            "-e",
            "import { scan } from \(Self.jsQuoted(scanModulePath)); const out = await scan({ home: \(Self.jsQuoted(codexHome.path)) }); console.log(JSON.stringify(out));"
        ])
        scanProc.arguments = nodeArgs
        scanProc.environment = [
            "HOME": sandbox.path,
            "PATH": "/nonexistent",
            "NO_COLOR": "1"
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        scanProc.standardOutput = outPipe
        scanProc.standardError = errPipe
        try scanProc.run()
        scanProc.waitUntilExit()

        let stderrText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(scanProc.terminationStatus, 0, "Codex scan failed without python3: \(stderrText)")

        let stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: stdoutData) as? [String: Any])
        XCTAssertEqual(result["scope"] as? String, "partial")
        let parsed = try XCTUnwrap(result["snapshots"] as? [[String: Any]])
        XCTAssertEqual(parsed.count, 1, "Only the indexed writer should be visible alongside a transient T3 lock")
        XCTAssertEqual(parsed[0]["instance_id"] as? String, "codex:\(activeThreadId)")
        let payload = try XCTUnwrap(parsed[0]["payload"] as? [String: Any])
        let procInfo = try XCTUnwrap(payload["process"] as? [String: Any], "flock(2) writer PID must be resolved via /usr/sbin/lsof")
        XCTAssertEqual(procInfo["pid"] as? Int, holderPID)
        let blindSpots = (payload["blind_spots"] as? [String]) ?? []
        XCTAssertFalse(blindSpots.contains("process_liveness"))
    }

    // MARK: - Group 2 (C1 + C7): Hook Caller Process Fingerprint, Processless AGY Workspace Fallback & UI Retry

    @MainActor
    func testHookForwardingAttachesCallerProcessFingerprintWorkspaceFallbackRoutesAgyAndRefreshRestartsFailedMonitor() async throws {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let sandbox = URL(fileURLWithPath: "/tmp/ad-cr-\(shortID)", isDirectory: true)
        let socketDir = sandbox.appendingPathComponent("sock", isDirectory: true)
        let brokenSourceDir = sandbox.appendingPathComponent("broken-source", isDirectory: true)
        let syncedDir = sandbox.appendingPathComponent("synced/agent-monitor", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: socketDir.path)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let socketPath = socketDir.appendingPathComponent("ingest.sock").path
        let realNode = try XCTUnwrap(NodeRuntimeResolver.resolve())

        // 1. Start SupervisedAgentMonitorService pointing at a missing sourceBundleDir -> fails startup & populates store.errors
        let service = SupervisedAgentMonitorService(
            configuration: .init(
                runtimeSync: AgentMonitorRuntimeSync(
                    sourceDirectory: brokenSourceDir,
                    destinationDirectory: syncedDir
                ),
                homeDir: fakeHome.path,
                socketPath: socketPath,
                watchedHarnesses: [],
                initialRestartBackoff: .milliseconds(100),
                maxRestartBackoff: .milliseconds(300),
                nodeOverride: realNode,
                probeLoginShellPath: false
            )
        )
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let workspaceProbe = StubWorkspaceHostProbe(mapping: [
            "/tmp/agy-cold-tmux": .tmux(paneId: "%7", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.github.wez.wezterm"),
            "/tmp/agy-cold-cmux": .cmux(workspaceId: "ws:1", paneId: "pane:3", socketPath: "/tmp/cmux.sock"),
            "/tmp/agy-cold-wez": .wezterm(paneId: "19", unixSocket: "/tmp/wez.sock"),
            "/tmp/agy-cold-kitty": .kitty(windowId: "41", listenOn: "unix:/tmp/kitty.sock"),
            "/tmp/agy-cold-cursor": .cursor(workspacePath: "/tmp/agy-cold-cursor"),
            "/tmp/agy-cold-vscode": .vscode(workspacePath: "/tmp/agy-cold-vscode"),
            "/tmp/agy-cold-zed": .zed(workspacePath: "/tmp/agy-cold-zed")
        ])
        let currentPID = Int(ProcessInfo.processInfo.processIdentifier)
        let inspector = FakeCRProcessInspector(processes: [
            currentPID: .init(
                pid: currentPID,
                ppid: 1,
                routingEnv: ["WEZTERM_PANE": "33", "WEZTERM_UNIX_SOCKET": "/tmp/hook-wez.sock"],
                bundleIdentifier: "com.github.wez.wezterm"
            )
        ])
        let resolver = HostResolver(
            t3Host: .unavailable(),
            codexOriginatorReader: .disabled,
            processInspector: inspector,
            workspaceHostProbe: workspaceProbe
        )
        let store = DeckStore(
            monitor: service,
            t3Host: .unavailable(),
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver
        )

        store.startMonitoring()
        await Self.waitUntil(timeout: .seconds(3)) {
            !store.errors.isEmpty && !store.isMonitorConnected
        }
        XCTAssertFalse(store.isMonitorConnected)

        // 2. Populate brokenSourceDir with real Vendor/agent-monitor and trigger UI retry (`store.input(.refresh)`)!
        try FileManager.default.copyItem(
            at: AgentMonitorRuntimeSync.defaultBundledRuntimeDirectory(),
            to: brokenSourceDir
        )
        store.input(.refresh)

        await Self.waitUntil(timeout: .seconds(5)) {
            store.isMonitorConnected && store.errors.isEmpty && FileManager.default.fileExists(atPath: socketPath)
        }
        XCTAssertTrue(store.isMonitorConnected, "store.input(.refresh) must restart a failed SupervisedAgentMonitorService")
        XCTAssertTrue(store.errors.isEmpty)

        // 3. Fire a real async `agent-monitor.js hook claude` event; verify caller process (our currentPID) is attached
        //    so HostResolver resolves `claude:hook-session-1` directly via process ancestry to WezTerm pane 33!
        let hookProc = Process()
        hookProc.executableURL = URL(fileURLWithPath: realNode.executablePath)
        hookProc.arguments = [
            syncedDir.appendingPathComponent("bin/agent-monitor.js").path,
            "hook",
            "claude"
        ]
        var hookEnv = ProcessInfo.processInfo.environment
        hookEnv["AGENT_MONITOR_SOCKET"] = socketPath
        hookEnv["AGENT_MONITOR_DISABLED"] = nil
        hookProc.environment = hookEnv
        let inPipe = Pipe()
        let claudeHookJSON = """
        {"hook_event_name":"SessionStart","session_id":"hook-session-1","cwd":"/tmp/claude-hook-ws","model":"claude-sonnet-4"}
        """
        inPipe.fileHandleForWriting.write(Data(claudeHookJSON.utf8))
        try? inPipe.fileHandleForWriting.close()
        hookProc.standardInput = inPipe
        hookProc.standardOutput = FileHandle.nullDevice
        hookProc.standardError = FileHandle.nullDevice
        try hookProc.run()
        hookProc.waitUntilExit()
        XCTAssertEqual(hookProc.terminationStatus, 0)

        await Self.waitUntil(timeout: .seconds(4)) {
            store.sessions.contains { $0.id == "claude:hook-session-1" }
        }
        let hookedClaude = try XCTUnwrap(store.sessions.first { $0.id == "claude:hook-session-1" })
        XCTAssertEqual(hookedClaude.process?.pid, currentPID, "async hook event must carry caller process.ppid fingerprint")
        XCTAssertEqual(hookedClaude.process?.shared, true)
        XCTAssertEqual(hookedClaude.host, .wezterm(paneId: "33", unixSocket: "/tmp/hook-wez.sock"))

        // Sync `hook agy` stays strictly on the 50ms ADR-0004 budget without spawning `ps` for caller process.
        let agyHookProc = Process()
        agyHookProc.executableURL = URL(fileURLWithPath: realNode.executablePath)
        agyHookProc.arguments = [
            syncedDir.appendingPathComponent("bin/agent-monitor.js").path,
            "hook",
            "agy"
        ]
        agyHookProc.environment = hookEnv
        let agyInPipe = Pipe()
        let agyOutPipe = Pipe()
        let agyHookJSON = """
        {"hookEventName":"SessionStart","conversationId":"hook-conv-1","cwd":"/tmp/agy-cold-wez","workspacePaths":["/tmp/agy-cold-wez"],"modelName":"gemini-2.5-pro"}
        """
        agyInPipe.fileHandleForWriting.write(Data(agyHookJSON.utf8))
        try? agyInPipe.fileHandleForWriting.close()
        agyHookProc.standardInput = agyInPipe
        agyHookProc.standardOutput = agyOutPipe
        agyHookProc.standardError = FileHandle.nullDevice
        try agyHookProc.run()
        agyHookProc.waitUntilExit()
        XCTAssertEqual(agyHookProc.terminationStatus, 0)
        XCTAssertEqual(
            String(decoding: agyOutPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            "{}\n"
        )
        if let hookedAgy = store.sessions.first(where: { $0.id == "agy:hook-conv-1" }) {
            XCTAssertNil(hookedAgy.process, "sync agy hook must not spawn ps on the 50ms hot path")
            XCTAssertEqual(hookedAgy.host, .wezterm(paneId: "19", unixSocket: "/tmp/wez.sock"))
        }

        store.stopMonitoring(synchronously: true)

        // 4. Cold-scanned processless (`process == nil`) non-T3 `agy` sessions across all 7 jumpable Hosts
        //    route deterministically via `workspaceHostProbe` (including subdirectory matching)!
        let coldSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T08:00:00.000Z",
            sessions: [
                Self.makeProcesslessAggregate(id: "agy:c-tmux", harness: .agy, workspace: "/tmp/agy-cold-tmux/sub"),
                Self.makeProcesslessAggregate(id: "agy:c-cmux", harness: .agy, workspace: "/tmp/agy-cold-cmux"),
                Self.makeProcesslessAggregate(id: "agy:c-wez", harness: .agy, workspace: "/tmp/agy-cold-wez"),
                Self.makeProcesslessAggregate(id: "agy:c-kitty", harness: .agy, workspace: "/tmp/agy-cold-kitty"),
                Self.makeProcesslessAggregate(id: "agy:c-cursor", harness: .agy, workspace: "/tmp/agy-cold-cursor"),
                Self.makeProcesslessAggregate(id: "agy:c-vscode", harness: .agy, workspace: "/tmp/agy-cold-vscode"),
                Self.makeProcesslessAggregate(id: "agy:c-zed", harness: .agy, workspace: "/tmp/agy-cold-zed")
            ]
        )
        store.ingestSnapshot(coldSnapshot)
        let byID = Dictionary(uniqueKeysWithValues: store.sessions.map { ($0.id, $0.host) })
        XCTAssertEqual(byID["agy:c-tmux"], .tmux(paneId: "%7", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.github.wez.wezterm"))
        XCTAssertEqual(byID["agy:c-cmux"], .cmux(workspaceId: "ws:1", paneId: "pane:3", socketPath: "/tmp/cmux.sock"))
        XCTAssertEqual(byID["agy:c-wez"], .wezterm(paneId: "19", unixSocket: "/tmp/wez.sock"))
        XCTAssertEqual(byID["agy:c-kitty"], .kitty(windowId: "41", listenOn: "unix:/tmp/kitty.sock"))
        XCTAssertEqual(byID["agy:c-cursor"], .cursor(workspacePath: "/tmp/agy-cold-cursor"))
        XCTAssertEqual(byID["agy:c-vscode"], .vscode(workspacePath: "/tmp/agy-cold-vscode"))
        XCTAssertEqual(byID["agy:c-zed"], .zed(workspacePath: "/tmp/agy-cold-zed"))
        XCTAssertTrue(store.sessions.allSatisfy(\.host.supportsJump))
    }

    // MARK: - Group 3 (B1 + C3 + C4 + C6): T3 Web Fallback Removal, Active Thread Gating, T3Paths & refreshT3Availability

    @MainActor
    func testT3JumpSkipsWebFallbackArchivedThreadsDoNotHijackLiveSessionsAndRefreshT3AvailabilityResyncsAllState() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-t3-\(UUID().uuidString)", isDirectory: true)
        let customBinDir = sandbox.appendingPathComponent("custom-bin", isDirectory: true)
        let userdataDir = sandbox.appendingPathComponent("t3home/userdata", isDirectory: true)
        let projectDir = sandbox.appendingPathComponent("MyT3Project", isDirectory: true)
        try FileManager.default.createDirectory(at: customBinDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. T3Paths discovers `t3` from custom PATH and matches `com.t3tools.t3code*` prefix
        let customT3 = customBinDir.appendingPathComponent("t3")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: customT3)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customT3.path)
        XCTAssertEqual(
            T3Paths.resolveCLIExecutable(
                homeDirectory: sandbox.path,
                environment: ["PATH": customBinDir.path]
            ),
            T3Paths.normalizePath(customT3.path)
        )
        XCTAssertTrue(T3Paths.matchesT3BundleIdentifier("com.t3tools.t3code"))
        XCTAssertTrue(T3Paths.matchesT3BundleIdentifier("com.t3tools.t3code.beta"))
        XCTAssertFalse(T3Paths.matchesT3BundleIdentifier("com.openai.codex"))

        // 2. HostRouter.jumpToT3: when `t3code://` fails to open in a local app bundle, it MUST fall straight
        //    back to `t3 app <workspace>` and NEVER attempt to open `https://app.t3.codes/...`!
        let backend = FailingDeepLinkHostBackend()
        let router = HostRouter(backend: backend)
        let t3Session = DeckSession(
            sessionId: "claude:t3-cli-only",
            nativeSessionId: "t3-cli-only",
            harness: .claude,
            state: .waitingInput,
            cwd: projectDir.path,
            host: .t3(.init(threadId: "thr-100", workspaceRoot: projectDir.path, environmentId: "env-100"))
        )
        let jumpOutcome = await router.jump(to: t3Session, t3Enabled: true)
        XCTAssertTrue(jumpOutcome.didJump)
        XCTAssertEqual(backend.attemptedURLs.map(\.absoluteString), ["t3code://threads/env-100/thr-100"])
        XCTAssertFalse(
            backend.attemptedURLs.contains { $0.scheme == "https" || $0.host == "app.t3.codes" },
            "Unrequested https://app.t3.codes web fallback must never be opened"
        )
        XCTAssertEqual(backend.cliInvocations, ["t3 app \(T3Paths.normalizePath(projectDir.path))"])

        // 3. Archived/deleted T3 threads in `statev2.sqlite`:
        //    - Active thread with older updated_at MUST beat a newer deleted/archived row for the same native_id!
        //    - If the ONLY matching T3 thread is archived or deleted, a live session resumed in `tmux` MUST
        //      resolve to `.tmux` (with `externalLink == nil`), NOT `.t3`!
        try Data("env-cr-1\n".utf8).write(to: userdataDir.appendingPathComponent("environment-id"))
        let dbPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        try Self.createArchivedVsActiveT3DB(at: dbPath, activeProjectWorkspace: projectDir.path)

        let t3Host = T3HostAdapter(
            userdataDirectoryPath: userdataDir.path,
            executable: customT3.path,
            applicationDirectories: [],
            cliSearchPaths: [customT3.path]
        )
        let inspector = FakeCRProcessInspector(processes: [
            7100: .init(pid: 7100, ppid: 1, routingEnv: ["TMUX_PANE": "%5", "TMUX": "/tmp/tmux-501/default,1,0"])
        ])
        let resolver = HostResolver(t3Host: t3Host, processInspector: inspector)

        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        let hotkeyBackend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: hotkeyBackend)
        store.preferencesChanged = { [weak hotkeyCenter] in
            hotkeyCenter?.sync()
        }

        let f19 = try XCTUnwrap(HotkeyShortcut.functionKey(19))
        XCTAssertEqual(hotkeyCenter.bind(f19, to: .t3Sidebar(digit: 3)), .bound(f19))
        XCTAssertTrue(hotkeyBackend.registeredCombos.contains(f19.combo))

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T09:00:00.000Z",
            sessions: [
                // native-both has an OLDER active T3 thread ("t3-active-win") and a NEWER archived thread ("t3-archived-lose")
                Self.makeProcesslessAggregate(id: "claude:native-both", harness: .claude, workspace: projectDir.path),
                // native-only-archived has ONLY an archived T3 thread, and is now running live in tmux (pid 7100)!
                Self.makeAggregateWithPID(id: "claude:native-only-archived", harness: .claude, workspace: projectDir.path, pid: 7100)
            ]
        ))

        let activeWinner = try XCTUnwrap(store.sessions.first { $0.id == "claude:native-both" })
        XCTAssertEqual(activeWinner.host.kind, .t3)
        XCTAssertEqual(activeWinner.host.t3ThreadId, "t3-active-win")
        XCTAssertEqual(activeWinner.externalLink, "t3code://threads/env-cr-1/t3-active-win")

        let resumedInTmux = try XCTUnwrap(store.sessions.first { $0.id == "claude:native-only-archived" })
        XCTAssertEqual(
            resumedInTmux.host,
            .tmux(paneId: "%5", socketPath: "/tmp/tmux-501/default", outerAppBundleId: nil),
            "Archived T3 thread must not hijack a live session resumed in tmux"
        )
        XCTAssertNil(resumedInTmux.externalLink, "Archived T3 thread must not attach a dead t3code:// externalLink")
        XCTAssertFalse(store.canSendHostAction(to: resumedInTmux))

        // 4. Stage hostFilter = .t3 and a pending CommandGate draft, then remove T3 artifacts on disk
        //    and call `store.refreshT3Availability()` -> must resync HotkeyCenter, cancel draft, clear hostFilter, and clear discoveredProjects!
        await store.refreshDiscoveredProjects()
        XCTAssertEqual(store.discoveredProjects.map(\.path), [T3Paths.normalizePath(projectDir.path)])
        store.hostFilter = .t3
        store.selectSession(activeWinner.id)
        store.prepareSend("Pending draft before T3 disappears")
        XCTAssertNotNil(store.intent)

        let customT3Backup = sandbox.appendingPathComponent("t3-backup")
        let userdataBackup = sandbox.appendingPathComponent("userdata-backup")
        try FileManager.default.moveItem(at: customT3, to: customT3Backup)
        try FileManager.default.moveItem(at: userdataDir, to: userdataBackup)
        store.refreshT3Availability()
        await Self.waitUntil(timeout: .seconds(2)) {
            store.discoveredProjects.isEmpty
        }

        XCTAssertFalse(store.isT3Enabled)
        XCTAssertNil(store.hostFilter, "refreshT3Availability() must clear .t3 hostFilter when T3 becomes unavailable")
        XCTAssertNil(store.intent, "refreshT3Availability() must cancel pending CommandGate draft when T3 becomes unavailable")
        XCTAssertFalse(
            hotkeyBackend.registeredCombos.contains(f19.combo),
            "refreshT3Availability() must invoke preferencesChanged so HotkeyCenter unregisters T3 hotkeys"
        )

        // Restore T3 artifacts on disk -> re-registers T3 hotkeys and re-discovers T3 projects!
        try FileManager.default.moveItem(at: customT3Backup, to: customT3)
        try FileManager.default.moveItem(at: userdataBackup, to: userdataDir)
        store.refreshT3Availability()
        await Self.waitUntil(timeout: .seconds(2)) {
            !store.discoveredProjects.isEmpty
        }
        XCTAssertTrue(store.isT3Enabled)
        XCTAssertTrue(hotkeyBackend.registeredCombos.contains(f19.combo))
        XCTAssertEqual(store.discoveredProjects.map(\.path), [T3Paths.normalizePath(projectDir.path)])
    }

    // MARK: - Group 4 (A1 + A3 + B2 + C2 + C5 + C8 + C9.2): Hotkey Recorder Suspension, F21-F24, 97-Key Hygiene & Confirmation Panel

    @MainActor
    func testHotkeyRecorderSuspensionSingleActiveTargetF21ToF24GuidanceAndRetiredProbeAndRefreshTargetsRemoved() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-hotkeys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Retired `--probe` CLI flag is rejected instead of running a no-op stub (`A3`)
        if case .invalidUsage(let usage) = AgentDeckCLI.parseAction(arguments: ["AgentDeck", "--probe", "/tmp/project"]) {
            XCTAssertFalse(usage.contains("--probe <path>"))
        } else {
            XCTFail("Retired --probe CLI flag must return .invalidUsage")
        }

        // 2. F13–F20 accepted natively; F21–F24 accepted when delivered on valid virtual keyCode (<= 0x7E),
        //    and rejected with explicit Carbon F13–F20 range guidance when delivered with keyCode > 0x7E (`A1`)
        for fn in 21...24 {
            let decisionValid = HotkeyShortcut.evaluateRecording(keyCode: 0x6C, modifiers: [], specialFunctionNumber: fn)
            guard case .accepted(let shortcut) = decisionValid else {
                return XCTFail("F\(fn) mapped onto valid Carbon keyCode <= 0x7E must be accepted")
            }
            XCTAssertEqual(shortcut.displayString, "F\(fn)")

            let decisionInvalid = HotkeyShortcut.evaluateRecording(keyCode: 0x80, modifiers: [], specialFunctionNumber: fn)
            if case .rejected(let reason) = decisionInvalid {
                XCTAssertTrue(reason.contains("F\(fn)"))
                XCTAssertTrue(reason.contains("F13–F20"))
            } else {
                XCTFail("F\(fn) with out-of-range keyCode > 0x7E must explain Carbon F13–F20 native range")
            }
        }

        // 3. Recorder suspension (`setRecordingSuspended` / `beginRecording` / `endRecording`) temporarily unregisters
        //    active Carbon EventHotKeyRefs so pressing an already-bound key yields `.inAppDuplicate` instead of firing
        //    the hotkey action, and arming a second recorder target replaces the first (`C2`)
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let router = FakeCRSilentRouter()
        let resolver = StaticCRHostResolver(hosts: [
            "claude:wait-1": .kitty(windowId: "10", listenOn: "unix:/tmp/k")
        ])
        let store = DeckStore(
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T10:00:00.000Z",
            sessions: [Self.makeProcesslessAggregate(id: "claude:wait-1", harness: .claude, workspace: "/tmp/w")]
        ))

        let backend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)
        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        XCTAssertEqual(hotkeyCenter.bind(f13, to: .attentionQueue), .bound(f13))
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // Arming recorder for `.quickSwitcher` suspends Carbon registrations & installs single monitor
        hotkeyCenter.beginRecording(for: .quickSwitcher)
        XCTAssertTrue(hotkeyCenter.isRecordingSuspended)
        XCTAssertEqual(hotkeyCenter.activeRecordingTarget, .quickSwitcher)
        XCTAssertTrue(backend.registeredCombos.isEmpty, "Active Carbon hotkeys must be unregistered while recording")
        XCTAssertTrue(backend.hasKeyDownMonitor)
        XCTAssertFalse(backend.simulatePress(f13), "Pressing already-bound F13 while recording must NOT fire Carbon hotkey")
        XCTAssertEqual(router.jumpCount, 0)

        // Arming another recorder row switches `activeRecordingTarget` atomically to the new row while staying suspended
        hotkeyCenter.beginRecording(for: .toggleDashboard)
        XCTAssertTrue(hotkeyCenter.isRecordingSuspended)
        XCTAssertEqual(hotkeyCenter.activeRecordingTarget, .toggleDashboard)
        XCTAssertTrue(backend.registeredCombos.isEmpty)
        XCTAssertEqual(backend.activeMonitorCount, 1)
        XCTAssertEqual(backend.suspendSymbolicCount, 1)

        // Pressing already-bound F13 via synthetic keyDown restores active Carbon registrations AND surfaces Layer-1 `.inAppDuplicate`
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: f13.keyCode, modifierFlags: [])))
        XCTAssertFalse(hotkeyCenter.isRecordingSuspended)
        XCTAssertNil(hotkeyCenter.activeRecordingTarget)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.resumeSymbolicCount, 1)
        XCTAssertEqual(backend.registeredCombos, [f13.combo], "Ending recording must restore existing Carbon registrations")
        if case .inAppDuplicate(let conflictingTarget, _) = hotkeyCenter.issuesByTarget[.toggleDashboard] {
            XCTAssertEqual(conflictingTarget, .attentionQueue)
        } else {
            XCTFail("Expected .inAppDuplicate conflict feedback when recording F13 onto second target")
        }
        XCTAssertEqual(backend.registeredCombos, [f13.combo])
    }

    @MainActor
    func test97KeyMatrixModifierComboHygieneExplicitOptOutCollisionUrgencyAndLightboxIndependence() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-matrix-\(UUID().uuidString)", isDirectory: true)
        let repoUrgent = sandbox.appendingPathComponent("RepoUrgent", isDirectory: true)
        let repoQuiet = sandbox.appendingPathComponent("RepoQuiet", isDirectory: true)
        try FileManager.default.createDirectory(at: repoUrgent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoQuiet, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Modifier combos (e.g. Opt+Space, Cmd+Shift+1) must NOT auto-infer base typing keys on 97-key matrix,
        //    whereas bare single keys (e.g. Numpad 2) still auto-infer (`C8`)
        let optSpace = HotkeyShortcut(keyCode: UInt16(kVK_Space), modifiers: [.option])
        let cmdShift1 = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .shift])
        let bareNumpad2 = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Keypad2), modifiers: [])
        XCTAssertNil(optSpace.inferredMade90Key, "Modifier combo Opt+Space must not involuntarily light Space key")
        XCTAssertNil(cmdShift1.inferredMade90Key, "Modifier combo Cmd+Shift+1 must not involuntarily light '1' key")
        XCTAssertEqual(bareNumpad2.inferredMade90Key, .numpad2)

        let prefsURL = sandbox.appendingPathComponent("preferences.json")
        let prefStore = PreferenceStore(url: prefsURL)
        let store = DeckStore(persistence: prefStore, defaultProject: nil)

        // Bind Opt+Space to Attention Queue (automatic mode -> no LED lit!)
        XCTAssertTrue(store.edit(.setHotkey(.attentionQueue, optSpace)))

        // Bind bare Numpad 2 to an Anchor with explicit `.disabled` ("不点亮按键") opt-out -> no LED lit even for bare key,
        // and verify JSON persistence round-trip!
        let optOutAnchor = DeckAnchor(
            label: "OptOutBareKey",
            target: .workspace(path: repoUrgent.path, preferredHost: .codexDesktop),
            shortcut: bareNumpad2,
            indicatorKeyMode: .disabled
        )
        XCTAssertNil(optOutAnchor.resolvedMade90Key)
        XCTAssertTrue(store.edit(.upsertAnchor(optOutAnchor)))

        // Two Anchors sharing explicit `.numpad1`: earlier Anchor is urgent (`waiting_input`), later Anchor is `.idle` ->
        // `.numpad1` MUST preserve higher-urgency `waiting_input` rather than being overwritten by later `.idle`!
        let urgentAnchor = DeckAnchor(
            label: "UrgentFirst",
            target: .workspace(path: repoUrgent.path, preferredHost: .codexDesktop),
            shortcut: cmdShift1,
            indicatorKeyMode: .explicit(.numpad1)
        )
        let quietSecondAnchor = DeckAnchor(
            label: "QuietSecond",
            target: .workspace(path: repoQuiet.path, preferredHost: .codexDesktop),
            shortcut: nil,
            indicatorKeyMode: .explicit(.numpad1)
        )
        XCTAssertTrue(store.edit(.upsertAnchor(urgentAnchor)))
        XCTAssertTrue(store.edit(.upsertAnchor(quietSecondAnchor)))

        // Verify backward-compatible JSON round-trip of `.disabled` and `.explicit`
        let reloadedPrefs = PreferenceStore(url: prefsURL).load(defaultProject: nil).value
        XCTAssertEqual(reloadedPrefs.anchors.first(where: { $0.label == "OptOutBareKey" })?.indicatorKeyMode, .disabled)
        XCTAssertEqual(reloadedPrefs.anchors.first(where: { $0.label == "UrgentFirst" })?.indicatorKeyMode, .explicit(.numpad1))

        let waitInst = MonitorInstanceState(
            instanceId: "claude:u1",
            sessionId: "claude:u1",
            harness: .claude,
            primaryState: .waitingInput,
            reason: "permission_approval",
            lifecycle: .alive,
            metadata: .init(cwd: repoUrgent.path, workspaceRoot: repoUrgent.path, title: "Urgent")
        )
        let idleInst = MonitorInstanceState(
            instanceId: "claude:q1",
            sessionId: "claude:q1",
            harness: .claude,
            primaryState: .idle,
            reason: "initialized",
            lifecycle: .alive,
            metadata: .init(cwd: repoQuiet.path, workspaceRoot: repoQuiet.path, title: "Quiet")
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T10:30:00.000Z",
            sessions: [
                MonitorSessionAggregate(sessionId: "claude:u1", harness: .claude, rootInstanceId: "claude:u1", aggregatedState: .waitingInput, instances: [waitInst]),
                MonitorSessionAggregate(sessionId: "claude:q1", harness: .claude, rootInstanceId: "claude:q1", aggregatedState: .idle, instances: [idleInst])
            ]
        ))

        XCTAssertNil(store.surfaceSnapshot.keyColors[.space], "Opt+Space Attention Queue must not light Space key")
        XCTAssertNil(store.surfaceSnapshot.keyColors[.numpad2], "Explicit .disabled opt-out must suppress bare Numpad 2 LED")
        let expectedWaitingColor = DeckColorHex.made90Color(store.surfaceSnapshot.colorHex(for: .waitingInput))
        XCTAssertEqual(
            store.surfaceSnapshot.keyColors[.numpad1],
            expectedWaitingColor,
            "Higher-urgency Anchor state must win when two bindings resolve to the same physical key"
        )

        // 2. Hardware `C5`:
        //    (a) When `keyMatrixEnabled == true` and `nativeAmbient == false`, the 97-key matrix MUST light while
        //        all 201 top ambient LEDs stay `.black` (NOT animated with lightbox colors)!
        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1490_0000,
            vendorID: 0x3854,
            productID: 0x0101,
            manufacturer: "MelGeek",
            product: "MADE90 PW-USB",
            transport: "USB",
            usagePage: 0xFF60,
            usage: 0x61,
            maxInputReportSize: 64,
            maxOutputReportSize: 64,
            maxFeatureReportSize: 0
        )
        let descriptor = Made90DeviceDescriptor(
            id: "fake-made90-c5",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        let clock = SeamTestClock()
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let adapter = Made90LightingAdapter(transport: transport, nowProvider: clock.now)

        XCTAssertFalse(store.preferences.nativeAmbient)
        XCTAssertTrue(store.edit(.keyMatrixBackgroundColor("0B1320")))
        XCTAssertTrue(store.edit(.keyMatrixEnabled(true)))
        adapter.bind(to: store)
        await adapter.syncAndSendNow()

        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertEqual(adapter.snapshot().activeZone, .full)
        let ambientWhenLightboxDisabled = try Ticket4SeamsTests.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertTrue(
            ambientWhenLightboxDisabled.allSatisfy { $0 == .black },
            "201-LED top lightbox must stay .black when nativeAmbient == false and 97-key matrix mode is enabled"
        )
        let keysWhenLightboxDisabled = try XCTUnwrap(Ticket4SeamsTests.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertEqual(keysWhenLightboxDisabled[Made90Key.numpad1.ledIndex], expectedWaitingColor)

        //    (b) Enable `nativeAmbient == true` with `.focus` preset (idle -> `.releaseNative`) and clear all active sessions
        //        so `keyColors` is empty: 97-key quiet background (#0B1320) MUST remain active (`.full(..., ambient: .black)`),
        //        NOT drop to `0x85(0)` factory rainbow!
        XCTAssertTrue(store.edit(.nativeAmbient(true)))
        XCTAssertTrue(store.edit(.applyLightingPreset(.focus)))
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-21T10:35:00.000Z", sessions: []))
        clock.advance(by: .milliseconds(200))
        await adapter.syncAndSendNow()

        XCTAssertTrue(adapter.snapshot().active, "97-key quiet background must stay active during .focus idle")
        XCTAssertEqual(adapter.snapshot().activeZone, .full)
        let idleFocusKeys = try XCTUnwrap(Ticket4SeamsTests.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertTrue(idleFocusKeys.allSatisfy { $0 == Made90Color(r: 0x0B, g: 0x13, b: 0x20) })
        let idleFocusAmbient = try Ticket4SeamsTests.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertTrue(idleFocusAmbient.allSatisfy { $0 == .black })

        adapter.stopSynchronously()
    }

    @MainActor
    func testHostCommandShortcutRejectsStaleRePresentationAndConfirmationPanelHandlesEscCmdReturnAndClickOutside() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-confirm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let t3Spy = SpyCRT3SystemBackend()
        let resolver = StaticCRHostResolver(hosts: [
            "claude:t3-1": .t3(.init(threadId: "t3-thr-1", workspaceRoot: sandbox.path, environmentId: "env-1"))
        ])
        let store = DeckStore(
            t3Host: .noop(availability: .available(), system: t3Spy),
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: sandbox.path,
            hostResolver: resolver,
            hostRouter: FakeCRSilentRouter()
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T11:00:00.000Z",
            sessions: [Self.makeProcesslessAggregate(id: "claude:t3-1", harness: .claude, workspace: sandbox.path)]
        ))

        let cmd0 = store.preferences.commands[0]
        let cmd1 = store.preferences.commands[1]

        // 1. First trigger creates a fresh ActionIntent and returns true
        XCTAssertTrue(store.triggerT3HostCommandShortcut(id: cmd0.id))
        let firstIntent = try XCTUnwrap(store.intent)
        XCTAssertEqual(firstIntent.prompt, cmd0.prompt)

        // 2. Second trigger while firstIntent is still pending MUST return false so AppRuntime/HotkeyCenter
        //    does NOT re-present the stale firstIntent (`C9.2`)!
        XCTAssertFalse(
            store.triggerT3HostCommandShortcut(id: cmd1.id),
            "triggerT3HostCommandShortcut must return false when an older ActionIntent is already awaiting confirmation"
        )
        XCTAssertEqual(store.intent?.id, firstIntent.id)

        // 3. CommandConfirmationPanelController handles Esc (`cancelPending`), click-outside, and ⌘↩ (`confirmAndSend`)
        let panelController = CommandConfirmationPanelController(store: store)
        XCTAssertTrue(panelController.handleKeyEquivalent(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(store.intent, "Esc in CommandConfirmationPanelController must cancel pending ActionIntent")

        // Stage again and dismiss via click-outside point
        XCTAssertTrue(store.triggerT3HostCommandShortcut(id: cmd0.id))
        XCTAssertNotNil(store.intent)
        XCTAssertTrue(
            panelController.handleOutsideClick(atScreenPoint: NSPoint(x: -99_999, y: -99_999), panelFrame: NSRect(x: 100, y: 100, width: 500, height: 360))
        )
        XCTAssertNil(store.intent, "Clicking outside CommandConfirmationPanelController must cancel and dismiss pending draft")

        // Stage cmd1 and confirm via ⌘↩
        XCTAssertTrue(store.triggerT3HostCommandShortcut(id: cmd1.id))
        let secondIntent = try XCTUnwrap(store.intent)
        XCTAssertFalse(
            panelController.handleKeyEquivalent(keyCode: UInt16(kVK_Return), modifiers: []),
            "Bare Return without Command must not accidentally send Host Action"
        )
        XCTAssertNotNil(store.intent)
        XCTAssertTrue(panelController.handleKeyEquivalent(keyCode: UInt16(kVK_Return), modifiers: [.command]))
        await Self.waitUntil(timeout: .seconds(2)) {
            t3Spy.performedPrompts == [cmd1.prompt]
        }
        XCTAssertEqual(secondIntent.prompt, cmd1.prompt)
        XCTAssertEqual(t3Spy.performedPrompts, [cmd1.prompt])
    }

    // MARK: - Group 5: Chronological ISO-8601 Ordering Across Timezones, Effective Attention State & Retired refreshSeconds Stripping

    @MainActor
    func testChronologicalISO8601SortingAcrossTimezonesEffectiveAttentionStateAndRefreshSecondsStripping() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-cr-domain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Legacy preferences containing retired `refreshSeconds` and `hotkeyBindings.refreshWorkspaces`
        //    decode without warnings and strip both keys when saved.
        let prefsURL = sandbox.appendingPathComponent("preferences.json")
        try Data("""
        {
          "projects": [],
          "refreshSeconds": 30,
          "hotkeyBindings": {
            "refreshWorkspaces": {"keyCode": 105, "modifiers": 0}
          }
        }
        """.utf8).write(to: prefsURL)

        let prefStore = PreferenceStore(url: prefsURL)
        let loaded = prefStore.load(defaultProject: nil)
        XCTAssertNil(loaded.warning)
        _ = try prefStore.apply(.openWindowOnLaunch(false), to: loaded.value)

        let savedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: prefsURL)) as? [String: Any]
        )
        XCTAssertNil(savedJSON["refreshSeconds"], "Retired refreshSeconds polling preference must be stripped on save")
        let savedHotkeys = savedJSON["hotkeyBindings"] as? [String: Any]
        XCTAssertNil(savedHotkeys?["refreshWorkspaces"], "Removed refreshWorkspaces hotkey target must be stripped on save")

        // 2. Chronological Date comparison: "2026-12-21T10:05:00.250Z" (10:05 UTC) is 5 minutes NEWER than
        //    "2026-12-21T18:00:00+08:00" (10:00 UTC), even though raw string "18:00" > "10:05"!
        let store = DeckStore(persistence: prefStore, defaultProject: nil)
        let switcher = QuickSwitcherModel(store: store)

        let olderPlus08 = MonitorInstanceState(
            instanceId: "claude:older-tz",
            sessionId: "claude:older-tz",
            harness: .claude,
            primaryState: .waitingInput,
            reason: "user_question",
            lifecycle: .alive,
            stateSince: "2026-12-21T18:00:00+08:00",
            lastSeenAt: "2026-12-21T18:00:00+08:00",
            metadata: .init(cwd: "/tmp/tz-a", title: "Older +08:00")
        )
        let newerUTC = MonitorInstanceState(
            instanceId: "codex:newer-utc",
            sessionId: "codex:newer-utc",
            harness: .codex,
            primaryState: .waitingInput,
            reason: "user_question",
            lifecycle: .alive,
            stateSince: "2026-12-21T10:05:00.250Z",
            lastSeenAt: "2026-12-21T10:05:00.250Z",
            metadata: .init(cwd: "/tmp/tz-b", title: "Newer UTC")
        )

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T10:06:00.000Z",
            sessions: [
                MonitorSessionAggregate(
                    sessionId: "claude:older-tz",
                    harness: .claude,
                    rootInstanceId: "claude:older-tz",
                    aggregatedState: .waitingInput,
                    updatedAt: "2026-12-21T18:00:00+08:00",
                    instances: [olderPlus08]
                ),
                MonitorSessionAggregate(
                    sessionId: "codex:newer-utc",
                    harness: .codex,
                    rootInstanceId: "codex:newer-utc",
                    aggregatedState: .waitingInput,
                    updatedAt: "2026-12-21T10:05:00.250Z",
                    instances: [newerUTC]
                )
            ]
        ))

        XCTAssertEqual(
            store.attentionQueue.map(\.id),
            ["codex:newer-utc", "claude:older-tz"],
            "Attention Queue must sort by parsed Date rather than raw ISO-8601 string comparison"
        )
        XCTAssertEqual(
            store.sessions.map(\.id),
            ["codex:newer-utc", "claude:older-tz"],
            "SessionStateEngine must sort by parsed Date rather than raw ISO-8601 string comparison"
        )
        XCTAssertEqual(
            switcher.results.map(\.id),
            ["codex:newer-utc", "claude:older-tz"],
            "QuickSwitcher must sort by parsed Date rather than raw ISO-8601 string comparison"
        )
    }

    // MARK: - Fixture Helpers

    private static func jsQuoted(_ raw: String) -> String {
        let data = try! JSONEncoder().encode(raw)
        return String(decoding: data, as: UTF8.self)
    }

    private static func writeFakeNodeExecutable(at url: URL, version: String) throws {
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

    private static func writeSyntheticAgentMonitorBundle(at root: URL, bundledNodeVersion: String) throws {
        let fm = FileManager.default
        let files: [String: String] = [
            "package.json": #"{"name":"agent-monitor","version":"1.0.0"}"#,
            "bin/agent-monitor.js": "#!/usr/bin/env node\nconsole.log('ok')\n",
            "src/validators.cjs": "module.exports = {}\n",
            "src/core.js": "export class MonitorCore {}\n",
            "src/harnesses.json": "[]\n",
            "src/serve.js": "export async function serve() {}\n",
            "src/setup/index.js": "export const HARNESSES = ['claude','codex','agy','pi']\n",
            "src/adapters/codex/scan.js": "export async function scan() { return ['v1'] }\n",
            "schemas/v1/common.schema.json": #"{"$id":"v1"}"#,
            "agentdeck-monitor-host.mjs": "#!/usr/bin/env node\nconsole.log('host')\n",
            "node_modules/ajv/package.json": #"{"name":"ajv"}"#
        ]
        for (rel, content) in files {
            let fileURL = root.appendingPathComponent(rel)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: fileURL)
        }
        try writeFakeNodeExecutable(
            at: root.appendingPathComponent("runtime/bin/node"),
            version: bundledNodeVersion
        )
    }

    private static func createMinimalCodexState5DB(
        at path: String,
        threads: [(id: String, rolloutPath: String, cwd: String)]
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "CodeReviewFixesTests", code: 1)
        }
        defer { sqlite3_close(db) }
        let schema = """
        CREATE TABLE threads (
          id TEXT PRIMARY KEY,
          rollout_path TEXT,
          source TEXT,
          thread_source TEXT,
          cwd TEXT,
          model TEXT,
          cli_version TEXT,
          updated_at TEXT,
          history_mode TEXT,
          status TEXT,
          originator TEXT
        );
        CREATE TABLE thread_spawn_edges (
          parent_thread_id TEXT,
          child_thread_id TEXT
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "CodeReviewFixesTests", code: 2)
        }
        for row in threads {
            let sql = """
            INSERT INTO threads (id, rollout_path, source, thread_source, cwd, model, cli_version, updated_at, history_mode, status, originator)
            VALUES ('\(row.id)', '\(row.rolloutPath)', 'cli', 'cli', '\(row.cwd)', 'gpt-5', '0.1.0', '2026-12-21T07:00:02.000Z', 'legacy', 'open', 'codex_cli');
            """
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "CodeReviewFixesTests", code: 3)
            }
        }
    }

    private static func createArchivedVsActiveT3DB(at path: String, activeProjectWorkspace: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "CodeReviewFixesTests", code: 10)
        }
        defer { sqlite3_close(db) }
        let escapedWS = activeProjectWorkspace.replacingOccurrences(of: "'", with: "''")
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
        INSERT INTO projection_projects VALUES ('proj-1', '\(escapedWS)', '2026-12-21T09:00:00Z', NULL, NULL);
        INSERT INTO orchestration_v2_projection_threads VALUES
          ('t3-active-win', 'proj-1', 'Active T3 Thread', '{}', NULL, NULL),
          ('t3-archived-lose', 'proj-1', 'Newer Archived T3 Thread', '{}', '2026-12-21T08:59:00Z', NULL),
          ('t3-only-archived', 'proj-1', 'Archived Historical Thread', '{}', '2026-12-21T08:50:00Z', NULL);
        INSERT INTO orchestration_v2_projection_provider_threads VALUES
          ('t3-active-win', 'native-both', 'claude', '{}', '2026-12-21T08:00:00Z', 1),
          ('t3-archived-lose', 'native-both', 'claude', '{}', '2026-12-21T08:59:00Z', 9),
          ('t3-only-archived', 'native-only-archived', 'claude', '{}', '2026-12-21T08:55:00Z', 2);
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "CodeReviewFixesTests", code: 11)
        }
    }

    private static func makeProcesslessAggregate(
        id: String,
        harness: DeckHarness,
        workspace: String
    ) -> MonitorSessionAggregate {
        let inst = MonitorInstanceState(
            instanceId: id,
            sessionId: id,
            harness: harness,
            primaryState: .working,
            reason: "running",
            lifecycle: .alive,
            process: nil,
            metadata: MonitorInstanceMetadata(cwd: workspace, workspaceRoot: workspace, title: id)
        )
        return MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: .working,
            rootState: .working,
            rootReason: "running",
            instances: [inst]
        )
    }

    // MARK: - Group 9 (C10, C11, C12, C13, C14.2, SettingsSearchIndex): Re-Review Regression Fixes

    @MainActor
    func testWorkspaceHostProbeDoesNotMisclassifyStatusOnlyTerminalsOrBlockMainActor() async throws {
        // C10: Status-only terminal process owns /tmp/repo-ghostty while no multiplexer/IDE owns /tmp/repo-unmatched.
        // Neither workspace may ever be hijacked by an unrelated running IDE!
        let ghosttyPID = 41001
        let inspector = FakeCRProcessInspector(processes: [
            ghosttyPID: .init(
                pid: ghosttyPID,
                ppid: 1,
                routingEnv: ["TERM_PROGRAM": "ghostty"],
                bundleIdentifier: "com.mitchellh.ghostty"
            )
        ])

        let syncProbe = SystemWorkspaceHostProbe(
            processInspector: inspector,
            synchronousRefresh: true,
            listProcessCWDs: { [(pid: ghosttyPID, cwd: "/tmp/repo-ghostty")] },
            listMultiplexerEntries: { [] }
        )
        let ghosttyHost = syncProbe.resolveHost(forWorkspacePath: "/tmp/repo-ghostty")
        XCTAssertEqual(ghosttyHost?.kind, .ghostty)
        XCTAssertEqual(ghosttyHost?.supportsJump, false)
        XCTAssertNil(
            syncProbe.resolveHost(forWorkspacePath: "/tmp/repo-unmatched"),
            "Unmatched workspace must remain nil (status-only), never guessed as an unrelated IDE"
        )

        // C11: Production async probe (synchronousRefresh: false) returns immediately without blocking @MainActor
        // even when subprocess/PID scan takes 250ms, then triggers DeckStore re-projection on completion.
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-c11-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let asyncProbe = SystemWorkspaceHostProbe(
            processInspector: inspector,
            cacheTTL: .seconds(5),
            synchronousRefresh: false,
            listProcessCWDs: {
                Thread.sleep(forTimeInterval: 0.25)
                return []
            },
            listMultiplexerEntries: {
                [
                    .init(
                        workspacePath: "/tmp/repo-wez-async",
                        host: .wezterm(paneId: "99", unixSocket: "/tmp/wez-async.sock")
                    )
                ]
            }
        )
        let resolver = HostResolver(
            t3Host: .unavailable(),
            codexOriginatorReader: .disabled,
            processInspector: inspector,
            workspaceHostProbe: asyncProbe
        )
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )

        let start = ContinuousClock.now
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-22T02:00:00Z",
            sessions: [Self.makeProcesslessAggregate(id: "agy:async-1", harness: .agy, workspace: "/tmp/repo-wez-async")]
        ))
        let elapsed = start.duration(to: ContinuousClock.now)
        XCTAssertLessThan(elapsed, .milliseconds(120), "ingestSnapshot on @MainActor must never block on workspace probe")

        // Background probe completes and triggers re-projection on @MainActor
        let expectedHost = DeckHost.wezterm(paneId: "99", unixSocket: "/tmp/wez-async.sock")
        await Self.waitUntil(timeout: .seconds(2)) {
            store.sessions.first(where: { $0.id == "agy:async-1" })?.host == expectedHost
        }
        XCTAssertEqual(
            store.sessions.first(where: { $0.id == "agy:async-1" })?.host,
            expectedHost
        )
    }

    @MainActor
    func testEndRecordingRestoresSymbolicHotKeysCarbonRegistrationsAndCleanupEvenWhenWindowCloses() async throws {
        // C12: Closing or minimizing Settings calls hotkeyCenter.endRecording() which must synchronously
        // tear down the backend keyDown monitor, pop symbolic hotkey mode, and restore active Carbon registrations.
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-c12-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil
        )
        let backend = FakeHotkeyPlatformBackend()
        let center = HotkeyCenter(store: store, backend: backend)

        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        XCTAssertEqual(center.bind(f13, to: .attentionQueue), HotkeyBindOutcome.bound(f13))
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        center.beginRecording(for: .quickSwitcher)
        XCTAssertTrue(center.isRecordingSuspended)
        XCTAssertTrue(backend.isSymbolicHotKeysSuspended)
        XCTAssertTrue(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.activeMonitorCount, 1)
        XCTAssertTrue(backend.registeredCombos.isEmpty)

        // Simulate windowWillClose / windowDidMiniaturize calling endRecording() unconditionally
        center.endRecording()
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.resumeSymbolicCount, 1)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.activeMonitorCount, 0)
        XCTAssertEqual(backend.removeMonitorCount, 1)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // Standards: SettingsSearchIndex gates T3-only entries when T3 is disabled
        let disabledResults = SettingsSearchIndex.search("t3", includeT3: false).map(\.id)
        XCTAssertFalse(disabledResults.contains("watch-all-t3"))
        XCTAssertFalse(disabledResults.contains("t3-sidebar-hotkeys"))
        XCTAssertTrue(disabledResults.contains("t3-host-integration"))
    }

    func testCallerFingerprintHandlesLoginShellsAndMarksHooksSharedAndDynamicT3CLIDiscoveryWorksPostLaunch() async throws {
        // C13: Verify `callerFingerprint` unwraps `zsh -lc` / `bash -lc` / `/usr/bin/env sh -c` / `fish -c`
        // and that `agent-monitor.js` sets `shared: true` on hook processes (e.g. claude/codex).
        let realNode = try XCTUnwrap(NodeRuntimeResolver.resolve())
        let vendorDir = AgentMonitorRuntimeSync.defaultBundledRuntimeDirectory()
        let processModulePath = vendorDir.appendingPathComponent("src/process.js").path

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: realNode.executablePath)
        proc.arguments = [
            "--input-type=module",
            "-e",
            """
            import fs from 'node:fs';
            import { callerFingerprint } from \(Self.jsQuoted(processModulePath));
            const src = fs.readFileSync(\(Self.jsQuoted(processModulePath)), 'utf8');
            const m = /const TRANSIENT_HOOK_SHELL_RE = (\\/[^\\n]+\\/)/.exec(src);
            if (!m) throw new Error('missing regex');
            const re = eval(m[1]);
            const cases = [
              'sh -c foo',
              '/bin/zsh -lc foo',
              '/bin/bash --login -c foo',
              '/usr/bin/env sh -c foo',
              '/usr/bin/env -S bash -lc foo',
              '/opt/homebrew/bin/fish -c foo'
            ];
            for (const c of cases) {
              if (!re.test(c)) throw new Error('regex failed: ' + c);
            }
            const fp = callerFingerprint(process.ppid);
            if (!fp || fp.shared !== true) throw new Error('expected shared: true by default');
            console.log('OK');
            """
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(proc.terminationStatus, 0, "C13 verification failed: \(errText)")

        // C14.2: T3HostAdapter.live(...) resolves a newly installed `t3` binary post-launch without restart
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("ad-c14-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let binDir = sandbox.appendingPathComponent("custom-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let service = T3HostAdapter.live(
            homeDirectory: sandbox.path,
            environment: ["PATH": binDir.path]
        )
        let missingPath = service.executable
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: missingPath))

        // Now install `t3` into custom-bin AFTER `discover()` was called at launch
        let installedT3 = binDir.appendingPathComponent("t3")
        try "#!/bin/sh\necho '{\"threadId\":\"thr-late\"}'\n".write(to: installedT3, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installedT3.path)

        XCTAssertEqual(T3Paths.normalizePath(service.executable), T3Paths.normalizePath(installedT3.path))
    }

    private static func makeAggregateWithPID(
        id: String,
        harness: DeckHarness,
        workspace: String,
        pid: Int
    ) -> MonitorSessionAggregate {
        let inst = MonitorInstanceState(
            instanceId: id,
            sessionId: id,
            harness: harness,
            primaryState: .working,
            reason: "running",
            lifecycle: .alive,
            process: .init(pid: pid, startedAt: "2026-12-21T08:00:00Z"),
            metadata: MonitorInstanceMetadata(cwd: workspace, workspaceRoot: workspace, title: id)
        )
        return MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: .working,
            rootState: .working,
            rootReason: "running",
            instances: [inst]
        )
    }

    @MainActor
    static func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }
}

// MARK: - Test Doubles for CodeReviewFixesTests

private struct StubWorkspaceHostProbe: WorkspaceHostProbing {
    let mapping: [String: DeckHost]

    func resolveHost(forWorkspacePath workspacePath: String) -> DeckHost? {
        let normalized = T3Paths.normalizePath(workspacePath)
        if let exact = mapping[normalized] {
            return exact
        }
        return mapping
            .filter { key, _ in
                let base = T3Paths.normalizePath(key)
                return base != "/" && normalized.hasPrefix(base + "/")
            }
            .max(by: { $0.key.count < $1.key.count })?
            .value
    }
}

private final class FakeCRProcessInspector: ProcessInspecting, @unchecked Sendable {
    private let processes: [Int: ProcessEnvironmentSnapshot]

    init(processes: [Int: ProcessEnvironmentSnapshot]) {
        self.processes = processes
    }

    func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        processes[pid]
    }
}

@MainActor
private final class FailingDeepLinkHostBackend: HostExecutionBackend, @unchecked Sendable {
    private(set) var attemptedURLs: [URL] = []
    private(set) var cliInvocations: [String] = []

    nonisolated func resolveExecutable(named name: String, candidates: [String]) -> String? {
        "/mock/bin/\(name)"
    }

    nonisolated func runCLI(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) async throws -> HostCommandResult {
        let name = URL(fileURLWithPath: executable).lastPathComponent
        await MainActor.run {
            cliInvocations.append(([name] + arguments).joined(separator: " "))
        }
        return HostCommandResult(exitCode: 0)
    }

    func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool {
        attemptedURLs.append(url)
        // Simulate CLI-only machine where no local T3 Code.app can open t3code://
        return false
    }

    func activateApplication(bundleIdentifier: String) async -> Bool {
        false
    }

    func activateApplication(pid: Int) async -> Bool {
        false
    }
}

private struct StaticCRHostResolver: SessionHostResolving {
    let hosts: [String: DeckHost]

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts(hostsBySessionID: hosts)
    }
}

@MainActor
private final class FakeCRSilentRouter: HostRouting {
    private(set) var jumpCount = 0

    func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        jumpCount += 1
        return .jumped(host: session.host.kind, detail: session.id)
    }

    func jumpToT3Thread(threadId: String, environmentId: String?, fallbackWorkspacePath: String?, t3Enabled: Bool) async -> HostJumpOutcome {
        jumpCount += 1
        return .jumped(host: .t3, detail: threadId)
    }

    func openNewSessionInHost(workspacePath: String, preferredHost: DeckHostKind, t3Enabled: Bool) async -> HostJumpOutcome {
        jumpCount += 1
        return .jumped(host: preferredHost, detail: workspacePath)
    }
}

private final class SpyCRT3SystemBackend: T3SystemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var prompts: [String] = []

    var performedPrompts: [String] {
        lock.withLock { prompts }
    }

    func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? { nil }
    func isExecutableFile(atPath path: String) -> Bool { true }

    func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        let prompt = String(decoding: stdinData ?? Data(), as: UTF8.self)
        lock.withLock { prompts.append(prompt) }
        return SubprocessOutput(
            exitCode: 0,
            stdout: Data(#"{"threadId":"t3-thr-1","delivery":"sent"}"#.utf8)
        )
    }

    @MainActor func activateT3App(fallbackAppURL: URL?) async -> Bool { true }
    @MainActor func isAccessibilityTrusted(prompt: Bool) -> Bool { true }
    @MainActor func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool { true }
}
