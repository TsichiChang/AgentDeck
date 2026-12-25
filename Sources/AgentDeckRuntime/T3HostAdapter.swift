import AgentDeckDomain
import Carbon.HIToolbox
import Foundation

/// Lean facade composing the four T3 Code Host components:
/// 1. `T3AvailabilityProbe` — local CLI, `.app` bundle, userdata, and `environment-id` discovery,
/// 2. `T3SQLiteStore` — single shared WAL-cached read-only `statev2.sqlite` snapshot serving BOTH
///    thread/fork/subagent/visit correlation AND active `projection_projects` discovery (never
///    reading T3's `status` column per ADR-0002),
/// 3. `T3ActionClient` — optional `t3` CLI write actions (`t3 thread send`, `t3 thread start`),
/// 4. `T3ShortcutForwarder` — `@MainActor` desktop activation and serialized `⌘1…⌘9` forwarding.
public final class T3HostAdapter: @unchecked Sendable {
    nonisolated public static var sidebarKeyCodes: [Int: CGKeyCode] {
        T3ShortcutForwarder.sidebarKeyCodes
    }

    nonisolated public static func keyCode(forSidebarDigit digit: Int) -> CGKeyCode? {
        T3ShortcutForwarder.keyCode(forSidebarDigit: digit)
    }

    public let availabilityProbe: T3AvailabilityProbe
    public let store: T3SQLiteStore
    public let actionClient: T3ActionClient
    public let shortcutForwarder: T3ShortcutForwarder

    var databaseOpenCount: Int {
        store.databaseOpenCount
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
        let probe = T3AvailabilityProbe(
            homeDirectory: homeDirectory,
            environment: environment,
            userdataDirectoryPath: userdataDirectoryPath,
            stateDatabasePath: stateDatabasePath,
            executable: executable,
            applicationDirectories: applicationDirectories,
            cliSearchPaths: cliSearchPaths,
            system: system
        )
        self.availabilityProbe = probe
        self.store = T3SQLiteStore(
            databasePathProvider: { probe.databasePath },
            environmentIdPathProvider: { probe.environmentIdPath },
            isDisabled: false
        )
        self.actionClient = T3ActionClient(
            executableProvider: { probe.executable },
            availabilityProvider: { probe.detectAvailability().isAvailable },
            system: system
        )
        self.shortcutForwarder = T3ShortcutForwarder(
            system: system,
            fallbackAppURLProvider: { probe.sandboxFallbackAppBundleURL() }
        )
    }

    private init(
        staticAvailability: T3AvailabilitySnapshot,
        system: any T3SystemBackend
    ) {
        let probe = T3AvailabilityProbe(staticAvailability: staticAvailability, system: system)
        self.availabilityProbe = probe
        self.store = T3SQLiteStore.disabled
        self.actionClient = T3ActionClient(
            executableProvider: { probe.executable },
            availabilityProvider: { staticAvailability.isAvailable },
            system: system
        )
        self.shortcutForwarder = T3ShortcutForwarder(
            system: system,
            fallbackAppURLProvider: { nil }
        )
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

    // MARK: - Path, CLI & Availability Probing

    public var userdataDirectoryPath: String { availabilityProbe.userdataDirectoryPath }
    public var databasePath: String { availabilityProbe.databasePath }
    public var environmentIdPath: String { availabilityProbe.environmentIdPath }
    public var executable: String { availabilityProbe.executable }
    public var resolvedCLIExecutable: String? { availabilityProbe.resolvedCLIExecutable }

    public func detectAvailability() -> T3AvailabilitySnapshot {
        availabilityProbe.detectAvailability()
    }

    // MARK: - Single WAL-Cached Read-Only statev2.sqlite Snapshot

    public var snapshotGeneration: UInt64 { store.snapshotGeneration }
    public var needsRefresh: Bool { store.needsRefresh }

    public func hasChanges(since generation: UInt64) -> Bool {
        store.hasChanges(since: generation)
    }

    public func identityCatalog() -> T3IdentityCatalog {
        store.identityCatalog()
    }

    func identityCatalogWithGeneration() -> (catalog: T3IdentityCatalog, generation: UInt64) {
        store.identityCatalogWithGeneration()
    }

    public func readProjects() -> [DeckProject] {
        store.readProjects()
    }

    public func listProjects() async -> [DeckProject] {
        await store.listProjects()
    }

    // MARK: - Optional T3 CLI Host Actions

    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt {
        try await actionClient.perform(intent)
    }

    func invokeCommand(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        try await actionClient.invokeCommand(args, input: input, timeout: timeout)
    }

    // MARK: - T3 Desktop Activation & ⌘1…⌘9 Sidebar Shortcut Forwarding

    @MainActor
    public func activateApp() async -> Bool {
        await shortcutForwarder.activateApp()
    }

    @MainActor
    public func activateAndSelectShortcut(_ digit: Int) async -> String? {
        await shortcutForwarder.activateAndSelectShortcut(digit)
    }
}

// MARK: - Host Capability Protocol Conformances

extension T3HostAdapter: HostReadStateProvider {
    public var hostKind: DeckHostKind { .t3 }

    public var hasVisitChanges: Bool {
        store.hasUnconsumedCatalogChanges
    }

    public func isMonitoringEnabled(t3Enabled: Bool) -> Bool {
        t3Enabled
    }
}

extension T3HostAdapter: HostActionPerforming {
    public var isActionAvailable: Bool {
        actionClient.isActionAvailable
    }

    public func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        try await actionClient.performAction(intent)
    }
}
