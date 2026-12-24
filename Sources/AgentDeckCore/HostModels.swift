import Foundation

/// Orthogonal category of foreground interactive container hosting a `DeckSession`.
public enum DeckHostKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case t3
    case codexDesktop
    case tmux
    case cmux
    case wezterm
    case kitty
    case vscode
    case cursor
    case zed
    case terminalApp
    case iterm2
    case ghostty
    case unknownTerminal
    case observer

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .t3: "T3 Code"
        case .codexDesktop: "Codex Desktop"
        case .tmux: "tmux"
        case .cmux: "cmux"
        case .wezterm: "WezTerm"
        case .kitty: "kitty"
        case .vscode: "VS Code"
        case .cursor: "Cursor"
        case .zed: "Zed"
        case .terminalApp: "Terminal.app"
        case .iterm2: "iTerm2"
        case .ghostty: "Ghostty"
        case .unknownTerminal: "终端"
        case .observer: "仅展示状态"
        }
    }

    public var shortLabel: String {
        switch self {
        case .t3: "T3"
        case .codexDesktop: "Codex App"
        case .tmux: "tmux"
        case .cmux: "cmux"
        case .wezterm: "WezTerm"
        case .kitty: "kitty"
        case .vscode: "VS Code"
        case .cursor: "Cursor"
        case .zed: "Zed"
        case .terminalApp: "Terminal"
        case .iterm2: "iTerm2"
        case .ghostty: "Ghostty"
        case .unknownTerminal: "终端"
        case .observer: "只读"
        }
    }

    public var supportsJumpByDefault: Bool {
        switch self {
        case .t3, .codexDesktop, .tmux, .cmux, .wezterm, .kitty, .vscode, .cursor, .zed:
            true
        case .terminalApp, .iterm2, .ghostty, .unknownTerminal, .observer:
            false
        }
    }

    public var bundleIdentifier: String? {
        switch self {
        case .t3: "com.t3tools.t3code"
        case .codexDesktop: "com.openai.codex"
        case .tmux: nil
        case .cmux: "com.cmuxterm.app"
        case .wezterm: "com.github.wez.wezterm"
        case .kitty: "net.kovidgoyal.kitty"
        case .vscode: "com.microsoft.VSCode"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .zed: "dev.zed.Zed"
        case .terminalApp: "com.apple.Terminal"
        case .iterm2: "com.googlecode.iterm2"
        case .ghostty: "com.mitchellh.ghostty"
        case .unknownTerminal, .observer: nil
        }
    }
}

/// Read-only T3 thread identity correlated from `statev2.sqlite` (`provider_threads` -> `threads` -> `projects`).
public struct T3ThreadIdentity: Codable, Equatable, Hashable, Sendable {
    public var threadId: String?
    public var sourceThreadId: String?
    public var forkedFromThreadId: String?
    public var forkedFromTitle: String?
    public var projectId: String?
    public var title: String?
    public var workspaceRoot: String?
    public var worktreePath: String?
    public var driver: String?
    public var environmentId: String?

    public init(
        threadId: String? = nil,
        sourceThreadId: String? = nil,
        forkedFromThreadId: String? = nil,
        forkedFromTitle: String? = nil,
        projectId: String? = nil,
        title: String? = nil,
        workspaceRoot: String? = nil,
        worktreePath: String? = nil,
        driver: String? = nil,
        environmentId: String? = nil
    ) {
        self.threadId = threadId?.nonEmptyTrimmed
        self.sourceThreadId = sourceThreadId?.nonEmptyTrimmed
        self.forkedFromThreadId = forkedFromThreadId?.nonEmptyTrimmed
        self.forkedFromTitle = forkedFromTitle?.nonEmptyTrimmed
        self.projectId = projectId?.nonEmptyTrimmed
        self.title = title?.nonEmptyTrimmed
        self.workspaceRoot = workspaceRoot?.nonEmptyTrimmed
        self.worktreePath = worktreePath?.nonEmptyTrimmed
        self.driver = driver?.nonEmptyTrimmed
        self.environmentId = environmentId?.nonEmptyTrimmed
    }

    public var deepLink: String? {
        guard let env = environmentId, let tid = threadId else { return nil }
        return "t3code://threads/\(env)/\(tid)"
    }

    public var preferredWorkspacePath: String? {
        worktreePath ?? workspaceRoot
    }
}

/// Concrete Host routing & capability descriptor attached to a `DeckSession`, orthogonal to `DeckHarness`.
public enum DeckHost: Codable, Equatable, Hashable, Sendable {
    public static let statusOnlyHint = "仅可查看状态，请在原应用中打开会话。"

    case t3(T3ThreadIdentity)
    case codexDesktop(nativeSessionId: String, workspacePath: String?)
    case tmux(paneId: String, socketPath: String?, outerAppBundleId: String?)
    case cmux(workspaceId: String, paneId: String?, socketPath: String?)
    case wezterm(paneId: String, unixSocket: String?)
    case kitty(windowId: String, listenOn: String?)
    case vscode(workspacePath: String?)
    case cursor(workspacePath: String?)
    case zed(workspacePath: String?)
    case statusOnly(kind: DeckHostKind, terminalName: String? = nil, bundleId: String? = nil)

    public var kind: DeckHostKind {
        switch self {
        case .t3: .t3
        case .codexDesktop: .codexDesktop
        case .tmux: .tmux
        case .cmux: .cmux
        case .wezterm: .wezterm
        case .kitty: .kitty
        case .vscode: .vscode
        case .cursor: .cursor
        case .zed: .zed
        case .statusOnly(let kind, _, _): kind
        }
    }

    public var displayName: String {
        switch self {
        case .statusOnly(let kind, let terminalName, _):
            if let custom = terminalName?.nonEmptyTrimmed {
                return custom
            }
            return kind.displayName
        default:
            return kind.displayName
        }
    }

    public var shortLabel: String {
        switch self {
        case .statusOnly(let kind, let terminalName, _):
            if let custom = terminalName?.nonEmptyTrimmed {
                return custom
            }
            return kind.shortLabel
        default:
            return kind.shortLabel
        }
    }

    /// True iff AgentDeck can deterministically focus this session via a public CLI or official URL scheme
    /// (without terminal scripting or Accessibility UI element traversal).
    public var supportsJump: Bool {
        switch self {
        case .t3, .codexDesktop, .tmux, .cmux, .wezterm, .kitty, .vscode, .cursor, .zed:
            true
        case .statusOnly:
            false
        }
    }

    /// True iff this Host exposes optional write/control Host Actions (`t3 app`, `t3 thread start`, `t3 thread send`).
    public var supportsHostActions: Bool {
        if case .t3 = self { return true }
        return false
    }

    /// True iff this Host targets a concrete T3 thread ID eligible for `t3 thread send`.
    public var canSendT3Prompt: Bool {
        if case .t3(let identity) = self {
            return identity.threadId != nil
        }
        return false
    }

    var sessionTitle: String? {
        if case .t3(let identity) = self { return identity.title?.nonEmptyTrimmed }
        return nil
    }

    public var t3ThreadId: String? {
        if case .t3(let identity) = self {
            return identity.threadId
        }
        return nil
    }

    public var deepLink: String? {
        switch self {
        case .t3(let identity):
            return identity.deepLink
        case .codexDesktop(let nativeId, _):
            guard let id = nativeId.nonEmptyTrimmed else { return nil }
            return "codex://threads/\(id)"
        default:
            return nil
        }
    }

    public var statusOnlyReason: String? {
        supportsJump ? nil : Self.statusOnlyHint
    }
}

/// Auto-detected local T3 Code installation footprint (`t3` CLI, `T3 Code*.app`, `~/.t3/userdata`).
public struct T3AvailabilitySnapshot: Equatable, Sendable {
    public var cliExecutablePath: String?
    public var appBundlePath: String?
    public var userdataDirectoryPath: String?
    public var stateDatabasePath: String?
    public var environmentId: String?

    public init(
        cliExecutablePath: String? = nil,
        appBundlePath: String? = nil,
        userdataDirectoryPath: String? = nil,
        stateDatabasePath: String? = nil,
        environmentId: String? = nil
    ) {
        self.cliExecutablePath = cliExecutablePath?.nonEmptyTrimmed
        self.appBundlePath = appBundlePath?.nonEmptyTrimmed
        self.userdataDirectoryPath = userdataDirectoryPath?.nonEmptyTrimmed
        self.stateDatabasePath = stateDatabasePath?.nonEmptyTrimmed
        self.environmentId = environmentId?.nonEmptyTrimmed
    }

    public var hasCLI: Bool { cliExecutablePath != nil }
    public var hasAppBundle: Bool { appBundlePath != nil }
    public var hasUserdata: Bool { userdataDirectoryPath != nil || stateDatabasePath != nil }

    public var isAvailable: Bool {
        hasCLI || hasAppBundle || hasUserdata
    }

    public static let unavailable = T3AvailabilitySnapshot()

    public static func available(
        cliExecutablePath: String? = "/usr/local/bin/t3",
        appBundlePath: String? = "/Applications/T3 Code (Beta).app",
        userdataDirectoryPath: String? = nil,
        stateDatabasePath: String? = nil,
        environmentId: String? = nil
    ) -> Self {
        let resolvedDB = stateDatabasePath
            ?? userdataDirectoryPath.map { URL(fileURLWithPath: $0).appendingPathComponent("statev2.sqlite").path }
        return Self(
            cliExecutablePath: cliExecutablePath,
            appBundlePath: appBundlePath,
            userdataDirectoryPath: userdataDirectoryPath,
            stateDatabasePath: resolvedDB,
            environmentId: environmentId
        )
    }
}

public protocol T3AvailabilityDetecting: Sendable {
    func detect() -> T3AvailabilitySnapshot
}

public struct StaticT3AvailabilityDetector: T3AvailabilityDetecting {
    public let snapshot: T3AvailabilitySnapshot

    public init(_ snapshot: T3AvailabilitySnapshot) {
        self.snapshot = snapshot
    }

    public func detect() -> T3AvailabilitySnapshot { snapshot }
}

public struct ResolvedSnapshotHosts: Equatable, Sendable {
    public var hostsBySessionID: [String: DeckHost]
    public var persistentHostSessionIDs: Set<String>
    public var externalLinksBySessionID: [String: String]
    public var lastVisitedAtBySessionID: [String: Date]

    public init(
        hostsBySessionID: [String: DeckHost] = [:],
        persistentHostSessionIDs: Set<String> = [],
        externalLinksBySessionID: [String: String] = [:],
        lastVisitedAtBySessionID: [String: Date] = [:]
    ) {
        self.hostsBySessionID = hostsBySessionID
        self.persistentHostSessionIDs = persistentHostSessionIDs
        self.externalLinksBySessionID = externalLinksBySessionID
        self.lastVisitedAtBySessionID = lastVisitedAtBySessionID
    }
}

public protocol SessionHostResolving: Sendable {
    var hasVisitChanges: Bool { get }
    func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?)
    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts
}

public extension SessionHostResolving {
    var hasVisitChanges: Bool { false }
    func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?) {}
}

public struct PassthroughHostResolver: SessionHostResolving {
    public init() {}

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts()
    }
}
