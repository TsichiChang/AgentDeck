import AppKit
import Darwin
import Foundation
import SQLite3

public struct ProcessEnvironmentSnapshot: Equatable, Sendable {
    public var pid: Int
    public var ppid: Int
    public var routingEnv: [String: String]
    public var bundleIdentifier: String?
    public var localizedAppName: String?
    public var executablePath: String?

    public init(
        pid: Int,
        ppid: Int,
        routingEnv: [String: String] = [:],
        bundleIdentifier: String? = nil,
        localizedAppName: String? = nil,
        executablePath: String? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.routingEnv = routingEnv
        self.bundleIdentifier = bundleIdentifier?.nonEmptyTrimmed
        self.localizedAppName = localizedAppName?.nonEmptyTrimmed
        self.executablePath = executablePath?.nonEmptyTrimmed
    }
}

public protocol ProcessInspecting: Sendable {
    func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot?
}

public struct NoopProcessInspector: ProcessInspecting {
    public init() {}
    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? { nil }
}

/// Zero-TCC Darwin `sysctl` (`KERN_PROC_PID` + `KERN_PROCARGS2`) process inspector.
/// Retains ONLY whitelisted Host-routing environment keys and immediately discards secrets.
public struct SysctlProcessInspector: ProcessInspecting {
    public static let whitelistedEnvKeys: Set<String> = [
        "TMUX",
        "TMUX_PANE",
        "CMUX_WORKSPACE_ID",
        "CMUX_PANE_ID",
        "CMUX_SURFACE_ID",
        "CMUX_SOCKET_PATH",
        "WEZTERM_PANE",
        "WEZTERM_UNIX_SOCKET",
        "KITTY_WINDOW_ID",
        "KITTY_LISTEN_ON",
        "TERM_PROGRAM",
        "CURSOR_TRACE_ID",
        "VSCODE_PID",
        "VSCODE_CWD",
        "VSCODE_IPC_HOOK_CLI",
        "ZED_TERM",
        "__CFBundleIdentifier"
    ]

    public init() {}

    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        guard pid > 1 else { return nil }

        var kinfo = kinfo_proc()
        var kinfoSize = MemoryLayout<kinfo_proc>.stride
        var mibProc: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mibProc, 4, &kinfo, &kinfoSize, nil, 0) == 0, kinfoSize > 0 else {
            return nil
        }
        let ppid = Int(kinfo.kp_eproc.e_ppid)

        var maxArgSize: Int32 = 0
        var maxArgLen = MemoryLayout<Int32>.size
        var mibArgMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        if sysctl(&mibArgMax, 2, &maxArgSize, &maxArgLen, nil, 0) != 0 || maxArgSize <= 0 {
            maxArgSize = 262_144
        }

        var bufferSize = Int(min(max(maxArgSize, 16_384), 1_048_576))
        var rawBuffer = Data(count: bufferSize)
        var mibArgs: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        let argsOK: Bool = rawBuffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return false }
            return sysctl(&mibArgs, 3, base, &bufferSize, nil, 0) == 0 && bufferSize > 4
        }

        var execPath: String?
        var routingEnv: [String: String] = [:]
        if argsOK {
            let slice = rawBuffer.prefix(bufferSize)
            let parsed = Self.parseProcArgs2(Data(slice))
            execPath = parsed.executablePath
            routingEnv = parsed.routingEnv
        }
        // Explicitly clear raw buffer bytes before returning.
        rawBuffer.resetBytes(in: 0..<rawBuffer.count)

        var bundleId: String?
        var appName: String?
        if let running = NSRunningApplication(processIdentifier: pid_t(pid)) {
            bundleId = running.bundleIdentifier?.nonEmptyTrimmed
            appName = running.localizedName?.nonEmptyTrimmed
        }
        if bundleId == nil, let execPath {
            let bundleMeta = Self.resolveEnclosingAppBundleMetadata(executablePath: execPath)
            bundleId = bundleMeta.bundleId
            if appName == nil {
                appName = bundleMeta.appName
            }
        }

        return ProcessEnvironmentSnapshot(
            pid: pid,
            ppid: ppid,
            routingEnv: routingEnv,
            bundleIdentifier: bundleId,
            localizedAppName: appName,
            executablePath: execPath
        )
    }

    /// Parses Darwin `KERN_PROCARGS2` binary layout (`[Int32 argc][exec_path\0][padding\0*][argv...][envp...]`)
    /// and extracts only keys in `whitelistedEnvKeys`.
    public static func parseProcArgs2(_ data: Data) -> (executablePath: String?, routingEnv: [String: String]) {
        guard data.count > MemoryLayout<Int32>.size else {
            return (nil, [:])
        }

        return data.withUnsafeBytes { rawBuffer -> (String?, [String: String]) in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var argcValue: Int32 = 0
            withUnsafeMutableBytes(of: &argcValue) { dst in
                for i in 0..<MemoryLayout<Int32>.size {
                    dst[i] = bytes[i]
                }
            }
            let argc = Int(Int32(littleEndian: argcValue))
            guard argc >= 0, argc <= 32_768 else { return (nil, [:]) }

            var cursor = MemoryLayout<Int32>.size

            func readCString() -> ArraySlice<UInt8>? {
                guard cursor < count else { return nil }
                let start = cursor
                while cursor < count && bytes[cursor] != 0 {
                    cursor += 1
                }
                guard cursor < count else { return nil }
                let slice = Array(bytes[start..<cursor])[...]
                cursor += 1 // consume NUL
                return slice
            }

            guard let execBytes = readCString() else {
                return (nil, [:])
            }
            let executablePath = String(decoding: execBytes, as: UTF8.self).nonEmptyTrimmed

            // Skip NUL alignment padding between exec_path and argv[0].
            while cursor < count && bytes[cursor] == 0 {
                cursor += 1
            }

            // Skip argv[0 ..< argc].
            for _ in 0..<argc {
                guard readCString() != nil else {
                    return (executablePath, [:])
                }
            }

            var routingEnv: [String: String] = [:]
            while cursor < count {
                // An empty C string (leading NUL) marks the end of envp.
                if bytes[cursor] == 0 {
                    break
                }
                guard let entryBytes = readCString() else {
                    break
                }
                guard let eqIdx = entryBytes.firstIndex(of: 0x3D) else { // '='
                    continue
                }
                let key = String(decoding: entryBytes[..<eqIdx], as: UTF8.self)
                guard whitelistedEnvKeys.contains(key) else {
                    continue
                }
                let valStart = entryBytes.index(after: eqIdx)
                let value = String(decoding: entryBytes[valStart...], as: UTF8.self)
                routingEnv[key] = value
            }

            return (executablePath, routingEnv)
        }
    }

    private static func resolveEnclosingAppBundleMetadata(executablePath: String) -> (bundleId: String?, appName: String?) {
        guard let range = executablePath.range(of: ".app/Contents/", options: .backwards) else {
            return (nil, nil)
        }
        let appBundlePath = String(executablePath[..<range.lowerBound]) + ".app"
        let infoPlistURL = URL(fileURLWithPath: appBundlePath).appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
            return (nil, nil)
        }
        let bundleId = (dict["CFBundleIdentifier"] as? String)?.nonEmptyTrimmed
        let appName = (dict["CFBundleDisplayName"] as? String)?.nonEmptyTrimmed
            ?? (dict["CFBundleName"] as? String)?.nonEmptyTrimmed
        return (bundleId, appName)
    }
}

public protocol CodexOriginatorReading: Sendable {
    func originator(forNativeSessionId nativeId: String) -> String?
}

public struct NoopCodexOriginatorReader: CodexOriginatorReading {
    public init() {}
    public func originator(forNativeSessionId nativeId: String) -> String? { nil }
}

/// Strictly read-only (`SQLITE_OPEN_READONLY`) reader for `~/.codex/state_5.sqlite` `threads.originator`
/// to disambiguate Codex Desktop (`Codex Desktop` / `codex_work_desktop`), T3 Code (`T3 Code`), and terminal `codex-tui`.
public final class CodexSQLiteOriginatorReader: CodexOriginatorReading, @unchecked Sendable {
    public let databasePath: String
    private let cache = ReadOnlySQLiteSnapshotCache<[String: String]>(initialValue: [:])

    public init(databasePath: String) {
        self.databasePath = DeckProject.normalizePath(databasePath)
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        let codexHome = environment["CODEX_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".codex").path
        return Self(databasePath: URL(fileURLWithPath: codexHome).appendingPathComponent("state_5.sqlite").path)
    }

    public func originator(forNativeSessionId nativeId: String) -> String? {
        guard let key = nativeId.nonEmptyTrimmed else { return nil }
        let dbPath = databasePath
        let table = cache.value(watchedPaths: [dbPath, dbPath + "-wal"]) {
            Self.readOriginators(databasePath: dbPath)
        }
        return table[key]
    }

    private static func readOriginators(databasePath: String) -> [String: String] {
        ReadOnlySQLiteSnapshotCache<[String: String]>.withReadOnlyDatabase(
            at: databasePath,
            busyTimeoutMs: 150
        ) { db in
            let sql = "SELECT id, originator FROM threads WHERE id IS NOT NULL AND originator IS NOT NULL;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return [:]
            }
            defer { sqlite3_finalize(stmt) }

            var map: [String: String] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idPtr = sqlite3_column_text(stmt, 0),
                      let origPtr = sqlite3_column_text(stmt, 1) else {
                    continue
                }
                let id = String(cString: idPtr)
                let originator = String(cString: origPtr)
                if !id.isEmpty, !originator.isEmpty {
                    map[id] = originator
                }
            }
            return map
        } ?? [:]
    }
}

/// Injectable workspace/environment Host fallback consulted when a session carries `process == nil`
/// (such as cold-scanned non-T3 `agy` sessions).
public protocol WorkspaceHostProbing: Sendable {
    func resolveHost(forWorkspacePath workspacePath: String) -> DeckHost?
}

public struct NoopWorkspaceHostProbe: WorkspaceHostProbing {
    public init() {}
    public func resolveHost(forWorkspacePath workspacePath: String) -> DeckHost? { nil }
}

/// Live Darwin workspace-to-Host fallback combining zero-TCC `proc_pidinfo(PROC_PIDVNODEPATHINFO)` cwd/process
/// ancestry matching with bounded public CLI multiplexer queries (`tmux`, `wezterm`, `kitten`).
///
/// Refreshes asynchronously off `@MainActor` by default so snapshot ingestion never blocks the UI thread,
/// and intentionally omits any "sole running IDE" guess so status-only terminals are never misclassified.
public final class SystemWorkspaceHostProbe: WorkspaceHostProbing, @unchecked Sendable {
    public struct WorkspaceHostCandidate: Equatable, Sendable {
        public let workspacePath: String
        public let host: DeckHost

        public init(workspacePath: String, host: DeckHost) {
            self.workspacePath = DeckProject.normalizePath(workspacePath)
            self.host = host
        }
    }

    private let processInspector: any ProcessInspecting
    private let listProcessCWDs: @Sendable () -> [(pid: Int, cwd: String)]
    private let listMultiplexerEntries: @Sendable () -> [WorkspaceHostCandidate]
    private let cacheTTL: Duration
    private let nowProvider: @Sendable () -> ContinuousClock.Instant
    private let synchronousRefresh: Bool

    private let lock = NSLock()
    private var lastCapturedAt: ContinuousClock.Instant?
    private var cachedCandidates: [WorkspaceHostCandidate] = []
    private var refreshInFlight = false
    private var onInventoryUpdatedHandler: (@Sendable () -> Void)?

    public var onInventoryUpdated: (@Sendable () -> Void)? {
        get { lock.withLock { onInventoryUpdatedHandler } }
        set { lock.withLock { onInventoryUpdatedHandler = newValue } }
    }

    public init(
        processInspector: any ProcessInspecting = SysctlProcessInspector(),
        cacheTTL: Duration = .seconds(5),
        synchronousRefresh: Bool = false,
        nowProvider: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        listProcessCWDs: (@Sendable () -> [(pid: Int, cwd: String)])? = nil,
        listMultiplexerEntries: (@Sendable () -> [WorkspaceHostCandidate])? = nil
    ) {
        self.processInspector = processInspector
        self.cacheTTL = cacheTTL
        self.synchronousRefresh = synchronousRefresh
        self.nowProvider = nowProvider
        self.listProcessCWDs = listProcessCWDs ?? Self.discoverDarwinProcessCWDs
        self.listMultiplexerEntries = listMultiplexerEntries ?? { Self.discoverMultiplexerPanes(processInspector: processInspector) }
    }

    public func resolveHost(forWorkspacePath workspacePath: String) -> DeckHost? {
        let target = DeckProject.normalizePath(workspacePath)
        guard !target.isEmpty, target != "/" else { return nil }

        let candidates = currentInventoryAndScheduleRefreshIfNeeded()

        var bestHost: DeckHost?
        var bestScore = Int.min

        for entry in candidates where !entry.workspacePath.isEmpty && entry.workspacePath != "/" {
            guard let pathScore = Self.pathMatchScore(target: target, candidate: entry.workspacePath) else {
                continue
            }
            let totalScore = pathScore + Self.hostSpecificityBonus(entry.host)
            if totalScore > bestScore {
                bestScore = totalScore
                bestHost = entry.host
            }
        }

        return bestHost
    }

    private func currentInventoryAndScheduleRefreshIfNeeded() -> [WorkspaceHostCandidate] {
        let now = nowProvider()
        let state: (candidates: [WorkspaceHostCandidate], shouldRefresh: Bool) = lock.withLock {
            let expired = lastCapturedAt.map { $0.duration(to: now) >= cacheTTL } ?? true
            if !expired {
                return (cachedCandidates, false)
            }
            if synchronousRefresh {
                return (cachedCandidates, true)
            }
            if refreshInFlight {
                return (cachedCandidates, false)
            }
            refreshInFlight = true
            return (cachedCandidates, true)
        }

        guard state.shouldRefresh else {
            return state.candidates
        }

        if synchronousRefresh {
            let collected = collectInventory()
            lock.withLock {
                lastCapturedAt = nowProvider()
                cachedCandidates = collected
            }
            return collected
        }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let collected = self.collectInventory()
            let (changed, callback): (Bool, (@Sendable () -> Void)?) = self.lock.withLock {
                let didChange = (self.cachedCandidates != collected)
                self.cachedCandidates = collected
                self.lastCapturedAt = self.nowProvider()
                self.refreshInFlight = false
                return (didChange, self.onInventoryUpdatedHandler)
            }
            if changed {
                callback?()
            }
        }
        return state.candidates
    }

    private func collectInventory() -> [WorkspaceHostCandidate] {
        var collected: [WorkspaceHostCandidate] = []
        let selfPID = Int(ProcessInfo.processInfo.processIdentifier)

        for (pid, cwd) in listProcessCWDs() where pid != selfPID && pid > 1 {
            let normalizedCWD = DeckProject.normalizePath(cwd)
            guard !normalizedCWD.isEmpty, normalizedCWD != "/" else { continue }
            let host = HostResolver.classifyProcessPIDForWorkspace(
                pid: pid,
                workspacePath: normalizedCWD,
                processInspector: processInspector
            )
            // Keep both jumpable non-T3/non-Codex Hosts AND explicit status-only terminals (`Ghostty`, `iTerm2`,
            // `Terminal.app`) so a workspace owned by a status-only terminal is accurately reported instead of
            // falling through to an unrelated editor.
            if host.kind != .t3 && host.kind != .codexDesktop && host.kind != .unknownTerminal {
                collected.append(WorkspaceHostCandidate(workspacePath: normalizedCWD, host: host))
            }
        }

        collected.append(contentsOf: listMultiplexerEntries())
        return collected
    }

    private static func pathMatchScore(target: String, candidate: String) -> Int? {
        if candidate == target {
            return 10_000 + candidate.count
        }
        // Candidate process/pane is inside a subdirectory of target workspace
        if candidate.hasPrefix(target + "/") {
            return 7_000 + target.count
        }
        // Target session cwd is inside a subdirectory of candidate pane/IDE workspace root
        if target.hasPrefix(candidate + "/") {
            return 5_000 + candidate.count
        }
        return nil
    }

    private static func hostSpecificityBonus(_ host: DeckHost) -> Int {
        switch host {
        case .tmux: 50
        case .cmux: 48
        case .wezterm: 45
        case .kitty: 45
        case .cursor: 35
        case .vscode: 30
        case .zed: 30
        case .statusOnly(let kind, _, _) where kind != .unknownTerminal: 10
        default: 0
        }
    }

    private static func discoverDarwinProcessCWDs() -> [(pid: Int, cwd: String)] {
        let estimatedCount = max(256, Int(proc_listallpids(nil, 0)) + 64)
        var pids = [pid_t](repeating: 0, count: estimatedCount)
        let byteSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return 0 }
            let ret = proc_listallpids(base, byteSize)
            return ret > 0 ? min(Int(ret), ptr.count) : 0
        }
        guard actualCount > 0 else { return [] }

        let expectedVnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        var results: [(pid: Int, cwd: String)] = []
        results.reserveCapacity(64)

        for i in 0..<actualCount {
            let pid = pids[i]
            guard pid > 1 else { continue }
            var vnode = proc_vnodepathinfo()
            let got = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, expectedVnodeSize)
            guard got == expectedVnodeSize else { continue }
            let path = withUnsafePointer(to: &vnode.pvi_cdir.vip_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                    String(cString: $0)
                }
            }
            if !path.isEmpty && path != "/" {
                results.append((Int(pid), path))
            }
        }
        return results
    }

    private static func discoverMultiplexerPanes(processInspector: any ProcessInspecting) -> [WorkspaceHostCandidate] {
        var entries: [WorkspaceHostCandidate] = []
        let fm = FileManager.default
        let searchDirs = SubprocessRunner.defaultSearchDirectories()

        func findCLI(_ name: String, extras: [String] = []) -> String? {
            for candidate in extras where fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
            for dir in searchDirs {
                let full = URL(fileURLWithPath: dir).appendingPathComponent(name).path
                if fm.isExecutableFile(atPath: full) {
                    return full
                }
            }
            return nil
        }

        // 1. tmux panes (`tmux list-panes -a -F "#{pane_id}\t#{pane_current_path}\t#{pane_pid}"`)
        if let tmuxBin = findCLI("tmux") {
            if let out = try? SubprocessRunner.runSync(
                executable: tmuxBin,
                arguments: ["list-panes", "-a", "-F", "#{pane_id}\t#{pane_current_path}\t#{pane_pid}"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0 {
                for line in out.stdoutString.split(whereSeparator: \.isNewline) {
                    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                    guard cols.count >= 2,
                          let paneId = String(cols[0]).nonEmptyTrimmed,
                          let panePath = String(cols[1]).nonEmptyTrimmed else {
                        continue
                    }
                    var outerBundle: String?
                    if cols.count >= 3, let panePID = Int(cols[2].trimmingCharacters(in: .whitespaces)) {
                        outerBundle = HostResolver.findOuterTerminalBundle(startingAtPID: panePID, processInspector: processInspector)
                    }
                    entries.append(
                        WorkspaceHostCandidate(
                            workspacePath: panePath,
                            host: .tmux(paneId: paneId, socketPath: nil, outerAppBundleId: outerBundle)
                        )
                    )
                }
            }
        }

        // 2. WezTerm panes (`wezterm cli list --format json`)
        if let wezBin = findCLI("wezterm", extras: HostRouter.weztermCandidates),
           let wezBundle = DeckHostKind.wezterm.bundleIdentifier,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == wezBundle }) {
            if let out = try? SubprocessRunner.runSync(
                executable: wezBin,
                arguments: ["cli", "list", "--format", "json"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0,
               let arr = (try? JSONSerialization.jsonObject(with: out.stdout)) as? [[String: Any]] {
                for item in arr {
                    let paneIdStr: String? = {
                        if let n = item["pane_id"] as? Int { return String(n) }
                        if let s = item["pane_id"] as? String { return s.nonEmptyTrimmed }
                        return nil
                    }()
                    guard let paneId = paneIdStr,
                          let rawCwd = (item["cwd"] as? String)?.nonEmptyTrimmed else {
                        continue
                    }
                    let cleanPath = URL(string: rawCwd)?.path ?? rawCwd
                    entries.append(
                        WorkspaceHostCandidate(
                            workspacePath: cleanPath,
                            host: .wezterm(paneId: paneId, unixSocket: nil)
                        )
                    )
                }
            }
        }

        // 3. kitty windows (`kitten @ ls`)
        if let kittenBin = findCLI("kitten", extras: HostRouter.kittyCandidates),
           let kittyBundle = DeckHostKind.kitty.bundleIdentifier,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == kittyBundle }) {
            if let out = try? SubprocessRunner.runSync(
                executable: kittenBin,
                arguments: ["@", "ls"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0,
               let osWindows = (try? JSONSerialization.jsonObject(with: out.stdout)) as? [[String: Any]] {
                for osWin in osWindows {
                    for tab in (osWin["tabs"] as? [[String: Any]]) ?? [] {
                        for win in (tab["windows"] as? [[String: Any]]) ?? [] {
                            let winId: String? = {
                                if let n = win["id"] as? Int { return String(n) }
                                if let s = win["id"] as? String { return s.nonEmptyTrimmed }
                                return nil
                            }()
                            if let winId, let cwd = (win["cwd"] as? String)?.nonEmptyTrimmed {
                                entries.append(
                                    WorkspaceHostCandidate(
                                        workspacePath: cwd,
                                        host: .kitty(windowId: winId, listenOn: nil)
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }

        return entries
    }
}

public final class HostResolver: SessionHostResolving, @unchecked Sendable {
    private struct ProcessCacheKey: Hashable {
        let pid: Int
        let startedAt: String
    }

    struct ResolvedProcessChain {
        var routingEnv: [String: String]
        var ancestorBundleIDs: [String]
        var ancestorAppNames: [String]
    }

    private static let maxAncestryDepth = 16
    private static let maxCachedProcesses = 512

    private static let knownOuterTerminalBundles: Set<String> = [
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "com.cmuxterm.app",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "com.apple.Terminal",
        "io.appmakes.otty",
        "org.alacritty",
        "dev.warp.Warp-Stable",
        "com.todesktop.230313mzl4w4u92",
        "com.microsoft.VSCode",
        "dev.zed.Zed"
    ]

    private let t3Reader: any T3IdentityReading
    private let codexOriginatorReader: any CodexOriginatorReading
    private let processInspector: any ProcessInspecting
    private let workspaceHostProbe: any WorkspaceHostProbing
    private let lock = NSLock()
    private var processCache: [ProcessCacheKey: ResolvedProcessChain] = [:]

    public init(
        t3Reader: any T3IdentityReading = NoopT3IdentityReader(),
        codexOriginatorReader: any CodexOriginatorReading = NoopCodexOriginatorReader(),
        processInspector: any ProcessInspecting = NoopProcessInspector(),
        workspaceHostProbe: any WorkspaceHostProbing = NoopWorkspaceHostProbe()
    ) {
        self.t3Reader = t3Reader
        self.codexOriginatorReader = codexOriginatorReader
        self.processInspector = processInspector
        self.workspaceHostProbe = workspaceHostProbe
    }

    public var hasVisitChanges: Bool { t3Reader.needsRefresh }

    public func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?) {
        if let systemProbe = workspaceHostProbe as? SystemWorkspaceHostProbe {
            systemProbe.onInventoryUpdated = handler
        }
    }

    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        let inspector = SysctlProcessInspector()
        return Self(
            t3Reader: T3SQLiteIdentityReader.standard(environment: environment, homeDirectory: homeDirectory),
            codexOriginatorReader: CodexSQLiteOriginatorReader.standard(environment: environment, homeDirectory: homeDirectory),
            processInspector: inspector,
            workspaceHostProbe: SystemWorkspaceHostProbe(processInspector: inspector)
        )
    }

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        // Only process-backed sessions can be associated with a terminal or T3.
        // A Web service's parent terminal and working directory are not its UI.
        let needsIdentity = t3Enabled && snapshot.sessions.contains { !$0.archived && $0.harness.usesProcessHost }
        let t3Catalog: T3IdentityCatalog = needsIdentity ? t3Reader.snapshot() : .empty
        var hostsBySessionID: [String: DeckHost] = [:]
        var persistentIDs: Set<String> = []
        var externalLinks: [String: String] = [:]
        var visits: [String: Date] = [:]
        var activeCacheKeys = Set<ProcessCacheKey>()

        for aggregate in snapshot.sessions where !aggregate.archived {
            guard aggregate.harness.usesProcessHost else {
                hostsBySessionID[aggregate.sessionId] = .statusOnly(kind: .observer)
                continue
            }
            let candidateNativeIDs = Self.candidateNativeSessionIDs(for: aggregate)
            let primaryNativeID = candidateNativeIDs.first ?? aggregate.nativeSessionID
            let workspacePath = aggregate.preferredWorkspacePath

            // 1. Primary T3 read-only SQLite join (ONLY active non-archived, non-deleted T3 threads claim the session!)
            let t3Match = t3Enabled ? t3Catalog.match(harness: aggregate.harness, nativeSessionIDs: candidateNativeIDs) : nil
            if let match = t3Match, match.isActive {
                let host = DeckHost.t3(match.identity)
                hostsBySessionID[aggregate.sessionId] = host
                persistentIDs.insert(aggregate.sessionId)
                visits[aggregate.sessionId] = match.lastVisitedAt
                if let link = match.identity.deepLink {
                    externalLinks[aggregate.sessionId] = link
                }
                continue
            }
            let hasInactiveT3Match = (t3Match != nil && t3Match?.isActive == false)

            let processFingerprint = aggregate.activeProcessFingerprint
            let chain: ResolvedProcessChain? = processFingerprint.map { fp in
                let key = ProcessCacheKey(pid: fp.pid, startedAt: fp.startedAt)
                activeCacheKeys.insert(key)
                return resolveProcessChain(for: key)
            }

            let reader = codexOriginatorReader
            let desktopHost = aggregate.harness.definition?.desktopHost.flatMap(DeckHostKind.init(rawValue:))
            let codexOriginator: String? = desktopHost == .codexDesktop
                ? candidateNativeIDs.lazy.compactMap { reader.originator(forNativeSessionId: $0) }.first
                : nil

            var resolvedHost = Self.classifyHost(
                desktopHost: desktopHost,
                primaryNativeID: primaryNativeID,
                workspacePath: workspacePath,
                chain: chain,
                codexOriginator: codexOriginator,
                hasInactiveT3Match: hasInactiveT3Match,
                t3Enabled: t3Enabled,
                t3EnvironmentId: t3Catalog.environmentId
            )

            // Fallback workspace/environment probe when `process == nil` (e.g. cold-scanned non-T3 `agy` sessions)
            if processFingerprint == nil,
               !resolvedHost.supportsJump,
               resolvedHost.kind == .unknownTerminal,
               let workspacePath,
               let fallbackHost = workspaceHostProbe.resolveHost(forWorkspacePath: workspacePath) {
                if case .t3 = fallbackHost, !t3Enabled {
                    resolvedHost = .statusOnly(
                        kind: .unknownTerminal,
                        terminalName: "T3 Code（未启用集成）",
                        bundleId: T3Paths.bundleIdentifier
                    )
                } else {
                    resolvedHost = fallbackHost
                }
            }

            hostsBySessionID[aggregate.sessionId] = resolvedHost
            if let link = resolvedHost.deepLink {
                externalLinks[aggregate.sessionId] = link
            }
        }

        pruneCacheIfNeeded(keeping: activeCacheKeys)

        return ResolvedSnapshotHosts(
            hostsBySessionID: hostsBySessionID,
            persistentHostSessionIDs: persistentIDs,
            externalLinksBySessionID: externalLinks,
            lastVisitedAtBySessionID: visits
        )
    }

    static func classifyProcessPIDForWorkspace(
        pid: Int,
        workspacePath: String,
        processInspector: any ProcessInspecting
    ) -> DeckHost {
        let chain = walkProcessChain(startingAtPID: pid, processInspector: processInspector)
        return classifyHost(
            desktopHost: nil,
            primaryNativeID: "",
            workspacePath: workspacePath,
            chain: chain,
            codexOriginator: nil,
            hasInactiveT3Match: false,
            t3Enabled: true,
            t3EnvironmentId: nil
        )
    }

    static func findOuterTerminalBundle(
        startingAtPID pid: Int,
        processInspector: any ProcessInspecting
    ) -> String? {
        let chain = walkProcessChain(startingAtPID: pid, processInspector: processInspector)
        return chain.ancestorBundleIDs.first { knownOuterTerminalBundles.contains($0) }
    }

    private func resolveProcessChain(for key: ProcessCacheKey) -> ResolvedProcessChain {
        if let cached = lock.withLock({ processCache[key] }) {
            return cached
        }
        let resolved = Self.walkProcessChain(startingAtPID: key.pid, processInspector: processInspector)
        lock.withLock {
            processCache[key] = resolved
        }
        return resolved
    }

    private static func walkProcessChain(
        startingAtPID startPID: Int,
        processInspector: any ProcessInspecting
    ) -> ResolvedProcessChain {
        var mergedEnv: [String: String] = [:]
        var bundles: [String] = []
        var seenBundles = Set<String>()
        var appNames: [String] = []
        var seenNames = Set<String>()
        var visitedPIDs = Set<Int>()
        var currentPID = startPID
        var depth = 0

        while currentPID > 1 && depth < maxAncestryDepth && visitedPIDs.insert(currentPID).inserted {
            guard let snap = processInspector.inspectProcess(pid: currentPID) else {
                break
            }
            for (k, v) in snap.routingEnv where mergedEnv[k] == nil {
                mergedEnv[k] = v
            }
            if let bundle = snap.bundleIdentifier, seenBundles.insert(bundle).inserted {
                bundles.append(bundle)
            }
            if let name = snap.localizedAppName, seenNames.insert(name).inserted {
                appNames.append(name)
            }
            if snap.ppid <= 1 || snap.ppid == currentPID {
                break
            }
            currentPID = snap.ppid
            depth += 1
        }

        return ResolvedProcessChain(
            routingEnv: mergedEnv,
            ancestorBundleIDs: bundles,
            ancestorAppNames: appNames
        )
    }

    private func pruneCacheIfNeeded(keeping activeKeys: Set<ProcessCacheKey>) {
        lock.withLock {
            guard processCache.count > Self.maxCachedProcesses else { return }
            processCache = processCache.filter { activeKeys.contains($0.key) }
        }
    }

    private static func classifyHost(
        desktopHost: DeckHostKind?,
        primaryNativeID: String,
        workspacePath: String?,
        chain: ResolvedProcessChain?,
        codexOriginator: String?,
        hasInactiveT3Match: Bool,
        t3Enabled: Bool,
        t3EnvironmentId: String?
    ) -> DeckHost {
        let env = chain?.routingEnv ?? [:]
        let bundles = chain?.ancestorBundleIDs ?? []
        let appNames = chain?.ancestorAppNames ?? []
        let cfBundleEnv = env["__CFBundleIdentifier"]?.nonEmptyTrimmed

        func hasAncestorBundle(_ exactOrPrefix: String, prefixMatch: Bool = false) -> Bool {
            if prefixMatch {
                if let cfBundleEnv, cfBundleEnv.hasPrefix(exactOrPrefix) { return true }
                return bundles.contains { $0.hasPrefix(exactOrPrefix) }
            }
            if cfBundleEnv == exactOrPrefix { return true }
            return bundles.contains(exactOrPrefix)
        }

        let hasLiveT3ProcessAncestry = T3Paths.matchesT3BundleIdentifier(cfBundleEnv)
            || bundles.contains(where: { T3Paths.matchesT3BundleIdentifier($0) })
            || appNames.contains(where: { T3Paths.matchesT3AppName($0) })
        let hasCodexT3Originator = (codexOriginator == "T3 Code" && !hasInactiveT3Match && chain == nil)

        // 2. T3 Code via live process ancestry (`com.t3tools.t3code*` / `T3 Code*.app`) or active Codex `originator == "T3 Code"`
        if hasLiveT3ProcessAncestry || hasCodexT3Originator {
            if t3Enabled {
                return .t3(
                    T3ThreadIdentity(
                        threadId: nil,
                        workspaceRoot: workspacePath,
                        environmentId: t3EnvironmentId
                    )
                )
            }
            return .statusOnly(
                kind: .unknownTerminal,
                terminalName: "T3 Code（未启用集成）",
                bundleId: T3Paths.bundleIdentifier
            )
        }

        // 3. Codex Desktop (`com.openai.codex` or `state_5.sqlite` originator)
        if desktopHost == .codexDesktop {
            let isCodexDesktopOriginator = (codexOriginator == "Codex Desktop" || codexOriginator == "codex_work_desktop")
            if hasAncestorBundle("com.openai.codex") || isCodexDesktopOriginator {
                return .codexDesktop(nativeSessionId: primaryNativeID, workspacePath: workspacePath)
            }
        }

        // 4. tmux (`TMUX_PANE` present — works deterministically even inside status-only outer terminals!)
        if let paneId = env["TMUX_PANE"]?.nonEmptyTrimmed {
            let socketPath: String? = env["TMUX"]?.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .flatMap { String($0).nonEmptyTrimmed }
            let outerBundle = bundles.first { knownOuterTerminalBundles.contains($0) }
                ?? cfBundleEnv.flatMap { knownOuterTerminalBundles.contains($0) ? $0 : nil }
            return .tmux(paneId: paneId, socketPath: socketPath, outerAppBundleId: outerBundle)
        }

        // 5. cmux
        if let workspaceId = env["CMUX_WORKSPACE_ID"]?.nonEmptyTrimmed {
            let paneId = env["CMUX_PANE_ID"]?.nonEmptyTrimmed ?? env["CMUX_SURFACE_ID"]?.nonEmptyTrimmed
            let socketPath = env["CMUX_SOCKET_PATH"]?.nonEmptyTrimmed
            return .cmux(workspaceId: workspaceId, paneId: paneId, socketPath: socketPath)
        }

        // 6. WezTerm
        if let paneId = env["WEZTERM_PANE"]?.nonEmptyTrimmed {
            return .wezterm(paneId: paneId, unixSocket: env["WEZTERM_UNIX_SOCKET"]?.nonEmptyTrimmed)
        }

        // 7. kitty
        if let windowId = env["KITTY_WINDOW_ID"]?.nonEmptyTrimmed {
            return .kitty(windowId: windowId, listenOn: env["KITTY_LISTEN_ON"]?.nonEmptyTrimmed)
        }

        // 8. Cursor (MUST check before VS Code because Cursor sets TERM_PROGRAM=vscode)
        if hasAncestorBundle("com.todesktop.230313mzl4w4u92") || env["CURSOR_TRACE_ID"]?.nonEmptyTrimmed != nil {
            return .cursor(workspacePath: workspacePath)
        }

        // 9. VS Code
        let termProgram = env["TERM_PROGRAM"]?.nonEmptyTrimmed
        if hasAncestorBundle("com.microsoft.VSCode", prefixMatch: true)
            || termProgram?.caseInsensitiveCompare("vscode") == .orderedSame {
            return .vscode(workspacePath: workspacePath)
        }

        // 10. Zed
        if hasAncestorBundle("dev.zed.Zed", prefixMatch: true)
            || env["ZED_TERM"]?.lowercased() == "true"
            || termProgram?.caseInsensitiveCompare("zed") == .orderedSame {
            return .zed(workspacePath: workspacePath)
        }

        // 11. Status-only terminals (zero AppleScript / zero UI element scripting per ADR-0002)
        if hasAncestorBundle("com.apple.Terminal") || termProgram == "Apple_Terminal" {
            return .statusOnly(kind: .terminalApp, terminalName: "Terminal.app", bundleId: "com.apple.Terminal")
        }
        if hasAncestorBundle("com.googlecode.iterm2") || termProgram == "iTerm.app" {
            return .statusOnly(kind: .iterm2, terminalName: "iTerm2", bundleId: "com.googlecode.iterm2")
        }
        if hasAncestorBundle("com.mitchellh.ghostty") || termProgram?.caseInsensitiveCompare("ghostty") == .orderedSame {
            return .statusOnly(kind: .ghostty, terminalName: "Ghostty", bundleId: "com.mitchellh.ghostty")
        }
        if hasAncestorBundle("io.appmakes.otty") || termProgram?.caseInsensitiveCompare("otty") == .orderedSame {
            return .statusOnly(kind: .unknownTerminal, terminalName: "Otty", bundleId: "io.appmakes.otty")
        }
        if hasAncestorBundle("org.alacritty") || termProgram?.caseInsensitiveCompare("alacritty") == .orderedSame {
            return .statusOnly(kind: .unknownTerminal, terminalName: "Alacritty", bundleId: "org.alacritty")
        }
        if hasAncestorBundle("dev.warp.Warp-Stable") || termProgram?.caseInsensitiveCompare("WarpTerminal") == .orderedSame {
            return .statusOnly(kind: .unknownTerminal, terminalName: "Warp", bundleId: "dev.warp.Warp-Stable")
        }

        let fallbackName = chain?.ancestorAppNames.first ?? termProgram
        return .statusOnly(kind: .unknownTerminal, terminalName: fallbackName, bundleId: bundles.first ?? cfBundleEnv)
    }

    static func candidateNativeSessionIDs(for aggregate: MonitorSessionAggregate) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String) {
            let extracted = MonitorSessionProjector.extractNativeSessionID(from: raw, harness: aggregate.harness)
            if !extracted.isEmpty, seen.insert(extracted).inserted {
                ids.append(extracted)
            }
        }

        if let rootID = aggregate.rootInstanceId {
            appendCandidate(rootID)
        }
        appendCandidate(aggregate.sessionId)
        for inst in aggregate.instances {
            appendCandidate(inst.instanceId)
            appendCandidate(inst.sessionId)
        }
        return ids
    }
}
