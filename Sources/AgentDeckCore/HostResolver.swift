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
    private final class BundleMetadataCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (bundleId: String?, appName: String?)] = [:]

        func resolve(appBundlePath: String, loader: () -> (bundleId: String?, appName: String?)) -> (bundleId: String?, appName: String?) {
            if let cached = lock.withLock({ entries[appBundlePath] }) {
                return cached
            }
            let loaded = loader()
            lock.withLock {
                if entries.count > 256 {
                    entries.removeAll(keepingCapacity: true)
                }
                entries[appBundlePath] = loaded
            }
            return loaded
        }
    }

    private static let cachedMaxArgSize: Int = {
        var maxArgSize: Int32 = 0
        var maxArgLen = MemoryLayout<Int32>.size
        var mibArgMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        if sysctl(&mibArgMax, 2, &maxArgSize, &maxArgLen, nil, 0) != 0 || maxArgSize <= 0 {
            maxArgSize = 262_144
        }
        return Int(min(max(maxArgSize, 16_384), 1_048_576))
    }()

    private static let bundleMetadataCache = BundleMetadataCache()

    public static var whitelistedEnvKeys: Set<String> {
        HostDescriptor.whitelistedRoutingEnvKeys
    }

    public init() {}

    public func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
        guard let ppid = DarwinProcessAncestry.parentPID(of: pid) else {
            return nil
        }

        var bufferSize = Self.cachedMaxArgSize
        var rawBuffer = Data(count: bufferSize)
        var mibArgs: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        let argsOK: Bool = rawBuffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return false }
            return sysctl(&mibArgs, 3, base, &bufferSize, nil, 0) == 0 && bufferSize > 4
        }

        var execPath: String?
        var routingEnv: [String: String] = [:]
        if argsOK {
            let parsed = rawBuffer.withUnsafeBytes { ptr -> (String?, [String: String]) in
                guard let base = ptr.baseAddress else { return (nil, [:]) }
                let clampedCount = min(bufferSize, ptr.count)
                return Self.parseProcArgs2(UnsafeRawBufferPointer(start: base, count: clampedCount))
            }
            execPath = parsed.0
            routingEnv = parsed.1
        }
        // Explicitly clear raw buffer bytes before returning.
        rawBuffer.resetBytes(in: 0..<rawBuffer.count)

        var bundleId: String?
        var appName: String?
        // Resolve enclosing `.app/Contents/Info.plist` first (pure Foundation, 100% thread-safe and cached).
        if let execPath {
            let bundleMeta = Self.resolveEnclosingAppBundleMetadata(executablePath: execPath)
            bundleId = bundleMeta.bundleId
            appName = bundleMeta.appName
        }
        // Only fall back to AppKit `NSRunningApplication` when already executing on the main thread.
        if (bundleId == nil || appName == nil), Thread.isMainThread,
           let running = NSRunningApplication(processIdentifier: pid_t(pid)) {
            if bundleId == nil {
                bundleId = running.bundleIdentifier?.nonEmptyTrimmed
            }
            if appName == nil {
                appName = running.localizedName?.nonEmptyTrimmed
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
        data.withUnsafeBytes { rawBuffer in
            parseProcArgs2(rawBuffer)
        }
    }

    private static func parseProcArgs2(_ rawBuffer: UnsafeRawBufferPointer) -> (executablePath: String?, routingEnv: [String: String]) {
        guard rawBuffer.count > MemoryLayout<Int32>.size else {
            return (nil, [:])
        }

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

    static func resolveEnclosingAppBundleMetadata(executablePath: String) -> (bundleId: String?, appName: String?) {
        guard let range = executablePath.range(of: ".app/Contents/", options: .backwards) else {
            return (nil, nil)
        }
        let appBundlePath = String(executablePath[..<range.lowerBound]) + ".app"
        return bundleMetadataCache.resolve(appBundlePath: appBundlePath) {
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
}

/// Strictly read-only (`SQLITE_OPEN_READONLY`) WAL-cached reader for `~/.codex/state_5.sqlite`
/// `threads.originator` (to disambiguate Codex Desktop, T3 Code, and terminal `codex-tui`) and
/// Codex Desktop's local read-state stores (`~/.codex/sqlite/codex.db` `automation_runs.read_at` /
/// `inbox_items.read_at` and `~/.codex/.codex-global-state.sqlite` `electron-thread-read-state-v1`).
///
/// Concrete and local-substitutable: pass a temporary `databaseURL` / `databasePath` / `codexHome`
/// in tests for real SQLite correlation, or `.disabled` (`databaseURL: nil`) for zero disk I/O.
public final class CodexSQLiteOriginatorReader: @unchecked Sendable {
    struct DesktopDatabaseReadState: Equatable, Sendable {
        var readAtByThreadID: [String: Date] = [:]
        var unreadAutomationThreadIDs: Set<String> = []

        static let empty = Self()
    }

    struct GlobalReadState: Equatable, Sendable {
        var hasValidReadState: Bool = false
        var localUnreadThreadIDs: Set<String> = []

        static let unavailable = Self()
    }

    struct ReadStateGeneration: Equatable, Sendable {
        var desktopDB: UInt64 = 0
        var globalStateDB: UInt64 = 0
    }

    private struct RawElectronThreadReadState: Decodable {
        let version: Int?
        let unreadByIdentity: [String: [String: [String]]]?
    }

    public let databaseURL: URL?
    private let cache = ReadOnlySQLiteSnapshotCache<[String: String]>(initialValue: [:])
    private let desktopReadCache = ReadOnlySQLiteSnapshotCache<DesktopDatabaseReadState>(initialValue: .empty)
    private let globalReadStateCache = ReadOnlySQLiteSnapshotCache<GlobalReadState>(initialValue: .unavailable)
    private let statsLock = NSLock()
    private var _databaseOpenCount = 0
    private var _lastConsumedReadStateGeneration = ReadStateGeneration()

    public var databasePath: String? {
        databaseURL?.path
    }

    var codexHomeURL: URL? {
        databaseURL?.deletingLastPathComponent()
    }

    var codexDesktopDatabasePath: String? {
        codexHomeURL?.appendingPathComponent("sqlite/codex.db").path
    }

    var codexGlobalStateDatabasePath: String? {
        codexHomeURL?.appendingPathComponent(".codex-global-state.sqlite").path
    }

    var databaseOpenCount: Int {
        statsLock.withLock { _databaseOpenCount }
    }

    public static let disabled = CodexSQLiteOriginatorReader(databaseURL: nil)

    public init(databaseURL: URL?) {
        self.databaseURL = databaseURL.map { URL(fileURLWithPath: DeckProject.normalizePath($0.path)) }
    }

    public convenience init(databasePath: String?) {
        self.init(databaseURL: databasePath?.nonEmptyTrimmed.map { URL(fileURLWithPath: $0) })
    }

    public convenience init(codexHome: URL) {
        self.init(databaseURL: codexHome.appendingPathComponent("state_5.sqlite"))
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> CodexSQLiteOriginatorReader {
        let codexHome = environment["CODEX_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".codex").path
        return CodexSQLiteOriginatorReader(codexHome: URL(fileURLWithPath: codexHome))
    }

    func originatorsSnapshot() -> [String: String] {
        guard let dbPath = databasePath else {
            return [:]
        }
        return cache.value(watchedPaths: [dbPath, dbPath + "-wal"]) {
            self.readOriginators(databasePath: dbPath)
        }
    }

    public func originator(forNativeSessionId nativeId: String) -> String? {
        guard let key = nativeId.nonEmptyTrimmed else {
            return nil
        }
        return originatorsSnapshot()[key]
    }

    func hasReadStateChanges(since generation: ReadStateGeneration) -> Bool {
        guard let desktopPath = codexDesktopDatabasePath,
              let globalPath = codexGlobalStateDatabasePath else {
            return false
        }
        let desktopChanged = desktopReadCache.generation != generation.desktopDB
            || desktopReadCache.needsRefresh(watchedPaths: [desktopPath, desktopPath + "-wal"])
        if desktopChanged {
            return true
        }
        return globalReadStateCache.generation != generation.globalStateDB
            || globalReadStateCache.needsRefresh(watchedPaths: [globalPath, globalPath + "-wal"])
    }

    func readDesktopReadStateWithGeneration() -> (
        desktop: DesktopDatabaseReadState,
        global: GlobalReadState,
        generation: ReadStateGeneration
    ) {
        guard let desktopPath = codexDesktopDatabasePath,
              let globalPath = codexGlobalStateDatabasePath else {
            return (.empty, .unavailable, ReadStateGeneration())
        }
        let desktopLoaded = desktopReadCache.valueWithGeneration(
            watchedPaths: [desktopPath, desktopPath + "-wal"]
        ) {
            self.readCodexDesktopDatabase(at: desktopPath)
        }
        let globalLoaded = globalReadStateCache.valueWithGeneration(
            watchedPaths: [globalPath, globalPath + "-wal"]
        ) {
            self.readCodexGlobalState(at: globalPath)
        }
        let generation = ReadStateGeneration(
            desktopDB: desktopLoaded.generation,
            globalStateDB: globalLoaded.generation
        )
        statsLock.withLock { _lastConsumedReadStateGeneration = generation }
        return (
            desktop: desktopLoaded.value,
            global: globalLoaded.value,
            generation: generation
        )
    }

    private static func epochTimestampToDate(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 0 else { return nil }
        // Codex Desktop stores `read_at` in epoch milliseconds (13 digits); tolerate epoch seconds too.
        let seconds = raw >= 10_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: seconds)
    }

    private func readCodexDesktopDatabase(at databasePath: String) -> DesktopDatabaseReadState {
        ReadOnlySQLiteSnapshotCache<DesktopDatabaseReadState>.withReadOnlyDatabase(
            at: databasePath,
            busyTimeoutMs: 150
        ) { db in
            var result = DesktopDatabaseReadState()

            let automationSQL = "SELECT thread_id, status, read_at FROM automation_runs WHERE thread_id IS NOT NULL;"
            var automationStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, automationSQL, -1, &automationStmt, nil) == SQLITE_OK,
               let automationStmt {
                defer { sqlite3_finalize(automationStmt) }
                while sqlite3_step(automationStmt) == SQLITE_ROW {
                    guard let idPtr = sqlite3_column_text(automationStmt, 0) else { continue }
                    guard let threadId = String(cString: idPtr).nonEmptyTrimmed else { continue }
                    let status = sqlite3_column_text(automationStmt, 1)
                        .map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
                        ?? ""
                    let readType = sqlite3_column_type(automationStmt, 2)
                    if readType == SQLITE_INTEGER || readType == SQLITE_FLOAT {
                        if status != "IN_PROGRESS",
                           let readAt = Self.epochTimestampToDate(sqlite3_column_double(automationStmt, 2)) {
                            if let existing = result.readAtByThreadID[threadId] {
                                result.readAtByThreadID[threadId] = max(existing, readAt)
                            } else {
                                result.readAtByThreadID[threadId] = readAt
                            }
                        }
                    } else if status == "PENDING_REVIEW" || status == "ACCEPTED" {
                        result.unreadAutomationThreadIDs.insert(threadId)
                    }
                }
            }

            let inboxSQL = "SELECT thread_id, MAX(read_at) FROM inbox_items WHERE thread_id IS NOT NULL AND read_at IS NOT NULL GROUP BY thread_id;"
            var inboxStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, inboxSQL, -1, &inboxStmt, nil) == SQLITE_OK,
               let inboxStmt {
                defer { sqlite3_finalize(inboxStmt) }
                while sqlite3_step(inboxStmt) == SQLITE_ROW {
                    guard let idPtr = sqlite3_column_text(inboxStmt, 0),
                          let threadId = String(cString: idPtr).nonEmptyTrimmed else { continue }
                    let readType = sqlite3_column_type(inboxStmt, 1)
                    guard readType == SQLITE_INTEGER || readType == SQLITE_FLOAT,
                          let readAt = Self.epochTimestampToDate(sqlite3_column_double(inboxStmt, 1)) else {
                        continue
                    }
                    if let existing = result.readAtByThreadID[threadId] {
                        result.readAtByThreadID[threadId] = max(existing, readAt)
                    } else {
                        result.readAtByThreadID[threadId] = readAt
                    }
                }
            }

            return result
        } ?? .empty
    }

    private func readCodexGlobalState(at databasePath: String) -> GlobalReadState {
        ReadOnlySQLiteSnapshotCache<GlobalReadState>.withReadOnlyDatabase(
            at: databasePath,
            busyTimeoutMs: 150
        ) { db in
            let sql = "SELECT value FROM settings WHERE scope = 'global' AND key = 'electron-thread-read-state-v1' LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return .unavailable
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  let valPtr = sqlite3_column_text(stmt, 0) else {
                return .unavailable
            }
            let rawJSON = String(cString: valPtr)
            guard let data = rawJSON.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(RawElectronThreadReadState.self, from: data),
                  decoded.version == 1,
                  let unreadByIdentity = decoded.unreadByIdentity else {
                return .unavailable
            }
            var localUnread = Set<String>()
            for byHost in unreadByIdentity.values {
                for (hostKey, threadIDs) in byHost where hostKey == "local" || hostKey.hasPrefix("local:") {
                    for rawID in threadIDs {
                        if let trimmed = rawID.nonEmptyTrimmed {
                            localUnread.insert(trimmed)
                        }
                    }
                }
            }
            return GlobalReadState(hasValidReadState: true, localUnreadThreadIDs: localUnread)
        } ?? .unavailable
    }

    private func readOriginators(databasePath: String) -> [String: String] {
        ReadOnlySQLiteSnapshotCache<[String: String]>.withReadOnlyDatabase(
            at: databasePath,
            busyTimeoutMs: 150
        ) { db in
            self.statsLock.withLock { self._databaseOpenCount += 1 }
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

extension CodexSQLiteOriginatorReader: HostReadStateProvider {
    public var hostKind: DeckHostKind { .codexDesktop }

    public var hasVisitChanges: Bool {
        let seen = statsLock.withLock { _lastConsumedReadStateGeneration }
        return hasReadStateChanges(since: seen)
    }

    public func isMonitoringEnabled(t3Enabled: Bool) -> Bool {
        databaseURL != nil
    }
}

/// Codex Desktop read-state provider encapsulating WAL change tracking, unread-to-read transition
/// observation, and the completion grace-window deadline behind `HostReadStateProvider`.
public final class CodexDesktopReadStateProvider: HostReadStateProvider, @unchecked Sendable {
    struct ObservedUnreadKey: Hashable {
        let sessionID: String
        let stateSince: String
    }

    struct ResolutionSession {
        let previousUnread: Set<ObservedUnreadKey>
        let now: Date
        var sawCodexDesktop = false
        var loadedReadState: (
            desktop: CodexSQLiteOriginatorReader.DesktopDatabaseReadState,
            global: CodexSQLiteOriginatorReader.GlobalReadState,
            generation: CodexSQLiteOriginatorReader.ReadStateGeneration
        )?
        var nextObservedUnread = Set<ObservedUnreadKey>()
        var nextGraceDeadline: Date?
    }

    public let hostKind: DeckHostKind = .codexDesktop

    private let reader: CodexSQLiteOriginatorReader
    private let nowProvider: @Sendable () -> Date
    private let graceInterval: TimeInterval
    private let lock = NSLock()
    private var hasActiveSessions = false
    private var lastConsumedGeneration = CodexSQLiteOriginatorReader.ReadStateGeneration()
    private var observedUnreadKeys: Set<ObservedUnreadKey> = []
    private var earliestPendingGraceDeadline: Date?

    public init(
        reader: CodexSQLiteOriginatorReader,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        graceInterval: TimeInterval = HostResolver.defaultCodexReadStateGraceInterval
    ) {
        self.reader = reader
        self.nowProvider = nowProvider
        self.graceInterval = max(0, graceInterval)
    }

    public var hasVisitChanges: Bool {
        let (active, seenGen, deadline) = lock.withLock {
            (hasActiveSessions, lastConsumedGeneration, earliestPendingGraceDeadline)
        }
        guard active else { return false }
        if reader.hasReadStateChanges(since: seenGen) {
            return true
        }
        if let deadline, nowProvider() >= deadline {
            return true
        }
        return false
    }

    public func isMonitoringEnabled(t3Enabled: Bool) -> Bool {
        reader.databaseURL != nil
    }

    func beginResolutionSession() -> ResolutionSession {
        let previousUnread = lock.withLock { observedUnreadKeys }
        return ResolutionSession(previousUnread: previousUnread, now: nowProvider())
    }

    func resolveVisitTimestamp(
        for aggregate: MonitorSessionAggregate,
        nativeThreadID: String,
        session: inout ResolutionSession
    ) -> Date? {
        guard aggregate.isAlive, let threadID = nativeThreadID.nonEmptyTrimmed else {
            return nil
        }
        session.sawCodexDesktop = true
        let readState = session.loadedReadState ?? {
            let loaded = reader.readDesktopReadStateWithGeneration()
            session.loadedReadState = loaded
            return loaded
        }()

        let stateSince = aggregate.effectiveStateSince
        let completed = DeckSession.parseISO8601(stateSince)

        var bestVisit: Date?

        // A. Explicit positive read timestamp from Codex Desktop (`codex.db` `automation_runs.read_at` / `inbox_items.read_at`).
        if let explicitReadAt = readState.desktop.readAtByThreadID[threadID] {
            bestVisit = explicitReadAt
            if let completed, explicitReadAt >= completed {
                return explicitReadAt
            }
        }

        // B. Explicitly unread automation run (`read_at IS NULL`, `PENDING_REVIEW`/`ACCEPTED`) stays unread.
        if readState.desktop.unreadAutomationThreadIDs.contains(threadID) {
            return bestVisit
        }

        // C. Regular Codex Desktop thread read state (`electron-thread-read-state-v1` in `.codex-global-state.sqlite`).
        if aggregate.aggregatedState == .finished,
           !DeckSession.isTerminalExitReason(aggregate.effectiveReason),
           let completed,
           readState.global.hasValidReadState {
            let unreadKey = ObservedUnreadKey(sessionID: aggregate.sessionId, stateSince: stateSince)
            if readState.global.localUnreadThreadIDs.contains(threadID) {
                session.nextObservedUnread.insert(unreadKey)
            } else if session.previousUnread.contains(unreadKey) {
                return max(session.now, completed)
            } else {
                let deadline = completed.addingTimeInterval(graceInterval)
                if session.now >= deadline {
                    return max(session.now, completed)
                } else {
                    session.nextGraceDeadline = session.nextGraceDeadline.map { min($0, deadline) } ?? deadline
                }
            }
        }
        return bestVisit
    }

    func finishResolutionSession(_ session: ResolutionSession) {
        lock.withLock {
            hasActiveSessions = session.sawCodexDesktop
            if let loaded = session.loadedReadState {
                lastConsumedGeneration = loaded.generation
            }
            observedUnreadKeys = session.nextObservedUnread
            earliestPendingGraceDeadline = session.nextGraceDeadline
        }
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

    private final class MemoizingProcessInspector: ProcessInspecting, @unchecked Sendable {
        private let base: any ProcessInspecting
        private let lock = NSLock()
        private var cache: [Int: ProcessEnvironmentSnapshot?] = [:]

        init(base: any ProcessInspecting) {
            self.base = base
        }

        func inspectProcess(pid: Int) -> ProcessEnvironmentSnapshot? {
            if let existing = lock.withLock({ cache[pid] }) {
                return existing
            }
            let inspected = base.inspectProcess(pid: pid)
            lock.withLock { cache[pid] = inspected }
            return inspected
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

    private static func discoverMultiplexerPanes(processInspector: any ProcessInspecting) -> [WorkspaceHostCandidate] {
        var entries: [WorkspaceHostCandidate] = []

        // 1. tmux panes (`tmux list-panes -a -F "#{pane_id}\t#{pane_current_path}\t#{pane_pid}"`)
        if let tmuxBin = ExecutableLocator.resolve(for: .tmux, prependDefaultSearchDirectories: false) {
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
        let kittyDescriptor = DeckHostKind.kitty.descriptor
        if let kittenBin,
           runningBundles.contains(where: { kittyDescriptor.matchesBundleIdentifier($0) }) {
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

    private static let maxAncestryDepth = DarwinProcessAncestry.defaultMaxDepth
    private static let maxCachedProcesses = 512
    public static let defaultCodexReadStateGraceInterval: TimeInterval = 3.0

    private let t3Host: T3HostAdapter
    private let codexOriginatorReader: CodexSQLiteOriginatorReader
    private let codexReadStateProvider: CodexDesktopReadStateProvider
    private let readStateProviders: [any HostReadStateProvider]
    private let processInspector: any ProcessInspecting
    private let workspaceHostProbe: any WorkspaceHostProbing
    private let lock = NSLock()
    private var processCache: [ProcessCacheKey: ResolvedProcessChain] = [:]
    private var lastResolvedT3Enabled = true

    public init(
        t3Host: T3HostAdapter = .noop(),
        codexOriginatorReader: CodexSQLiteOriginatorReader = .disabled,
        processInspector: any ProcessInspecting = NoopProcessInspector(),
        workspaceHostProbe: any WorkspaceHostProbing = NoopWorkspaceHostProbe(),
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        codexReadStateGraceInterval: TimeInterval = HostResolver.defaultCodexReadStateGraceInterval,
        additionalReadStateProviders: [any HostReadStateProvider] = []
    ) {
        self.t3Host = t3Host
        self.codexOriginatorReader = codexOriginatorReader
        let codexProvider = CodexDesktopReadStateProvider(
            reader: codexOriginatorReader,
            nowProvider: nowProvider,
            graceInterval: codexReadStateGraceInterval
        )
        self.codexReadStateProvider = codexProvider
        self.readStateProviders = [t3Host, codexProvider] + additionalReadStateProviders
        self.processInspector = processInspector
        self.workspaceHostProbe = workspaceHostProbe
    }

    public var hasVisitChanges: Bool {
        let t3Enabled = lock.withLock { lastResolvedT3Enabled }
        return readStateProviders.contains { provider in
            provider.isMonitoringEnabled(t3Enabled: t3Enabled) && provider.hasVisitChanges
        }
    }

    public func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind> {
        Set(readStateProviders.compactMap { provider in
            provider.isMonitoringEnabled(t3Enabled: t3Enabled) ? provider.hostKind : nil
        })
    }

    public func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?) {
        if let systemProbe = workspaceHostProbe as? SystemWorkspaceHostProbe {
            systemProbe.onInventoryUpdated = handler
        }
    }

    public static func live(
        t3Host: T3HostAdapter? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        let inspector = SysctlProcessInspector()
        return Self(
            t3Host: t3Host ?? T3HostAdapter.live(homeDirectory: homeDirectory, environment: environment),
            codexOriginatorReader: CodexSQLiteOriginatorReader.standard(environment: environment, homeDirectory: homeDirectory),
            processInspector: inspector,
            workspaceHostProbe: SystemWorkspaceHostProbe(processInspector: inspector)
        )
    }

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        lock.withLock { lastResolvedT3Enabled = t3Enabled }
        // Only process-backed sessions can be associated with a terminal or T3.
        // A Web service's parent terminal and working directory are not its UI.
        let needsIdentity = t3Enabled && snapshot.sessions.contains { !$0.archived && $0.harness.usesProcessHost }
        let t3Catalog: T3IdentityCatalog
        if needsIdentity {
            t3Catalog = t3Host.identityCatalogWithGeneration().catalog
        } else {
            t3Catalog = .empty
        }

        var hostsBySessionID: [String: DeckHost] = [:]
        var persistentIDs: Set<String> = []
        var externalLinks: [String: String] = [:]
        var visits: [String: Date] = [:]
        var activeCacheKeys = Set<ProcessCacheKey>()

        var loadedCodexOriginators: [String: String]?
        var codexReadStateSession = codexReadStateProvider.beginResolutionSession()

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
            let desktopHost = aggregate.harness.hostMetadata.desktopHost
            let codexOriginator: String?
            if desktopHost == .codexDesktop {
                let originators = loadedCodexOriginators ?? {
                    let loaded = reader.originatorsSnapshot()
                    loadedCodexOriginators = loaded
                    return loaded
                }()
                codexOriginator = candidateNativeIDs.lazy.compactMap { id in
                    id.nonEmptyTrimmed.flatMap { originators[$0] }
                }.first
            } else {
                codexOriginator = nil
            }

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
                        bundleId: DeckHostKind.t3.bundleIdentifier
                    )
                } else {
                    resolvedHost = fallbackHost
                }
            }

            hostsBySessionID[aggregate.sessionId] = resolvedHost
            if let link = resolvedHost.deepLink {
                externalLinks[aggregate.sessionId] = link
            }

            if case .codexDesktop(let desktopNativeID, _) = resolvedHost,
               let visitedAt = codexReadStateProvider.resolveVisitTimestamp(
                   for: aggregate,
                   nativeThreadID: desktopNativeID,
                   session: &codexReadStateSession
               ) {
                visits[aggregate.sessionId] = visitedAt
            }
        }

        codexReadStateProvider.finishResolutionSession(codexReadStateSession)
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
        return chain.ancestorBundleIDs.first { HostDescriptor.isKnownOuterTerminalBundle($0) }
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

        DarwinProcessAncestry.walk(startingAt: startPID, maxDepth: maxAncestryDepth) { currentPID in
            guard let snap = processInspector.inspectProcess(pid: currentPID) else {
                return nil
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
            return snap.ppid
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
        let termProgram = env["TERM_PROGRAM"]?.nonEmptyTrimmed

        let t3Descriptor = DeckHostKind.t3.descriptor
        let hasLiveT3ProcessAncestry = t3Descriptor.matchesProcessAncestry(
            cfBundleEnv: cfBundleEnv,
            ancestorBundles: bundles,
            ancestorAppNames: appNames
        )
        let hasCodexT3Originator = t3Descriptor.matchesCodexOriginator(codexOriginator)
            && !hasInactiveT3Match
            && chain == nil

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
                bundleId: t3Descriptor.primaryBundleIdentifier
            )
        }

        // 3. Codex Desktop (primary bundle identifier or `state_5.sqlite` originator)
        if desktopHost == .codexDesktop {
            let codexDescriptor = DeckHostKind.codexDesktop.descriptor
            if codexDescriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || codexDescriptor.matchesCodexOriginator(codexOriginator) {
                return .codexDesktop(nativeSessionId: primaryNativeID, workspacePath: workspacePath)
            }
        }

        // 4. tmux (`TMUX_PANE` present — works deterministically even inside status-only outer terminals!)
        if let paneId = env["TMUX_PANE"]?.nonEmptyTrimmed {
            let socketPath: String? = env["TMUX"]?.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .flatMap { String($0).nonEmptyTrimmed }
            let outerBundle = bundles.first { HostDescriptor.isKnownOuterTerminalBundle($0) }
                ?? cfBundleEnv.flatMap { HostDescriptor.isKnownOuterTerminalBundle($0) ? $0 : nil }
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
        if DeckHostKind.cursor.descriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
            || env["CURSOR_TRACE_ID"]?.nonEmptyTrimmed != nil {
            return .cursor(workspacePath: workspacePath)
        }

        // 9. VS Code
        let vscodeDescriptor = DeckHostKind.vscode.descriptor
        if vscodeDescriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
            || vscodeDescriptor.matchesTermProgram(termProgram) {
            return .vscode(workspacePath: workspacePath)
        }

        // 10. Zed
        let zedDescriptor = DeckHostKind.zed.descriptor
        if zedDescriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
            || env["ZED_TERM"]?.lowercased() == "true"
            || zedDescriptor.matchesTermProgram(termProgram) {
            return .zed(workspacePath: workspacePath)
        }

        // 11. Status-only terminals (zero AppleScript / zero UI element scripting per ADR-0002)
        for descriptor in HostDescriptor.statusOnlyTerminalDescriptors {
            if descriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || descriptor.matchesTermProgram(termProgram) {
                return .statusOnly(
                    kind: descriptor.kind,
                    terminalName: descriptor.displayName,
                    bundleId: descriptor.primaryBundleIdentifier
                )
            }
        }
        for terminal in HostDescriptor.additionalOuterTerminals {
            if terminal.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || terminal.matchesTermProgram(termProgram) {
                return .statusOnly(
                    kind: terminal.hostKind,
                    terminalName: terminal.displayName,
                    bundleId: terminal.bundleIdentifier
                )
            }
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
