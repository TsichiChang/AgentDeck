import Foundation

public struct DeckProject: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var path: String
    public var name: String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }

    public init(id: UUID = UUID(), path: String) {
        self.id = id
        self.path = path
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
        case .stale: "信号丢失"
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

public struct SessionStateWatermark: Equatable, Hashable, Sendable {
    public let state: DeckState
    public let stateSince: String
    public let turnGeneration: Int

    public init(state: DeckState, stateSince: String, turnGeneration: Int) {
        self.state = state
        self.stateSince = stateSince
        self.turnGeneration = turnGeneration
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

    public init(
        sessionId: String,
        nativeSessionId: String? = nil,
        harness: DeckHarness = .claude,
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
        self.title = title?.nonEmptyTrimmed ?? "\(harness.displayName) · \(resolvedProject.name)"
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
        self.hasUnseenError = hasUnseenError ?? (state == .error)
        self.hasUnseenFinished = hasUnseenFinished ?? (state == .finished && reason != "exited" && reason != "cancelled")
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
        let rootInstance = aggregate.rootInstanceId.flatMap { rootID in
            aggregate.instances.first { $0.instanceId == rootID }
        } ?? aggregate.instances.first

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
        let project = Self.resolveProject(workspacePath: workspaceRoot ?? cwd, projects: projects)

        let title = rootInstance?.metadata.title?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.title?.nonEmptyTrimmed }.first
            ?? rootInstance?.activitySummary?.nonEmptyTrimmed
            ?? "\(aggregate.harness.displayName) · \(project.name)"

        let model = rootInstance?.metadata.model?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.model?.nonEmptyTrimmed }.first
        let harnessVersion = rootInstance?.metadata.harnessVersion?.nonEmptyTrimmed
            ?? aggregate.instances.lazy.compactMap { $0.metadata.harnessVersion?.nonEmptyTrimmed }.first

        let aliveBlockers = aggregate.instances
            .filter { $0.lifecycle == .alive }
            .flatMap(\.pendingBlockers)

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

        let stateSince = matchingStateInstances.map(\.stateSince).max()
            ?? rootInstance?.stateSince
            ?? aggregate.updatedAt
        let turnGeneration = rootInstance?.turnGeneration
            ?? matchingStateInstances.map(\.turnGeneration).max()
            ?? 0
        let process = rootInstance?.process
            ?? aggregate.instances.lazy.filter { $0.lifecycle == .alive }.compactMap(\.process).first

        let watermark = SessionStateWatermark(
            state: state,
            stateSince: stateSince,
            turnGeneration: turnGeneration
        )
        let isAcknowledged = (acknowledged == watermark)

        self.sessionId = aggregate.sessionId
        self.nativeSessionId = MonitorSessionProjector.extractNativeSessionID(
            from: aggregate.rootInstanceId ?? aggregate.sessionId,
            harness: aggregate.harness
        )
        self.harness = aggregate.harness
        self.state = state
        self.lifecycle = aggregate.isAlive ? .alive : .ended
        self.reason = reason
        self.title = title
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
        self.hasUnseenError = (state == .error) && !isAcknowledged
        self.hasUnseenFinished = (state == .finished && reason != "exited" && reason != "cancelled") && !isAcknowledged
        self.externalLink = externalLink ?? host.deepLink
    }

    public static func resolveProject(workspacePath: String?, projects: [DeckProject]) -> DeckProject {
        guard let raw = workspacePath?.nonEmptyTrimmed else {
            let fallbackPath = "未指定工作区"
            return DeckProject(
                id: T3Client.stableProjectID(rawID: "unspecified-workspace", normalizedPath: fallbackPath),
                path: fallbackPath
            )
        }
        let normalized = T3Client.normalizePath(raw)
        if let exact = projects.first(where: { T3Client.normalizePath($0.path) == normalized }) {
            return exact
        }
        let containing = projects
            .filter { project in
                let base = T3Client.normalizePath(project.path)
                return base != "/" && normalized.hasPrefix(base + "/")
            }
            .max { $0.path.count < $1.path.count }
        if let containing {
            return containing
        }
        return DeckProject(
            id: T3Client.stableProjectID(rawID: nil, normalizedPath: normalized),
            path: normalized
        )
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

public struct DeckFrame: Codable, Equatable, Sendable {
    public static let emptySlotColor = "51565F"
    public static let emptySlotState = "empty"

    public struct Light: Codable, Equatable, Sendable {
        public let slot: Int
        public let color: String
        public let state: String

        public init(slot: Int, color: String, state: String) {
            self.slot = slot
            self.color = color
            self.state = state
        }
    }
    public var slots: [Light]
    public var ambient: String?

    public init(slots: [Light], ambient: String?) {
        self.slots = slots
        self.ambient = ambient
    }

    public static func normalizedHex(_ raw: String) -> String? {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && (utf8[start] == 0x23 || utf8[start] == 0x20) {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x23 || utf8[prev] == 0x20 { end = prev } else { break }
        }
        guard utf8.distance(from: start, to: end) == 6 else { return nil }
        var storage: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        return withUnsafeMutableBytes(of: &storage) { buffer in
            var cursor = start
            for i in 0..<6 {
                var byte = utf8[cursor]
                if byte >= 97 && byte <= 102 { byte -= 32 }
                guard (48...57).contains(byte) || (65...70).contains(byte) else { return nil }
                buffer[i] = byte
                cursor = utf8.index(after: cursor)
            }
            return String(decoding: buffer, as: UTF8.self)
        }
    }

    public static func rgbValue(_ hex: String) -> UInt32? {
        let utf8 = hex.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && utf8[start] == 0x20 {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x20 { end = prev } else { break }
        }
        if start < end && utf8[start] == 0x23 {
            start = utf8.index(after: start)
        }
        guard utf8.distance(from: start, to: end) == 6 else { return nil }
        var value: UInt32 = 0
        var cursor = start
        for _ in 0..<6 {
            let byte = utf8[cursor]
            let nibble: UInt32
            if byte >= 48 && byte <= 57 {
                nibble = UInt32(byte - 48)
            } else if byte >= 65 && byte <= 70 {
                nibble = UInt32(byte - 55)
            } else if byte >= 97 && byte <= 102 {
                nibble = UInt32(byte - 87)
            } else {
                return nil
            }
            value = (value << 4) | nibble
            cursor = utf8.index(after: cursor)
        }
        return value
    }

    public static func rgbBytes(_ hex: String) -> (UInt8, UInt8, UInt8)? {
        guard let value = rgbValue(hex) else { return nil }
        return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
    }

    public static func make(_ sessions: [DeckSession?], follow: Int, colors: [String: String]) -> Self {
        let lights = sessions.enumerated().map { index, session -> Light in
            guard let session else {
                return Light(slot: index + 1, color: Self.emptySlotColor, state: Self.emptySlotState)
            }
            let status = session.state
            return Light(
                slot: index + 1,
                color: colors[status.rawValue] ?? status.hex,
                state: status.rawValue
            )
        }
        return Self(slots: lights, ambient: lights.indices.contains(follow) ? lights[follow].color : nil)
    }
}

public enum DeckInput: Equatable, Sendable {
    case slot(Int), nextPage, previousPage, command(Int), refresh
}

public struct ActionIntent: Identifiable, Sendable {
    public enum Target: Sendable {
        case existing(threadID: String, title: String, project: DeckProject)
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
