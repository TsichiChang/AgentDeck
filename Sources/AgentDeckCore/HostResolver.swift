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
    private struct CacheStamp: Equatable {
        var db: T3SQLiteIdentityReader.FileStamp
        var wal: T3SQLiteIdentityReader.FileStamp
    }

    public let databasePath: String
    private let lock = NSLock()
    private var lastStamp: CacheStamp?
    private var cachedOriginators: [String: String] = [:]

    public init(databasePath: String) {
        self.databasePath = T3Client.normalizePath(databasePath)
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
        let stamp = CacheStamp(
            db: .inspect(databasePath),
            wal: .inspect(databasePath + "-wal")
        )
        let table: [String: String] = lock.withLock {
            if lastStamp == stamp {
                return cachedOriginators
            }
            let loaded = Self.readOriginators(databasePath: databasePath)
            lastStamp = stamp
            cachedOriginators = loaded
            return loaded
        }
        return table[key]
    }

    private static func readOriginators(databasePath: String) -> [String: String] {
        guard FileManager.default.isReadableFile(atPath: databasePath) else { return [:] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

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
    }
}

public final class HostResolver: SessionHostResolving, @unchecked Sendable {
    private struct ProcessCacheKey: Hashable {
        let pid: Int
        let startedAt: String
    }

    private struct ResolvedProcessChain {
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
    private let lock = NSLock()
    private var processCache: [ProcessCacheKey: ResolvedProcessChain] = [:]

    public init(
        t3Reader: any T3IdentityReading = NoopT3IdentityReader(),
        codexOriginatorReader: any CodexOriginatorReading = NoopCodexOriginatorReader(),
        processInspector: any ProcessInspecting = NoopProcessInspector()
    ) {
        self.t3Reader = t3Reader
        self.codexOriginatorReader = codexOriginatorReader
        self.processInspector = processInspector
    }

    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        Self(
            t3Reader: T3SQLiteIdentityReader.standard(environment: environment, homeDirectory: homeDirectory),
            codexOriginatorReader: CodexSQLiteOriginatorReader.standard(environment: environment, homeDirectory: homeDirectory),
            processInspector: SysctlProcessInspector()
        )
    }

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        let t3Catalog: T3IdentityCatalog = t3Enabled ? t3Reader.snapshot() : .empty
        var hostsBySessionID: [String: DeckHost] = [:]
        var persistentIDs: Set<String> = []
        var externalLinks: [String: String] = [:]
        var activeCacheKeys = Set<ProcessCacheKey>()

        for aggregate in snapshot.sessions where !aggregate.archived {
            let candidateNativeIDs = Self.candidateNativeSessionIDs(for: aggregate)
            let primaryNativeID = candidateNativeIDs.first
                ?? MonitorSessionProjector.extractNativeSessionID(
                    from: aggregate.rootInstanceId ?? aggregate.sessionId,
                    harness: aggregate.harness
                )
            let workspacePath = Self.extractWorkspacePath(from: aggregate)

            // 1. Primary T3 read-only SQLite join (never reads T3 status to override canonical 6 states!)
            if t3Enabled, let match = t3Catalog.match(harness: aggregate.harness, nativeSessionIDs: candidateNativeIDs) {
                let host = DeckHost.t3(match.identity)
                hostsBySessionID[aggregate.sessionId] = host
                if match.isActive {
                    persistentIDs.insert(aggregate.sessionId)
                    if let link = match.identity.deepLink {
                        externalLinks[aggregate.sessionId] = link
                    }
                }
                continue
            }

            let processFingerprint = Self.extractProcessFingerprint(from: aggregate)
            let chain: ResolvedProcessChain? = processFingerprint.map { fp in
                let key = ProcessCacheKey(pid: fp.pid, startedAt: fp.startedAt)
                activeCacheKeys.insert(key)
                return resolveProcessChain(for: key)
            }

            let reader = codexOriginatorReader
            let codexOriginator: String? = (aggregate.harness == .codex)
                ? candidateNativeIDs.lazy.compactMap { reader.originator(forNativeSessionId: $0) }.first
                : nil

            let resolvedHost = Self.classifyHost(
                harness: aggregate.harness,
                primaryNativeID: primaryNativeID,
                workspacePath: workspacePath,
                chain: chain,
                codexOriginator: codexOriginator,
                t3Enabled: t3Enabled,
                t3EnvironmentId: t3Catalog.environmentId
            )

            hostsBySessionID[aggregate.sessionId] = resolvedHost
            if let link = resolvedHost.deepLink {
                externalLinks[aggregate.sessionId] = link
            }
        }

        pruneCacheIfNeeded(keeping: activeCacheKeys)

        return ResolvedSnapshotHosts(
            hostsBySessionID: hostsBySessionID,
            persistentHostSessionIDs: persistentIDs,
            externalLinksBySessionID: externalLinks
        )
    }

    private func resolveProcessChain(for key: ProcessCacheKey) -> ResolvedProcessChain {
        if let cached = lock.withLock({ processCache[key] }) {
            return cached
        }

        var mergedEnv: [String: String] = [:]
        var bundles: [String] = []
        var seenBundles = Set<String>()
        var appNames: [String] = []
        var seenNames = Set<String>()
        var visitedPIDs = Set<Int>()
        var currentPID = key.pid
        var depth = 0

        while currentPID > 1 && depth < Self.maxAncestryDepth && visitedPIDs.insert(currentPID).inserted {
            guard let snap = processInspector.inspectProcess(pid: currentPID) else {
                break
            }
            // Child routing env takes precedence; fill missing keys from parent shell/terminal.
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

        let resolved = ResolvedProcessChain(
            routingEnv: mergedEnv,
            ancestorBundleIDs: bundles,
            ancestorAppNames: appNames
        )
        lock.withLock {
            processCache[key] = resolved
        }
        return resolved
    }

    private func pruneCacheIfNeeded(keeping activeKeys: Set<ProcessCacheKey>) {
        lock.withLock {
            guard processCache.count > Self.maxCachedProcesses else { return }
            processCache = processCache.filter { activeKeys.contains($0.key) }
        }
    }

    private static func classifyHost(
        harness: DeckHarness,
        primaryNativeID: String,
        workspacePath: String?,
        chain: ResolvedProcessChain?,
        codexOriginator: String?,
        t3Enabled: Bool,
        t3EnvironmentId: String?
    ) -> DeckHost {
        let env = chain?.routingEnv ?? [:]
        let bundles = chain?.ancestorBundleIDs ?? []
        let cfBundleEnv = env["__CFBundleIdentifier"]?.nonEmptyTrimmed

        func hasAncestorBundle(_ exactOrPrefix: String, prefixMatch: Bool = false) -> Bool {
            if prefixMatch {
                if let cfBundleEnv, cfBundleEnv.hasPrefix(exactOrPrefix) { return true }
                return bundles.contains { $0.hasPrefix(exactOrPrefix) }
            }
            if cfBundleEnv == exactOrPrefix { return true }
            return bundles.contains(exactOrPrefix)
        }

        // 2. T3 Code via process ancestry or Codex `originator == "T3 Code"`
        if hasAncestorBundle("com.t3tools.t3code") || codexOriginator == "T3 Code" {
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
                bundleId: "com.t3tools.t3code"
            )
        }

        // 3. Codex Desktop (`com.openai.codex` or `state_5.sqlite` originator)
        if harness == .codex {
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

    private static func extractWorkspacePath(from aggregate: MonitorSessionAggregate) -> String? {
        let rootInstance = aggregate.rootInstanceId.flatMap { rootID in
            aggregate.instances.first { $0.instanceId == rootID }
        } ?? aggregate.instances.first

        let raw = rootInstance?.metadata.workspaceRoot?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.workspaceRoot?.nonEmptyTrimmed }.first
            ?? rootInstance?.metadata.cwd?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.cwd?.nonEmptyTrimmed }.first
        return raw.map(T3Client.normalizePath)
    }

    private static func extractProcessFingerprint(from aggregate: MonitorSessionAggregate) -> MonitorProcessFingerprint? {
        let rootInstance = aggregate.rootInstanceId.flatMap { rootID in
            aggregate.instances.first { $0.instanceId == rootID }
        } ?? aggregate.instances.first

        if let rootProc = rootInstance?.process, rootInstance?.lifecycle == .alive {
            return rootProc
        }
        if let aliveProc = aggregate.instances.lazy.filter({ $0.lifecycle == .alive }).compactMap(\.process).first {
            return aliveProc
        }
        return rootInstance?.process
    }
}
