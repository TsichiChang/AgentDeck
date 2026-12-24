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
        "src/harnesses.json",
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
        try syncIfNeededTrackingFiles().result
    }

    func syncIfNeededTrackingFiles() throws -> (result: SyncResult, trackedFiles: Set<String>) {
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

        let (stamp, files) = try runtimeManifest(in: sourceDirectory)
        if isDestinationUpToDate(expectedStamp: stamp, files: files) {
            return (SyncResult(runtimeDirectory: destinationDirectory, didCopyFiles: false, stamp: stamp), files)
        }

        let parentDir = destinationDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let stagingDir = parentDir.appendingPathComponent("agent-monitor.staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try fm.copyItem(at: sourceDirectory, to: stagingDir)
        let entryPoints = files.filter { $0.hasPrefix("agentdeck-") && $0.hasSuffix(".mjs") }
        for execRel in entryPoints.union(["bin/agent-monitor.js", "runtime/bin/node"]) {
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

        return (SyncResult(runtimeDirectory: destinationDirectory, didCopyFiles: true, stamp: stamp), files)
    }

    func isDestinationUpToDate(expectedStamp: String, files: Set<String>) -> Bool {
        let fm = FileManager.default
        let stampURL = destinationDirectory.appendingPathComponent(Self.stampFilename)
        guard let rawStamp = try? String(contentsOf: stampURL, encoding: .utf8),
              rawStamp.trimmingCharacters(in: .whitespacesAndNewlines) == expectedStamp else {
            return false
        }
        // Reuse the exact set hashed at the source, including nested scanners.
        // A matching stamp alone cannot tell us if an installed file disappeared.
        for rel in files {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: destinationDirectory.appendingPathComponent(rel).path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return false }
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

    private func runtimeManifest(in directory: URL) throws -> (stamp: String, files: Set<String>) {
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

        let stamp = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (stamp, relativeFiles)
    }
}

/// Single owner of the embedded `agent-monitor` installation for an app or test
/// instance. Lazily syncs the runtime bundle, resolves Node.js, and loads
/// `src/harnesses.json` once per instance (re-syncing automatically if runtime
/// files disappear or `forceResync` is requested), then vends both the
/// supervised monitoring daemon and the setup RPC service.
public final class AgentMonitorRuntime: @unchecked Sendable {
    public typealias NodeResolver = @Sendable (URL, URL, String, Bool) -> ResolvedNodeRuntime?

    public struct Configuration: Sendable {
        public var runtimeSync: AgentMonitorRuntimeSync
        public var homeDir: String
        public var nodeOverride: ResolvedNodeRuntime?
        public var probeLoginShellPath: Bool

        public init(
            runtimeSync: AgentMonitorRuntimeSync = .init(),
            homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
            nodeOverride: ResolvedNodeRuntime? = nil,
            probeLoginShellPath: Bool = true
        ) {
            self.runtimeSync = runtimeSync
            self.homeDir = homeDir
            self.nodeOverride = nodeOverride
            self.probeLoginShellPath = probeLoginShellPath
        }
    }

    public struct Prepared: Equatable, Sendable {
        public let runtimeDirectory: URL
        public let stamp: String
        public let didCopyFiles: Bool
        public let node: ResolvedNodeRuntime
        public let harnessCatalog: HarnessCatalog

        public init(
            runtimeDirectory: URL,
            stamp: String,
            didCopyFiles: Bool,
            node: ResolvedNodeRuntime,
            harnessCatalog: HarnessCatalog
        ) {
            self.runtimeDirectory = runtimeDirectory
            self.stamp = stamp
            self.didCopyFiles = didCopyFiles
            self.node = node
            self.harnessCatalog = harnessCatalog
        }
    }

    public struct MonitorOptions: Sendable {
        public var socketPath: String?
        public var watchedHarnesses: [DeckHarness]?
        public var scanIntervalMilliseconds: Int
        public var initialRestartBackoff: Duration
        public var maxRestartBackoff: Duration
        public var enableT3AcpScan: Bool

        public init(
            socketPath: String? = nil,
            watchedHarnesses: [DeckHarness]? = nil,
            scanIntervalMilliseconds: Int = 5000,
            initialRestartBackoff: Duration = .milliseconds(500),
            maxRestartBackoff: Duration = .seconds(5),
            enableT3AcpScan: Bool = true
        ) {
            self.socketPath = socketPath
            self.watchedHarnesses = watchedHarnesses
            self.scanIntervalMilliseconds = scanIntervalMilliseconds
            self.initialRestartBackoff = initialRestartBackoff
            self.maxRestartBackoff = maxRestartBackoff
            self.enableT3AcpScan = enableT3AcpScan
        }
    }

    public struct SetupOptions: Sendable {
        public var isolateEnvironment: Bool
        public var pathEnvOverride: String?

        public init(
            isolateEnvironment: Bool = false,
            pathEnvOverride: String? = nil
        ) {
            self.isolateEnvironment = isolateEnvironment
            self.pathEnvOverride = pathEnvOverride
        }
    }

    private struct CachedPrepared {
        let prepared: Prepared
        let trackedFiles: Set<String>
    }

    public let configuration: Configuration
    private let nodeResolver: NodeResolver
    private let lock = NSLock()
    private var cached: CachedPrepared?
    private var fallbackCatalog: HarnessCatalog?

    public init(
        configuration: Configuration = .init(),
        nodeResolver: @escaping NodeResolver = { runtimeDir, bundledDir, homeDir, probeLoginShellPath in
            NodeRuntimeResolver.resolve(
                runtimeDirectory: runtimeDir,
                bundledRuntimeDirectory: bundledDir,
                homeDir: homeDir,
                probeLoginShellPath: probeLoginShellPath
            )
        }
    ) {
        self.configuration = configuration
        self.nodeResolver = nodeResolver
    }

    /// Returns the runtime's loaded harness catalog without triggering a full
    /// sync or shell probe. Once `prepare()` completes, reflects the synced
    /// runtime directory's `src/harnesses.json`.
    public var harnessCatalog: HarnessCatalog {
        lock.withLock {
            if let preparedCatalog = cached?.prepared.harnessCatalog {
                return preparedCatalog
            }
            if let fallbackCatalog {
                return fallbackCatalog
            }
            let loaded = HarnessCatalog.load(fromRuntimeDirectory: configuration.runtimeSync.sourceDirectory)
            fallbackCatalog = loaded
            return loaded
        }
    }

    /// Lazily prepares and caches `(runtimeDirectory, node, harnessCatalog)`
    /// once per instance under an instance-scoped lock. If any tracked runtime
    /// file or resolved Node binary disappears on disk, automatically re-syncs
    /// and re-resolves. Failures are never cached so retry attempts recover.
    public func prepare(forceResync: Bool = false) throws -> Prepared {
        try lock.withLock {
            if !forceResync, let state = cached, isCachedStateIntact(state) {
                return Prepared(
                    runtimeDirectory: state.prepared.runtimeDirectory,
                    stamp: state.prepared.stamp,
                    didCopyFiles: false,
                    node: state.prepared.node,
                    harnessCatalog: state.prepared.harnessCatalog
                )
            }

            let sync = try configuration.runtimeSync.syncIfNeededTrackingFiles()
            let resolvedNode = configuration.nodeOverride ?? nodeResolver(
                sync.result.runtimeDirectory,
                configuration.runtimeSync.sourceDirectory,
                configuration.homeDir,
                configuration.probeLoginShellPath
            )
            guard let node = resolvedNode else {
                throw AgentMonitorRuntimeError(
                    message: "未检测到 Node.js (>= 22.5 / 推荐 24+)，无法启动内置 agent-monitor 观测服务。"
                )
            }

            let catalog = HarnessCatalog.load(fromRuntimeDirectory: sync.result.runtimeDirectory)
            let prepared = Prepared(
                runtimeDirectory: sync.result.runtimeDirectory,
                stamp: sync.result.stamp,
                didCopyFiles: sync.result.didCopyFiles,
                node: node,
                harnessCatalog: catalog
            )
            cached = CachedPrepared(prepared: prepared, trackedFiles: sync.trackedFiles)
            fallbackCatalog = catalog
            return prepared
        }
    }

    public func makeMonitorService(options: MonitorOptions = .init()) -> SupervisedAgentMonitorService {
        SupervisedAgentMonitorService(runtime: self, options: options)
    }

    public func makeSetupService(options: SetupOptions = .init()) -> AgentMonitorSetupService {
        AgentMonitorSetupService(runtime: self, options: options)
    }

    private func isCachedStateIntact(_ state: CachedPrepared) -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: state.prepared.node.executablePath) else {
            return false
        }
        return configuration.runtimeSync.isDestinationUpToDate(
            expectedStamp: state.prepared.stamp,
            files: state.trackedFiles
        )
    }
}

public final class SupervisedAgentMonitorService: AgentMonitorStreaming, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var runtimeSync: AgentMonitorRuntimeSync
        public var homeDir: String
        public var socketPath: String?
        public var watchedHarnesses: [DeckHarness]?
        public var scanIntervalMilliseconds: Int
        public var initialRestartBackoff: Duration
        public var maxRestartBackoff: Duration
        public var nodeOverride: ResolvedNodeRuntime?
        public var probeLoginShellPath: Bool
        public var enableT3AcpScan: Bool

        public init(
            runtimeSync: AgentMonitorRuntimeSync = .init(),
            homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
            socketPath: String? = nil,
            watchedHarnesses: [DeckHarness]? = nil,
            scanIntervalMilliseconds: Int = 5000,
            initialRestartBackoff: Duration = .milliseconds(500),
            maxRestartBackoff: Duration = .seconds(5),
            nodeOverride: ResolvedNodeRuntime? = nil,
            probeLoginShellPath: Bool = true,
            enableT3AcpScan: Bool = true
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
            self.enableT3AcpScan = enableT3AcpScan
        }
    }

    private let runtime: AgentMonitorRuntime
    private let lock = NSLock()
    private var options: AgentMonitorRuntime.MonitorOptions
    private var subscription: MonitorSubscription?

    public init(runtime: AgentMonitorRuntime, options: AgentMonitorRuntime.MonitorOptions = .init()) {
        self.runtime = runtime
        self.options = options
    }

    public convenience init(configuration: Configuration = .init()) {
        let runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: configuration.runtimeSync,
                homeDir: configuration.homeDir,
                nodeOverride: configuration.nodeOverride,
                probeLoginShellPath: configuration.probeLoginShellPath
            )
        )
        let options = AgentMonitorRuntime.MonitorOptions(
            socketPath: configuration.socketPath,
            watchedHarnesses: configuration.watchedHarnesses,
            scanIntervalMilliseconds: configuration.scanIntervalMilliseconds,
            initialRestartBackoff: configuration.initialRestartBackoff,
            maxRestartBackoff: configuration.maxRestartBackoff,
            enableT3AcpScan: configuration.enableT3AcpScan
        )
        self.init(runtime: runtime, options: options)
    }

    deinit { stop() }

    public func setT3AcpScanEnabled(_ enabled: Bool) {
        lock.withLock { options.enableT3AcpScan = enabled }
    }

    public func currentChildPID() -> Int32? {
        lock.withLock { subscription }?.currentChildPID
    }

    public func events() -> AsyncStream<AgentMonitorStreamEvent> {
        let (stream, output) = AsyncStream<AgentMonitorStreamEvent>.makeStream()
        let currentOptions = lock.withLock { options }
        let next = MonitorSubscription(runtime: runtime, options: currentOptions, output: output)
        let previous = lock.withLock {
            defer { subscription = next }
            return subscription
        }
        previous?.stop(timeoutMilliseconds: 250)
        next.start()
        return stream
    }

    public func stop() {
        stopSynchronously(timeoutMilliseconds: 250)
    }

    public func stopSynchronously(timeoutMilliseconds: Int = 400) {
        let previous = lock.withLock {
            defer { subscription = nil }
            return subscription
        }
        previous?.stop(timeoutMilliseconds: timeoutMilliseconds)
    }
}

/// Each subscription owns its continuation and its children. A late callback
/// can only finish or publish into the subscription that created it.
private final class MonitorSubscription: @unchecked Sendable {
    private let runtime: AgentMonitorRuntime
    private let options: AgentMonitorRuntime.MonitorOptions
    private let output: AsyncStream<AgentMonitorStreamEvent>.Continuation
    private let lock = NSLock()
    private var stopped = false
    private var task: Task<Void, Never>?
    private var child: MonitorDaemon?

    init(
        runtime: AgentMonitorRuntime,
        options: AgentMonitorRuntime.MonitorOptions,
        output: AsyncStream<AgentMonitorStreamEvent>.Continuation
    ) {
        self.runtime = runtime
        self.options = options
        self.output = output
    }

    var currentChildPID: Int32? { lock.withLock { child?.pid } }

    func start() {
        output.onTermination = { [weak self] _ in self?.stop(timeoutMilliseconds: 250) }
        lock.withLock {
            guard !stopped else { return }
            task = Task.detached(priority: .utility) { [self] in
                await supervise()
                output.finish()
            }
        }
    }

    func stop(timeoutMilliseconds: Int) {
        let active: (Task<Void, Never>?, MonitorDaemon?)? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            defer { task = nil; child = nil }
            return (task, child)
        }
        guard let (task, child) = active else { return }
        task?.cancel()
        output.finish()
        child?.stop(timeoutMilliseconds: timeoutMilliseconds)
    }

    private func supervise() async {
        guard !Task.isCancelled else { return }
        let prepared: AgentMonitorRuntime.Prepared
        do {
            prepared = try runtime.prepare()
        } catch {
            output.yield(.disconnected(reason: error.localizedDescription))
            return
        }
        guard !Task.isCancelled else { return }

        var currentPrepared = prepared
        var backoff = options.initialRestartBackoff
        while !Task.isCancelled {
            let daemon = MonitorDaemon(
                homeDir: runtime.configuration.homeDir,
                options: options,
                node: currentPrepared.node,
                runtimeDirectory: currentPrepared.runtimeDirectory,
                output: output
            )
            let reason: String
            do {
                // Stop cannot observe a Process before run() has succeeded.
                let launched = try lock.withLock {
                    guard !stopped else { return false }
                    try daemon.start()
                    child = daemon
                    return true
                }
                guard launched else { return }
                let result = await daemon.waitForExit()
                lock.withLock { child = nil }
                if result.emittedSnapshot { backoff = options.initialRestartBackoff }
                reason = result.reason
            } catch {
                reason = "无法启动 agent-monitor 观测进程，正在自动重试。\(error.localizedDescription)"
            }
            guard !Task.isCancelled else { return }
            output.yield(.disconnected(reason: reason))
            do { try await Task.sleep(for: backoff) } catch { return }
            backoff = min(backoff * 2, options.maxRestartBackoff)
            if let refreshed = try? runtime.prepare() {
                currentPrepared = refreshed
            }
        }
    }
}
