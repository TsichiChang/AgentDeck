import AppKit
import Darwin
import Foundation
import SQLite3

public struct T3IdentityMatch: Equatable, Sendable {
    public var nativeId: String
    public var identity: T3ThreadIdentity
    public var isArchived: Bool
    public var isDeleted: Bool

    public init(
        nativeId: String,
        identity: T3ThreadIdentity,
        isArchived: Bool = false,
        isDeleted: Bool = false
    ) {
        self.nativeId = nativeId
        self.identity = identity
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
        // Matches arrive ordered by newest `pt.updated_at DESC`; keep first seen per key.
        for match in matches {
            if plainMap[match.nativeId] == nil {
                plainMap[match.nativeId] = match
            }
            if let driver = match.identity.driver?.lowercased() {
                let composite = "\(driver)|\(match.nativeId)"
                if driverMap[composite] == nil {
                    driverMap[composite] = match
                }
            }
        }
        self.byDriverAndNativeId = driverMap
        self.byNativeId = plainMap
    }

    public func match(harness: DeckHarness, nativeSessionIDs: [String]) -> T3IdentityMatch? {
        let expectedDrivers = Self.expectedT3Drivers(for: harness)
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
        switch harness {
        case .claude: ["claudeagent", "claude"]
        case .codex: ["codex"]
        case .agy: ["antigravity", "agy"]
        case .pi: ["pi"]
        }
    }
}

public protocol T3IdentityReading: Sendable {
    func snapshot() -> T3IdentityCatalog
}

public struct NoopT3IdentityReader: T3IdentityReading {
    public init() {}
    public func snapshot() -> T3IdentityCatalog { .empty }
}

/// Strictly read-only (`SQLITE_OPEN_READONLY`) correlation against T3 Code's local `statev2.sqlite`.
/// Never reads or exposes T3's `status` column so `agent-monitor` remains the sole canonical 6-state source.
public final class T3SQLiteIdentityReader: T3IdentityReading, @unchecked Sendable {
    struct FileStamp: Equatable {
        var exists: Bool
        var mtimeSec: Int
        var mtimeNsec: Int
        var size: Int64

        static func inspect(_ path: String) -> Self {
            var info = Darwin.stat()
            guard stat(path, &info) == 0 else {
                return Self(exists: false, mtimeSec: 0, mtimeNsec: 0, size: 0)
            }
            return Self(
                exists: true,
                mtimeSec: info.st_mtimespec.tv_sec,
                mtimeNsec: info.st_mtimespec.tv_nsec,
                size: info.st_size
            )
        }
    }

    private struct CacheStamp: Equatable {
        var db: FileStamp
        var wal: FileStamp
        var envFile: FileStamp
    }

    public let userdataDirectoryPath: String
    public var databasePath: String {
        URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("statev2.sqlite").path
    }
    public var environmentIdPath: String {
        URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("environment-id").path
    }

    private let lock = NSLock()
    private var lastStamp: CacheStamp?
    private var cachedCatalog: T3IdentityCatalog = .empty

    public init(userdataDirectoryPath: String) {
        self.userdataDirectoryPath = T3Client.normalizePath(userdataDirectoryPath)
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        let base = environment["T3CODE_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".t3").path
        let userdata = URL(fileURLWithPath: base).appendingPathComponent("userdata").path
        return Self(userdataDirectoryPath: userdata)
    }

    public func snapshot() -> T3IdentityCatalog {
        let dbPath = databasePath
        let currentStamp = CacheStamp(
            db: .inspect(dbPath),
            wal: .inspect(dbPath + "-wal"),
            envFile: .inspect(environmentIdPath)
        )

        return lock.withLock {
            if lastStamp == currentStamp {
                return cachedCatalog
            }
            let loaded = Self.readCatalog(
                databasePath: dbPath,
                environmentIdPath: environmentIdPath
            )
            lastStamp = currentStamp
            cachedCatalog = loaded
            return loaded
        }
    }

    private static func readEnvironmentId(at path: String) -> String? {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return raw.nonEmptyTrimmed
    }

    private static func readCatalog(databasePath: String, environmentIdPath: String) -> T3IdentityCatalog {
        let environmentId = readEnvironmentId(at: environmentIdPath)
        guard FileManager.default.isReadableFile(atPath: databasePath) else {
            return T3IdentityCatalog(environmentId: environmentId, matches: [])
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return T3IdentityCatalog(environmentId: environmentId, matches: [])
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let sql = """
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
          ) AS is_deleted
        FROM orchestration_v2_projection_provider_threads pt
        JOIN orchestration_v2_projection_threads t ON t.thread_id = pt.thread_id
        LEFT JOIN orchestration_v2_projection_threads rt ON rt.thread_id = COALESCE(
          CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.lineage.rootThreadId') END,
          CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.lineage.parentThreadId') END,
          t.thread_id
        )
        LEFT JOIN projection_projects p ON p.project_id = COALESCE(rt.project_id, t.project_id)
        WHERE (
          (json_valid(pt.payload_json) AND json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') IS NOT NULL)
          OR pt.provider_session_id IS NOT NULL
        )
        ORDER BY pt.updated_at DESC, COALESCE(pt.last_run_ordinal, 0) DESC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return T3IdentityCatalog(environmentId: environmentId, matches: [])
        }
        defer { sqlite3_finalize(stmt) }

        func columnText(_ index: Int32) -> String? {
            guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
            return String(cString: ptr).nonEmptyTrimmed
        }

        var matches: [T3IdentityMatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let nativeId = columnText(0),
                  let targetThreadId = columnText(3) else {
                continue
            }
            let identity = T3ThreadIdentity(
                threadId: targetThreadId,
                sourceThreadId: columnText(2),
                projectId: columnText(4),
                title: columnText(5),
                workspaceRoot: columnText(6).map(T3Client.normalizePath),
                worktreePath: columnText(7).map(T3Client.normalizePath),
                driver: columnText(1),
                environmentId: environmentId
            )
            let isArchived = sqlite3_column_int(stmt, 8) != 0
            let isDeleted = sqlite3_column_int(stmt, 9) != 0
            matches.append(
                T3IdentityMatch(
                    nativeId: nativeId,
                    identity: identity,
                    isArchived: isArchived,
                    isDeleted: isDeleted
                )
            )
        }

        return T3IdentityCatalog(environmentId: environmentId, matches: matches)
    }
}

/// Auto-detects local T3 Code availability (`t3` CLI, `T3 Code*.app` / `com.t3tools.t3code`, `~/.t3/userdata`).
public struct LocalT3AvailabilityDetector: T3AvailabilityDetecting {
    private let homeDirectory: String
    private let environment: [String: String]
    private let applicationDirectories: [String]
    private let cliSearchPaths: [String]?
    private let bundleURLResolver: @Sendable (String) -> URL?

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationDirectories: [String]? = nil,
        cliSearchPaths: [String]? = nil,
        bundleURLResolver: (@Sendable (String) -> URL?)? = nil
    ) {
        let normalizedHome = T3Client.normalizePath(homeDirectory)
        self.homeDirectory = normalizedHome
        self.environment = environment
        self.applicationDirectories = applicationDirectories ?? [
            "/Applications",
            URL(fileURLWithPath: normalizedHome).appendingPathComponent("Applications").path
        ]
        self.cliSearchPaths = cliSearchPaths
        self.bundleURLResolver = bundleURLResolver ?? { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }
    }

    public func detect() -> T3AvailabilitySnapshot {
        let fm = FileManager.default

        // 1. Detect `t3` CLI binary
        let candidateCLIs: [String] = {
            if let explicit = cliSearchPaths {
                return explicit
            }
            var list: [String] = []
            if let envCLI = environment["AGENTDECK_T3"]?.nonEmptyTrimmed {
                list.append(envCLI)
            }
            list += [
                "\(homeDirectory)/.local/bin/t3",
                "\(homeDirectory)/.t3/bin/t3",
                "/opt/homebrew/bin/t3",
                "/usr/local/bin/t3"
            ]
            if let pathEnv = environment["PATH"]?.nonEmptyTrimmed {
                for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                    list.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("t3").path)
                }
            }
            return list
        }()

        let cliPath = candidateCLIs
            .map(T3Client.normalizePath)
            .first { fm.isExecutableFile(atPath: $0) }

        // 2. Detect `T3 Code*.app` (including `T3 Code (Beta).app`) or bundle ID `com.t3tools.t3code`
        var appBundlePath: String? = bundleURLResolver("com.t3tools.t3code").map { T3Client.normalizePath($0.path) }
        if appBundlePath == nil {
            for dir in applicationDirectories {
                let normalizedDir = T3Client.normalizePath(dir)
                guard let items = try? fm.contentsOfDirectory(atPath: normalizedDir) else { continue }
                if let match = items.sorted().first(where: { item in
                    item.hasSuffix(".app") && item.localizedCaseInsensitiveContains("T3 Code")
                }) {
                    let full = URL(fileURLWithPath: normalizedDir).appendingPathComponent(match).path
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                        appBundlePath = T3Client.normalizePath(full)
                        break
                    }
                }
            }
        }

        // 3. Detect `~/.t3/userdata` (or `$T3CODE_HOME/userdata`), `statev2.sqlite`, and `environment-id`
        let t3Base = environment["T3CODE_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: homeDirectory).appendingPathComponent(".t3").path
        let candidateUserdata = T3Client.normalizePath(
            URL(fileURLWithPath: t3Base).appendingPathComponent("userdata").path
        )
        var isUserdataDir: ObjCBool = false
        let userdataExists = fm.fileExists(atPath: candidateUserdata, isDirectory: &isUserdataDir) && isUserdataDir.boolValue
        let candidateDB = URL(fileURLWithPath: candidateUserdata).appendingPathComponent("statev2.sqlite").path
        let dbPath = fm.isReadableFile(atPath: candidateDB) ? candidateDB : nil
        let envIdPath = URL(fileURLWithPath: candidateUserdata).appendingPathComponent("environment-id").path
        let environmentId = (try? String(contentsOfFile: envIdPath, encoding: .utf8))?.nonEmptyTrimmed

        return T3AvailabilitySnapshot(
            cliExecutablePath: cliPath,
            appBundlePath: appBundlePath,
            userdataDirectoryPath: userdataExists ? candidateUserdata : nil,
            stateDatabasePath: dbPath,
            environmentId: environmentId
        )
    }
}
