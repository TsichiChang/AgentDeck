import CryptoKit
import Darwin
import Foundation
import SQLite3

struct T3Failure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

protocol T3Serving: Sendable {
    func prepareRefresh(force: Bool) async
    func listProjects() async -> [DeckProject]
    func list(project: DeckProject) async throws -> [T3Thread]
    func detail(id: String) async throws -> T3Thread
    func perform(_ intent: ActionIntent) async throws
    func openProject(_ project: DeckProject) async throws
}

extension T3Serving {
    func prepareRefresh(force: Bool) async {}
    func listProjects() async -> [DeckProject] { [] }
}

struct T3Client: T3Serving, Sendable {
    let executable: String
    private let stateDatabasePath: String?
    private let stateCache: StateCache?

    init(executable: String, stateDatabasePath: String? = nil) {
        self.executable = executable
        self.stateDatabasePath = stateDatabasePath
        self.stateCache = stateDatabasePath.map { StateCache(databasePath: $0) }
    }

    static func discover() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let envCLI = ProcessInfo.processInfo.environment["AGENTDECK_T3"]
        let paths = [envCLI, "\(home)/.local/bin/t3", "\(home)/.t3/bin/t3", "/opt/homebrew/bin/t3", "/usr/local/bin/t3"].compactMap { $0 }
        let chosen = paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? paths[0]
        let dbPath: String? = envCLI == nil ? Self.defaultDatabasePath() : nil
        return Self(executable: chosen, stateDatabasePath: dbPath)
    }

    private static func defaultDatabasePath() -> String {
        let base = ProcessInfo.processInfo.environment["T3CODE_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3").path
        return URL(fileURLWithPath: base).appendingPathComponent("userdata/statev2.sqlite").path
    }

    func prepareRefresh(force: Bool) async {
        guard let stateCache else { return }
        await stateCache.prepareRefresh(force: force)
    }

    func listProjects() async -> [DeckProject] {
        if let stateCache, let cached = await stateCache.cachedProjects() {
            return cached
        }
        let dbPath = stateDatabasePath ?? Self.defaultDatabasePath()
        return await Task.detached(priority: .utility) {
            Self.readProjects(databasePath: dbPath)
        }.value
    }

    static func normalizePath(_ raw: String) -> String {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// Stable RFC 4122-shaped deterministic UUID for non-UUID SQLite `project_id` values
    /// so discovered projects keep consistent identity across refreshes without breaking filters or slot bindings.
    static func stableProjectID(rawID: String?, normalizedPath: String) -> UUID {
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

    /// Strictly read-only discovery of active T3 project folders from T3 Code's
    /// local userdata database. Never writes or modifies T3 state; returns empty
    /// if unavailable so manual project configuration always works as fallback.
    static func readProjects(databasePath: String) -> [DeckProject] {
        guard FileManager.default.isReadableFile(atPath: databasePath) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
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
            let normalized = normalizePath(String(cString: pathPtr))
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
    }

    func list(project: DeckProject) async throws -> [T3Thread] {
        if let stateCache, FileManager.default.isExecutableFile(atPath: executable) {
            let lookup = await stateCache.cachedList(for: project.path)
            if let cached = lookup.threads { return await stateCache.enrich(cached) }
            let data = try await invoke(["thread", "list", "--project", project.path, "--json"])
            let decoded = try JSONDecoder().decode([T3Thread].self, from: data)
            await stateCache.storeList(decoded, for: project.path, stamp: lookup.stamp)
            return await stateCache.enrich(decoded)
        }
        let data = try await invoke(["thread", "list", "--project", project.path, "--json"])
        return try JSONDecoder().decode([T3Thread].self, from: data)
    }
    func detail(id: String) async throws -> T3Thread {
        struct Response: Decodable { let thread: T3Thread }
        if let stateCache, FileManager.default.isExecutableFile(atPath: executable) {
            let lookup = await stateCache.cachedDetail(for: id)
            if let cached = lookup.thread { return await stateCache.enrich(cached) }
            let data = try await invoke(["thread", "show", id, "--messages", "0", "--json"])
            let decoded = try JSONDecoder().decode(Response.self, from: data).thread
            await stateCache.storeDetail(decoded, for: id, stamp: lookup.stamp)
            return await stateCache.enrich(decoded)
        }
        let data = try await invoke(["thread", "show", id, "--messages", "0", "--json"])
        return try JSONDecoder().decode(Response.self, from: data).thread
    }
    func perform(_ intent: ActionIntent) async throws {
        let args: [String]
        switch intent.target {
        case .existing(let threadID, _, _): args = ["thread", "send", "--json", threadID, "-"]
        case .new(let project): args = ["thread", "start", "--json", project.path, "-"]
        }
        _ = try await invoke(args, input: intent.prompt, timeout: 20)
        await stateCache?.invalidate()
    }
    func openProject(_ project: DeckProject) async throws {
        _ = try await invoke(["app", project.path])
    }

    /// Coordinates event-driven subprocess waiting and prompt cancellation without busy-sleep polling.
    private final class SubprocessController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private let wakeup = DispatchSemaphore(value: 0)
        private let terminated = DispatchSemaphore(value: 0)

        func attach(_ process: Process) -> Bool {
            lock.withLock {
                if cancelled { return false }
                self.process = process
                return true
            }
        }

        func markTerminated() {
            terminated.signal()
            wakeup.signal()
        }

        func cancel() {
            let target: Process? = lock.withLock {
                cancelled = true
                return process
            }
            if let target, target.isRunning {
                target.terminate()
            }
            wakeup.signal()
        }

        var isCancelled: Bool { lock.withLock { cancelled } }

        func waitForExitOrCancel(timeout: TimeInterval) {
            _ = wakeup.wait(timeout: .now() + timeout)
        }

        func waitForGracefulExit(timeout: TimeInterval) {
            _ = terminated.wait(timeout: .now() + timeout)
        }
    }

    private func invoke(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let controller = SubprocessController()
        let worker = Task.detached(priority: .userInitiated) {
            try Self.run(executable: executable, args: args, input: input, timeout: timeout, controller: controller)
        }
        return try await withTaskCancellationHandler(
            operation: { try await worker.value },
            onCancel: {
                controller.cancel()
                worker.cancel()
            }
        )
    }

    // Direct argv; no shell interpolation. A file avoids deadlocks on either subprocess pipe.
    private static func run(executable: String, args: [String], input: String?, timeout: TimeInterval,
                            controller: SubprocessController) throws -> Data {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable) else { throw T3Failure(message: "找不到 T3 CLI：\(executable)") }
        let temp = fm.temporaryDirectory.appendingPathComponent("agentdeck-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let stdout = temp.appendingPathComponent("stdout"), stderr = temp.appendingPathComponent("stderr"), stdin = temp.appendingPathComponent("stdin")
        try Data().write(to: stdout); try Data().write(to: stderr); try Data((input ?? "").utf8).write(to: stdin)
        let out = try FileHandle(forWritingTo: stdout), err = try FileHandle(forWritingTo: stderr), inp = try FileHandle(forReadingFrom: stdin)
        defer { try? out.close(); try? err.close(); try? inp.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        let home = fm.homeDirectoryForCurrentUser.path
        let defaultPATH = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(defaultPATH):\(existing)"
        } else {
            env["PATH"] = defaultPATH
        }
        process.environment = env
        process.standardInput = inp; process.standardOutput = out; process.standardError = err
        process.terminationHandler = { _ in controller.markTerminated() }
        guard controller.attach(process) else { throw CancellationError() }
        try process.run()
        if process.isRunning && !controller.isCancelled {
            controller.waitForExitOrCancel(timeout: timeout)
        }
        if process.isRunning {
            process.terminate()
            // Give the owned CLI process time to exit cleanly before escalating to SIGKILL.
            controller.waitForGracefulExit(timeout: 0.25)
            if process.isRunning {
                let pid = process.processIdentifier
                if pid > 0 {
                    _ = Darwin.kill(pid, SIGKILL)
                    controller.waitForGracefulExit(timeout: 0.15)
                }
            }
            if controller.isCancelled || Task.isCancelled { throw CancellationError() }
            throw T3Failure(message: "T3 请求超时。若操作已被接受，请到 T3 查看，不要直接重试。")
        }
        if controller.isCancelled || Task.isCancelled { throw CancellationError() }
        let data = try Data(contentsOf: stdout)
        if process.terminationStatus != 0 {
            let diagnostic = String(decoding: (try? Data(contentsOf: stderr)) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw T3Failure(message: diagnostic.isEmpty ? "T3 CLI 退出码 \(process.terminationStatus)" : String(diagnostic.prefix(1000)))
        }
        return data
    }

    /// Read-only SQLite change-fingerprint cache so unchanged T3 projects and threads
    /// reuse their last official `t3` CLI JSON output instead of launching Electron
    /// subprocesses every poll cycle. Falls back seamlessly to live CLI calls on any
    /// schema mismatch, error, or forced refresh.
    private actor StateCache {
        struct FileStamp: Equatable, Sendable {
            let dbSec: Int
            let dbNsec: Int
            let dbSize: Int64
            let walSec: Int
            let walNsec: Int
            let walSize: Int64
        }

        struct ThreadVisit: Equatable, Sendable {
            let lastVisitedAt: String?
            let lastRunAt: String?
        }

        struct Snapshot: Sendable {
            let projects: [DeckProject]
            let projectStamps: [String: String]
            let threadStamps: [String: String]
            let threadVisits: [String: ThreadVisit]
        }

        private let databasePath: String
        private var lastFileStamp: FileStamp?
        private var snapshot: Snapshot?
        private var listCache: [String: (stamp: String, threads: [T3Thread])] = [:]
        private var detailCache: [String: (stamp: String, thread: T3Thread)] = [:]

        init(databasePath: String) {
            self.databasePath = databasePath
        }

        func invalidate() {
            lastFileStamp = nil
            snapshot = nil
            listCache.removeAll()
            detailCache.removeAll()
        }

        func prepareRefresh(force: Bool) async {
            if force {
                invalidate()
            }
            let path = databasePath
            guard let stamp = Self.readFileStamp(databasePath: path) else {
                invalidate()
                return
            }
            if !force, snapshot != nil, stamp == lastFileStamp {
                return
            }
            let loaded = await Task.detached(priority: .utility) {
                Self.readSnapshot(databasePath: path)
            }.value
            if let loaded {
                lastFileStamp = stamp
                snapshot = loaded
                // Prune cache entries for removed projects/threads so memory stays bounded.
                listCache = listCache.filter { loaded.projectStamps[$0.key] != nil }
                detailCache = detailCache.filter { loaded.threadStamps[$0.key] != nil }
            } else {
                invalidate()
            }
        }

        func cachedProjects() -> [DeckProject]? {
            snapshot?.projects
        }

        func cachedList(for projectPath: String) -> (stamp: String?, threads: [T3Thread]?) {
            let key = Self.normalizePath(projectPath)
            guard let stamp = snapshot?.projectStamps[key] else { return (nil, nil) }
            if let hit = listCache[key], hit.stamp == stamp {
                return (stamp, hit.threads)
            }
            return (stamp, nil)
        }

        func storeList(_ threads: [T3Thread], for projectPath: String, stamp: String?) {
            guard let stamp else { return }
            listCache[Self.normalizePath(projectPath)] = (stamp, threads)
        }

        func cachedDetail(for threadID: String) -> (stamp: String?, thread: T3Thread?) {
            guard let stamp = snapshot?.threadStamps[threadID] else { return (nil, nil) }
            if let hit = detailCache[threadID], hit.stamp == stamp {
                return (stamp, hit.thread)
            }
            return (stamp, nil)
        }

        func storeDetail(_ thread: T3Thread, for threadID: String, stamp: String?) {
            guard let stamp else { return }
            detailCache[threadID] = (stamp, thread)
        }

        func enrich(_ threads: [T3Thread]) -> [T3Thread] {
            guard let visits = snapshot?.threadVisits, !visits.isEmpty else { return threads }
            return threads.map { enrich($0, visits: visits) }
        }

        func enrich(_ thread: T3Thread) -> T3Thread {
            guard let visits = snapshot?.threadVisits else { return thread }
            return enrich(thread, visits: visits)
        }

        private func enrich(_ thread: T3Thread, visits: [String: ThreadVisit]) -> T3Thread {
            guard let visit = visits[thread.id] else { return thread }
            var copy = thread
            if let seen = visit.lastVisitedAt { copy.lastVisitedAt = seen }
            if let runAt = visit.lastRunAt { copy.lastRunAt = runAt }
            return copy
        }

        private static func latestTimestamp(iso rawISO: String, epochMs: Int64) -> String? {
            let isoDate = DeckSession.parseISO8601(rawISO)
            let openedDate: Date? = epochMs > 0 ? Date(timeIntervalSince1970: Double(epochMs) / 1000.0) : nil
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            switch (isoDate, openedDate) {
            case let (a?, b?):
                return a >= b ? rawISO : style.format(b)
            case (_?, nil):
                return rawISO
            case (nil, let b?):
                return style.format(b)
            case (nil, nil):
                return nil
            }
        }

        private static func normalizePath(_ raw: String) -> String {
            T3Client.normalizePath(raw)
        }

        private static func readFileStamp(databasePath: String) -> FileStamp? {
            var dbStat = stat()
            guard stat(databasePath, &dbStat) == 0 else { return nil }
            var walStat = stat()
            let hasWal = stat(databasePath + "-wal", &walStat) == 0
            return FileStamp(
                dbSec: dbStat.st_mtimespec.tv_sec,
                dbNsec: dbStat.st_mtimespec.tv_nsec,
                dbSize: dbStat.st_size,
                walSec: hasWal ? walStat.st_mtimespec.tv_sec : 0,
                walNsec: hasWal ? walStat.st_mtimespec.tv_nsec : 0,
                walSize: hasWal ? walStat.st_size : 0
            )
        }

        private static func readSnapshot(databasePath: String) -> Snapshot? {
            guard FileManager.default.isReadableFile(atPath: databasePath) else { return nil }
            var db: OpaquePointer?
            guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 200)

            var globalWaitTag = "0"
            var waitStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM workflow_waits", -1, &waitStmt, nil) == SQLITE_OK, let waitStmt {
                if sqlite3_step(waitStmt) == SQLITE_ROW {
                    globalWaitTag = String(sqlite3_column_int64(waitStmt, 0))
                }
                sqlite3_finalize(waitStmt)
            }

            let projectSQL = """
            SELECT
              p.project_id,
              p.workspace_root,
              p.updated_at,
              (SELECT COUNT(*) || ':' || COALESCE(MAX(t.updated_at), '') || ':' ||
                      COALESCE(SUM(CASE WHEN t.archived_at IS NOT NULL THEN 1 ELSE 0 END), 0) || ':' ||
                      COALESCE(SUM(CASE WHEN t.deleted_at IS NOT NULL THEN 1 ELSE 0 END), 0) || ':' ||
                      COALESCE(SUM(LENGTH(t.title)), 0) || ':' ||
                      COALESCE(SUM(CASE WHEN json_extract(t.payload_json, '$.pinnedAt') IS NOT NULL THEN 1 ELSE 0 END), 0) || ':' ||
                      COALESCE(SUM(CASE WHEN json_extract(t.payload_json, '$.settledAt') IS NOT NULL OR json_extract(t.payload_json, '$.settledOverride') IS NOT NULL THEN 1 ELSE 0 END), 0)
               FROM orchestration_v2_projection_threads t WHERE t.project_id = p.project_id),
              (SELECT COUNT(*) || ':' || COALESCE(MAX(r.ordinal), 0) || ':' ||
                      COALESCE(SUM(CASE WHEN r.status IN ('queued','preparing','starting','running','waiting') THEN 1 ELSE 0 END), 0) || ':' ||
                      COALESCE(MAX(r.requested_at), '') || ':' || COALESCE(MAX(r.completed_at), '')
               FROM orchestration_v2_projection_runs r
               JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
               WHERE t.project_id = p.project_id),
              (SELECT COUNT(*) || ':' ||
                      COALESCE(SUM(CASE WHEN req.status = 'pending' THEN 1 ELSE 0 END), 0) || ':' ||
                      COALESCE(MAX(req.created_at), '') || ':' || COALESCE(MAX(req.resolved_at), '')
               FROM orchestration_v2_projection_runtime_requests req
               JOIN orchestration_v2_projection_threads t ON t.thread_id = req.thread_id
               WHERE t.project_id = p.project_id),
              (SELECT COUNT(*) || ':' || COALESCE(MAX(vt.updated_at), '') || ':' ||
                      COALESCE(SUM(vt.pending_approval_count + vt.pending_user_input_count), 0)
               FROM projection_threads vt WHERE vt.project_id = p.project_id),
              (SELECT COUNT(*) || ':' || COALESCE(MAX(pt.updated_at), '')
               FROM orchestration_v2_projection_provider_threads pt
               JOIN orchestration_v2_projection_threads t ON t.thread_id = pt.thread_id
               WHERE t.project_id = p.project_id)
            FROM projection_projects p
            WHERE p.deleted_at IS NULL AND p.archived_at IS NULL
            ORDER BY p.updated_at DESC
            """
            var projStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, projectSQL, -1, &projStmt, nil) == SQLITE_OK, let projStmt else { return nil }
            defer { sqlite3_finalize(projStmt) }

            func colText(_ stmt: OpaquePointer, _ index: Int32) -> String {
                sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
            }

            var seen = Set<String>()
            var projects: [DeckProject] = []
            var projectStamps: [String: String] = [:]
            while sqlite3_step(projStmt) == SQLITE_ROW {
                let rawPath = colText(projStmt, 1)
                let normalized = normalizePath(rawPath)
                var isDir: ObjCBool = false
                guard !normalized.isEmpty,
                      FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir),
                      isDir.boolValue,
                      seen.insert(normalized).inserted else { continue }
                let idStr = colText(projStmt, 0)
                let id = T3Client.stableProjectID(rawID: idStr, normalizedPath: normalized)
                projects.append(DeckProject(id: id, path: normalized))
                let stamp = "\(globalWaitTag)|\(colText(projStmt, 2))|\(colText(projStmt, 3))|\(colText(projStmt, 4))|\(colText(projStmt, 5))|\(colText(projStmt, 6))|\(colText(projStmt, 7))"
                projectStamps[normalized] = stamp
            }

            let threadSQL = """
            SELECT
              t.thread_id,
              t.updated_at || ':' || COALESCE(t.archived_at, '') || ':' || COALESCE(t.deleted_at, '') || ':' ||
              LENGTH(t.title) || ':' ||
              COALESCE(json_extract(t.payload_json, '$.pinnedAt'), '') || ':' ||
              COALESCE(json_extract(t.payload_json, '$.settledAt'), '') || ':' ||
              COALESCE(json_extract(t.payload_json, '$.settledOverride'), '') || ':' ||
              COALESCE((SELECT r.status || ':' || r.ordinal || ':' || COALESCE(r.completed_at, '')
                        FROM orchestration_v2_projection_runs r
                        WHERE r.thread_id = t.thread_id
                        ORDER BY r.ordinal DESC LIMIT 1), '') || ':' ||
              COALESCE((SELECT COUNT(*) || ':' || COALESCE(SUM(CASE WHEN req.status = 'pending' THEN 1 ELSE 0 END), 0) || ':' ||
                               COALESCE(MAX(req.created_at), '') || ':' || COALESCE(MAX(req.resolved_at), '')
                        FROM orchestration_v2_projection_runtime_requests req
                        WHERE req.thread_id = t.thread_id), '') || ':' ||
              COALESCE((SELECT MAX(pt.updated_at)
                        FROM orchestration_v2_projection_provider_threads pt
                        WHERE pt.thread_id = t.thread_id), ''),
              COALESCE(json_extract(t.payload_json, '$.lastVisitedAt'), ''),
              COALESCE(CAST(json_extract(t.payload_json, '$.opens.openedAt') AS INTEGER), 0),
              COALESCE((SELECT COALESCE(r.completed_at, r.requested_at)
                        FROM orchestration_v2_projection_runs r
                        WHERE r.thread_id = t.thread_id
                        ORDER BY r.ordinal DESC LIMIT 1), '')
            FROM orchestration_v2_projection_threads t
            WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
            """
            var threadStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, threadSQL, -1, &threadStmt, nil) == SQLITE_OK, let threadStmt else { return nil }
            defer { sqlite3_finalize(threadStmt) }

            var threadStamps: [String: String] = [:]
            var threadVisits: [String: ThreadVisit] = [:]
            while sqlite3_step(threadStmt) == SQLITE_ROW {
                let tid = colText(threadStmt, 0)
                guard !tid.isEmpty else { continue }
                threadStamps[tid] = "\(globalWaitTag)|\(colText(threadStmt, 1))"
                let rawVisited = colText(threadStmt, 2)
                let openedMs = sqlite3_column_int64(threadStmt, 3)
                let rawRunAt = colText(threadStmt, 4)
                let bestSeen = latestTimestamp(iso: rawVisited, epochMs: openedMs)
                let lastRunAt = rawRunAt.isEmpty ? nil : rawRunAt
                if bestSeen != nil || lastRunAt != nil {
                    threadVisits[tid] = ThreadVisit(lastVisitedAt: bestSeen, lastRunAt: lastRunAt)
                }
            }

            return Snapshot(projects: projects, projectStamps: projectStamps, threadStamps: threadStamps, threadVisits: threadVisits)
        }
    }
}
