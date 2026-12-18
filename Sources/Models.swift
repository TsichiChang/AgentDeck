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

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
            return date
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(raw)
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

    static func rgbValue(_ hex: String) -> UInt32? {
        let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard clean.utf8.count == 6, clean.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }) else { return nil }
        return UInt32(clean, radix: 16)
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
