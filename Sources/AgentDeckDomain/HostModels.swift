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

    public var descriptor: HostDescriptor {
        HostDescriptor.descriptor(for: self)
    }

    public var displayName: String { descriptor.displayName }
    public var shortLabel: String { descriptor.shortLabel }
    public var supportsJumpByDefault: Bool { descriptor.supportsJumpByDefault }
    public var supportsEmptyWorkspaceLaunch: Bool { descriptor.supportsEmptyWorkspaceLaunch }
    public var supportsHostActions: Bool { descriptor.supportsHostActions }
    public var bundleIdentifier: String? { descriptor.primaryBundleIdentifier }
}

/// Single authoritative metadata registry for every `DeckHostKind`, consolidating display labels,
/// macOS bundle identifiers (primary + alternates), outer-terminal classification, CLI binary specs
/// & candidate paths, process/environment classification hints, and jump/launch capabilities in one place.
public struct HostDescriptor: Equatable, Hashable, Sendable {
    public enum BundleMatchMode: Equatable, Hashable, Sendable {
        /// Exact match on `primaryBundleIdentifier` or any entry in `alternateBundleIdentifiers`.
        case exact
        /// Matches `primaryBundleIdentifier` (or any alternate) verbatim or as a prefix
        /// (e.g. `com.microsoft.VSCode` matches `com.microsoft.VSCodeInsiders`).
        case prefix
        /// Case-insensitive match on `primaryBundleIdentifier` (or any alternate) verbatim or followed
        /// by `.` or `-` (e.g. `com.t3tools.t3code`, `com.t3tools.t3code.beta`, `com.t3tools.t3code-beta`).
        case delimitedPrefix
    }

    public struct CLISpec: Equatable, Hashable, Sendable {
        public let binaryName: String
        public let overrideEnvVar: String?
        public let candidatePathTemplates: [String]
        public let editorReuseFlag: String?

        public init(
            binaryName: String,
            overrideEnvVar: String? = nil,
            candidatePathTemplates: [String] = [],
            editorReuseFlag: String? = nil
        ) {
            self.binaryName = binaryName
            self.overrideEnvVar = overrideEnvVar
            self.candidatePathTemplates = candidatePathTemplates
            self.editorReuseFlag = editorReuseFlag
        }

        /// Expands `overrideEnvVar` (when set) and `candidatePathTemplates` (expanding leading `~/`)
        /// into normalized, deduplicated candidate paths in priority order.
        public func candidatePaths(
            homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> [String] {
            let normalizedHome = DeckProject.normalizePath(homeDirectory)
            var paths: [String] = []
            var seen = Set<String>()

            func appendPath(_ raw: String?) {
                guard let trimmed = raw?.nonEmptyTrimmed else { return }
                let expanded: String
                if trimmed == "~" {
                    expanded = normalizedHome
                } else if trimmed.hasPrefix("~/") {
                    expanded = normalizedHome + "/" + trimmed.dropFirst(2)
                } else {
                    expanded = trimmed
                }
                let normalized = DeckProject.normalizePath(expanded)
                if seen.insert(normalized).inserted {
                    paths.append(normalized)
                }
            }

            if let overrideEnvVar {
                appendPath(environment[overrideEnvVar])
            }
            for template in candidatePathTemplates {
                appendPath(template)
            }
            return paths
        }
    }

    /// Recognized status-only outer terminals that classify as `.unknownTerminal` while preserving
    /// their human-readable name, macOS bundle IDs, `TERM_PROGRAM` markers, and outer-terminal identity
    /// for tmux client activation.
    public struct RecognizedOuterTerminal: Equatable, Hashable, Sendable {
        public let displayName: String
        public let bundleIdentifier: String
        public let alternateBundleIdentifiers: [String]
        public let termProgramValues: [String]
        public let hostKind: DeckHostKind

        public init(
            displayName: String,
            bundleIdentifier: String,
            alternateBundleIdentifiers: [String] = [],
            termProgramValues: [String] = [],
            hostKind: DeckHostKind = .unknownTerminal
        ) {
            self.displayName = displayName
            self.bundleIdentifier = bundleIdentifier
            self.alternateBundleIdentifiers = alternateBundleIdentifiers
            self.termProgramValues = termProgramValues
            self.hostKind = hostKind
        }

        public var allBundleIdentifiers: [String] {
            [bundleIdentifier] + alternateBundleIdentifiers
        }

        public func matchesBundleIdentifier(_ raw: String?) -> Bool {
            guard let trimmed = raw?.nonEmptyTrimmed else { return false }
            return trimmed == bundleIdentifier || alternateBundleIdentifiers.contains(trimmed)
        }

        public func matchesTermProgram(_ raw: String?) -> Bool {
            guard let trimmed = raw?.nonEmptyTrimmed else { return false }
            return termProgramValues.contains { trimmed.caseInsensitiveCompare($0) == .orderedSame }
        }

        public func matchesProcessAncestry(cfBundleEnv: String?, ancestorBundles: [String]) -> Bool {
            matchesBundleIdentifier(cfBundleEnv) || ancestorBundles.contains { matchesBundleIdentifier($0) }
        }
    }

    public let kind: DeckHostKind
    public let displayName: String
    public let shortLabel: String
    public let primaryBundleIdentifier: String?
    public let alternateBundleIdentifiers: [String]
    public let bundleMatchMode: BundleMatchMode
    public let appNameSubstrings: [String]
    public let termProgramValues: [String]
    public let envMarkerKeys: [String]
    public let codexOriginators: [String]
    public let isOuterTerminalContainer: Bool
    public let supportsJumpByDefault: Bool
    public let supportsEmptyWorkspaceLaunch: Bool
    public let supportsHostActions: Bool
    public let cli: CLISpec?

    public init(
        kind: DeckHostKind,
        displayName: String,
        shortLabel: String,
        primaryBundleIdentifier: String? = nil,
        alternateBundleIdentifiers: [String] = [],
        bundleMatchMode: BundleMatchMode = .exact,
        appNameSubstrings: [String] = [],
        termProgramValues: [String] = [],
        envMarkerKeys: [String] = [],
        codexOriginators: [String] = [],
        isOuterTerminalContainer: Bool = false,
        supportsJumpByDefault: Bool = false,
        supportsEmptyWorkspaceLaunch: Bool = false,
        supportsHostActions: Bool = false,
        cli: CLISpec? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.shortLabel = shortLabel
        self.primaryBundleIdentifier = primaryBundleIdentifier
        self.alternateBundleIdentifiers = alternateBundleIdentifiers
        self.bundleMatchMode = bundleMatchMode
        self.appNameSubstrings = appNameSubstrings
        self.termProgramValues = termProgramValues
        self.envMarkerKeys = envMarkerKeys
        self.codexOriginators = codexOriginators
        self.isOuterTerminalContainer = isOuterTerminalContainer
        self.supportsJumpByDefault = supportsJumpByDefault
        self.supportsEmptyWorkspaceLaunch = supportsEmptyWorkspaceLaunch
        self.supportsHostActions = supportsHostActions
        self.cli = cli
    }

    public var allBundleIdentifiers: [String] {
        var result: [String] = []
        if let primaryBundleIdentifier {
            result.append(primaryBundleIdentifier)
        }
        for alt in alternateBundleIdentifiers where !result.contains(alt) {
            result.append(alt)
        }
        return result
    }

    public func matchesBundleIdentifier(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed else { return false }
        switch bundleMatchMode {
        case .exact:
            if let primary = primaryBundleIdentifier, trimmed == primary {
                return true
            }
            return alternateBundleIdentifiers.contains(trimmed)
        case .prefix:
            if let primary = primaryBundleIdentifier, trimmed.hasPrefix(primary) {
                return true
            }
            return alternateBundleIdentifiers.contains { trimmed.hasPrefix($0) }
        case .delimitedPrefix:
            let lowered = trimmed.lowercased()
            if let primary = primaryBundleIdentifier?.lowercased(),
               lowered == primary || lowered.hasPrefix(primary + ".") || lowered.hasPrefix(primary + "-") {
                return true
            }
            return alternateBundleIdentifiers.contains { alt in
                let altLower = alt.lowercased()
                return lowered == altLower || lowered.hasPrefix(altLower + ".") || lowered.hasPrefix(altLower + "-")
            }
        }
    }

    public func matchesAppName(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed, !appNameSubstrings.isEmpty else { return false }
        return appNameSubstrings.contains { trimmed.localizedCaseInsensitiveContains($0) }
    }

    public func matchesTermProgram(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed, !termProgramValues.isEmpty else { return false }
        return termProgramValues.contains { trimmed.caseInsensitiveCompare($0) == .orderedSame }
    }

    public func matchesCodexOriginator(_ raw: String?) -> Bool {
        guard let trimmed = raw?.nonEmptyTrimmed, !codexOriginators.isEmpty else { return false }
        return codexOriginators.contains(trimmed)
    }

    public func matchesProcessAncestry(
        cfBundleEnv: String?,
        ancestorBundles: [String],
        ancestorAppNames: [String] = []
    ) -> Bool {
        matchesBundleIdentifier(cfBundleEnv)
            || ancestorBundles.contains { matchesBundleIdentifier($0) }
            || ancestorAppNames.contains { matchesAppName($0) }
    }

    // MARK: - Authoritative Registry Table

    public static let all: [DeckHostKind: HostDescriptor] = {
        let entries: [HostDescriptor] = [
            HostDescriptor(
                kind: .t3,
                displayName: "T3 Code",
                shortLabel: "T3",
                primaryBundleIdentifier: "com.t3tools.t3code",
                alternateBundleIdentifiers: ["com.t3tools.t3code.beta", "com.t3tools.t3code-beta"],
                bundleMatchMode: .delimitedPrefix,
                appNameSubstrings: ["T3 Code"],
                codexOriginators: ["T3 Code"],
                supportsJumpByDefault: true,
                supportsEmptyWorkspaceLaunch: true,
                supportsHostActions: true,
                cli: CLISpec(
                    binaryName: "t3",
                    overrideEnvVar: "AGENTDECK_T3",
                    candidatePathTemplates: [
                        "~/.local/bin/t3",
                        "~/.t3/bin/t3",
                        "/opt/homebrew/bin/t3",
                        "/usr/local/bin/t3"
                    ]
                )
            ),
            HostDescriptor(
                kind: .codexDesktop,
                displayName: "Codex Desktop",
                shortLabel: "Codex App",
                primaryBundleIdentifier: "com.openai.codex",
                codexOriginators: ["Codex Desktop", "codex_work_desktop"],
                supportsJumpByDefault: true,
                supportsEmptyWorkspaceLaunch: true,
                cli: CLISpec(
                    binaryName: "codex",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/codex",
                        "/usr/local/bin/codex",
                        "~/.local/bin/codex",
                        "/Applications/Codex.app/Contents/Resources/codex",
                        "/Applications/ChatGPT.app/Contents/Resources/codex"
                    ]
                )
            ),
            HostDescriptor(
                kind: .tmux,
                displayName: "tmux",
                shortLabel: "tmux",
                envMarkerKeys: ["TMUX", "TMUX_PANE"],
                supportsJumpByDefault: true,
                cli: CLISpec(
                    binaryName: "tmux",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/tmux",
                        "/usr/local/bin/tmux",
                        "/usr/bin/tmux"
                    ]
                )
            ),
            HostDescriptor(
                kind: .cmux,
                displayName: "cmux",
                shortLabel: "cmux",
                primaryBundleIdentifier: "com.cmuxterm.app",
                envMarkerKeys: ["CMUX_WORKSPACE_ID", "CMUX_PANE_ID", "CMUX_SURFACE_ID", "CMUX_SOCKET_PATH"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                cli: CLISpec(
                    binaryName: "cmux",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/cmux",
                        "/usr/local/bin/cmux",
                        "/Applications/cmux.app/Contents/Resources/bin/cmux",
                        "/Applications/cmux.app/Contents/MacOS/cmux"
                    ]
                )
            ),
            HostDescriptor(
                kind: .wezterm,
                displayName: "WezTerm",
                shortLabel: "WezTerm",
                primaryBundleIdentifier: "com.github.wez.wezterm",
                envMarkerKeys: ["WEZTERM_PANE", "WEZTERM_UNIX_SOCKET"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                cli: CLISpec(
                    binaryName: "wezterm",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/wezterm",
                        "/usr/local/bin/wezterm",
                        "/Applications/WezTerm.app/Contents/MacOS/wezterm"
                    ]
                )
            ),
            HostDescriptor(
                kind: .kitty,
                displayName: "kitty",
                shortLabel: "kitty",
                primaryBundleIdentifier: "net.kovidgoyal.kitty",
                envMarkerKeys: ["KITTY_WINDOW_ID", "KITTY_LISTEN_ON"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                cli: CLISpec(
                    binaryName: "kitten",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/kitten",
                        "/usr/local/bin/kitten",
                        "/Applications/kitty.app/Contents/MacOS/kitten"
                    ]
                )
            ),
            HostDescriptor(
                kind: .vscode,
                displayName: "VS Code",
                shortLabel: "VS Code",
                primaryBundleIdentifier: "com.microsoft.VSCode",
                alternateBundleIdentifiers: ["com.microsoft.VSCodeInsiders"],
                bundleMatchMode: .prefix,
                termProgramValues: ["vscode"],
                envMarkerKeys: ["VSCODE_PID", "VSCODE_CWD", "VSCODE_IPC_HOOK_CLI"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                supportsEmptyWorkspaceLaunch: true,
                cli: CLISpec(
                    binaryName: "code",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/code",
                        "/usr/local/bin/code",
                        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
                        "/Applications/Visual Studio Code - Insiders.app/Contents/Resources/app/bin/code-insiders"
                    ],
                    editorReuseFlag: "-r"
                )
            ),
            HostDescriptor(
                kind: .cursor,
                displayName: "Cursor",
                shortLabel: "Cursor",
                primaryBundleIdentifier: "com.todesktop.230313mzl4w4u92",
                envMarkerKeys: ["CURSOR_TRACE_ID"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                supportsEmptyWorkspaceLaunch: true,
                cli: CLISpec(
                    binaryName: "cursor",
                    candidatePathTemplates: [
                        "~/.cursor/bin/cursor",
                        "/opt/homebrew/bin/cursor",
                        "/usr/local/bin/cursor",
                        "/Applications/Cursor.app/Contents/Resources/app/bin/cursor"
                    ],
                    editorReuseFlag: "-r"
                )
            ),
            HostDescriptor(
                kind: .zed,
                displayName: "Zed",
                shortLabel: "Zed",
                primaryBundleIdentifier: "dev.zed.Zed",
                alternateBundleIdentifiers: ["dev.zed.Zed-Preview"],
                bundleMatchMode: .prefix,
                termProgramValues: ["zed"],
                envMarkerKeys: ["ZED_TERM"],
                isOuterTerminalContainer: true,
                supportsJumpByDefault: true,
                supportsEmptyWorkspaceLaunch: true,
                cli: CLISpec(
                    binaryName: "zed",
                    candidatePathTemplates: [
                        "/opt/homebrew/bin/zed",
                        "/usr/local/bin/zed",
                        "/Applications/Zed.app/Contents/MacOS/cli"
                    ]
                )
            ),
            HostDescriptor(
                kind: .terminalApp,
                displayName: "Terminal.app",
                shortLabel: "Terminal",
                primaryBundleIdentifier: "com.apple.Terminal",
                termProgramValues: ["Apple_Terminal"],
                isOuterTerminalContainer: true
            ),
            HostDescriptor(
                kind: .iterm2,
                displayName: "iTerm2",
                shortLabel: "iTerm2",
                primaryBundleIdentifier: "com.googlecode.iterm2",
                termProgramValues: ["iTerm.app"],
                isOuterTerminalContainer: true
            ),
            HostDescriptor(
                kind: .ghostty,
                displayName: "Ghostty",
                shortLabel: "Ghostty",
                primaryBundleIdentifier: "com.mitchellh.ghostty",
                termProgramValues: ["ghostty"],
                isOuterTerminalContainer: true
            ),
            HostDescriptor(
                kind: .unknownTerminal,
                displayName: "终端",
                shortLabel: "终端"
            ),
            HostDescriptor(
                kind: .observer,
                displayName: "仅展示状态",
                shortLabel: "只读"
            )
        ]
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.kind, $0) })
    }()

    public static let statusOnlyTerminalDescriptors: [HostDescriptor] = [
        descriptor(for: .terminalApp),
        descriptor(for: .iterm2),
        descriptor(for: .ghostty)
    ]

    public static let additionalOuterTerminals: [RecognizedOuterTerminal] = [
        RecognizedOuterTerminal(
            displayName: "Otty",
            bundleIdentifier: "io.appmakes.otty",
            termProgramValues: ["otty"]
        ),
        RecognizedOuterTerminal(
            displayName: "Alacritty",
            bundleIdentifier: "org.alacritty",
            termProgramValues: ["alacritty"]
        ),
        RecognizedOuterTerminal(
            displayName: "Warp",
            bundleIdentifier: "dev.warp.Warp-Stable",
            alternateBundleIdentifiers: ["dev.warp.Warp-Preview"],
            termProgramValues: ["WarpTerminal"]
        )
    ]

    public static let knownOuterTerminalBundleIdentifiers: Set<String> = {
        var bundles = Set<String>()
        for desc in all.values where desc.isOuterTerminalContainer {
            bundles.formUnion(desc.allBundleIdentifiers)
        }
        for extra in additionalOuterTerminals {
            bundles.formUnion(extra.allBundleIdentifiers)
        }
        return bundles
    }()

    /// Whitelisted Host-routing environment keys retained from Darwin `KERN_PROCARGS2`
    /// (union of all descriptor env markers plus generic process identity keys).
    public static let whitelistedRoutingEnvKeys: Set<String> = {
        var keys: Set<String> = ["TERM_PROGRAM", "__CFBundleIdentifier"]
        for desc in all.values {
            keys.formUnion(desc.envMarkerKeys)
        }
        return keys
    }()

    public static func descriptor(for kind: DeckHostKind) -> HostDescriptor {
        guard let descriptor = all[kind] else {
            preconditionFailure("Missing HostDescriptor entry for \(kind)")
        }
        return descriptor
    }

    public static func descriptor(matchingBundleIdentifier bundleId: String) -> HostDescriptor? {
        for kind in DeckHostKind.allCases {
            let desc = descriptor(for: kind)
            if desc.matchesBundleIdentifier(bundleId) {
                return desc
            }
        }
        return nil
    }

    public static func isKnownOuterTerminalBundle(_ bundleId: String) -> Bool {
        guard let trimmed = bundleId.nonEmptyTrimmed else { return false }
        for kind in DeckHostKind.allCases {
            let desc = descriptor(for: kind)
            if desc.isOuterTerminalContainer && desc.matchesBundleIdentifier(trimmed) {
                return true
            }
        }
        return additionalOuterTerminals.contains { $0.matchesBundleIdentifier(trimmed) }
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

/// Host-owned conversation lineage metadata (subagent / fork relationship) when the Host
/// authoritatively tracks thread hierarchy (such as T3 Code).
public struct HostLineageMetadata: Equatable, Hashable, Sendable {
    public var isSubagent: Bool
    public var forkedFromId: String?
    public var forkedFromTitle: String?

    public init(isSubagent: Bool = false, forkedFromId: String? = nil, forkedFromTitle: String? = nil) {
        self.isSubagent = isSubagent
        self.forkedFromId = forkedFromId?.nonEmptyTrimmed
        self.forkedFromTitle = forkedFromTitle?.nonEmptyTrimmed
    }

    public var branchLabel: String? {
        guard let source = forkedFromId else {
            return isSubagent ? "子代理" : nil
        }
        let name = forkedFromTitle ?? String(source.suffix(8))
        return (isSubagent ? "分支子代理" : "分支") + " · 来自 " + name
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
        if case .statusOnly = self { return false }
        return kind.supportsJumpByDefault
    }

    /// True iff this Host exposes optional write/control Host Actions (such as creating a session or sending a command).
    public var supportsHostActions: Bool {
        if case .statusOnly = self { return false }
        return kind.supportsHostActions
    }

    /// Concrete session-scoped identifier targeted by an existing-session Host Action
    /// (for example, a T3 thread ID for `t3 thread send`), or `nil` when direct command delivery is unsupported.
    public var hostActionTargetID: String? {
        switch self {
        case .t3(let identity):
            return identity.threadId
        default:
            return nil
        }
    }

    /// True iff this Host has a concrete session target eligible for an existing-session Host Action.
    public var supportsSessionHostAction: Bool {
        hostActionTargetID != nil
    }

    /// Authoritative lineage metadata owned by this Host, or `nil` when callers should fall back
    /// to monitor instance metadata.
    public var lineageMetadata: HostLineageMetadata? {
        switch self {
        case .t3(let identity):
            guard let thread = identity.threadId else { return nil }
            let isSubagent = identity.sourceThreadId.map { $0 != thread } ?? false
            return HostLineageMetadata(
                isSubagent: isSubagent,
                forkedFromId: identity.forkedFromThreadId,
                forkedFromTitle: identity.forkedFromTitle
            )
        default:
            return nil
        }
    }

    package var workspacePaths: [String] {
        switch self {
        case .t3(let identity):
            return [identity.workspaceRoot, identity.worktreePath].compactMap { $0 }
        case .codexDesktop(_, let workspacePath),
             .vscode(let workspacePath),
             .cursor(let workspacePath),
             .zed(let workspacePath):
            return workspacePath.map { [$0] } ?? []
        default:
            return []
        }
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

/// Dedicated off-main, off-cooperative-pool utility executor for blocking host I/O
/// (SQLite snapshot reads, Darwin `sysctl` process probes, `stat()` checks, and app bundle discovery).
package enum HostBackgroundExecutor {
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private static let queue = DispatchQueue(
        label: "AgentDeck.host.io",
        qos: .utility,
        attributes: .concurrent
    )

    /// Executes synchronous blocking host I/O on a dedicated utility GCD queue, keeping
    /// `@MainActor` and Swift's cooperative thread pool unblocked. Returns `nil` without
    /// running `work` if the calling task is cancelled before execution begins.
    package static func run<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T? {
        guard !Task.isCancelled else { return nil }
        let cancelFlag = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    if cancelFlag.isCancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: work())
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }
}

/// Capability protocol for Host adapters that maintain local read/visit state (such as T3 Code
/// or Codex Desktop) which can mark finished sessions as read while the monitor stream is quiet.
public protocol HostReadStateProvider: Sendable {
    var hostKind: DeckHostKind { get }
    var hasVisitChanges: Bool { get }
    func isMonitoringEnabled(t3Enabled: Bool) -> Bool
}

public extension HostReadStateProvider {
    func isMonitoringEnabled(t3Enabled: Bool) -> Bool { true }
}

/// Receipt returned by a `HostActionPerforming` adapter after executing a confirmed `ActionIntent`.
public struct HostActionReceipt: Equatable, Sendable {
    public var hostKind: DeckHostKind
    public var targetSessionId: String?
    public var delivery: String?

    public init(
        hostKind: DeckHostKind,
        targetSessionId: String? = nil,
        delivery: String? = nil
    ) {
        self.hostKind = hostKind
        self.targetSessionId = targetSessionId?.nonEmptyTrimmed
        self.delivery = delivery?.nonEmptyTrimmed
    }
}

/// Capability protocol for Host adapters supporting optional write/control Host Actions
/// gated behind `CommandGate` (such as sending a prompt to an existing session or creating a new one).
public protocol HostActionPerforming: Sendable {
    var hostKind: DeckHostKind { get }
    var isActionAvailable: Bool { get }
    func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt
}

/// Zero-side-effect `HostActionPerforming` conformance for isolated unit tests and read-only hosts.
public struct NoopHostActionPerformer: HostActionPerforming {
    public let hostKind: DeckHostKind
    public let isActionAvailable: Bool
    public let defaultTargetSessionId: String?

    public init(
        hostKind: DeckHostKind = .t3,
        isActionAvailable: Bool = true,
        defaultTargetSessionId: String? = nil
    ) {
        self.hostKind = hostKind
        self.isActionAvailable = isActionAvailable
        self.defaultTargetSessionId = defaultTargetSessionId?.nonEmptyTrimmed
    }

    public func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        let fallbackTarget: String? = {
            if case .existing(let sessionID, _, _) = intent.target {
                return sessionID
            }
            return defaultTargetSessionId
        }()
        return HostActionReceipt(
            hostKind: hostKind,
            targetSessionId: fallbackTarget,
            delivery: "noop"
        )
    }
}

public protocol SessionHostResolving: Sendable {
    var hasVisitChanges: Bool { get }
    func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind>
    func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?)
    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts
}

public extension SessionHostResolving {
    var hasVisitChanges: Bool { false }
    func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind> { [] }
    func setWorkspaceProbeUpdatedHandler(_ handler: (@Sendable () -> Void)?) {}

    /// Runs `resolveHosts(for:t3Enabled:)` off `@MainActor` and off Swift's cooperative pool.
    func resolveHostsAsync(for snapshot: MonitorSnapshot, t3Enabled: Bool) async -> ResolvedSnapshotHosts? {
        await HostBackgroundExecutor.run {
            self.resolveHosts(for: snapshot, t3Enabled: t3Enabled)
        }
    }

    /// Runs `hasVisitChanges` off `@MainActor` and off Swift's cooperative pool.
    func checkHasVisitChangesAsync() async -> Bool {
        await HostBackgroundExecutor.run {
            self.hasVisitChanges
        } ?? false
    }
}

public struct PassthroughHostResolver: SessionHostResolving {
    public init() {}

    public func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts()
    }
}
