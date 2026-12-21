import Foundation

/// A command may be drafted, explicitly confirmed once, then completed. No I/O here.
/// A draft freezes its target and text; a later UI change cannot retarget it.
struct CommandGate: Sendable {
    private enum Phase: Sendable { case idle, awaiting(ActionIntent), sending(UUID) }
    private var phase = Phase.idle
    var intent: ActionIntent? { if case let .awaiting(intent) = phase { return intent }; return nil }
    var isSending: Bool { if case .sending = phase { return true }; return false }

    struct Rejection: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    mutating func prepareSend(
        selection: DeckSession?,
        prompt: String,
        t3Enabled: Bool = true,
        requireT3Host: Bool = false
    ) throws {
        if requireT3Host {
            guard t3Enabled else { throw Rejection(message: "T3 集成未启用，无法执行该 Host Action。") }
        }
        guard let session = selection, !session.isStale else { throw Rejection(message: "请选择连接正常的会话。") }
        if requireT3Host {
            guard let t3ThreadID = session.host.t3ThreadId else {
                throw Rejection(message: "当前会话宿主（\(session.host.displayName)）不支持外部指令投递。")
            }
            try prepare(target: .existing(sessionID: t3ThreadID, title: session.title, project: session.project), prompt: prompt)
            return
        }
        let targetID = session.host.t3ThreadId ?? session.nativeSessionId
        try prepare(target: .existing(sessionID: targetID, title: session.title, project: session.project), prompt: prompt)
    }
    mutating func prepareNew(
        project: DeckProject,
        prompt: String,
        projects: [DeckProject],
        t3Enabled: Bool = true
    ) throws {
        guard t3Enabled else { throw Rejection(message: "T3 集成未启用，无法新建 T3 会话。") }
        guard projects.contains(where: { $0.id == project.id && $0.path == project.path }) else { throw Rejection(message: "目标项目已移除，未创建。") }
        try prepare(target: .new(project: project), prompt: prompt)
    }
    private mutating func prepare(target: ActionIntent.Target, prompt: String) throws {
        guard case .idle = phase else { throw Rejection(message: "请先完成或取消当前指令。") }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Rejection(message: "请输入指令。") }
        phase = .awaiting(ActionIntent(target: target, prompt: prompt))
    }
    mutating func cancel() { if case .awaiting = phase { phase = .idle } }

    /// Only a matching, still-valid confirmation produces a command for the adapter.
    /// Duplicate/stale confirmation tokens are harmless, including after a newer draft exists.
    mutating func confirm(_ id: UUID, sessions: [DeckSession], projects: [DeckProject]) throws -> ActionIntent? {
        guard case let .awaiting(intent) = phase, intent.id == id else { return nil }
        switch intent.target {
        case let .existing(sessionID, _, project):
            guard sessions.contains(where: {
                ($0.host.t3ThreadId == sessionID || $0.nativeSessionId == sessionID || $0.id == sessionID)
                    && $0.project.id == project.id
                    && !$0.isStale
            }) else {
                phase = .idle; throw Rejection(message: "目标会话已不可用，未发送。")
            }
        case let .new(project):
            guard projects.contains(where: { $0.id == project.id && $0.path == project.path }) else {
                phase = .idle; throw Rejection(message: "目标项目已移除，未创建。")
            }
        }
        phase = .sending(intent.id)
        return intent
    }
    mutating func finish(_ id: UUID) { if case let .sending(current) = phase, current == id { phase = .idle } }
}
