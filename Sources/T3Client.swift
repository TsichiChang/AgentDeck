import Foundation
import SQLite3

struct T3Failure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

protocol T3Serving: Sendable {
    func listProjects() async -> [DeckProject]
    func list(project: DeckProject) async throws -> [T3Thread]
    func detail(id: String) async throws -> T3Thread
    func perform(_ intent: ActionIntent) async throws
    func openProject(_ project: DeckProject) async throws
}

extension T3Serving {
    func listProjects() async -> [DeckProject] { [] }
}

struct T3Client: T3Serving, Sendable {
    let executable: String
    static func discover() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [ProcessInfo.processInfo.environment["AGENTDECK_T3"], "\(home)/.local/bin/t3", "\(home)/.t3/bin/t3", "/opt/homebrew/bin/t3", "/usr/local/bin/t3"].compactMap { $0 }
        return Self(executable: paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? paths[0])
    }
    func listProjects() async -> [DeckProject] {
        let base = ProcessInfo.processInfo.environment["T3CODE_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3").path
        let dbPath = URL(fileURLWithPath: base).appendingPathComponent("userdata/statev2.sqlite").path
        return await Task.detached(priority: .utility) {
            Self.readProjects(databasePath: dbPath)
        }.value
    }

    /// Strictly read-only discovery of active T3 project folders from T3 Code's
    /// local userdata database. Never writes or modifies T3 state; returns empty
    /// if unavailable so manual project configuration always works as fallback.
    static func readProjects(databasePath: String) -> [DeckProject] {
        guard FileManager.default.isReadableFile(atPath: databasePath) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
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
            let rawPath = String(cString: pathPtr)
            let normalized = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard !normalized.isEmpty,
                  FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir),
                  isDir.boolValue,
                  seen.insert(normalized).inserted else { continue }
            let id: UUID
            if let idPtr = sqlite3_column_text(stmt, 0), let parsed = UUID(uuidString: String(cString: idPtr)) {
                id = parsed
            } else {
                id = UUID()
            }
            projects.append(DeckProject(id: id, path: normalized))
        }
        return projects
    }

    func list(project: DeckProject) async throws -> [T3Thread] {
        let data = try await invoke(["thread", "list", "--project", project.path, "--json"])
        return try JSONDecoder().decode([T3Thread].self, from: data)
    }
    func detail(id: String) async throws -> T3Thread {
        struct Response: Decodable { let thread: T3Thread }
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
    }
    func openProject(_ project: DeckProject) async throws {
        _ = try await invoke(["app", project.path])
    }
    private func invoke(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let worker = Task.detached(priority: .userInitiated) {
            try Self.run(executable: executable, args: args, input: input, timeout: timeout)
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    // Direct argv; no shell interpolation. A file avoids deadlocks on either subprocess pipe.
    private static func run(executable: String, args: [String], input: String?, timeout: TimeInterval) throws -> Data {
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
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        process.environment = env
        process.standardInput = inp; process.standardOutput = out; process.standardError = err
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline && !Task.isCancelled { Thread.sleep(forTimeInterval: 0.025) }
        if process.isRunning {
            process.terminate()
            // Give the owned CLI process time to exit before removing its temporary files.
            let grace = Date().addingTimeInterval(0.25)
            while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.025) }
            try Task.checkCancellation()
            throw T3Failure(message: "T3 请求超时。若操作已被接受，请到 T3 查看，不要直接重试。")
        }
        try Task.checkCancellation()
        let data = try Data(contentsOf: stdout)
        if process.terminationStatus != 0 {
            let diagnostic = String(decoding: (try? Data(contentsOf: stderr)) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw T3Failure(message: diagnostic.isEmpty ? "T3 CLI 退出码 \(process.terminationStatus)" : String(diagnostic.prefix(1000)))
        }
        return data
    }
}
