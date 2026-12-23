import Foundation

public enum DeckHarness: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case claude
    case codex
    case agy
    case pi

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .agy: "Antigravity"
        case .pi: "Pi"
        }
    }

    public var shortLabel: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "AGY"
        case .pi: "Pi"
        }
    }
}

public typealias CanonicalSessionState = DeckState

public enum MonitorLifecycle: String, Codable, Hashable, Sendable {
    case alive
    case ended
}

public struct MonitorStateCounts: Codable, Equatable, Hashable, Sendable {
    public var idle: Int
    public var working: Int
    public var waitingInput: Int
    public var finished: Int
    public var error: Int
    public var stale: Int

    public static let zero = MonitorStateCounts(idle: 0, working: 0, waitingInput: 0, finished: 0, error: 0, stale: 0)

    public init(idle: Int = 0, working: Int = 0, waitingInput: Int = 0, finished: Int = 0, error: Int = 0, stale: Int = 0) {
        self.idle = idle
        self.working = working
        self.waitingInput = waitingInput
        self.finished = finished
        self.error = error
        self.stale = stale
    }

    enum CodingKeys: String, CodingKey {
        case idle
        case working
        case waitingInput = "waiting_input"
        case finished
        case error
        case stale
    }
}

public struct MonitorPendingBlocker: Codable, Equatable, Hashable, Sendable {
    public var blockerId: String?
    public var kind: String
    public var summary: String?
    public var toolName: String?
    public var requestedAt: String?

    public init(
        blockerId: String? = nil,
        kind: String,
        summary: String? = nil,
        toolName: String? = nil,
        requestedAt: String? = nil
    ) {
        self.blockerId = blockerId
        self.kind = kind
        self.summary = summary
        self.toolName = toolName
        self.requestedAt = requestedAt
    }

    enum CodingKeys: String, CodingKey {
        case blockerId = "blocker_id"
        case kind
        case summary
        case toolName = "tool_name"
        case requestedAt = "requested_at"
    }
}

public struct MonitorBackgroundTask: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var label: String?
    public var startedAt: String?

    public init(id: String, label: String? = nil, startedAt: String? = nil) {
        self.id = id
        self.label = label
        self.startedAt = startedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case startedAt = "started_at"
    }
}

public struct MonitorProcessFingerprint: Codable, Equatable, Hashable, Sendable {
    public var pid: Int
    public var startedAt: String
    public var shared: Bool?

    public init(pid: Int, startedAt: String, shared: Bool? = nil) {
        self.pid = pid
        self.startedAt = startedAt
        self.shared = shared
    }

    enum CodingKeys: String, CodingKey {
        case pid
        case startedAt = "started_at"
        case shared
    }
}

public struct MonitorInstanceMetadata: Codable, Equatable, Hashable, Sendable {
    public var cwd: String?
    public var workspaceRoot: String?
    public var title: String?
    public var model: String?
    public var harnessVersion: String?

    public init(
        cwd: String? = nil,
        workspaceRoot: String? = nil,
        title: String? = nil,
        model: String? = nil,
        harnessVersion: String? = nil
    ) {
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.title = title
        self.model = model
        self.harnessVersion = harnessVersion
    }

    enum CodingKeys: String, CodingKey {
        case cwd
        case workspaceRoot = "workspace_root"
        case title
        case model
        case harnessVersion = "harness_version"
    }
}

public struct MonitorInstanceDiagnostics: Codable, Equatable, Hashable, Sendable {
    public var skippedIntermediate: Bool?
    public var highWaterOccurredAt: String?
    public var activeSources: [String]?

    public init(
        skippedIntermediate: Bool? = nil,
        highWaterOccurredAt: String? = nil,
        activeSources: [String]? = nil
    ) {
        self.skippedIntermediate = skippedIntermediate
        self.highWaterOccurredAt = highWaterOccurredAt
        self.activeSources = activeSources
    }

    enum CodingKeys: String, CodingKey {
        case skippedIntermediate = "skipped_intermediate"
        case highWaterOccurredAt = "high_water_occurred_at"
        case activeSources = "active_sources"
    }
}

public struct MonitorInstanceState: Codable, Equatable, Hashable, Sendable {
    public var instanceId: String
    public var sessionId: String
    public var harness: DeckHarness
    public var primaryState: DeckState
    public var reason: String
    public var lifecycle: MonitorLifecycle
    public var stateSince: String
    public var lastSeenAt: String
    public var turnGeneration: Int
    public var pendingBlockers: [MonitorPendingBlocker]
    public var backgroundTaskCount: Int
    public var backgroundTasks: [MonitorBackgroundTask]
    public var confidence: String
    public var blindSpots: [String]
    public var participation: String
    public var parentInstanceId: String?
    public var groupId: String?
    public var memberName: String?
    public var role: String?
    public var forkedFrom: String?
    public var parentLost: Bool
    public var process: MonitorProcessFingerprint?
    public var metadata: MonitorInstanceMetadata
    public var toolName: String?
    public var activitySummary: String?
    public var errorCode: String?
    public var errorMessage: String?
    public var diagnostics: MonitorInstanceDiagnostics?

    public init(
        instanceId: String,
        sessionId: String,
        harness: DeckHarness,
        primaryState: DeckState,
        reason: String = "unknown",
        lifecycle: MonitorLifecycle = .alive,
        stateSince: String = "2026-12-21T00:00:00.000Z",
        lastSeenAt: String = "2026-12-21T00:00:00.000Z",
        turnGeneration: Int = 1,
        pendingBlockers: [MonitorPendingBlocker] = [],
        backgroundTaskCount: Int = 0,
        backgroundTasks: [MonitorBackgroundTask] = [],
        confidence: String = "authoritative",
        blindSpots: [String] = [],
        participation: String = "participant",
        parentInstanceId: String? = nil,
        groupId: String? = nil,
        memberName: String? = nil,
        role: String? = nil,
        forkedFrom: String? = nil,
        parentLost: Bool = false,
        process: MonitorProcessFingerprint? = nil,
        metadata: MonitorInstanceMetadata = .init(),
        toolName: String? = nil,
        activitySummary: String? = nil,
        errorCode: String? = nil,
        errorMessage: String? = nil,
        diagnostics: MonitorInstanceDiagnostics? = nil
    ) {
        self.instanceId = instanceId
        self.sessionId = sessionId
        self.harness = harness
        self.primaryState = primaryState
        self.reason = reason
        self.lifecycle = lifecycle
        self.stateSince = stateSince
        self.lastSeenAt = lastSeenAt
        self.turnGeneration = turnGeneration
        self.pendingBlockers = pendingBlockers
        self.backgroundTaskCount = backgroundTaskCount
        self.backgroundTasks = backgroundTasks
        self.confidence = confidence
        self.blindSpots = blindSpots
        self.participation = participation
        self.parentInstanceId = parentInstanceId
        self.groupId = groupId
        self.memberName = memberName
        self.role = role
        self.forkedFrom = forkedFrom
        self.parentLost = parentLost
        self.process = process
        self.metadata = metadata
        self.toolName = toolName
        self.activitySummary = activitySummary
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.diagnostics = diagnostics
    }

    enum CodingKeys: String, CodingKey {
        case instanceId = "instance_id"
        case sessionId = "session_id"
        case harness
        case primaryState = "primary_state"
        case reason
        case lifecycle
        case stateSince = "state_since"
        case lastSeenAt = "last_seen_at"
        case turnGeneration = "turn_generation"
        case pendingBlockers = "pending_blockers"
        case backgroundTaskCount = "background_task_count"
        case backgroundTasks = "background_tasks"
        case confidence
        case blindSpots = "blind_spots"
        case participation
        case parentInstanceId = "parent_instance_id"
        case groupId = "group_id"
        case memberName = "member_name"
        case role
        case forkedFrom = "forked_from"
        case parentLost = "parent_lost"
        case process
        case metadata
        case toolName = "tool_name"
        case activitySummary = "activity_summary"
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case diagnostics
    }
}

public struct MonitorSessionAggregate: Codable, Equatable, Hashable, Sendable {
    public var sessionId: String
    public var harness: DeckHarness
    public var rootInstanceId: String?
    public var groupId: String?
    public var aggregatedState: DeckState
    public var rootState: DeckState?
    public var rootReason: String?
    public var hasDegradedNodes: Bool
    public var countsByState: MonitorStateCounts
    public var attentionInstances: [String]
    public var archived: Bool
    public var updatedAt: String
    public var evictionScheduledAt: String?
    public var instances: [MonitorInstanceState]

    public init(
        sessionId: String,
        harness: DeckHarness,
        rootInstanceId: String? = nil,
        groupId: String? = nil,
        aggregatedState: DeckState,
        rootState: DeckState? = nil,
        rootReason: String? = nil,
        hasDegradedNodes: Bool = false,
        countsByState: MonitorStateCounts = .zero,
        attentionInstances: [String] = [],
        archived: Bool = false,
        updatedAt: String = "2026-12-21T00:00:00.000Z",
        evictionScheduledAt: String? = nil,
        instances: [MonitorInstanceState]
    ) {
        self.sessionId = sessionId
        self.harness = harness
        self.rootInstanceId = rootInstanceId
        self.groupId = groupId
        self.aggregatedState = aggregatedState
        self.rootState = rootState
        self.rootReason = rootReason
        self.hasDegradedNodes = hasDegradedNodes
        self.countsByState = countsByState
        self.attentionInstances = attentionInstances
        self.archived = archived
        self.updatedAt = updatedAt
        self.evictionScheduledAt = evictionScheduledAt
        self.instances = instances
    }

    var nativeSessionID: String {
        MonitorSessionProjector.extractNativeSessionID(from: rootInstanceId ?? sessionId, harness: harness)
    }

    fileprivate func hasPersistentHost(in ids: Set<String>) -> Bool {
        ids.contains(sessionId) || ids.contains(nativeSessionID)
    }

    public var isAlive: Bool {
        instances.contains { $0.lifecycle == .alive }
    }

    public var rootInstance: MonitorInstanceState? {
        rootInstanceId.flatMap { rootID in
            instances.first { $0.instanceId == rootID }
        } ?? instances.first
    }

    public var preferredWorkspacePath: String? {
        let root = rootInstance
        let raw = root?.metadata.workspaceRoot?.nonEmptyTrimmed
            ?? instances.lazy.compactMap { $0.metadata.workspaceRoot?.nonEmptyTrimmed }.first
            ?? root?.metadata.cwd?.nonEmptyTrimmed
            ?? instances.lazy.compactMap { $0.metadata.cwd?.nonEmptyTrimmed }.first
        return raw.map(T3Paths.normalizePath)
    }

    public var activeProcessFingerprint: MonitorProcessFingerprint? {
        let root = rootInstance
        if let rootProc = root?.process, root?.lifecycle == .alive {
            return rootProc
        }
        if let aliveProc = instances.lazy.filter({ $0.lifecycle == .alive }).compactMap(\.process).first {
            return aliveProc
        }
        return root?.process
    }

    public var aliveBlockers: [MonitorPendingBlocker] {
        instances
            .filter { $0.lifecycle == .alive }
            .flatMap(\.pendingBlockers)
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case harness
        case rootInstanceId = "root_instance_id"
        case groupId = "group_id"
        case aggregatedState = "aggregated_state"
        case rootState = "root_state"
        case rootReason = "root_reason"
        case hasDegradedNodes = "has_degraded_nodes"
        case countsByState = "counts_by_state"
        case attentionInstances = "attention_instances"
        case archived
        case updatedAt = "updated_at"
        case evictionScheduledAt = "eviction_scheduled_at"
        case instances
    }
}

public struct MonitorSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: String
    public var capturedAt: String
    public var sessions: [MonitorSessionAggregate]

    public init(schemaVersion: String = "1.0", capturedAt: String, sessions: [MonitorSessionAggregate]) {
        self.schemaVersion = schemaVersion
        self.capturedAt = capturedAt
        self.sessions = sessions
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case capturedAt = "captured_at"
        case sessions
    }

    private struct TolerantSessionElement: Decodable {
        let value: MonitorSessionAggregate?
        init(from decoder: Decoder) throws {
            value = try? MonitorSessionAggregate(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        capturedAt = try container.decode(String.self, forKey: .capturedAt)
        let rawSessions = try container.decode([TolerantSessionElement].self, forKey: .sessions)
        sessions = rawSessions.compactMap(\.value)
    }

    public static func decodeNDJSONLine(_ line: String) throws -> MonitorSnapshot? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return try decodeNDJSONLine(Data(trimmed.utf8))
    }

    static func decodeNDJSONLine(_ bytes: Data) throws -> MonitorSnapshot? {
        guard !bytes.isEmpty else { return nil }
        return try JSONDecoder().decode(MonitorSnapshot.self, from: bytes)
    }
}

public enum MonitorSessionProjector {
    /// Extracts the unprefixed native session/thread/conversation ID from a canonical
    /// `agent-monitor` ID (`claude:<sessionId>`, `codex:<threadId>`, `agy:<conversationId>`,
    /// `pi:<pid>:<sessionId>`, or `group:<harness>:<groupId>`).
    public static func extractNativeSessionID(from rawID: String, harness: DeckHarness) -> String {
        let groupPrefix = "group:\(harness.rawValue):"
        if rawID.hasPrefix(groupPrefix) {
            return String(rawID.dropFirst(groupPrefix.count))
        }
        let harnessPrefix = "\(harness.rawValue):"
        guard rawID.hasPrefix(harnessPrefix) else {
            return rawID
        }
        let remainder = rawID.dropFirst(harnessPrefix.count)
        switch harness {
        case .pi:
            if let colon = remainder.firstIndex(of: ":") {
                let firstSegment = remainder[..<colon]
                if !firstSegment.isEmpty, firstSegment.allSatisfy(\.isASCIIWholeNumber) {
                    return String(remainder[remainder.index(after: colon)...])
                }
            }
            return String(remainder)
        case .claude:
            if let colon = remainder.firstIndex(of: ":") {
                return String(remainder[..<colon])
            }
            return String(remainder)
        case .codex, .agy:
            return String(remainder)
        }
    }

    /// Filters active sessions from a `MonitorSnapshot`:
    /// - Excludes `archived == true`
    /// - Derives liveness strictly from `instances.contains(where: { $0.lifecycle == .alive })`
    ///   (because `archived` remains `false` for 15 minutes after exit!)
    /// - Excludes ended pure-terminal sessions (`!isAlive && !hasPersistentHostEntry`), while
    ///   retaining live `finished / turn_completed` sessions and ended sessions backed by a persistent Host.
    public static func filterActiveAggregates(
        from snapshot: MonitorSnapshot,
        persistentHostSessionIDs: Set<String> = []
    ) -> [MonitorSessionAggregate] {
        snapshot.sessions.filter {
            !$0.archived && ($0.isAlive || $0.hasPersistentHost(in: persistentHostSessionIDs))
        }
    }

    static func project(
        _ snapshot: MonitorSnapshot,
        hosts: ResolvedSnapshotHosts,
        projects: [DeckProject],
        acknowledged: [String: SessionStateWatermark]
    ) -> [DeckSession] {
        let persistent = hosts.persistentHostSessionIDs
        let projectIndex = DeckProjectIndex(projects)
        return filterActiveAggregates(from: snapshot, persistentHostSessionIDs: persistent).map { aggregate in
            let id = aggregate.sessionId
            return DeckSession(
                aggregate: aggregate,
                projectIndex: projectIndex,
                acknowledged: acknowledged[id],
                host: hosts.hostsBySessionID[id] ?? .statusOnly(kind: .unknownTerminal),
                hasPersistentHostEntry: aggregate.hasPersistentHost(in: persistent),
                externalLink: hosts.externalLinksBySessionID[id]
            )
        }
    }
}

public enum AgentMonitorStreamEvent: Equatable, Sendable {
    case connected
    case snapshot(MonitorSnapshot)
    case disconnected(reason: String?)
}

public protocol AgentMonitorStreaming: Sendable {
    func events() -> AsyncStream<AgentMonitorStreamEvent>
    func stop()
    func stopSynchronously(timeoutMilliseconds: Int)
}

public struct NoopAgentMonitorStream: AgentMonitorStreaming {
    public init() {}
    public func events() -> AsyncStream<AgentMonitorStreamEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
    public func stop() {}
    public func stopSynchronously(timeoutMilliseconds: Int = 300) {}
}

private extension Character {
    var isASCIIWholeNumber: Bool {
        guard let asciiValue else { return false }
        return asciiValue >= 48 && asciiValue <= 57
    }
}
