import AgentDeckDomain
import Foundation
import SQLite3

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
/// observation, and the 3-second completion grace-window deadline behind `HostReadStateProvider`.
public final class CodexDesktopReadStateProvider: HostReadStateProvider, @unchecked Sendable {
    public static let defaultReadStateGraceInterval: TimeInterval = 3.0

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
        graceInterval: TimeInterval = CodexDesktopReadStateProvider.defaultReadStateGraceInterval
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
