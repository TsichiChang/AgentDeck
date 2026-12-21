import Combine
import Darwin
import Foundation

public enum HarnessHealthStatus: String, Codable, CaseIterable, Sendable {
    case installed = "installed"
    case notInstalled = "not_installed"
    case outdated = "outdated"
    case partial = "partial"
    case conflict = "conflict"
    case invalidConfig = "invalid_config"

    public var title: String {
        switch self {
        case .installed: "已接入"
        case .notInstalled: "未配置"
        case .outdated: "需更新"
        case .partial: "部分接入"
        case .conflict: "配置冲突"
        case .invalidConfig: "配置损坏"
        }
    }
}

public enum HarnessFileAction: String, Codable, Sendable {
    case create
    case update
    case delete
    case noop
    case skip

    public var title: String {
        switch self {
        case .create: "新建"
        case .update: "更新"
        case .delete: "删除"
        case .noop: "无变更"
        case .skip: "跳过"
        }
    }
}

public struct HarnessConfigDirState: Codable, Equatable, Sendable {
    public let path: String
    public let exists: Bool
}

public struct HarnessFileInspection: Codable, Equatable, Sendable {
    public let role: String
    public let path: String
    public let exists: Bool
    public let status: HarnessHealthStatus
    public let hasManagedConfig: Bool
    public let reason: String?
    public let manualGuidance: String?
}

public struct HarnessIssueDetail: Codable, Equatable, Sendable {
    public let role: String?
    public let path: String
    public let reason: String?
    public let manualGuidance: String?
}

public struct HarnessInspection: Codable, Equatable, Identifiable, Sendable {
    public var id: DeckHarness { harness }
    public let harness: DeckHarness
    public let executablePath: String?
    public let configDirs: [HarnessConfigDirState]
    public let hasConfigDir: Bool
    public let defaultSelected: Bool
    public let status: HarnessHealthStatus
    public let hasManagedConfig: Bool
    public let files: [HarnessFileInspection]
    public let conflicts: [HarnessIssueDetail]
    public let invalidFiles: [HarnessIssueDetail]
    public let manualGuidance: [String]
}

public struct HarnessEnvironmentReport: Codable, Equatable, Sendable {
    public struct RepoStatus: Codable, Equatable, Sendable {
        public let status: String
        public let repoDir: String
        public let hasNodeModules: Bool
        public let hasValidators: Bool
    }

    public let repo: RepoStatus
    public let nodePath: String
    public let bunPath: String?
    public let runtime: String
    public let sync: Bool
    public let harnesses: [HarnessInspection]
}

public struct HarnessPlannedFile: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(harness.rawValue):\(role):\(path)" }
    public let harness: DeckHarness
    public let role: String
    public let path: String
    public let exists: Bool
    public let action: HarnessFileAction
    public let status: String
    public let summary: String?
    public let content: String?
    public let reason: String?
    public let manualGuidance: String?
}

public struct HarnessOperationPlan: Codable, Equatable, Sendable {
    public let operation: String
    public let homeDir: String
    public let repoDir: String
    public let backupDir: String
    public let files: [HarnessPlannedFile]
    public let hasChanges: Bool
    public let needsBackup: Bool
    public let hasConflicts: Bool
    public let hasErrors: Bool
}

public struct HarnessBackupRecord: Codable, Equatable, Sendable {
    public let sourcePath: String
    public let backupPath: String
}

public struct HarnessApplyOutcome: Codable, Equatable, Sendable {
    public struct AppliedSummary: Codable, Equatable, Sendable {
        public let operation: String
        public let dryRun: Bool
        public let backupDir: String?
        public let backups: [HarnessBackupRecord]
        public let created: [HarnessPlannedFile]
        public let updated: [HarnessPlannedFile]
        public let deleted: [HarnessPlannedFile]
        public let skipped: [HarnessPlannedFile]
    }

    public let plan: HarnessOperationPlan
    public let applied: AppliedSummary
    public let inspection: HarnessEnvironmentReport
}

public protocol AgentMonitorSetupServing: Sendable {
    func inspect(harnesses: [DeckHarness]) async throws -> HarnessEnvironmentReport
    func planSetup(harnesses: [DeckHarness], sync: Bool) async throws -> HarnessOperationPlan
    func applySetup(harnesses: [DeckHarness], sync: Bool) async throws -> HarnessApplyOutcome
    func planUninstall(harnesses: [DeckHarness]) async throws -> HarnessOperationPlan
    func applyUninstall(harnesses: [DeckHarness]) async throws -> HarnessApplyOutcome
}

public struct AgentMonitorSetupService: AgentMonitorSetupServing, Sendable {
    public struct Configuration: Sendable {
        public var runtimeSync: AgentMonitorRuntimeSync
        public var homeDir: String
        public var isolateEnvironment: Bool
        public var pathEnvOverride: String?
        public var nodeOverride: ResolvedNodeRuntime?
        public var probeLoginShellPath: Bool

        public init(
            runtimeSync: AgentMonitorRuntimeSync = .init(),
            homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
            isolateEnvironment: Bool = false,
            pathEnvOverride: String? = nil,
            nodeOverride: ResolvedNodeRuntime? = nil,
            probeLoginShellPath: Bool = true
        ) {
            self.runtimeSync = runtimeSync
            self.homeDir = homeDir
            self.isolateEnvironment = isolateEnvironment
            self.pathEnvOverride = pathEnvOverride
            self.nodeOverride = nodeOverride
            self.probeLoginShellPath = probeLoginShellPath
        }
    }

    private struct RPCRequest: Encodable, Sendable {
        let action: String
        let homeDir: String
        let repoDir: String
        let nodePath: String
        let pathEnv: String
        let harnesses: [String]
        let runtime: String
        let sync: Bool
        let isolateEnv: Bool
    }

    private let configuration: Configuration

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    public func inspect(harnesses: [DeckHarness] = DeckHarness.allCases) async throws -> HarnessEnvironmentReport {
        try await invokeRPC(action: "inspect", harnesses: harnesses, sync: false)
    }

    public func planSetup(harnesses: [DeckHarness] = DeckHarness.allCases, sync: Bool = false) async throws -> HarnessOperationPlan {
        try await invokeRPC(action: "plan-setup", harnesses: harnesses, sync: sync)
    }

    public func applySetup(harnesses: [DeckHarness] = DeckHarness.allCases, sync: Bool = false) async throws -> HarnessApplyOutcome {
        try await invokeRPC(action: "apply-setup", harnesses: harnesses, sync: sync)
    }

    public func planUninstall(harnesses: [DeckHarness] = DeckHarness.allCases) async throws -> HarnessOperationPlan {
        try await invokeRPC(action: "plan-uninstall", harnesses: harnesses, sync: false)
    }

    public func applyUninstall(harnesses: [DeckHarness] = DeckHarness.allCases) async throws -> HarnessApplyOutcome {
        try await invokeRPC(action: "apply-uninstall", harnesses: harnesses, sync: false)
    }

    private func invokeRPC<Response: Decodable & Sendable>(
        action: String,
        harnesses: [DeckHarness],
        sync: Bool
    ) async throws -> Response {
        let cfg = configuration
        return try await Task.detached(priority: .userInitiated) {
            try Self.runRPCSync(cfg: cfg, action: action, harnesses: harnesses, sync: sync)
        }.value
    }

    private static func runRPCSync<Response: Decodable>(
        cfg: Configuration,
        action: String,
        harnesses: [DeckHarness],
        sync: Bool
    ) throws -> Response {
        let synced = try cfg.runtimeSync.syncIfNeeded()
        let resolvedNode = cfg.nodeOverride ?? NodeRuntimeResolver.resolve(
            homeDir: cfg.homeDir,
            probeLoginShellPath: cfg.probeLoginShellPath
        )
        guard let node = resolvedNode else {
            throw AgentMonitorRuntimeError(
                message: "未检测到 Node.js (>= 22.5 / 推荐 24+)，无法执行 Harness 配置检测。"
            )
        }

        let effectivePath = cfg.pathEnvOverride ?? node.mergedPathEnv
        let payload = RPCRequest(
            action: action,
            homeDir: cfg.homeDir,
            repoDir: synced.runtimeDirectory.path,
            nodePath: node.executablePath,
            pathEnv: effectivePath,
            harnesses: (harnesses.isEmpty ? DeckHarness.allCases : harnesses).map(\.rawValue),
            runtime: "node",
            sync: sync,
            isolateEnv: cfg.isolateEnvironment
        )
        let requestData = try JSONEncoder().encode(payload)
        let hostScript = synced.runtimeDirectory.appendingPathComponent("agentdeck-monitor-host.mjs").path

        var args: [String] = []
        if node.requiresNoWarningsFlag {
            args.append("--no-warnings")
        }
        args.append(contentsOf: [hostScript, "setup-rpc"])

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("agentdeck-setup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDir) }

        let stdinURL = tempDir.appendingPathComponent("stdin.json")
        let stdoutURL = tempDir.appendingPathComponent("stdout.json")
        let stderrURL = tempDir.appendingPathComponent("stderr.txt")
        try requestData.write(to: stdinURL)
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)

        let inHandle = try FileHandle(forReadingFrom: stdinURL)
        let outHandle = try FileHandle(forWritingTo: stdoutURL)
        let errHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? inHandle.close()
            try? outHandle.close()
            try? errHandle.close()
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: node.executablePath)
        proc.arguments = args
        proc.currentDirectoryURL = synced.runtimeDirectory
        var env = cfg.isolateEnvironment ? [String: String]() : ProcessInfo.processInfo.environment
        env["HOME"] = cfg.homeDir
        env["PATH"] = effectivePath
        env["NO_COLOR"] = "1"
        proc.environment = env
        proc.standardInput = inHandle
        proc.standardOutput = outHandle
        proc.standardError = errHandle

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        try proc.run()
        if done.wait(timeout: .now() + 10.0) == .timedOut {
            proc.terminate()
            let pid = proc.processIdentifier
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
            throw AgentMonitorRuntimeError(message: "Harness 配置操作超时。")
        }

        let outData = try Data(contentsOf: stdoutURL)
        if proc.terminationStatus != 0 {
            let errText = String(decoding: (try? Data(contentsOf: stderrURL)) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentMonitorRuntimeError(
                message: errText.isEmpty ? "Harness 配置操作失败（退出码 \(proc.terminationStatus)）。" : errText
            )
        }
        return try JSONDecoder().decode(Response.self, from: outData)
    }
}

@MainActor
public final class HarnessOnboardingController: ObservableObject {
    @Published public private(set) var report: HarnessEnvironmentReport?
    @Published public private(set) var activePreviewPlan: HarnessOperationPlan?
    @Published public private(set) var activePreviewHarnesses: [DeckHarness] = []
    @Published public private(set) var lastBackupDirectory: String?
    @Published public private(set) var lastBackups: [HarnessBackupRecord] = []
    @Published public private(set) var isBusy = false
    @Published public var errorMessage: String?

    private let service: any AgentMonitorSetupServing

    public init(service: any AgentMonitorSetupServing = AgentMonitorSetupService()) {
        self.service = service
    }

    public var installedCount: Int {
        report?.harnesses.filter { $0.status == .installed }.count ?? 0
    }

    public func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            report = try await service.inspect(harnesses: DeckHarness.allCases)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func previewSetup(for harnesses: [DeckHarness] = DeckHarness.allCases) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            activePreviewHarnesses = harnesses
            activePreviewPlan = try await service.planSetup(harnesses: harnesses, sync: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func previewUninstall(for harnesses: [DeckHarness] = DeckHarness.allCases) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            activePreviewHarnesses = harnesses
            activePreviewPlan = try await service.planUninstall(harnesses: harnesses)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func dismissPreview() {
        activePreviewPlan = nil
        activePreviewHarnesses = []
    }

    public func confirmActivePreview() async {
        guard let plan = activePreviewPlan else { return }
        let targets = activePreviewHarnesses.isEmpty ? DeckHarness.allCases : activePreviewHarnesses
        if plan.operation == "uninstall" {
            await applyUninstall(for: targets)
        } else {
            await applySetup(for: targets)
        }
    }

    public func applySetup(for harnesses: [DeckHarness] = DeckHarness.allCases) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let outcome = try await service.applySetup(harnesses: harnesses, sync: false)
            report = outcome.inspection
            activePreviewPlan = nil
            activePreviewHarnesses = []
            if let backupDir = outcome.applied.backupDir {
                lastBackupDirectory = backupDir
                lastBackups = outcome.applied.backups
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func applyUninstall(for harnesses: [DeckHarness] = DeckHarness.allCases) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let outcome = try await service.applyUninstall(harnesses: harnesses)
            report = outcome.inspection
            activePreviewPlan = nil
            activePreviewHarnesses = []
            if let backupDir = outcome.applied.backupDir {
                lastBackupDirectory = backupDir
                lastBackups = outcome.applied.backups
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
