@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Carbon.HIToolbox
import Combine
import Foundation
import XCTest

private final class CountingHotkeyBackend: HotkeyPlatformBackend {
    var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    var registerCalls: [(token: HotkeyRegistrationToken, keyCode: UInt16, modifiers: UInt32)] = []
    var unregisterCalls: [HotkeyRegistrationToken] = []
    var unregisterAllCalls: Int = 0
    var failingCombos: [HotkeyKeyCombo: OSStatus] = [:]

    func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus {
        registerCalls.append((token, keyCode, carbonModifiers))
        let combo = HotkeyKeyCombo(keyCode: keyCode, carbonModifiers: carbonModifiers)
        return failingCombos[combo] ?? noErr
    }

    func unregisterHotKey(token: HotkeyRegistrationToken) {
        unregisterCalls.append(token)
    }

    func unregisterAll() {
        unregisterAllCalls += 1
    }

    func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] { [] }
    func suspendSystemSymbolicHotKeys() {}
    func resumeSystemSymbolicHotKeys() {}
    func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool) {}
    func removeKeyDownMonitor() {}
}

final class Wave1UIHardwareFixesTests: XCTestCase {

    // MARK: - 1. MenuBar Light Disabled-Rule Fallthrough & Tone Mapping

    func testMenuBarLightDisabledTopRuleFallsThroughToNextEnabledState() throws {
        var config = AmbientLightingConfig.standard
        // Default priority order: error -> waitingInput -> finished -> working -> idle
        var errorRule = config.rule(for: .error)
        errorRule.enabled = false
        config.setRule(errorRule, for: .error)

        // Error disabled + waitingInput enabled -> falls through to waitingInput (amber), not blank!
        let errAndWait = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [],
            attentionQueue: [],
            waitingInputCount: 2,
            unseenErrorCount: 1,
            workingCount: 3,
            unseenFinishedCount: 1,
            menuBarLightEnabled: true,
            lighting: .standard,
            menuBarLighting: config
        ))
        XCTAssertEqual(errAndWait.lightBar?.rule, config.rule(for: .waitingInput))
        XCTAssertEqual(StatusBarIconSurface.tone(for: errAndWait), .waiting)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: errAndWait), " 2")

        // Also disable waitingInput -> falls through to finished (green).
        var waitRule = config.rule(for: .waitingInput)
        waitRule.enabled = false
        config.setRule(waitRule, for: .waitingInput)

        let fallthroughFinished = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [],
            attentionQueue: [],
            waitingInputCount: 2,
            unseenErrorCount: 1,
            workingCount: 3,
            unseenFinishedCount: 4,
            menuBarLightEnabled: true,
            lighting: .standard,
            menuBarLighting: config
        ))
        XCTAssertEqual(fallthroughFinished.lightBar?.rule, config.rule(for: .finished))
        XCTAssertEqual(StatusBarIconSurface.tone(for: fallthroughFinished), .finished)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: fallthroughFinished), " 4")

        // Also disable finished -> falls through to working (blue).
        var finishedRule = config.rule(for: .finished)
        finishedRule.enabled = false
        config.setRule(finishedRule, for: .finished)

        let fallthroughWorking = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [],
            attentionQueue: [],
            waitingInputCount: 2,
            unseenErrorCount: 1,
            workingCount: 3,
            unseenFinishedCount: 4,
            menuBarLightEnabled: true,
            lighting: .standard,
            menuBarLighting: config
        ))
        XCTAssertEqual(fallthroughWorking.lightBar?.rule, config.rule(for: .working))
        XCTAssertEqual(StatusBarIconSurface.tone(for: fallthroughWorking), .running)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: fallthroughWorking), " 3")

        // Disable working too (all active states disabled) -> lightBar is nil,
        // while indicator still falls back to highest-priority active state (.error) so badge stays legible.
        var workingRule = config.rule(for: .working)
        workingRule.enabled = false
        config.setRule(workingRule, for: .working)

        let allDisabled = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [],
            attentionQueue: [],
            waitingInputCount: 2,
            unseenErrorCount: 1,
            workingCount: 3,
            unseenFinishedCount: 4,
            menuBarLightEnabled: true,
            lighting: .standard,
            menuBarLighting: config
        ))
        XCTAssertNil(allDisabled.lightBar)
        XCTAssertEqual(StatusBarIconSurface.tone(for: allDisabled), .error)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: allDisabled), " 1")
    }

    func testMenuBarSemanticToneAndAmbientStateKeyRoundTrip() {
        for key in [AmbientStateKey.error, .waitingInput, .finished, .working] {
            let tone = MenuBarSemanticTone(ambientState: key)
            XCTAssertEqual(tone.ambientStateKey, key)
            XCTAssertNotNil(MenuBarLight(state: key, lighting: .standard))
            XCTAssertEqual(MenuBarLight(state: key, lighting: .standard), MenuBarLight(tone: tone, lighting: .standard))
        }
        XCTAssertEqual(MenuBarSemanticTone(ambientState: .idle), .idle)
        XCTAssertNil(MenuBarSemanticTone.idle.ambientStateKey)
        XCTAssertNil(MenuBarSemanticTone.syncWarning.ambientStateKey)
        XCTAssertNil(MenuBarLight(state: .idle, lighting: .standard))
    }

    // MARK: - 2. HotkeyCenter Single-Sync-Per-Bind & MacHotkeyPlatformBackend Deinit Safety

    @MainActor
    func testHotkeyCenterBindPerformsSingleSyncWithoutReentrancyStorm() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w1-hotkey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeckStore(
            persistence: PreferenceStore(url: dir.appendingPathComponent("preferences.json")),
            defaultProject: nil
        )
        let backend = CountingHotkeyBackend()
        let center = HotkeyCenter(store: store, backend: backend)

        // Mirror DeckAppDelegate.updatePreferences wiring that previously caused re-entrant sync() calls.
        store.preferencesChanged = { [weak center] in
            center?.sync()
        }

        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        XCTAssertFalse(store.preferences.globalHotkeys)
        XCTAssertEqual(center.bind(f13, to: .attentionQueue), .bound(f13))
        XCTAssertEqual(center.syncExecutionCount, 1, "Binding from globalHotkeys=false must execute sync() exactly once")
        XCTAssertEqual(backend.registerCalls.count, 1, "RegisterEventHotKey must be invoked exactly once per bind")

        // Unbinding must also execute sync() once rather than twice via preferencesChanged.
        XCTAssertEqual(center.bind(nil, to: .attentionQueue), .unbound)
        XCTAssertEqual(center.syncExecutionCount, 2)
        XCTAssertEqual(backend.unregisterCalls.count, 1)

        // Layer-3 Carbon registration failure should attempt once + revert once (no extra re-entrant syncs).
        let f14 = try XCTUnwrap(HotkeyShortcut.functionKey(14))
        backend.failingCombos[f14.combo] = OSStatus(eventHotKeyExistsErr)
        let failOutcome = center.bind(f14, to: .quickSwitcher)
        if case .rejected(.carbonRegistrationFailed(let status, _)) = failOutcome {
            XCTAssertEqual(status, Int32(eventHotKeyExistsErr))
        } else {
            XCTFail("Expected carbonRegistrationFailed, got \(failOutcome)")
        }
        XCTAssertEqual(center.syncExecutionCount, 4, "Failed Layer-3 bind must perform exactly 1 attempt + 1 revert sync")
        XCTAssertEqual(backend.registerCalls.count, 2, "Failed combo must only be passed to RegisterEventHotKey once")
        XCTAssertNotNil(center.issuesByTarget[.quickSwitcher])
    }

    @MainActor
    func testMacHotkeyPlatformBackendCallbackBoxIsSafeAfterBackendDeallocation() async {
        var receivedTokens: [HotkeyRegistrationToken] = []
        var liveBox: MacHotkeyPlatformBackend.CallbackBox?

        do {
            let backend = MacHotkeyPlatformBackend()
            backend.onHotKeyPressed = { token in
                receivedTokens.append(token)
            }
            let box = backend.makeCallbackBoxForTesting()
            liveBox = box

            // While alive, dispatch delivers to onHotKeyPressed on the main queue.
            box.dispatchPress(token: 7)
            await Task.yield()
            let delivered = expectation(description: "live press delivered")
            DispatchQueue.main.async { delivered.fulfill() }
            await fulfillment(of: [delivered], timeout: 1.0)
            XCTAssertEqual(receivedTokens, [7])
            // Leaving scope deallocates `backend` and invalidates `box`.
        }

        // Dispatching an in-flight keypress after backend deallocation must safely no-op (zero UAF).
        XCTAssertNil(liveBox?.snapshotOwner())
        liveBox?.dispatchPress(token: 99)
        let drained = expectation(description: "post-deinit dispatch drained")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 1.0)
        XCTAssertEqual(receivedTokens, [7], "Deallocated backend must never receive stale hotkey dispatches")
    }

    // MARK: - 3. AmbientLiveState Low-Freq vs High-Freq Isolation & Local Preview Timer Hygiene

    @MainActor
    func testAmbientLiveStateIsolates25HzRGBFramesFromLowFrequencyStatusObservers() {
        let live = AmbientLiveState()
        var statusEmissions = 0
        var frameEmissions = 0
        var hardwareActiveHistory: [Bool] = []

        let statusSub = live.objectWillChange.sink { _ in statusEmissions += 1 }
        let frameSub = live.frame.objectWillChange.sink { _ in frameEmissions += 1 }
        let hwSub = live.$snapshot
            .map(\.hardwareActive)
            .removeDuplicates()
            .dropFirst()
            .sink { hardwareActiveHistory.append($0) }
        defer {
            statusSub.cancel()
            frameSub.cancel()
            hwSub.cancel()
        }

        // Initial activation with RGB frame -> emits once on status, once on frame, once on hardwareActive.
        let frame0 = [UInt8](repeating: 10, count: 603)
        live.update(AmbientLiveSnapshot(rgb: frame0, label: "工作中 · 左右往返", hardwareActive: true))
        XCTAssertEqual(statusEmissions, 1)
        XCTAssertEqual(frameEmissions, 1)
        XCTAssertEqual(hardwareActiveHistory, [true])
        XCTAssertEqual(live.label, "工作中 · 左右往返")
        XCTAssertTrue(live.hardwareActive)
        XCTAssertTrue(live.hasHardwareFrame)
        XCTAssertEqual(live.rgb, frame0)
        XCTAssertEqual(live.snapshot.rgb, frame0)

        // 25 subsequent RGB-only frame updates must NOT fire AmbientLiveState.objectWillChange.
        for step in 1...25 {
            let nextRGB = [UInt8](repeating: UInt8(step * 5), count: 603)
            live.update(AmbientLiveSnapshot(rgb: nextRGB, label: "工作中 · 左右往返", hardwareActive: true))
        }
        XCTAssertEqual(statusEmissions, 1, "25Hz RGB-only updates must not trigger low-frequency status objectWillChange")
        XCTAssertEqual(frameEmissions, 26, "High-frequency frame observer must receive every distinct RGB frame")
        XCTAssertEqual(hardwareActiveHistory, [true])
        XCTAssertEqual(live.rgb?.first, 125)
        XCTAssertEqual(live.snapshot.rgb?.first, 125)

        // Label change triggers exactly 1 low-frequency status emission.
        live.update(AmbientLiveSnapshot(rgb: live.rgb, label: "等待输入 · 呼吸", hardwareActive: true))
        XCTAssertEqual(statusEmissions, 2)
        XCTAssertEqual(frameEmissions, 26)

        // Clearing RGB (e.g. window hidden) flips hasHardwareFrame and notifies status & frame once.
        live.update(AmbientLiveSnapshot(rgb: nil, label: "等待输入 · 呼吸", hardwareActive: true))
        XCTAssertEqual(statusEmissions, 3)
        XCTAssertEqual(frameEmissions, 27)
        XCTAssertFalse(live.hasHardwareFrame)
        XCTAssertNil(live.rgb)
        XCTAssertNil(live.snapshot.rgb)
    }

    @MainActor
    func testLocalAmbientPreviewModelDrivesTimerOnlyWhenVisibleAndAnimating() {
        let model = LocalAmbientPreviewModel()
        let project = DeckProject(path: "/tmp/preview")
        let working = DeckSession(sessionId: "w1", state: .working, title: "W1", project: project)

        // Steady style does not animate -> no timer started even when visible.
        model.configure(
            activity: AmbientActivity([working]),
            config: .minimal,
            visible: true,
            frameInterval: 1.0 / 30.0
        )
        XCTAssertTrue(model.hasRendered)
        XCTAssertFalse(model.isAnimating)
        XCTAssertFalse(model.hasActiveTimer)

        // Standard config uses .pingPong for .working -> starts timer when visible, stops when hidden.
        model.configure(
            activity: AmbientActivity([working]),
            config: .standard,
            visible: true,
            frameInterval: 1.0 / 30.0
        )
        XCTAssertTrue(model.isAnimating)
        XCTAssertTrue(model.hasActiveTimer)

        model.setVisible(false)
        XCTAssertFalse(model.hasActiveTimer, "Hiding the window must immediately stop the local preview timer")
    }

    // MARK: - 4. PopoverInteractionModel Memoization & Keyboard Nav Consistency

    @MainActor
    func testPopoverInteractionModelMemoizesPartitionsAndMatchesRenderedListWhenProjectFilterStales() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w1-popover-\(UUID().uuidString)", isDirectory: true)
        let projA = dir.appendingPathComponent("proj-a", isDirectory: true)
        let projB = dir.appendingPathComponent("proj-b", isDirectory: true)
        try FileManager.default.createDirectory(at: projA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeckStore(
            persistence: PreferenceStore(url: dir.appendingPathComponent("preferences.json")),
            defaultProject: projA.path
        )
        XCTAssertTrue(store.addProject(projB.path))

        let popover = PopoverInteractionModel()
        store.registerSurface(popover)

        func makeAgg(_ id: String, state: DeckState, cwd: String, title: String) -> MonitorSessionAggregate {
            MonitorSessionAggregate(
                sessionId: id,
                harness: .claude,
                rootInstanceId: id,
                aggregatedState: state,
                updatedAt: "2026-12-25T10:00:00.000Z",
                instances: [
                    MonitorInstanceState(
                        instanceId: id,
                        sessionId: id,
                        harness: .claude,
                        primaryState: state,
                        lifecycle: .alive,
                        stateSince: "2026-12-25T10:00:00.000Z",
                        lastSeenAt: "2026-12-25T10:00:00.000Z",
                        metadata: .init(cwd: cwd, title: title)
                    )
                ]
            )
        }

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T10:00:01.000Z",
            sessions: [
                makeAgg("claude:wait-a", state: .waitingInput, cwd: projA.path, title: "Wait A"),
                makeAgg("claude:work-b", state: .working, cwd: projB.path, title: "Work B")
            ]
        ))

        // Repeated calls with unchanged snapshot/filter/project reuse the memoized partition.
        let p1 = popover.partitionItems(in: store)
        let rebuildsAfterFirst = popover.partitionRebuildCount
        XCTAssertEqual(p1.attention.map(\.id), ["claude:wait-a"])
        XCTAssertEqual(p1.secondary.map(\.id), ["claude:work-b"])

        _ = popover.partitionItems(in: store)
        _ = popover.focusedSession(in: store)
        popover.moveFocus(by: 1, store: store)
        popover.moveFocus(by: 1, store: store)
        XCTAssertEqual(
            popover.partitionRebuildCount,
            rebuildsAfterFirst,
            "Repeated partition/focus reads and arrow key navigation must reuse the memoized partition"
        )

        // Identical snapshot re-delivery must not invalidate the cache.
        popover.render(snapshot: store.surfaceSnapshot)
        _ = popover.partitionItems(in: store)
        XCTAssertEqual(popover.partitionRebuildCount, rebuildsAfterFirst)

        // Stale selectedProjectID (not present in store.allProjects): keyboard navigation passing `store`
        // must match the rendered fallback list (all sessions) rather than seeing an empty list.
        popover.selectedProjectID = UUID()
        popover.focusedSessionID = nil
        let renderedIDs = popover.visibleSessions(in: store).map(\.id)
        XCTAssertEqual(renderedIDs, ["claude:wait-a", "claude:work-b"])

        popover.moveFocus(by: 1, store: store)
        XCTAssertEqual(popover.focusedSession(in: store)?.id, "claude:wait-a")
        popover.moveFocus(by: 1, store: store)
        XCTAssertEqual(popover.focusedSession(in: store)?.id, "claude:work-b")

        // Changing filter invalidates cache cleanly.
        popover.filter = .running
        let runningOnly = popover.partitionItems(in: store)
        XCTAssertTrue(runningOnly.attention.isEmpty)
        XCTAssertEqual(runningOnly.secondary.map(\.id), ["claude:work-b"])
        XCTAssertGreaterThan(popover.partitionRebuildCount, rebuildsAfterFirst)
    }

    // MARK: - 5. QuickSwitcherModel.focusTrigger & CommandConfirmationPanelController Subscription Scoping

    @MainActor
    func testQuickSwitcherFocusTriggerIncrementsOnPresentationAndConfirmationControllerHasNoIdleSubscription() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ad-w1-qs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeckStore(
            persistence: PreferenceStore(url: dir.appendingPathComponent("preferences.json")),
            defaultProject: nil
        )
        let switcher = QuickSwitcherModel(store: store)
        XCTAssertEqual(switcher.focusTrigger, 0)

        switcher.resetForPresentation()
        XCTAssertEqual(switcher.focusTrigger, 1)

        switcher.query = "abc"
        switcher.resetForPresentation()
        XCTAssertEqual(switcher.query, "")
        XCTAssertEqual(switcher.focusTrigger, 2)

        let confirmationController = CommandConfirmationPanelController(store: store)
        XCTAssertFalse(confirmationController.isVisible)
        XCTAssertFalse(
            confirmationController.hasActiveStoreSubscription,
            "CommandConfirmationPanelController must not subscribe to store.objectWillChange while closed"
        )
    }
}
