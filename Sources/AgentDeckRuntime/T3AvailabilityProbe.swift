import AgentDeckDomain
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Centralized T3 Code Installation & Data Path Discovery

public enum T3Paths {
    public static var bundleIdentifier: String {
        DeckHostKind.t3.descriptor.primaryBundleIdentifier ?? ""
    }

    public static var candidateBundleIdentifiers: [String] {
        DeckHostKind.t3.descriptor.allBundleIdentifiers
    }

    public static func normalizePath(_ raw: String) -> String {
        DeckProject.normalizePath(raw)
    }

    public static func matchesT3BundleIdentifier(_ raw: String?) -> Bool {
        DeckHostKind.t3.descriptor.matchesBundleIdentifier(raw)
    }

    public static func matchesT3AppName(_ raw: String?) -> Bool {
        DeckHostKind.t3.descriptor.matchesAppName(raw)
    }

    public static func cliCandidates(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var list = DeckHostKind.t3.descriptor.cli?.candidatePaths(
            homeDirectory: homeDirectory,
            environment: environment
        ) ?? []
        var seen = Set(list)
        if let pathEnv = environment["PATH"]?.nonEmptyTrimmed {
            let binaryName = DeckHostKind.t3.descriptor.cli?.binaryName ?? "t3"
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                let candidate = normalizePath(
                    URL(fileURLWithPath: (String(dir) as NSString).expandingTildeInPath)
                        .appendingPathComponent(binaryName).path
                )
                if seen.insert(candidate).inserted {
                    list.append(candidate)
                }
            }
        }
        return list
    }

    public static func resolveCLIExecutable(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        explicitCandidates: [String]? = nil
    ) -> String? {
        if let explicitCandidates {
            return ExecutableLocator.resolve(
                name: "",
                candidates: explicitCandidates,
                environment: [:],
                homeDirectory: homeDirectory,
                includeDefaultSearchDirectories: false
            )
        }
        return ExecutableLocator.resolve(
            for: .t3,
            environment: environment,
            homeDirectory: homeDirectory,
            includeDefaultSearchDirectories: false
        )
    }

    public static func resolveAppBundleURL(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        applicationDirectories: [String]? = nil,
        systemAppResolver: (@Sendable ([String]) -> URL?)? = MacAppActivation.resolveSystemInstalledAppURL
    ) -> URL? {
        MacAppActivation.resolveAppBundleURL(
            for: DeckHostKind.t3.descriptor,
            homeDirectory: homeDirectory,
            applicationDirectories: applicationDirectories,
            systemAppResolver: systemAppResolver
        )
    }

    public static func userdataDirectoryPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let normalizedHome = normalizePath(homeDirectory)
        let base = environment["T3CODE_HOME"]?.nonEmptyTrimmed
            ?? URL(fileURLWithPath: normalizedHome).appendingPathComponent(".t3").path
        return normalizePath(URL(fileURLWithPath: base).appendingPathComponent("userdata").path)
    }

    public static func stateDatabasePath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        URL(fileURLWithPath: userdataDirectoryPath(homeDirectory: homeDirectory, environment: environment))
            .appendingPathComponent("statev2.sqlite").path
    }

    public static func environmentIdPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        URL(fileURLWithPath: userdataDirectoryPath(homeDirectory: homeDirectory, environment: environment))
            .appendingPathComponent("environment-id").path
    }

    public static func readEnvironmentId(at path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.nonEmptyTrimmed
    }
}

// MARK: - T3 Availability Snapshot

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

// MARK: - Thin External OS Port for T3HostAdapter

/// Thin OS/AppKit/HID/CLI boundary port for `T3HostAdapter`.
/// Local filesystem probing and strictly read-only `statev2.sqlite` snapshot reading stay concrete
/// inside `T3AvailabilityProbe` and `T3SQLiteStore` so tests substitute real temporary directories
/// and SQLite databases.
public protocol T3SystemBackend: Sendable {
    func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL?
    func isExecutableFile(atPath path: String) -> Bool
    func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput
    @MainActor func activateT3App(fallbackAppURL: URL?) async -> Bool
    @MainActor func isAccessibilityTrusted(prompt: Bool) -> Bool
    @MainActor func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool
}

public extension T3SystemBackend {
    func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? { nil }
    func isExecutableFile(atPath path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
}

/// Live macOS system backend delegating shared `NSWorkspace` lookup and activation to `MacAppActivation`.
public struct MacT3SystemBackend: T3SystemBackend {
    public init() {}

    public static func resolveSystemInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        MacAppActivation.resolveSystemInstalledAppURL(bundleIdentifiers: bundleIdentifiers)
    }

    public func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        MacAppActivation.resolveSystemInstalledAppURL(bundleIdentifiers: bundleIdentifiers)
    }

    public func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        try await SubprocessRunner.runAsync(
            executable: executable,
            arguments: arguments,
            stdinData: stdinData,
            timeout: timeout,
            gracePeriod: gracePeriod
        )
    }

    @MainActor
    public func activateT3App(fallbackAppURL: URL?) async -> Bool {
        await MacAppActivation.activateApplication(
            bundleIdentifier: T3Paths.bundleIdentifier,
            fallbackAppURL: fallbackAppURL,
            waitUntilFrontmost: true
        )
    }

    @MainActor
    public func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    @MainActor
    public func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(15))
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}

/// Pure no-op OS backend for isolated unit tests that must never touch `NSWorkspace`, spawn `t3`,
/// check real Accessibility state, or synthesize `CGEvent` keyboard shortcuts.
public struct NoopT3SystemBackend: T3SystemBackend {
    public init() {}

    public func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? { nil }
    public func isExecutableFile(atPath path: String) -> Bool { true }

    public func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        SubprocessOutput(exitCode: 0, stdout: Data("{}".utf8))
    }

    @MainActor public func activateT3App(fallbackAppURL: URL?) async -> Bool { true }
    @MainActor public func isAccessibilityTrusted(prompt: Bool) -> Bool { true }
    @MainActor public func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool { true }
}

// MARK: - T3 Local Installation & Path Probe

/// Detects local T3 Code CLI, `.app` bundle, userdata directory, `statev2.sqlite`, and `environment-id`.
public struct T3AvailabilityProbe: Sendable {
    private let homeDirectory: String
    private let environment: [String: String]?
    private let explicitUserdataDirectoryPath: String?
    private let explicitDatabasePath: String?
    private let pinnedExecutable: String?
    private let applicationDirectories: [String]?
    private let cliSearchPaths: [String]?
    private let staticAvailability: T3AvailabilitySnapshot?
    private let system: any T3SystemBackend

    public init(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String]? = nil,
        userdataDirectoryPath: String? = nil,
        stateDatabasePath: String? = nil,
        executable: String? = nil,
        applicationDirectories: [String]? = nil,
        cliSearchPaths: [String]? = nil,
        system: any T3SystemBackend = MacT3SystemBackend()
    ) {
        self.homeDirectory = T3Paths.normalizePath(homeDirectory)
        self.environment = environment
        self.explicitUserdataDirectoryPath = userdataDirectoryPath.map(T3Paths.normalizePath)
        self.explicitDatabasePath = stateDatabasePath.map(T3Paths.normalizePath)
        self.pinnedExecutable = executable.map(T3Paths.normalizePath)
        self.applicationDirectories = applicationDirectories
        self.cliSearchPaths = cliSearchPaths
        self.staticAvailability = nil
        self.system = system
    }

    init(
        staticAvailability: T3AvailabilitySnapshot,
        system: any T3SystemBackend
    ) {
        self.homeDirectory = "/nonexistent"
        self.environment = [:]
        self.explicitUserdataDirectoryPath = nil
        self.explicitDatabasePath = nil
        self.pinnedExecutable = staticAvailability.cliExecutablePath
        self.applicationDirectories = []
        self.cliSearchPaths = []
        self.staticAvailability = staticAvailability
        self.system = system
    }

    private var effectiveEnvironment: [String: String] {
        environment ?? ProcessInfo.processInfo.environment
    }

    public var userdataDirectoryPath: String {
        if let explicitUserdataDirectoryPath {
            return explicitUserdataDirectoryPath
        }
        if let explicitDatabasePath {
            return URL(fileURLWithPath: explicitDatabasePath).deletingLastPathComponent().path
        }
        return T3Paths.userdataDirectoryPath(homeDirectory: homeDirectory, environment: effectiveEnvironment)
    }

    public var databasePath: String {
        if let explicitDatabasePath {
            return explicitDatabasePath
        }
        return URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("statev2.sqlite").path
    }

    public var environmentIdPath: String {
        URL(fileURLWithPath: userdataDirectoryPath).appendingPathComponent("environment-id").path
    }

    public var executable: String {
        if let pinnedExecutable {
            return pinnedExecutable
        }
        let env = effectiveEnvironment
        let candidates = cliSearchPaths ?? T3Paths.cliCandidates(homeDirectory: homeDirectory, environment: env)
        return T3Paths.resolveCLIExecutable(
            homeDirectory: homeDirectory,
            environment: env,
            explicitCandidates: candidates
        ) ?? candidates.first ?? "/usr/local/bin/t3"
    }

    /// Returns the pinned `executable` override (when explicitly configured) or the resolved
    /// on-disk `t3` CLI path, returning `nil` if no executable was found.
    public var resolvedCLIExecutable: String? {
        if let pinnedExecutable {
            return pinnedExecutable
        }
        if let staticAvailability {
            return staticAvailability.cliExecutablePath
        }
        let env = effectiveEnvironment
        let candidates = cliSearchPaths ?? T3Paths.cliCandidates(homeDirectory: homeDirectory, environment: env)
        return T3Paths.resolveCLIExecutable(
            homeDirectory: homeDirectory,
            environment: env,
            explicitCandidates: candidates
        )
    }

    /// Sandboxed `.app` fallback URL used only when explicit `applicationDirectories` were pinned.
    public func sandboxFallbackAppBundleURL() -> URL? {
        applicationDirectories.flatMap { dirs in
            T3Paths.resolveAppBundleURL(
                homeDirectory: homeDirectory,
                applicationDirectories: dirs,
                systemAppResolver: nil
            )
        }
    }

    public func detectAvailability() -> T3AvailabilitySnapshot {
        if let staticAvailability {
            return staticAvailability
        }
        let fm = FileManager.default
        let env = effectiveEnvironment

        let effectiveCLICandidates: [String]? = {
            if let cliSearchPaths { return cliSearchPaths }
            if let pinnedExecutable { return [pinnedExecutable] }
            return nil
        }()
        let cliPath = T3Paths.resolveCLIExecutable(
            homeDirectory: homeDirectory,
            environment: env,
            explicitCandidates: effectiveCLICandidates
        )

        // When a caller pins explicit `applicationDirectories` (for sandboxed isolation), do not consult
        // system-wide LaunchServices or running apps on the host machine.
        let systemResolver: (@Sendable ([String]) -> URL?)? = applicationDirectories == nil
            ? { @Sendable [system] ids in system.resolveInstalledAppURL(bundleIdentifiers: ids) }
            : nil
        let appBundlePath = T3Paths.resolveAppBundleURL(
            homeDirectory: homeDirectory,
            applicationDirectories: applicationDirectories,
            systemAppResolver: systemResolver
        ).map { T3Paths.normalizePath($0.path) }

        let candidateUserdata = userdataDirectoryPath
        var isUserdataDir: ObjCBool = false
        let userdataExists = fm.fileExists(atPath: candidateUserdata, isDirectory: &isUserdataDir) && isUserdataDir.boolValue
        let candidateDB = databasePath
        let dbPath = fm.isReadableFile(atPath: candidateDB) ? candidateDB : nil
        let environmentId = T3Paths.readEnvironmentId(at: environmentIdPath)

        return T3AvailabilitySnapshot(
            cliExecutablePath: cliPath,
            appBundlePath: appBundlePath,
            userdataDirectoryPath: userdataExists ? candidateUserdata : nil,
            stateDatabasePath: dbPath,
            environmentId: environmentId
        )
    }
}
