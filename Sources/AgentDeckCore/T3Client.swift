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

/// Optional T3 Host Action & workspace discovery surface retained for Ticket #5.
/// Never polls or derives canonical Session states (`agent-monitor` is the sole truth source).
public protocol T3Serving: Sendable {
    func listProjects() async -> [DeckProject]
    @discardableResult
    func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt
    func openProject(_ project: DeckProject) async throws
}

public extension T3Serving {
    func listProjects() async -> [DeckProject] { [] }
}

public struct NoopT3Client: T3Serving {
    public init() {}
    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt { T3ActionReceipt() }
    public func openProject(_ project: DeckProject) async throws {}
}

public struct T3Client: T3Serving, Sendable {
    public let executable: String
    private let stateDatabasePath: String?

    public init(executable: String, stateDatabasePath: String? = nil) {
        self.executable = executable
        self.stateDatabasePath = stateDatabasePath
    }

    public static func discover() -> Self {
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

    public func listProjects() async -> [DeckProject] {
        let dbPath = stateDatabasePath ?? Self.defaultDatabasePath()
        return await Task.detached(priority: .utility) {
            Self.readProjects(databasePath: dbPath)
        }.value
    }

    public static func normalizePath(_ raw: String) -> String {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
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

    private struct RawThreadCommandResponse: Decodable {
        var threadId: String?
        var delivery: String?
    }

    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt {
        let args: [String]
        let fallbackThreadId: String?
        switch intent.target {
        case .existing(let threadID, _, _):
            args = ["thread", "send", "--json", threadID, "-"]
            fallbackThreadId = threadID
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

    public func openProject(_ project: DeckProject) async throws {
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

    func invokeCommand(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        try await invoke(args, input: input, timeout: timeout)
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
}
