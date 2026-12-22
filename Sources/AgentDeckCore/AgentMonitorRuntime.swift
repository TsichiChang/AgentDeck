import CryptoKit
import Darwin
import Foundation

public struct ResolvedNodeRuntime: Equatable, Sendable {
    public let executablePath: String
    public let majorVersion: Int
    public let versionString: String
    public let mergedPathEnv: String

    public init(executablePath: String, majorVersion: Int, versionString: String, mergedPathEnv: String) {
        self.executablePath = executablePath
        self.majorVersion = majorVersion
        self.versionString = versionString
        self.mergedPathEnv = mergedPathEnv
    }

    public var requiresNoWarningsFlag: Bool {
        majorVersion < 24
    }
}

public enum NodeRuntimeResolver {
    private struct SemVer: Comparable, Sendable {
        let major: Int
        let minor: Int
        let patch: Int

        static func < (lhs: SemVer, rhs: SemVer) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            return lhs.patch < rhs.patch
        }

        static func parse(_ raw: String) -> SemVer? {
            var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasPrefix("v") || clean.hasPrefix("V") {
                clean.removeFirst()
            }
            let parts = clean.split(separator: ".")
            guard parts.count >= 2,
                  let major = Int(parts[0]),
                  let minor = Int(parts[1]) else {
                return nil
            }
            let patch: Int
            if parts.count >= 3 {
                let digitPrefix = parts[2].prefix(while: \.isNumber)
                patch = Int(digitPrefix) ?? 0
            } else {
                patch = 0
            }
            return SemVer(major: major, minor: minor, patch: patch)
        }
    }

    public static func resolve(
        runtimeDirectory: URL? = nil,
        bundledRuntimeDirectory: URL? = nil,
        homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        probeLoginShellPath: Bool = true
    ) -> ResolvedNodeRuntime? {
        let fm = FileManager.default
        let shellPath = probeLoginShellPath ? probeUserShellPath(environment: environment) : nil
        let mergedDirs = SubprocessRunner.defaultSearchDirectories(
            homeDirectory: homeDir,
            existingPATH: environment["PATH"],
            additionalPATH: shellPath,
            prependDefaults: false
        )

        var rawCandidates: [String] = []
        if let override = environment["AGENTDECK_NODE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            rawCandidates.append(override)
        }

        let bundledCandidates: [String] = {
            var list: [String] = []
            if let runtimeDirectory {
                list.append(runtimeDirectory.appendingPathComponent("runtime/bin/node").path)
            }
            if let bundledRuntimeDirectory {
                list.append(bundledRuntimeDirectory.appendingPathComponent("runtime/bin/node").path)
            }
            if runtimeDirectory == nil {
                list.append(
                    URL(fileURLWithPath: homeDir)
                        .appendingPathComponent("Library/Application Support/AgentDeck/agent-monitor/runtime/bin/node")
                        .path
                )
            }
            if bundledRuntimeDirectory == nil,
               let bundleNode = Bundle.main.resourceURL?.appendingPathComponent("agent-monitor/runtime/bin/node").path {
                list.append(bundleNode)
            }
            return list
        }()
        rawCandidates.append(contentsOf: bundledCandidates)

        rawCandidates.append(contentsOf: enumerateVersionManagerCandidates(homeDir: homeDir))
        rawCandidates.append(contentsOf: [
            "/opt/homebrew/opt/node@24/bin/node",
            "/opt/homebrew/opt/node/bin/node",
            "/opt/homebrew/bin/node",
            "/opt/homebrew/opt/node@22/bin/node",
            "/usr/local/opt/node@24/bin/node",
            "/usr/local/bin/node"
        ])
        for dir in mergedDirs {
            rawCandidates.append(URL(fileURLWithPath: dir).appendingPathComponent("node").path)
        }

        struct EvaluatedCandidate {
            let realPath: String
            let version: SemVer
            let rawVersion: String
            let isExplicitOverride: Bool
            let isBundledRuntime: Bool
        }

        var seenRealPaths = Set<String>()
        var evaluated: [EvaluatedCandidate] = []
        let explicitOverrideRealPath = environment["AGENTDECK_NODE"]
            .flatMap { canonicalRealPath($0) }
        let bundledRealPaths = Set(bundledCandidates.compactMap { canonicalRealPath($0) })

        for candidate in rawCandidates {
            guard !candidate.contains("fnm_multishells") || fm.fileExists(atPath: candidate) else { continue }
            guard let realPath = canonicalRealPath(candidate),
                  !realPath.contains("fnm_multishells"),
                  seenRealPaths.insert(realPath).inserted,
                  fm.isExecutableFile(atPath: realPath) else {
                continue
            }
            guard let (ver, rawVer) = queryNodeVersion(at: realPath) else { continue }
            // Require Node >= 22.5.0 (for built-in node:sqlite + crypto.hash), preferring bundled runtime first, then >= 24.0.0
            guard ver >= SemVer(major: 22, minor: 5, patch: 0) else { continue }
            evaluated.append(
                EvaluatedCandidate(
                    realPath: realPath,
                    version: ver,
                    rawVersion: rawVer,
                    isExplicitOverride: realPath == explicitOverrideRealPath,
                    isBundledRuntime: bundledRealPaths.contains(realPath)
                )
            )
        }

        guard let best = evaluated.max(by: { lhs, rhs in
            if lhs.isExplicitOverride != rhs.isExplicitOverride {
                return !lhs.isExplicitOverride && rhs.isExplicitOverride
            }
            if lhs.isBundledRuntime != rhs.isBundledRuntime {
                return !lhs.isBundledRuntime && rhs.isBundledRuntime
            }
            let l24 = lhs.version.major >= 24
            let r24 = rhs.version.major >= 24
            if l24 != r24 {
                return !l24 && r24
            }
            return lhs.version < rhs.version
        }) else {
            return nil
        }

        let nodeBinDir = URL(fileURLWithPath: best.realPath).deletingLastPathComponent().path
        var finalDirs = [nodeBinDir]
        for dir in mergedDirs where !dir.contains("fnm_multishells") && !finalDirs.contains(dir) {
            finalDirs.append(dir)
        }

        return ResolvedNodeRuntime(
            executablePath: best.realPath,
            majorVersion: best.version.major,
            versionString: best.rawVersion,
            mergedPathEnv: finalDirs.joined(separator: ":")
        )
    }

    private static func canonicalRealPath(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let resolved: String? = buffer.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return nil }
            let cPtr = UnsafeMutableRawPointer(base).assumingMemoryBound(to: CChar.self)
            guard Darwin.realpath(expanded, cPtr) != nil else { return nil }
            let nul = ptr.firstIndex(of: 0) ?? ptr.count
            return String(decoding: ptr[..<nul], as: UTF8.self)
        }
        if let resolved {
            return resolved
        }
        let url = URL(fileURLWithPath: expanded).resolvingSymlinksInPath()
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    private static func enumerateVersionManagerCandidates(homeDir: String) -> [String] {
        let roots: [(dir: String, suffix: String)] = [
            ("\(homeDir)/.local/share/fnm/node-versions", "installation/bin/node"),
            ("\(homeDir)/Library/Application Support/fnm/node-versions", "installation/bin/node"),
            ("\(homeDir)/.fnm/node-versions", "installation/bin/node"),
            ("\(homeDir)/.nvm/versions/node", "bin/node"),
            ("\(homeDir)/.local/share/mise/installs/node", "bin/node"),
            ("\(homeDir)/.asdf/installs/nodejs", "bin/node"),
            ("\(homeDir)/.volta/tools/image/node", "bin/node")
        ]
        let fm = FileManager.default
        var results: [String] = []
        for (root, suffix) in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries.sorted().reversed() {
                let candidate = URL(fileURLWithPath: root)
                    .appendingPathComponent(entry)
                    .appendingPathComponent(suffix)
                    .path
                if fm.isExecutableFile(atPath: candidate) {
                    results.append(candidate)
                }
            }
        }
        return results
    }

    private static func queryNodeVersion(at executablePath: String) -> (SemVer, String)? {
        guard let output = try? SubprocessRunner.runSync(
            executable: executablePath,
            arguments: ["--version"],
            baseEnvironment: nil,
            timeout: 1.5
        ), !output.timedOut, output.exitCode == 0 else {
            return nil
        }
        let raw = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let semver = SemVer.parse(raw) else { return nil }
        return (semver, raw)
    }

    private static func probeUserShellPath(environment: [String: String]) -> String? {
        let shell = environment["SHELL"] ?? "/bin/zsh"
        guard FileManager.default.isExecutableFile(atPath: shell),
              let output = try? SubprocessRunner.runSync(
                  executable: shell,
                  arguments: ["-lic", "printf '__AGENTDECK_PATH__%s__END__' \"$PATH\""],
                  baseEnvironment: environment,
                  timeout: 1.8
              ),
              !output.timedOut else {
            return nil
        }
        let raw = output.stdoutString
        guard let startRange = raw.range(of: "__AGENTDECK_PATH__"),
              let endRange = raw.range(of: "__END__", range: startRange.upperBound..<raw.endIndex) else {
            return nil
        }
        return String(raw[startRange.upperBound..<endRange.lowerBound])
    }
}

public struct AgentMonitorRuntimeError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
}

public struct AgentMonitorRuntimeSync: Sendable {
    public struct SyncResult: Equatable, Sendable {
        public let runtimeDirectory: URL
        public let didCopyFiles: Bool
        public let stamp: String

        public init(runtimeDirectory: URL, didCopyFiles: Bool, stamp: String) {
            self.runtimeDirectory = runtimeDirectory
            self.didCopyFiles = didCopyFiles
            self.stamp = stamp
        }
    }

    private static let stampFilename = ".agentdeck-runtime-stamp"
    private static let requiredRelativePaths = [
        "package.json",
        "bin/agent-monitor.js",
        "src/validators.cjs",
        "src/core.js",
        "src/setup/index.js",
        "agentdeck-monitor-host.mjs"
    ]

    public let sourceDirectory: URL
    public let destinationDirectory: URL

    public init(
        sourceDirectory: URL = Self.defaultBundledRuntimeDirectory(),
        destinationDirectory: URL = Self.defaultApplicationSupportRuntimeDirectory()
    ) {
        self.sourceDirectory = sourceDirectory
        self.destinationDirectory = destinationDirectory
    }

    public static func defaultBundledRuntimeDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["AGENTDECK_MONITOR_BUNDLE_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("agent-monitor", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("agentdeck-monitor-host.mjs").path) {
            return bundled
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/agent-monitor", isDirectory: true)
    }

    public static func defaultApplicationSupportRuntimeDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentDeck/agent-monitor", isDirectory: true)
    }

    public func syncIfNeeded() throws -> SyncResult {
        let fm = FileManager.default
        for rel in Self.requiredRelativePaths {
            let candidate = sourceDirectory.appendingPathComponent(rel).path
            guard fm.fileExists(atPath: candidate) else {
                throw AgentMonitorRuntimeError(message: "内置 agent-monitor 运行时缺少文件：\(rel)")
            }
        }
        var isNodeModulesDir: ObjCBool = false
        guard fm.fileExists(
            atPath: sourceDirectory.appendingPathComponent("node_modules").path,
            isDirectory: &isNodeModulesDir
        ), isNodeModulesDir.boolValue else {
            throw AgentMonitorRuntimeError(message: "内置 agent-monitor 运行时缺少 node_modules 依赖。")
        }

        let stamp = try computeStamp(in: sourceDirectory)
        if isDestinationUpToDate(expectedStamp: stamp) {
            return SyncResult(runtimeDirectory: destinationDirectory, didCopyFiles: false, stamp: stamp)
        }

        let parentDir = destinationDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let stagingDir = parentDir.appendingPathComponent("agent-monitor.staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try fm.copyItem(at: sourceDirectory, to: stagingDir)
        var executableRelPaths = ["bin/agent-monitor.js", "agentdeck-monitor-host.mjs"]
        if let rootEntries = try? fm.contentsOfDirectory(atPath: stagingDir.path) {
            for entry in rootEntries where entry.hasPrefix("agentdeck-") && entry.hasSuffix(".mjs") && !executableRelPaths.contains(entry) {
                executableRelPaths.append(entry)
            }
        }
        if fm.fileExists(atPath: stagingDir.appendingPathComponent("runtime/bin/node").path) {
            executableRelPaths.append("runtime/bin/node")
        }
        for execRel in executableRelPaths {
            let execPath = stagingDir.appendingPathComponent(execRel).path
            if fm.fileExists(atPath: execPath) {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execPath)
            }
        }
        try Data((stamp + "\n").utf8).write(to: stagingDir.appendingPathComponent(Self.stampFilename), options: .atomic)

        if fm.fileExists(atPath: destinationDirectory.path) {
            _ = try fm.replaceItemAt(destinationDirectory, withItemAt: stagingDir)
        } else {
            try fm.moveItem(at: stagingDir, to: destinationDirectory)
        }

        return SyncResult(runtimeDirectory: destinationDirectory, didCopyFiles: true, stamp: stamp)
    }

    private func isDestinationUpToDate(expectedStamp: String) -> Bool {
        let fm = FileManager.default
        let stampURL = destinationDirectory.appendingPathComponent(Self.stampFilename)
        guard let rawStamp = try? String(contentsOf: stampURL, encoding: .utf8),
              rawStamp.trimmingCharacters(in: .whitespacesAndNewlines) == expectedStamp else {
            return false
        }
        for rel in Self.requiredRelativePaths {
            if !fm.fileExists(atPath: destinationDirectory.appendingPathComponent(rel).path) {
                return false
            }
        }
        let sourceBundledNode = sourceDirectory.appendingPathComponent("runtime/bin/node").path
        let destBundledNode = destinationDirectory.appendingPathComponent("runtime/bin/node").path
        if fm.fileExists(atPath: sourceBundledNode) && !fm.isExecutableFile(atPath: destBundledNode) {
            return false
        }
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: destinationDirectory.appendingPathComponent("node_modules").path, isDirectory: &isDir)
            && isDir.boolValue
    }

    private func computeStamp(in directory: URL) throws -> String {
        let fm = FileManager.default
        let baseStandardized = directory.resolvingSymlinksInPath().standardizedFileURL
        let basePrefix = baseStandardized.path.hasSuffix("/") ? baseStandardized.path : (baseStandardized.path + "/")

        var relativeFiles = Set<String>()
        if fm.fileExists(atPath: baseStandardized.appendingPathComponent("package.json").path) {
            relativeFiles.insert("package.json")
        }
        if let rootEntries = try? fm.contentsOfDirectory(atPath: baseStandardized.path) {
            for item in rootEntries where item.hasPrefix("agentdeck-") && item.hasSuffix(".mjs") {
                relativeFiles.insert(item)
            }
        }
        for subdir in ["bin", "src", "schemas"] {
            let subURL = baseStandardized.appendingPathComponent(subdir, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: subURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                let resolvedFile = fileURL.resolvingSymlinksInPath().standardizedFileURL
                guard (try? resolvedFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    continue
                }
                let fullPath = resolvedFile.path
                if fullPath.hasPrefix(basePrefix) {
                    relativeFiles.insert(String(fullPath.dropFirst(basePrefix.count)))
                }
            }
        }

        var hasher = SHA256()
        for rel in relativeFiles.sorted() {
            hasher.update(data: Data((rel + "\0").utf8))
            let data = try Data(contentsOf: baseStandardized.appendingPathComponent(rel))
            hasher.update(data: data)
            hasher.update(data: Data([0]))
        }

        let bundledNodeURL = baseStandardized.appendingPathComponent("runtime/bin/node")
        if fm.fileExists(atPath: bundledNodeURL.path),
           let attrs = try? fm.attributesOfItem(atPath: bundledNodeURL.path),
           let fileSize = (attrs[.size] as? NSNumber)?.uint64Value {
            hasher.update(data: Data("runtime/bin/node:\(fileSize)\0".utf8))
            if let handle = try? FileHandle(forReadingFrom: bundledNodeURL) {
                defer { try? handle.close() }
                if let head = try? handle.read(upToCount: 65_536) {
                    hasher.update(data: head)
                }
                if fileSize > 65_536 {
                    try? handle.seek(toOffset: fileSize - 65_536)
                    if let tail = try? handle.read(upToCount: 65_536) {
                        hasher.update(data: tail)
                    }
                }
            }
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public final class SupervisedAgentMonitorService: AgentMonitorStreaming, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var runtimeSync: AgentMonitorRuntimeSync
        public var homeDir: String
        public var socketPath: String?
        public var watchedHarnesses: [DeckHarness]
        public var scanIntervalMilliseconds: Int
        public var initialRestartBackoff: Duration
        public var maxRestartBackoff: Duration
        public var nodeOverride: ResolvedNodeRuntime?
        public var probeLoginShellPath: Bool

        public init(
            runtimeSync: AgentMonitorRuntimeSync = .init(),
            homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
            socketPath: String? = nil,
            watchedHarnesses: [DeckHarness] = [.claude, .codex, .agy],
            scanIntervalMilliseconds: Int = 5000,
            initialRestartBackoff: Duration = .milliseconds(500),
            maxRestartBackoff: Duration = .seconds(5),
            nodeOverride: ResolvedNodeRuntime? = nil,
            probeLoginShellPath: Bool = true
        ) {
            self.runtimeSync = runtimeSync
            self.homeDir = homeDir
            self.socketPath = socketPath
            self.watchedHarnesses = watchedHarnesses
            self.scanIntervalMilliseconds = scanIntervalMilliseconds
            self.initialRestartBackoff = initialRestartBackoff
            self.maxRestartBackoff = maxRestartBackoff
            self.nodeOverride = nodeOverride
            self.probeLoginShellPath = probeLoginShellPath
        }
    }

    private struct ActiveChild {
        let process: Process
        let stdinWrite: FileHandle
        let stdoutRead: FileHandle
        let stderrRead: FileHandle
        let exitSemaphore: DispatchSemaphore
    }

    private let configuration: Configuration
    private let lock = NSLock()
    private var supervisionTask: Task<Void, Never>?
    private var activeChild: ActiveChild?
    private var streamContinuation: AsyncStream<AgentMonitorStreamEvent>.Continuation?
    private var streamGeneration: UInt64 = 0
    private var stopped = false

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    public func currentChildPID() -> Int32? {
        lock.withLock {
            guard let proc = activeChild?.process, proc.isRunning else { return nil }
            return proc.processIdentifier
        }
    }

    public func events() -> AsyncStream<AgentMonitorStreamEvent> {
        stop()
        return AsyncStream { continuation in
            let generation: UInt64 = lock.withLock {
                stopped = false
                streamGeneration &+= 1
                streamContinuation = continuation
                return streamGeneration
            }
            let task = Task.detached(priority: .utility) { [weak self] () -> Void in
                await self?.supervisionLoop(generation: generation)
            }
            lock.withLock {
                supervisionTask = task
            }
            continuation.onTermination = { [weak self] _ in
                self?.stopIfCurrent(generation: generation)
            }
        }
    }

    private func stopIfCurrent(generation: UInt64) {
        let matches = lock.withLock { streamGeneration == generation && !stopped }
        if matches {
            stop()
        }
    }

    private func finishStreamIfCurrent(generation: UInt64) {
        let cont: AsyncStream<AgentMonitorStreamEvent>.Continuation? = lock.withLock {
            guard streamGeneration == generation else { return nil }
            let current = streamContinuation
            streamContinuation = nil
            supervisionTask = nil
            return current
        }
        cont?.finish()
    }

    public func stop() {
        stopSynchronously(timeoutMilliseconds: 250)
    }

    public func stopSynchronously(timeoutMilliseconds: Int = 400) {
        let (task, child, cont): (
            Task<Void, Never>?,
            ActiveChild?,
            AsyncStream<AgentMonitorStreamEvent>.Continuation?
        ) = lock.withLock {
            stopped = true
            let t = supervisionTask
            let c = activeChild
            let s = streamContinuation
            supervisionTask = nil
            activeChild = nil
            streamContinuation = nil
            return (t, c, s)
        }

        task?.cancel()
        cont?.finish()

        guard let child else { return }
        child.stdoutRead.readabilityHandler = nil
        child.stderrRead.readabilityHandler = nil
        try? child.stdinWrite.close()

        let proc = child.process
        let pid = proc.processIdentifier
        if proc.isRunning {
            proc.terminate()
            let waitSec = max(0.05, Double(timeoutMilliseconds) / 1000.0)
            if child.exitSemaphore.wait(timeout: .now() + waitSec) == .timedOut, proc.isRunning, pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
                _ = child.exitSemaphore.wait(timeout: .now() + 0.1)
            }
        }
        try? child.stdoutRead.close()
        try? child.stderrRead.close()
    }

    private func isStopped() -> Bool {
        lock.withLock { stopped || Task.isCancelled }
    }

    private func yield(_ event: AgentMonitorStreamEvent) {
        let cont = lock.withLock { stopped ? nil : streamContinuation }
        cont?.yield(event)
    }

    private func supervisionLoop(generation: UInt64) async {
        defer { finishStreamIfCurrent(generation: generation) }

        let synced: AgentMonitorRuntimeSync.SyncResult
        do {
            synced = try configuration.runtimeSync.syncIfNeeded()
        } catch {
            yield(.disconnected(reason: error.localizedDescription))
            return
        }

        let resolvedNode = configuration.nodeOverride ?? NodeRuntimeResolver.resolve(
            runtimeDirectory: synced.runtimeDirectory,
            bundledRuntimeDirectory: configuration.runtimeSync.sourceDirectory,
            homeDir: configuration.homeDir,
            probeLoginShellPath: configuration.probeLoginShellPath
        )
        guard let node = resolvedNode else {
            yield(.disconnected(reason: "未检测到 Node.js (>= 22.5 / 推荐 24+)，无法启动内置 agent-monitor 观测服务。"))
            return
        }

        var backoff = configuration.initialRestartBackoff

        while !isStopped() {
            let outcome = await runSingleDaemonInstance(
                node: node,
                runtimeDirectory: synced.runtimeDirectory
            )
            if isStopped() { break }

            if outcome.emittedSnapshot {
                backoff = configuration.initialRestartBackoff
            }

            let reason: String
            if outcome.exitStatus == 75 {
                reason = "agent-monitor 观测端口已被外部进程占用（EADDRINUSE），等待重连。"
            } else if let errText = outcome.stderrSummary, !errText.isEmpty {
                reason = "agent-monitor 观测流中断：\(errText)"
            } else {
                reason = "agent-monitor 观测进程意外退出（状态码 \(outcome.exitStatus)），正在自动重启。"
            }
            yield(.disconnected(reason: reason))

            do {
                try await Task.sleep(for: backoff)
            } catch {
                break
            }
            backoff = minDuration(backoff * 2, configuration.maxRestartBackoff)
        }
    }

    private struct DaemonRunOutcome {
        let exitStatus: Int32
        let emittedSnapshot: Bool
        let stderrSummary: String?
    }

    private func runSingleDaemonInstance(
        node: ResolvedNodeRuntime,
        runtimeDirectory: URL
    ) async -> DaemonRunOutcome {
        let hostScript = runtimeDirectory.appendingPathComponent("agentdeck-monitor-host.mjs").path
        var args: [String] = []
        if node.requiresNoWarningsFlag {
            args.append("--no-warnings")
        }
        args.append(contentsOf: [
            hostScript,
            "daemon",
            "--scan-interval-ms",
            String(configuration.scanIntervalMilliseconds),
            "--harnesses",
            configuration.watchedHarnesses.isEmpty
                ? "none"
                : configuration.watchedHarnesses.map(\.rawValue).joined(separator: ",")
        ])
        if let socketPath = configuration.socketPath {
            args.append(contentsOf: ["--socket", socketPath])
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: node.executablePath)
        proc.arguments = args
        proc.currentDirectoryURL = runtimeDirectory

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = configuration.homeDir
        env["PATH"] = node.mergedPathEnv
        env["NO_COLOR"] = "1"
        env["AGENT_MONITOR_DISABLED"] = nil
        if let socketPath = configuration.socketPath {
            env["AGENT_MONITOR_SOCKET"] = socketPath
        }
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let exitSemaphore = DispatchSemaphore(value: 0)
        final class LineAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var stdoutBuffer = Data()
            private var stderrBuffer = Data()
            private(set) var emittedSnapshot = false

            func appendStdout(_ chunk: Data, onLine: (String) -> Void) {
                var lines: [String] = []
                lock.withLock {
                    stdoutBuffer.append(chunk)
                    while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
                        let lineData = stdoutBuffer.subdata(in: 0..<newlineIndex)
                        stdoutBuffer.removeSubrange(0...newlineIndex)
                        if !lineData.isEmpty {
                            lines.append(String(decoding: lineData, as: UTF8.self))
                        }
                    }
                }
                for line in lines {
                    onLine(line)
                }
            }

            func markSnapshotEmitted() {
                lock.withLock { emittedSnapshot = true }
            }

            func appendStderr(_ chunk: Data) {
                lock.withLock {
                    if stderrBuffer.count < 4096 {
                        stderrBuffer.append(chunk.prefix(4096 - stderrBuffer.count))
                    }
                }
            }

            func snapshotState() -> (emitted: Bool, stderr: String?) {
                lock.withLock {
                    let text = String(decoding: stderrBuffer, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (emittedSnapshot, text.isEmpty ? nil : text)
                }
            }
        }

        let accumulator = LineAccumulator()
        let stdoutRead = stdoutPipe.fileHandleForReading
        let stderrRead = stderrPipe.fileHandleForReading
        let stdinWrite = stdinPipe.fileHandleForWriting

        stdoutRead.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            accumulator.appendStdout(chunk) { line in
                guard let self, !self.isStopped() else { return }
                if let snapshot = try? MonitorSnapshot.decodeNDJSONLine(line) {
                    if !accumulator.emittedSnapshot {
                        accumulator.markSnapshotEmitted()
                        self.yield(.connected)
                    }
                    self.yield(.snapshot(snapshot))
                }
            }
        }

        stderrRead.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            accumulator.appendStderr(chunk)
        }

        final class ResumeGate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Never>?

            init(_ continuation: CheckedContinuation<Void, Never>) {
                self.continuation = continuation
            }

            func resumeOnce() {
                let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                    defer { continuation = nil }
                    return continuation
                }
                cont?.resume()
            }
        }

        await withCheckedContinuation { (exitContinuation: CheckedContinuation<Void, Never>) in
            let gate = ResumeGate(exitContinuation)

            proc.terminationHandler = { _ in
                exitSemaphore.signal()
                gate.resumeOnce()
            }

            let attached = lock.withLock { () -> Bool in
                if stopped { return false }
                activeChild = ActiveChild(
                    process: proc,
                    stdinWrite: stdinWrite,
                    stdoutRead: stdoutRead,
                    stderrRead: stderrRead,
                    exitSemaphore: exitSemaphore
                )
                return true
            }

            guard attached else {
                stdoutRead.readabilityHandler = nil
                stderrRead.readabilityHandler = nil
                try? stdinWrite.close()
                gate.resumeOnce()
                return
            }

            do {
                try proc.run()
            } catch {
                accumulator.appendStderr(Data(error.localizedDescription.utf8))
                lock.withLock { activeChild = nil }
                stdoutRead.readabilityHandler = nil
                stderrRead.readabilityHandler = nil
                try? stdinWrite.close()
                exitSemaphore.signal()
                gate.resumeOnce()
            }
        }

        stdoutRead.readabilityHandler = nil
        stderrRead.readabilityHandler = nil
        // Drain any final buffered bytes written right before exit
        let trailingOut = (try? stdoutRead.readToEnd()) ?? Data()
        if !trailingOut.isEmpty {
            accumulator.appendStdout(trailingOut) { line in
                guard !self.isStopped() else { return }
                if let snapshot = try? MonitorSnapshot.decodeNDJSONLine(line) {
                    if !accumulator.emittedSnapshot {
                        accumulator.markSnapshotEmitted()
                        self.yield(.connected)
                    }
                    self.yield(.snapshot(snapshot))
                }
            }
        }
        let trailingErr = (try? stderrRead.readToEnd()) ?? Data()
        if !trailingErr.isEmpty {
            accumulator.appendStderr(trailingErr)
        }

        try? stdinWrite.close()
        try? stdoutRead.close()
        try? stderrRead.close()

        lock.withLock {
            if activeChild?.process === proc {
                activeChild = nil
            }
        }

        let state = accumulator.snapshotState()
        let status: Int32 = proc.isRunning ? -1 : proc.terminationStatus
        return DaemonRunOutcome(
            exitStatus: status,
            emittedSnapshot: state.emitted,
            stderrSummary: state.stderr
        )
    }

    private func minDuration(_ a: Duration, _ b: Duration) -> Duration {
        a < b ? a : b
    }
}
