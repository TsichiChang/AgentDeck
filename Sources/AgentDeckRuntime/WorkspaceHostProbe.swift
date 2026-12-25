import AgentDeckDomain
import Darwin
import Foundation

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
/// ancestry matching (covering `cmux`, editors, and status-only terminals) with bounded public CLI multiplexer
/// queries (`tmux`, `wezterm`, `kitten`).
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

    private static let refreshQueue = DispatchQueue(label: "AgentDeck.workspace.probe", qos: .utility)

    private let processInspector: any ProcessInspecting
    private let listProcessCWDs: @Sendable () -> [(pid: Int, cwd: String)]
    private let listMultiplexerEntries: @Sendable (any ProcessInspecting) -> [WorkspaceHostCandidate]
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
        if let customMultiplexerEntries = listMultiplexerEntries {
            self.listMultiplexerEntries = { _ in customMultiplexerEntries() }
        } else {
            self.listMultiplexerEntries = { inspector in
                Self.discoverMultiplexerPanes(processInspector: inspector)
            }
        }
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

        Self.refreshQueue.async { [weak self] in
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
        // Memoize PID inspections for the duration of this refresh cycle so shared ancestors
        // (shells, Electron/terminal main processes, launchd) are inspected at most once.
        let memoizedInspector = MemoizingProcessInspector(base: processInspector)

        for (pid, cwd) in listProcessCWDs() where pid != selfPID && pid > 1 {
            let normalizedCWD = DeckProject.normalizePath(cwd)
            guard !normalizedCWD.isEmpty, normalizedCWD != "/" else { continue }
            let host = HostResolver.classifyProcessPIDForWorkspace(
                pid: pid,
                workspacePath: normalizedCWD,
                processInspector: memoizedInspector
            )
            // Keep both jumpable non-T3/non-Codex Hosts AND explicit status-only terminals (`Ghostty`, `iTerm2`,
            // `Terminal.app`) so a workspace owned by a status-only terminal is accurately reported instead of
            // falling through to an unrelated editor.
            if host.kind != .t3 && host.kind != .codexDesktop && host.kind != .unknownTerminal {
                collected.append(WorkspaceHostCandidate(workspacePath: normalizedCWD, host: host))
            }
        }

        collected.append(contentsOf: listMultiplexerEntries(memoizedInspector))
        return collected
    }

    static func pathMatchScore(target: String, candidate: String) -> Int? {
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

    static func hostSpecificityBonus(_ host: DeckHost) -> Int {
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

    /// Thread-safe, zero-AppKit running `.app` bundle identifier discovery via Darwin `proc_listallpids`
    /// + `proc_pidpath` + cached `Info.plist` metadata (safe to invoke from background queues).
    private static func discoverRunningAppBundleIdentifiers() -> Set<String> {
        let estimatedCount = max(256, Int(proc_listallpids(nil, 0)) + 64)
        var pids = [pid_t](repeating: 0, count: estimatedCount)
        let byteSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return 0 }
            let ret = proc_listallpids(base, byteSize)
            return ret > 0 ? min(Int(ret), ptr.count) : 0
        }
        guard actualCount > 0 else { return [] }

        var bundles = Set<String>()
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathBufferSize = UInt32(pathBuffer.count)
        for i in 0..<actualCount {
            let pid = pids[i]
            guard pid > 1 else { continue }
            let length = proc_pidpath(pid, &pathBuffer, pathBufferSize)
            guard length > 0 else { continue }
            let execPath = pathBuffer.withUnsafeBufferPointer { ptr -> String in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
            guard execPath.contains(".app/Contents/") else { continue }
            if let bundleId = SysctlProcessInspector.resolveEnclosingAppBundleMetadata(executablePath: execPath).bundleId {
                bundles.insert(bundleId)
            }
        }
        return bundles
    }

    static func parseTmuxPanes(
        output: String,
        processInspector: any ProcessInspecting
    ) -> [WorkspaceHostCandidate] {
        var entries: [WorkspaceHostCandidate] = []
        for line in output.split(whereSeparator: \.isNewline) {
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
        return entries
    }

    static func parseWezTermPanes(data: Data) -> [WorkspaceHostCandidate] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        var entries: [WorkspaceHostCandidate] = []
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
        return entries
    }

    static func parseKittyWindows(data: Data) -> [WorkspaceHostCandidate] {
        guard let osWindows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        var entries: [WorkspaceHostCandidate] = []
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
        return entries
    }

    private static func discoverMultiplexerPanes(processInspector: any ProcessInspecting) -> [WorkspaceHostCandidate] {
        var entries: [WorkspaceHostCandidate] = []

        // 1. tmux panes (`tmux list-panes -a -F "#{pane_id}\t#{pane_current_path}\t#{pane_pid}"`)
        if let tmuxBin = ExecutableLocator.resolve(for: .tmux, prependDefaultSearchDirectories: false) {
            if let out = try? SubprocessRunner.runSync(
                executable: tmuxBin,
                arguments: ["list-panes", "-a", "-F", "#{pane_id}\t#{pane_current_path}\t#{pane_pid}"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0 {
                entries.append(contentsOf: parseTmuxPanes(output: out.stdoutString, processInspector: processInspector))
            }
        }

        let wezBin = ExecutableLocator.resolve(for: .wezterm, prependDefaultSearchDirectories: false)
        let kittenBin = ExecutableLocator.resolve(for: .kitty, prependDefaultSearchDirectories: false)
        let runningBundles: Set<String> = (wezBin != nil || kittenBin != nil)
            ? discoverRunningAppBundleIdentifiers()
            : []

        // 2. WezTerm panes (`wezterm cli list --format json`)
        let wezDescriptor = DeckHostKind.wezterm.descriptor
        if let wezBin,
           runningBundles.contains(where: { wezDescriptor.matchesBundleIdentifier($0) }) {
            if let out = try? SubprocessRunner.runSync(
                executable: wezBin,
                arguments: ["cli", "list", "--format", "json"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0 {
                entries.append(contentsOf: parseWezTermPanes(data: out.stdout))
            }
        }

        // 3. kitty windows (`kitten @ ls`)
        let kittyDescriptor = DeckHostKind.kitty.descriptor
        if let kittenBin,
           runningBundles.contains(where: { kittyDescriptor.matchesBundleIdentifier($0) }) {
            if let out = try? SubprocessRunner.runSync(
                executable: kittenBin,
                arguments: ["@", "ls"],
                timeout: 0.8
            ), !out.timedOut, out.exitCode == 0 {
                entries.append(contentsOf: parseKittyWindows(data: out.stdout))
            }
        }

        return entries
    }
}
