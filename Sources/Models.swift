import Foundation

struct DeckProject: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var path: String
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

struct T3BackgroundTask: Decodable, Hashable, Sendable {
    let taskId: String
    let kind: String?
    let needsUserAction: Bool?
}

struct T3Thread: Decodable, Identifiable, Hashable, Sendable {
    let threadId: String
    var id: String { threadId }
    let projectId: String
    let title: String
    let link: String?
    let status: String
    let model: String?
    let providerInstanceId: String?
    let updatedAt: String?
    let pinned: Bool?
    let settled: Bool?
    var blockedOnThreadWait: Bool?
    var pendingRequestCount: Int?
    let archived: Bool?
    var waitingForInput: Bool? = nil
    var pendingBackgroundTasks: [T3BackgroundTask]? = nil
    /// Latest timestamp when the user viewed/opened this thread in T3 Code (ISO-8601 UTC),
    /// enriched from read-only local T3 state when available.
    var lastVisitedAt: String? = nil
    /// Timestamp of the thread's latest run completion/request (ISO-8601 UTC), used to
    /// distinguish failures that occurred after the user last viewed the thread.
    var lastRunAt: String? = nil

    var isSubagent: Bool { threadId.hasPrefix("thread:subagent:") }
    var isDisplayable: Bool { archived != true && !isSubagent }
}

struct DeckSession: Identifiable, Hashable, Sendable {
    var thread: T3Thread
    var project: DeckProject
    var stale = false
    var id: String { thread.id }
    var state: DeckState {
        let backgroundNeedsUser = thread.pendingBackgroundTasks?.contains(where: { $0.needsUserAction == true }) == true
        if (thread.pendingRequestCount ?? 0) > 0 || thread.waitingForInput == true || backgroundNeedsUser {
            return .waiting
        }
        let hasBackgroundWork = !(thread.pendingBackgroundTasks?.isEmpty ?? true)
        switch thread.status.lowercased() {
        case "running", "active", "in_progress", "starting", "preparing", "queued":
            return .running
        case "completed", "complete", "done":
            return hasBackgroundWork ? .running : .done
        case "failed", "error":
            return .error
        case "awaiting_approval", "waiting_for_user", "waiting_for_input", "needs_input":
            return .waiting
        case "waiting", "blocked":
            // In T3 Code, status == "waiting" with waitingForInput == false (e.g. pending
            // background commands/subagents or blockedOnThreadWait) means the agent is still
            // working autonomously — NOT asking the user for approval or input.
            if hasBackgroundWork || thread.blockedOnThreadWait == true || thread.waitingForInput == false {
                return .running
            }
            return .waiting
        case "idle", "created", "ready", "interrupted", "cancelled", "rolled_back":
            return hasBackgroundWork ? .running : .idle
        default:
            return .unknown
        }
    }

    /// True only when this session is currently failed, unsettled, and the user has not
    /// visited/opened it since the failure occurred.
    var hasUnseenError: Bool {
        guard !stale, state == .error, thread.settled != true else { return false }
        guard let visited = Self.parseISO8601(thread.lastVisitedAt) else { return true }
        guard let failedAt = Self.parseISO8601(thread.lastRunAt ?? thread.updatedAt) else { return true }
        return visited < failedAt
    }

    private enum FastISO8601Result {
        case matched(Date)
        case invalid
        case fallback
    }

    static func parseISO8601(_ raw: String?) -> Date? {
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
              nextByte() == 0x2D, // '-'
              let month = read2(),
              nextByte() == 0x2D, // '-'
              let day = read2(),
              let sep = nextByte(), (sep == 0x54 || sep == 0x74), // 'T' or 't'
              let hour = read2(),
              nextByte() == 0x3A, // ':'
              let minute = read2(),
              nextByte() == 0x3A, // ':'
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
        if cursor < end, utf8[cursor] == 0x2E { // '.'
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
        if tzMarker == 0x5A || tzMarker == 0x7A { // 'Z' or 'z'
            tzOffsetSeconds = 0
        } else if tzMarker == 0x2B || tzMarker == 0x2D { // '+' or '-'
            let sign = tzMarker == 0x2B ? 1 : -1
            guard let tzHour = read2(), (0...23).contains(tzHour) else { return .invalid }
            if cursor < end, utf8[cursor] == 0x3A { // optional ':'
                cursor = utf8.index(after: cursor)
            }
            guard let tzMinute = read2(), (0...59).contains(tzMinute) else { return .invalid }
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .invalid
        }

        guard cursor == end else { return .invalid }

        // Howard Hinnant's proleptic Gregorian days-from-civil algorithm (epoch 1970-01-01).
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

enum DeckState: String, CaseIterable, Sendable {
    case idle, running, waiting, done, error, unknown, empty
    var title: String {
        switch self {
        case .idle: "空闲"; case .running: "工作中"; case .waiting: "等待处理"
        case .done: "已完成"; case .error: "失败"; case .unknown: "未知状态"; case .empty: "未分配"
        }
    }
    var hex: String {
        switch self {
        case .idle: "E0E3E8"; case .running: "58A7FF"; case .waiting: "FFBF58"
        case .done: "68D99A"; case .error: "FF6E78"; case .unknown: "9BA2AD"; case .empty: "51565F"
        }
    }
    var priority: Int {
        switch self { case .waiting: 0; case .running: 1; case .error: 2; case .idle: 3; case .done: 4; case .unknown: 5; case .empty: 6 }
    }
}

// The only future hardware integration seam: the UI and a hardware adapter can both consume this.
struct DeckFrame: Codable, Equatable, Sendable {
    struct Light: Codable, Equatable, Sendable { let slot: Int; let color: String; let state: String }
    var slots: [Light]
    var ambient: String?

    /// Canonical zero-allocation validator/normalizer for 6-digit RGB hex strings.
    static func normalizedHex(_ raw: String) -> String? {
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
                if byte >= 97 && byte <= 102 { byte -= 32 } // a-f -> A-F
                guard (48...57).contains(byte) || (65...70).contains(byte) else { return nil }
                buffer[i] = byte
                cursor = utf8.index(after: cursor)
            }
            return String(decoding: buffer, as: UTF8.self)
        }
    }

    static func rgbValue(_ hex: String) -> UInt32? {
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

    static func rgbBytes(_ hex: String) -> (UInt8, UInt8, UInt8)? {
        guard let value = rgbValue(hex) else { return nil }
        return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
    }

    static func make(_ sessions: [DeckSession?], follow: Int, colors: [String: String]) -> Self {
        let lights = sessions.enumerated().map { index, session in
            let status: DeckState = session?.stale == true ? .unknown : session?.state ?? .empty
            return Light(slot: index + 1, color: colors[status.rawValue] ?? status.hex, state: status.rawValue)
        }
        return Self(slots: lights, ambient: lights.indices.contains(follow) ? lights[follow].color : nil)
    }
}

enum DeckInput: Equatable, Sendable {
    case slot(Int), nextPage, previousPage, command(Int), refresh
}

struct ActionIntent: Identifiable, Sendable {
    enum Target: Sendable {
        case existing(threadID: String, title: String, project: DeckProject)
        case new(project: DeckProject)
    }
    let id = UUID()
    let target: Target
    let prompt: String
    var title: String {
        switch target { case let .existing(_, title, _): "发送给：\(title)"; case let .new(project): "新建会话：\(project.name)" }
    }
}
