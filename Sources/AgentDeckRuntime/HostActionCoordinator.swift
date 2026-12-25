import AgentDeckDomain
import Foundation

/// Coordinates `CommandGate` draft/confirmation state, registered `HostActionPerforming`
/// adapters, recent action history, and post-action host navigation independently of `DeckStore`.
@MainActor
public final class HostActionCoordinator {
    public struct ExecutionContext: Sendable {
        public let sessions: [DeckSession]
        public let allProjects: [DeckProject]
        public let preferences: DeckPreferences
        public let t3Availability: T3AvailabilitySnapshot
        public let isT3Enabled: Bool

        public init(
            sessions: [DeckSession],
            allProjects: [DeckProject],
            preferences: DeckPreferences,
            t3Availability: T3AvailabilitySnapshot,
            isT3Enabled: Bool
        ) {
            self.sessions = sessions
            self.allProjects = allProjects
            self.preferences = preferences
            self.t3Availability = t3Availability
            self.isT3Enabled = isT3Enabled
        }
    }

    private var gate = CommandGate()
    private let t3Host: T3HostAdapter?
    private let actionPerformers: [DeckHostKind: any HostActionPerforming]
    private let hostRouter: any HostRouting

    var onWillChange: (() -> Void)?
    var onDidChange: (() -> Void)?

    public var intent: ActionIntent? { gate.intent }
    public var isSending: Bool { gate.isSending }
    public var recentActions: [CommandActionRecord] { gate.recentActions }

    public init(
        actionPerformers: [any HostActionPerforming],
        hostRouter: any HostRouting = NoopHostRouter(),
        t3Host: T3HostAdapter? = nil
    ) {
        self.t3Host = t3Host
        self.actionPerformers = Dictionary(
            actionPerformers.map { ($0.hostKind, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        self.hostRouter = hostRouter
    }

    public func enabledActionHosts(
        preferences: DeckPreferences,
        isT3Enabled: Bool
    ) -> Set<DeckHostKind> {
        var enabled = Set<DeckHostKind>()
        for (kind, performer) in actionPerformers {
            if let t3Host, let adapter = performer as? T3HostAdapter, adapter === t3Host {
                if isT3Enabled {
                    enabled.insert(kind)
                }
            } else if kind == .t3 {
                if preferences.isT3Enabled(detectedAvailable: performer.isActionAvailable) {
                    enabled.insert(kind)
                }
            } else if performer.isActionAvailable {
                enabled.insert(kind)
            }
        }
        return enabled
    }

    public func canSendHostAction(
        to session: DeckSession?,
        preferences: DeckPreferences,
        isT3Enabled: Bool
    ) -> Bool {
        guard let session, !session.isStale else { return false }
        return enabledActionHosts(preferences: preferences, isT3Enabled: isT3Enabled)
            .contains(session.host.kind) && session.host.supportsSessionHostAction
    }

    public func resolveShortcutTarget(
        selection: DeckSession?,
        attentionQueue: [DeckSession],
        sessions: [DeckSession],
        preferences: DeckPreferences,
        isT3Enabled: Bool
    ) -> DeckSession? {
        if let current = selection,
           canSendHostAction(to: current, preferences: preferences, isT3Enabled: isT3Enabled) {
            return current
        }
        return attentionQueue.first(where: {
            canSendHostAction(to: $0, preferences: preferences, isT3Enabled: isT3Enabled)
        }) ?? sessions.first(where: {
            canSendHostAction(to: $0, preferences: preferences, isT3Enabled: isT3Enabled)
        })
    }

    public static func resolveT3EnvironmentId(
        availability: T3AvailabilitySnapshot,
        sessions: [DeckSession]
    ) -> String? {
        if let env = availability.environmentId {
            return env
        }
        for session in sessions {
            if case .t3(let identity) = session.host, let env = identity.environmentId {
                return env
            }
        }
        return nil
    }

    public func prepareSend(
        selection: DeckSession?,
        prompt: String,
        enabledActionHosts: Set<DeckHostKind>
    ) throws {
        var next = gate
        try next.prepareSend(
            selection: selection,
            prompt: prompt,
            enabledActionHosts: enabledActionHosts
        )
        commitGate(next)
    }

    public func prepareNew(
        project: DeckProject,
        prompt: String,
        projects: [DeckProject],
        hostKind: DeckHostKind,
        enabledActionHosts: Set<DeckHostKind>
    ) throws {
        var next = gate
        try next.prepareNew(
            project: project,
            prompt: prompt,
            projects: projects,
            hostKind: hostKind,
            enabledActionHosts: enabledActionHosts
        )
        commitGate(next)
    }

    @discardableResult
    public func cancel() -> Bool {
        guard gate.intent != nil else { return false }
        var next = gate
        next.cancel()
        commitGate(next)
        return true
    }

    /// Validates a pending confirmation token synchronously against `CommandGate` and,
    /// when valid, dispatches the confirmed Host Action asynchronously and routes back to the host.
    @discardableResult
    public func confirm(
        _ pending: ActionIntent,
        contextProvider: @escaping @MainActor () -> ExecutionContext,
        onMessage: @escaping @MainActor (String) -> Void
    ) -> Task<Void, Never>? {
        let initialContext = contextProvider()
        let enabledHosts = enabledActionHosts(
            preferences: initialContext.preferences,
            isT3Enabled: initialContext.isT3Enabled
        )

        var next = gate
        let confirmed: ActionIntent?
        do {
            confirmed = try next.confirm(
                pending.id,
                sessions: initialContext.sessions,
                projects: initialContext.allProjects,
                enabledActionHosts: enabledHosts
            )
        } catch {
            commitGate(next)
            onMessage(error.localizedDescription)
            return nil
        }

        guard let confirmed else { return nil }
        commitGate(next)

        guard let performer = actionPerformers[confirmed.hostKind] else {
            var failed = gate
            failed.finish(confirmed.id)
            failed.recordAction(CommandActionRecord(
                hostKind: confirmed.hostKind,
                targetTitle: confirmed.title,
                prompt: confirmed.prompt,
                succeeded: false,
                detail: "未注册 \(confirmed.hostKind.displayName) 动作执行器。"
            ))
            commitGate(failed)
            onMessage("操作未确认成功：未注册 \(confirmed.hostKind.displayName) 动作执行器。")
            return nil
        }

        let envId = Self.resolveT3EnvironmentId(
            availability: initialContext.t3Availability,
            sessions: initialContext.sessions
        )
        return Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                var finished = self.gate
                finished.finish(confirmed.id)
                self.commitGate(finished)
            }
            do {
                let receipt = try await performer.performAction(confirmed)
                let targetSessionId: String?
                let fallbackWorkspace: String
                switch confirmed.target {
                case .existing(let sessionID, _, let project):
                    targetSessionId = receipt.targetSessionId ?? sessionID
                    fallbackWorkspace = project.path
                case .new(let project):
                    targetSessionId = receipt.targetSessionId
                    fallbackWorkspace = project.path
                }
                var recorded = self.gate
                recorded.recordAction(CommandActionRecord(
                    hostKind: confirmed.hostKind,
                    targetTitle: confirmed.title,
                    prompt: confirmed.prompt,
                    succeeded: true,
                    detail: receipt.delivery ?? targetSessionId
                ))
                self.commitGate(recorded)
                onMessage("操作已发送。")

                let latestContext = contextProvider()
                if confirmed.hostKind == .t3 {
                    if let targetSessionId {
                        _ = await self.hostRouter.jumpToT3Thread(
                            threadId: targetSessionId,
                            environmentId: envId,
                            fallbackWorkspacePath: fallbackWorkspace,
                            t3Enabled: latestContext.isT3Enabled
                        )
                    } else {
                        let outcome = await self.hostRouter.openNewSessionInHost(
                            workspacePath: fallbackWorkspace,
                            preferredHost: confirmed.hostKind,
                            t3Enabled: latestContext.isT3Enabled
                        )
                        if let msg = outcome.userMessage {
                            onMessage(msg)
                        }
                    }
                } else if let targetSessionId,
                          let matchingSession = latestContext.sessions.first(where: {
                              $0.host.kind == confirmed.hostKind && $0.host.hostActionTargetID == targetSessionId
                          }) {
                    _ = await self.hostRouter.jump(to: matchingSession, t3Enabled: latestContext.isT3Enabled)
                } else {
                    let outcome = await self.hostRouter.openNewSessionInHost(
                        workspacePath: fallbackWorkspace,
                        preferredHost: confirmed.hostKind,
                        t3Enabled: latestContext.isT3Enabled
                    )
                    if let msg = outcome.userMessage {
                        onMessage(msg)
                    }
                }
            } catch {
                var failed = self.gate
                failed.recordAction(CommandActionRecord(
                    hostKind: confirmed.hostKind,
                    targetTitle: confirmed.title,
                    prompt: confirmed.prompt,
                    succeeded: false,
                    detail: error.localizedDescription
                ))
                self.commitGate(failed)
                onMessage("操作未确认成功：\(error.localizedDescription)")
            }
        }
    }

    private func commitGate(_ next: CommandGate) {
        onWillChange?()
        gate = next
        onDidChange?()
    }
}
