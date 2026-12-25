import AgentDeckDomain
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
    private static let ioQueue = DispatchQueue(
        label: "AgentDeck.subprocess.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public final class CancellationController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var isolatedPID: pid_t?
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

        func attachIsolatedPID(_ pid: pid_t) -> Bool {
            lock.withLock {
                if cancelled { return false }
                self.isolatedPID = pid
                return true
            }
        }

        func markTerminated() {
            terminated.signal()
            wakeup.signal()
        }

        public func cancel() {
            let (target, pgid): (Process?, pid_t?) = lock.withLock {
                cancelled = true
                return (process, isolatedPID)
            }
            if let pgid, pgid > 0 {
                _ = Darwin.kill(-pgid, SIGTERM)
                _ = Darwin.kill(pgid, SIGTERM)
            } else if let target, target.isRunning {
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

    static func buildEnvironment(
        baseEnvironment: [String: String]?,
        environmentOverrides: [String: String],
        homeDirectory: String
    ) -> [String: String] {
        var env = baseEnvironment ?? [:]
        if baseEnvironment != nil {
            env["PATH"] = defaultPATH(
                homeDirectory: homeDirectory,
                existingPATH: env["PATH"],
                prependDefaults: false
            )
        }
        for (k, v) in environmentOverrides {
            env[k] = v
        }
        return env
    }

    private static func spawnIsolatedProcessGroup(
        executable: String,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String],
        stdinFD: Int32,
        stdoutFD: Int32,
        stderrFD: Int32
    ) throws -> pid_t {
        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM)
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, stdinFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrFD, STDERR_FILENO)
        if let currentDirectoryURL {
            posix_spawn_file_actions_addchdir_np(&fileActions, currentDirectoryURL.path)
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM)
        }
        defer { posix_spawnattr_destroy(&attr) }

        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executable] + arguments
        let envpStrings = environment.map { "\($0.key)=\($0.value)" }
        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        var cEnvp: [UnsafeMutablePointer<CChar>?] = envpStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        var pid: pid_t = 0
        let status = Darwin.posix_spawn(&pid, executable, &fileActions, &attr, &cArgv, &cEnvp)
        guard status == 0, pid > 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: status) ?? .ENOEXEC)
        }
        return pid
    }

    private static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let low7 = status & 0x7F
        if low7 == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + low7
    }

    private static func reapNonBlocking(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        let result = Darwin.waitpid(pid, &status, WNOHANG)
        if result == pid {
            return decodeWaitStatus(status)
        }
        return nil
    }

    private static func signalProcessGroup(_ pid: pid_t, signal: Int32) {
        guard pid > 0 else { return }
        _ = Darwin.kill(-pid, signal)
        _ = Darwin.kill(pid, signal)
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
        isolateProcessGroup: Bool = false,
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

        let env = buildEnvironment(
            baseEnvironment: baseEnvironment,
            environmentOverrides: environmentOverrides,
            homeDirectory: homeDirectory
        )

        if isolateProcessGroup {
            return try runSyncIsolated(
                executable: executable,
                arguments: arguments,
                currentDirectoryURL: currentDirectoryURL,
                environment: env,
                inHandle: inHandle,
                outHandle: outHandle,
                errHandle: errHandle,
                stdoutURL: stdoutURL,
                stderrURL: stderrURL,
                timeout: timeout,
                gracePeriod: gracePeriod,
                controller: controller
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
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

    private static func runSyncIsolated(
        executable: String,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String],
        inHandle: FileHandle?,
        outHandle: FileHandle,
        errHandle: FileHandle,
        stdoutURL: URL,
        stderrURL: URL,
        timeout: TimeInterval,
        gracePeriod: TimeInterval,
        controller: CancellationController
    ) throws -> SubprocessOutput {
        guard !controller.isCancelled else { throw CancellationError() }

        let nullFD: Int32? = inHandle == nil ? Darwin.open("/dev/null", O_RDONLY) : nil
        defer {
            if let nullFD, nullFD >= 0 {
                Darwin.close(nullFD)
            }
        }
        let stdinFD = inHandle?.fileDescriptor ?? nullFD ?? FileHandle.nullDevice.fileDescriptor
        let pid = try spawnIsolatedProcessGroup(
            executable: executable,
            arguments: arguments,
            currentDirectoryURL: currentDirectoryURL,
            environment: environment,
            stdinFD: stdinFD,
            stdoutFD: outHandle.fileDescriptor,
            stderrFD: errHandle.fileDescriptor
        )

        guard controller.attachIsolatedPID(pid) else {
            signalProcessGroup(pid, signal: SIGKILL)
            var status: Int32 = 0
            _ = Darwin.waitpid(pid, &status, 0)
            throw CancellationError()
        }

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
        exitSource.setEventHandler {
            controller.markTerminated()
        }
        exitSource.resume()
        defer { exitSource.cancel() }

        var exitCode = reapNonBlocking(pid)
        if exitCode == nil && !controller.isCancelled {
            controller.waitForExitOrCancel(timeout: timeout)
            exitCode = reapNonBlocking(pid)
        }

        var didTimeOut = false
        if exitCode == nil {
            didTimeOut = !controller.isCancelled
            signalProcessGroup(pid, signal: SIGTERM)
            controller.waitForGracefulExit(timeout: gracePeriod)
            exitCode = reapNonBlocking(pid)
            if exitCode == nil {
                signalProcessGroup(pid, signal: SIGKILL)
                controller.waitForGracefulExit(timeout: 0.15)
                exitCode = reapNonBlocking(pid)
                if exitCode == nil {
                    var status: Int32 = 0
                    if Darwin.waitpid(pid, &status, 0) == pid {
                        exitCode = decodeWaitStatus(status)
                    }
                }
            }
        }

        if controller.isCancelled {
            throw CancellationError()
        }

        let outData = (try? Data(contentsOf: stdoutURL)) ?? Data()
        let errData = (try? Data(contentsOf: stderrURL)) ?? Data()
        return SubprocessOutput(
            exitCode: didTimeOut ? -1 : (exitCode ?? -1),
            stdout: outData,
            stderr: errData,
            timedOut: didTimeOut
        )
    }

    private final class AsyncExecutionState: @unchecked Sendable {
        private let lock = NSLock()
        private let isolateProcessGroup: Bool
        private let gracePeriod: TimeInterval
        private var process: Process?
        private var isolatedPID: pid_t?
        private var exitSource: (any DispatchSourceProcess)?
        private var timeoutWorkItem: DispatchWorkItem?
        private var killWorkItem: DispatchWorkItem?
        private var tempDir: URL?
        private var stdoutURL: URL?
        private var stderrURL: URL?
        private var handles: [FileHandle] = []
        private var nullFD: Int32 = -1
        private var continuation: CheckedContinuation<SubprocessOutput, any Error>?
        private var cancelled = false
        private var timedOut = false
        private var completed = false

        init(isolateProcessGroup: Bool, gracePeriod: TimeInterval) {
            self.isolateProcessGroup = isolateProcessGroup
            self.gracePeriod = max(0, gracePeriod)
        }

        func start(
            continuation: CheckedContinuation<SubprocessOutput, any Error>,
            executable: String,
            arguments: [String],
            stdinData: Data?,
            currentDirectoryURL: URL?,
            environment: [String: String],
            timeout: TimeInterval
        ) {
            let alreadyCancelled: Bool = lock.withLock {
                if cancelled {
                    completed = true
                    return true
                }
                self.continuation = continuation
                return false
            }
            if alreadyCancelled {
                continuation.resume(throwing: CancellationError())
                return
            }

            SubprocessRunner.ioQueue.async { [self] in
                do {
                    let fm = FileManager.default
                    let tempDir = fm.temporaryDirectory.appendingPathComponent("agentdeck-proc-\(UUID().uuidString)", isDirectory: true)
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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
                    let handles = [outHandle, errHandle] + (inHandle.map { [$0] } ?? [])

                    let shouldAbort: Bool = lock.withLock {
                        self.tempDir = tempDir
                        self.stdoutURL = stdoutURL
                        self.stderrURL = stderrURL
                        self.handles = handles
                        return cancelled || completed
                    }
                    if shouldAbort {
                        finishWithError(CancellationError())
                        return
                    }

                    if isolateProcessGroup {
                        try launchIsolated(
                            executable: executable,
                            arguments: arguments,
                            currentDirectoryURL: currentDirectoryURL,
                            environment: environment,
                            inHandle: inHandle,
                            outHandle: outHandle,
                            errHandle: errHandle,
                            timeout: timeout
                        )
                    } else {
                        try launchFoundationProcess(
                            executable: executable,
                            arguments: arguments,
                            currentDirectoryURL: currentDirectoryURL,
                            environment: environment,
                            inHandle: inHandle,
                            outHandle: outHandle,
                            errHandle: errHandle,
                            timeout: timeout
                        )
                    }
                } catch {
                    finishWithError(error)
                }
            }
        }

        private func launchFoundationProcess(
            executable: String,
            arguments: [String],
            currentDirectoryURL: URL?,
            environment: [String: String],
            inHandle: FileHandle?,
            outHandle: FileHandle,
            errHandle: FileHandle,
            timeout: TimeInterval
        ) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let currentDirectoryURL {
                process.currentDirectoryURL = currentDirectoryURL
            }
            process.environment = environment
            process.standardInput = inHandle ?? FileHandle.nullDevice
            process.standardOutput = outHandle
            process.standardError = errHandle
            process.terminationHandler = { [self] proc in
                SubprocessRunner.ioQueue.async { [self] in
                    finishWithExitCode(proc.terminationStatus)
                }
            }

            let attached: Bool = lock.withLock {
                guard !cancelled && !completed else { return false }
                self.process = process
                return true
            }
            guard attached else {
                finishWithError(CancellationError())
                return
            }

            try process.run()
            scheduleTimeout(timeout)

            // If cancellation raced during `process.run()`, terminate immediately.
            let racedCancel = lock.withLock { cancelled && !completed }
            if racedCancel {
                terminateRunningProcess(dueToTimeout: false)
            }
        }

        private func launchIsolated(
            executable: String,
            arguments: [String],
            currentDirectoryURL: URL?,
            environment: [String: String],
            inHandle: FileHandle?,
            outHandle: FileHandle,
            errHandle: FileHandle,
            timeout: TimeInterval
        ) throws {
            let openedNullFD: Int32 = inHandle == nil ? Darwin.open("/dev/null", O_RDONLY) : -1
            let stdinFD = inHandle?.fileDescriptor ?? (openedNullFD >= 0 ? openedNullFD : FileHandle.nullDevice.fileDescriptor)
            if openedNullFD >= 0 {
                lock.withLock { self.nullFD = openedNullFD }
            }

            let pid = try SubprocessRunner.spawnIsolatedProcessGroup(
                executable: executable,
                arguments: arguments,
                currentDirectoryURL: currentDirectoryURL,
                environment: environment,
                stdinFD: stdinFD,
                stdoutFD: outHandle.fileDescriptor,
                stderrFD: errHandle.fileDescriptor
            )

            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: SubprocessRunner.ioQueue)
            source.setEventHandler { [self] in
                if let exitCode = SubprocessRunner.reapNonBlocking(pid) {
                    finishWithExitCode(exitCode)
                }
            }

            let racedCancel: Bool = lock.withLock {
                self.isolatedPID = pid
                self.exitSource = source
                return cancelled && !completed
            }
            source.resume()

            if let exitCode = SubprocessRunner.reapNonBlocking(pid) {
                finishWithExitCode(exitCode)
                return
            }

            scheduleTimeout(timeout)
            if racedCancel {
                terminateRunningProcess(dueToTimeout: false)
            }
        }

        private func scheduleTimeout(_ timeout: TimeInterval) {
            let item = DispatchWorkItem { [self] in
                terminateRunningProcess(dueToTimeout: true)
            }
            let installed: Bool = lock.withLock {
                guard !completed && !cancelled else { return false }
                timeoutWorkItem = item
                return true
            }
            if installed {
                SubprocessRunner.ioQueue.asyncAfter(deadline: .now() + max(0, timeout), execute: item)
            }
        }

        func cancel() {
            let shouldTerminate: Bool = lock.withLock {
                if cancelled { return false }
                cancelled = true
                timeoutWorkItem?.cancel()
                timeoutWorkItem = nil
                return !completed && (process != nil || isolatedPID != nil)
            }
            if shouldTerminate {
                terminateRunningProcess(dueToTimeout: false)
            }
        }

        private func terminateRunningProcess(dueToTimeout: Bool) {
            let target: (process: Process?, pid: pid_t?, shouldScheduleKill: Bool) = lock.withLock {
                guard !completed else { return (nil, nil, false) }
                if dueToTimeout && !cancelled {
                    timedOut = true
                }
                timeoutWorkItem?.cancel()
                timeoutWorkItem = nil
                let needsKillTimer = (killWorkItem == nil)
                return (process, isolatedPID, needsKillTimer)
            }

            if let pid = target.pid, pid > 0 {
                SubprocessRunner.signalProcessGroup(pid, signal: SIGTERM)
            } else if let proc = target.process, proc.isRunning {
                proc.terminate()
            } else {
                return
            }

            guard target.shouldScheduleKill else { return }
            let killItem = DispatchWorkItem { [self] in
                let killTarget: (process: Process?, pid: pid_t?) = lock.withLock {
                    guard !completed else { return (nil, nil) }
                    return (process, isolatedPID)
                }
                if let pid = killTarget.pid, pid > 0 {
                    SubprocessRunner.signalProcessGroup(pid, signal: SIGKILL)
                    if let code = SubprocessRunner.reapNonBlocking(pid) {
                        finishWithExitCode(code)
                    }
                } else if let proc = killTarget.process, proc.isRunning {
                    let pid = proc.processIdentifier
                    if pid > 0 {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                }
            }
            let installed: Bool = lock.withLock {
                guard !completed else { return false }
                killWorkItem = killItem
                return true
            }
            if installed {
                SubprocessRunner.ioQueue.asyncAfter(deadline: .now() + gracePeriod, execute: killItem)
            }
        }

        private func finishWithExitCode(_ exitCode: Int32) {
            let snapshot: (
                continuation: CheckedContinuation<SubprocessOutput, any Error>?,
                cancelled: Bool,
                timedOut: Bool,
                stdoutURL: URL?,
                stderrURL: URL?,
                tempDir: URL?,
                handles: [FileHandle],
                nullFD: Int32,
                source: (any DispatchSourceProcess)?
            ) = lock.withLock {
                guard !completed else {
                    return (nil, false, false, nil, nil, nil, [], -1, nil)
                }
                completed = true
                timeoutWorkItem?.cancel()
                timeoutWorkItem = nil
                killWorkItem?.cancel()
                killWorkItem = nil
                let cont = continuation
                continuation = nil
                let outHandles = handles
                handles = []
                let fd = nullFD
                nullFD = -1
                let src = exitSource
                exitSource = nil
                let dir = tempDir
                tempDir = nil
                return (cont, cancelled, timedOut, stdoutURL, stderrURL, dir, outHandles, fd, src)
            }
            guard let continuation = snapshot.continuation else { return }
            snapshot.source?.cancel()
            for handle in snapshot.handles { try? handle.close() }
            if snapshot.nullFD >= 0 { Darwin.close(snapshot.nullFD) }
            let outData = snapshot.stdoutURL.flatMap { try? Data(contentsOf: $0) } ?? Data()
            let errData = snapshot.stderrURL.flatMap { try? Data(contentsOf: $0) } ?? Data()
            if let dir = snapshot.tempDir {
                try? FileManager.default.removeItem(at: dir)
            }
            if snapshot.cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(returning: SubprocessOutput(
                    exitCode: snapshot.timedOut ? -1 : exitCode,
                    stdout: outData,
                    stderr: errData,
                    timedOut: snapshot.timedOut
                ))
            }
        }

        private func finishWithError(_ error: any Error) {
            let snapshot: (
                continuation: CheckedContinuation<SubprocessOutput, any Error>?,
                cancelled: Bool,
                tempDir: URL?,
                handles: [FileHandle],
                nullFD: Int32,
                source: (any DispatchSourceProcess)?
            ) = lock.withLock {
                guard !completed else { return (nil, false, nil, [], -1, nil) }
                completed = true
                timeoutWorkItem?.cancel()
                timeoutWorkItem = nil
                killWorkItem?.cancel()
                killWorkItem = nil
                let cont = continuation
                continuation = nil
                let outHandles = handles
                handles = []
                let fd = nullFD
                nullFD = -1
                let src = exitSource
                exitSource = nil
                let dir = tempDir
                tempDir = nil
                return (cont, cancelled, dir, outHandles, fd, src)
            }
            guard let continuation = snapshot.continuation else { return }
            snapshot.source?.cancel()
            for handle in snapshot.handles { try? handle.close() }
            if snapshot.nullFD >= 0 { Darwin.close(snapshot.nullFD) }
            if let dir = snapshot.tempDir {
                try? FileManager.default.removeItem(at: dir)
            }
            continuation.resume(throwing: snapshot.cancelled ? CancellationError() : error)
        }
    }

    /// Executes a subprocess asynchronously off the Swift cooperative thread pool using event-driven
    /// process exit notifications and structured Swift Concurrency cancellation (`SIGTERM` -> `SIGKILL`).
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
        isolateProcessGroup: Bool = false,
        priority: TaskPriority = .userInitiated
    ) async throws -> SubprocessOutput {
        _ = priority
        try Task.checkCancellation()
        let env = buildEnvironment(
            baseEnvironment: baseEnvironment,
            environmentOverrides: environmentOverrides,
            homeDirectory: homeDirectory
        )
        let state = AsyncExecutionState(
            isolateProcessGroup: isolateProcessGroup,
            gracePeriod: gracePeriod
        )
        return try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    state.start(
                        continuation: continuation,
                        executable: executable,
                        arguments: arguments,
                        stdinData: stdinData,
                        currentDirectoryURL: currentDirectoryURL,
                        environment: env,
                        timeout: timeout
                    )
                }
            },
            onCancel: {
                state.cancel()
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
    private let reloadLock = NSLock()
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
        let initialStamps = watchedPaths.map(SQLiteFileStamp.inspect)
        if let hit: (Value, UInt64) = lock.withLock({
            guard lastStamps == initialStamps else { return nil }
            return (cachedValue, _generation)
        }) {
            return hit
        }

        return reloadLock.withLock {
            let stamps = watchedPaths.map(SQLiteFileStamp.inspect)
            if let hit: (Value, UInt64) = lock.withLock({
                guard lastStamps == stamps else { return nil }
                return (cachedValue, _generation)
            }) {
                return hit
            }
            // Execute SQLite I/O outside `lock` so cache hits / `needsRefresh` / `generation` never block on disk I/O.
            let loaded = reload()
            return lock.withLock {
                lastStamps = stamps
                cachedValue = loaded
                _generation &+= 1
                return (loaded, _generation)
            }
        }
    }

    static func withReadOnlyDatabase<R>(
        at databasePath: String,
        busyTimeoutMs: Int32 = 200,
        body: (OpaquePointer) -> R
    ) -> R? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: databasePath) else { return nil }
        var db: OpaquePointer?
        let openResult: Int32
        // Mirror `Vendor/agent-monitor/src/adapters/database.js`: avoid creating -wal/-shm sidecars on closed DBs.
        if !fm.fileExists(atPath: databasePath + "-wal"),
           var components = URLComponents(url: URL(fileURLWithPath: databasePath), resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
            if let uri = components.string {
                let uriResult = sqlite3_open_v2(
                    uri,
                    &db,
                    SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI,
                    nil
                )
                if uriResult == SQLITE_OK {
                    openResult = uriResult
                } else {
                    if let db { sqlite3_close(db) }
                    db = nil
                    openResult = sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
                }
            } else {
                openResult = sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
            }
        } else {
            openResult = sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        }
        guard openResult == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, busyTimeoutMs)
        return body(db)
    }
}
