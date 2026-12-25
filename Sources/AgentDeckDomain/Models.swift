import CryptoKit
import Foundation

public struct DeckProject: Codable, Identifiable, Hashable, Sendable {
    package static func normalizePath(_ raw: String) -> String {
        PathNormalizer.normalize(raw)
    }

    /// Stable RFC 4122-shaped deterministic UUID for non-UUID SQLite `project_id` or workspace paths.
    package static func stableProjectID(rawID: String?, normalizedPath: String) -> UUID {
        if let rawID, let parsed = UUID(uuidString: rawID) {
            return parsed
        }
        let seed = rawID.flatMap { $0.isEmpty ? nil : $0 } ?? normalizedPath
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

    package static let unspecifiedPath = "未指定工作区"
    public var id: UUID = UUID()
    public var path: String
    public var name: String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }

    package var workspaceName: String? { path == Self.unspecifiedPath ? nil : name }

    public init(id: UUID = UUID(), path: String) {
        self.id = id
        self.path = path
    }
}

/// Normalize configured roots once for the whole monitor snapshot. Walk up
/// path components so "/app2" cannot match "/app" and the closest root wins.
struct DeckProjectIndex {
    private let projects: [String: DeckProject]

    init(_ projects: [DeckProject]) {
        self.projects = Dictionary(
            projects.map { (DeckProject.normalizePath($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func resolve(_ workspacePath: String?) -> DeckProject {
        guard let raw = workspacePath?.nonEmptyTrimmed else {
            let fallbackPath = DeckProject.unspecifiedPath
            return DeckProject(
                id: DeckProject.stableProjectID(rawID: "unspecified-workspace", normalizedPath: fallbackPath),
                path: fallbackPath
            )
        }
        let normalized = DeckProject.normalizePath(raw)
        var candidate = normalized
        while true {
            if let project = projects[candidate] { return project }
            guard let slash = candidate.lastIndex(of: "/"), slash != candidate.startIndex else { break }
            candidate.removeSubrange(slash...)
        }
        return DeckProject(
            id: DeckProject.stableProjectID(rawID: nil, normalizedPath: normalized),
            path: normalized
        )
    }
}

public enum DeckState: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case idle = "idle"
    case working = "working"
    case waitingInput = "waiting_input"
    case finished = "finished"
    case error = "error"
    case stale = "stale"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .idle: "空闲"
        case .working: "工作中"
        case .waitingInput: "等待输入"
        case .finished: "已完成"
        case .error: "异常"
        case .stale: "状态未知"
        }
    }

    public var hex: String {
        switch self {
        case .idle: "E0E3E8"
        case .working: "58A7FF"
        case .waitingInput: "FFBF58"
        case .finished: "68D99A"
        case .error: "FF6E78"
        case .stale: "9BA2AD"
        }
    }

    public var priority: Int {
        switch self {
        case .waitingInput: 0
        case .error: 1
        case .working: 2
        case .finished: 3
        case .stale: 4
        case .idle: 5
        }
    }

    public static func migrateLegacyKey(_ raw: String) -> DeckState? {
        if let canonical = DeckState(rawValue: raw) {
            return canonical
        }
        switch raw {
        case "running": return .working
        case "waiting": return .waitingInput
        case "done": return .finished
        case "unknown": return .stale
        default: return nil
        }
    }
}

public struct SessionStateWatermark: Codable, Equatable, Hashable, Sendable {
    public let state: DeckState
    public let stateSince: String
    public let turnGeneration: Int

    public init(state: DeckState, stateSince: String, turnGeneration: Int) {
        self.state = state
        self.stateSince = stateSince
        self.turnGeneration = turnGeneration
    }

    func matchesAcknowledgement(_ saved: Self?) -> Bool {
        guard let saved, state == saved.state, stateSince == saved.stateSince else { return false }
        // A fresh monitor replays disk snapshots before it has observed any turn.started events.
        return turnGeneration == saved.turnGeneration || turnGeneration == 0
    }
}

public struct DeckSession: Identifiable, Hashable, Sendable {
    public var sessionId: String
    public var id: String { sessionId }
    public var nativeSessionId: String
    public var harness: DeckHarness
    public var state: DeckState
    public var lifecycle: MonitorLifecycle
    public var isAlive: Bool { lifecycle == .alive }
    public var isStale: Bool { state == .stale }
    public static func isTerminalExitReason(_ reason: String) -> Bool {
        reason == "exited" || reason == "cancelled"
    }
    public var isTerminalExitReason: Bool { Self.isTerminalExitReason(reason) }
    public var reason: String
    public var title: String
    public var summary: String?
    public var cwd: String?
    public var workspaceRoot: String?
    public var workspacePath: String? { workspaceRoot ?? cwd }
    public var project: DeckProject
    public var model: String?
    public var harnessVersion: String?
    public var updatedAt: String
    public var stateSince: String
    public var turnGeneration: Int
    public var rootInstanceId: String?
    public var groupId: String?
    public var hasDegradedNodes: Bool
    public var countsByState: MonitorStateCounts
    public var attentionInstances: [String]
    public var pendingBlockers: [MonitorPendingBlocker]
    public var process: MonitorProcessFingerprint?
    public var instances: [MonitorInstanceState]
    public var host: DeckHost
    public var hasPersistentHostEntry: Bool
    public var hasUnseenError: Bool
    public var hasUnseenFinished: Bool
    public var externalLink: String?

    public var watermark: SessionStateWatermark {
        SessionStateWatermark(state: state, stateSince: stateSince, turnGeneration: turnGeneration)
    }

    /// Canonical attention-aware state accounting for acknowledgement watermarks (`hasUnseenError` / `hasUnseenFinished`).
    public var effectiveAttentionState: DeckState {
        if isStale { return .stale }
        switch state {
        case .waitingInput:
            return .waitingInput
        case .error:
            return hasUnseenError ? .error : .idle
        case .finished:
            return hasUnseenFinished ? .finished : .idle
        case .working:
            return .working
        case .idle:
            return .idle
        case .stale:
            return .stale
        }
    }

    /// Returns `true` when this Session belongs in the `Attention Queue` (`waiting_input`, unseen `error`, or unseen `finished`).
    public var requiresAttention: Bool {
        guard !isStale else { return false }
        switch effectiveAttentionState {
        case .waitingInput, .error, .finished:
            return true
        case .working, .idle, .stale:
            return false
        }
    }

    /// Compares two RFC 3339 / ISO-8601 timestamps newest-first using parsed `Date` instants so mixed timezone offsets sort chronologically.
    public static func compareTimestampsDescending(_ lhsRaw: String, _ rhsRaw: String) -> ComparisonResult {
        RFC3339DateParser.compareDescending(lhsRaw, rhsRaw)
    }

    public static func compareUpdatedAtDescending(_ lhs: DeckSession, _ rhs: DeckSession) -> ComparisonResult {
        compareTimestampsDescending(lhs.updatedAt, rhs.updatedAt)
    }

    public init(
        sessionId: String,
        nativeSessionId: String? = nil,
        harness: DeckHarness? = nil,
        state: DeckState,
        lifecycle: MonitorLifecycle = .alive,
        reason: String = "unknown",
        title: String? = nil,
        summary: String? = nil,
        cwd: String? = nil,
        workspaceRoot: String? = nil,
        project: DeckProject? = nil,
        model: String? = nil,
        harnessVersion: String? = nil,
        updatedAt: String = "2026-12-21T00:00:00.000Z",
        stateSince: String? = nil,
        turnGeneration: Int = 1,
        rootInstanceId: String? = nil,
        groupId: String? = nil,
        hasDegradedNodes: Bool = false,
        countsByState: MonitorStateCounts = .zero,
        attentionInstances: [String] = [],
        pendingBlockers: [MonitorPendingBlocker] = [],
        process: MonitorProcessFingerprint? = nil,
        instances: [MonitorInstanceState] = [],
        host: DeckHost = .statusOnly(kind: .unknownTerminal),
        hasPersistentHostEntry: Bool = false,
        hasUnseenError: Bool? = nil,
        hasUnseenFinished: Bool? = nil,
        externalLink: String? = nil
    ) {
        let harness = harness ?? DeckHarness(rawValue: String(sessionId.prefix { $0 != ":" })) ?? DeckHarness(rawValue: "unknown")!
        let resolvedNative = nativeSessionId
            ?? MonitorSessionProjector.extractNativeSessionID(from: rootInstanceId ?? sessionId, harness: harness)
        let resolvedWorkspace = workspaceRoot?.nonEmptyTrimmed ?? cwd?.nonEmptyTrimmed
        let resolvedProject = project ?? Self.resolveProject(workspacePath: resolvedWorkspace, projects: [])
        let resolvedSince = stateSince ?? updatedAt
        self.sessionId = sessionId
        self.nativeSessionId = resolvedNative
        self.harness = harness
        self.state = state
        self.lifecycle = lifecycle
        self.reason = reason
        self.title = Self.resolveTitle(host: host, title: title, project: resolvedProject, nativeID: resolvedNative)
        self.summary = summary
        self.cwd = cwd?.nonEmptyTrimmed
        self.workspaceRoot = workspaceRoot?.nonEmptyTrimmed
        self.project = resolvedProject
        self.model = model?.nonEmptyTrimmed
        self.harnessVersion = harnessVersion?.nonEmptyTrimmed
        self.updatedAt = updatedAt
        self.stateSince = resolvedSince
        self.turnGeneration = turnGeneration
        self.rootInstanceId = rootInstanceId
        self.groupId = groupId
        self.hasDegradedNodes = hasDegradedNodes
        self.countsByState = countsByState
        self.attentionInstances = attentionInstances
        self.pendingBlockers = pendingBlockers
        self.process = process
        self.instances = instances
        self.host = host
        self.hasPersistentHostEntry = hasPersistentHostEntry
        let terminalExit = Self.isTerminalExitReason(reason)
        self.hasUnseenError = hasUnseenError ?? (state == .error)
        self.hasUnseenFinished = hasUnseenFinished ?? (state == .finished && !terminalExit)
        self.externalLink = externalLink ?? host.deepLink
    }

    init(
        projectedSessionId: String,
        nativeSessionId: String,
        harness: DeckHarness,
        state: DeckState,
        lifecycle: MonitorLifecycle,
        reason: String,
        title: String,
        summary: String?,
        cwd: String?,
        workspaceRoot: String?,
        project: DeckProject,
        model: String?,
        harnessVersion: String?,
        updatedAt: String,
        stateSince: String,
        turnGeneration: Int,
        rootInstanceId: String?,
        groupId: String?,
        hasDegradedNodes: Bool,
        countsByState: MonitorStateCounts,
        attentionInstances: [String],
        pendingBlockers: [MonitorPendingBlocker],
        process: MonitorProcessFingerprint?,
        instances: [MonitorInstanceState],
        host: DeckHost,
        hasPersistentHostEntry: Bool,
        hasUnseenError: Bool,
        hasUnseenFinished: Bool,
        externalLink: String?
    ) {
        self.sessionId = projectedSessionId
        self.nativeSessionId = nativeSessionId
        self.harness = harness
        self.state = state
        self.lifecycle = lifecycle
        self.reason = reason
        self.title = title
        self.summary = summary
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.project = project
        self.model = model
        self.harnessVersion = harnessVersion
        self.updatedAt = updatedAt
        self.stateSince = stateSince
        self.turnGeneration = turnGeneration
        self.rootInstanceId = rootInstanceId
        self.groupId = groupId
        self.hasDegradedNodes = hasDegradedNodes
        self.countsByState = countsByState
        self.attentionInstances = attentionInstances
        self.pendingBlockers = pendingBlockers
        self.process = process
        self.instances = instances
        self.host = host
        self.hasPersistentHostEntry = hasPersistentHostEntry
        self.hasUnseenError = hasUnseenError
        self.hasUnseenFinished = hasUnseenFinished
        self.externalLink = externalLink
    }

    static func resolveTitle(host: DeckHost, title: String?, project: DeckProject, nativeID: String) -> String {
        if let title = host.sessionTitle ?? title?.nonEmptyTrimmed { return title }
        let workspace = project.workspaceName ?? "未命名会话"
        // Read-only plugins may omit titles and prompts for several sessions in one directory.
        return host.kind == .observer ? "\(workspace) · \(nativeID.suffix(8))" : workspace
    }

    public static func resolveProject(workspacePath: String?, projects: [DeckProject]) -> DeckProject {
        DeckProjectIndex(projects).resolve(workspacePath)
    }

    public static func parseISO8601(_ raw: String?) -> Date? {
        RFC3339DateParser.parse(raw)
    }
}

public enum DeckInput: Equatable, Sendable {
    case command(Int), refresh
}

public struct ActionIntent: Identifiable, Sendable {
    public enum Target: Sendable {
        case existing(sessionID: String, title: String, project: DeckProject)
        case new(project: DeckProject)
    }
    public let id = UUID()
    public let hostKind: DeckHostKind
    public let target: Target
    public let prompt: String

    public init(hostKind: DeckHostKind = .t3, target: Target, prompt: String) {
        self.hostKind = hostKind
        self.target = target
        self.prompt = prompt
    }

    public var title: String {
        switch target {
        case let .existing(_, title, _): "发送给：\(title)"
        case let .new(project): "新建会话：\(project.name)"
        }
    }
}
