import AgentDeckDomain
import Foundation
import SQLite3

// MARK: - T3 Identity Value Models

public struct T3IdentityMatch: Equatable, Sendable {
    public var nativeId: String
    public var identity: T3ThreadIdentity
    public var lastVisitedAt: Date?
    public var isArchived: Bool
    public var isDeleted: Bool

    public init(
        nativeId: String,
        identity: T3ThreadIdentity,
        lastVisitedAt: Date? = nil,
        isArchived: Bool = false,
        isDeleted: Bool = false
    ) {
        self.nativeId = nativeId
        self.identity = identity
        self.lastVisitedAt = lastVisitedAt
        self.isArchived = isArchived
        self.isDeleted = isDeleted
    }

    public var isActive: Bool {
        !isArchived && !isDeleted
    }
}

public struct T3IdentityCatalog: Equatable, Sendable {
    public var environmentId: String?
    private let byDriverAndNativeId: [String: T3IdentityMatch]
    private let byNativeId: [String: T3IdentityMatch]

    public static let empty = T3IdentityCatalog(environmentId: nil, matches: [])

    public init(environmentId: String?, matches: [T3IdentityMatch]) {
        self.environmentId = environmentId?.nonEmptyTrimmed
        var driverMap: [String: T3IdentityMatch] = [:]
        var plainMap: [String: T3IdentityMatch] = [:]
        // Prefer active (`!isArchived && !isDeleted`) matches over archived/deleted rows, preserving newest-first order within each tier.
        for match in matches {
            if let existingPlain = plainMap[match.nativeId] {
                if !existingPlain.isActive && match.isActive {
                    plainMap[match.nativeId] = match
                }
            } else {
                plainMap[match.nativeId] = match
            }
            if let driver = match.identity.driver?.lowercased() {
                let composite = "\(driver)|\(match.nativeId)"
                if let existingDriver = driverMap[composite] {
                    if !existingDriver.isActive && match.isActive {
                        driverMap[composite] = match
                    }
                } else {
                    driverMap[composite] = match
                }
            }
        }
        self.byDriverAndNativeId = driverMap
        self.byNativeId = plainMap
    }

    public func match(harness: DeckHarness, nativeSessionIDs: [String]) -> T3IdentityMatch? {
        let expectedDrivers = Self.expectedT3Drivers(for: harness)
        guard !expectedDrivers.isEmpty else { return nil }
        for rawId in nativeSessionIDs {
            guard let candidate = rawId.nonEmptyTrimmed else { continue }
            for driver in expectedDrivers {
                if let exact = byDriverAndNativeId["\(driver)|\(candidate)"] {
                    return exact
                }
            }
            if let fallback = byNativeId[candidate] {
                if let rowDriver = fallback.identity.driver?.lowercased(),
                   !rowDriver.isEmpty,
                   !expectedDrivers.contains(rowDriver) {
                    continue
                }
                return fallback
            }
        }
        return nil
    }

    public static func expectedT3Drivers(for harness: DeckHarness) -> [String] {
        guard harness.usesProcessHost else { return [] }
        return harness.hostMetadata.driverAliases + [harness.rawValue]
    }
}

// MARK: - Single Shared WAL-Cached Read-Only T3 SQLite Store

/// Strictly read-only (`SQLITE_OPEN_READONLY`) WAL-cached `statev2.sqlite` store serving BOTH
/// thread/fork/subagent/visit correlation AND active `projection_projects` discovery from one
/// shared `ReadOnlySQLiteSnapshotCache`.
///
/// Per ADR-0002, this store NEVER reads T3's `status` column so `agent-monitor` remains the
/// sole canonical 6-state truth.
public final class T3SQLiteStore: @unchecked Sendable {
    private struct CachedStateSnapshot: Sendable {
        var catalog: T3IdentityCatalog
        var rawProjects: [DeckProject]

        static let empty = CachedStateSnapshot(catalog: .empty, rawProjects: [])
    }

    private let databasePathProvider: @Sendable () -> String
    private let environmentIdPathProvider: @Sendable () -> String
    private let isDisabled: Bool

    private let stateCache = ReadOnlySQLiteSnapshotCache<CachedStateSnapshot>(initialValue: .empty)
    private let statsLock = NSLock()
    private var _databaseOpenCount = 0
    private var _lastConsumedCatalogGeneration: UInt64 = 0

    var databaseOpenCount: Int {
        statsLock.withLock { _databaseOpenCount }
    }

    public init(
        databasePathProvider: @escaping @Sendable () -> String,
        environmentIdPathProvider: @escaping @Sendable () -> String,
        isDisabled: Bool = false
    ) {
        self.databasePathProvider = databasePathProvider
        self.environmentIdPathProvider = environmentIdPathProvider
        self.isDisabled = isDisabled
    }

    public convenience init(
        databasePath: String,
        environmentIdPath: String? = nil,
        isDisabled: Bool = false
    ) {
        let normalizedDB = T3Paths.normalizePath(databasePath)
        let normalizedEnvID = environmentIdPath.map(T3Paths.normalizePath)
            ?? URL(fileURLWithPath: normalizedDB)
                .deletingLastPathComponent()
                .appendingPathComponent("environment-id").path
        self.init(
            databasePathProvider: { normalizedDB },
            environmentIdPathProvider: { normalizedEnvID },
            isDisabled: isDisabled
        )
    }

    public static let disabled = T3SQLiteStore(
        databasePathProvider: { "/nonexistent/statev2.sqlite" },
        environmentIdPathProvider: { "/nonexistent/environment-id" },
        isDisabled: true
    )

    private var watchedDatabasePaths: [String] {
        let db = databasePathProvider()
        return [db, db + "-wal", environmentIdPathProvider()]
    }

    public var snapshotGeneration: UInt64 {
        guard !isDisabled else { return 0 }
        return stateCache.generation
    }

    public var needsRefresh: Bool {
        guard !isDisabled else { return false }
        return stateCache.needsRefresh(watchedPaths: watchedDatabasePaths)
    }

    /// True if either `statev2.sqlite` changed on disk OR another consumer (such as `listProjects()`)
    /// already reloaded the shared WAL cache to a newer generation since the caller's last read.
    public func hasChanges(since generation: UInt64) -> Bool {
        guard !isDisabled else { return false }
        return stateCache.generation != generation || stateCache.needsRefresh(watchedPaths: watchedDatabasePaths)
    }

    public var hasUnconsumedCatalogChanges: Bool {
        guard !isDisabled else { return false }
        let lastSeen = statsLock.withLock { _lastConsumedCatalogGeneration }
        return hasChanges(since: lastSeen)
    }

    public func identityCatalog() -> T3IdentityCatalog {
        loadStateSnapshot().value.catalog
    }

    public func identityCatalogWithGeneration() -> (catalog: T3IdentityCatalog, generation: UInt64) {
        let loaded = loadStateSnapshot()
        statsLock.withLock { _lastConsumedCatalogGeneration = loaded.generation }
        return (loaded.value.catalog, loaded.generation)
    }

    /// Returns active non-archived, non-deleted `projection_projects` folders that currently exist on disk,
    /// served from the exact same WAL-cached `statev2.sqlite` snapshot as `identityCatalog()`.
    public func readProjects() -> [DeckProject] {
        guard !isDisabled else { return [] }
        let rawProjects = loadStateSnapshot().value.rawProjects
        let fm = FileManager.default
        return rawProjects.filter { project in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: project.path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    public func listProjects() async -> [DeckProject] {
        guard !isDisabled else { return [] }
        return await Task.detached(priority: .utility) { [self] in
            self.readProjects()
        }.value
    }

    private func loadStateSnapshot() -> (value: CachedStateSnapshot, generation: UInt64) {
        guard !isDisabled else { return (.empty, 0) }
        let dbPath = databasePathProvider()
        let envIdPath = environmentIdPathProvider()
        return stateCache.valueWithGeneration(watchedPaths: [dbPath, dbPath + "-wal", envIdPath]) {
            self.readCombinedStateSnapshot(databasePath: dbPath, environmentIdPath: envIdPath)
        }
    }

    private func readCombinedStateSnapshot(databasePath: String, environmentIdPath: String) -> CachedStateSnapshot {
        let environmentId = T3Paths.readEnvironmentId(at: environmentIdPath)
        let loaded: (matches: [T3IdentityMatch], rawProjects: [DeckProject]) =
            ReadOnlySQLiteSnapshotCache<CachedStateSnapshot>.withReadOnlyDatabase(
                at: databasePath,
                busyTimeoutMs: 200
            ) { db in
                self.statsLock.withLock { self._databaseOpenCount += 1 }
                let matches = Self.queryIdentityMatches(db: db, environmentId: environmentId)
                let projects = Self.queryRawProjects(db: db)
                return (matches, projects)
            } ?? ([], [])

        return CachedStateSnapshot(
            catalog: T3IdentityCatalog(environmentId: environmentId, matches: loaded.matches),
            rawProjects: loaded.rawProjects
        )
    }

    private static func queryIdentityMatches(db: OpaquePointer, environmentId: String?) -> [T3IdentityMatch] {
        // Some T3 databases only expose the thread projection. Keep identity resolution
        // and the monitor timestamp comparison available without the run projection.
        let runColumns = ["thread_id", "ordinal", "completed_at"]
        let hasRuns = runColumns.allSatisfy { column in
            sqlite3_table_column_metadata(
                db, nil, "orchestration_v2_projection_runs", column,
                nil, nil, nil, nil, nil
            ) == SQLITE_OK
        }
        let runJoin = hasRuns ? """
        LEFT JOIN orchestration_v2_projection_runs r
          ON r.thread_id = pt.thread_id AND r.ordinal = pt.last_run_ordinal
        """ : ""
        // A fork owns its visits and deep link even when rootThreadId points to
        // the original conversation. Only subagents inherit their parent's
        // visible thread. Materialize `lineage` once so SQLite never flattens it
        // into an O(N^2) per-row full table JSON scan inside the recursive step.
        // Walk down from owners so cycles cannot recurse.
        // Intentionally omits any T3 `status` column (ADR-0002).
        let sql = """
        WITH RECURSIVE lineage(thread_id, parent_id, fork_source) AS MATERIALIZED (
          SELECT thread_id, CASE WHEN json_valid(payload_json) THEN
            CASE WHEN json_extract(payload_json, '$.lineage.relationshipToParent') = 'subagent'
              THEN COALESCE(
                json_extract(payload_json, '$.lineage.parentThreadId'),
                json_extract(payload_json, '$.lineage.rootThreadId')
              )
            END
          END,
          CASE WHEN json_valid(payload_json) THEN
            CASE WHEN json_extract(payload_json, '$.lineage.relationshipToParent') = 'fork'
              THEN json_extract(payload_json, '$.lineage.parentThreadId')
            END
          END
          FROM orchestration_v2_projection_threads
        ), subagents(thread_id, parent_id) AS MATERIALIZED (
          SELECT thread_id, parent_id FROM lineage WHERE parent_id IS NOT NULL
        ), owners(thread_id, target_id, fork_source) AS (
          SELECT thread_id, thread_id, fork_source FROM lineage WHERE parent_id IS NULL
          UNION ALL
          SELECT child.thread_id, owner.target_id, owner.fork_source
          FROM owners owner JOIN subagents child ON child.parent_id = owner.thread_id
        )
        SELECT
          COALESCE(
            CASE WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') END,
            pt.provider_session_id
          ) AS native_id,
          COALESCE(
            pt.driver,
            CASE WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.nativeThreadRef.driver') END
          ) AS driver,
          pt.thread_id AS source_thread_id,
          COALESCE(rt.thread_id, t.thread_id) AS target_thread_id,
          COALESCE(rt.project_id, t.project_id) AS project_id,
          COALESCE(rt.title, t.title) AS title,
          p.workspace_root AS workspace_root,
          COALESCE(
            CASE WHEN rt.payload_json IS NOT NULL AND json_valid(rt.payload_json) THEN json_extract(rt.payload_json, '$.worktreePath') END,
            CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.worktreePath') END
          ) AS worktree_path,
          (
            t.archived_at IS NOT NULL
            OR (rt.thread_id IS NOT NULL AND rt.archived_at IS NOT NULL)
            OR (p.project_id IS NOT NULL AND p.archived_at IS NOT NULL)
          ) AS is_archived,
          (
            t.deleted_at IS NOT NULL
            OR (rt.thread_id IS NOT NULL AND rt.deleted_at IS NOT NULL)
            OR (p.project_id IS NOT NULL AND p.deleted_at IS NOT NULL)
          ) AS is_deleted,
          CASE WHEN json_valid(COALESCE(rt.payload_json, t.payload_json))
            THEN json_extract(COALESCE(rt.payload_json, t.payload_json), '$.lastVisitedAt')
          END AS last_visited_at,
          \(hasRuns ? "r.thread_id, r.completed_at" : "NULL, NULL"),
          owners.fork_source, origin.title,
          CASE WHEN json_valid(COALESCE(rt.payload_json, t.payload_json))
            THEN json_extract(COALESCE(rt.payload_json, t.payload_json), '$.opens.openedAt')
          END AS opened_at_ms
        FROM orchestration_v2_projection_provider_threads pt
        JOIN orchestration_v2_projection_threads t ON t.thread_id = pt.thread_id
        \(runJoin)
        LEFT JOIN owners ON owners.thread_id = t.thread_id
        LEFT JOIN orchestration_v2_projection_threads rt ON rt.thread_id = owners.target_id
        LEFT JOIN orchestration_v2_projection_threads origin
          ON origin.thread_id = owners.fork_source AND origin.deleted_at IS NULL AND origin.archived_at IS NULL
        LEFT JOIN projection_projects p ON p.project_id = COALESCE(rt.project_id, t.project_id)
        WHERE (
          (json_valid(pt.payload_json) AND json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') IS NOT NULL)
          OR pt.provider_session_id IS NOT NULL
        )
        ORDER BY
          (is_deleted = 0 AND is_archived = 0) DESC,
          pt.updated_at DESC,
          COALESCE(pt.last_run_ordinal, 0) DESC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        func columnText(_ index: Int32) -> String? {
            guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
            return String(cString: ptr).nonEmptyTrimmed
        }

        func columnEpochMillisecondsDate(_ index: Int32) -> Date? {
            let type = sqlite3_column_type(stmt, index)
            guard type == SQLITE_INTEGER || type == SQLITE_FLOAT else { return nil }
            let ms = sqlite3_column_double(stmt, index)
            guard ms.isFinite, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: ms / 1000.0)
        }

        func resultVisit() -> Date? {
            guard let visited = DeckSession.parseISO8601(columnText(10)) else { return nil }
            // T3 clamps `$.lastVisitedAt` to the thread's latest T3 activity timestamp, while
            // recording the wall-clock click timestamp in `$.opens.openedAt` (epoch ms).
            // Require `lastVisitedAt` to exist (subagent rows inherit `opens.openedAt` without a visit),
            // then take `max(lastVisitedAt, openedAt)` so selecting a finished thread in T3 still
            // clears unread state when Codex's `stateSince` lands slightly after T3's `updatedAt`.
            let effectiveVisit = columnEpochMillisecondsDate(15).map { max(visited, $0) } ?? visited
            // Codex can round a completion down to whole seconds. If T3 knows the run,
            // a visit must also cover its precise completion, never an in-flight reply.
            if sqlite3_column_type(stmt, 11) != SQLITE_NULL {
                guard let completed = DeckSession.parseISO8601(columnText(12)), effectiveVisit >= completed else { return nil }
            }
            return effectiveVisit
        }

        var loaded: [T3IdentityMatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let nativeId = columnText(0),
                  let targetThreadId = columnText(3) else {
                continue
            }
            let identity = T3ThreadIdentity(
                threadId: targetThreadId,
                sourceThreadId: columnText(2),
                forkedFromThreadId: columnText(13),
                forkedFromTitle: columnText(14),
                projectId: columnText(4),
                title: columnText(5),
                workspaceRoot: columnText(6).map(T3Paths.normalizePath),
                worktreePath: columnText(7).map(T3Paths.normalizePath),
                driver: columnText(1),
                environmentId: environmentId
            )
            let isArchived = sqlite3_column_int(stmt, 8) != 0
            let isDeleted = sqlite3_column_int(stmt, 9) != 0
            loaded.append(
                T3IdentityMatch(
                    nativeId: nativeId,
                    identity: identity,
                    lastVisitedAt: resultVisit(),
                    isArchived: isArchived,
                    isDeleted: isDeleted
                )
            )
        }
        return loaded
    }

    private static func queryRawProjects(db: OpaquePointer) -> [DeckProject] {
        let sql = """
        SELECT project_id, workspace_root
        FROM projection_projects
        WHERE deleted_at IS NULL AND archived_at IS NULL
        ORDER BY updated_at DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var seen = Set<String>()
        var projects: [DeckProject] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pathPtr = sqlite3_column_text(stmt, 1) else { continue }
            let normalized = T3Paths.normalizePath(String(cString: pathPtr))
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            let rawID = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            let id = DeckProject.stableProjectID(rawID: rawID, normalizedPath: normalized)
            projects.append(DeckProject(id: id, path: normalized))
        }
        return projects
    }
}
