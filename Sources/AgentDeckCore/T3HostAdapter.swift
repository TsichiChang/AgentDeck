import AppKit
import Darwin
import Foundation
import SQLite3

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
        return (harness.definition?.driverAliases ?? []) + [harness.rawValue]
    }
}

public protocol T3IdentityReading: Sendable {
    var needsRefresh: Bool { get }
    func snapshot() -> T3IdentityCatalog
}

public extension T3IdentityReading {
    var needsRefresh: Bool { false }
}

public struct NoopT3IdentityReader: T3IdentityReading {
    public init() {}
    public func snapshot() -> T3IdentityCatalog { .empty }
}

/// Strictly read-only (`SQLITE_OPEN_READONLY`) correlation against T3 Code's local `statev2.sqlite`.
/// Never reads or exposes T3's `status` column so `agent-monitor` remains the sole canonical 6-state source.
public final class T3SQLiteIdentityReader: T3IdentityReading, @unchecked Sendable {
    public let userdataDirectoryPath: String
    public var databasePath: String {
        URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("statev2.sqlite").path
    }
    public var environmentIdPath: String {
        URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("environment-id").path
    }

    private let cache = ReadOnlySQLiteSnapshotCache<T3IdentityCatalog>(initialValue: .empty)

    public init(userdataDirectoryPath: String) {
        self.userdataDirectoryPath = T3Paths.normalizePath(userdataDirectoryPath)
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        Self(userdataDirectoryPath: T3Paths.userdataDirectoryPath(homeDirectory: homeDirectory, environment: environment))
    }

    private var watchedPaths: [String] {
        [databasePath, databasePath + "-wal", environmentIdPath]
    }

    public var needsRefresh: Bool { cache.needsRefresh(watchedPaths: watchedPaths) }

    public func snapshot() -> T3IdentityCatalog {
        cache.value(watchedPaths: watchedPaths) {
            Self.readCatalog(databasePath: databasePath, environmentIdPath: environmentIdPath)
        }
    }

    private static func readCatalog(databasePath: String, environmentIdPath: String) -> T3IdentityCatalog {
        let environmentId = T3Paths.readEnvironmentId(at: environmentIdPath)
        let matches: [T3IdentityMatch] = ReadOnlySQLiteSnapshotCache<T3IdentityCatalog>.withReadOnlyDatabase(
            at: databasePath,
            busyTimeoutMs: 200
        ) { db in
            // Some T3 databases only expose the thread projection. Keep identity resolution
            // and the monitor timestamp comparison available without the run projection.
            let runColumns = ["thread_id", "ordinal", "completed_at"]
            let hasRuns = runColumns.allSatisfy { column in
                sqlite3_table_column_metadata(db, nil, "orchestration_v2_projection_runs", column,
                                              nil, nil, nil, nil, nil) == SQLITE_OK
            }
            let runJoin = hasRuns ? """
            LEFT JOIN orchestration_v2_projection_runs r
              ON r.thread_id = pt.thread_id AND r.ordinal = pt.last_run_ordinal
            """ : ""
            // A fork owns its visits and deep link even when rootThreadId points to
            // the original conversation. Only subagents inherit their parent's
            // visible thread. Walk down from owners so cycles cannot recurse.
            let sql = """
            WITH RECURSIVE lineage(thread_id, parent_id, fork_source) AS (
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
            ), owners(thread_id, target_id, fork_source) AS (
              SELECT thread_id, thread_id, fork_source FROM lineage WHERE parent_id IS NULL
              UNION ALL
              SELECT child.thread_id, owner.target_id, owner.fork_source
              FROM owners owner JOIN lineage child ON child.parent_id = owner.thread_id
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
              owners.fork_source, origin.title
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

            func resultVisit() -> Date? {
                guard let visit = DeckSession.parseISO8601(columnText(10)) else { return nil }
                // Codex can round a completion down to whole seconds. If T3 knows the run,
                // a visit must also cover its precise completion, never an in-flight reply.
                if sqlite3_column_type(stmt, 11) != SQLITE_NULL {
                    guard let completed = DeckSession.parseISO8601(columnText(12)), visit >= completed else { return nil }
                }
                return visit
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
        } ?? []

        return T3IdentityCatalog(environmentId: environmentId, matches: matches)
    }
}

/// Auto-detects local T3 Code availability (`t3` CLI, `T3 Code*.app` / `com.t3tools.t3code*`, `~/.t3/userdata`).
public struct LocalT3AvailabilityDetector: T3AvailabilityDetecting {
    private let homeDirectory: String
    private let environment: [String: String]
    private let applicationDirectories: [String]
    private let cliSearchPaths: [String]?
    private let bundleURLResolver: @Sendable (String) -> URL?
    private let includeRunningApplications: Bool

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationDirectories: [String]? = nil,
        cliSearchPaths: [String]? = nil,
        bundleURLResolver: (@Sendable (String) -> URL?)? = nil
    ) {
        let normalizedHome = T3Paths.normalizePath(homeDirectory)
        self.homeDirectory = normalizedHome
        self.environment = environment
        self.applicationDirectories = applicationDirectories ?? [
            "/Applications",
            URL(fileURLWithPath: normalizedHome).appendingPathComponent("Applications").path
        ]
        self.cliSearchPaths = cliSearchPaths
        self.includeRunningApplications = (bundleURLResolver == nil && applicationDirectories == nil)
        self.bundleURLResolver = bundleURLResolver ?? { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }
    }

    public func detect() -> T3AvailabilitySnapshot {
        let fm = FileManager.default

        let cliPath = T3Paths.resolveCLIExecutable(
            homeDirectory: homeDirectory,
            environment: environment,
            explicitCandidates: cliSearchPaths
        )
        let appBundlePath = T3Paths.resolveAppBundleURL(
            homeDirectory: homeDirectory,
            applicationDirectories: applicationDirectories,
            includeRunningApplications: includeRunningApplications,
            bundleURLResolver: bundleURLResolver
        ).map { T3Paths.normalizePath($0.path) }

        let candidateUserdata = T3Paths.userdataDirectoryPath(
            homeDirectory: homeDirectory,
            environment: environment
        )
        var isUserdataDir: ObjCBool = false
        let userdataExists = fm.fileExists(atPath: candidateUserdata, isDirectory: &isUserdataDir) && isUserdataDir.boolValue
        let candidateDB = URL(fileURLWithPath: candidateUserdata).appendingPathComponent("statev2.sqlite").path
        let dbPath = fm.isReadableFile(atPath: candidateDB) ? candidateDB : nil
        let envIdPath = URL(fileURLWithPath: candidateUserdata).appendingPathComponent("environment-id").path
        let environmentId = T3Paths.readEnvironmentId(at: envIdPath)

        return T3AvailabilitySnapshot(
            cliExecutablePath: cliPath,
            appBundlePath: appBundlePath,
            userdataDirectoryPath: userdataExists ? candidateUserdata : nil,
            stateDatabasePath: dbPath,
            environmentId: environmentId
        )
    }
}
