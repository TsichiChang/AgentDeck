@testable import AgentDeckCore
import Foundation
import SQLite3
import XCTest

final class Ticket5SeamsTests: XCTestCase {
    // MARK: - Seam 1: Orthogonal DeckHost Model & Read-Only T3 statev2.sqlite Identity Join

    @MainActor
    func testT3ReadOnlySQLiteJoinCorrelatesHarnessesResolvesSubagentLineageDropsArchivedAndNeverOverridesCanonicalSixStates() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t5-seam1-\(UUID().uuidString)", isDirectory: true)
        let userdataDir = sandbox.appendingPathComponent("userdata", isDirectory: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let envID = "6796e045-7936-4835-bc38-63264b17913d"
        try Data("\(envID)\n".utf8).write(to: userdataDir.appendingPathComponent("environment-id"))

        let dbPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        try Self.createT3StateV2Fixture(at: dbPath)

        // 1. Verify orthogonal jumpable vs status-only DeckHost capabilities
        XCTAssertTrue(DeckHost.t3(.init(threadId: "thr-1", environmentId: envID)).supportsJump)
        XCTAssertTrue(DeckHost.codexDesktop(nativeSessionId: "cx-1", workspacePath: "/tmp/proj").supportsJump)
        XCTAssertTrue(DeckHost.tmux(paneId: "%2", socketPath: "/tmp/tmux-501/default", outerAppBundleId: nil).supportsJump)
        XCTAssertTrue(DeckHost.cmux(workspaceId: "workspace:1", paneId: "pane:2", socketPath: nil).supportsJump)
        XCTAssertTrue(DeckHost.wezterm(paneId: "7", unixSocket: "/tmp/wez.sock").supportsJump)
        XCTAssertTrue(DeckHost.kitty(windowId: "12", listenOn: "unix:/tmp/kitty").supportsJump)
        XCTAssertTrue(DeckHost.vscode(workspacePath: "/tmp/proj").supportsJump)
        XCTAssertTrue(DeckHost.cursor(workspacePath: "/tmp/proj").supportsJump)
        XCTAssertTrue(DeckHost.zed(workspacePath: "/tmp/proj").supportsJump)

        for statusHost in [
            DeckHost.statusOnly(kind: .terminalApp),
            DeckHost.statusOnly(kind: .iterm2),
            DeckHost.statusOnly(kind: .ghostty),
            DeckHost.statusOnly(kind: .unknownTerminal, terminalName: "Alacritty")
        ] {
            XCTAssertFalse(statusHost.supportsJump)
            XCTAssertFalse(statusHost.supportsHostActions)
        }

        // 2. Wire single shared T3HostAdapter + HostResolver into DeckStore
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: userdataDir.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let resolver = HostResolver(t3Host: t3Host)
        let prefsStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(
            t3Host: t3Host,
            persistence: prefsStore,
            defaultProject: nil,
            hostResolver: resolver
        )

        // Note: In statev2.sqlite fixture:
        // - "native-claude-top" has T3 pt.status = "idle", while agent-monitor says .waitingInput!
        // - "native-agy-child" belongs to "thread:subagent:child-1" whose rootThreadId = "t3-root-agy" (pt.status = "completed"), while agent-monitor says .working!
        // - "native-codex-ended-active" is an ended process backed by an unarchived T3 thread ("t3-codex-persisted"), agent-monitor says .error!
        // - "native-codex-ended-archived" is an ended process whose T3 thread is archived_at != NULL -> must NOT be retained!
        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T07:00:00.000Z",
            sessions: [
                Self.makeAggregate(
                    sessionId: "claude:native-claude-top",
                    harness: .claude,
                    state: .waitingInput,
                    reason: "permission_approval",
                    lifecycle: .alive,
                    cwd: "/tmp/alpha"
                ),
                Self.makeAggregate(
                    sessionId: "group:agy:swarm-1",
                    harness: .agy,
                    state: .working,
                    reason: "running",
                    lifecycle: .alive,
                    cwd: "/tmp/alpha-wt",
                    instanceId: "agy:native-agy-child"
                ),
                Self.makeAggregate(
                    sessionId: "codex:native-codex-ended-active",
                    harness: .codex,
                    state: .error,
                    reason: "runtime_error",
                    lifecycle: .ended,
                    cwd: "/tmp/alpha"
                ),
                Self.makeAggregate(
                    sessionId: "codex:native-codex-ended-archived",
                    harness: .codex,
                    state: .finished,
                    reason: "exited",
                    lifecycle: .ended,
                    cwd: "/tmp/alpha"
                )
            ]
        )

        store.ingestSnapshot(snapshot)

        // Archived ended T3 thread MUST be dropped; active ended T3 thread MUST be retained
        XCTAssertEqual(
            Set(store.sessions.map(\.id)),
            ["claude:native-claude-top", "group:agy:swarm-1", "codex:native-codex-ended-active"]
        )

        // Canonical 6-state from agent-monitor MUST NEVER be overwritten by T3's status column
        let claudeSession = try XCTUnwrap(store.sessions.first { $0.id == "claude:native-claude-top" })
        XCTAssertEqual(claudeSession.state, .waitingInput)
        XCTAssertEqual(claudeSession.host.kind, .t3)
        XCTAssertEqual(claudeSession.host.t3ThreadId, "t3-top-claude")
        XCTAssertEqual(
            claudeSession.externalLink,
            "t3code://threads/6796e045-7936-4835-bc38-63264b17913d/t3-top-claude"
        )

        // Subagent lineage resolves $.lineage.rootThreadId -> top-level T3 thread deep link
        let agyGroupSession = try XCTUnwrap(store.sessions.first { $0.id == "group:agy:swarm-1" })
        XCTAssertEqual(agyGroupSession.state, .working)
        XCTAssertEqual(agyGroupSession.host.t3ThreadId, "t3-root-agy")
        XCTAssertEqual(
            agyGroupSession.host.deepLink,
            "t3code://threads/6796e045-7936-4835-bc38-63264b17913d/t3-root-agy"
        )

        // Ended session backed by non-archived T3 thread stays persistent and retains canonical .error state
        let endedPersisted = try XCTUnwrap(store.sessions.first { $0.id == "codex:native-codex-ended-active" })
        XCTAssertEqual(endedPersisted.state, .error)
        XCTAssertTrue(endedPersisted.hasPersistentHostEntry)
        XCTAssertEqual(endedPersisted.host.t3ThreadId, "t3-codex-persisted")
    }

    // MARK: - Seam 2: Process Ancestry, KERN_PROCARGS2 Whitelist Parsing, Codex Originator & (pid, startedAt) Caching

    func testHostResolverDistinguishesCodexHostsResolvesTerminalAndEditorMatrixScrubsSecretsAndCachesByPidStartedAt() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t5-seam2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Pure KERN_PROCARGS2 binary parser extracts only whitelisted routing keys and drops secrets
        let procArgsPayload = Self.buildProcArgs2Binary(
            execPath: "/opt/homebrew/bin/claude",
            args: ["claude", "--resume"],
            env: [
                "TMUX=/private/tmp/tmux-501/default,1200,0",
                "TMUX_PANE=%4",
                "CURSOR_TRACE_ID=cur-trace-99",
                "TERM_PROGRAM=vscode",
                "OPENAI_API_KEY=sk-live-secret-12345",
                "ANTHROPIC_API_KEY=sk-ant-secret-67890",
                "GITHUB_TOKEN=ghp_supersecret"
            ]
        )
        let parsed = SysctlProcessInspector.parseProcArgs2(procArgsPayload)
        XCTAssertEqual(parsed.executablePath, "/opt/homebrew/bin/claude")
        XCTAssertEqual(
            parsed.routingEnv,
            [
                "TMUX": "/private/tmp/tmux-501/default,1200,0",
                "TMUX_PANE": "%4",
                "CURSOR_TRACE_ID": "cur-trace-99",
                "TERM_PROGRAM": "vscode"
            ]
        )
        XCTAssertNil(parsed.routingEnv["OPENAI_API_KEY"])
        XCTAssertNil(parsed.routingEnv["ANTHROPIC_API_KEY"])
        XCTAssertNil(parsed.routingEnv["GITHUB_TOKEN"])

        // 2. Codex ~/.codex/state_5.sqlite originator fixture
        let codexDBPath = sandbox.appendingPathComponent("state_5.sqlite").path
        try Self.createCodexState5Fixture(at: codexDBPath)
        let codexReader = CodexSQLiteOriginatorReader(databasePath: codexDBPath)

        // 3. Process tree boundary double covering parent-env inheritance & .app bundle ancestry
        let inspector = FakeProcessInspector(processes: [
            // Codex TUI running inside tmux -> zsh -> iTerm2
            1001: .init(pid: 1001, ppid: 1000, routingEnv: [:]),
            1000: .init(pid: 1000, ppid: 999, routingEnv: ["TMUX": "/tmp/tmux-501/default,800,0", "TMUX_PANE": "%9"]),
            999: .init(pid: 999, ppid: 1, routingEnv: ["TERM_PROGRAM": "iTerm.app"], bundleIdentifier: "com.googlecode.iterm2"),

            // Claude in cmux
            2001: .init(pid: 2001, ppid: 2000, routingEnv: [
                "CMUX_WORKSPACE_ID": "workspace:3",
                "CMUX_PANE_ID": "pane:7",
                "CMUX_SOCKET_PATH": "/tmp/cmux.sock"
            ]),
            2000: .init(pid: 2000, ppid: 1, routingEnv: [:], bundleIdentifier: "com.cmuxterm.app"),

            // AGY in WezTerm (agent scrubbed env; parent zsh holds WEZTERM_PANE + WEZTERM_UNIX_SOCKET)
            3001: .init(pid: 3001, ppid: 3000, routingEnv: [:]),
            3000: .init(pid: 3000, ppid: 2999, routingEnv: [
                "WEZTERM_PANE": "14",
                "WEZTERM_UNIX_SOCKET": "/tmp/wezterm-gui-sock-501"
            ]),
            2999: .init(pid: 2999, ppid: 1, routingEnv: [:], bundleIdentifier: "com.github.wez.wezterm"),

            // Pi in kitty
            4001: .init(pid: 4001, ppid: 1, routingEnv: [
                "KITTY_WINDOW_ID": "22",
                "KITTY_LISTEN_ON": "unix:/tmp/mykitty-999"
            ], bundleIdentifier: "net.kovidgoyal.kitty"),

            // Claude in Cursor (sets BOTH CURSOR_TRACE_ID and TERM_PROGRAM=vscode)
            5001: .init(pid: 5001, ppid: 1, routingEnv: [
                "CURSOR_TRACE_ID": "trace-abc",
                "TERM_PROGRAM": "vscode"
            ]),

            // Claude in VS Code (sets TERM_PROGRAM=vscode, no Cursor markers)
            6001: .init(pid: 6001, ppid: 1, routingEnv: ["TERM_PROGRAM": "vscode"]),

            // Claude in Zed
            7001: .init(pid: 7001, ppid: 1, routingEnv: ["ZED_TERM": "true"]),

            // Status-only terminals: Ghostty, iTerm2 (without tmux), Terminal.app
            8001: .init(pid: 8001, ppid: 1, routingEnv: ["TERM_PROGRAM": "ghostty"], bundleIdentifier: "com.mitchellh.ghostty"),
            8002: .init(pid: 8002, ppid: 1, routingEnv: ["TERM_PROGRAM": "iTerm.app"], bundleIdentifier: "com.googlecode.iterm2"),
            8003: .init(pid: 8003, ppid: 1, routingEnv: ["TERM_PROGRAM": "Apple_Terminal"], bundleIdentifier: "com.apple.Terminal")
        ])

        let resolver = HostResolver(
            t3Host: .noop(),
            codexOriginatorReader: codexReader,
            processInspector: inspector
        )

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T07:10:00.000Z",
            sessions: [
                Self.makeAggregate(sessionId: "codex:cx-desktop-1", harness: .codex, state: .working, cwd: "/tmp/cx-desk"),
                Self.makeAggregate(sessionId: "codex:cx-t3-1", harness: .codex, state: .waitingInput, cwd: "/tmp/cx-t3"),
                Self.makeAggregate(
                    sessionId: "codex:cx-tui-1",
                    harness: .codex,
                    state: .working,
                    cwd: "/tmp/cx-tui",
                    process: .init(pid: 1001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:cmux-1",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/cmux-repo",
                    process: .init(pid: 2001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "agy:wez-1",
                    harness: .agy,
                    state: .working,
                    cwd: "/tmp/wez-repo",
                    process: .init(pid: 3001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "pi:4001:kitty-1",
                    harness: .pi,
                    state: .waitingInput,
                    cwd: "/tmp/kitty-repo",
                    process: .init(pid: 4001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:cursor-1",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/cursor-repo",
                    process: .init(pid: 5001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:vscode-1",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/vscode-repo",
                    process: .init(pid: 6001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:zed-1",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/zed-repo",
                    process: .init(pid: 7001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:ghostty-1",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/ghostty-repo",
                    process: .init(pid: 8001, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:iterm-1",
                    harness: .claude,
                    state: .idle,
                    cwd: "/tmp/iterm-repo",
                    process: .init(pid: 8002, startedAt: "2026-12-21T07:00:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "claude:termapp-1",
                    harness: .claude,
                    state: .finished,
                    cwd: "/tmp/term-repo",
                    process: .init(pid: 8003, startedAt: "2026-12-21T07:00:00Z")
                )
            ]
        )

        let resolved = resolver.resolveHosts(for: snapshot, t3Enabled: true)
        let hosts = resolved.hostsBySessionID

        XCTAssertEqual(hosts["codex:cx-desktop-1"], .codexDesktop(nativeSessionId: "cx-desktop-1", workspacePath: "/tmp/cx-desk"))
        XCTAssertEqual(hosts["codex:cx-desktop-1"]?.deepLink, "codex://threads/cx-desktop-1")
        XCTAssertEqual(hosts["codex:cx-t3-1"]?.kind, .t3)
        XCTAssertEqual(
            hosts["codex:cx-tui-1"],
            .tmux(paneId: "%9", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.googlecode.iterm2")
        )
        XCTAssertEqual(
            hosts["claude:cmux-1"],
            .cmux(workspaceId: "workspace:3", paneId: "pane:7", socketPath: "/tmp/cmux.sock")
        )
        XCTAssertEqual(
            hosts["agy:wez-1"],
            .wezterm(paneId: "14", unixSocket: "/tmp/wezterm-gui-sock-501")
        )
        XCTAssertEqual(
            hosts["pi:4001:kitty-1"],
            .kitty(windowId: "22", listenOn: "unix:/tmp/mykitty-999")
        )
        XCTAssertEqual(hosts["claude:cursor-1"], .cursor(workspacePath: "/tmp/cursor-repo"))
        XCTAssertEqual(hosts["claude:vscode-1"], .vscode(workspacePath: "/tmp/vscode-repo"))
        XCTAssertEqual(hosts["claude:zed-1"], .zed(workspacePath: "/tmp/zed-repo"))

        XCTAssertEqual(hosts["claude:ghostty-1"]?.kind, .ghostty)
        XCTAssertEqual(hosts["claude:ghostty-1"]?.supportsJump, false)
        XCTAssertEqual(hosts["claude:iterm-1"]?.kind, .iterm2)
        XCTAssertEqual(hosts["claude:iterm-1"]?.supportsJump, false)
        XCTAssertEqual(hosts["claude:termapp-1"]?.kind, .terminalApp)
        XCTAssertEqual(hosts["claude:termapp-1"]?.supportsJump, false)

        // 4. Verify (pid, startedAt) caching avoids repeated process inspection on steady-state snapshots,
        //    and invalidates cleanly if a PID is reused with a newer startedAt!
        let callsAfterFirst = inspector.callCount
        XCTAssertGreaterThan(callsAfterFirst, 0)
        _ = resolver.resolveHosts(for: snapshot, t3Enabled: true)
        XCTAssertEqual(inspector.callCount, callsAfterFirst, "Identical (pid, startedAt) must hit O(1) cache with zero sysctl calls")

        inspector.update(pid: 6001, snapshot: .init(pid: 6001, ppid: 1, routingEnv: ["ZED_TERM": "true"]))
        let reusedPidSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T07:11:00.000Z",
            sessions: [
                Self.makeAggregate(
                    sessionId: "claude:reused-pid",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/reused-repo",
                    process: .init(pid: 6001, startedAt: "2026-12-21T07:11:00Z")
                )
            ]
        )
        let afterPidReuse = resolver.resolveHosts(for: reusedPidSnapshot, t3Enabled: true)
        XCTAssertGreaterThan(inspector.callCount, callsAfterFirst)
        XCTAssertEqual(afterPidReuse.hostsBySessionID["claude:reused-pid"], .zed(workspacePath: "/tmp/reused-repo"))
    }

    // MARK: - Seam 3: Deterministic Public CLI / Official Deep-Link Jump Routing & Confirmation-Free Workspace Opener

    @MainActor
    func testHostRouterDispatchesPublicCLIsAndOfficialDeepLinksWithZeroAppleScriptAndOpensNewWorkspaceSessions() async throws {
        let backend = RecordingHostExecutionBackend()
        backend.stubCLIOutput(
            executableSuffix: "/tmux",
            matchingArg: "display-message",
            result: .init(exitCode: 0, stdout: "work\t@3\n")
        )
        backend.stubCLIOutput(
            executableSuffix: "/tmux",
            matchingArg: "list-clients",
            result: .init(exitCode: 0, stdout: "/dev/ttys004\tscratch\t9100\n")
        )
        let router = HostRouter(backend: backend)

        func session(id: String, harness: DeckHarness = .claude, cwd: String = "/tmp/repo", host: DeckHost) -> DeckSession {
            DeckSession(
                sessionId: "\(harness.rawValue):\(id)",
                nativeSessionId: id,
                harness: harness,
                state: .waitingInput,
                cwd: cwd,
                host: host
            )
        }

        // 1. T3 deep link (`t3code://threads/<env>/<thread>`) + `t3 app <workspace>` fallback when threadId not yet flushed
        let t3DeepOutcome = await router.jump(
            to: session(
                id: "s-t3",
                host: .t3(.init(threadId: "thr-42", workspaceRoot: "/tmp/t3-proj", environmentId: "env-uuid-1"))
            ),
            t3Enabled: true
        )
        XCTAssertTrue(t3DeepOutcome.didJump)
        XCTAssertEqual(backend.openedURLs.last?.url.absoluteString, "t3code://threads/env-uuid-1/thr-42")
        XCTAssertEqual(backend.openedURLs.last?.bundleIdentifier, "com.t3tools.t3code")

        let t3FallbackOutcome = await router.jump(
            to: session(
                id: "s-t3-fallback",
                cwd: "/tmp/t3-fallback",
                host: .t3(.init(threadId: nil, workspaceRoot: "/tmp/t3-fallback", environmentId: nil))
            ),
            t3Enabled: true
        )
        XCTAssertTrue(t3FallbackOutcome.didJump)
        XCTAssertEqual(backend.cliCalls.last?.arguments, ["app", "/tmp/t3-fallback"])

        // 2. Codex Desktop official `codex://threads/<nativeSessionId>` deep link
        let codexOutcome = await router.jump(
            to: session(
                id: "cx-native-88",
                harness: .codex,
                cwd: "/tmp/codex-proj",
                host: .codexDesktop(nativeSessionId: "cx-native-88", workspacePath: "/tmp/codex-proj")
            ),
            t3Enabled: true
        )
        XCTAssertTrue(codexOutcome.didJump)
        XCTAssertEqual(backend.openedURLs.last?.url.absoluteString, "codex://threads/cx-native-88")
        XCTAssertEqual(backend.openedURLs.last?.bundleIdentifier, "com.openai.codex")

        // 3. tmux: forwards `-S <socket>`, selects window + pane, switches attached client, and activates outer app
        backend.clearRecorded()
        let tmuxOutcome = await router.jump(
            to: session(
                id: "s-tmux",
                host: .tmux(paneId: "%9", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.github.wez.wezterm")
            ),
            t3Enabled: true
        )
        XCTAssertTrue(tmuxOutcome.didJump)
        XCTAssertTrue(backend.cliCalls.contains { $0.arguments == ["-S", "/tmp/tmux-501/default", "select-window", "-t", "@3"] })
        XCTAssertTrue(backend.cliCalls.contains { $0.arguments == ["-S", "/tmp/tmux-501/default", "select-pane", "-t", "%9"] })
        XCTAssertTrue(backend.cliCalls.contains { $0.arguments == ["-S", "/tmp/tmux-501/default", "switch-client", "-c", "/dev/ttys004", "-t", "work"] })
        XCTAssertEqual(backend.activatedBundles.last, "com.github.wez.wezterm")

        // 4. cmux: selects workspace + focuses pane (forwarding CMUX_SOCKET_PATH)
        backend.clearRecorded()
        let cmuxOutcome = await router.jump(
            to: session(
                id: "s-cmux",
                host: .cmux(workspaceId: "workspace:2", paneId: "pane:5", socketPath: "/tmp/cmux.sock")
            ),
            t3Enabled: true
        )
        XCTAssertTrue(cmuxOutcome.didJump)
        XCTAssertEqual(
            backend.cliCalls.map(\.arguments),
            [
                ["select-workspace", "--workspace", "workspace:2"],
                ["focus-pane", "--pane", "pane:5", "--workspace", "workspace:2"]
            ]
        )
        XCTAssertEqual(backend.cliCalls.first?.environmentOverrides["CMUX_SOCKET_PATH"], "/tmp/cmux.sock")
        XCTAssertEqual(backend.activatedBundles.last, "com.cmuxterm.app")

        // 5. WezTerm: forwards WEZTERM_UNIX_SOCKET in environment + activates pane + activates app
        backend.clearRecorded()
        let wezOutcome = await router.jump(
            to: session(
                id: "s-wez",
                host: .wezterm(paneId: "14", unixSocket: "/tmp/wezterm-gui-sock-501")
            ),
            t3Enabled: true
        )
        XCTAssertTrue(wezOutcome.didJump)
        XCTAssertEqual(backend.cliCalls.first?.arguments, ["cli", "activate-pane", "--pane-id", "14"])
        XCTAssertEqual(backend.cliCalls.first?.environmentOverrides["WEZTERM_UNIX_SOCKET"], "/tmp/wezterm-gui-sock-501")
        XCTAssertEqual(backend.activatedBundles.last, "com.github.wez.wezterm")

        // 6. kitty: `kitten @ --to <KITTY_LISTEN_ON> focus-window --match id:<id>` + activates app
        backend.clearRecorded()
        let kittyOutcome = await router.jump(
            to: session(
                id: "s-kitty",
                host: .kitty(windowId: "22", listenOn: "unix:/tmp/mykitty-999")
            ),
            t3Enabled: true
        )
        XCTAssertTrue(kittyOutcome.didJump)
        XCTAssertEqual(
            backend.cliCalls.first?.arguments,
            ["@", "--to", "unix:/tmp/mykitty-999", "focus-window", "--match", "id:22"]
        )
        XCTAssertEqual(backend.activatedBundles.last, "net.kovidgoyal.kitty")

        // 7. VS Code, Cursor, Zed public CLIs
        backend.clearRecorded()
        let codeOutcome = await router.jump(to: session(id: "s-code", cwd: "/tmp/ws-code", host: .vscode(workspacePath: "/tmp/ws-code")), t3Enabled: true)
        let cursorOutcome = await router.jump(to: session(id: "s-cur", cwd: "/tmp/ws-cur", host: .cursor(workspacePath: "/tmp/ws-cur")), t3Enabled: true)
        let zedOutcome = await router.jump(to: session(id: "s-zed", cwd: "/tmp/ws-zed", host: .zed(workspacePath: "/tmp/ws-zed")), t3Enabled: true)
        XCTAssertTrue(codeOutcome.didJump && cursorOutcome.didJump && zedOutcome.didJump)
        XCTAssertEqual(
            backend.cliCalls.map { ($0.executable, $0.arguments) }.map { "\($0.0)|\($0.1.joined(separator: " "))" },
            [
                "/mock/bin/code|-r /tmp/ws-code",
                "/mock/bin/cursor|-r /tmp/ws-cur",
                "/mock/bin/zed|/tmp/ws-zed"
            ]
        )

        // 8. Unsupported status-only terminal: deterministic no-op with clear Chinese UI hint and ZERO side effects!
        backend.clearRecorded()
        let statusOnlyOutcome = await router.jump(
            to: session(id: "s-iterm", host: .statusOnly(kind: .iterm2, terminalName: "iTerm2")),
            t3Enabled: true
        )
        XCTAssertFalse(statusOnlyOutcome.didJump)
        XCTAssertEqual(statusOnlyOutcome, .statusOnly(hostName: "iTerm2", message: "仅可查看状态，请在原应用中打开会话。"))
        XCTAssertTrue(backend.cliCalls.isEmpty)
        XCTAssertTrue(backend.openedURLs.isEmpty)
        XCTAssertTrue(backend.activatedBundles.isEmpty)

        // 9. Confirmation-free empty-workspace new-session opener for Ticket #6 Anchors (`t3 app` & `codex app`)
        backend.clearRecorded()
        let openInT3 = await router.openNewSessionInHost(
            workspacePath: "/tmp/anchor-alpha",
            preferredHost: .t3,
            t3Enabled: true
        )
        let openInCodex = await router.openNewSessionInHost(
            workspacePath: "/tmp/anchor-beta",
            preferredHost: .codexDesktop,
            t3Enabled: false
        )
        XCTAssertTrue(openInT3.didJump)
        XCTAssertTrue(openInCodex.didJump)
        XCTAssertEqual(
            backend.cliCalls.map { "\($0.executable)|\($0.arguments.joined(separator: " "))" },
            [
                "/mock/bin/t3|app /tmp/anchor-alpha",
                "/mock/bin/codex|app /tmp/anchor-beta"
            ]
        )
    }

    // MARK: - Seam 4: T3 Availability Auto-Detection, Manual Override, Co-Display & Host Filtering

    @MainActor
    func testT3AvailabilityAutoDetectionManualSettingsToggleCoDisplayAndHostFiltering() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t5-seam4-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let fakeApps = sandbox.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeApps, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Clean sandbox with no T3 artifacts -> auto-detects unavailable
        let emptyAdapter = T3HostAdapter(
            homeDirectory: fakeHome.path,
            environment: ["PATH": "/nonexistent"],
            applicationDirectories: [fakeApps.path],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let emptySnap = emptyAdapter.detectAvailability()
        XCTAssertFalse(emptySnap.isAvailable)
        XCTAssertNil(emptySnap.cliExecutablePath)
        XCTAssertNil(emptySnap.appBundlePath)
        XCTAssertNil(emptySnap.userdataDirectoryPath)

        // 2. Populate `T3 Code (Beta).app`, `~/.local/bin/t3`, and `~/.t3/userdata/environment-id` + `statev2.sqlite`
        let betaAppDir = fakeApps.appendingPathComponent("T3 Code (Beta).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: betaAppDir, withIntermediateDirectories: true)
        let cliURL = fakeHome.appendingPathComponent(".local/bin/t3")
        try FileManager.default.createDirectory(at: cliURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliURL.path)

        let userdataDir = fakeHome.appendingPathComponent(".t3/userdata", isDirectory: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        try Data("env-auto-77\n".utf8).write(to: userdataDir.appendingPathComponent("environment-id"))
        let t3DBPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        try Self.createT3StateV2Fixture(at: t3DBPath)

        let presentAdapter = T3HostAdapter(
            homeDirectory: fakeHome.path,
            environment: ["PATH": "/nonexistent"],
            applicationDirectories: [fakeApps.path],
            cliSearchPaths: [cliURL.path],
            system: NoopT3SystemBackend()
        )
        let detected = presentAdapter.detectAvailability()
        XCTAssertTrue(detected.isAvailable)
        XCTAssertEqual(detected.cliExecutablePath, T3Paths.normalizePath(cliURL.path))
        XCTAssertEqual(detected.appBundlePath, T3Paths.normalizePath(fakeApps.appendingPathComponent("T3 Code (Beta).app").path))
        XCTAssertEqual(detected.environmentId, "env-auto-77")

        // 3. Co-display T3 and non-T3 sessions side-by-side & filter by Host in DeckStore + MenuBarPopover
        let inspector = FakeProcessInspector(processes: [
            3100: .init(pid: 3100, ppid: 1, routingEnv: ["TMUX_PANE": "%1", "TMUX": "/tmp/tmux-501/default,10,0"]),
            3200: .init(pid: 3200, ppid: 1, routingEnv: ["CURSOR_TRACE_ID": "cur-1", "TERM_PROGRAM": "vscode"])
        ])
        let resolver = HostResolver(
            t3Host: presentAdapter,
            processInspector: inspector
        )
        let prefsURL = sandbox.appendingPathComponent("preferences.json")
        let store = DeckStore(
            t3Host: presentAdapter,
            persistence: PreferenceStore(url: prefsURL),
            defaultProject: nil,
            hostResolver: resolver
        )
        XCTAssertTrue(store.isT3Enabled, "Auto-detected T3 installation enables T3 integration by default")

        let mixedSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T08:00:00.000Z",
            sessions: [
                Self.makeAggregate(sessionId: "claude:native-claude-top", harness: .claude, state: .waitingInput, cwd: "/tmp/alpha"),
                Self.makeAggregate(sessionId: "codex:native-codex-ended-active", harness: .codex, state: .error, lifecycle: .ended, cwd: "/tmp/alpha"),
                Self.makeAggregate(
                    sessionId: "claude:tmux-live",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/beta",
                    process: .init(pid: 3100, startedAt: "2026-12-21T07:50:00Z")
                ),
                Self.makeAggregate(
                    sessionId: "agy:cursor-live",
                    harness: .agy,
                    state: .working,
                    cwd: "/tmp/gamma",
                    process: .init(pid: 3200, startedAt: "2026-12-21T07:55:00Z")
                )
            ]
        )
        store.ingestSnapshot(mixedSnapshot)

        // All 4 sessions (2 T3 + 1 tmux + 1 Cursor) co-display side-by-side
        XCTAssertEqual(store.sessions.count, 4)
        XCTAssertEqual(store.activeHostKinds, [.t3, .tmux, .cursor])

        // Filter Dashboard by Host
        store.hostFilter = .tmux
        XCTAssertEqual(store.visible.map(\.id), ["claude:tmux-live"])
        store.hostFilter = .t3
        XCTAssertEqual(Set(store.visible.map(\.id)), ["claude:native-claude-top", "codex:native-codex-ended-active"])
        store.hostFilter = nil
        XCTAssertEqual(store.visible.count, 4)

        // Filter MenuBar Popover by Host & reset via Escape
        let popover = PopoverInteractionModel()
        popover.selectedHostKind = .cursor
        XCTAssertEqual(popover.visibleSessions(in: store).map(\.id), ["agy:cursor-live"])
        XCTAssertTrue(popover.handleEscape(), "Escape clears active Host filter in MenuBar popover")
        XCTAssertNil(popover.selectedHostKind)

        // 4. Manual toggle in Settings disables T3 integration, persists across reload, and drops ended T3-only persistent entries
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        XCTAssertFalse(store.isT3Enabled)
        XCTAssertFalse(
            store.sessions.contains { $0.id == "codex:native-codex-ended-active" },
            "Turning off T3 integration drops ended T3-persisted sessions while keeping live sessions"
        )
        XCTAssertEqual(PreferenceStore(url: prefsURL).load(defaultProject: nil).value.t3IntegrationEnabled, false)

        // SettingsSearchIndex exposes T3 Host integration toggle
        XCTAssertTrue(SettingsSearchIndex.search("t3 宿主").contains { $0.id == "t3-host-integration" })
    }

    // MARK: - Seam 5: Optional Host Action Convergence, Auto-Jump on Start/Send & Host-Action Gating

    @MainActor
    func testHostActionConvergenceAutoJumpsOnConfirmedT3StartAndSendAndGatesHostActionsForNonT3OrDisabledT3() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t5-seam5-\(UUID().uuidString)", isDirectory: true)
        let userdataDir = sandbox.appendingPathComponent("userdata", isDirectory: true)
        let alphaWorkspace = sandbox.appendingPathComponent("alpha-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: alphaWorkspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let envID = "env-act-01"
        try Data("\(envID)\n".utf8).write(to: userdataDir.appendingPathComponent("environment-id"))
        try Self.createT3StateV2Fixture(at: userdataDir.appendingPathComponent("statev2.sqlite").path)

        // Real executable script verifying exact argv + stdin for `t3 thread send` and `t3 thread start`
        let fakeT3CLI = sandbox.appendingPathComponent("fake-t3")
        let logFile = sandbox.appendingPathComponent("t3-invocations.log")
        let cliScript = """
        #!/bin/sh
        set -eu
        prompt=$(/bin/cat)
        printf '%s|%s\\n' "$*" "$prompt" >> '\(logFile.path)'
        if [ "$1" = "thread" ] && [ "$2" = "send" ]; then
          printf '{"threadId":"%s","delivery":"sent"}\\n' "$4"
          exit 0
        fi
        if [ "$1" = "thread" ] && [ "$2" = "start" ]; then
          printf '{"threadId":"t3-created-thread-99","projectId":"proj-alpha","runId":"run-1"}\\n'
          exit 0
        fi
        exit 2
        """
        try Data(cliScript.utf8).write(to: fakeT3CLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeT3CLI.path)

        let backend = RecordingHostExecutionBackend()
        let router = HostRouter(backend: backend)
        let inspector = FakeProcessInspector(processes: [
            4100: .init(pid: 4100, ppid: 1, routingEnv: ["TMUX_PANE": "%2", "TMUX": "/tmp/tmux-501/default,1,0"])
        ])
        let t3Host = T3HostAdapter(
            userdataDirectoryPath: userdataDir.path,
            executable: fakeT3CLI.path,
            applicationDirectories: [],
            cliSearchPaths: [fakeT3CLI.path]
        )
        let resolver = HostResolver(
            t3Host: t3Host,
            processInspector: inspector
        )
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: alphaWorkspace.path,
            hostResolver: resolver,
            hostRouter: router
        )

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T09:00:00.000Z",
            sessions: [
                Self.makeAggregate(sessionId: "claude:native-claude-top", harness: .claude, state: .waitingInput, cwd: alphaWorkspace.path),
                Self.makeAggregate(
                    sessionId: "claude:tmux-only",
                    harness: .claude,
                    state: .working,
                    cwd: alphaWorkspace.path,
                    process: .init(pid: 4100, startedAt: "2026-12-21T08:50:00Z")
                )
            ]
        )
        store.ingestSnapshot(snapshot)

        let t3Session = try XCTUnwrap(store.sessions.first { $0.id == "claude:native-claude-top" })
        let tmuxSession = try XCTUnwrap(store.sessions.first { $0.id == "claude:tmux-only" })
        let alphaProject = try XCTUnwrap(store.preferences.projects.first)

        // 1. Capabilities when T3 is enabled
        XCTAssertEqual(store.availableTabs, [.dashboard, .commands, .lighting])
        XCTAssertTrue(store.canCreateNewT3Session)
        XCTAssertTrue(store.canSendHostAction(to: t3Session))
        XCTAssertFalse(store.canSendHostAction(to: tmuxSession))

        // 2. Confirmation-free `t3 app <workspace>` via store.openNewSessionInHost
        backend.clearRecorded()
        let wsOpenOutcome = await store.openNewSessionInHost(workspacePath: alphaProject.path, preferredHost: .t3)
        XCTAssertTrue(wsOpenOutcome.didJump)
        XCTAssertNil(store.intent, "t3 app workspace open must be confirmation-free")
        XCTAssertEqual(backend.cliCalls.last?.arguments, ["app", T3Paths.normalizePath(alphaProject.path)])

        // 3. CommandGate-confirmed `t3 thread send` targets T3 `threadId` ("t3-top-claude") and auto-jumps on success
        backend.clearRecorded()
        store.selectSession(t3Session.id)
        XCTAssertTrue(store.canUseQuickCommandsOnSelection)
        store.prepareSend("Review latest commit")
        let sendIntent = try XCTUnwrap(store.intent)
        if case .existing(let targetThreadID, _, _) = sendIntent.target {
            XCTAssertEqual(targetThreadID, "t3-top-claude", "Must send to T3 threadId, never raw Claude nativeSessionId")
        } else {
            XCTFail("Expected .existing target")
        }

        store.confirm(sendIntent)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) {
            !store.isSending && backend.openedURLs.contains { $0.url.absoluteString == "t3code://threads/env-act-01/t3-top-claude" }
        }
        XCTAssertEqual(backend.openedURLs.last?.url.absoluteString, "t3code://threads/env-act-01/t3-top-claude")

        // 4. CommandGate-confirmed `t3 thread start` parses returned new threadId and auto-jumps to it
        backend.clearRecorded()
        store.prepareNew(project: alphaProject, prompt: "Implement new spec")
        let startIntent = try XCTUnwrap(store.intent)
        store.confirm(startIntent)
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(3)) {
            !store.isSending && backend.openedURLs.contains { $0.url.absoluteString == "t3code://threads/env-act-01/t3-created-thread-99" }
        }
        XCTAssertEqual(backend.openedURLs.last?.url.absoluteString, "t3code://threads/env-act-01/t3-created-thread-99")

        let invocationLog = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertTrue(invocationLog.contains("thread send --json t3-top-claude -|Review latest commit"))
        XCTAssertTrue(invocationLog.contains("thread start --json \(T3Paths.normalizePath(alphaProject.path)) -|Implement new spec"))

        // 5. Viewing a non-T3 session hides/blocks Host Actions (`canUseQuickCommandsOnSelection == false`, `prepareSend` rejected)
        store.selectSession(tmuxSession.id)
        XCTAssertFalse(store.canUseQuickCommandsOnSelection)
        store.prepareSend("Must not send to tmux")
        XCTAssertNil(store.intent)
        store.input(.command(0))
        XCTAssertNil(store.intent)

        // 6. Disabling T3 integration hides `Commands` tab and blocks `prepareNew` + `t3 app`
        backend.clearRecorded()
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        XCTAssertEqual(store.availableTabs, [.dashboard, .lighting])
        XCTAssertFalse(store.canCreateNewT3Session)
        XCTAssertFalse(store.canUseQuickCommandsOnSelection)
        store.prepareNew(project: alphaProject, prompt: "Blocked while T3 disabled")
        XCTAssertNil(store.intent)
        let disabledOpen = await store.openNewSessionInHost(workspacePath: alphaProject.path, preferredHost: .t3)
        XCTAssertFalse(disabledOpen.didJump)
        XCTAssertTrue(backend.cliCalls.isEmpty)
    }

    // MARK: - Seam 6: Single WAL-Cached T3HostAdapter Snapshot & Host-Agnostic Lineage Metadata

    @MainActor
    func testSharedT3HostAdapterServesIdentityCatalogAndProjectsFromSingleWALCachedSnapshot() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t5-wal-cache-\(UUID().uuidString)", isDirectory: true)
        let userdataDir = sandbox.appendingPathComponent("userdata", isDirectory: true)
        let projA = sandbox.appendingPathComponent("RepoA", isDirectory: true)
        let projB = sandbox.appendingPathComponent("RepoB", isDirectory: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        try "env-wal-1\n".write(to: userdataDir.appendingPathComponent("environment-id"), atomically: true, encoding: .utf8)
        let dbPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        try Self.createT3StateV2Fixture(at: dbPath)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let escapedA = projA.path.replacingOccurrences(of: "'", with: "''")
        let escapedB = projB.path.replacingOccurrences(of: "'", with: "''")
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            UPDATE projection_projects SET workspace_root = '\(escapedA)' WHERE project_id = 'proj-alpha';
            """, nil, nil, nil), SQLITE_OK)

        let t3Host = T3HostAdapter(
            userdataDirectoryPath: userdataDir.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let resolver = HostResolver(t3Host: t3Host)
        let store = DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: sandbox.appendingPathComponent("preferences.json")),
            defaultProject: nil,
            hostResolver: resolver
        )
        XCTAssertEqual(t3Host.databaseOpenCount, 0)

        // 1. Ingest snapshot -> HostResolver opens statev2.sqlite ONCE to resolve T3 thread identity.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T07:00:00.000Z",
            sessions: [
                Self.makeAggregate(sessionId: "claude:native-claude-top", harness: .claude, state: .working, cwd: projA.path)
            ]
        ))
        XCTAssertEqual(t3Host.databaseOpenCount, 1)
        XCTAssertEqual(store.sessions.first?.host.t3ThreadId, "t3-top-claude")

        // 2. Reading projects via DeckStore + direct readProjects() + repeated identityCatalog() MUST hit the same
        //    WAL-cached snapshot with ZERO additional SQLite opens while DB + WAL are unchanged!
        await store.refreshDiscoveredProjects()
        XCTAssertEqual(store.discoveredProjects.map(\.path), [T3Paths.normalizePath(projA.path)])
        XCTAssertEqual(t3Host.readProjects().map(\.path), [T3Paths.normalizePath(projA.path)])
        XCTAssertEqual(t3Host.identityCatalog().match(harness: .claude, nativeSessionIDs: ["native-claude-top"])?.identity.threadId, "t3-top-claude")
        XCTAssertEqual(t3Host.databaseOpenCount, 1, "Identity catalog and projection_projects must share one WAL-cached SQLite open")
        XCTAssertFalse(t3Host.needsRefresh)

        // 3. Mutate statev2.sqlite in WAL mode -> needsRefresh flips true and a single reload updates BOTH projects & threads!
        XCTAssertEqual(sqlite3_exec(db, """
            INSERT INTO projection_projects VALUES
              ('proj-beta', 'Beta', '\(escapedB)', '2026-12-21T07:05:00Z', NULL, NULL, '[]');
            UPDATE orchestration_v2_projection_threads
              SET title = 'Claude Updated Title' WHERE thread_id = 't3-top-claude';
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(t3Host.needsRefresh)

        await store.refreshDiscoveredProjects()
        XCTAssertEqual(t3Host.databaseOpenCount, 2, "WAL mutation must trigger exactly one combined SQLite reload")
        XCTAssertEqual(
            store.discoveredProjects.map(\.path),
            [T3Paths.normalizePath(projB.path), T3Paths.normalizePath(projA.path)]
        )
        // Even though listProjects() already reloaded the shared WAL cache to generation 2, HostResolver
        // still reports hasVisitChanges == true until it consumes generation 2 (with zero extra SQLite opens)!
        XCTAssertTrue(resolver.hasVisitChanges)
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T07:05:00.000Z",
            sessions: [
                Self.makeAggregate(sessionId: "claude:native-claude-top", harness: .claude, state: .working, cwd: projA.path)
            ]
        ))
        XCTAssertFalse(resolver.hasVisitChanges)
        XCTAssertEqual(store.sessions.first?.title, "Claude Updated Title")
        XCTAssertEqual(t3Host.databaseOpenCount, 2)

        // 4. Verify Host-agnostic DeckHost.lineageMetadata drives DeckSession.branchLabel cleanly
        let topSession = DeckSession(
            sessionId: "claude:top",
            state: .working,
            host: .t3(.init(threadId: "t1", sourceThreadId: "t1"))
        )
        XCTAssertNil(topSession.branchLabel)
        let subagentSession = DeckSession(
            sessionId: "claude:sub",
            state: .working,
            host: .t3(.init(threadId: "t1", sourceThreadId: "sub-1"))
        )
        XCTAssertEqual(subagentSession.branchLabel, "子代理")
        let forkSession = DeckSession(
            sessionId: "claude:fork",
            state: .working,
            host: .t3(.init(threadId: "t2", sourceThreadId: "t2", forkedFromThreadId: "t1", forkedFromTitle: "Main"))
        )
        XCTAssertEqual(forkSession.branchLabel, "分支 · 来自 Main")
        let forkSubagent = DeckSession(
            sessionId: "claude:fork-sub",
            state: .working,
            host: .t3(.init(threadId: "t2", sourceThreadId: "sub-2", forkedFromThreadId: "t1", forkedFromTitle: "Main"))
        )
        XCTAssertEqual(forkSubagent.branchLabel, "分支子代理 · 来自 Main")
    }

    // MARK: - Seam 7 (C8): Authoritative HostDescriptor Registry, Shared Darwin Ancestry/CLI Locator & Local-Substitutable Codex Reader

    @MainActor
    func testHostDescriptorSingleSourceOfTruthAcrossModelsResolverAndRouter() async throws {
        // 1. Every DeckHostKind has an authoritative HostDescriptor entry with consistent metadata
        XCTAssertEqual(Set(HostDescriptor.all.keys), Set(DeckHostKind.allCases))
        for kind in DeckHostKind.allCases {
            let desc = kind.descriptor
            XCTAssertEqual(desc.kind, kind)
            XCTAssertEqual(kind.displayName, desc.displayName)
            XCTAssertEqual(kind.shortLabel, desc.shortLabel)
            XCTAssertEqual(kind.bundleIdentifier, desc.primaryBundleIdentifier)
            XCTAssertEqual(kind.supportsJumpByDefault, desc.supportsJumpByDefault)
            XCTAssertEqual(kind.supportsEmptyWorkspaceLaunch, desc.supportsEmptyWorkspaceLaunch)
            XCTAssertEqual(kind.supportsHostActions, desc.supportsHostActions)
            if kind.supportsJumpByDefault {
                XCTAssertNotNil(desc.cli, "\(kind) supports jump and must declare its public CLI spec in HostDescriptor")
            }
        }

        // 2. T3Paths delegates directly to DeckHostKind.t3.descriptor
        XCTAssertEqual(T3Paths.bundleIdentifier, DeckHostKind.t3.bundleIdentifier)
        XCTAssertEqual(T3Paths.candidateBundleIdentifiers, DeckHostKind.t3.descriptor.allBundleIdentifiers)
        XCTAssertTrue(DeckHostKind.t3.descriptor.matchesBundleIdentifier("com.t3tools.t3code"))
        XCTAssertTrue(DeckHostKind.t3.descriptor.matchesBundleIdentifier("com.t3tools.t3code.beta"))
        XCTAssertTrue(DeckHostKind.t3.descriptor.matchesBundleIdentifier("com.t3tools.t3code-beta"))
        XCTAssertFalse(DeckHostKind.t3.descriptor.matchesBundleIdentifier("com.t3tools.t3code2"))
        XCTAssertTrue(DeckHostKind.t3.descriptor.matchesAppName("T3 Code (Beta).app"))
        XCTAssertEqual(HostDescriptor.descriptor(matchingBundleIdentifier: "com.t3tools.t3code.beta")?.kind, .t3)
        XCTAssertEqual(HostDescriptor.descriptor(matchingBundleIdentifier: "com.microsoft.VSCodeInsiders")?.kind, .vscode)
        XCTAssertEqual(HostDescriptor.descriptor(matchingBundleIdentifier: "dev.zed.Zed-Preview")?.kind, .zed)

        // 3. Outer-terminal bundle registry & KERN_PROCARGS2 env whitelist stay unified
        for expectedOuter in [
            "com.github.wez.wezterm",
            "net.kovidgoyal.kitty",
            "com.cmuxterm.app",
            "com.googlecode.iterm2",
            "com.mitchellh.ghostty",
            "com.apple.Terminal",
            "io.appmakes.otty",
            "org.alacritty",
            "dev.warp.Warp-Stable",
            "dev.warp.Warp-Preview",
            "com.todesktop.230313mzl4w4u92",
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
            "dev.zed.Zed",
            "dev.zed.Zed-Preview"
        ] {
            XCTAssertTrue(
                HostDescriptor.isKnownOuterTerminalBundle(expectedOuter),
                "\(expectedOuter) must be recognized as an outer terminal container"
            )
        }
        XCTAssertFalse(HostDescriptor.isKnownOuterTerminalBundle("com.t3tools.t3code"))
        XCTAssertFalse(HostDescriptor.isKnownOuterTerminalBundle("com.openai.codex"))
        XCTAssertEqual(SysctlProcessInspector.whitelistedEnvKeys, HostDescriptor.whitelistedRoutingEnvKeys)
        XCTAssertTrue(HostDescriptor.whitelistedRoutingEnvKeys.contains("TMUX_PANE"))
        XCTAssertTrue(HostDescriptor.whitelistedRoutingEnvKeys.contains("WEZTERM_PANE"))
        XCTAssertTrue(HostDescriptor.whitelistedRoutingEnvKeys.contains("TERM_PROGRAM"))
        XCTAssertTrue(HostDescriptor.whitelistedRoutingEnvKeys.contains("__CFBundleIdentifier"))

        // 4. HostResolver classifies alternate editor bundles and additional recognized outer terminals from HostDescriptor
        let inspector = FakeProcessInspector(processes: [
            9101: .init(pid: 9101, ppid: 9100, routingEnv: ["TMUX_PANE": "%11", "TMUX": "/tmp/tmux-501/default,1,0"]),
            9100: .init(pid: 9100, ppid: 1, bundleIdentifier: "dev.warp.Warp-Preview"),
            9102: .init(pid: 9102, ppid: 1, bundleIdentifier: "com.microsoft.VSCodeInsiders"),
            9103: .init(pid: 9103, ppid: 1, bundleIdentifier: "dev.zed.Zed-Preview"),
            9104: .init(pid: 9104, ppid: 1, routingEnv: ["TERM_PROGRAM": "alacritty"]),
            9105: .init(pid: 9105, ppid: 1, routingEnv: ["TERM_PROGRAM": "WarpTerminal"]),
            9106: .init(pid: 9106, ppid: 1, bundleIdentifier: "io.appmakes.otty")
        ])
        let resolver = HostResolver(t3Host: .noop(), codexOriginatorReader: .disabled, processInspector: inspector)
        let resolved = resolver.resolveHosts(
            for: MonitorSnapshot(
                capturedAt: "2026-12-24T07:00:00Z",
                sessions: [
                    Self.makeAggregate(sessionId: "claude:tmux-warp", harness: .claude, state: .working, cwd: "/tmp/w", process: .init(pid: 9101, startedAt: "2026-12-24T06:50:00Z")),
                    Self.makeAggregate(sessionId: "claude:code-insiders", harness: .claude, state: .working, cwd: "/tmp/ci", process: .init(pid: 9102, startedAt: "2026-12-24T06:50:00Z")),
                    Self.makeAggregate(sessionId: "claude:zed-preview", harness: .claude, state: .working, cwd: "/tmp/zp", process: .init(pid: 9103, startedAt: "2026-12-24T06:50:00Z")),
                    Self.makeAggregate(sessionId: "claude:alacritty", harness: .claude, state: .working, cwd: "/tmp/al", process: .init(pid: 9104, startedAt: "2026-12-24T06:50:00Z")),
                    Self.makeAggregate(sessionId: "claude:warp", harness: .claude, state: .working, cwd: "/tmp/wp", process: .init(pid: 9105, startedAt: "2026-12-24T06:50:00Z")),
                    Self.makeAggregate(sessionId: "claude:otty", harness: .claude, state: .working, cwd: "/tmp/ot", process: .init(pid: 9106, startedAt: "2026-12-24T06:50:00Z"))
                ]
            ),
            t3Enabled: false
        )
        XCTAssertEqual(
            resolved.hostsBySessionID["claude:tmux-warp"],
            .tmux(paneId: "%11", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "dev.warp.Warp-Preview")
        )
        XCTAssertEqual(resolved.hostsBySessionID["claude:code-insiders"], .vscode(workspacePath: "/tmp/ci"))
        XCTAssertEqual(resolved.hostsBySessionID["claude:zed-preview"], .zed(workspacePath: "/tmp/zp"))
        XCTAssertEqual(
            resolved.hostsBySessionID["claude:alacritty"],
            .statusOnly(kind: .unknownTerminal, terminalName: "Alacritty", bundleId: "org.alacritty")
        )
        XCTAssertEqual(
            resolved.hostsBySessionID["claude:warp"],
            .statusOnly(kind: .unknownTerminal, terminalName: "Warp", bundleId: "dev.warp.Warp-Stable")
        )
        XCTAssertEqual(
            resolved.hostsBySessionID["claude:otty"],
            .statusOnly(kind: .unknownTerminal, terminalName: "Otty", bundleId: "io.appmakes.otty")
        )

        // 5. HostRouter pulls CLI binary names, candidate paths, and bundle IDs from HostDescriptor
        let backend = RecordingHostExecutionBackend()
        let router = HostRouter(backend: backend)
        _ = await router.jump(
            to: DeckSession(sessionId: "claude:wez-desc", state: .working, host: .wezterm(paneId: "5", unixSocket: nil)),
            t3Enabled: true
        )
        _ = await router.jump(
            to: DeckSession(sessionId: "claude:kit-desc", state: .working, host: .kitty(windowId: "8", listenOn: nil)),
            t3Enabled: true
        )
        XCTAssertEqual(
            backend.resolvedRequests.map(\.name),
            [
                DeckHostKind.wezterm.descriptor.cli?.binaryName,
                DeckHostKind.kitty.descriptor.cli?.binaryName
            ]
        )
        XCTAssertEqual(
            backend.resolvedRequests.first?.candidates,
            DeckHostKind.wezterm.descriptor.cli?.candidatePaths()
        )
        XCTAssertEqual(
            backend.resolvedRequests.last?.candidates,
            DeckHostKind.kitty.descriptor.cli?.candidatePaths()
        )
        XCTAssertEqual(
            backend.activatedBundles,
            [DeckHostKind.wezterm.bundleIdentifier, DeckHostKind.kitty.bundleIdentifier].compactMap { $0 }
        )
    }

    func testSharedExecutableLocatorAndDarwinProcessAncestry() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-c8-util-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
        let localBin = fakeHome.appendingPathComponent(".local/bin", isDirectory: true)
        let pathBin = sandbox.appendingPathComponent("path-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pathBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        func writeFile(_ url: URL, executable: Bool) throws {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: executable ? 0o755 : 0o644],
                ofItemAtPath: url.path
            )
        }

        // 1. ExecutableLocator skips non-executable files and resolves PATH fallback when candidates miss
        let nonExecLocal = localBin.appendingPathComponent("mytool")
        let execPathTool = pathBin.appendingPathComponent("mytool")
        try writeFile(nonExecLocal, executable: false)
        try writeFile(execPathTool, executable: true)

        let resolvedFromPath = ExecutableLocator.resolve(
            name: "mytool",
            candidates: ["~/.local/bin/mytool"],
            environment: ["PATH": pathBin.path],
            homeDirectory: fakeHome.path,
            includeDefaultSearchDirectories: false
        )
        XCTAssertEqual(resolvedFromPath, DeckProject.normalizePath(execPathTool.path))

        // 2. Explicit ~/ candidate beats PATH when executable
        try writeFile(nonExecLocal, executable: true)
        let resolvedFromCandidate = ExecutableLocator.resolve(
            name: "mytool",
            candidates: ["~/.local/bin/mytool"],
            environment: ["PATH": pathBin.path],
            homeDirectory: fakeHome.path,
            includeDefaultSearchDirectories: false
        )
        XCTAssertEqual(resolvedFromCandidate, DeckProject.normalizePath(nonExecLocal.path))

        // 3. HostDescriptor-backed resolution honors AGENTDECK_T3 override before default candidates
        let overrideT3 = sandbox.appendingPathComponent("custom-override-t3")
        try writeFile(overrideT3, executable: true)
        let resolvedT3 = ExecutableLocator.resolve(
            for: .t3,
            environment: ["AGENTDECK_T3": overrideT3.path, "PATH": pathBin.path],
            homeDirectory: fakeHome.path,
            includeDefaultSearchDirectories: false
        )
        XCTAssertEqual(resolvedT3, DeckProject.normalizePath(overrideT3.path))

        // 4. DarwinProcessAncestry synthetic traversal: normal chain, launchd stop, self-parent, cycles, maxDepth
        let parents: [Int: Int] = [
            500: 400,
            400: 300,
            300: 1,
            700: 700,
            800: 801,
            801: 802,
            802: 800
        ]
        XCTAssertEqual(
            DarwinProcessAncestry.ancestorPIDs(startingAt: 500, parentPIDProvider: { parents[$0] }),
            [500, 400, 300]
        )
        XCTAssertEqual(
            DarwinProcessAncestry.ancestorPIDs(startingAt: 500, maxDepth: 2, parentPIDProvider: { parents[$0] }),
            [500, 400]
        )
        XCTAssertEqual(
            DarwinProcessAncestry.ancestorPIDs(startingAt: 700, parentPIDProvider: { parents[$0] }),
            [700]
        )
        XCTAssertEqual(
            DarwinProcessAncestry.ancestorPIDs(startingAt: 800, parentPIDProvider: { parents[$0] }),
            [800, 801, 802]
        )
        XCTAssertEqual(
            DarwinProcessAncestry.ancestorPIDs(startingAt: 1, parentPIDProvider: { parents[$0] }),
            []
        )

        // 5. Live Darwin sysctl(KERN_PROC_PID) check on the current process
        let currentPID = Int(ProcessInfo.processInfo.processIdentifier)
        let expectedPPID = Int(getppid())
        XCTAssertEqual(DarwinProcessAncestry.parentPID(of: currentPID), expectedPPID)
        XCTAssertNil(DarwinProcessAncestry.parentPID(of: 0))
        XCTAssertNil(DarwinProcessAncestry.parentPID(of: 1))
        let liveChain = DarwinProcessAncestry.ancestorPIDs(startingAt: currentPID)
        XCTAssertEqual(liveChain.first, currentPID)
        if expectedPPID > 1 {
            XCTAssertTrue(liveChain.count >= 2 && liveChain[1] == expectedPPID)
        }
    }

    func testCodexSQLiteOriginatorReaderLocalSubstitutableWALCacheAndDisabledMode() throws {
        // 1. Disabled reader performs zero SQLite I/O
        XCTAssertNil(CodexSQLiteOriginatorReader.disabled.databaseURL)
        XCTAssertNil(CodexSQLiteOriginatorReader.disabled.databasePath)
        XCTAssertNil(CodexSQLiteOriginatorReader.disabled.originator(forNativeSessionId: "cx-desktop-1"))
        XCTAssertEqual(CodexSQLiteOriginatorReader.disabled.databaseOpenCount, 0)

        // 2. Real temporary state_5.sqlite fixture via codexHome & CODEX_HOME environment
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-c8-codex-\(UUID().uuidString)", isDirectory: true)
        let codexHome = sandbox.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let dbURL = codexHome.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(
            sqlite3_exec(
                db,
                """
                PRAGMA journal_mode=WAL;
                CREATE TABLE threads (
                    id TEXT PRIMARY KEY,
                    source TEXT,
                    thread_source TEXT,
                    originator TEXT,
                    archived INTEGER DEFAULT 0,
                    cwd TEXT
                );
                INSERT INTO threads VALUES
                    ('cx-desktop-1', 'app-server', 'desktop', 'Codex Desktop', 0, '/tmp/cx-desk'),
                    ('cx-t3-1', 'app-server', 't3', 'T3 Code', 0, '/tmp/cx-t3'),
                    ('cx-tui-1', 'cli', 'tui', 'codex-tui', 0, '/tmp/cx-tui');
                """,
                nil, nil, nil
            ),
            SQLITE_OK
        )

        let reader = CodexSQLiteOriginatorReader(codexHome: codexHome)
        XCTAssertEqual(reader.databasePath, DeckProject.normalizePath(dbURL.path))
        XCTAssertEqual(reader.originator(forNativeSessionId: "cx-desktop-1"), "Codex Desktop")
        XCTAssertEqual(reader.originator(forNativeSessionId: "cx-t3-1"), "T3 Code")
        XCTAssertEqual(reader.originator(forNativeSessionId: "cx-tui-1"), "codex-tui")
        XCTAssertNil(reader.originator(forNativeSessionId: "missing-id"))
        XCTAssertEqual(reader.databaseOpenCount, 1, "Repeated lookups must hit the WAL-stamped SQLite cache")

        // 3. WAL mutation reloads cleanly and HostResolver correlates codex_work_desktop -> .codexDesktop
        XCTAssertEqual(
            sqlite3_exec(
                db,
                "INSERT INTO threads VALUES ('cx-work-2', 'app-server', 'desktop', 'codex_work_desktop', 0, '/tmp/cx-work');",
                nil, nil, nil
            ),
            SQLITE_OK
        )
        XCTAssertEqual(reader.originator(forNativeSessionId: "cx-work-2"), "codex_work_desktop")
        XCTAssertEqual(reader.databaseOpenCount, 2)

        let envReader = CodexSQLiteOriginatorReader.standard(environment: ["CODEX_HOME": codexHome.path])
        let resolver = HostResolver(t3Host: .noop(), codexOriginatorReader: envReader)
        let resolved = resolver.resolveHosts(
            for: MonitorSnapshot(
                capturedAt: "2026-12-24T07:05:00Z",
                sessions: [
                    Self.makeAggregate(sessionId: "codex:cx-work-2", harness: .codex, state: .working, cwd: "/tmp/cx-work")
                ]
            ),
            t3Enabled: false
        )
        XCTAssertEqual(
            resolved.hostsBySessionID["codex:cx-work-2"],
            .codexDesktop(nativeSessionId: "cx-work-2", workspacePath: "/tmp/cx-work")
        )
    }

    // MARK: - Fixture Builders

    private static func makeAggregate(
        sessionId: String,
        harness: DeckHarness,
        state: DeckState,
        reason: String = "running",
        lifecycle: MonitorLifecycle = .alive,
        cwd: String = "/tmp/repo",
        instanceId: String? = nil,
        process: MonitorProcessFingerprint? = nil
    ) -> MonitorSessionAggregate {
        let resolvedInstanceId = instanceId ?? sessionId
        let inst = MonitorInstanceState(
            instanceId: resolvedInstanceId,
            sessionId: sessionId,
            harness: harness,
            primaryState: state,
            reason: reason,
            lifecycle: lifecycle,
            process: process,
            metadata: MonitorInstanceMetadata(cwd: cwd, title: "Task \(sessionId)")
        )
        return MonitorSessionAggregate(
            sessionId: sessionId,
            harness: harness,
            rootInstanceId: resolvedInstanceId,
            aggregatedState: state,
            rootState: state,
            rootReason: reason,
            instances: [inst]
        )
    }

    static func createT3StateV2Fixture(at path: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            XCTFail("Failed to create T3 SQLite fixture")
            return
        }
        defer { sqlite3_close(db) }

        let sql = """
        CREATE TABLE projection_projects (
            project_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            workspace_root TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            deleted_at TEXT,
            archived_at TEXT,
            tracked_folders_json TEXT NOT NULL DEFAULT '[]'
        );
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT PRIMARY KEY,
            project_id TEXT NOT NULL,
            title TEXT NOT NULL,
            default_provider TEXT NOT NULL,
            provider_instance_id TEXT,
            active_provider_thread_id TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            archived_at TEXT,
            deleted_at TEXT,
            payload_json TEXT NOT NULL
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY,
            thread_id TEXT,
            owner_node_id TEXT,
            provider TEXT NOT NULL,
            provider_session_id TEXT,
            status TEXT NOT NULL,
            first_run_ordinal INTEGER,
            last_run_ordinal INTEGER,
            updated_at TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            driver TEXT,
            provider_instance_id TEXT
        );

        INSERT INTO projection_projects VALUES
            ('proj-alpha', 'Alpha', '/tmp/alpha', '2026-12-21T06:00:00Z', NULL, NULL, '[]');

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t3-top-claude', 'proj-alpha', 'Claude Top Thread', 'claude', NULL, 'pt-1', '2026-12-21T05:00:00Z', '2026-12-21T06:50:00Z', NULL, NULL, '{"worktreePath":null}'),
            ('t3-root-agy', 'proj-alpha', 'AGY Root Thread', 'agy', NULL, 'pt-2', '2026-12-21T05:00:00Z', '2026-12-21T06:55:00Z', NULL, NULL, '{"worktreePath":"/tmp/alpha-wt"}'),
            ('thread:subagent:child-1', 'proj-alpha', 'AGY Subagent', 'agy', NULL, 'pt-3', '2026-12-21T06:00:00Z', '2026-12-21T06:56:00Z', NULL, NULL, '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"t3-root-agy","rootThreadId":"t3-root-agy"}}'),
            ('t3-codex-persisted', 'proj-alpha', 'Codex Persisted', 'codex', NULL, 'pt-4', '2026-12-21T05:00:00Z', '2026-12-21T06:40:00Z', NULL, NULL, '{}'),
            ('t3-codex-archived', 'proj-alpha', 'Codex Archived', 'codex', NULL, 'pt-5', '2026-12-21T05:00:00Z', '2026-12-21T06:30:00Z', '2026-12-21T06:35:00Z', NULL, '{}');

        INSERT INTO orchestration_v2_projection_provider_threads VALUES
            ('pt-old', 't3-codex-archived', NULL, 'claude', NULL, 'completed', 1, 1, '2026-12-21T05:10:00Z', '{"nativeThreadRef":{"driver":"claudeAgent","nativeId":"native-claude-top","strength":"strong"}}', 'claudeAgent', NULL),
            ('pt-1', 't3-top-claude', NULL, 'claude', NULL, 'idle', 2, 2, '2026-12-21T06:50:00Z', '{"nativeThreadRef":{"driver":"claudeAgent","nativeId":"native-claude-top","strength":"strong"}}', 'claudeAgent', NULL),
            ('pt-3', 'thread:subagent:child-1', NULL, 'antigravity', NULL, 'completed', 1, 1, '2026-12-21T06:56:00Z', '{"nativeThreadRef":{"driver":"antigravity","nativeId":"native-agy-child","strength":"strong"}}', 'antigravity', NULL),
            ('pt-4', 't3-codex-persisted', NULL, 'codex', NULL, 'idle', 1, 1, '2026-12-21T06:40:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-codex-ended-active","strength":"strong"}}', 'codex', NULL),
            ('pt-5', 't3-codex-archived', NULL, 'codex', NULL, 'completed', 1, 1, '2026-12-21T06:30:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-codex-ended-archived","strength":"strong"}}', 'codex', NULL);
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errMsg)
            XCTFail("SQLite fixture exec failed: \(msg)")
        }
    }

    private static func createCodexState5Fixture(at path: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            XCTFail("Failed to create Codex state_5.sqlite fixture")
            return
        }
        defer { sqlite3_close(db) }

        let sql = """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY,
            source TEXT,
            thread_source TEXT,
            originator TEXT,
            archived INTEGER DEFAULT 0,
            cwd TEXT
        );
        INSERT INTO threads VALUES
            ('cx-desktop-1', 'app-server', 'desktop', 'Codex Desktop', 0, '/tmp/cx-desk'),
            ('cx-t3-1', 'app-server', 't3', 'T3 Code', 0, '/tmp/cx-t3'),
            ('cx-tui-1', 'cli', 'tui', 'codex-tui', 0, '/tmp/cx-tui');
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errMsg)
            XCTFail("Codex SQLite fixture exec failed: \(msg)")
        }
    }

    private static func buildProcArgs2Binary(execPath: String, args: [String], env: [String]) -> Data {
        var data = Data()
        var argc = Int32(args.count)
        withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
        data.append(Data(execPath.utf8))
        data.append(0)
        // Align / pad extra NUL bytes as macOS KERN_PROCARGS2 does
        while data.count % 4 != 0 {
            data.append(0)
        }
        for arg in args {
            data.append(Data(arg.utf8))
            data.append(0)
        }
        for entry in env {
            data.append(Data(entry.utf8))
            data.append(0)
        }
        return data
    }
}

private final class FakeProcessInspector: ProcessInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [Int: ProcessEnvironmentSnapshot]
    private(set) var callCount: Int = 0

    init(processes: [Int: ProcessEnvironmentSnapshot]) {
        self.processes = processes
    }

    func update(pid: Int, snapshot: ProcessEnvironmentSnapshot) {
        lock.withLock {
            processes[pid] = snapshot
        }
    }

    func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        lock.withLock {
            callCount += 1
            return processes[pid]
        }
    }
}

private final class RecordingHostExecutionBackend: HostExecutionBackend, @unchecked Sendable {
    struct CLICall: Equatable, Sendable {
        let executable: String
        let arguments: [String]
        let environmentOverrides: [String: String]
    }

    struct URLOpenCall: Equatable, Sendable {
        let url: URL
        let bundleIdentifier: String?
    }

    struct ResolveRequest: Equatable, Sendable {
        let name: String
        let candidates: [String]
    }

    private struct CLIStub {
        let executableSuffix: String
        let matchingArg: String
        let result: HostCommandResult
    }

    private let lock = NSLock()
    private var stubs: [CLIStub] = []
    private(set) var resolvedRequests: [ResolveRequest] = []
    private(set) var cliCalls: [CLICall] = []
    private(set) var openedURLs: [URLOpenCall] = []
    private(set) var activatedBundles: [String] = []
    private(set) var activatedPIDs: [Int] = []

    func stubCLIOutput(executableSuffix: String, matchingArg: String, result: HostCommandResult) {
        lock.withLock {
            stubs.append(CLIStub(executableSuffix: executableSuffix, matchingArg: matchingArg, result: result))
        }
    }

    func clearRecorded() {
        lock.withLock {
            resolvedRequests.removeAll()
            cliCalls.removeAll()
            openedURLs.removeAll()
            activatedBundles.removeAll()
            activatedPIDs.removeAll()
        }
    }

    func resolveExecutable(named name: String, candidates: [String]) -> String? {
        lock.withLock {
            resolvedRequests.append(ResolveRequest(name: name, candidates: candidates))
        }
        return "/mock/bin/\(name)"
    }

    func runCLI(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) async throws -> HostCommandResult {
        lock.withLock {
            cliCalls.append(CLICall(executable: executable, arguments: arguments, environmentOverrides: environmentOverrides))
            if let matched = stubs.first(where: { executable.hasSuffix($0.executableSuffix) && arguments.contains($0.matchingArg) }) {
                return matched.result
            }
            return HostCommandResult(exitCode: 0, stdout: "", stderr: "")
        }
    }

    @MainActor
    func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool {
        lock.withLock {
            openedURLs.append(URLOpenCall(url: url, bundleIdentifier: applicationBundleIdentifier))
        }
        return true
    }

    @MainActor
    func activateApplication(bundleIdentifier: String) async -> Bool {
        lock.withLock {
            activatedBundles.append(bundleIdentifier)
        }
        return true
    }

    @MainActor
    func activateApplication(pid: Int) async -> Bool {
        lock.withLock {
            activatedPIDs.append(pid)
        }
        return true
    }
}
