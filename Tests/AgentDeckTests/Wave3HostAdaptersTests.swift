@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Carbon.HIToolbox
import Foundation
import SQLite3
import XCTest

final class Wave3HostAdaptersTests: XCTestCase {

    // MARK: - 1. MacAppActivation Shared Bundle Matching & Resolution

    func testMacAppActivationMatchesApplicationsUsingHostDescriptorAndSubBundles() {
        // Exact bundle match
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.openai.codex",
            localizedName: "Codex",
            targetBundleIdentifier: "com.openai.codex"
        ))

        // T3 delimited prefix + app-name matching
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.t3tools.t3code.beta",
            localizedName: "Other",
            targetBundleIdentifier: "com.t3tools.t3code"
        ))
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.t3tools.t3code-nightly",
            localizedName: nil,
            targetBundleIdentifier: "com.t3tools.t3code"
        ))
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.custom.wrapper",
            localizedName: "T3 Code (Beta)",
            targetBundleIdentifier: "com.t3tools.t3code"
        ))

        // VS Code Insiders via descriptor prefix mode
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.microsoft.VSCodeInsiders",
            localizedName: "Code - Insiders",
            targetBundleIdentifier: "com.microsoft.VSCode"
        ))

        // Dotted sub-bundle matches; unrelated prefix does not
        XCTAssertTrue(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.example.tool.helper",
            localizedName: nil,
            targetBundleIdentifier: "com.example.tool"
        ))
        XCTAssertFalse(MacAppActivation.matchesApplication(
            bundleIdentifier: "com.example.toolbelt",
            localizedName: nil,
            targetBundleIdentifier: "com.example.tool"
        ))
    }

    func testMacAppActivationResolvesAppBundleFromSystemResolverAndSandboxedDirectories() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w3-appact-\(UUID().uuidString)", isDirectory: true)
        let appsDir = sandbox.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Empty sandbox returns nil when system resolver is omitted
        XCTAssertNil(MacAppActivation.resolveAppBundleURL(
            for: DeckHostKind.t3.descriptor,
            homeDirectory: sandbox.path,
            applicationDirectories: [appsDir.path],
            systemAppResolver: nil
        ))

        // 2. System resolver takes precedence and normalizes returned path
        let systemResolved = MacAppActivation.resolveAppBundleURL(
            for: DeckHostKind.t3.descriptor,
            homeDirectory: sandbox.path,
            applicationDirectories: [appsDir.path],
            systemAppResolver: { ids in
                XCTAssertTrue(ids.contains("com.t3tools.t3code"))
                return URL(fileURLWithPath: "/Applications//T3 Code (Beta).app/")
            }
        )
        XCTAssertEqual(systemResolved?.path, "/Applications/T3 Code (Beta).app")

        // 3. Info.plist CFBundleIdentifier match (works for non-T3 descriptors too, e.g. VS Code Insiders)
        let customCodeApp = appsDir.appendingPathComponent("MyEditor.app", isDirectory: true)
        let customCodeContents = customCodeApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: customCodeContents, withIntermediateDirectories: true)
        let codePlist: [String: Any] = ["CFBundleIdentifier": "com.microsoft.VSCodeInsiders"]
        let codePlistData = try PropertyListSerialization.data(fromPropertyList: codePlist, format: .xml, options: 0)
        try codePlistData.write(to: customCodeContents.appendingPathComponent("Info.plist"))

        let resolvedCode = MacAppActivation.resolveAppBundleURL(
            for: DeckHostKind.vscode.descriptor,
            homeDirectory: sandbox.path,
            applicationDirectories: [appsDir.path],
            systemAppResolver: nil
        )
        XCTAssertEqual(resolvedCode?.path, DeckProject.normalizePath(customCodeApp.path))

        // 4. T3 app name match via T3Paths delegating to MacAppActivation
        let t3App = appsDir.appendingPathComponent("T3 Code (Nightly).app", isDirectory: true)
        try FileManager.default.createDirectory(at: t3App, withIntermediateDirectories: true)
        let resolvedT3 = T3Paths.resolveAppBundleURL(
            homeDirectory: sandbox.path,
            applicationDirectories: [appsDir.path],
            systemAppResolver: nil
        )
        XCTAssertEqual(resolvedT3?.path, DeckProject.normalizePath(t3App.path))
    }

    // MARK: - 2. HostDescriptor-Driven Classification Parity & DSH Isolation

    func testHostDescriptorDrivenClassificationPreservesCursorPriorityVSCodeMarkersZeroPaneAndZedFlag() throws {
        let inspector = Wave3StaticProcessInspector(table: [
            // Cursor with BOTH CURSOR_TRACE_ID and VS Code markers -> Cursor wins
            101: .init(
                pid: 101,
                ppid: 1,
                routingEnv: [
                    "CURSOR_TRACE_ID": "trace-xyz",
                    "TERM_PROGRAM": "vscode",
                    "VSCODE_PID": "999",
                    "VSCODE_IPC_HOOK_CLI": "/tmp/cursor-ipc.sock"
                ]
            ),
            // Cursor via bundle ancestry ONLY (no CURSOR_TRACE_ID) + VS Code env -> Cursor wins
            102: .init(
                pid: 102,
                ppid: 1002,
                routingEnv: ["TERM_PROGRAM": "vscode", "VSCODE_PID": "998"]
            ),
            1002: .init(
                pid: 1002,
                ppid: 1,
                bundleIdentifier: "com.todesktop.230313mzl4w4u92",
                localizedAppName: "Cursor"
            ),
            // VS Code with scrubbed TERM_PROGRAM, matched via HostDescriptor VSCODE_IPC_HOOK_CLI marker
            103: .init(
                pid: 103,
                ppid: 1,
                routingEnv: ["VSCODE_IPC_HOOK_CLI": "/tmp/vscode-ipc.sock"]
            ),
            // VS Code Insiders matched via bundle prefix
            104: .init(
                pid: 104,
                ppid: 1,
                bundleIdentifier: "com.microsoft.VSCodeInsiders"
            ),
            // Ghostty inheriting leaked VSCODE_PID must stay status-only Ghostty, not VS Code
            105: .init(
                pid: 105,
                ppid: 1,
                routingEnv: ["TERM_PROGRAM": "ghostty", "VSCODE_PID": "777"],
                bundleIdentifier: "com.mitchellh.ghostty"
            ),
            // Zed: ZED_TERM=true matches, ZED_TERM=false must NOT classify as Zed
            106: .init(pid: 106, ppid: 1, routingEnv: ["ZED_TERM": "true"]),
            107: .init(pid: 107, ppid: 1, routingEnv: ["ZED_TERM": "false"]),
            // WezTerm with 0-indexed pane ID ("0" must remain valid!)
            108: .init(
                pid: 108,
                ppid: 1,
                routingEnv: ["WEZTERM_PANE": "0", "WEZTERM_UNIX_SOCKET": "/tmp/wez.sock"]
            ),
            // cmux falling back to CMUX_SURFACE_ID when CMUX_PANE_ID is omitted
            109: .init(
                pid: 109,
                ppid: 1,
                routingEnv: [
                    "CMUX_WORKSPACE_ID": "ws-alpha",
                    "CMUX_SURFACE_ID": "surf-9",
                    "CMUX_SOCKET_PATH": "/tmp/cmux-9.sock"
                ]
            ),
            // tmux with pane %0 and outer Ghostty bundle
            110: .init(
                pid: 110,
                ppid: 1110,
                routingEnv: ["TMUX_PANE": "%0", "TMUX": "/tmp/tmux-501/default,12,0"]
            ),
            1110: .init(pid: 1110, ppid: 1, bundleIdentifier: "com.mitchellh.ghostty")
        ])

        let resolver = HostResolver(t3Host: .unavailable(), processInspector: inspector)
        let claude = try XCTUnwrap(DeckHarness(rawValue: "claude"))

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:00Z",
            sessions: [
                makeAggregate(id: "claude:cur-env", harness: claude, cwd: "/tmp/cur-1", pid: 101),
                makeAggregate(id: "claude:cur-bundle", harness: claude, cwd: "/tmp/cur-2", pid: 102),
                makeAggregate(id: "claude:vsc-ipc", harness: claude, cwd: "/tmp/vsc-1", pid: 103),
                makeAggregate(id: "claude:vsc-insiders", harness: claude, cwd: "/tmp/vsc-2", pid: 104),
                makeAggregate(id: "claude:ghostty-leaked-vsc", harness: claude, cwd: "/tmp/ghostty", pid: 105),
                makeAggregate(id: "claude:zed-true", harness: claude, cwd: "/tmp/zed-1", pid: 106),
                makeAggregate(id: "claude:zed-false", harness: claude, cwd: "/tmp/zed-2", pid: 107),
                makeAggregate(id: "claude:wez-zero", harness: claude, cwd: "/tmp/wez", pid: 108),
                makeAggregate(id: "claude:cmux-surf", harness: claude, cwd: "/tmp/cmux", pid: 109),
                makeAggregate(id: "claude:tmux-zero", harness: claude, cwd: "/tmp/tmux", pid: 110)
            ]
        )

        let hosts = resolver.resolveHosts(for: snapshot, t3Enabled: false).hostsBySessionID
        XCTAssertEqual(hosts["claude:cur-env"], .cursor(workspacePath: "/tmp/cur-1"))
        XCTAssertEqual(hosts["claude:cur-bundle"], .cursor(workspacePath: "/tmp/cur-2"))
        XCTAssertEqual(hosts["claude:vsc-ipc"], .vscode(workspacePath: "/tmp/vsc-1"))
        XCTAssertEqual(hosts["claude:vsc-insiders"], .vscode(workspacePath: "/tmp/vsc-2"))
        XCTAssertEqual(
            hosts["claude:ghostty-leaked-vsc"],
            .statusOnly(kind: .ghostty, terminalName: "Ghostty", bundleId: "com.mitchellh.ghostty")
        )
        XCTAssertEqual(hosts["claude:zed-true"], .zed(workspacePath: "/tmp/zed-1"))
        XCTAssertEqual(hosts["claude:zed-false"]?.kind, .unknownTerminal)
        XCTAssertEqual(hosts["claude:wez-zero"], .wezterm(paneId: "0", unixSocket: "/tmp/wez.sock"))
        XCTAssertEqual(
            hosts["claude:cmux-surf"],
            .cmux(workspaceId: "ws-alpha", paneId: "surf-9", socketPath: "/tmp/cmux-9.sock")
        )
        XCTAssertEqual(
            hosts["claude:tmux-zero"],
            .tmux(paneId: "%0", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.mitchellh.ghostty")
        )
    }

    func testNonProcessHostObserverSessionsStayIsolatedFromT3ProcessInspectorAndWorkspaceProbe() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w3-dsh-iso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let dbPath = sandbox.appendingPathComponent("statev2.sqlite").path
        try createMinimalT3Database(at: dbPath, nativeId: "dsh-job-1", threadId: "thr-dsh", workspacePath: sandbox.path)

        let t3Host = T3HostAdapter(
            homeDirectory: sandbox.path,
            stateDatabasePath: dbPath,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let inspector = Wave3StaticProcessInspector(table: [
            555: .init(pid: 555, ppid: 1, routingEnv: ["CURSOR_TRACE_ID": "should-never-read"])
        ])
        let probe = Wave3CountingWorkspaceHostProbe(host: .cursor(workspacePath: sandbox.path))
        let resolver = HostResolver(
            t3Host: t3Host,
            processInspector: inspector,
            workspaceHostProbe: probe
        )

        // Unknown/dynamic web-service harness defaults to `usesProcessHost == false` (same isolation as DSH).
        let observerHarness = try XCTUnwrap(DeckHarness(rawValue: "dsh-web-service"))
        XCTAssertFalse(observerHarness.usesProcessHost)

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:00Z",
            sessions: [
                makeAggregate(id: "dsh-web-service:dsh-job-1", harness: observerHarness, cwd: sandbox.path, pid: 555),
                makeAggregate(id: "dsh-web-service:dsh-job-2", harness: observerHarness, cwd: sandbox.path, pid: nil)
            ]
        )

        let resolved = resolver.resolveHosts(for: snapshot, t3Enabled: true)
        XCTAssertEqual(resolved.hostsBySessionID["dsh-web-service:dsh-job-1"], .statusOnly(kind: .observer))
        XCTAssertEqual(resolved.hostsBySessionID["dsh-web-service:dsh-job-2"], .statusOnly(kind: .observer))
        XCTAssertEqual(t3Host.databaseOpenCount, 0, "Non-processHost sessions must not open T3 statev2.sqlite")
        XCTAssertEqual(inspector.totalCallCount, 0, "Non-processHost sessions must not inspect process ancestry")
        XCTAssertEqual(probe.callCount, 0, "Non-processHost sessions must not query WorkspaceHostProbe")
    }

    // MARK: - 3. T3SQLiteStore Single Shared WAL Cache & ADR-0002

    func testT3SQLiteStoreSharesSingleWALCacheForCatalogAndProjectsWithoutStatusColumn() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w3-t3store-\(UUID().uuidString)", isDirectory: true)
        let workspaceA = sandbox.appendingPathComponent("repo-a", isDirectory: true)
        let workspaceB = sandbox.appendingPathComponent("repo-b", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspaceB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let dbPath = sandbox.appendingPathComponent("statev2.sqlite").path
        let envIDPath = sandbox.appendingPathComponent("environment-id").path
        try "env-wave3\n".write(toFile: envIDPath, atomically: true, encoding: .utf8)
        try createMinimalT3Database(at: dbPath, nativeId: "native-a", threadId: "thr-a", workspacePath: workspaceA.path)

        let store = T3SQLiteStore(databasePath: dbPath, environmentIdPath: envIDPath)
        XCTAssertEqual(store.databaseOpenCount, 0)
        XCTAssertTrue(store.needsRefresh)

        let first = store.identityCatalogWithGeneration()
        XCTAssertEqual(store.databaseOpenCount, 1)
        XCTAssertFalse(store.hasUnconsumedCatalogChanges)
        XCTAssertEqual(first.catalog.environmentId, "env-wave3")
        let claude = try XCTUnwrap(DeckHarness(rawValue: "claude"))
        let matchA = try XCTUnwrap(first.catalog.match(harness: claude, nativeSessionIDs: ["native-a"]))
        XCTAssertEqual(matchA.identity.threadId, "thr-a")
        XCTAssertEqual(matchA.identity.deepLink, "t3code://threads/env-wave3/thr-a")

        // Reading projects immediately hits the exact same WAL cache without reopening SQLite.
        let projects1 = store.readProjects()
        XCTAssertEqual(store.databaseOpenCount, 1, "identityCatalog and readProjects must share one WAL-cached open")
        XCTAssertEqual(projects1.map(\.path), [DeckProject.normalizePath(workspaceA.path)])

        // Mutate DB in WAL mode without checkpointing; both needsRefresh and hasUnconsumedCatalogChanges flip true.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        let mutateSQL = """
        PRAGMA journal_mode=WAL;
        INSERT INTO projection_projects (project_id, workspace_root, updated_at, archived_at, deleted_at)
        VALUES ('proj-b', '\(workspaceB.path)', '2026-12-25T10:05:00Z', NULL, NULL);
        INSERT INTO orchestration_v2_projection_threads (thread_id, project_id, title, payload_json, archived_at, deleted_at)
        VALUES ('thr-b', 'proj-b', 'Second', '{}', NULL, NULL);
        INSERT INTO orchestration_v2_projection_provider_threads (thread_id, driver, provider_session_id, payload_json, updated_at, last_run_ordinal)
        VALUES ('thr-b', 'claude', 'native-b', '{}', '2026-12-25T10:05:00Z', 1);
        """
        XCTAssertEqual(sqlite3_exec(db, mutateSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        XCTAssertTrue(store.needsRefresh)
        XCTAssertTrue(store.hasChanges(since: first.generation))
        XCTAssertTrue(store.hasUnconsumedCatalogChanges)

        // Reloading via readProjects() refreshes BOTH projects and catalog in one SQLite open.
        let projects2 = store.readProjects()
        XCTAssertEqual(store.databaseOpenCount, 2)
        XCTAssertEqual(
            Set(projects2.map(\.path)),
            Set([DeckProject.normalizePath(workspaceA.path), DeckProject.normalizePath(workspaceB.path)])
        )
        // Catalog consumer still sees unconsumed generation change until it consumes the new generation!
        XCTAssertTrue(store.hasUnconsumedCatalogChanges)
        let second = store.identityCatalogWithGeneration()
        XCTAssertEqual(store.databaseOpenCount, 2, "Consuming already-reloaded WAL snapshot must not reopen SQLite")
        XCTAssertFalse(store.hasUnconsumedCatalogChanges)
        XCTAssertEqual(second.catalog.match(harness: claude, nativeSessionIDs: ["native-b"])?.identity.threadId, "thr-b")

        // Disabled store performs zero disk I/O.
        XCTAssertEqual(T3SQLiteStore.disabled.databaseOpenCount, 0)
        XCTAssertFalse(T3SQLiteStore.disabled.needsRefresh)
        XCTAssertFalse(T3SQLiteStore.disabled.hasUnconsumedCatalogChanges)
        XCTAssertEqual(T3SQLiteStore.disabled.readProjects(), [])
    }

    // MARK: - 4. T3AvailabilityProbe, T3ActionClient & T3ShortcutForwarder

    func testT3AvailabilityProbeDetectsSandboxedInstallationFootprintCleanly() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w3-t3probe-\(UUID().uuidString)", isDirectory: true)
        let appsDir = sandbox.appendingPathComponent("Applications", isDirectory: true)
        let binDir = sandbox.appendingPathComponent("bin", isDirectory: true)
        let userdataDir = sandbox.appendingPathComponent("custom-t3/userdata", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userdataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let emptyProbe = T3AvailabilityProbe(
            homeDirectory: sandbox.path,
            environment: [:],
            applicationDirectories: [appsDir.path],
            cliSearchPaths: [binDir.appendingPathComponent("t3").path],
            system: NoopT3SystemBackend()
        )
        XCTAssertEqual(emptyProbe.detectAvailability(), .unavailable)
        XCTAssertNil(emptyProbe.resolvedCLIExecutable)

        let fakeCLI = binDir.appendingPathComponent("t3")
        try "#!/bin/sh\necho '{}'\n".write(to: fakeCLI, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)
        let fakeApp = appsDir.appendingPathComponent("T3 Code (Beta).app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        let dbPath = userdataDir.appendingPathComponent("statev2.sqlite").path
        try Data().write(to: URL(fileURLWithPath: dbPath))
        try "env-local-99\n".write(
            to: userdataDir.appendingPathComponent("environment-id"),
            atomically: true,
            encoding: .utf8
        )

        let populatedProbe = T3AvailabilityProbe(
            homeDirectory: sandbox.path,
            environment: ["T3CODE_HOME": sandbox.appendingPathComponent("custom-t3").path],
            applicationDirectories: [appsDir.path],
            cliSearchPaths: [fakeCLI.path],
            system: NoopT3SystemBackend()
        )
        let snap = populatedProbe.detectAvailability()
        XCTAssertTrue(snap.isAvailable)
        XCTAssertEqual(snap.cliExecutablePath, T3Paths.normalizePath(fakeCLI.path))
        XCTAssertEqual(snap.appBundlePath, T3Paths.normalizePath(fakeApp.path))
        XCTAssertEqual(snap.userdataDirectoryPath, T3Paths.normalizePath(userdataDir.path))
        XCTAssertEqual(snap.stateDatabasePath, T3Paths.normalizePath(dbPath))
        XCTAssertEqual(snap.environmentId, "env-local-99")
        XCTAssertEqual(populatedProbe.resolvedCLIExecutable, T3Paths.normalizePath(fakeCLI.path))
        XCTAssertEqual(populatedProbe.sandboxFallbackAppBundleURL()?.path, T3Paths.normalizePath(fakeApp.path))
    }

    func testT3ActionClientAndShortcutForwarderComponents() async throws {
        let backend = Wave3RecordingT3SystemBackend()
        let client = T3ActionClient(
            executableProvider: { "/mock/t3" },
            availabilityProvider: { true },
            system: backend
        )
        XCTAssertEqual(client.hostKind, .t3)
        XCTAssertTrue(client.isActionAvailable)

        let project = DeckProject(id: UUID(), path: "/tmp/proj")
        let receipt = try await client.performAction(
            ActionIntent(target: .new(project: project), prompt: "hello world")
        )
        XCTAssertEqual(receipt, HostActionReceipt(hostKind: .t3, targetSessionId: "thr-new-1", delivery: "queued"))
        XCTAssertEqual(backend.lastCLIArgs, ["thread", "start", "--json", "/tmp/proj", "-"])

        let forwarder = T3ShortcutForwarder(system: backend)
        XCTAssertEqual(T3ShortcutForwarder.keyCode(forSidebarDigit: 5), CGKeyCode(kVK_ANSI_5))
        XCTAssertEqual(T3HostAdapter.keyCode(forSidebarDigit: 5), CGKeyCode(kVK_ANSI_5))
        XCTAssertNil(T3ShortcutForwarder.keyCode(forSidebarDigit: 0))

        let invalidMsg = await forwarder.activateAndSelectShortcut(10)
        XCTAssertNotNil(invalidMsg)
        let okMsg = await forwarder.activateAndSelectShortcut(3)
        XCTAssertNil(okMsg)
        let postedKeys = await MainActor.run { backend.postedKeyCodes }
        XCTAssertEqual(postedKeys, [CGKeyCode(kVK_ANSI_3)])
    }

    // MARK: - 5. HostResolver processCache TTL & LRU Eviction Hygiene

    func testHostResolverProcessCachePrunesExpiredInactiveEntriesAndEnforcesLRUCapacity() throws {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var current: Date
            init(_ start: Date) { self.current = start }
            var now: Date { lock.withLock { current } }
            func advance(by seconds: TimeInterval) {
                lock.withLock { current = current.addingTimeInterval(seconds) }
            }
        }

        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let clock = ClockBox(start)
        var table: [Int: ProcessEnvironmentSnapshot] = [:]
        for pid in 200...210 {
            table[pid] = ProcessEnvironmentSnapshot(pid: pid, ppid: 1, routingEnv: ["ZED_TERM": "true"])
        }
        let inspector = Wave3StaticProcessInspector(table: table)
        let claude = try XCTUnwrap(DeckHarness(rawValue: "claude"))

        let resolver = HostResolver(
            t3Host: .unavailable(),
            processInspector: inspector,
            nowProvider: { clock.now },
            maxCachedProcesses: 3,
            processCacheTTL: 30
        )

        // Step 1: Populate 3 active processes (pids 200, 201, 202) -> fills cache to capacity 3.
        let snap1 = MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:00Z",
            sessions: [200, 201, 202].map { (pid: Int) in
                makeAggregate(id: "claude:p-\(pid)", harness: claude, cwd: "/tmp/w-\(pid)", pid: pid)
            }
        )
        _ = resolver.resolveHosts(for: snap1, t3Enabled: false)
        XCTAssertEqual(resolver.cachedProcessCount, 3)
        XCTAssertEqual(inspector.totalCallCount, 3)

        // Step 2: Advance 10s (within TTL) and touch pid 200 only -> pids 201, 202 stay warm transiently,
        //         and pid 200 hits cache with 0 inspector calls.
        clock.advance(by: 10)
        let snap2 = MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:10Z",
            sessions: [makeAggregate(id: "claude:p-200", harness: claude, cwd: "/tmp/w-200", pid: 200)]
        )
        _ = resolver.resolveHosts(for: snap2, t3Enabled: false)
        XCTAssertEqual(resolver.cachedProcessCount, 3)
        XCTAssertEqual(inspector.totalCallCount, 3)

        // Step 3: Introduce 2 brand-new processes (203, 204) while 200 stays active -> LRU evicts inactive 201 & 202,
        //         keeping cache strictly bounded at maxCachedProcesses (3).
        let snap3 = MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:15Z",
            sessions: [200, 203, 204].map { (pid: Int) in
                makeAggregate(id: "claude:p-\(pid)", harness: claude, cwd: "/tmp/w-\(pid)", pid: pid)
            }
        )
        _ = resolver.resolveHosts(for: snap3, t3Enabled: false)
        XCTAssertEqual(resolver.cachedProcessCount, 3, "LRU pruning must strictly enforce maxCachedProcesses")
        XCTAssertEqual(inspector.totalCallCount, 5, "Only new pids 203 & 204 should trigger process inspection")

        // Step 4: Advance 35s (> 30s TTL) keeping only pid 200 active -> inactive 203 & 204 expire and are evicted,
        //         while active pid 200 refreshes its timestamp without re-inspecting!
        clock.advance(by: 35)
        _ = resolver.resolveHosts(for: snap2, t3Enabled: false)
        XCTAssertEqual(resolver.cachedProcessCount, 1, "Inactive entries older than processCacheTTL must be evicted")
        XCTAssertEqual(inspector.totalCallCount, 5, "Continuously active pid 200 must stay cached across TTL")
    }

    // MARK: - 6. AgentMonitorRuntimeSync Lockfile & node_modules Hash Sensitivity

    func testAgentMonitorRuntimeManifestInvalidatesOnLockfileAndNodeModulesMetadataChanges() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w3-manifest-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        for dir in ["bin", "src/setup", "node_modules/yaml", "node_modules/@scope/dep"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        for path in [
            "package.json",
            "bin/agent-monitor.js",
            "src/validators.cjs",
            "src/core.js",
            "src/harnesses.json",
            "src/setup/index.js",
            "agentdeck-monitor-host.mjs"
        ] {
            try Data("v1".utf8).write(to: source.appendingPathComponent(path))
        }
        let lockfileURL = source.appendingPathComponent("package-lock.json")
        let hiddenLockURL = source.appendingPathComponent("node_modules/.package-lock.json")
        let yamlPkgURL = source.appendingPathComponent("node_modules/yaml/package.json")
        let scopedPkgURL = source.appendingPathComponent("node_modules/@scope/dep/package.json")

        try Data(#"{"lockfileVersion":3,"packages":{"yaml":"2.6.0"}}"#.utf8).write(to: lockfileURL)
        try Data(#"{"lockfileVersion":3,"hidden":1}"#.utf8).write(to: hiddenLockURL)
        try Data(#"{"name":"yaml","version":"2.6.0"}"#.utf8).write(to: yamlPkgURL)
        try Data(#"{"name":"@scope/dep","version":"1.0.0"}"#.utf8).write(to: scopedPkgURL)

        let sync = AgentMonitorRuntimeSync(sourceDirectory: source, destinationDirectory: dest)

        // Initial sync copies files and tracks lockfiles + node_modules package.json metadata.
        let initialManifest = try sync.runtimeManifest(in: source)
        XCTAssertTrue(initialManifest.files.contains("package-lock.json"))
        XCTAssertTrue(initialManifest.files.contains("node_modules/.package-lock.json"))
        XCTAssertTrue(initialManifest.files.contains("node_modules/yaml/package.json"))
        XCTAssertTrue(initialManifest.files.contains("node_modules/@scope/dep/package.json"))

        let r1 = try sync.syncIfNeeded()
        XCTAssertTrue(r1.didCopyFiles)
        let r2 = try sync.syncIfNeeded()
        XCTAssertFalse(r2.didCopyFiles, "Unchanged runtime must hit stamp cache")
        XCTAssertEqual(r2.stamp, r1.stamp)

        // 1. Upgrading package-lock.json invalidates stamp and triggers clean sync.
        try Data(#"{"lockfileVersion":3,"packages":{"yaml":"2.7.0"}}"#.utf8).write(to: lockfileURL)
        let r3 = try sync.syncIfNeeded()
        XCTAssertTrue(r3.didCopyFiles, "package-lock.json update must invalidate manifest stamp")
        XCTAssertNotEqual(r3.stamp, r1.stamp)

        // 2. Updating node_modules/.package-lock.json invalidates stamp.
        try Data(#"{"lockfileVersion":3,"hidden":2}"#.utf8).write(to: hiddenLockURL)
        let r4 = try sync.syncIfNeeded()
        XCTAssertTrue(r4.didCopyFiles, "node_modules/.package-lock.json update must invalidate manifest stamp")
        XCTAssertNotEqual(r4.stamp, r3.stamp)

        // 3. Bumping a direct node_modules package.json invalidates stamp.
        try Data(#"{"name":"yaml","version":"2.7.1"}"#.utf8).write(to: yamlPkgURL)
        let r5 = try sync.syncIfNeeded()
        XCTAssertTrue(r5.didCopyFiles, "node_modules/*/package.json version bump must invalidate manifest stamp")
        XCTAssertNotEqual(r5.stamp, r4.stamp)

        // 4. Bumping a scoped node_modules/@scope/pkg/package.json invalidates stamp.
        try Data(#"{"name":"@scope/dep","version":"1.1.0"}"#.utf8).write(to: scopedPkgURL)
        let r6 = try sync.syncIfNeeded()
        XCTAssertTrue(r6.didCopyFiles, "Scoped node_modules/@scope/*/package.json bump must invalidate manifest stamp")
        XCTAssertNotEqual(r6.stamp, r5.stamp)
    }

    // MARK: - 7. MemoizingProcessInspector & WorkspaceHostProbe Parsers

    func testMemoizingProcessInspectorCachesBothPresentAndMissingPIDs() {
        let base = Wave3StaticProcessInspector(table: [
            42: .init(pid: 42, ppid: 1, routingEnv: ["ZED_TERM": "true"])
        ])
        let memoized = MemoizingProcessInspector(base: base)

        XCTAssertEqual(memoized.inspectProcess(pid: 42)?.routingEnv["ZED_TERM"], "true")
        XCTAssertEqual(memoized.inspectProcess(pid: 42)?.routingEnv["ZED_TERM"], "true")
        XCTAssertNil(memoized.inspectProcess(pid: 999))
        XCTAssertNil(memoized.inspectProcess(pid: 999))

        XCTAssertEqual(base.callCount(for: 42), 1)
        XCTAssertEqual(base.callCount(for: 999), 1, "Negative (nil) PID lookup must also be memoized")
    }

    func testWorkspaceHostProbeParsesMultiplexerOutputsAndDiscoversCmuxViaCWD() {
        let wezJSON = Data(#"[{"pane_id":0,"cwd":"file:///tmp/wez-ws"}]"#.utf8)
        let wezEntries = SystemWorkspaceHostProbe.parseWezTermPanes(data: wezJSON)
        XCTAssertEqual(
            wezEntries,
            [.init(workspacePath: "/tmp/wez-ws", host: .wezterm(paneId: "0", unixSocket: nil))]
        )

        let kittyJSON = Data(#"[{"tabs":[{"windows":[{"id":7,"cwd":"/tmp/kitty-ws"}]}]}]"#.utf8)
        let kittyEntries = SystemWorkspaceHostProbe.parseKittyWindows(data: kittyJSON)
        XCTAssertEqual(
            kittyEntries,
            [.init(workspacePath: "/tmp/kitty-ws", host: .kitty(windowId: "7", listenOn: nil))]
        )

        // cmux discovered from Darwin process CWD inspection outranks lower-specificity editors.
        let inspector = Wave3StaticProcessInspector(table: [
            301: .init(
                pid: 301,
                ppid: 1,
                routingEnv: ["CMUX_WORKSPACE_ID": "ws-1", "CMUX_PANE_ID": "p-2", "CMUX_SOCKET_PATH": "/tmp/c.sock"]
            ),
            302: .init(pid: 302, ppid: 1, routingEnv: ["TERM_PROGRAM": "vscode"])
        ])
        let probe = SystemWorkspaceHostProbe(
            processInspector: inspector,
            synchronousRefresh: true,
            listProcessCWDs: { [(301, "/tmp/cmux-repo"), (302, "/tmp/cmux-repo")] },
            listMultiplexerEntries: { [] }
        )
        XCTAssertEqual(
            probe.resolveHost(forWorkspacePath: "/tmp/cmux-repo"),
            .cmux(workspaceId: "ws-1", paneId: "p-2", socketPath: "/tmp/c.sock")
        )
    }

    // MARK: - Helpers

    private func makeAggregate(
        id: String,
        harness: DeckHarness,
        cwd: String,
        pid: Int?
    ) -> MonitorSessionAggregate {
        MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: .working,
            rootState: .working,
            rootReason: "running",
            instances: [
                MonitorInstanceState(
                    instanceId: id,
                    sessionId: id,
                    harness: harness,
                    primaryState: .working,
                    reason: "running",
                    lifecycle: .alive,
                    process: pid.map { .init(pid: $0, startedAt: "2026-12-25T10:00:00Z") },
                    metadata: .init(cwd: cwd)
                )
            ]
        )
    }

    private func createMinimalT3Database(
        at path: String,
        nativeId: String,
        threadId: String,
        workspacePath: String
    ) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        // Deliberately omits any `status` column to enforce ADR-0002.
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
            driver TEXT,
            provider_session_id TEXT,
            payload_json TEXT,
            updated_at TEXT,
            last_run_ordinal INTEGER
        );
        INSERT INTO projection_projects VALUES ('proj-a', '\(workspacePath)', '2026-12-25T10:00:00Z', NULL, NULL);
        INSERT INTO orchestration_v2_projection_threads VALUES ('\(threadId)', 'proj-a', 'Thread A', '{}', NULL, NULL);
        INSERT INTO orchestration_v2_projection_provider_threads VALUES ('\(threadId)', 'claude', '\(nativeId)', '{}', '2026-12-25T10:00:00Z', 1);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }
}

private final class Wave3StaticProcessInspector: ProcessInspecting, @unchecked Sendable {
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

    var totalCallCount: Int {
        lock.withLock { counts.values.reduce(0, +) }
    }
}

private final class Wave3CountingWorkspaceHostProbe: WorkspaceHostProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let host: DeckHost?
    private var calls = 0

    init(host: DeckHost?) {
        self.host = host
    }

    var callCount: Int {
        lock.withLock { calls }
    }

    func resolveHost(forWorkspacePath workspacePath: String) -> DeckHost? {
        lock.withLock { calls += 1 }
        return host
    }
}

private final class Wave3RecordingT3SystemBackend: T3SystemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _lastCLIArgs: [String] = []
    @MainActor var postedKeyCodes: [CGKeyCode] = []

    var lastCLIArgs: [String] {
        lock.withLock { _lastCLIArgs }
    }

    func isExecutableFile(atPath path: String) -> Bool { true }

    func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        lock.withLock { _lastCLIArgs = arguments }
        return SubprocessOutput(
            exitCode: 0,
            stdout: Data(#"{"threadId":"thr-new-1","delivery":"queued"}"#.utf8)
        )
    }

    @MainActor func activateT3App(fallbackAppURL: URL?) async -> Bool { true }
    @MainActor func isAccessibilityTrusted(prompt: Bool) -> Bool { true }
    @MainActor func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool {
        postedKeyCodes.append(keyCode)
        return true
    }
}
