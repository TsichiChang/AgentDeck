import Darwin
import Foundation
import SQLite3

// MARK: - Shared Bounded Subprocess Runner & Canonical PATH Builder

public struct SubprocessOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data(), timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        String(decoding: stderr, as: UTF8.self)
    }
}

public enum SubprocessRunner {
    public final class CancellationController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private let wakeup = DispatchSemaphore(value: 0)
        private let terminated = DispatchSemaphore(value: 0)

        public init() {}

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

        public func cancel() {
            let target: Process? = lock.withLock {
                cancelled = true
                return process
            }
            if let target, target.isRunning {
                target.terminate()
            }
            wakeup.signal()
        }

        public var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func waitForExitOrCancel(timeout: TimeInterval) {
            _ = wakeup.wait(timeout: .now() + timeout)
        }

        func waitForGracefulExit(timeout: TimeInterval) {
            _ = terminated.wait(timeout: .now() + timeout)
        }
    }

    /// Canonical fallback `PATH` directories including `~/.local/bin`, `~/.t3/bin`, `~/.cursor/bin`,
    /// `~/.pi/agent/bin`, `~/.bun/bin`, Homebrew, and standard POSIX system directories.
    public static func defaultSearchDirectories(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        existingPATH: String? = ProcessInfo.processInfo.environment["PATH"],
        additionalPATH: String? = nil,
        prependDefaults: Bool = false
    ) -> [String] {
        let normalizedHome = (homeDirectory as NSString).expandingTildeInPath
        let defaults = [
            "\(normalizedHome)/.local/bin",
            "\(normalizedHome)/.t3/bin",
            "\(normalizedHome)/.cursor/bin",
            "\(normalizedHome)/.pi/agent/bin",
            "\(normalizedHome)/.bun/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]

        var dirs: [String] = []
        func appendList(_ items: [String]) {
            for raw in items {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !dirs.contains(clean) else { continue }
                dirs.append(clean)
            }
        }
        func splitPath(_ raw: String?) -> [String] {
            guard let raw, !raw.isEmpty else { return [] }
            return raw.split(separator: ":").map(String.init)
        }

        if prependDefaults {
            appendList(defaults)
            appendList(splitPath(existingPATH))
            appendList(splitPath(additionalPATH))
        } else {
            appendList(splitPath(existingPATH))
            appendList(splitPath(additionalPATH))
            appendList(defaults)
        }
        return dirs
    }

    public static func defaultPATH(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        existingPATH: String? = ProcessInfo.processInfo.environment["PATH"],
        additionalPATH: String? = nil,
        prependDefaults: Bool = false
    ) -> String {
        defaultSearchDirectories(
            homeDirectory: homeDirectory,
            existingPATH: existingPATH,
            additionalPATH: additionalPATH,
            prependDefaults: prependDefaults
        ).joined(separator: ":")
    }

    /// Executes a subprocess synchronously on the calling queue using temp-file stdio (preventing pipe buffer deadlocks),
    /// bounded timeout, and `SIGTERM` -> `SIGKILL` escalation.
    public static func runSync(
        executable: String,
        arguments: [String] = [],
        stdinData: Data? = nil,
        currentDirectoryURL: URL? = nil,
        baseEnvironment: [String: String]? = ProcessInfo.processInfo.environment,
        environmentOverrides: [String: String] = [:],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        timeout: TimeInterval = 10.0,
        gracePeriod: TimeInterval = 0.20,
        controller: CancellationController = CancellationController()
    ) throws -> SubprocessOutput {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("agentdeck-proc-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDir) }

        let stdoutURL = tempDir.appendingPathComponent("stdout")
        let stderrURL = tempDir.appendingPathComponent("stderr")
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)
        let outHandle = try FileHandle(forWritingTo: stdoutURL)
        let errHandle = try FileHandle(forWritingTo: stderrURL)

        var inHandle: FileHandle?
        if let stdinData {
            let stdinURL = tempDir.appendingPathComponent("stdin")
            try stdinData.write(to: stdinURL)
            inHandle = try FileHandle(forReadingFrom: stdinURL)
        }
        defer {
            try? outHandle.close()
            try? errHandle.close()
            try? inHandle?.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }

        var env = baseEnvironment ?? [:]
        if env["PATH"] == nil || baseEnvironment != nil {
            env["PATH"] = defaultPATH(
                homeDirectory: homeDirectory,
                existingPATH: env["PATH"],
                prependDefaults: true
            )
        }
        for (k, v) in environmentOverrides {
            env[k] = v
        }
        process.environment = env
        process.standardInput = inHandle ?? FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle
        process.terminationHandler = { _ in controller.markTerminated() }

        guard controller.attach(process) else {
            throw CancellationError()
        }
        try process.run()

        if process.isRunning && !controller.isCancelled {
            controller.waitForExitOrCancel(timeout: timeout)
        }

        var didTimeOut = false
        if process.isRunning {
            didTimeOut = !controller.isCancelled
            process.terminate()
            controller.waitForGracefulExit(timeout: gracePeriod)
            if process.isRunning {
                let pid = process.processIdentifier
                if pid > 0 {
                    _ = Darwin.kill(pid, SIGKILL)
                    controller.waitForGracefulExit(timeout: 0.15)
                }
            }
        }

        if controller.isCancelled {
            throw CancellationError()
        }

        let outData = (try? Data(contentsOf: stdoutURL)) ?? Data()
        let errData = (try? Data(contentsOf: stderrURL)) ?? Data()
        return SubprocessOutput(
            exitCode: didTimeOut ? -1 : process.terminationStatus,
            stdout: outData,
            stderr: errData,
            timedOut: didTimeOut
        )
    }

    /// Executes a subprocess asynchronously with structured Swift Concurrency cancellation (`SIGTERM` -> `SIGKILL`).
    public static func runAsync(
        executable: String,
        arguments: [String] = [],
        stdinData: Data? = nil,
        currentDirectoryURL: URL? = nil,
        baseEnvironment: [String: String]? = ProcessInfo.processInfo.environment,
        environmentOverrides: [String: String] = [:],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        timeout: TimeInterval = 10.0,
        gracePeriod: TimeInterval = 0.20,
        priority: TaskPriority = .userInitiated
    ) async throws -> SubprocessOutput {
        let controller = CancellationController()
        let worker = Task.detached(priority: priority) {
            try Task.checkCancellation()
            let output = try runSync(
                executable: executable,
                arguments: arguments,
                stdinData: stdinData,
                currentDirectoryURL: currentDirectoryURL,
                baseEnvironment: baseEnvironment,
                environmentOverrides: environmentOverrides,
                homeDirectory: homeDirectory,
                timeout: timeout,
                gracePeriod: gracePeriod,
                controller: controller
            )
            if Task.isCancelled {
                throw CancellationError()
            }
            return output
        }
        return try await withTaskCancellationHandler(
            operation: { try await worker.value },
            onCancel: {
                controller.cancel()
                worker.cancel()
            }
        )
    }
}

// MARK: - Shared CLI Executable Locator & Darwin Process Ancestry Utilities

public enum ExecutableLocator {
    /// Resolves a CLI executable by checking explicit `candidates` first (expanding leading `~/`
    /// against `homeDirectory`), then searching `environment["PATH"]` and optionally canonical
    /// fallback search directories via `SubprocessRunner.defaultSearchDirectories`.
    public static func resolve(
        name: String,
        candidates: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        includeDefaultSearchDirectories: Bool = true,
        prependDefaultSearchDirectories: Bool = true,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        let normalizedHome = DeckProject.normalizePath(homeDirectory)
        var seen = Set<String>()

        func expand(_ raw: String) -> String? {
            guard let trimmed = raw.nonEmptyTrimmed else { return nil }
            let expanded: String
            if trimmed == "~" {
                expanded = normalizedHome
            } else if trimmed.hasPrefix("~/") {
                expanded = normalizedHome + "/" + trimmed.dropFirst(2)
            } else {
                expanded = trimmed
            }
            return DeckProject.normalizePath(expanded)
        }

        func check(_ rawPath: String) -> String? {
            guard let path = expand(rawPath), seen.insert(path).inserted else { return nil }
            return isExecutable(path) ? path : nil
        }

        for raw in candidates {
            if let found = check(raw) {
                return found
            }
        }

        guard let cleanName = name.nonEmptyTrimmed else { return nil }

        let searchDirs: [String]
        if includeDefaultSearchDirectories {
            searchDirs = SubprocessRunner.defaultSearchDirectories(
                homeDirectory: normalizedHome,
                existingPATH: environment["PATH"],
                prependDefaults: prependDefaultSearchDirectories
            )
        } else if let pathEnv = environment["PATH"]?.nonEmptyTrimmed {
            searchDirs = pathEnv.split(separator: ":").map(String.init)
        } else {
            searchDirs = []
        }

        for dir in searchDirs {
            guard let expandedDir = expand(dir) else { continue }
            let full = URL(fileURLWithPath: expandedDir).appendingPathComponent(cleanName).path
            if let found = check(full) {
                return found
            }
        }
        return nil
    }

    /// Resolves a Host's canonical CLI executable using its authoritative `HostDescriptor.CLISpec`.
    public static func resolve(
        for hostKind: DeckHostKind,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        includeDefaultSearchDirectories: Bool = true,
        prependDefaultSearchDirectories: Bool = true,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        guard let cli = hostKind.descriptor.cli else { return nil }
        return resolve(
            name: cli.binaryName,
            candidates: cli.candidatePaths(homeDirectory: homeDirectory, environment: environment),
            environment: environment,
            homeDirectory: homeDirectory,
            includeDefaultSearchDirectories: includeDefaultSearchDirectories,
            prependDefaultSearchDirectories: prependDefaultSearchDirectories,
            isExecutable: isExecutable
        )
    }
}

/// Shared zero-TCC Darwin `sysctl(KERN_PROC_PID)` parent-PID query and bounded, cycle-safe
/// ancestor traversal used by both `HostResolver` and `HostRouter`.
public enum DarwinProcessAncestry {
    public static let defaultMaxDepth = 16

    /// Queries Darwin `sysctl(KERN_PROC_PID)` for the parent PID (`e_ppid`) of `pid`,
    /// returning `nil` when `pid <= 1` or the process no longer exists.
    public static func parentPID(of pid: Int) -> Int? {
        guard pid > 1 else { return nil }
        var kinfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, 4, &kinfo, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return Int(kinfo.kp_eproc.e_ppid)
    }

    /// Walks `startPID` and its ancestor PIDs in order, bounded by `maxDepth` and protected against cycles.
    /// `step(pid)` processes `pid` and returns the next parent PID to continue walking, or `nil` to stop.
    public static func walk(
        startingAt startPID: Int,
        maxDepth: Int = defaultMaxDepth,
        step: (Int) -> Int?
    ) {
        guard maxDepth > 0 else { return }
        var currentPID = startPID
        var visited = Set<Int>()
        var depth = 0
        while currentPID > 1 && depth < maxDepth && visited.insert(currentPID).inserted {
            guard let nextPID = step(currentPID), nextPID > 1, nextPID != currentPID else {
                break
            }
            currentPID = nextPID
            depth += 1
        }
    }

    /// Collects `[startPID, ppid, pppid, ...]` up to `maxDepth` using `parentPIDProvider`
    /// (defaulting to Darwin `sysctl(KERN_PROC_PID)`).
    public static func ancestorPIDs(
        startingAt startPID: Int,
        maxDepth: Int = defaultMaxDepth,
        parentPIDProvider: (Int) -> Int? = parentPID(of:)
    ) -> [Int] {
        var chain: [Int] = []
        walk(startingAt: startPID, maxDepth: maxDepth) { pid in
            chain.append(pid)
            return parentPIDProvider(pid)
        }
        return chain
    }
}

// MARK: - Shared Read-Only WAL-Stamped SQLite Snapshot Cache

struct SQLiteFileStamp: Equatable, Sendable {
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

final class ReadOnlySQLiteSnapshotCache<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var lastStamps: [SQLiteFileStamp]?
    private var cachedValue: Value
    private var _generation: UInt64 = 0

    init(initialValue: Value) {
        self.cachedValue = initialValue
    }

    var generation: UInt64 {
        lock.withLock { _generation }
    }

    func needsRefresh(watchedPaths: [String]) -> Bool {
        let stamps = watchedPaths.map(SQLiteFileStamp.inspect)
        return lock.withLock { lastStamps != stamps }
    }

    func value(watchedPaths: [String], reload: () -> Value) -> Value {
        valueWithGeneration(watchedPaths: watchedPaths, reload: reload).value
    }

    func valueWithGeneration(watchedPaths: [String], reload: () -> Value) -> (value: Value, generation: UInt64) {
        let stamps = watchedPaths.map(SQLiteFileStamp.inspect)
        return lock.withLock {
            if lastStamps == stamps {
                return (cachedValue, _generation)
            }
            let loaded = reload()
            lastStamps = stamps
            cachedValue = loaded
            _generation &+= 1
            return (loaded, _generation)
        }
    }

    static func withReadOnlyDatabase<R>(
        at databasePath: String,
        busyTimeoutMs: Int32 = 200,
        body: (OpaquePointer) -> R
    ) -> R? {
        guard FileManager.default.isReadableFile(atPath: databasePath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, busyTimeoutMs)
        return body(db)
    }
}
