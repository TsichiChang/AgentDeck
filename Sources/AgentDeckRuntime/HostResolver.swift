import AgentDeckDomain
import Foundation

public final class HostResolver: SessionHostResolving, @unchecked Sendable {
    private struct ProcessCacheKey: Hashable {
        let pid: Int
        let startedAt: String
    }

    private struct ProcessCacheEntry {
        let chain: ResolvedProcessChain
        var lastAccessedAt: Date
        var accessSequence: UInt64
    }

    struct ResolvedProcessChain {
        var routingEnv: [String: String]
        var ancestorBundleIDs: [String]
        var ancestorAppNames: [String]
    }

    private static let maxAncestryDepth = DarwinProcessAncestry.defaultMaxDepth
    public static let defaultMaxCachedProcesses = 256
    public static let defaultProcessCacheTTL: TimeInterval = 120.0
    public static let defaultCodexReadStateGraceInterval: TimeInterval = CodexDesktopReadStateProvider.defaultReadStateGraceInterval

    private static let cfBundleIdentifierEnvKey = "__CFBundleIdentifier"
    private static let termProgramEnvKey = "TERM_PROGRAM"
    private static let multiplexerClassificationOrder: [DeckHostKind] = [.tmux, .cmux, .wezterm, .kitty]
    /// Cursor MUST be evaluated before VS Code because Cursor sets `TERM_PROGRAM=vscode` and VS Code env markers.
    private static let editorClassificationOrder: [DeckHostKind] = [.cursor, .vscode, .zed]

    private let t3Host: T3HostAdapter
    private let codexOriginatorReader: CodexSQLiteOriginatorReader
    private let codexReadStateProvider: CodexDesktopReadStateProvider
    private let readStateProviders: [any HostReadStateProvider]
    private let processInspector: any ProcessInspecting
    private let workspaceHostProbe: any WorkspaceHostProbing
    private let nowProvider: @Sendable () -> Date
    private let maxCachedProcesses: Int
    private let processCacheTTL: TimeInterval
    private let lock = NSLock()
    private var processCache: [ProcessCacheKey: ProcessCacheEntry] = [:]
    private var cacheAccessCounter: UInt64 = 0
    private var lastResolvedT3Enabled = true

    public init(
        t3Host: T3HostAdapter = .noop(),
        codexOriginatorReader: CodexSQLiteOriginatorReader = .disabled,
        processInspector: any ProcessInspecting = NoopProcessInspector(),
        workspaceHostProbe: any WorkspaceHostProbing = NoopWorkspaceHostProbe(),
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        codexReadStateGraceInterval: TimeInterval = HostResolver.defaultCodexReadStateGraceInterval,
        additionalReadStateProviders: [any HostReadStateProvider] = [],
        maxCachedProcesses: Int = HostResolver.defaultMaxCachedProcesses,
        processCacheTTL: TimeInterval = HostResolver.defaultProcessCacheTTL
    ) {
        self.t3Host = t3Host
        self.codexOriginatorReader = codexOriginatorReader
        let codexProvider = CodexDesktopReadStateProvider(
            reader: codexOriginatorReader,
            nowProvider: nowProvider,
            graceInterval: codexReadStateGraceInterval
        )
        self.codexReadStateProvider = codexProvider
        self.readStateProviders = [t3Host, codexProvider] + additionalReadStateProviders
        self.processInspector = processInspector
        self.workspaceHostProbe = workspaceHostProbe
        self.nowProvider = nowProvider
        self.maxCachedProcesses = max(1, maxCachedProcesses)
        self.processCacheTTL = max(0, processCacheTTL)
    }

    var cachedProcessCount: Int {
        lock.withLock { processCache.count }
    }

    public var hasVisitChanges: Bool {
        let t3Enabled = lock.withLock { lastResolvedT3Enabled }
        return readStateProviders.contains { provider in
            provider.isMonitoringEnabled(t3Enabled: t3Enabled) && provider.hasVisitChanges
        }
    }

    public func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind> {
        Set(readStateProviders.compactMap { provider in
            provider.isMonitoringEnabled(t3Enabled: t3Enabled) ? provider.hostKind : nil
        })
    }

    public func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?) {
        if let systemProbe = workspaceHostProbe as? SystemWorkspaceHostProbe {
            systemProbe.onInventoryUpdated = handler
        }
    }

    public static func live(
        t3Host: T3HostAdapter? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Self {
        let inspector = SysctlProcessInspector()
        return Self(
            t3Host: t3Host ?? T3HostAdapter.live(homeDirectory: homeDirectory, environment: environment),
            codexOriginatorReader: CodexSQLiteOriginatorReader.standard(environment: environment, homeDirectory: homeDirectory),
            processInspector: inspector,
            workspaceHostProbe: SystemWorkspaceHostProbe(processInspector: inspector)
        )
    }

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        lock.withLock { lastResolvedT3Enabled = t3Enabled }
        let now = nowProvider()

        // Only process-backed sessions can be associated with a terminal or T3.
        // A Web service's parent terminal and working directory are not its UI (DSH isolation).
        let needsIdentity = t3Enabled && snapshot.sessions.contains { !$0.archived && $0.harness.usesProcessHost }
        let t3Catalog: T3IdentityCatalog = needsIdentity
            ? t3Host.identityCatalogWithGeneration().catalog
            : .empty

        var hostsBySessionID: [String: DeckHost] = [:]
        var persistentIDs: Set<String> = []
        var externalLinks: [String: String] = [:]
        var visits: [String: Date] = [:]
        var activeCacheKeys = Set<ProcessCacheKey>()

        var loadedCodexOriginators: [String: String]?
        var codexReadStateSession = codexReadStateProvider.beginResolutionSession()

        for aggregate in snapshot.sessions where !aggregate.archived {
            guard aggregate.harness.usesProcessHost else {
                hostsBySessionID[aggregate.sessionId] = .statusOnly(kind: .observer)
                continue
            }
            let candidateNativeIDs = Self.candidateNativeSessionIDs(for: aggregate)
            let primaryNativeID = candidateNativeIDs.first ?? aggregate.nativeSessionID
            let workspacePath = aggregate.preferredWorkspacePath

            // 1. Primary T3 read-only SQLite join (ONLY active non-archived, non-deleted T3 threads claim the session!)
            let t3Match = t3Enabled ? t3Catalog.match(harness: aggregate.harness, nativeSessionIDs: candidateNativeIDs) : nil
            if let match = t3Match, match.isActive {
                let host = DeckHost.t3(match.identity)
                hostsBySessionID[aggregate.sessionId] = host
                persistentIDs.insert(aggregate.sessionId)
                visits[aggregate.sessionId] = match.lastVisitedAt
                if let link = match.identity.deepLink {
                    externalLinks[aggregate.sessionId] = link
                }
                continue
            }
            let hasInactiveT3Match = (t3Match != nil && t3Match?.isActive == false)

            let processFingerprint = aggregate.activeProcessFingerprint
            let chain: ResolvedProcessChain? = processFingerprint.map { fp in
                let key = ProcessCacheKey(pid: fp.pid, startedAt: fp.startedAt)
                activeCacheKeys.insert(key)
                return resolveProcessChain(for: key, now: now)
            }

            let reader = codexOriginatorReader
            let desktopHost = aggregate.harness.hostMetadata.desktopHost
            let codexOriginator: String?
            if desktopHost == .codexDesktop {
                let originators = loadedCodexOriginators ?? {
                    let loaded = reader.originatorsSnapshot()
                    loadedCodexOriginators = loaded
                    return loaded
                }()
                codexOriginator = candidateNativeIDs.lazy.compactMap { id in
                    id.nonEmptyTrimmed.flatMap { originators[$0] }
                }.first
            } else {
                codexOriginator = nil
            }

            var resolvedHost = Self.classifyHost(
                desktopHost: desktopHost,
                primaryNativeID: primaryNativeID,
                workspacePath: workspacePath,
                chain: chain,
                codexOriginator: codexOriginator,
                hasInactiveT3Match: hasInactiveT3Match,
                t3Enabled: t3Enabled,
                t3EnvironmentId: t3Catalog.environmentId
            )

            // Fallback workspace/environment probe when `process == nil` (e.g. cold-scanned non-T3 `agy` sessions)
            if processFingerprint == nil,
               !resolvedHost.supportsJump,
               resolvedHost.kind == .unknownTerminal,
               let workspacePath,
               let fallbackHost = workspaceHostProbe.resolveHost(forWorkspacePath: workspacePath) {
                if case .t3 = fallbackHost, !t3Enabled {
                    resolvedHost = .statusOnly(
                        kind: .unknownTerminal,
                        terminalName: "T3 Code（未启用集成）",
                        bundleId: DeckHostKind.t3.bundleIdentifier
                    )
                } else {
                    resolvedHost = fallbackHost
                }
            }

            hostsBySessionID[aggregate.sessionId] = resolvedHost
            if let link = resolvedHost.deepLink {
                externalLinks[aggregate.sessionId] = link
            }

            if case .codexDesktop(let desktopNativeID, _) = resolvedHost,
               let visitedAt = codexReadStateProvider.resolveVisitTimestamp(
                   for: aggregate,
                   nativeThreadID: desktopNativeID,
                   session: &codexReadStateSession
               ) {
                visits[aggregate.sessionId] = visitedAt
            }
        }

        codexReadStateProvider.finishResolutionSession(codexReadStateSession)
        pruneCache(keeping: activeCacheKeys, now: now)

        return ResolvedSnapshotHosts(
            hostsBySessionID: hostsBySessionID,
            persistentHostSessionIDs: persistentIDs,
            externalLinksBySessionID: externalLinks,
            lastVisitedAtBySessionID: visits
        )
    }

    static func classifyProcessPIDForWorkspace(
        pid: Int,
        workspacePath: String,
        processInspector: any ProcessInspecting
    ) -> DeckHost {
        let chain = walkProcessChain(startingAtPID: pid, processInspector: processInspector)
        return classifyHost(
            desktopHost: nil,
            primaryNativeID: "",
            workspacePath: workspacePath,
            chain: chain,
            codexOriginator: nil,
            hasInactiveT3Match: false,
            t3Enabled: true,
            t3EnvironmentId: nil
        )
    }

    static func findOuterTerminalBundle(
        startingAtPID pid: Int,
        processInspector: any ProcessInspecting
    ) -> String? {
        let chain = walkProcessChain(startingAtPID: pid, processInspector: processInspector)
        return chain.ancestorBundleIDs.first { HostDescriptor.isKnownOuterTerminalBundle($0) }
    }

    private func resolveProcessChain(for key: ProcessCacheKey, now: Date) -> ResolvedProcessChain {
        if let cached: ResolvedProcessChain = lock.withLock({
            guard var entry = processCache[key] else { return nil }
            cacheAccessCounter &+= 1
            entry.lastAccessedAt = now
            entry.accessSequence = cacheAccessCounter
            processCache[key] = entry
            return entry.chain
        }) {
            return cached
        }
        let resolved = Self.walkProcessChain(startingAtPID: key.pid, processInspector: processInspector)
        lock.withLock {
            cacheAccessCounter &+= 1
            processCache[key] = ProcessCacheEntry(
                chain: resolved,
                lastAccessedAt: now,
                accessSequence: cacheAccessCounter
            )
        }
        return resolved
    }

    private static func walkProcessChain(
        startingAtPID startPID: Int,
        processInspector: any ProcessInspecting
    ) -> ResolvedProcessChain {
        var mergedEnv: [String: String] = [:]
        var bundles: [String] = []
        var seenBundles = Set<String>()
        var appNames: [String] = []
        var seenNames = Set<String>()

        DarwinProcessAncestry.walk(startingAt: startPID, maxDepth: maxAncestryDepth) { currentPID in
            guard let snap = processInspector.inspectProcess(pid: currentPID) else {
                return nil
            }
            for (k, v) in snap.routingEnv where mergedEnv[k] == nil {
                mergedEnv[k] = v
            }
            if let bundle = snap.bundleIdentifier, seenBundles.insert(bundle).inserted {
                bundles.append(bundle)
            }
            if let name = snap.localizedAppName, seenNames.insert(name).inserted {
                appNames.append(name)
            }
            return snap.ppid
        }

        return ResolvedProcessChain(
            routingEnv: mergedEnv,
            ancestorBundleIDs: bundles,
            ancestorAppNames: appNames
        )
    }

    private func pruneCache(keeping activeKeys: Set<ProcessCacheKey>, now: Date) {
        lock.withLock {
            if !processCache.isEmpty {
                processCache = processCache.filter { key, entry in
                    if activeKeys.contains(key) {
                        return true
                    }
                    guard processCacheTTL > 0 else { return false }
                    return now.timeIntervalSince(entry.lastAccessedAt) < processCacheTTL
                }
            }

            guard processCache.count > maxCachedProcesses else { return }
            let overflow = processCache.count - maxCachedProcesses
            let evictionOrder = processCache.sorted { lhs, rhs in
                let lhsActive = activeKeys.contains(lhs.key)
                let rhsActive = activeKeys.contains(rhs.key)
                if lhsActive != rhsActive {
                    return !lhsActive && rhsActive
                }
                return lhs.value.accessSequence < rhs.value.accessSequence
            }
            for (key, _) in evictionOrder.prefix(overflow) {
                processCache.removeValue(forKey: key)
            }
        }
    }

    private static func classifyHost(
        desktopHost: DeckHostKind?,
        primaryNativeID: String,
        workspacePath: String?,
        chain: ResolvedProcessChain?,
        codexOriginator: String?,
        hasInactiveT3Match: Bool,
        t3Enabled: Bool,
        t3EnvironmentId: String?
    ) -> DeckHost {
        let env = chain?.routingEnv ?? [:]
        let bundles = chain?.ancestorBundleIDs ?? []
        let appNames = chain?.ancestorAppNames ?? []
        let cfBundleEnv = env[cfBundleIdentifierEnvKey]?.nonEmptyTrimmed
        let termProgram = env[termProgramEnvKey]?.nonEmptyTrimmed

        // 2. T3 Code via live process ancestry (`com.t3tools.t3code*` / `T3 Code*.app`) or active Codex `originator == "T3 Code"`
        let t3Descriptor = DeckHostKind.t3.descriptor
        let hasLiveT3ProcessAncestry = t3Descriptor.matchesProcessAncestry(
            cfBundleEnv: cfBundleEnv,
            ancestorBundles: bundles,
            ancestorAppNames: appNames
        )
        let hasCodexT3Originator = t3Descriptor.matchesCodexOriginator(codexOriginator)
            && !hasInactiveT3Match
            && chain == nil

        if hasLiveT3ProcessAncestry || hasCodexT3Originator {
            if t3Enabled {
                return .t3(
                    T3ThreadIdentity(
                        threadId: nil,
                        workspaceRoot: workspacePath,
                        environmentId: t3EnvironmentId
                    )
                )
            }
            return .statusOnly(
                kind: .unknownTerminal,
                terminalName: "T3 Code（未启用集成）",
                bundleId: t3Descriptor.primaryBundleIdentifier
            )
        }

        // 3. Codex Desktop (primary bundle identifier or `state_5.sqlite` originator)
        if desktopHost == .codexDesktop {
            let codexDescriptor = DeckHostKind.codexDesktop.descriptor
            if codexDescriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || codexDescriptor.matchesCodexOriginator(codexOriginator) {
                return .codexDesktop(nativeSessionId: primaryNativeID, workspacePath: workspacePath)
            }
        }

        // 4-7. Multiplexers driven by `HostDescriptor.envMarkerKeys` (tmux -> cmux -> WezTerm -> kitty)
        if let multiplexerHost = classifyMultiplexer(
            env: env,
            cfBundleEnv: cfBundleEnv,
            bundles: bundles
        ) {
            return multiplexerHost
        }

        // 8-10. Editors driven by `HostDescriptor` metadata (strictly Cursor -> VS Code -> Zed)
        let statusOnlyMatch = classifyStatusOnlyTerminal(
            cfBundleEnv: cfBundleEnv,
            bundles: bundles,
            termProgram: termProgram
        )
        if let editorHost = classifyEditor(
            env: env,
            cfBundleEnv: cfBundleEnv,
            bundles: bundles,
            termProgram: termProgram,
            workspacePath: workspacePath,
            hasExplicitStatusOnlyTerminal: statusOnlyMatch != nil
        ) {
            return editorHost
        }

        // 11. Status-only terminals (zero AppleScript / zero UI element scripting per ADR-0002)
        if let statusOnlyMatch {
            return statusOnlyMatch
        }

        let fallbackName = chain?.ancestorAppNames.first ?? termProgram
        return .statusOnly(kind: .unknownTerminal, terminalName: fallbackName, bundleId: bundles.first ?? cfBundleEnv)
    }

    private static func classifyMultiplexer(
        env: [String: String],
        cfBundleEnv: String?,
        bundles: [String]
    ) -> DeckHost? {
        for kind in multiplexerClassificationOrder {
            let descriptor = kind.descriptor
            switch kind {
            case .tmux:
                if let paneId = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_PANE") }) {
                    let socketPath = descriptor.envMarkerValue(in: env, keyMatching: { !$0.contains("_") })?
                        .split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                        .first
                        .flatMap { String($0).nonEmptyTrimmed }
                    let outerBundle = bundles.first { HostDescriptor.isKnownOuterTerminalBundle($0) }
                        ?? cfBundleEnv.flatMap { HostDescriptor.isKnownOuterTerminalBundle($0) ? $0 : nil }
                    return .tmux(paneId: paneId, socketPath: socketPath, outerAppBundleId: outerBundle)
                }

            case .cmux:
                if let workspaceId = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_WORKSPACE_ID") }) {
                    let paneId = descriptor.envMarkerValue(in: env, keyMatching: {
                        $0.hasSuffix("_PANE_ID") || $0.hasSuffix("_SURFACE_ID")
                    })
                    let socketPath = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_SOCKET_PATH") })
                    return .cmux(workspaceId: workspaceId, paneId: paneId, socketPath: socketPath)
                }

            case .wezterm:
                if let paneId = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_PANE") }) {
                    let unixSocket = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_UNIX_SOCKET") })
                    return .wezterm(paneId: paneId, unixSocket: unixSocket)
                }

            case .kitty:
                if let windowId = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_WINDOW_ID") }) {
                    let listenOn = descriptor.envMarkerValue(in: env, keyMatching: { $0.hasSuffix("_LISTEN_ON") })
                    return .kitty(windowId: windowId, listenOn: listenOn)
                }

            default:
                continue
            }
        }
        return nil
    }

    private static func classifyEditor(
        env: [String: String],
        cfBundleEnv: String?,
        bundles: [String],
        termProgram: String?,
        workspacePath: String?,
        hasExplicitStatusOnlyTerminal: Bool
    ) -> DeckHost? {
        for kind in editorClassificationOrder {
            let descriptor = kind.descriptor
            let matchedByAncestryOrTerm = descriptor.matchesProcessAncestry(
                cfBundleEnv: cfBundleEnv,
                ancestorBundles: bundles
            ) || descriptor.matchesTermProgram(termProgram)
            let allowEnvFallback = (kind != .vscode) || !hasExplicitStatusOnlyTerminal
            if matchedByAncestryOrTerm || (allowEnvFallback && descriptor.matchesEditorEnvMarker(in: env)) {
                switch kind {
                case .cursor: return .cursor(workspacePath: workspacePath)
                case .vscode: return .vscode(workspacePath: workspacePath)
                case .zed: return .zed(workspacePath: workspacePath)
                default: break
                }
            }
        }
        return nil
    }

    private static func classifyStatusOnlyTerminal(
        cfBundleEnv: String?,
        bundles: [String],
        termProgram: String?
    ) -> DeckHost? {
        for descriptor in HostDescriptor.statusOnlyTerminalDescriptors {
            if descriptor.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || descriptor.matchesTermProgram(termProgram) {
                return .statusOnly(
                    kind: descriptor.kind,
                    terminalName: descriptor.displayName,
                    bundleId: descriptor.primaryBundleIdentifier
                )
            }
        }
        for terminal in HostDescriptor.additionalOuterTerminals {
            if terminal.matchesProcessAncestry(cfBundleEnv: cfBundleEnv, ancestorBundles: bundles)
                || terminal.matchesTermProgram(termProgram) {
                return .statusOnly(
                    kind: terminal.hostKind,
                    terminalName: terminal.displayName,
                    bundleId: terminal.bundleIdentifier
                )
            }
        }
        return nil
    }

    static func candidateNativeSessionIDs(for aggregate: MonitorSessionAggregate) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String) {
            let extracted = MonitorSessionProjector.extractNativeSessionID(from: raw, harness: aggregate.harness)
            if !extracted.isEmpty, seen.insert(extracted).inserted {
                ids.append(extracted)
            }
        }

        if let rootID = aggregate.rootInstanceId {
            appendCandidate(rootID)
        }
        appendCandidate(aggregate.sessionId)
        for inst in aggregate.instances {
            appendCandidate(inst.instanceId)
            appendCandidate(inst.sessionId)
        }
        return ids
    }
}

private extension HostDescriptor {
    func envMarkerValue(in env: [String: String], keyMatching predicate: (String) -> Bool) -> String? {
        for key in envMarkerKeys where predicate(key) {
            if let value = env[key]?.nonEmptyTrimmed {
                return value
            }
        }
        return nil
    }

    func matchesEditorEnvMarker(in env: [String: String]) -> Bool {
        envMarkerKeys.contains { key in
            guard let value = env[key]?.nonEmptyTrimmed else { return false }
            if kind == .zed {
                return value.lowercased() == "true"
            }
            return true
        }
    }
}
