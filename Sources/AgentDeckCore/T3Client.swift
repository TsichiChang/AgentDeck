import CryptoKit
import Darwin
import Foundation
import SQLite3

public struct T3Failure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
}

public struct T3ActionReceipt: Equatable, Sendable {
    public var threadId: String?
    public var delivery: String?

    public init(threadId: String? = nil, delivery: String? = nil) {
        self.threadId = threadId?.nonEmptyTrimmed
        self.delivery = delivery?.nonEmptyTrimmed
    }
}

/// Optional T3 Host Action & workspace discovery service retained for Ticket #5.
/// Never polls or derives canonical Session states (`agent-monitor` is the sole truth source).
public protocol T3Serving: Sendable {
    func listProjects() async -> [DeckProject]
    @discardableResult
    func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt
}

public extension T3Serving {
    func listProjects() async -> [DeckProject] { [] }
}

public struct NoopT3HostActionService: T3Serving {
    public init() {}
    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt { T3ActionReceipt() }
}

public typealias NoopT3Client = NoopT3HostActionService

public struct T3HostActionService: T3Serving, Sendable {
    private let pinnedExecutable: String?
    private let homeDirectory: String
    private let environment: [String: String]?
    private let stateDatabasePath: String?

    public var executable: String {
        if let pinnedExecutable {
            return pinnedExecutable
        }
        let env = environment ?? ProcessInfo.processInfo.environment
        let candidates = T3Paths.cliCandidates(homeDirectory: homeDirectory, environment: env)
        return T3Paths.resolveCLIExecutable(
            homeDirectory: homeDirectory,
            environment: env,
            explicitCandidates: candidates
        ) ?? candidates.first ?? "/usr/local/bin/t3"
    }

    public init(executable: String, stateDatabasePath: String? = nil) {
        self.pinnedExecutable = executable
        self.homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path
        self.environment = nil
        self.stateDatabasePath = stateDatabasePath
    }

    private init(
        homeDirectory: String,
        environment: [String: String]?,
        stateDatabasePath: String?
    ) {
        self.pinnedExecutable = nil
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.stateDatabasePath = stateDatabasePath
    }

    public static func discover(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String]? = nil
    ) -> Self {
        let effectiveEnv = environment ?? ProcessInfo.processInfo.environment
        let hasExplicitOverride = effectiveEnv["AGENTDECK_T3"]?.nonEmptyTrimmed != nil
        let dbPath: String? = hasExplicitOverride
            ? nil
            : T3Paths.stateDatabasePath(homeDirectory: homeDirectory, environment: effectiveEnv)
        return Self(
            homeDirectory: homeDirectory,
            environment: environment,
            stateDatabasePath: dbPath
        )
    }

    public func listProjects() async -> [DeckProject] {
        let dbPath = stateDatabasePath ?? T3Paths.stateDatabasePath()
        return await Task.detached(priority: .utility) {
            Self.readProjects(databasePath: dbPath)
        }.value
    }

    public static func normalizePath(_ raw: String) -> String {
        T3Paths.normalizePath(raw)
    }

    /// Stable RFC 4122-shaped deterministic UUID for non-UUID SQLite `project_id` or workspace paths.
    public static func stableProjectID(rawID: String?, normalizedPath: String) -> UUID {
        if let rawID, let parsed = UUID(uuidString: rawID) {
            return parsed
        }
        let seed = (rawID?.isEmpty == false ? rawID! : normalizedPath)
        var digest = Array(SHA256.hash(data: Data(("agentdeck.project:" + seed).utf8)))
        digest[6] = (digest[6] & 0x0F) | 0x50
        digest[8] = (digest[8] & 0x3F) | 0x80
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        ))
    }

    /// Strictly read-only discovery of active T3 project folders from T3 Code's local database.
    public static func readProjects(databasePath: String) -> [DeckProject] {
        ReadOnlySQLiteSnapshotCache<[DeckProject]>.withReadOnlyDatabase(at: databasePath, busyTimeoutMs: 200) { db in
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
                var isDir: ObjCBool = false
                guard !normalized.isEmpty,
                      FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir),
                      isDir.boolValue,
                      seen.insert(normalized).inserted else { continue }
                let rawID = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
                let id = stableProjectID(rawID: rawID, normalizedPath: normalized)
                projects.append(DeckProject(id: id, path: normalized))
            }
            return projects
        } ?? []
    }

    private struct RawThreadCommandResponse: Decodable {
        var threadId: String?
        var delivery: String?
    }

    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt {
        let args: [String]
        let fallbackThreadId: String?
        switch intent.target {
        case .existing(let sessionID, _, _):
            args = ["thread", "send", "--json", sessionID, "-"]
            fallbackThreadId = sessionID
        case .new(let project):
            args = ["thread", "start", "--json", project.path, "-"]
            fallbackThreadId = nil
        }
        let data = try await invoke(args, input: intent.prompt, timeout: 20)
        if let decoded = try? JSONDecoder().decode(RawThreadCommandResponse.self, from: data) {
            return T3ActionReceipt(
                threadId: decoded.threadId?.nonEmptyTrimmed ?? fallbackThreadId,
                delivery: decoded.delivery
            )
        }
        let plain = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let singleToken = (!plain.isEmpty && !plain.contains("{") && !plain.contains(where: \.isWhitespace)) ? plain : nil
        return T3ActionReceipt(threadId: singleToken ?? fallbackThreadId, delivery: nil)
    }

    func invokeCommand(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        try await invoke(args, input: input, timeout: timeout)
    }

    private func invoke(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let resolvedExecutable = executable
        guard FileManager.default.isExecutableFile(atPath: resolvedExecutable) else {
            throw T3Failure(message: "找不到 T3 CLI：\(resolvedExecutable)")
        }
        let output = try await SubprocessRunner.runAsync(
            executable: resolvedExecutable,
            arguments: args,
            stdinData: Data((input ?? "").utf8),
            timeout: timeout,
            gracePeriod: 0.25
        )
        if output.timedOut {
            throw T3Failure(message: "T3 请求超时。若操作已被接受，请到 T3 查看，不要直接重试。")
        }
        if output.exitCode != 0 {
            let diagnostic = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw T3Failure(
                message: diagnostic.isEmpty
                    ? "T3 CLI 退出码 \(output.exitCode)"
                    : String(diagnostic.prefix(1000))
            )
        }
        return output.stdout
    }
}

public typealias T3Client = T3HostActionService
