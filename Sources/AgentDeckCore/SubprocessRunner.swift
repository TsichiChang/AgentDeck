import AppKit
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

// MARK: - Centralized T3 Code Installation & Data Path Discovery

public enum T3Paths {
    public static let bundleIdentifier = "com.t3tools.t3code"

    public static func normalizePath(_ raw: String) -> String {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    public static func matchesT3BundleIdentifier(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed?.lowercased() else { return false }
        return trimmed == bundleIdentifier || trimmed.hasPrefix(bundleIdentifier + ".") || trimmed.hasPrefix(bundleIdentifier + "-")
    }

    public static func matchesT3AppName(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed else { return false }
        return trimmed.localizedCaseInsensitiveContains("T3 Code")
    }

    public static func cliCandidates(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let normalizedHome = normalizePath(homeDirectory)
        var list: [String] = []
        var seen = Set<String>()

        func append(_ raw: String?) {
            guard let trimmed = raw?.nonEmptyTrimmed else { return }
            let normalized = normalizePath(trimmed)
            if seen.insert(normalized).inserted {
                list.append(normalized)
            }
        }

        append(environment["AGENTDECK_T3"])
        for fixed in [
            "\(normalizedHome)/.local/bin/t3",
            "\(normalizedHome)/.t3/bin/t3",
            "/opt/homebrew/bin/t3",
            "/usr/local/bin/t3"
        ] {
            append(fixed)
        }
        if let pathEnv = environment["PATH"]?.nonEmptyTrimmed {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                append(URL(fileURLWithPath: (String(dir) as NSString).expandingTildeInPath).appendingPathComponent("t3").path)
            }
        }
        return list
    }

    public static func resolveCLIExecutable(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        explicitCandidates: [String]? = nil
    ) -> String? {
        let fm = FileManager.default
        let candidates = (explicitCandidates ?? cliCandidates(homeDirectory: homeDirectory, environment: environment))
            .map(normalizePath)
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func resolveAppBundleURL(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        applicationDirectories: [String]? = nil,
        includeRunningApplications: Bool = true,
        bundleURLResolver: (@Sendable (String) -> URL?)? = nil
    ) -> URL? {
        let fm = FileManager.default
        let normalizedHome = normalizePath(homeDirectory)

        if includeRunningApplications {
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                matchesT3BundleIdentifier($0.bundleIdentifier) || matchesT3AppName($0.localizedName)
            }), let url = running.bundleURL {
                return url
            }
        }

        let resolver = bundleURLResolver ?? { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }
        for candidateBundleID in [bundleIdentifier, "\(bundleIdentifier).beta", "\(bundleIdentifier)-beta"] {
            if let resolved = resolver(candidateBundleID) {
                return URL(fileURLWithPath: normalizePath(resolved.path))
            }
        }

        let appDirs = applicationDirectories ?? [
            "/Applications",
            URL(fileURLWithPath: normalizedHome).appendingPathComponent("Applications").path
        ]
        for dir in appDirs {
            let normalizedDir = normalizePath(dir)
            guard let items = try? fm.contentsOfDirectory(atPath: normalizedDir) else { continue }
            for item in items.sorted() where item.hasSuffix(".app") {
                let fullPath = URL(fileURLWithPath: normalizedDir).appendingPathComponent(item).path
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
                if matchesT3AppName(item) {
                    return URL(fileURLWithPath: normalizePath(fullPath))
                }
                let plistPath = URL(fileURLWithPath: fullPath).appendingPathComponent("Contents/Info.plist").path
                if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
                   let cfBundleId = dict["CFBundleIdentifier"] as? String,
                   matchesT3BundleIdentifier(cfBundleId) {
                    return URL(fileURLWithPath: normalizePath(fullPath))
                }
            }
        }
        return nil
    }

    public static func userdataDirectoryPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let normalizedHome = normalizePath(homeDirectory)
        let base = environment["T3CODE_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: normalizedHome).appendingPathComponent(".t3").path
        return normalizePath(URL(fileURLWithPath: base).appendingPathComponent("userdata").path)
    }

    public static func stateDatabasePath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        URL(fileURLWithPath: userdataDirectoryPath(homeDirectory: homeDirectory, environment: environment))
            .appendingPathComponent("statev2.sqlite").path
    }

    public static func environmentIdPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        URL(fileURLWithPath: userdataDirectoryPath(homeDirectory: homeDirectory, environment: environment))
            .appendingPathComponent("environment-id").path
    }

    public static func readEnvironmentId(at path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.nonEmptyTrimmed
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

    init(initialValue: Value) {
        self.cachedValue = initialValue
    }

    func needsRefresh(watchedPaths: [String]) -> Bool {
        let stamps = watchedPaths.map(SQLiteFileStamp.inspect)
        return lock.withLock { lastStamps != stamps }
    }

    func value(watchedPaths: [String], reload: () -> Value) -> Value {
        let stamps = watchedPaths.map(SQLiteFileStamp.inspect)
        return lock.withLock {
            if lastStamps == stamps {
                return cachedValue
            }
            let loaded = reload()
            lastStamps = stamps
            cachedValue = loaded
            return loaded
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
