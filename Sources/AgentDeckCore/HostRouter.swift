import AppKit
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
    @MainActor func resolveApplicationBundleIdentifier(forPID pid: Int) -> String?
}

public extension HostExecutionBackend {
    @MainActor func resolveApplicationBundleIdentifier(forPID pid: Int) -> String? { nil }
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
    public struct TmuxClient: Equatable, Sendable {
        public let name: String
        public let session: String
        public let pid: Int?

        public init(name: String, session: String, pid: Int?) {
            self.name = name
            self.session = session
            self.pid = pid
        }
    }

    private let backend: any HostExecutionBackend
    private let t3ExecutableProvider: (@Sendable () -> String?)?

    public init(
        backend: any HostExecutionBackend = MacHostExecutionBackend(),
        t3Executable: String? = nil,
        t3ExecutableProvider: (@Sendable () -> String?)? = nil
    ) {
        self.backend = backend
        if let t3ExecutableProvider {
            self.t3ExecutableProvider = t3ExecutableProvider
        } else if let t3Executable = t3Executable?.nonEmptyTrimmed {
            self.t3ExecutableProvider = { t3Executable }
        } else {
            self.t3ExecutableProvider = nil
        }
    }

    public init(
        backend: any HostExecutionBackend = MacHostExecutionBackend(),
        t3Host: T3HostAdapter
    ) {
        self.init(backend: backend, t3ExecutableProvider: { t3Host.resolvedCLIExecutable })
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
            return await jumpToEditor(kind: .vscode, workspacePath: workspacePath ?? session.workspacePath)

        case .cursor(let workspacePath):
            return await jumpToEditor(kind: .cursor, workspacePath: workspacePath ?? session.workspacePath)

        case .zed(let workspacePath):
            return await jumpToEditor(kind: .zed, workspacePath: workspacePath ?? session.workspacePath)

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
            guard let exe = resolveCLI(for: .t3) else {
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
                if let bundleId = DeckHostKind.t3.bundleIdentifier {
                    _ = await backend.activateApplication(bundleIdentifier: bundleId)
                }
                return .jumped(host: .t3, detail: "t3 app \(normalized)")
            } catch {
                return .failed(host: .t3, message: "t3 app 执行失败：\(error.localizedDescription)")
            }

        case .codexDesktop:
            let codexBundleId = DeckHostKind.codexDesktop.bundleIdentifier
            if let exe = resolveCLI(for: .codexDesktop) {
                do {
                    let res = try await backend.runCLI(
                        executable: exe,
                        arguments: ["app", normalized],
                        environmentOverrides: [:],
                        timeout: 8
                    )
                    if res.exitCode == 0 {
                        if let codexBundleId {
                            _ = await backend.activateApplication(bundleIdentifier: codexBundleId)
                        }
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
               await backend.openURL(url, applicationBundleIdentifier: codexBundleId) {
                return .jumped(host: .codexDesktop, detail: url.absoluteString)
            }
            return .failed(host: .codexDesktop, message: "未能打开 Codex Desktop 工作区。")

        case .vscode, .cursor, .zed:
            return await jumpToEditor(kind: preferredHost, workspacePath: normalized)

        case .terminalApp, .iterm2, .ghostty, .unknownTerminal, .observer:
            return .statusOnly(hostName: preferredHost.displayName, message: DeckHost.statusOnlyHint)

        case .tmux, .cmux, .wezterm, .kitty:
            return .failed(host: preferredHost, message: "\(preferredHost.displayName) 暂未绑定空工作区新建动作。")
        }
    }

    // MARK: - Specific Host Handlers

    private func resolveCLI(for kind: DeckHostKind) -> String? {
        if kind == .t3, let override = t3ExecutableProvider?()?.nonEmptyTrimmed {
            return override
        }
        guard let cli = kind.descriptor.cli else { return nil }
        return backend.resolveExecutable(named: cli.binaryName, candidates: cli.candidatePaths())
    }

    @MainActor
    private func jumpToT3(
        identity: T3ThreadIdentity,
        fallbackWorkspace: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        guard t3Enabled else {
            return .failed(host: .t3, message: "T3 集成已关闭。")
        }
        let t3BundleId = DeckHostKind.t3.bundleIdentifier
        if let deepLink = identity.deepLink,
           let url = URL(string: deepLink),
           await backend.openURL(url, applicationBundleIdentifier: t3BundleId) {
            return .jumped(host: .t3, detail: deepLink)
        }
        if let workspace = identity.preferredWorkspacePath ?? fallbackWorkspace?.nonEmptyTrimmed {
            return await openNewSessionInHost(workspacePath: workspace, preferredHost: .t3, t3Enabled: true)
        }
        if let t3BundleId, await backend.activateApplication(bundleIdentifier: t3BundleId) {
            return .jumped(host: .t3, detail: "activate \(t3BundleId)")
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
           await backend.openURL(url, applicationBundleIdentifier: DeckHostKind.codexDesktop.bundleIdentifier) {
            return .jumped(host: .codexDesktop, detail: url.absoluteString)
        }
        if let workspace = fallbackWorkspace?.nonEmptyTrimmed {
            return await openNewSessionInHost(workspacePath: workspace, preferredHost: .codexDesktop, t3Enabled: false)
        }
        return .failed(host: .codexDesktop, message: "未能跳转到 Codex Desktop 会话。")
    }

    /// Chooses a single attached tmux client to focus/switch instead of switching every attached client.
    /// Preference order:
    /// 1. Client already attached to `targetSessionName` AND matching `outerAppBundleId`
    /// 2. Client already attached to `targetSessionName` (avoids disrupting other sessions)
    /// 3. Client matching `outerAppBundleId`
    /// 4. First attached client
    public static func selectTmuxClient(
        clients: [TmuxClient],
        targetSessionName: String?,
        outerAppBundleId: String?,
        bundleIdentifierForPID: (Int) -> String?
    ) -> (client: TmuxClient, matchedBundleId: String?)? {
        guard !clients.isEmpty else { return nil }
        let normalizedOuter = outerAppBundleId?.nonEmptyTrimmed

        func bundleMatchesOuter(_ candidate: String?, outer: String) -> Bool {
            guard let candidate = candidate?.nonEmptyTrimmed else { return false }
            if candidate == outer {
                return true
            }
            if let descriptor = HostDescriptor.descriptor(matchingBundleIdentifier: outer) {
                return descriptor.matchesBundleIdentifier(candidate)
            }
            return false
        }

        let annotated: [(client: TmuxClient, bundleId: String?)] = clients.map { client in
            let bundleId = client.pid.flatMap(bundleIdentifierForPID)?.nonEmptyTrimmed
            return (client, bundleId)
        }

        if let target = targetSessionName?.nonEmptyTrimmed {
            if let outer = normalizedOuter,
               let exact = annotated.first(where: { $0.client.session == target && bundleMatchesOuter($0.bundleId, outer: outer) }) {
                return (exact.client, exact.bundleId)
            }
            if let onSession = annotated.first(where: { $0.client.session == target }) {
                return (onSession.client, onSession.bundleId)
            }
        }
        if let outer = normalizedOuter,
           let matchingOuter = annotated.first(where: { bundleMatchesOuter($0.bundleId, outer: outer) }) {
            return (matchingOuter.client, matchingOuter.bundleId)
        }
        let fallback = annotated[0]
        return (fallback.client, fallback.bundleId)
    }

    @MainActor
    private func jumpToTmux(
        paneId: String,
        socketPath: String?,
        outerAppBundleId: String?
    ) async -> HostJumpOutcome {
        guard let exe = resolveCLI(for: .tmux) else {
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

            var clients: [TmuxClient] = []
            let clientsRes = try await backend.runCLI(
                executable: exe,
                arguments: prefix + ["list-clients", "-F", "#{client_name}\t#{client_session}\t#{client_pid}"],
                environmentOverrides: [:],
                timeout: 4
            )
            if clientsRes.exitCode == 0 {
                for rawLine in clientsRes.stdout.split(whereSeparator: \.isNewline) {
                    let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
                    guard cols.count >= 2,
                          let clientName = String(cols[0]).nonEmptyTrimmed,
                          let clientSession = String(cols[1]).nonEmptyTrimmed else { continue }
                    let clientPID = cols.count >= 3 ? Int(cols[2].trimmingCharacters(in: .whitespaces)) : nil
                    clients.append(TmuxClient(name: clientName, session: clientSession, pid: clientPID))
                }
            }

            let selected = Self.selectTmuxClient(
                clients: clients,
                targetSessionName: targetSessionName,
                outerAppBundleId: outerAppBundleId,
                bundleIdentifierForPID: { backend.resolveApplicationBundleIdentifier(forPID: $0) }
            )

            // Batch window selection, pane selection, and (at most one) client switch into a single tmux command.
            let windowTarget = targetWindowId ?? paneId
            var batchedArgs = prefix + [
                "select-window", "-t", windowTarget,
                ";",
                "select-pane", "-t", paneId
            ]
            if let targetSessionName,
               let chosenClient = selected?.client,
               chosenClient.session != targetSessionName {
                batchedArgs += [";", "switch-client", "-c", chosenClient.name, "-t", targetSessionName]
            }

            let batchRes = try await backend.runCLI(
                executable: exe,
                arguments: batchedArgs,
                environmentOverrides: [:],
                timeout: 4
            )
            guard batchRes.exitCode == 0 else {
                let err = batchRes.stderr.nonEmptyTrimmed ?? "退出码 \(batchRes.exitCode)"
                return .failed(host: .tmux, message: "tmux 切换窗格失败：\(err)")
            }

            if let matchedBundle = selected?.matchedBundleId {
                _ = await backend.activateApplication(bundleIdentifier: matchedBundle)
            } else if let outerBundle = outerAppBundleId?.nonEmptyTrimmed {
                _ = await backend.activateApplication(bundleIdentifier: outerBundle)
            } else if let clientPID = selected?.client.pid {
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
        guard let exe = resolveCLI(for: .cmux) else {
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
            if let bundleId = DeckHostKind.cmux.bundleIdentifier {
                _ = await backend.activateApplication(bundleIdentifier: bundleId)
            }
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
        guard let exe = resolveCLI(for: .wezterm) else {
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
            if let bundleId = DeckHostKind.wezterm.bundleIdentifier {
                _ = await backend.activateApplication(bundleIdentifier: bundleId)
            }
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
        guard let exe = resolveCLI(for: .kitty) else {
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
            if let bundleId = DeckHostKind.kitty.bundleIdentifier {
                _ = await backend.activateApplication(bundleIdentifier: bundleId)
            }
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
        workspacePath: String?
    ) async -> HostJumpOutcome {
        let descriptor = kind.descriptor
        guard let rawPath = workspacePath?.nonEmptyTrimmed else {
            if let bundleId = descriptor.primaryBundleIdentifier,
               await backend.activateApplication(bundleIdentifier: bundleId) {
                return .jumped(host: kind, detail: "activate \(bundleId)")
            }
            return .failed(host: kind, message: "缺少工作区路径，无法定位 \(descriptor.displayName) 窗口。")
        }
        let normalized = DeckProject.normalizePath(rawPath)
        guard let cli = descriptor.cli,
              let exe = resolveCLI(for: kind) else {
            if let bundleId = descriptor.primaryBundleIdentifier,
               await backend.openURL(URL(fileURLWithPath: normalized), applicationBundleIdentifier: bundleId) {
                return .jumped(host: kind, detail: "open \(normalized) in \(bundleId)")
            }
            let missingName = descriptor.cli?.binaryName ?? descriptor.displayName
            return .failed(host: kind, message: "未找到 \(missingName) 公开 CLI。")
        }

        var args: [String] = []
        if let reuseFlag = cli.editorReuseFlag {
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
            if let bundleId = descriptor.primaryBundleIdentifier {
                _ = await backend.activateApplication(bundleIdentifier: bundleId)
            }
            guard res.exitCode == 0 else {
                let err = res.stderr.nonEmptyTrimmed ?? "退出码 \(res.exitCode)"
                return .failed(host: kind, message: "\(descriptor.displayName) CLI 聚焦失败：\(err)")
            }
            return .jumped(host: kind, detail: "\(cli.binaryName) \(args.joined(separator: " "))")
        } catch {
            return .failed(host: kind, message: "\(descriptor.displayName) 跳转失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - Production macOS Execution Backend (Zero AppleScript)

public struct MacHostExecutionBackend: HostExecutionBackend {
    public init() {}

    public func resolveExecutable(named name: String, candidates: [String]) -> String? {
        ExecutableLocator.resolve(
            name: name,
            candidates: candidates,
            prependDefaultSearchDirectories: true
        )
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
        await Self.activateApplication(
            bundleIdentifier: bundleIdentifier,
            fallbackAppURL: nil,
            waitUntilFrontmost: false
        )
    }

    @MainActor
    static func activateApplication(
        bundleIdentifier: String,
        fallbackAppURL: URL? = nil,
        waitUntilFrontmost: Bool = false
    ) async -> Bool {
        if waitUntilFrontmost,
           isApplicationFrontmost(bundleIdentifier: bundleIdentifier),
           findRunningApp(bundleIdentifier: bundleIdentifier)?.isHidden != true {
            return true
        }
        let running = findRunningApp(bundleIdentifier: bundleIdentifier)
        let wasRunning = running != nil
        var launchedOrActivated = false
        if let running {
            running.unhide()
            if let appURL = running.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil {
                    launchedOrActivated = true
                }
            }
            if !launchedOrActivated {
                launchedOrActivated = running.activate()
            }
        } else if let appURL = fallbackAppURL ?? resolveAppURL(bundleIdentifier: bundleIdentifier) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            launchedOrActivated = (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)) != nil
        } else {
            return false
        }

        guard waitUntilFrontmost else {
            return launchedOrActivated
        }
        let maxWaitMs = wasRunning ? 700 : 1500
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(maxWaitMs))
        while !isApplicationFrontmost(bundleIdentifier: bundleIdentifier) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if isApplicationFrontmost(bundleIdentifier: bundleIdentifier) {
            try? await Task.sleep(for: .milliseconds(55))
        }
        return isApplicationFrontmost(bundleIdentifier: bundleIdentifier)
    }

    @MainActor
    public func resolveApplicationBundleIdentifier(forPID pid: Int) -> String? {
        var targetBundleId: String?
        DarwinProcessAncestry.walk(startingAt: pid, maxDepth: 12) { current in
            if let running = NSRunningApplication(processIdentifier: pid_t(current)),
               let bundleId = running.bundleIdentifier?.nonEmptyTrimmed {
                targetBundleId = bundleId
                return nil
            }
            return DarwinProcessAncestry.parentPID(of: current)
        }
        return targetBundleId
    }

    @MainActor
    public func activateApplication(pid: Int) async -> Bool {
        guard let targetBundleId = resolveApplicationBundleIdentifier(forPID: pid) else { return false }
        return await activateApplication(bundleIdentifier: targetBundleId)
    }

    @MainActor
    static func matchesApplication(_ app: NSRunningApplication, bundleIdentifier: String) -> Bool {
        if app.bundleIdentifier == bundleIdentifier {
            return true
        }
        if let descriptor = HostDescriptor.descriptor(matchingBundleIdentifier: bundleIdentifier) {
            if descriptor.matchesBundleIdentifier(app.bundleIdentifier)
                || descriptor.matchesAppName(app.localizedName) {
                return true
            }
        }
        return (app.bundleIdentifier ?? "").hasPrefix(bundleIdentifier + ".")
    }

    @MainActor
    static func findRunningApp(bundleIdentifier: String) -> NSRunningApplication? {
        if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            return exact
        }
        return NSWorkspace.shared.runningApplications.first {
            matchesApplication($0, bundleIdentifier: bundleIdentifier)
        }
    }

    @MainActor
    static func isApplicationFrontmost(bundleIdentifier: String) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return matchesApplication(front, bundleIdentifier: bundleIdentifier)
    }

    @MainActor
    static func resolveAppURL(bundleIdentifier: String) -> URL? {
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
