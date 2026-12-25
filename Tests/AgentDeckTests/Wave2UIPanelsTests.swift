@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import AppKit
import Carbon.HIToolbox
import Foundation
import XCTest

// MARK: - Test Doubles

private final class RecordingDismissMonitorBackend: DismissMonitorBackend, @unchecked Sendable {
    private final class HandleToken: NSObject {
        let id: Int
        let kind: String

        init(id: Int, kind: String) {
            self.id = id
            self.kind = kind
        }
    }

    private let lock = NSLock()
    private var nextID = 0
    private var globalHandlers: [Int: (NSEvent) -> Void] = [:]
    private var localHandlers: [Int: @MainActor (NSEvent) -> NSEvent?] = [:]
    private var workspaceHandlers: [Int: @Sendable (pid_t?) -> Void] = [:]

    private(set) var installedGlobalCount = 0
    private(set) var installedLocalCount = 0
    private(set) var installedWorkspaceCount = 0
    private(set) var removedEventMonitorIDs: [Int] = []
    private(set) var removedWorkspaceObserverIDs: [Int] = []

    var activeGlobalCount: Int { lock.withLock { globalHandlers.count } }
    var activeLocalCount: Int { lock.withLock { localHandlers.count } }
    var activeWorkspaceCount: Int { lock.withLock { workspaceHandlers.count } }
    var totalActiveCount: Int {
        lock.withLock { globalHandlers.count + localHandlers.count + workspaceHandlers.count }
    }

    func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any? {
        lock.withLock {
            nextID += 1
            let id = nextID
            installedGlobalCount += 1
            globalHandlers[id] = handler
            return HandleToken(id: id, kind: "global")
        }
    }

    @MainActor
    func addLocalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> Any? {
        lock.withLock {
            nextID += 1
            let id = nextID
            installedLocalCount += 1
            localHandlers[id] = handler
            return HandleToken(id: id, kind: "local")
        }
    }

    func removeEventMonitor(_ monitor: Any) {
        guard let token = monitor as? HandleToken else { return }
        lock.withLock {
            removedEventMonitorIDs.append(token.id)
            globalHandlers.removeValue(forKey: token.id)
            localHandlers.removeValue(forKey: token.id)
        }
    }

    func addWorkspaceActivationObserver(
        handler: @escaping @Sendable (_ activatedProcessIdentifier: pid_t?) -> Void
    ) -> NSObjectProtocol {
        lock.withLock {
            nextID += 1
            let id = nextID
            installedWorkspaceCount += 1
            workspaceHandlers[id] = handler
            return HandleToken(id: id, kind: "workspace")
        }
    }

    func removeWorkspaceObserver(_ observer: NSObjectProtocol) {
        guard let token = observer as? HandleToken else { return }
        lock.withLock {
            removedWorkspaceObserverIDs.append(token.id)
            workspaceHandlers.removeValue(forKey: token.id)
        }
    }

    @MainActor
    func triggerGlobalMouseDown() {
        let handlers = lock.withLock { Array(globalHandlers.values) }
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else { return }
        for handler in handlers {
            handler(event)
        }
    }

    @MainActor
    func triggerLocalKeyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        let handlers = lock.withLock { Array(localHandlers.values) }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ) else { return nil }
        var current: NSEvent? = event
        for handler in handlers {
            guard let next = current else { break }
            current = handler(next)
        }
        return current
    }

    func triggerWorkspaceActivation(pid: pid_t?) {
        let handlers = lock.withLock { Array(workspaceHandlers.values) }
        for handler in handlers {
            handler(pid)
        }
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private final class LockedState<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ next: T) {
        lock.withLock { value = next }
    }

    @discardableResult
    func mutate<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&value) }
    }
}

// MARK: - Wave 2B Tests

final class Wave2UIPanelsTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-wave2-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    @MainActor
    private func makeStore(
        projects: [DeckProject] = [],
        anchors: [DeckAnchor] = [],
        favorites: Set<String> = [],
        t3Host: T3HostAdapter = .noop()
    ) throws -> DeckStore {
        let dir = try makeTempDir()
        let prefsURL = dir.appendingPathComponent("preferences.json")
        var prefs = DeckPreferences(projects: projects)
        prefs.anchors = anchors
        prefs.favorites = favorites
        try JSONEncoder().encode(prefs).write(to: prefsURL)
        return DeckStore(
            t3Host: t3Host,
            persistence: PreferenceStore(url: prefsURL),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
    }

    private func makeAggregate(
        id: String,
        harness: DeckHarness = .claude,
        state: DeckState = .working,
        cwd: String,
        title: String,
        updatedAt: String = "2026-12-25T10:00:00.000Z"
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

    // MARK: - 1. DismissMonitorToken Install, Re-Install, Invalidate, Workspace Filtering & Deinit Cleanup

    @MainActor
    func testDismissMonitorTokenLifecycleAndDeinitCleanup() async {
        let backend = RecordingDismissMonitorBackend()
        let ownPID: pid_t = 4242
        var globalHits = 0
        var localConsumedCount = 0
        var otherAppHits = 0

        do {
            let token = DismissMonitorToken(backend: backend, currentProcessIdentifier: { ownPID })
            XCTAssertFalse(token.isActive)

            token.install(
                onGlobalEvent: { globalHits += 1 },
                localMask: [.keyDown],
                onLocalEvent: { event in
                    if event.keyCode == UInt16(kVK_Escape) {
                        localConsumedCount += 1
                        return nil
                    }
                    return event
                },
                onOtherApplicationActivated: { otherAppHits += 1 }
            )

            XCTAssertTrue(token.isActive)
            XCTAssertTrue(token.hasGlobalMonitor)
            XCTAssertTrue(token.hasLocalMonitor)
            XCTAssertTrue(token.hasWorkspaceObserver)
            XCTAssertEqual(backend.totalActiveCount, 3)

            // Global & local events fire cleanly.
            backend.triggerGlobalMouseDown()
            await Task.yield()
            XCTAssertEqual(globalHits, 1)

            XCTAssertNil(backend.triggerLocalKeyDown(keyCode: UInt16(kVK_Escape)))
            XCTAssertEqual(localConsumedCount, 1)
            XCTAssertNotNil(backend.triggerLocalKeyDown(keyCode: UInt16(kVK_ANSI_A)))
            XCTAssertEqual(localConsumedCount, 1)

            // Workspace activation ignores our own PID and triggers for other PIDs.
            backend.triggerWorkspaceActivation(pid: ownPID)
            await Task.yield()
            XCTAssertEqual(otherAppHits, 0)

            backend.triggerWorkspaceActivation(pid: 9999)
            await Task.yield()
            XCTAssertEqual(otherAppHits, 1)

            // Re-installing replaces all previous monitors cleanly without leaks.
            token.install(
                onGlobalEvent: { globalHits += 10 },
                localMask: [.keyDown],
                onLocalEvent: { $0 },
                onOtherApplicationActivated: { otherAppHits += 10 }
            )
            XCTAssertEqual(backend.totalActiveCount, 3)
            XCTAssertEqual(backend.removedEventMonitorIDs.count, 2)
            XCTAssertEqual(backend.removedWorkspaceObserverIDs.count, 1)

            // Invalidate removes everything and suppresses queued async callbacks from before invalidation.
            backend.triggerWorkspaceActivation(pid: 7777)
            token.invalidate()
            await Task.yield()
            XCTAssertFalse(token.isActive)
            XCTAssertEqual(backend.totalActiveCount, 0)
            XCTAssertEqual(otherAppHits, 1, "Queued callback from before invalidate() must be dropped")

            // Double invalidate is idempotent.
            let removedEventsAfterFirst = backend.removedEventMonitorIDs.count
            let removedWorkspaceAfterFirst = backend.removedWorkspaceObserverIDs.count
            token.invalidate()
            XCTAssertEqual(backend.removedEventMonitorIDs.count, removedEventsAfterFirst)
            XCTAssertEqual(backend.removedWorkspaceObserverIDs.count, removedWorkspaceAfterFirst)

            // Re-install and drop out of scope WITHOUT calling invalidate() -> deinit must clean up all 3!
            token.install(
                onGlobalEvent: {},
                localMask: [.keyDown],
                onLocalEvent: { $0 },
                onOtherApplicationActivated: {}
            )
            XCTAssertEqual(backend.totalActiveCount, 3)
        }

        XCTAssertEqual(backend.totalActiveCount, 0, "DismissMonitorToken.deinit must tear down all monitors and workspace observers")
    }

    // MARK: - 2. FloatingPanelHost Non-Activating Panel Invariants & Visibility Tracking

    @MainActor
    func testFloatingPanelHostNonActivatingInvariantsAndVisibilityTracking() {
        let menuBarPanel = NonActivatingFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 420),
            configuration: .menuBarPopover
        )
        XCTAssertTrue(menuBarPanel.canBecomeKey)
        XCTAssertFalse(menuBarPanel.canBecomeMain)
        XCTAssertTrue(menuBarPanel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(menuBarPanel.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(menuBarPanel.styleMask.contains(.borderless))
        XCTAssertTrue(menuBarPanel.isFloatingPanel)
        XCTAssertFalse(menuBarPanel.isOpaque)
        XCTAssertEqual(menuBarPanel.backgroundColor, .clear)
        XCTAssertTrue(menuBarPanel.hasShadow)
        XCTAssertFalse(menuBarPanel.hidesOnDeactivate)
        XCTAssertFalse(menuBarPanel.isMovableByWindowBackground)
        XCTAssertEqual(menuBarPanel.level, .popUpMenu)
        XCTAssertEqual(menuBarPanel.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .transient])
        XCTAssertEqual(menuBarPanel.animationBehavior, .none)

        let spotlightPanel = NonActivatingFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 596, height: 428),
            configuration: .spotlightUtility
        )
        XCTAssertTrue(spotlightPanel.canBecomeKey)
        XCTAssertFalse(spotlightPanel.canBecomeMain)
        XCTAssertEqual(spotlightPanel.level, .floating)
        XCTAssertEqual(
            spotlightPanel.collectionBehavior,
            [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        )
        XCTAssertEqual(spotlightPanel.animationBehavior, .utilityWindow)

        // FloatingPanelHost lifecycle, visibility tracking, monitor invalidation, and outside-click hit testing.
        let backend = RecordingDismissMonitorBackend()
        let host = FloatingPanelHost<NSViewController>(
            configuration: .spotlightUtility,
            monitorBackend: backend
        )
        var visibilityHistory: [Bool] = []
        host.onVisibilityChanged = { visibilityHistory.append($0) }

        XCTAssertFalse(host.visibility.isVisible)
        let firstPanel = host.ensurePanel(initialRect: NSRect(x: 100, y: 100, width: 400, height: 300)) {
            NSViewController()
        }
        let secondPanel = host.ensurePanel(initialRect: NSRect(x: 0, y: 0, width: 10, height: 10)) {
            XCTFail("ensurePanel must reuse existing panel")
            return NSViewController()
        }
        XCTAssertTrue(firstPanel === secondPanel)

        let panelRect = NSRect(x: 200, y: 200, width: 400, height: 300)
        let exemptRect = NSRect(x: 650, y: 800, width: 32, height: 24)
        XCTAssertFalse(host.isPointOutsidePanel(NSPoint(x: 250, y: 250), panelFrame: panelRect, exemptRects: [exemptRect]))
        XCTAssertFalse(host.isPointOutsidePanel(NSPoint(x: 660, y: 810), panelFrame: panelRect, exemptRects: [exemptRect]))
        XCTAssertTrue(host.isPointOutsidePanel(NSPoint(x: 50, y: 50), panelFrame: panelRect, exemptRects: [exemptRect]))

        host.show(frame: panelRect)
        host.dismissMonitors.install(onGlobalEvent: {}, onOtherApplicationActivated: {})
        XCTAssertTrue(host.visibility.isVisible)
        XCTAssertEqual(visibilityHistory, [true])
        XCTAssertEqual(backend.totalActiveCount, 2)

        host.close()
        XCTAssertFalse(host.visibility.isVisible)
        XCTAssertEqual(visibilityHistory, [true, false])
        XCTAssertEqual(backend.totalActiveCount, 0)

        // Closing again when already closed must not emit duplicate false notifications.
        host.close()
        XCTAssertEqual(visibilityHistory, [true, false])
    }

    // MARK: - 3. CommandConfirmationPanelController Workspace Dismiss & QuickSwitcherModel Teardown Safety

    @MainActor
    func testCommandConfirmationPanelDismissesAndCancelsIntentOnOtherAppActivation() async throws {
        let dir = try makeTempDir()
        let repo = dir.appendingPathComponent("confirm-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let project = DeckProject(path: repo.path)
        let t3Host = T3HostAdapter.noop(availability: .available())
        let store = try makeStore(projects: [project], t3Host: t3Host)
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:00.000Z",
            sessions: [
                makeAggregate(id: "claude:t3-confirm", state: .waitingInput, cwd: repo.path, title: "Confirm Target")
            ]
        ))
        store.prepareNew(project: project, prompt: "Run full build")
        let intent = try XCTUnwrap(store.intent)

        let backend = RecordingDismissMonitorBackend()
        let ownPID: pid_t = 5150
        var visibilityEvents: [Bool] = []

        do {
            let controller = CommandConfirmationPanelController(
                store: store,
                monitorBackend: backend,
                currentProcessIdentifier: { ownPID }
            )
            controller.onVisibilityChanged = { visibilityEvents.append($0) }

            XCTAssertFalse(controller.hasActiveStoreSubscription)
            XCTAssertFalse(controller.hasActiveDismissMonitors)

            controller.present(intent: intent)
            XCTAssertTrue(controller.visibility.isVisible)
            XCTAssertTrue(controller.hasActiveStoreSubscription)
            XCTAssertTrue(controller.hasActiveDismissMonitors)
            XCTAssertEqual(backend.activeWorkspaceCount, 1)
            XCTAssertEqual(visibilityEvents, [true])

            // Activating our own app does NOT dismiss the confirmation panel.
            backend.triggerWorkspaceActivation(pid: ownPID)
            await Task.yield()
            XCTAssertNotNil(store.intent)
            XCTAssertTrue(controller.visibility.isVisible)

            // Switching to another app cancels the pending intent and tears down monitors + subscription.
            backend.triggerWorkspaceActivation(pid: 9001)
            await Task.yield()
            XCTAssertNil(store.intent, "Workspace activation of another app must cancel pending ActionIntent")
            XCTAssertFalse(controller.visibility.isVisible)
            XCTAssertFalse(controller.hasActiveStoreSubscription)
            XCTAssertFalse(controller.hasActiveDismissMonitors)
            XCTAssertEqual(backend.totalActiveCount, 0)
            XCTAssertEqual(visibilityEvents, [true, false])

            // Present again and deallocate while still open -> deinit must remove all monitors cleanly.
            store.prepareNew(project: project, prompt: "Second prompt")
            let secondIntent = try XCTUnwrap(store.intent)
            controller.present(intent: secondIntent)
            XCTAssertEqual(backend.totalActiveCount, 3)
        }

        XCTAssertEqual(backend.totalActiveCount, 0, "Deallocating CommandConfirmationPanelController while open must release all monitors")
    }

    @MainActor
    func testQuickSwitcherModelHasNoRetainCycleAndSurvivesStoreScopeExit() async throws {
        // 1. Pure model retain-cycle & teardown safety (no AppKit NSPanel autoreleasepool noise).
        weak var weakPureStore: DeckStore?
        weak var weakPureModel: QuickSwitcherModel?

        do {
            let dir = try makeTempDir()
            let repo = dir.appendingPathComponent("qs-pure-repo", isDirectory: true)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

            let model: QuickSwitcherModel
            do {
                let store = try makeStore(projects: [DeckProject(path: repo.path)])
                weakPureStore = store
                store.ingestSnapshot(MonitorSnapshot(
                    capturedAt: "2026-12-25T10:00:00.000Z",
                    sessions: [
                        makeAggregate(id: "claude:qs-1", state: .working, cwd: repo.path, title: "Safe Teardown")
                    ]
                ))
                model = QuickSwitcherModel(store: store)
                weakPureModel = model
            }

            // Local `store` binding is out of scope, yet `model` still safely operates without unowned trap.
            model.resetForPresentation()
            model.query = "Safe"
            XCTAssertEqual(model.results.map(\.id), ["claude:qs-1"])
            _ = await model.submitSelection()
        }

        XCTAssertNil(weakPureModel, "QuickSwitcherModel must deallocate without retain cycles")
        XCTAssertNil(weakPureStore, "DeckStore must deallocate once QuickSwitcherModel releases it")

        // 2. QuickSwitcherPanelController show/dismiss via workspace switch & full teardown.
        weak var weakController: QuickSwitcherPanelController?
        let backend = RecordingDismissMonitorBackend()

        do {
            let dir = try makeTempDir()
            let repo = dir.appendingPathComponent("qs-panel-repo", isDirectory: true)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

            let store = try makeStore(projects: [DeckProject(path: repo.path)])
            let controller = QuickSwitcherPanelController(
                store: store,
                monitorBackend: backend,
                currentProcessIdentifier: { 1001 }
            )
            weakController = controller

            controller.show()
            XCTAssertTrue(controller.visibility.isVisible)
            XCTAssertEqual(backend.totalActiveCount, 3)

            // Workspace switch dismisses QuickSwitcher cleanly.
            backend.triggerWorkspaceActivation(pid: 2002)
            await Task.yield()
            XCTAssertFalse(controller.visibility.isVisible)
            XCTAssertEqual(backend.totalActiveCount, 0)
        }

        // Drain any main-queue AutoFocusingSearchField async callback & AppKit autorelease pool.
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 1.0)

        XCTAssertNil(weakController, "QuickSwitcherPanelController must deallocate without retain cycles")
        XCTAssertEqual(backend.totalActiveCount, 0)
    }

    // MARK: - 4. DeckPermissionsMonitor Unified Evaluation & Refresh Coalescing

    @MainActor
    func testPermissionsMonitorUnifiedEvaluationAndRefreshCoalescing() async throws {
        let clock = MutableClock()
        let accessibilityGranted = LockedState(false)
        let hasBundleID = LockedState(true)
        let axProbeCalls = LockedState(0)
        let notifProbeCalls = LockedState(0)
        let pendingNotifCallbacks = LockedState<[@Sendable (DeckPermissionStatus) -> Void]>([])

        let probes = DeckPermissionProbes(
            checkAccessibility: {
                axProbeCalls.mutate { $0 += 1 }
                return accessibilityGranted.get()
            },
            hasBundleIdentifier: {
                hasBundleID.get()
            },
            checkNotifications: { completion in
                notifProbeCalls.mutate { $0 += 1 }
                pendingNotifCallbacks.mutate { $0.append(completion) }
            }
        )

        let monitor = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .notDetermined, notifications: .notDetermined),
            signingStatus: .adHoc,
            coalescingInterval: 0.25,
            now: { clock.now() },
            probes: probes
        )

        // 1. First refresh executes both OS probes.
        monitor.refresh()
        XCTAssertEqual(axProbeCalls.get(), 1)
        XCTAssertEqual(notifProbeCalls.get(), 1)
        XCTAssertEqual(monitor.snapshot.accessibility, .denied)
        XCTAssertEqual(monitor.lastChecked, clock.now())

        // 2. Back-to-back calls within 250ms are coalesced (0 extra OS checks).
        clock.advance(by: 0.01)
        monitor.refresh()
        clock.advance(by: 0.04)
        monitor.refresh()
        clock.advance(by: 0.15)
        monitor.refresh()
        XCTAssertEqual(axProbeCalls.get(), 1)
        XCTAssertEqual(notifProbeCalls.get(), 1)

        // 3. Explicit force: true bypasses coalescing immediately and invalidates stale async callbacks.
        accessibilityGranted.set(true)
        monitor.refresh(force: true)
        XCTAssertEqual(axProbeCalls.get(), 2)
        XCTAssertEqual(notifProbeCalls.get(), 2)
        XCTAssertEqual(monitor.snapshot.accessibility, .granted)

        let callbacks = pendingNotifCallbacks.get()
        XCTAssertEqual(callbacks.count, 2)
        // Fire stale callback #1 with .denied -> must be ignored by generation guard!
        callbacks[0](.denied)
        await Task.yield()
        XCTAssertEqual(monitor.snapshot.notifications, .notDetermined)
        // Fire fresh callback #2 with .granted -> must apply!
        callbacks[1](.granted)
        await Task.yield()
        XCTAssertEqual(monitor.snapshot.notifications, .granted)

        // 4. After coalescing window elapses, non-forced refresh runs again.
        clock.advance(by: 0.30)
        accessibilityGranted.set(false)
        hasBundleID.set(false)
        monitor.refresh()
        XCTAssertEqual(axProbeCalls.get(), 3)
        XCTAssertEqual(notifProbeCalls.get(), 2, "Missing bundle ID must mark notifications unavailable without querying UNUserNotificationCenter")
        XCTAssertEqual(monitor.snapshot.accessibility, .denied)
        XCTAssertEqual(monitor.snapshot.notifications, .unavailable)

        // 5. Unified requirement evaluation on DeckPermissionsMonitor matches DeckPermissionRequirement.evaluate.
        let t3Host = T3HostAdapter.noop(availability: .available())
        let store = try makeStore(t3Host: t3Host)

        // Default prefs: notifications disabled, no T3 sidebar shortcuts -> 0 missing.
        let initialSummary = monitor.requirementsSummary(for: store)
        XCTAssertEqual(
            initialSummary.requirements,
            DeckPermissionRequirement.evaluate(
                snapshot: monitor.snapshot,
                preferences: store.preferences,
                t3DetectedAvailable: store.t3Availability.isAvailable
            )
        )
        XCTAssertEqual(initialSummary.missingCount, 0)
        XCTAssertFalse(initialSummary.hasMissing)

        // Enable notifications & bind a T3 sidebar shortcut -> both require attention when ungranted.
        XCTAssertTrue(store.edit(.notifications(true)))
        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        XCTAssertTrue(store.edit(.setHotkey(.t3Sidebar(digit: 1), f13)))

        let bothMissing = monitor.requirementsSummary(for: store)
        XCTAssertEqual(bothMissing.missingCount, 2)
        XCTAssertTrue(bothMissing.hasMissing)
        XCTAssertEqual(bothMissing.missing.map(\.kind), [.accessibility, .notifications])

        // Disabling T3 drops Accessibility requirement while keeping Notifications.
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        let notifOnly = monitor.requirementsSummary(for: store)
        XCTAssertEqual(notifOnly.missingCount, 1)
        XCTAssertEqual(notifOnly.missing.map(\.kind), [.notifications])
    }

    // MARK: - 5. DashboardView & PopoverInteractionModel Precomputed anchorLabels / isFavorite Consumption

    @MainActor
    func testDashboardViewAndPopoverConsumePrecomputedAnchorsFavoritesAndSurfaceReads() throws {
        let dir = try makeTempDir()
        let repoA = dir.appendingPathComponent("alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)

        let projA = DeckProject(path: repoA.path)
        let projB = DeckProject(path: repoB.path)
        let wsAnchor = DeckAnchor(label: "AlphaWS", target: .workspace(path: repoA.path, preferredHost: .t3))
        let sessionAnchor = DeckAnchor(label: "Hotfix", target: .session(sessionId: "claude:s1", titleHint: "Alpha Task"))

        let store = try makeStore(
            projects: [projA, projB],
            anchors: [wsAnchor, sessionAnchor],
            favorites: ["claude:s1"]
        )

        let popover = PopoverInteractionModel()
        store.registerSurface(popover)

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T10:15:00.000Z",
            sessions: [
                makeAggregate(id: "claude:s1", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Alpha Task"),
                makeAggregate(id: "codex:s2", harness: .codex, state: .working, cwd: repoB.path, title: "Beta Task")
            ]
        ))

        // End-to-end store -> DashboardSurfaceModel & PopoverInteractionModel carry precomputed anchorLabels and isFavorite.
        let dashItem1 = try XCTUnwrap(store.dashboardSurface.items.first(where: { $0.id == "claude:s1" }))
        let dashItem2 = try XCTUnwrap(store.dashboardSurface.items.first(where: { $0.id == "codex:s2" }))
        XCTAssertEqual(dashItem1.anchorLabels, ["AlphaWS", "Hotfix"])
        XCTAssertTrue(dashItem1.isFavorite)
        XCTAssertEqual(dashItem2.anchorLabels, [])
        XCTAssertFalse(dashItem2.isFavorite)

        let popoverParts = popover.partitionItems(in: store)
        XCTAssertEqual(popoverParts.attention.map(\.id), ["claude:s1"])
        XCTAssertEqual(popoverParts.attention.first?.anchorLabels, ["AlphaWS", "Hotfix"])
        XCTAssertEqual(popoverParts.attention.first?.isFavorite, true)
        XCTAssertEqual(popoverParts.secondary.map(\.id), ["codex:s2"])
        XCTAssertEqual(popoverParts.secondary.first?.anchorLabels, [])
        XCTAssertEqual(popoverParts.secondary.first?.isFavorite, false)

        // Prove DashboardView & PopoverInteractionModel read precomputed surface item fields directly
        // even when store.preferences has NO anchors/favorites configured.
        let emptyPrefsStore = try makeStore(projects: [projA])
        let syntheticSession = DeckSession(
            sessionId: "claude:synthetic",
            state: .waitingInput,
            title: "Synthetic Session",
            project: projA
        )
        let syntheticSnapshot = DeckSurfaceSnapshot(
            sessions: [syntheticSession],
            attentionQueue: [syntheticSession],
            waitingInputCount: 1,
            anchorLabelsBySessionID: ["claude:synthetic": ["InjectedAnchor"]],
            favoriteSessionIDs: ["claude:synthetic"]
        )

        let customSurface = DashboardSurfaceModel()
        customSurface.render(
            board: SessionStateEngine.boardState(from: syntheticSnapshot),
            snapshot: syntheticSnapshot
        )
        let ui = DeckViewState()
        let dashboardView = DashboardView(
            store: emptyPrefsStore,
            surface: customSurface,
            ui: ui,
            editCommands: {}
        )

        let resolvedSelected = try XCTUnwrap(dashboardView.selectedItem)
        XCTAssertEqual(resolvedSelected.id, "claude:synthetic")
        XCTAssertEqual(resolvedSelected.anchorLabels, ["InjectedAnchor"])
        XCTAssertTrue(resolvedSelected.isFavorite)

        let standalonePopover = PopoverInteractionModel()
        standalonePopover.render(snapshot: syntheticSnapshot)
        let standaloneAttention = standalonePopover.partitionItems().attention
        XCTAssertEqual(standaloneAttention.count, 1)
        XCTAssertEqual(standaloneAttention.first?.anchorLabels, ["InjectedAnchor"])
        XCTAssertEqual(standaloneAttention.first?.isFavorite, true)
    }
}
