import Foundation

/// Audit record of a confirmed Host Action dispatched through `CommandGate`.
public struct CommandActionRecord: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let hostKind: DeckHostKind
    public let targetTitle: String
    public let prompt: String
    public let succeeded: Bool
    public let detail: String?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        hostKind: DeckHostKind,
        targetTitle: String,
        prompt: String,
        succeeded: Bool,
        detail: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.hostKind = hostKind
        self.targetTitle = targetTitle
        self.prompt = prompt
        self.succeeded = succeeded
        self.detail = detail
        self.timestamp = timestamp
    }
}

/// Host-agnostic single-use confirmation gate for optional Host Actions. No I/O here.
/// A draft freezes its target Host, Session/project, and prompt text; a later UI change cannot retarget it.
package struct CommandGate: Sendable {
    package static let maxRecentActions = 20

    private enum Phase: Sendable { case idle, awaiting(ActionIntent), sending(UUID) }
    private var phase = Phase.idle
    package private(set) var recentActions: [CommandActionRecord] = []
    package var intent: ActionIntent? { if case let .awaiting(intent) = phase { return intent }; return nil }
    package var isSending: Bool { if case .sending = phase { return true }; return false }

    package init() {}

    package struct Rejection: LocalizedError, Sendable {
        package let message: String
        package var errorDescription: String? { message }
    }

    package mutating func prepareSend(
        selection: DeckSession?,
        prompt: String,
        enabledActionHosts: Set<DeckHostKind>
    ) throws {
        guard !enabledActionHosts.isEmpty else {
            throw Rejection(message: "请先开启宿主控制集成，再发送指令。")
        }
        guard let session = selection, !session.isStale else {
            throw Rejection(message: "请选择连接正常的会话。")
        }
        guard enabledActionHosts.contains(session.host.kind),
              let targetID = session.host.hostActionTargetID else {
            throw Rejection(message: "无法向此会话发送指令，请选择支持宿主控制的可用会话。")
        }
        try prepare(
            hostKind: session.host.kind,
            target: .existing(sessionID: targetID, title: session.title, project: session.project),
            prompt: prompt
        )
    }

    package mutating func prepareNew(
        project: DeckProject,
        prompt: String,
        projects: [DeckProject],
        hostKind: DeckHostKind,
        enabledActionHosts: Set<DeckHostKind>
    ) throws {
        guard enabledActionHosts.contains(hostKind) else {
            throw Rejection(message: "\(hostKind.displayName) 控制未启用，无法新建会话。")
        }
        guard projects.contains(where: { $0.id == project.id && $0.path == project.path }) else {
            throw Rejection(message: "工作区已移除，无法创建会话。")
        }
        try prepare(hostKind: hostKind, target: .new(project: project), prompt: prompt)
    }

    private mutating func prepare(hostKind: DeckHostKind, target: ActionIntent.Target, prompt: String) throws {
        guard case .idle = phase else { throw Rejection(message: "请先完成或取消当前指令。") }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Rejection(message: "请输入指令。") }
        phase = .awaiting(ActionIntent(hostKind: hostKind, target: target, prompt: prompt))
    }

    package mutating func cancel() { if case .awaiting = phase { phase = .idle } }

    /// Only a matching, still-valid confirmation produces a command for the Host adapter.
    /// Duplicate/stale confirmation tokens are harmless, including after a newer draft exists.
    package mutating func confirm(
        _ id: UUID,
        sessions: [DeckSession],
        projects: [DeckProject],
        enabledActionHosts: Set<DeckHostKind>
    ) throws -> ActionIntent? {
        guard case let .awaiting(intent) = phase, intent.id == id else { return nil }
        guard enabledActionHosts.contains(intent.hostKind) else {
            phase = .idle
            throw Rejection(message: "\(intent.hostKind.displayName) 控制未启用，已取消该操作。")
        }
        switch intent.target {
        case let .existing(sessionID, _, project):
            guard sessions.contains(where: {
                $0.host.kind == intent.hostKind
                    && $0.host.hostActionTargetID == sessionID
                    && $0.project.id == project.id
                    && !$0.isStale
            }) else {
                phase = .idle
                throw Rejection(message: "目标会话已不可用，未发送。")
            }
        case let .new(project):
            guard projects.contains(where: { $0.id == project.id && $0.path == project.path }) else {
                phase = .idle
                throw Rejection(message: "工作区已移除，无法创建会话。")
            }
        }
        phase = .sending(intent.id)
        return intent
    }

    package mutating func finish(_ id: UUID) { if case let .sending(current) = phase, current == id { phase = .idle } }

    package mutating func recordAction(_ record: CommandActionRecord) {
        recentActions.insert(record, at: 0)
        if recentActions.count > Self.maxRecentActions {
            recentActions.removeLast(recentActions.count - Self.maxRecentActions)
        }
    }
}
