import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Darwin
import Foundation
import SQLite3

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
        systemAppResolver: (@Sendable ([String]) -> URL?)? = MacT3SystemBackend.resolveSystemInstalledAppURL
    ) -> URL? {
        let fm = FileManager.default
        let normalizedHome = normalizePath(homeDirectory)

        if let systemAppResolver, let resolved = systemAppResolver(candidateBundleIdentifiers) {
            return URL(fileURLWithPath: normalizePath(resolved.path))
        }

        let appDirs = applicationDirectories ?? [
            "/Applications",
            URL(fileURLWithPath: normalizedHome).appendingPathComponent("Applications").path
        ]
        for dir in appDirs {
            let normalizedDir = normalizePath(dir)
            guard let items = try? fm.contentsOfDirectory(atPath: normalizedDir) else { continue }
            for item in items.sorted() where item.hasSuffix(".app") {
                let fullPath = URL(fileURLWithPath: normalizedDir).appendingPathComponent(item).path
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
                if matchesT3AppName(item) {
                    return URL(fileURLWithPath: normalizePath(fullPath))
                }
                let plistPath = URL(fileURLWithPath: fullPath).appendingPathComponent("Contents/Info.plist").path
                if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
                   let cfBundleId = dict["CFBundleIdentifier"] as? String,
                   matchesT3BundleIdentifier(cfBundleId) {
                    return URL(fileURLWithPath: normalizePath(fullPath))
                }
            }
        }
        return nil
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

// MARK: - T3 Value Models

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

public struct T3Failure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
}

public struct T3ActionReceipt: Equatable, Sendable {
    public var threadId: String?
    public var delivery: String?

    public init(threadId: String? = nil, delivery: String? = nil) {
        self.threadId = threadId?.nonEmptyTrimmed
        self.delivery = delivery?.nonEmptyTrimmed
    }
}

public struct T3IdentityMatch: Equatable, Sendable {
    public var nativeId: String
    public var identity: T3ThreadIdentity
    public var lastVisitedAt: Date?
    public var isArchived: Bool
    public var isDeleted: Bool

    public init(
        nativeId: String,
        identity: T3ThreadIdentity,
        lastVisitedAt: Date? = nil,
        isArchived: Bool = false,
        isDeleted: Bool = false
    ) {
        self.nativeId = nativeId
        self.identity = identity
        self.lastVisitedAt = lastVisitedAt
        self.isArchived = isArchived
        self.isDeleted = isDeleted
    }

    public var isActive: Bool {
        !isArchived && !isDeleted
    }
}

public struct T3IdentityCatalog: Equatable, Sendable {
    public var environmentId: String?
    private let byDriverAndNativeId: [String: T3IdentityMatch]
    private let byNativeId: [String: T3IdentityMatch]

    public static let empty = T3IdentityCatalog(environmentId: nil, matches: [])

    public init(environmentId: String?, matches: [T3IdentityMatch]) {
        self.environmentId = environmentId?.nonEmptyTrimmed
        var driverMap: [String: T3IdentityMatch] = [:]
        var plainMap: [String: T3IdentityMatch] = [:]
        // Prefer active (`!isArchived && !isDeleted`) matches over archived/deleted rows, preserving newest-first order within each tier.
        for match in matches {
            if let existingPlain = plainMap[match.nativeId] {
                if !existingPlain.isActive && match.isActive {
                    plainMap[match.nativeId] = match
                }
            } else {
                plainMap[match.nativeId] = match
            }
            if let driver = match.identity.driver?.lowercased() {
                let composite = "\(driver)|\(match.nativeId)"
                if let existingDriver = driverMap[composite] {
                    if !existingDriver.isActive && match.isActive {
                        driverMap[composite] = match
                    }
                } else {
                    driverMap[composite] = match
                }
            }
        }
        self.byDriverAndNativeId = driverMap
        self.byNativeId = plainMap
    }

    public func match(harness: DeckHarness, nativeSessionIDs: [String]) -> T3IdentityMatch? {
        let expectedDrivers = Self.expectedT3Drivers(for: harness)
        guard !expectedDrivers.isEmpty else { return nil }
        for rawId in nativeSessionIDs {
            guard let candidate = rawId.nonEmptyTrimmed else { continue }
            for driver in expectedDrivers {
                if let exact = byDriverAndNativeId["\(driver)|\(candidate)"] {
                    return exact
                }
            }
            if let fallback = byNativeId[candidate] {
                if let rowDriver = fallback.identity.driver?.lowercased(),
                   !rowDriver.isEmpty,
                   !expectedDrivers.contains(rowDriver) {
                    continue
                }
                return fallback
            }
        }
        return nil
    }

    public static func expectedT3Drivers(for harness: DeckHarness) -> [String] {
        guard harness.usesProcessHost else { return [] }
        return harness.hostMetadata.driverAliases + [harness.rawValue]
    }
}

// MARK: - Thin External OS Port for T3HostAdapter

/// Thin OS/AppKit/HID/CLI boundary port for `T3HostAdapter`.
/// Local filesystem probing and strictly read-only `statev2.sqlite` snapshot reading stay concrete
/// inside `T3HostAdapter` so tests substitute real temporary directories and SQLite databases.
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

/// Live macOS system backend sharing `MacHostExecutionBackend`'s `NSWorkspace` lookup/activation logic.
public struct MacT3SystemBackend: T3SystemBackend {
    public init() {}

    public static func resolveSystemInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            T3Paths.matchesT3BundleIdentifier($0.bundleIdentifier) || T3Paths.matchesT3AppName($0.localizedName)
        }), let url = running.bundleURL {
            return URL(fileURLWithPath: T3Paths.normalizePath(url.path))
        }
        for bundleID in bundleIdentifiers {
            if let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return URL(fileURLWithPath: T3Paths.normalizePath(resolved.path))
            }
        }
        return nil
    }

    public func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        Self.resolveSystemInstalledAppURL(bundleIdentifiers: bundleIdentifiers)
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
        await MacHostExecutionBackend.activateApplication(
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

// MARK: - Deep Unified T3 Host Adapter

/// Single deep T3 Code Host adapter consolidating:
/// 1. Local installation availability probing (`t3` CLI, `T3 Code*.app`, `~/.t3/userdata`),
/// 2. Strictly read-only (`SQLITE_OPEN_READONLY`) WAL-cached `statev2.sqlite` snapshot serving BOTH
///    thread/fork/subagent/visit correlation AND active `projection_projects` discovery from one cache
///    (never reading T3's `status` column so `agent-monitor` remains the sole canonical 6-state truth),
/// 3. Optional `t3` CLI Host Actions (`t3 thread send`, `t3 thread start`),
/// 4. T3 desktop activation and serialized `⌘1…⌘9` sidebar shortcut forwarding.
public final class T3HostAdapter: @unchecked Sendable {
    /// Exact non-contiguous Apple ANSI Carbon virtual keycodes for `1…9`:
    /// `0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19`.
    nonisolated public static let sidebarKeyCodes: [Int: CGKeyCode] = [
        1: CGKeyCode(kVK_ANSI_1), // 0x12
        2: CGKeyCode(kVK_ANSI_2), // 0x13
        3: CGKeyCode(kVK_ANSI_3), // 0x14
        4: CGKeyCode(kVK_ANSI_4), // 0x15
        5: CGKeyCode(kVK_ANSI_5), // 0x17
        6: CGKeyCode(kVK_ANSI_6), // 0x16
        7: CGKeyCode(kVK_ANSI_7), // 0x1A
        8: CGKeyCode(kVK_ANSI_8), // 0x1C
        9: CGKeyCode(kVK_ANSI_9)  // 0x19
    ]

    nonisolated public static func keyCode(forSidebarDigit digit: Int) -> CGKeyCode? {
        sidebarKeyCodes[digit]
    }

    private struct CachedStateSnapshot: Sendable {
        var catalog: T3IdentityCatalog
        var rawProjects: [DeckProject]

        static let empty = CachedStateSnapshot(catalog: .empty, rawProjects: [])
    }

    private struct RawThreadCommandResponse: Decodable {
        var threadId: String?
        var delivery: String?
    }

    private let homeDirectory: String
    private let environment: [String: String]?
    private let explicitUserdataDirectoryPath: String?
    private let explicitDatabasePath: String?
    private let pinnedExecutable: String?
    private let applicationDirectories: [String]?
    private let cliSearchPaths: [String]?
    private let staticAvailability: T3AvailabilitySnapshot?
    private let disableSQLite: Bool
    private let system: any T3SystemBackend

    private let stateCache = ReadOnlySQLiteSnapshotCache<CachedStateSnapshot>(initialValue: .empty)
    private let statsLock = NSLock()
    private var _databaseOpenCount = 0
    private var _lastConsumedCatalogGeneration: UInt64 = 0

    @MainActor private var promptedAccessibility = false
    @MainActor private var latestShortcutID: UInt64 = 0
    @MainActor private var inFlightShortcut: Task<Void, Never>?

    var databaseOpenCount: Int {
        statsLock.withLock { _databaseOpenCount }
    }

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
        self.disableSQLite = false
        self.system = system
    }

    private init(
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
        self.disableSQLite = true
        self.system = system
    }

    public static func live(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String]? = nil,
        system: any T3SystemBackend = MacT3SystemBackend()
    ) -> T3HostAdapter {
        T3HostAdapter(
            homeDirectory: homeDirectory,
            environment: environment,
            system: system
        )
    }

    /// Safe, zero-disk-I/O test adapter that never touches `~/.t3`, `NSWorkspace`, or real HID events.
    public static func noop(
        availability: T3AvailabilitySnapshot = .available(),
        system: any T3SystemBackend = NoopT3SystemBackend()
    ) -> T3HostAdapter {
        T3HostAdapter(staticAvailability: availability, system: system)
    }

    public static func unavailable(
        system: any T3SystemBackend = NoopT3SystemBackend()
    ) -> T3HostAdapter {
        T3HostAdapter(staticAvailability: .unavailable, system: system)
    }

    // MARK: - Path & CLI Resolution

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

    private var watchedDatabasePaths: [String] {
        let db = databasePath
        return [db, db + "-wal", environmentIdPath]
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

    // MARK: - Local Availability Probing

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

    // MARK: - Single WAL-Cached Read-Only statev2.sqlite Snapshot

    public var snapshotGeneration: UInt64 {
        guard !disableSQLite else { return 0 }
        return stateCache.generation
    }

    public var needsRefresh: Bool {
        guard !disableSQLite else { return false }
        return stateCache.needsRefresh(watchedPaths: watchedDatabasePaths)
    }

    /// True if either `statev2.sqlite` changed on disk OR another consumer (such as `listProjects()`)
    /// already reloaded the shared WAL cache to a newer generation since the caller's last read.
    public func hasChanges(since generation: UInt64) -> Bool {
        guard !disableSQLite else { return false }
        return stateCache.generation != generation || stateCache.needsRefresh(watchedPaths: watchedDatabasePaths)
    }

    public func identityCatalog() -> T3IdentityCatalog {
        loadStateSnapshot().value.catalog
    }

    func identityCatalogWithGeneration() -> (catalog: T3IdentityCatalog, generation: UInt64) {
        let loaded = loadStateSnapshot()
        statsLock.withLock { _lastConsumedCatalogGeneration = loaded.generation }
        return (loaded.value.catalog, loaded.generation)
    }

    /// Returns active non-archived, non-deleted `projection_projects` folders that currently exist on disk,
    /// served from the exact same WAL-cached `statev2.sqlite` snapshot as `identityCatalog()`.
    public func readProjects() -> [DeckProject] {
        guard !disableSQLite else { return [] }
        let rawProjects = loadStateSnapshot().value.rawProjects
        let fm = FileManager.default
        return rawProjects.filter { project in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: project.path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    public func listProjects() async -> [DeckProject] {
        guard !disableSQLite else { return [] }
        return await Task.detached(priority: .utility) { [self] in
            self.readProjects()
        }.value
    }

    private func loadStateSnapshot() -> (value: CachedStateSnapshot, generation: UInt64) {
        guard !disableSQLite else { return (.empty, 0) }
        let dbPath = databasePath
        let envIdPath = environmentIdPath
        return stateCache.valueWithGeneration(watchedPaths: [dbPath, dbPath + "-wal", envIdPath]) {
            self.readCombinedStateSnapshot(databasePath: dbPath, environmentIdPath: envIdPath)
        }
    }

    private func readCombinedStateSnapshot(databasePath: String, environmentIdPath: String) -> CachedStateSnapshot {
        let environmentId = T3Paths.readEnvironmentId(at: environmentIdPath)
        let loaded: (matches: [T3IdentityMatch], rawProjects: [DeckProject]) =
            ReadOnlySQLiteSnapshotCache<CachedStateSnapshot>.withReadOnlyDatabase(
                at: databasePath,
                busyTimeoutMs: 200
            ) { db in
                self.statsLock.withLock { self._databaseOpenCount += 1 }
                let matches = Self.queryIdentityMatches(db: db, environmentId: environmentId)
                let projects = Self.queryRawProjects(db: db)
                return (matches, projects)
            } ?? ([], [])

        return CachedStateSnapshot(
            catalog: T3IdentityCatalog(environmentId: environmentId, matches: loaded.matches),
            rawProjects: loaded.rawProjects
        )
    }

    private static func queryIdentityMatches(db: OpaquePointer, environmentId: String?) -> [T3IdentityMatch] {
        // Some T3 databases only expose the thread projection. Keep identity resolution
        // and the monitor timestamp comparison available without the run projection.
        let runColumns = ["thread_id", "ordinal", "completed_at"]
        let hasRuns = runColumns.allSatisfy { column in
            sqlite3_table_column_metadata(
                db, nil, "orchestration_v2_projection_runs", column,
                nil, nil, nil, nil, nil
            ) == SQLITE_OK
        }
        let runJoin = hasRuns ? """
        LEFT JOIN orchestration_v2_projection_runs r
          ON r.thread_id = pt.thread_id AND r.ordinal = pt.last_run_ordinal
        """ : ""
        // A fork owns its visits and deep link even when rootThreadId points to
        // the original conversation. Only subagents inherit their parent's
        // visible thread. Walk down from owners so cycles cannot recurse.
        let sql = """
        WITH RECURSIVE lineage(thread_id, parent_id, fork_source) AS (
          SELECT thread_id, CASE WHEN json_valid(payload_json) THEN
            CASE WHEN json_extract(payload_json, '$.lineage.relationshipToParent') = 'subagent'
              THEN COALESCE(
                json_extract(payload_json, '$.lineage.parentThreadId'),
                json_extract(payload_json, '$.lineage.rootThreadId')
              )
            END
          END,
          CASE WHEN json_valid(payload_json) THEN
            CASE WHEN json_extract(payload_json, '$.lineage.relationshipToParent') = 'fork'
              THEN json_extract(payload_json, '$.lineage.parentThreadId')
            END
          END
          FROM orchestration_v2_projection_threads
        ), owners(thread_id, target_id, fork_source) AS (
          SELECT thread_id, thread_id, fork_source FROM lineage WHERE parent_id IS NULL
          UNION ALL
          SELECT child.thread_id, owner.target_id, owner.fork_source
          FROM owners owner JOIN lineage child ON child.parent_id = owner.thread_id
        )
        SELECT
          COALESCE(
            CASE WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') END,
            pt.provider_session_id
          ) AS native_id,
          COALESCE(
            pt.driver,
            CASE WHEN json_valid(pt.payload_json) THEN json_extract(pt.payload_json, '$.nativeThreadRef.driver') END
          ) AS driver,
          pt.thread_id AS source_thread_id,
          COALESCE(rt.thread_id, t.thread_id) AS target_thread_id,
          COALESCE(rt.project_id, t.project_id) AS project_id,
          COALESCE(rt.title, t.title) AS title,
          p.workspace_root AS workspace_root,
          COALESCE(
            CASE WHEN rt.payload_json IS NOT NULL AND json_valid(rt.payload_json) THEN json_extract(rt.payload_json, '$.worktreePath') END,
            CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.worktreePath') END
          ) AS worktree_path,
          (
            t.archived_at IS NOT NULL
            OR (rt.thread_id IS NOT NULL AND rt.archived_at IS NOT NULL)
            OR (p.project_id IS NOT NULL AND p.archived_at IS NOT NULL)
          ) AS is_archived,
          (
            t.deleted_at IS NOT NULL
            OR (rt.thread_id IS NOT NULL AND rt.deleted_at IS NOT NULL)
            OR (p.project_id IS NOT NULL AND p.deleted_at IS NOT NULL)
          ) AS is_deleted,
          CASE WHEN json_valid(COALESCE(rt.payload_json, t.payload_json))
            THEN json_extract(COALESCE(rt.payload_json, t.payload_json), '$.lastVisitedAt')
          END AS last_visited_at,
          \(hasRuns ? "r.thread_id, r.completed_at" : "NULL, NULL"),
          owners.fork_source, origin.title,
          CASE WHEN json_valid(COALESCE(rt.payload_json, t.payload_json))
            THEN json_extract(COALESCE(rt.payload_json, t.payload_json), '$.opens.openedAt')
          END AS opened_at_ms
        FROM orchestration_v2_projection_provider_threads pt
        JOIN orchestration_v2_projection_threads t ON t.thread_id = pt.thread_id
        \(runJoin)
        LEFT JOIN owners ON owners.thread_id = t.thread_id
        LEFT JOIN orchestration_v2_projection_threads rt ON rt.thread_id = owners.target_id
        LEFT JOIN orchestration_v2_projection_threads origin
          ON origin.thread_id = owners.fork_source AND origin.deleted_at IS NULL AND origin.archived_at IS NULL
        LEFT JOIN projection_projects p ON p.project_id = COALESCE(rt.project_id, t.project_id)
        WHERE (
          (json_valid(pt.payload_json) AND json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') IS NOT NULL)
          OR pt.provider_session_id IS NOT NULL
        )
        ORDER BY
          (is_deleted = 0 AND is_archived = 0) DESC,
          pt.updated_at DESC,
          COALESCE(pt.last_run_ordinal, 0) DESC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        func columnText(_ index: Int32) -> String? {
            guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
            return String(cString: ptr).nonEmptyTrimmed
        }

        func columnEpochMillisecondsDate(_ index: Int32) -> Date? {
            let type = sqlite3_column_type(stmt, index)
            guard type == SQLITE_INTEGER || type == SQLITE_FLOAT else { return nil }
            let ms = sqlite3_column_double(stmt, index)
            guard ms.isFinite, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: ms / 1000.0)
        }

        func resultVisit() -> Date? {
            guard let visited = DeckSession.parseISO8601(columnText(10)) else { return nil }
            // T3 clamps `$.lastVisitedAt` to the thread's latest T3 activity timestamp, while
            // recording the wall-clock click timestamp in `$.opens.openedAt` (epoch ms).
            // Require `lastVisitedAt` to exist (subagent rows inherit `opens.openedAt` without a visit),
            // then take `max(lastVisitedAt, openedAt)` so selecting a finished thread in T3 still
            // clears unread state when Codex's `stateSince` lands slightly after T3's `updatedAt`.
            let effectiveVisit = columnEpochMillisecondsDate(15).map { max(visited, $0) } ?? visited
            // Codex can round a completion down to whole seconds. If T3 knows the run,
            // a visit must also cover its precise completion, never an in-flight reply.
            if sqlite3_column_type(stmt, 11) != SQLITE_NULL {
                guard let completed = DeckSession.parseISO8601(columnText(12)), effectiveVisit >= completed else { return nil }
            }
            return effectiveVisit
        }

        var loaded: [T3IdentityMatch] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let nativeId = columnText(0),
                  let targetThreadId = columnText(3) else {
                continue
            }
            let identity = T3ThreadIdentity(
                threadId: targetThreadId,
                sourceThreadId: columnText(2),
                forkedFromThreadId: columnText(13),
                forkedFromTitle: columnText(14),
                projectId: columnText(4),
                title: columnText(5),
                workspaceRoot: columnText(6).map(T3Paths.normalizePath),
                worktreePath: columnText(7).map(T3Paths.normalizePath),
                driver: columnText(1),
                environmentId: environmentId
            )
            let isArchived = sqlite3_column_int(stmt, 8) != 0
            let isDeleted = sqlite3_column_int(stmt, 9) != 0
            loaded.append(
                T3IdentityMatch(
                    nativeId: nativeId,
                    identity: identity,
                    lastVisitedAt: resultVisit(),
                    isArchived: isArchived,
                    isDeleted: isDeleted
                )
            )
        }
        return loaded
    }

    private static func queryRawProjects(db: OpaquePointer) -> [DeckProject] {
        let sql = """
        SELECT project_id, workspace_root
        FROM projection_projects
        WHERE deleted_at IS NULL AND archived_at IS NULL
        ORDER BY updated_at DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var seen = Set<String>()
        var projects: [DeckProject] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pathPtr = sqlite3_column_text(stmt, 1) else { continue }
            let normalized = T3Paths.normalizePath(String(cString: pathPtr))
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            let rawID = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            let id = DeckProject.stableProjectID(rawID: rawID, normalizedPath: normalized)
            projects.append(DeckProject(id: id, path: normalized))
        }
        return projects
    }

    // MARK: - Optional T3 CLI Host Actions

    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt {
        let args: [String]
        let fallbackThreadId: String?
        switch intent.target {
        case .existing(let sessionID, _, _):
            args = ["thread", "send", "--json", sessionID, "-"]
            fallbackThreadId = sessionID
        case .new(let project):
            args = ["thread", "start", "--json", project.path, "-"]
            fallbackThreadId = nil
        }
        let data = try await invoke(args, input: intent.prompt, timeout: 20)
        if let decoded = try? JSONDecoder().decode(RawThreadCommandResponse.self, from: data) {
            return T3ActionReceipt(
                threadId: decoded.threadId?.nonEmptyTrimmed ?? fallbackThreadId,
                delivery: decoded.delivery
            )
        }
        let plain = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let singleToken = (!plain.isEmpty && !plain.contains("{") && !plain.contains(where: \.isWhitespace)) ? plain : nil
        return T3ActionReceipt(threadId: singleToken ?? fallbackThreadId, delivery: nil)
    }

    func invokeCommand(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        try await invoke(args, input: input, timeout: timeout)
    }

    private func invoke(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let resolvedExecutable = executable
        guard system.isExecutableFile(atPath: resolvedExecutable) else {
            throw T3Failure(message: "找不到 T3 CLI：\(resolvedExecutable)")
        }
        let output = try await system.runCLI(
            executable: resolvedExecutable,
            arguments: args,
            stdinData: Data((input ?? "").utf8),
            timeout: timeout,
            gracePeriod: 0.25
        )
        if output.timedOut {
            throw T3Failure(message: "T3 请求超时。若操作已被接受，请到 T3 查看，不要直接重试。")
        }
        if output.exitCode != 0 {
            let diagnostic = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw T3Failure(
                message: diagnostic.isEmpty
                    ? "T3 CLI 退出码 \(output.exitCode)"
                    : String(diagnostic.prefix(1000))
            )
        }
        return output.stdout
    }

    // MARK: - T3 Desktop Activation & ⌘1…⌘9 Sidebar Shortcut Forwarding

    @MainActor
    public func activateApp() async -> Bool {
        let fallbackURL: URL? = applicationDirectories.flatMap { dirs in
            T3Paths.resolveAppBundleURL(
                homeDirectory: homeDirectory,
                applicationDirectories: dirs,
                systemAppResolver: nil
            )
        }
        return await system.activateT3App(fallbackAppURL: fallbackURL)
    }

    /// Show T3 Code and press Cmd+1...Cmd+9. Returns nil on success or a user-facing message.
    @MainActor
    public func activateAndSelectShortcut(_ digit: Int) async -> String? {
        guard let keyCode = Self.sidebarKeyCodes[digit] else {
            return "无效的 T3 侧边栏快切编号 ⌘\(digit)（仅支持 1–9）。"
        }
        latestShortcutID &+= 1
        let requestID = latestShortcutID
        let previous = inFlightShortcut
        var outcome: String?
        let task = Task { @MainActor in
            await previous?.value
            defer {
                if self.latestShortcutID == requestID {
                    self.inFlightShortcut = nil
                }
            }
            guard self.latestShortcutID == requestID else { return }
            outcome = await self.performShortcut(digit: digit, keyCode: keyCode, requestID: requestID)
        }
        inFlightShortcut = task
        await task.value
        return outcome
    }

    @MainActor
    private func performShortcut(digit: Int, keyCode: CGKeyCode, requestID: UInt64) async -> String? {
        let activated = await activateApp()
        guard latestShortcutID == requestID else { return nil }
        guard activated else {
            return "未找到正在运行的 T3 Code 应用，请先打开 T3 Code。"
        }
        let shouldPrompt = !promptedAccessibility
        guard system.isAccessibilityTrusted(prompt: shouldPrompt) else {
            promptedAccessibility = true
            return "已切到 T3，但缺少「辅助功能」权限无法发送 ⌘\(digit)。请在「系统设置 → 隐私与安全性 → 辅助功能」勾选 AgentDeck。"
        }
        guard await system.postCommandKeyShortcut(keyCode: keyCode) else {
            return "无法生成 ⌘\(digit) 键盘事件。"
        }
        return nil
    }
}

// MARK: - Host Capability Protocol Conformances

extension T3HostAdapter: HostReadStateProvider {
    public var hostKind: DeckHostKind { .t3 }

    public var hasVisitChanges: Bool {
        guard !disableSQLite else { return false }
        let lastSeen = statsLock.withLock { _lastConsumedCatalogGeneration }
        return hasChanges(since: lastSeen)
    }

    public func isMonitoringEnabled(t3Enabled: Bool) -> Bool {
        t3Enabled
    }
}

extension T3HostAdapter: HostActionPerforming {
    public var isActionAvailable: Bool {
        detectAvailability().isAvailable
    }

    public func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        let receipt = try await perform(intent)
        return HostActionReceipt(
            hostKind: .t3,
            targetSessionId: receipt.threadId,
            delivery: receipt.delivery
        )
    }
}
