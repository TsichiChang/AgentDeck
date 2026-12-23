import CryptoKit
import Foundation

public struct DeckProject: Codable, Identifiable, Hashable, Sendable {
    static func normalizePath(_ raw: String) -> String {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// Stable RFC 4122-shaped deterministic UUID for non-UUID SQLite `project_id` or workspace paths.
    static func stableProjectID(rawID: String?, normalizedPath: String) -> UUID {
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

    static let unspecifiedPath = "未指定工作区"
    public var id: UUID = UUID()
    public var path: String
    public var name: String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }

    var workspaceName: String? { path == Self.unspecifiedPath ? nil : name }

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
        if lhsRaw == rhsRaw { return .orderedSame }
        if let lhsDate = parseISO8601(lhsRaw), let rhsDate = parseISO8601(rhsRaw) {
            if lhsDate > rhsDate { return .orderedAscending }
            if lhsDate < rhsDate { return .orderedDescending }
            return .orderedSame
        }
        return lhsRaw > rhsRaw ? .orderedAscending : .orderedDescending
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

    public init(
        aggregate: MonitorSessionAggregate,
        projects: [DeckProject],
        acknowledged: SessionStateWatermark? = nil,
        host: DeckHost = .statusOnly(kind: .unknownTerminal),
        hasPersistentHostEntry: Bool = false,
        externalLink: String? = nil
    ) {
        self.init(
            aggregate: aggregate,
            projectIndex: DeckProjectIndex(projects),
            acknowledged: acknowledged,
            host: host,
            hasPersistentHostEntry: hasPersistentHostEntry,
            externalLink: externalLink
        )
    }

    init(
        aggregate: MonitorSessionAggregate,
        projectIndex: DeckProjectIndex,
        acknowledged: SessionStateWatermark?,
        host: DeckHost,
        hasPersistentHostEntry: Bool,
        externalLink: String?
    ) {
        let rootInstance = aggregate.rootInstance

        let state = aggregate.aggregatedState
        let matchingStateInstances = aggregate.instances.filter { $0.primaryState == state }
        let representative = (rootInstance?.primaryState == state ? rootInstance : nil)
            ?? matchingStateInstances.first
            ?? rootInstance

        let reason: String = {
            if let rootInstance, rootInstance.primaryState == state {
                return aggregate.rootReason ?? rootInstance.reason
            }
            if let representative {
                return representative.reason
            }
            return aggregate.rootReason ?? "unknown"
        }()

        let cwd = rootInstance?.metadata.cwd?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.cwd?.nonEmptyTrimmed }.first
        let workspaceRoot = rootInstance?.metadata.workspaceRoot?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.workspaceRoot?.nonEmptyTrimmed }.first
        let project = projectIndex.resolve(workspaceRoot ?? cwd)

        let title = rootInstance?.metadata.title?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.title?.nonEmptyTrimmed }.first
            ?? rootInstance?.activitySummary?.nonEmptyTrimmed

        let model = rootInstance?.metadata.model?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.model?.nonEmptyTrimmed }.first
        let harnessVersion = rootInstance?.metadata.harnessVersion?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.harnessVersion?.nonEmptyTrimmed }.first

        let aliveBlockers = aggregate.aliveBlockers

        let summary: String? = {
            switch state {
            case .waitingInput:
                return aliveBlockers.lazy.compactMap { $0.summary?.nonEmptyTrimmed }.first
                    ?? representative?.activitySummary?.nonEmptyTrimmed
            case .error:
                return matchingStateInstances.lazy.compactMap {
                    $0.errorMessage?.nonEmptyTrimmed ?? $0.errorCode?.nonEmptyTrimmed
                }.first ?? representative?.activitySummary?.nonEmptyTrimmed
            default:
                return rootInstance?.activitySummary?.nonEmptyTrimmed
                    ?? representative?.activitySummary?.nonEmptyTrimmed
            }
        }()

        let stateSince = matchingStateInstances.lazy.map(\.stateSince).min { lhs, rhs in
            let order = Self.compareTimestampsDescending(lhs, rhs)
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        } ?? rootInstance?.stateSince ?? aggregate.updatedAt
        let turnGeneration = rootInstance?.turnGeneration
            ?? matchingStateInstances.map(\.turnGeneration).max()
            ?? 0
        let process = aggregate.activeProcessFingerprint

        let watermark = SessionStateWatermark(
            state: state,
            stateSince: stateSince,
            turnGeneration: turnGeneration
        )
        let isAcknowledged = watermark.matchesAcknowledgement(acknowledged)

        self.sessionId = aggregate.sessionId
        self.nativeSessionId = aggregate.nativeSessionID
        self.harness = aggregate.harness
        self.state = state
        self.lifecycle = aggregate.isAlive ? .alive : .ended
        self.reason = reason
        self.title = Self.resolveTitle(host: host, title: title, project: project, nativeID: aggregate.nativeSessionID)
        self.summary = summary
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.project = project
        self.model = model
        self.harnessVersion = harnessVersion
        self.updatedAt = aggregate.updatedAt
        self.stateSince = stateSince
        self.turnGeneration = turnGeneration
        self.rootInstanceId = aggregate.rootInstanceId
        self.groupId = aggregate.groupId
        self.hasDegradedNodes = aggregate.hasDegradedNodes
        self.countsByState = aggregate.countsByState
        self.attentionInstances = aggregate.attentionInstances
        self.pendingBlockers = aliveBlockers
        self.process = process
        self.instances = aggregate.instances
        self.host = host
        self.hasPersistentHostEntry = hasPersistentHostEntry
        let terminalExit = Self.isTerminalExitReason(reason)
        self.hasUnseenError = (state == .error) && !isAcknowledged
        self.hasUnseenFinished = (state == .finished && !terminalExit) && !isAcknowledged
        self.externalLink = externalLink ?? host.deepLink
    }

    private static func resolveTitle(host: DeckHost, title: String?, project: DeckProject, nativeID: String) -> String {
        if let title = host.sessionTitle ?? title?.nonEmptyTrimmed { return title }
        let workspace = project.workspaceName ?? "未命名会话"
        // Read-only plugins may omit titles and prompts for several sessions in one directory.
        return host.kind == .observer ? "\(workspace) · \(nativeID.suffix(8))" : workspace
    }

    public static func resolveProject(workspacePath: String?, projects: [DeckProject]) -> DeckProject {
        DeckProjectIndex(projects).resolve(workspacePath)
    }

    private enum FastISO8601Result {
        case matched(Date)
        case invalid
        case fallback
    }

    public static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        switch parseRFC3339Fast(raw) {
        case .matched(let date):
            return date
        case .invalid:
            return nil
        case .fallback:
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
                return date
            }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(raw)
        }
    }

    /// Zero-allocation, thread-safe parser for standard RFC 3339 / ISO-8601 timestamps
    /// (`YYYY-MM-DDTHH:MM:SS(.frac)?(Z|±HH:MM)`), avoiding repeated `FormatStyle` overhead in hot paths.
    private static func parseRFC3339Fast(_ raw: String) -> FastISO8601Result {
        let utf8 = raw.utf8
        guard utf8.count >= 20 else { return .fallback }
        var cursor = utf8.startIndex
        let end = utf8.endIndex

        @inline(__always)
        func nextByte() -> UInt8? {
            guard cursor < end else { return nil }
            let byte = utf8[cursor]
            cursor = utf8.index(after: cursor)
            return byte
        }

        @inline(__always)
        func readDigit() -> Int? {
            guard let byte = nextByte(), byte >= 48, byte <= 57 else { return nil }
            return Int(byte - 48)
        }

        @inline(__always)
        func read2() -> Int? {
            guard let d1 = readDigit(), let d2 = readDigit() else { return nil }
            return d1 * 10 + d2
        }

        @inline(__always)
        func read4() -> Int? {
            guard let a = read2(), let b = read2() else { return nil }
            return a * 100 + b
        }

        guard let year = read4(),
              nextByte() == 0x2D,
              let month = read2(),
              nextByte() == 0x2D,
              let day = read2(),
              let sep = nextByte(), (sep == 0x54 || sep == 0x74),
              let hour = read2(),
              nextByte() == 0x3A,
              let minute = read2(),
              nextByte() == 0x3A,
              let second = read2() else { return .fallback }

        guard (1...12).contains(month) else { return .invalid }
        let maxDay: Int
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard (1...maxDay).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else { return .invalid }

        var fraction = 0.0
        if cursor < end, utf8[cursor] == 0x2E {
            cursor = utf8.index(after: cursor)
            var digits = 0
            var place = 0.1
            while cursor < end {
                let byte = utf8[cursor]
                guard byte >= 48, byte <= 57 else { break }
                if digits < 9 {
                    fraction += Double(byte - 48) * place
                    place *= 0.1
                }
                digits += 1
                cursor = utf8.index(after: cursor)
            }
            guard digits > 0 else { return .invalid }
        }

        guard let tzMarker = nextByte() else { return .invalid }
        let tzOffsetSeconds: Int
        if tzMarker == 0x5A || tzMarker == 0x7A {
            tzOffsetSeconds = 0
        } else if tzMarker == 0x2B || tzMarker == 0x2D {
            let sign = tzMarker == 0x2B ? 1 : -1
            guard let tzHour = read2(), (0...23).contains(tzHour) else { return .invalid }
            if cursor < end, utf8[cursor] == 0x3A {
                cursor = utf8.index(after: cursor)
            }
            guard let tzMinute = read2(), (0...59).contains(tzMinute) else { return .invalid }
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .invalid
        }

        guard cursor == end else { return .invalid }

        let adjYear = year - (month <= 2 ? 1 : 0)
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let seconds = Double(days) * 86_400.0 + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds) + fraction
        return .matched(Date(timeIntervalSince1970: seconds))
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
    public let target: Target
    public let prompt: String

    public init(target: Target, prompt: String) {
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

extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
