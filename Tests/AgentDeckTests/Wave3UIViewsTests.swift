@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import AppKit
import Combine
import Foundation
import Made90Lighting
import SwiftUI
import XCTest

private final class Wave3RecordingDismissBackend: DismissMonitorBackend, @unchecked Sendable {
    private final class Handle: NSObject {
        let id: Int
        init(id: Int) { self.id = id }
    }

    private let lock = NSLock()
    private var nextID = 0
    private var activeIDs: Set<Int> = []

    var totalActiveCount: Int { lock.withLock { activeIDs.count } }

    func addGlobalMonitor(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        lock.withLock {
            nextID += 1
            activeIDs.insert(nextID)
            return Handle(id: nextID)
        }
    }

    @MainActor
    func addLocalMonitor(matching mask: NSEvent.EventTypeMask, handler: @escaping @MainActor (NSEvent) -> NSEvent?) -> Any? {
        lock.withLock {
            nextID += 1
            activeIDs.insert(nextID)
            return Handle(id: nextID)
        }
    }

    func removeEventMonitor(_ monitor: Any) {
        guard let handle = monitor as? Handle else { return }
        lock.withLock { _ = activeIDs.remove(handle.id) }
    }

    func addWorkspaceActivationObserver(handler: @escaping @Sendable (_ activatedProcessIdentifier: pid_t?) -> Void) -> NSObjectProtocol {
        lock.withLock {
            nextID += 1
            activeIDs.insert(nextID)
            return Handle(id: nextID)
        }
    }

    func removeWorkspaceObserver(_ observer: NSObjectProtocol) {
        guard let handle = observer as? Handle else { return }
        lock.withLock { _ = activeIDs.remove(handle.id) }
    }
}

final class Wave3UIViewsTests: XCTestCase {
    @MainActor
    private func makeStore(
        t3Available: Bool = true,
        projects: [DeckProject] = []
    ) -> DeckStore {
        let prefs = DeckPreferences(projects: projects)
        let t3Host = T3HostAdapter.noop(availability: t3Available ? .available() : .unavailable)
        return DeckStore(
            t3Host: t3Host,
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
    }

    private func makeAggregate(
        id: String,
        harness: DeckHarness = .claude,
        state: DeckState = .working,
        cwd: String = "/tmp/wave3-repo",
        title: String,
        updatedAt: String = "2026-12-25T12:00:00.000Z"
    ) -> MonitorSessionAggregate {
        MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: state,
            updatedAt: updatedAt,
            instances: [
                MonitorInstanceState(
                    instanceId: id,
                    sessionId: id,
                    harness: harness,
                    primaryState: state,
                    lifecycle: .alive,
                    stateSince: updatedAt,
                    lastSeenAt: updatedAt,
                    metadata: .init(cwd: cwd, title: title)
                )
            ]
        )
    }

    // MARK: - 1. DeckTab.availableTabs(t3Enabled:) & Narrow Slice Tab Parity

    @MainActor
    func testDeckTabAvailableTabsAndPreferencesSliceParity() {
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: true), [.dashboard, .commands, .lighting])
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: false), [.dashboard, .lighting])

        let storeWithT3 = makeStore(t3Available: true)
        XCTAssertTrue(storeWithT3.preferencesSlice.t3Available)
        XCTAssertTrue(storeWithT3.preferencesSlice.isT3Enabled)
        XCTAssertEqual(
            DeckTab.availableTabs(t3Enabled: storeWithT3.preferencesSlice.isT3Enabled),
            [.dashboard, .commands, .lighting]
        )
        XCTAssertEqual(
            DeckTab.availableTabs(t3Enabled: storeWithT3.isT3Enabled),
            [.dashboard, .commands, .lighting]
        )

        // Manual disable overrides detected T3 availability cleanly via preferencesSlice.
        XCTAssertTrue(storeWithT3.edit(.t3IntegrationEnabled(false)))
        XCTAssertTrue(storeWithT3.preferencesSlice.t3Available)
        XCTAssertFalse(storeWithT3.preferencesSlice.isT3Enabled)
        XCTAssertEqual(
            DeckTab.availableTabs(t3Enabled: storeWithT3.preferencesSlice.isT3Enabled),
            [.dashboard, .lighting]
        )

        let storeWithoutT3 = makeStore(t3Available: false)
        XCTAssertFalse(storeWithoutT3.preferencesSlice.t3Available)
        XCTAssertFalse(storeWithoutT3.preferencesSlice.isT3Enabled)
        XCTAssertEqual(
            DeckTab.availableTabs(t3Enabled: storeWithoutT3.preferencesSlice.isT3Enabled),
            [.dashboard, .lighting]
        )

        // Manual enable restores Commands tab even when T3 is not auto-detected.
        XCTAssertTrue(storeWithoutT3.edit(.t3IntegrationEnabled(true)))
        XCTAssertTrue(storeWithoutT3.preferencesSlice.isT3Enabled)
        XCTAssertEqual(
            DeckTab.availableTabs(t3Enabled: storeWithoutT3.preferencesSlice.isT3Enabled),
            [.dashboard, .commands, .lighting]
        )
    }

    // MARK: - 2. DeckAppearance.storageKey Canonical Consistency

    func testDeckAppearanceStorageKeyAndCycleConsistency() {
        XCTAssertEqual(DeckAppearance.storageKey, "agentdeck.appearance")
        XCTAssertEqual(DeckAppearance.system.next, .dark)
        XCTAssertEqual(DeckAppearance.dark.next, .light)
        XCTAssertEqual(DeckAppearance.light.next, .system)
        XCTAssertNil(DeckAppearance.system.colorScheme)
        XCTAssertEqual(DeckAppearance.light.colorScheme, .light)
        XCTAssertEqual(DeckAppearance.dark.colorScheme, .dark)

        let suiteName = "agentdeck.wave3.appearance.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for mode in DeckAppearance.allCases {
            defaults.set(mode.rawValue, forKey: DeckAppearance.storageKey)
            let readBack = defaults.string(forKey: DeckAppearance.storageKey)
            XCTAssertEqual(readBack.flatMap(DeckAppearance.init(rawValue:)), mode)
        }
    }

    // MARK: - 3. Made90LightbarRowGeometry Row Mapping (68 + 65 + 68 with Row-1 Gap)

    func testMade90LightbarRowGeometryMappingAndRGBAPixels() throws {
        XCTAssertEqual(Made90LightbarRowGeometry.columns, 68)
        XCTAssertEqual(Made90LightbarRowGeometry.rows, 3)
        XCTAssertEqual(Made90LightbarRowGeometry.row0Count, 68)
        XCTAssertEqual(Made90LightbarRowGeometry.row1Count, 65)
        XCTAssertEqual(Made90LightbarRowGeometry.row2Count, 68)
        XCTAssertEqual(Made90LightbarRowGeometry.totalLEDs, Made90Geometry.ambientLampCount)

        // Out-of-bounds coordinates return nil.
        XCTAssertNil(Made90LightbarRowGeometry.source(row: -1, column: 0))
        XCTAssertNil(Made90LightbarRowGeometry.source(row: 3, column: 0))
        XCTAssertNil(Made90LightbarRowGeometry.source(row: 0, column: -1))
        XCTAssertNil(Made90LightbarRowGeometry.source(row: 0, column: 68))

        // Row 0: direct 1:1 mapping for LEDs 0..<68.
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 0, column: 0), .led(0))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 0, column: 67), .led(67))

        // Row 1: col 0 = LED 68, cols 1...3 bridged 25%/50%/75% between LED 68 and LED 69, cols 4..<68 = LEDs 69..<133.
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 0), .led(68))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 1), .bridged(leftLED: 68, rightLED: 69, fraction: 0.25))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 2), .bridged(leftLED: 68, rightLED: 69, fraction: 0.50))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 3), .bridged(leftLED: 68, rightLED: 69, fraction: 0.75))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 4), .led(69))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 1, column: 67), .led(132))

        // Row 2: direct 1:1 mapping for LEDs 133..<201.
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 2, column: 0), .led(133))
        XCTAssertEqual(Made90LightbarRowGeometry.source(row: 2, column: 67), .led(200))

        // Reject invalid RGB lengths.
        XCTAssertNil(Made90LightbarRowGeometry.makeRGBAPixels(from: []))
        XCTAssertNil(Made90LightbarRowGeometry.makeRGBAPixels(from: Array(repeating: 0, count: 600)))

        // Build distinctive per-LED RGB payload and verify RGBA output including bridged gap interpolation.
        var rgb = Array(repeating: UInt8(0), count: Made90LightbarRowGeometry.totalLEDs * 3)
        // LED 0 -> (10, 20, 30)
        rgb[0] = 10; rgb[1] = 20; rgb[2] = 30
        // LED 68 (row 1 col 0) -> (0, 100, 200)
        rgb[68 * 3] = 0; rgb[68 * 3 + 1] = 100; rgb[68 * 3 + 2] = 200
        // LED 69 (row 1 col 4) -> (200, 200, 0)
        rgb[69 * 3] = 200; rgb[69 * 3 + 1] = 200; rgb[69 * 3 + 2] = 0
        // LED 132 (row 1 col 67) -> (42, 84, 126)
        rgb[132 * 3] = 42; rgb[132 * 3 + 1] = 84; rgb[132 * 3 + 2] = 126
        // LED 200 (row 2 col 67) -> (255, 128, 64)
        rgb[200 * 3] = 255; rgb[200 * 3 + 1] = 128; rgb[200 * 3 + 2] = 64

        let pixels = try XCTUnwrap(Made90LightbarRowGeometry.makeRGBAPixels(from: rgb))
        XCTAssertEqual(pixels.count, 68 * 3 * 4)

        func rgba(row: Int, col: Int) -> [UInt8] {
            let offset = (row * 68 + col) * 4
            return [pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]]
        }

        XCTAssertEqual(rgba(row: 0, col: 0), [10, 20, 30, 255])
        XCTAssertEqual(rgba(row: 1, col: 0), [0, 100, 200, 255])
        // Interpolated bridge pixels between (0, 100, 200) and (200, 200, 0):
        XCTAssertEqual(rgba(row: 1, col: 1), [50, 125, 150, 255])
        XCTAssertEqual(rgba(row: 1, col: 2), [100, 150, 100, 255])
        XCTAssertEqual(rgba(row: 1, col: 3), [150, 175, 50, 255])
        XCTAssertEqual(rgba(row: 1, col: 4), [200, 200, 0, 255])
        XCTAssertEqual(rgba(row: 1, col: 67), [42, 84, 126, 255])
        XCTAssertEqual(rgba(row: 2, col: 67), [255, 128, 64, 255])
    }

    // MARK: - 4. CommandConfirmationPanelController Reacts Strictly to commandGateSlice.$intent

    @MainActor
    func testCommandConfirmationPanelControllerIgnoresUnrelatedMonitorTicksAndReactsToIntentClear() throws {
        let project = DeckProject(path: "/tmp/wave3-confirm")
        let store = makeStore(t3Available: true, projects: [project])
        store.prepareNew(project: project, prompt: "Ship Wave 3A")
        let intent = try XCTUnwrap(store.commandGateSlice.intent)

        let backend = Wave3RecordingDismissBackend()
        let controller = CommandConfirmationPanelController(store: store, monitorBackend: backend)

        XCTAssertFalse(controller.hasActiveStoreSubscription)
        controller.present(intent: intent)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.hasActiveStoreSubscription)
        XCTAssertEqual(controller.intentSignalCount, 0)

        // Fire multiple unrelated monitor snapshot ticks, banner updates, and preference edits.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:01:00.000Z",
            sessions: [
                makeAggregate(id: "claude:tick-1", state: .working, cwd: project.path, title: "Tick 1")
            ]
        ))
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:02:00.000Z",
            sessions: [
                makeAggregate(id: "claude:tick-1", state: .waitingInput, cwd: project.path, title: "Tick 1"),
                makeAggregate(id: "codex:tick-2", harness: .codex, state: .working, cwd: project.path, title: "Tick 2")
            ]
        ))
        store.message = "Background sync info"
        store.ambientMessage = "灯带运行中"
        _ = store.edit(.notifications(true))

        // Controller must NOT wake or close on any unrelated store mutation.
        XCTAssertEqual(controller.intentSignalCount, 0, "CommandConfirmationPanelController must ignore unrelated monitor ticks and store mutations")
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.hasActiveStoreSubscription)
        XCTAssertNotNil(store.commandGateSlice.intent)

        // Clearing the intent on the store must immediately trigger the narrow `$intent` sink and dismiss.
        store.cancelIntent()
        XCTAssertEqual(controller.intentSignalCount, 1)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.hasActiveStoreSubscription)
        XCTAssertEqual(backend.totalActiveCount, 0)
    }

    // MARK: - 5. Settings & Commands Narrow Slice Isolation Across Monitor Snapshot Ticks

    @MainActor
    func testSettingsAndCommandsSlicesStaySilentAcrossMonitorSnapshotTicks() {
        let project = DeckProject(path: "/tmp/wave3-isolation")
        let store = makeStore(t3Available: true, projects: [project])

        // Verify source compatibility of every decomposed & slice-migrated view initializer.
        let ui = DeckViewState()
        let visibility = DeckWindowVisibility(isVisible: true)
        let permissions = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .granted, notifications: .granted),
            signingStatus: .adHoc
        )
        let navigation = SettingsNavigationState()
        let loginManager = LaunchAtLoginManager()
        let hotkeyCenter = HotkeyCenter(store: store, backend: NoopHotkeyPlatformBackend())
        let onboarding = HarnessOnboardingController(service: AgentMonitorRuntime().makeSetupService())
        let updater = AppUpdater.live(onTerminateForInstall: {})
        let popoverInteraction = PopoverInteractionModel()

        _ = DeckView(store: store, ui: ui, visibility: visibility, permissions: permissions)
        _ = DashboardView(store: store, ui: ui, editCommands: {})
        _ = CommandsView(store: store)
        _ = LightingView(store: store)
        _ = MenuBarPopoverView(
            store: store,
            visibility: visibility,
            permissions: permissions,
            interaction: popoverInteraction,
            updater: updater,
            onOpenDashboard: {},
            onInspectSession: { _ in },
            onPrepareCommand: { _, _ in },
            onOpenSettings: { _ in },
            onOpenLighting: {},
            onDismissIfUnpinned: {},
            onQuit: {}
        )
        _ = SettingsWindowView(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            navigation: navigation,
            loginManager: loginManager,
            harnessOnboarding: onboarding,
            updater: updater,
            visibility: visibility,
            openLighting: {}
        )
        _ = SettingsGeneralPane(
            store: store,
            navigation: navigation,
            loginManager: loginManager,
            updater: updater,
            appearanceRaw: .constant(DeckAppearance.system.rawValue)
        )
        _ = SettingsHardwarePane(store: store, navigation: navigation, openLighting: {})
        _ = SettingsMenuBarLightPane(store: store, navigation: navigation)
        _ = SettingsWorkspacesAndAnchorsPane(store: store, hotkeyCenter: hotkeyCenter, navigation: navigation)
        _ = SettingsAutomationPane(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            navigation: navigation,
            openQuickSwitcher: {}
        )
        _ = SettingsHarnessesPane(store: store, navigation: navigation, harnessOnboarding: onboarding)
        _ = SettingsProfilesPane(store: store, navigation: navigation)

        // Prime initial session snapshot so selection actionability is stable.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:00:00.000Z",
            sessions: [
                makeAggregate(id: "claude:s1", state: .working, cwd: project.path, title: "Initial")
            ]
        ))

        var storeBroadChanges = 0
        var preferencesSliceChanges = 0
        var commandGateSliceChanges = 0
        var feedbackBannerSliceChanges = 0
        var cancellables: Set<AnyCancellable> = []

        store.objectWillChange.sink { _ in storeBroadChanges += 1 }.store(in: &cancellables)
        store.preferencesSlice.objectWillChange.sink { _ in preferencesSliceChanges += 1 }.store(in: &cancellables)
        store.commandGateSlice.objectWillChange.sink { _ in commandGateSliceChanges += 1 }.store(in: &cancellables)
        store.feedbackBannerSlice.objectWillChange.sink { _ in feedbackBannerSliceChanges += 1 }.store(in: &cancellables)

        // Simulate rapid monitor ticks changing active sessions & states.
        for tick in 1...5 {
            let state: DeckState = (tick % 2 == 0) ? .waitingInput : .working
            store.ingestSnapshot(MonitorSnapshot(
                capturedAt: "2026-12-25T12:0\(tick):00.000Z",
                sessions: [
                    makeAggregate(
                        id: "claude:s1",
                        state: state,
                        cwd: project.path,
                        title: "Tick \(tick)",
                        updatedAt: "2026-12-25T12:0\(tick):00.000Z"
                    ),
                    makeAggregate(
                        id: "codex:s2",
                        harness: .codex,
                        state: .finished,
                        cwd: project.path,
                        title: "Worker \(tick)",
                        updatedAt: "2026-12-25T12:0\(tick):00.000Z"
                    )
                ]
            ))
        }

        XCTAssertGreaterThan(storeBroadChanges, 0, "Control assertion: monitor ticks emit on broad DeckStore")
        XCTAssertEqual(preferencesSliceChanges, 0, "Monitor ticks must NOT trigger preferencesSlice (Settings / Lighting / Commands)")
        XCTAssertEqual(commandGateSliceChanges, 0, "Monitor ticks without actionability change must NOT trigger commandGateSlice")
        XCTAssertEqual(feedbackBannerSliceChanges, 0, "Monitor ticks must NOT trigger feedbackBannerSlice")

        // Real preference edit DOES trigger preferencesSlice (and not commandGateSlice/feedbackBannerSlice).
        let toggledHotkeys = !store.preferencesSlice.preferences.globalHotkeys
        XCTAssertTrue(store.edit(.hotkeys(toggledHotkeys)))
        XCTAssertGreaterThan(preferencesSliceChanges, 0)
        XCTAssertEqual(commandGateSliceChanges, 0)
        XCTAssertEqual(feedbackBannerSliceChanges, 0)

        // Staging an ActionIntent DOES trigger commandGateSlice.
        store.prepareNew(project: project, prompt: "Verify narrow slice")
        XCTAssertGreaterThan(commandGateSliceChanges, 0)
    }
}
