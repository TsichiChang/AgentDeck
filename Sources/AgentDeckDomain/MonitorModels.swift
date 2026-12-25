import Foundation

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
    public var completionRead: Bool?
    public var cwd: String?
    public var workspaceRoot: String?
    public var title: String?
    public var model: String?
    public var harnessVersion: String?

    public init(
        completionRead: Bool? = nil,
        cwd: String? = nil,
        workspaceRoot: String? = nil,
        title: String? = nil,
        model: String? = nil,
        harnessVersion: String? = nil
    ) {
        self.completionRead = completionRead
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.title = title
        self.model = model
        self.harnessVersion = harnessVersion
    }

    enum CodingKeys: String, CodingKey {
        case completionRead = "completion_read"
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

    package var nativeSessionID: String {
        MonitorSessionProjector.extractNativeSessionID(from: rootInstanceId ?? sessionId, harness: harness)
    }

    package func hasPersistentHost(in ids: Set<String>) -> Bool {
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

    package var effectiveStateSince: String {
        let state = aggregatedState
        let matchingStateInstances = instances.filter { $0.primaryState == state }
        return matchingStateInstances.lazy.map(\.stateSince).min { lhs, rhs in
            let order = DeckSession.compareTimestampsDescending(lhs, rhs)
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        } ?? rootInstance?.stateSince ?? updatedAt
    }

    package var effectiveReason: String {
        let state = aggregatedState
        let root = rootInstance
        if let root, root.primaryState == state {
            return rootReason ?? root.reason
        }
        if let representative = instances.first(where: { $0.primaryState == state }) ?? root {
            return representative.reason
        }
        return rootReason ?? "unknown"
    }

    public var preferredWorkspacePath: String? {
        let root = rootInstance
        let raw = root?.metadata.workspaceRoot?.nonEmptyTrimmed
            ?? instances.lazy.compactMap { $0.metadata.workspaceRoot?.nonEmptyTrimmed }.first
            ?? root?.metadata.cwd?.nonEmptyTrimmed
            ?? instances.lazy.compactMap { $0.metadata.cwd?.nonEmptyTrimmed }.first
        return raw.map(DeckProject.normalizePath)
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
            do {
                value = try MonitorSessionAggregate(from: decoder)
            } catch {
                if let counter = decoder.userInfo[MonitorSnapshot.decodeDiagnosticsKey] as? MonitorSnapshotDecodeCounter {
                    counter.recordDroppedSession(error)
                }
                value = nil
            }
        }
    }

    static let decodeDiagnosticsKey = CodingUserInfoKey(rawValue: "AgentDeck.MonitorSnapshotDecodeCounter")!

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

    package static func decodeNDJSONLine(_ bytes: Data) throws -> MonitorSnapshot? {
        try decodeNDJSONLine(bytes, using: JSONDecoder())
    }

    package static func decodeNDJSONLine(_ bytes: Data, using decoder: JSONDecoder) throws -> MonitorSnapshot? {
        try decodeNDJSONLineWithDiagnostics(bytes, using: decoder)?.snapshot
    }

    package static func decodeNDJSONLineWithDiagnostics(
        _ bytes: Data,
        using decoder: JSONDecoder
    ) throws -> (snapshot: MonitorSnapshot, droppedSessionCount: Int, sampleError: String?)? {
        guard !bytes.isEmpty else { return nil }
        let counter = MonitorSnapshotDecodeCounter()
        decoder.userInfo[decodeDiagnosticsKey] = counter
        defer { decoder.userInfo.removeValue(forKey: decodeDiagnosticsKey) }
        let snapshot = try decoder.decode(MonitorSnapshot.self, from: bytes)
        let summary = counter.summary
        return (snapshot, summary.droppedCount, summary.firstError)
    }
}

final class MonitorSnapshotDecodeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var droppedCount = 0
    private var firstError: String?

    func recordDroppedSession(_ error: any Error) {
        lock.withLock {
            droppedCount += 1
            if firstError == nil {
                firstError = String(describing: error)
            }
        }
    }

    var summary: (droppedCount: Int, firstError: String?) {
        lock.withLock { (droppedCount, firstError) }
    }
}

public struct MonitorStreamDiagnostics: Equatable, Sendable {
    public var droppedSnapshotDecodeCount: Int
    public var droppedSessionDecodeCount: Int
    public var oversizedFrameCount: Int
    public var coalescedSnapshotCount: Int

    public static let zero = MonitorStreamDiagnostics(
        droppedSnapshotDecodeCount: 0,
        droppedSessionDecodeCount: 0,
        oversizedFrameCount: 0,
        coalescedSnapshotCount: 0
    )

    public init(
        droppedSnapshotDecodeCount: Int = 0,
        droppedSessionDecodeCount: Int = 0,
        oversizedFrameCount: Int = 0,
        coalescedSnapshotCount: Int = 0
    ) {
        self.droppedSnapshotDecodeCount = droppedSnapshotDecodeCount
        self.droppedSessionDecodeCount = droppedSessionDecodeCount
        self.oversizedFrameCount = oversizedFrameCount
        self.coalescedSnapshotCount = coalescedSnapshotCount
    }
}

/// Bounded coalescing stream bridge for `AgentMonitorStreamEvent`.
/// When a consumer lags, superseded `.snapshot` events are evicted oldest-first so memory stays
/// O(`maxBufferedSnapshots`) and the consumer catches up to the newest state immediately, while
/// lifecycle events (`.connected` / `.disconnected`) are never dropped.
public final class CoalescingMonitorEventStream: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBufferedSnapshots: Int
    private var queue: [AgentMonitorStreamEvent] = []
    private var bufferedSnapshotCount = 0
    private var waiter: CheckedContinuation<AgentMonitorStreamEvent?, Never>?
    private var finished = false
    private var cancelled = false
    private var onTerminateHandler: (@Sendable () -> Void)?
    private var terminatedCallbackFired = false
    private var _coalescedSnapshotCount = 0

    public init(
        maxBufferedSnapshots: Int = 4,
        onTerminate: (@Sendable () -> Void)? = nil
    ) {
        self.maxBufferedSnapshots = max(1, maxBufferedSnapshots)
        self.onTerminateHandler = onTerminate
    }

    public var coalescedSnapshotCount: Int {
        lock.withLock { _coalescedSnapshotCount }
    }

    public func setTerminationHandler(_ handler: (@Sendable () -> Void)?) {
        let shouldFireImmediately: Bool = lock.withLock {
            onTerminateHandler = handler
            if cancelled && !terminatedCallbackFired && handler != nil {
                terminatedCallbackFired = true
                return true
            }
            return false
        }
        if shouldFireImmediately {
            handler?()
        }
    }

    public func yield(_ event: AgentMonitorStreamEvent) {
        let resumeWaiter: CheckedContinuation<AgentMonitorStreamEvent?, Never>? = lock.withLock {
            guard !finished && !cancelled else { return nil }
            if let currentWaiter = waiter {
                waiter = nil
                return currentWaiter
            }
            if case .snapshot = event {
                while bufferedSnapshotCount >= maxBufferedSnapshots,
                      let oldestIndex = queue.firstIndex(where: {
                          if case .snapshot = $0 { return true }
                          return false
                      }) {
                    queue.remove(at: oldestIndex)
                    bufferedSnapshotCount -= 1
                    _coalescedSnapshotCount += 1
                }
                bufferedSnapshotCount += 1
            }
            queue.append(event)
            return nil
        }
        resumeWaiter?.resume(returning: event)
    }

    /// Marks the producer finished while allowing already-buffered events (such as a final
    /// snapshot + `.disconnected`) to drain to the consumer before ending the stream.
    public func finish() {
        let resumeWaiter: CheckedContinuation<AgentMonitorStreamEvent?, Never>? = lock.withLock {
            finished = true
            guard queue.isEmpty else { return nil }
            let currentWaiter = waiter
            waiter = nil
            return currentWaiter
        }
        resumeWaiter?.resume(returning: nil)
    }

    /// Immediately terminates the stream, discards queued events, wakes any awaiting consumer,
    /// and invokes the termination handler at most once.
    public func cancel() {
        let (resumeWaiter, handler): (CheckedContinuation<AgentMonitorStreamEvent?, Never>?, (@Sendable () -> Void)?) = lock.withLock {
            finished = true
            cancelled = true
            queue.removeAll(keepingCapacity: false)
            bufferedSnapshotCount = 0
            let currentWaiter = waiter
            waiter = nil
            let callback: (@Sendable () -> Void)?
            if !terminatedCallbackFired {
                terminatedCallbackFired = true
                callback = onTerminateHandler
            } else {
                callback = nil
            }
            return (currentWaiter, callback)
        }
        resumeWaiter?.resume(returning: nil)
        handler?()
    }

    public func makeStream() -> AsyncStream<AgentMonitorStreamEvent> {
        AsyncStream(unfolding: { [self] in
            await self.nextEvent()
        }, onCancel: { [self] in
            self.cancel()
        })
    }

    private func nextEvent() async -> AgentMonitorStreamEvent? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AgentMonitorStreamEvent?, Never>) in
                enum Action {
                    case resume(AgentMonitorStreamEvent?)
                    case wait
                }
                let action: Action = lock.withLock {
                    if cancelled {
                        return .resume(nil)
                    }
                    if !queue.isEmpty {
                        let event = queue.removeFirst()
                        if case .snapshot = event {
                            bufferedSnapshotCount = max(0, bufferedSnapshotCount - 1)
                        }
                        return .resume(event)
                    }
                    if finished {
                        return .resume(nil)
                    }
                    waiter = continuation
                    return .wait
                }
                if case .resume(let event) = action {
                    continuation.resume(returning: event)
                }
            }
        } onCancel: {
            self.cancel()
        }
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
        switch harness.hostMetadata.nativeIDRule {
        case .omitPID:
            if let colon = remainder.firstIndex(of: ":") {
                let firstSegment = remainder[..<colon]
                if !firstSegment.isEmpty, firstSegment.allSatisfy(\.isASCIIWholeNumber) {
                    return String(remainder[remainder.index(after: colon)...])
                }
            }
            return String(remainder)
        case .firstSegment:
            if let colon = remainder.firstIndex(of: ":") {
                return String(remainder[..<colon])
            }
            return String(remainder)
        case .fullRemainder:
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
