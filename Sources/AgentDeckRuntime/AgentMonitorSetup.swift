import AgentDeckDomain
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

    /// Tolerant decoding for forward-compatible Node setup-rpc schemas:
    /// unrecognized status strings degrade to `.outdated` instead of failing the whole report.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = HarnessHealthStatus(rawValue: raw) ?? .outdated
    }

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

    /// Tolerant decoding for forward-compatible Node setup-rpc schemas:
    /// unrecognized file actions fail-safe to `.skip`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = HarnessFileAction(rawValue: raw) ?? .skip
    }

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
    public let usesCLI: Bool?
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
    public fileprivate(set) var harnesses: [HarnessInspection]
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
    var harnessCatalog: HarnessCatalog { get }
    func inspect(harnesses: [DeckHarness]) async throws -> HarnessEnvironmentReport
    func planSetup(harnesses: [DeckHarness], sync: Bool) async throws -> HarnessOperationPlan
    func applySetup(harnesses: [DeckHarness], sync: Bool) async throws -> HarnessApplyOutcome
    func planUninstall(harnesses: [DeckHarness]) async throws -> HarnessOperationPlan
    func applyUninstall(harnesses: [DeckHarness]) async throws -> HarnessApplyOutcome
}

public extension AgentMonitorSetupServing {
    var harnessCatalog: HarnessCatalog { .bundledDefault }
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

    private let runtime: AgentMonitorRuntime
    private let options: AgentMonitorRuntime.SetupOptions

    public init(runtime: AgentMonitorRuntime, options: AgentMonitorRuntime.SetupOptions = .init()) {
        self.runtime = runtime
        self.options = options
    }

    public init(configuration: Configuration = .init()) {
        self.runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: configuration.runtimeSync,
                homeDir: configuration.homeDir,
                nodeOverride: configuration.nodeOverride,
                probeLoginShellPath: configuration.probeLoginShellPath
            )
        )
        self.options = AgentMonitorRuntime.SetupOptions(
            isolateEnvironment: configuration.isolateEnvironment,
            pathEnvOverride: configuration.pathEnvOverride
        )
    }

    public var harnessCatalog: HarnessCatalog {
        runtime.harnessCatalog
    }

    public func inspect(harnesses: [DeckHarness] = []) async throws -> HarnessEnvironmentReport {
        try await invokeRPC(action: "inspect", harnesses: harnesses, sync: false)
    }

    public func planSetup(harnesses: [DeckHarness] = [], sync: Bool = false) async throws -> HarnessOperationPlan {
        try await invokeRPC(action: "plan-setup", harnesses: harnesses, sync: sync)
    }

    public func applySetup(harnesses: [DeckHarness] = [], sync: Bool = false) async throws -> HarnessApplyOutcome {
        try await invokeRPC(action: "apply-setup", harnesses: harnesses, sync: sync)
    }

    public func planUninstall(harnesses: [DeckHarness] = []) async throws -> HarnessOperationPlan {
        try await invokeRPC(action: "plan-uninstall", harnesses: harnesses, sync: false)
    }

    public func applyUninstall(harnesses: [DeckHarness] = []) async throws -> HarnessApplyOutcome {
        try await invokeRPC(action: "apply-uninstall", harnesses: harnesses, sync: false)
    }

    private func invokeRPC<Response: Decodable & Sendable>(
        action: String,
        harnesses: [DeckHarness],
        sync: Bool
    ) async throws -> Response {
        try Task.checkCancellation()
        let prepared = try await runtime.prepareAsync()
        try Task.checkCancellation()

        let node = prepared.node
        let homeDir = runtime.configuration.homeDir
        let effectivePath = options.pathEnvOverride ?? node.mergedPathEnv
        let payload = RPCRequest(
            action: action,
            homeDir: homeDir,
            repoDir: prepared.runtimeDirectory.path,
            nodePath: node.executablePath,
            pathEnv: effectivePath,
            harnesses: harnesses.map(\.rawValue),
            runtime: "node",
            sync: sync,
            isolateEnv: options.isolateEnvironment
        )
        let requestData = try JSONEncoder().encode(payload)
        let hostScript = prepared.runtimeDirectory.appendingPathComponent("agentdeck-monitor-host.mjs").path

        var args: [String] = []
        if node.requiresNoWarningsFlag {
            args.append("--no-warnings")
        }
        args.append(contentsOf: [hostScript, "setup-rpc"])

        let baseEnv: [String: String]? = options.isolateEnvironment ? nil : ProcessInfo.processInfo.environment
        let envOverrides: [String: String] = [
            "HOME": homeDir,
            "PATH": effectivePath,
            "NO_COLOR": "1"
        ]
        // Event-driven off-cooperative-pool execution with structured cancellation (`SIGTERM` -> `SIGKILL`).
        let output = try await SubprocessRunner.runAsync(
            executable: node.executablePath,
            arguments: args,
            stdinData: requestData,
            currentDirectoryURL: prepared.runtimeDirectory,
            baseEnvironment: baseEnv,
            environmentOverrides: envOverrides,
            homeDirectory: homeDir,
            timeout: 10.0,
            isolateProcessGroup: true
        )
        if output.timedOut {
            throw AgentMonitorRuntimeError(message: "接入配置超时，请重试。")
        }
        if output.exitCode != 0 {
            let errText = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentMonitorRuntimeError(
                message: errText.isEmpty ? "接入配置失败（退出码 \(output.exitCode)）。" : errText
            )
        }
        return try JSONDecoder().decode(Response.self, from: output.stdout)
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

    public var harnessCatalog: HarnessCatalog {
        service.harnessCatalog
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
            report = try await service.inspect(harnesses: [])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func previewSetup(for harnesses: [DeckHarness] = []) async {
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

    public func previewUninstall(for harnesses: [DeckHarness] = []) async {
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
        let targets = activePreviewHarnesses
        if plan.operation == "uninstall" {
            await applyUninstall(for: targets)
        } else {
            await applySetup(for: targets)
        }
    }

    public func applySetup(for harnesses: [DeckHarness] = []) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            finish(try await service.applySetup(harnesses: harnesses, sync: false))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func applyUninstall(for harnesses: [DeckHarness] = []) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            finish(try await service.applyUninstall(harnesses: harnesses))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finish(_ outcome: HarnessApplyOutcome) {
        // A single-row operation returns only the inspected targets.
        var updated = outcome.inspection
        if let previous = report, updated.harnesses.count < previous.harnesses.count {
            let changed = updated.harnesses
            updated.harnesses = previous.harnesses.map { row in
                changed.first { $0.harness == row.harness } ?? row
            }
        }
        report = updated
        dismissPreview()
        lastBackupDirectory = outcome.applied.backupDir
        lastBackups = outcome.applied.backups
        if !outcome.applied.skipped.isEmpty {
            errorMessage = outcome.applied.skipped.map {
                "\($0.harness.displayName) 已跳过。\($0.reason ?? "请检查配置。")"
            }.joined(separator: "\n")
        }
    }
}
