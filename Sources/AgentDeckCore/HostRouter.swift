import AppKit
import Darwin
import Foundation

public struct HostCommandResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32 = 0, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum HostJumpOutcome: Equatable, Sendable {
    case jumped(host: DeckHostKind, detail: String, warning: String? = nil)
    case statusOnly(hostName: String, message: String)
    case failed(host: DeckHostKind, message: String)

    public var didJump: Bool {
        if case .jumped = self { return true }
        return false
    }

    public var userMessage: String? {
        switch self {
        case .jumped(_, _, let warning):
            return warning
        case .statusOnly(_, let message), .failed(_, let message):
            return message
        }
    }
}

public protocol HostExecutionBackend: Sendable {
    func resolveExecutable(named name: String, candidates: [String]) -> String?
    func runCLI(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) async throws -> HostCommandResult
    @MainActor func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool
    @MainActor func activateApplication(bundleIdentifier: String) async -> Bool
    @MainActor func activateApplication(pid: Int) async -> Bool
}

public protocol HostRouting: Sendable {
    @MainActor func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome
    @MainActor func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome
    @MainActor func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome
}

public struct NoopHostRouter: HostRouting {
    public init() {}

    @MainActor
    public func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        if !session.host.supportsJump {
            return .statusOnly(hostName: session.host.displayName, message: DeckHost.statusOnlyHint)
        }
        return .jumped(host: session.host.kind, detail: "noop")
    }

    @MainActor
    public func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        guard t3Enabled else {
            return .failed(host: .t3, message: "T3 集成未启用。")
        }
        return .jumped(host: .t3, detail: threadId)
    }

    @MainActor
    public func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        if preferredHost == .t3 && !t3Enabled {
            return .failed(host: .t3, message: "T3 集成未启用。")
        }
        return .jumped(host: preferredHost, detail: workspacePath)
    }
}

/// Deterministic Host router dispatching exclusively via public CLIs and official URL schemes
/// (strictly zero AppleScript or Accessibility UI element scripting per ADR-0002).
public struct HostRouter: HostRouting, Sendable {
    private let backend: any HostExecutionBackend

    public init(backend: any HostExecutionBackend = MacHostExecutionBackend()) {
        self.backend = backend
    }

    @MainActor
    public func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        switch session.host {
        case .t3(let identity):
            return await jumpToT3(identity: identity, fallbackWorkspace: session.workspacePath, t3Enabled: t3Enabled)

        case .codexDesktop(let nativeId, let workspacePath):
            return await jumpToCodexDesktop(
                nativeSessionId: nativeId,
                fallbackWorkspace: workspacePath ?? session.workspacePath
            )

        case .tmux(let paneId, let socketPath, let outerBundleId):
            return await jumpToTmux(
                paneId: paneId,
                socketPath: socketPath,
                outerAppBundleId: outerBundleId
            )

        case .cmux(let workspaceId, let paneId, let socketPath):
            return await jumpToCmux(
                workspaceId: workspaceId,
                paneId: paneId,
                socketPath: socketPath
            )

        case .wezterm(let paneId, let unixSocket):
            return await jumpToWezTerm(paneId: paneId, unixSocket: unixSocket)

        case .kitty(let windowId, let listenOn):
            return await jumpToKitty(windowId: windowId, listenOn: listenOn)

        case .vscode(let workspacePath):
            return await jumpToEditor(
                kind: .vscode,
                cliName: "code",
                candidates: Self.vscodeCandidates,
                reuseFlag: "-r",
                workspacePath: workspacePath ?? session.workspacePath
            )

        case .cursor(let workspacePath):
            return await jumpToEditor(
                kind: .cursor,
                cliName: "cursor",
                candidates: Self.cursorCandidates(),
                reuseFlag: "-r",
                workspacePath: workspacePath ?? session.workspacePath
            )

        case .zed(let workspacePath):
            return await jumpToEditor(
                kind: .zed,
                cliName: "zed",
                candidates: Self.zedCandidates,
                reuseFlag: nil,
                workspacePath: workspacePath ?? session.workspacePath
            )

        case .statusOnly(_, _, _):
            return .statusOnly(
                hostName: session.host.displayName,
                message: DeckHost.statusOnlyHint
            )
        }
    }

    @MainActor
    public func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        let identity = T3ThreadIdentity(
            threadId: threadId,
            workspaceRoot: fallbackWorkspacePath,
            environmentId: environmentId
        )
        return await jumpToT3(identity: identity, fallbackWorkspace: fallbackWorkspacePath, t3Enabled: t3Enabled)
    }

    /// Confirmation-free workspace opener for empty-workspace new-session launch (used directly by Ticket #5 & Ticket #6 Anchors).
    @MainActor
    public func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool = true
    ) async -> HostJumpOutcome {
        guard let trimmed = workspacePath.nonEmptyTrimmed else {
            return .failed(host: preferredHost, message: "工作区路径为空，无法打开。")
        }
        let normalized = DeckProject.normalizePath(trimmed)

        switch preferredHost {
        case .t3:
            guard t3Enabled else {
                return .failed(host: .t3, message: "T3 集成未启用。")
            }
            guard let exe = backend.resolveExecutable(named: "t3", candidates: Self.t3Candidates()) else {
                return .failed(host: .t3, message: "未找到 t3 CLI，无法打开工作区。")
            }
            do {
                let res = try await backend.runCLI(
                    executable: exe,
                    arguments: ["app", normalized],
                    environmentOverrides: [:],
                    timeout: 8
                )
                guard res.exitCode == 0 else {
                    let detail = res.stderr.nonEmptyTrimmed ?? "退出码 \(res.exitCode)"
                    return .failed(host: .t3, message: "t3 app 打开工作区失败：\(detail)")
                }
                _ = await backend.activateApplication(bundleIdentifier: "com.t3tools.t3code")
                return .jumped(host: .t3, detail: "t3 app \(normalized)")
            } catch {
                return .failed(host: .t3, message: "t3 app 执行失败：\(error.localizedDescription)")
            }

        case .codexDesktop:
            if let exe = backend.resolveExecutable(named: "codex", candidates: Self.codexCandidates()) {
                do {
                    let res = try await backend.runCLI(
                        executable: exe,
                        arguments: ["app", normalized],
                        environmentOverrides: [:],
                        timeout: 8
                    )
                    if res.exitCode == 0 {
                        _ = await backend.activateApplication(bundleIdentifier: "com.openai.codex")
                        return .jumped(host: .codexDesktop, detail: "codex app \(normalized)")
                    }
                } catch {
                    // Fall through to official `codex://threads/new?path=...` deep link below.
                }
            }
            var components = URLComponents()
            components.scheme = "codex"
            components.host = "threads"
            components.path = "/new"
            components.queryItems = [URLQueryItem(name: "path", value: normalized)]
            if let url = components.url,
               await backend.openURL(url, applicationBundleIdentifier: "com.openai.codex") {
                return .jumped(host: .codexDesktop, detail: url.absoluteString)
            }
            return .failed(host: .codexDesktop, message: "未能打开 Codex Desktop 工作区。")

        case .vscode:
            return await jumpToEditor(
                kind: .vscode,
                cliName: "code",
                candidates: Self.vscodeCandidates,
                reuseFlag: "-r",
                workspacePath: normalized
            )

        case .cursor:
            return await jumpToEditor(
                kind: .cursor,
                cliName: "cursor",
                candidates: Self.cursorCandidates(),
                reuseFlag: "-r",
                workspacePath: normalized
            )

        case .zed:
            return await jumpToEditor(
                kind: .zed,
                cliName: "zed",
                candidates: Self.zedCandidates,
                reuseFlag: nil,
                workspacePath: normalized
            )

        case .terminalApp, .iterm2, .ghostty, .unknownTerminal, .observer:
            return .statusOnly(hostName: preferredHost.displayName, message: DeckHost.statusOnlyHint)

        case .tmux, .cmux, .wezterm, .kitty:
            return .failed(host: preferredHost, message: "\(preferredHost.displayName) 暂未绑定空工作区新建动作。")
        }
    }

    // MARK: - Specific Host Handlers

    @MainActor
    private func jumpToT3(
        identity: T3ThreadIdentity,
        fallbackWorkspace: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        guard t3Enabled else {
            return .failed(host: .t3, message: "T3 集成已关闭。")
        }
        if let deepLink = identity.deepLink,
           let url = URL(string: deepLink),
           await backend.openURL(url, applicationBundleIdentifier: T3Paths.bundleIdentifier) {
            return .jumped(host: .t3, detail: deepLink)
        }
        if let workspace = identity.preferredWorkspacePath ?? fallbackWorkspace?.nonEmptyTrimmed {
            return await openNewSessionInHost(workspacePath: workspace, preferredHost: .t3, t3Enabled: true)
        }
        if await backend.activateApplication(bundleIdentifier: T3Paths.bundleIdentifier) {
            return .jumped(host: .t3, detail: "activate \(T3Paths.bundleIdentifier)")
        }
        return .failed(host: .t3, message: "未能打开 T3 Code，请确认应用正在运行。")
    }

    @MainActor
    private func jumpToCodexDesktop(
        nativeSessionId: String,
        fallbackWorkspace: String?
    ) async -> HostJumpOutcome {
        if let id = nativeSessionId.nonEmptyTrimmed,
           let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "codex://threads/\(encoded)"),
           await backend.openURL(url, applicationBundleIdentifier: "com.openai.codex") {
            return .jumped(host: .codexDesktop, detail: url.absoluteString)
        }
        if let workspace = fallbackWorkspace?.nonEmptyTrimmed {
            return await openNewSessionInHost(workspacePath: workspace, preferredHost: .codexDesktop, t3Enabled: false)
        }
        return .failed(host: .codexDesktop, message: "未能跳转到 Codex Desktop 会话。")
    }

    @MainActor
    private func jumpToTmux(
        paneId: String,
        socketPath: String?,
        outerAppBundleId: String?
    ) async -> HostJumpOutcome {
        guard let exe = backend.resolveExecutable(named: "tmux", candidates: Self.tmuxCandidates) else {
            return .failed(host: .tmux, message: "未找到 tmux CLI。")
        }
        let prefix: [String] = {
            if let sock = socketPath?.nonEmptyTrimmed {
                return ["-S", sock]
            }
            return []
        }()

        do {
            var targetSessionName: String?
            var targetWindowId: String?
            let infoRes = try await backend.runCLI(
                executable: exe,
                arguments: prefix + ["display-message", "-p", "-t", paneId, "#{session_name}\t#{window_id}"],
                environmentOverrides: [:],
                timeout: 4
            )
            if infoRes.exitCode == 0 {
                let line = infoRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                if parts.count >= 2 {
                    targetSessionName = String(parts[0]).nonEmptyTrimmed
                    targetWindowId = String(parts[1]).nonEmptyTrimmed
                }
            }

            let windowTarget = targetWindowId ?? paneId
            _ = try await backend.runCLI(
                executable: exe,
                arguments: prefix + ["select-window", "-t", windowTarget],
                environmentOverrides: [:],
                timeout: 4
            )

            let paneRes = try await backend.runCLI(
                executable: exe,
                arguments: prefix + ["select-pane", "-t", paneId],
                environmentOverrides: [:],
                timeout: 4
            )
            guard paneRes.exitCode == 0 else {
                let err = paneRes.stderr.nonEmptyTrimmed ?? "退出码 \(paneRes.exitCode)"
                return .failed(host: .tmux, message: "tmux 切换窗格失败：\(err)")
            }

            var detectedClientPID: Int?
            let clientsRes = try await backend.runCLI(
                executable: exe,
                arguments: prefix + ["list-clients", "-F", "#{client_name}\t#{client_session}\t#{client_pid}"],
                environmentOverrides: [:],
                timeout: 4
            )
            if clientsRes.exitCode == 0 {
                for rawLine in clientsRes.stdout.split(whereSeparator: \.isNewline) {
                    let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
                    guard cols.count >= 2 else { continue }
                    let clientName = String(cols[0]).nonEmptyTrimmed
                    let clientSession = String(cols[1]).nonEmptyTrimmed
                    let clientPID = cols.count >= 3 ? Int(cols[2].trimmingCharacters(in: .whitespaces)) : nil
                    if detectedClientPID == nil {
                        detectedClientPID = clientPID
                    }
                    if let targetSessionName,
                       let clientName,
                       clientSession != targetSessionName {
                        _ = try? await backend.runCLI(
                            executable: exe,
                            arguments: prefix + ["switch-client", "-c", clientName, "-t", targetSessionName],
                            environmentOverrides: [:],
                            timeout: 4
                        )
                    }
                }
            }

            if let outerBundle = outerAppBundleId?.nonEmptyTrimmed {
                _ = await backend.activateApplication(bundleIdentifier: outerBundle)
            } else if let clientPID = detectedClientPID {
                _ = await backend.activateApplication(pid: clientPID)
            }

            return .jumped(host: .tmux, detail: "tmux select-pane -t \(paneId)")
        } catch {
            return .failed(host: .tmux, message: "tmux 跳转执行失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func jumpToCmux(
        workspaceId: String,
        paneId: String?,
        socketPath: String?
    ) async -> HostJumpOutcome {
        guard let exe = backend.resolveExecutable(named: "cmux", candidates: Self.cmuxCandidates) else {
            return .failed(host: .cmux, message: "未找到 cmux CLI。")
        }
        var env: [String: String] = [:]
        if let sock = socketPath?.nonEmptyTrimmed {
            env["CMUX_SOCKET_PATH"] = sock
        }
        do {
            let wsRes = try await backend.runCLI(
                executable: exe,
                arguments: ["select-workspace", "--workspace", workspaceId],
                environmentOverrides: env,
                timeout: 5
            )
            guard wsRes.exitCode == 0 else {
                let err = wsRes.stderr.nonEmptyTrimmed ?? "退出码 \(wsRes.exitCode)"
                return .failed(host: .cmux, message: "cmux 切换工作区失败：\(err)")
            }
            if let pane = paneId?.nonEmptyTrimmed {
                _ = try? await backend.runCLI(
                    executable: exe,
                    arguments: ["focus-pane", "--pane", pane, "--workspace", workspaceId],
                    environmentOverrides: env,
                    timeout: 5
                )
            }
            _ = await backend.activateApplication(bundleIdentifier: "com.cmuxterm.app")
            return .jumped(host: .cmux, detail: "cmux select-workspace --workspace \(workspaceId)")
        } catch {
            return .failed(host: .cmux, message: "cmux 跳转失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func jumpToWezTerm(
        paneId: String,
        unixSocket: String?
    ) async -> HostJumpOutcome {
        guard let exe = backend.resolveExecutable(named: "wezterm", candidates: Self.weztermCandidates) else {
            return .failed(host: .wezterm, message: "未找到 wezterm CLI。")
        }
        var env: [String: String] = [:]
        if let sock = unixSocket?.nonEmptyTrimmed {
            env["WEZTERM_UNIX_SOCKET"] = sock
        }
        do {
            let res = try await backend.runCLI(
                executable: exe,
                arguments: ["cli", "activate-pane", "--pane-id", paneId],
                environmentOverrides: env,
                timeout: 5
            )
            _ = await backend.activateApplication(bundleIdentifier: "com.github.wez.wezterm")
            guard res.exitCode == 0 else {
                let err = res.stderr.nonEmptyTrimmed ?? "退出码 \(res.exitCode)"
                return .failed(host: .wezterm, message: "WezTerm 切换窗格失败：\(err)")
            }
            return .jumped(host: .wezterm, detail: "wezterm cli activate-pane --pane-id \(paneId)")
        } catch {
            return .failed(host: .wezterm, message: "WezTerm 跳转失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func jumpToKitty(
        windowId: String,
        listenOn: String?
    ) async -> HostJumpOutcome {
        guard let exe = backend.resolveExecutable(named: "kitten", candidates: Self.kittyCandidates) else {
            return .failed(host: .kitty, message: "未找到 kitten CLI。")
        }
        var args = ["@"]
        if let listen = listenOn?.nonEmptyTrimmed {
            args += ["--to", listen]
        }
        args += ["focus-window", "--match", "id:\(windowId)"]

        do {
            let res = try await backend.runCLI(
                executable: exe,
                arguments: args,
                environmentOverrides: [:],
                timeout: 5
            )
            _ = await backend.activateApplication(bundleIdentifier: "net.kovidgoyal.kitty")
            if res.exitCode != 0 {
                return .jumped(
                    host: .kitty,
                    detail: "kitten \(args.joined(separator: " "))",
                    warning: "已激活 kitty，但窗口聚焦未生效（请确认 kitty.conf 已开启 allow_remote_control）。"
                )
            }
            return .jumped(host: .kitty, detail: "kitten \(args.joined(separator: " "))")
        } catch {
            return .failed(host: .kitty, message: "kitty 跳转失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func jumpToEditor(
        kind: DeckHostKind,
        cliName: String,
        candidates: [String],
        reuseFlag: String?,
        workspacePath: String?
    ) async -> HostJumpOutcome {
        guard let rawPath = workspacePath?.nonEmptyTrimmed else {
            if let bundleId = kind.bundleIdentifier,
               await backend.activateApplication(bundleIdentifier: bundleId) {
                return .jumped(host: kind, detail: "activate \(bundleId)")
            }
            return .failed(host: kind, message: "缺少工作区路径，无法定位 \(kind.displayName) 窗口。")
        }
        let normalized = DeckProject.normalizePath(rawPath)
        guard let exe = backend.resolveExecutable(named: cliName, candidates: candidates) else {
            if let bundleId = kind.bundleIdentifier,
               await backend.openURL(URL(fileURLWithPath: normalized), applicationBundleIdentifier: bundleId) {
                return .jumped(host: kind, detail: "open \(normalized) in \(bundleId)")
            }
            return .failed(host: kind, message: "未找到 \(cliName) 公开 CLI。")
        }

        var args: [String] = []
        if let reuseFlag {
            args.append(reuseFlag)
        }
        args.append(normalized)

        do {
            let res = try await backend.runCLI(
                executable: exe,
                arguments: args,
                environmentOverrides: [:],
                timeout: 8
            )
            if let bundleId = kind.bundleIdentifier {
                _ = await backend.activateApplication(bundleIdentifier: bundleId)
            }
            guard res.exitCode == 0 else {
                let err = res.stderr.nonEmptyTrimmed ?? "退出码 \(res.exitCode)"
                return .failed(host: kind, message: "\(kind.displayName) CLI 聚焦失败：\(err)")
            }
            return .jumped(host: kind, detail: "\(cliName) \(args.joined(separator: " "))")
        } catch {
            return .failed(host: kind, message: "\(kind.displayName) 跳转失败：\(error.localizedDescription)")
        }
    }

    // MARK: - CLI Discovery Candidates

    private static func t3Candidates() -> [String] {
        T3Paths.cliCandidates()
    }

    private static func codexCandidates() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex"
        ]
    }

    private static let tmuxCandidates = [
        "/opt/homebrew/bin/tmux",
        "/usr/local/bin/tmux",
        "/usr/bin/tmux"
    ]

    private static let cmuxCandidates = [
        "/opt/homebrew/bin/cmux",
        "/usr/local/bin/cmux",
        "/Applications/cmux.app/Contents/Resources/bin/cmux",
        "/Applications/cmux.app/Contents/MacOS/cmux"
    ]

    static let weztermCandidates = [
        "/opt/homebrew/bin/wezterm",
        "/usr/local/bin/wezterm",
        "/Applications/WezTerm.app/Contents/MacOS/wezterm"
    ]

    static let kittyCandidates = [
        "/opt/homebrew/bin/kitten",
        "/usr/local/bin/kitten",
        "/Applications/kitty.app/Contents/MacOS/kitten"
    ]

    private static let vscodeCandidates = [
        "/opt/homebrew/bin/code",
        "/usr/local/bin/code",
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
        "/Applications/Visual Studio Code - Insiders.app/Contents/Resources/app/bin/code-insiders"
    ]

    private static func cursorCandidates() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.cursor/bin/cursor",
            "/opt/homebrew/bin/cursor",
            "/usr/local/bin/cursor",
            "/Applications/Cursor.app/Contents/Resources/app/bin/cursor"
        ]
    }

    private static let zedCandidates = [
        "/opt/homebrew/bin/zed",
        "/usr/local/bin/zed",
        "/Applications/Zed.app/Contents/MacOS/cli"
    ]
}

// MARK: - Production macOS Execution Backend (Zero AppleScript)

public struct MacHostExecutionBackend: HostExecutionBackend {
    public init() {}

    public func resolveExecutable(named name: String, candidates: [String]) -> String? {
        let fm = FileManager.default
        for raw in candidates {
            let expanded = (raw as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }
        for dir in SubprocessRunner.defaultSearchDirectories(prependDefaults: true) {
            let candidate = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
                .appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public func runCLI(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) async throws -> HostCommandResult {
        let output = try await SubprocessRunner.runAsync(
            executable: executable,
            arguments: arguments,
            environmentOverrides: environmentOverrides,
            timeout: timeout
        )
        if output.timedOut {
            return HostCommandResult(exitCode: -1, stdout: "", stderr: "CLI 调用超时（\(Int(timeout))s）")
        }
        return HostCommandResult(
            exitCode: output.exitCode,
            stdout: output.stdoutString,
            stderr: output.stderrString
        )
    }

    @MainActor
    public func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool {
        if let bundleId = applicationBundleIdentifier?.nonEmptyTrimmed {
            guard let appURL = Self.resolveAppURL(bundleIdentifier: bundleId) else {
                return false
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                return true
            } catch {
                return false
            }
        }
        return NSWorkspace.shared.open(url)
    }

    @MainActor
    public func activateApplication(bundleIdentifier: String) async -> Bool {
        if let running = Self.findRunningApp(bundleIdentifier: bundleIdentifier) {
            running.unhide()
            if let appURL = running.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil {
                    return true
                }
            }
            return running.activate()
        }
        if let appURL = Self.resolveAppURL(bundleIdentifier: bundleIdentifier) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            return (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil
        }
        return false
    }

    @MainActor
    public func activateApplication(pid: Int) async -> Bool {
        var current = pid
        var visited = Set<Int>()
        var depth = 0
        while current > 1 && depth < 12 && visited.insert(current).inserted {
            if let running = NSRunningApplication(processIdentifier: pid_t(current)),
               let bundleId = running.bundleIdentifier {
                return await activateApplication(bundleIdentifier: bundleId)
            }
            var kinfo = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(current)]
            guard sysctl(&mib, 4, &kinfo, &size, nil, 0) == 0, size > 0 else {
                break
            }
            let nextPID = Int(kinfo.kp_eproc.e_ppid)
            if nextPID <= 1 || nextPID == current { break }
            current = nextPID
            depth += 1
        }
        return false
    }

    @MainActor
    private static func findRunningApp(bundleIdentifier: String) -> NSRunningApplication? {
        if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            return exact
        }
        if T3Paths.matchesT3BundleIdentifier(bundleIdentifier) {
            return NSWorkspace.shared.runningApplications.first {
                T3Paths.matchesT3BundleIdentifier($0.bundleIdentifier)
                    || T3Paths.matchesT3AppName($0.localizedName)
            }
        }
        return NSWorkspace.shared.runningApplications.first {
            ($0.bundleIdentifier ?? "").hasPrefix(bundleIdentifier + ".")
        }
    }

    @MainActor
    private static func resolveAppURL(bundleIdentifier: String) -> URL? {
        if let running = findRunningApp(bundleIdentifier: bundleIdentifier),
           let url = running.bundleURL {
            return url
        }
        if T3Paths.matchesT3BundleIdentifier(bundleIdentifier) {
            return T3Paths.resolveAppBundleURL()
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }
}
