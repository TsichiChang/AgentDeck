@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Combine
import Foundation
import XCTest

final class Wave2CoreHostTests: XCTestCase {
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
            .appendingPathComponent("agentdeck-wave2-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeAggregate(
        id: String,
        harness: DeckHarness = .claude,
        state: DeckState = .working,
        reason: String = "running",
        cwd: String = "/tmp/ws-alpha",
        title: String = "Session",
        updatedAt: String = "2026-12-25T05:30:00.000Z"
    ) -> MonitorSessionAggregate {
        TestSupport.aggregate(
            id: id,
            harness: harness,
            state: state,
            reason: reason,
            cwd: cwd,
            title: title,
            updatedAt: updatedAt
        )
    }

    // MARK: - 1. Off-Main Async Host Resolution, Stale Generation Drop, T3 Availability & Catalog Sync

    @MainActor
    func testMonitorStreamResolvesHostsOffMainActorAndDropsStaleOutOfOrderGenerations() async throws {
        let resolver = GatedAsyncTestHostResolver()
        let streamControl = ControlledMonitorStream()
        let store = DeckStore(
            monitor: streamControl,
            t3Host: .noop(),
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil,
            hostResolver: resolver
        )

        store.startMonitoring()
        defer { store.stopMonitoring(synchronously: false) }

        let snap1 = MonitorSnapshot(
            capturedAt: "2026-12-25T05:30:01.000Z",
            sessions: [makeAggregate(id: "claude:s1", state: .working, title: "Slow Stale Snapshot")]
        )
        let snap2 = MonitorSnapshot(
            capturedAt: "2026-12-25T05:30:02.000Z",
            sessions: [makeAggregate(id: "claude:s2", state: .waitingInput, title: "Fast Fresh Snapshot")]
        )

        resolver.blockSnapshot(capturedAt: snap1.capturedAt)
        streamControl.yield(.connected)
        streamControl.yield(.snapshot(snap1))

        // Wait until snap1 is actively executing resolveHosts on the background utility queue.
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            resolver.hasEntered(capturedAt: snap1.capturedAt)
        }

        // Now emit snap2 while snap1 is still blocked; snap2 resolves immediately and commits.
        streamControl.yield(.snapshot(snap2))
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            store.sessions.map(\.id) == ["claude:s2"]
        }

        // Unblock snap1 — its resolution completes AFTER snap2 and must be dropped by the generation counter!
        resolver.releaseSnapshot(capturedAt: snap1.capturedAt)
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            resolver.hasCompleted(capturedAt: snap1.capturedAt)
        }
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(store.sessions.map(\.id), ["claude:s2"], "Stale out-of-order snapshot must never overwrite newer committed state")
        XCTAssertTrue(resolver.allCallsRanOffMainThread, "All async stream host resolutions must run off @MainActor")
        XCTAssertGreaterThanOrEqual(resolver.resolvedCount, 2)
    }

    @MainActor
    func testRefreshT3AvailabilityRunsOffMainActorAndUpdatesSlices() async throws {
        let dir = try makeTempDir()
        let fakeHome = dir.appendingPathComponent("home", isDirectory: true)
        let fakeApps = dir.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeApps, withIntermediateDirectories: true)

        // 1. Verify detectAvailability() executes off @MainActor via T3SystemBackend without scanning host /Applications.
        let fakeAppA = dir.appendingPathComponent("T3 Code A.app", isDirectory: true)
        let fakeAppB = dir.appendingPathComponent("T3 Code B.app", isDirectory: true)
        let backend = ThreadCheckingT3Backend()
        backend.setResolvedAppURL(fakeAppA)
        let adapter = T3HostAdapter(
            homeDirectory: fakeHome.path,
            environment: ["PATH": "/nonexistent"],
            applicationDirectories: nil,
            cliSearchPaths: [],
            system: backend
        )
        let store = DeckStore(
            t3Host: adapter,
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil
        )
        XCTAssertEqual(store.t3Availability.appBundlePath, T3Paths.normalizePath(fakeAppA.path))

        backend.setResolvedAppURL(fakeAppB)
        backend.resetThreadChecks()

        var prefChanges = 0
        let cancellable = store.preferencesSlice.objectWillChange.sink { _ in prefChanges += 1 }
        defer { cancellable.cancel() }

        await store.refreshT3AvailabilityAsync()

        XCTAssertTrue(backend.sawOffMainCall, "refreshT3Availability must execute detectAvailability off @MainActor")
        XCTAssertFalse(backend.sawMainThreadCall, "refreshT3Availability must not invoke detectAvailability on @MainActor")
        XCTAssertEqual(store.t3Availability.appBundlePath, T3Paths.normalizePath(fakeAppB.path))
        XCTAssertEqual(store.preferencesSlice.t3Availability.appBundlePath, T3Paths.normalizePath(fakeAppB.path))
        XCTAssertGreaterThan(prefChanges, 0)

        // 2. Verify unavailable -> available transition in an isolated sandbox updates t3Available & availableHosts.
        let sandboxAdapter = T3HostAdapter(
            homeDirectory: fakeHome.path,
            environment: ["PATH": "/nonexistent"],
            applicationDirectories: [fakeApps.path],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let sandboxStore = DeckStore(
            t3Host: sandboxAdapter,
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil
        )
        XCTAssertFalse(sandboxStore.t3Availability.isAvailable)
        XCTAssertFalse(sandboxStore.preferencesSlice.t3Available)
        XCTAssertFalse(sandboxStore.preferencesSlice.availableHosts.contains(.t3))

        let installedApp = fakeApps.appendingPathComponent("T3 Code (Beta).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: installedApp, withIntermediateDirectories: true)

        await sandboxStore.refreshT3AvailabilityAsync()

        XCTAssertTrue(sandboxStore.t3Availability.isAvailable)
        XCTAssertTrue(sandboxStore.preferencesSlice.t3Available)
        XCTAssertTrue(sandboxStore.preferencesSlice.availableHosts.contains(.t3))
    }

    @MainActor
    func testHarnessCatalogPropagationUpdatesLabelsAndRunsOnMonitorConnect() async throws {
        let dir = try makeTempDir()
        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data("""
        [
          { "id": "claude", "displayName": "Claude Code", "shortLabel": "Claude" },
          { "id": "synced-agent", "displayName": "Synced Agent", "shortLabel": "SyncedX", "setup": true }
        ]
        """.utf8).write(to: srcDir.appendingPathComponent("harnesses.json"))
        let syncedCatalog = HarnessCatalog.load(fromRuntimeDirectory: dir)

        let catalogBox = LockedValueBox<HarnessCatalog>(.bundledDefault)
        let streamControl = ControlledMonitorStream()
        let store = DeckStore(
            monitor: streamControl,
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil,
            harnessCatalog: .bundledDefault,
            harnessCatalogProvider: { catalogBox.get() }
        )

        let customHarness = try XCTUnwrap(DeckHarness(rawValue: "synced-agent"))
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T05:35:00.000Z",
            sessions: [makeAggregate(id: "synced-agent:job-1", harness: customHarness, state: .working)]
        ))
        XCTAssertEqual(store.dashboardSurface.items.first?.harnessLabel, "synced-agent")

        // Simulate AgentMonitorRuntime.prepareAsync() completing right before .connected arrives.
        catalogBox.set(syncedCatalog)
        store.startMonitoring()
        defer { store.stopMonitoring(synchronously: false) }
        streamControl.yield(.connected)

        await TestSupport.waitUntil(timeout: .seconds(2)) {
            store.surfaceSnapshot.harnessCatalog == syncedCatalog
        }
        XCTAssertEqual(store.dashboardSurface.items.first?.harnessLabel, "SyncedX")

        // Calling updateHarnessCatalog again with the identical catalog is a no-op (zero didUpdate churn).
        var updates = 0
        store.didUpdate = { updates += 1 }
        store.updateHarnessCatalog(syncedCatalog)
        XCTAssertEqual(updates, 0)
    }

    // MARK: - 2. PreferenceStoring, InMemoryPreferenceStore, Corrupt Protection & Async Serialized Writes

    @MainActor
    func testInMemoryPreferenceStoreZeroDiskRulesAndDeckStoreIntegration() throws {
        let memStore = InMemoryPreferenceStore()
        XCTAssertNil(memStore.storageURL)

        let store = DeckStore(persistence: memStore, defaultProject: nil)
        XCTAssertTrue(store.edit(.hotkeys(true)))
        XCTAssertTrue(store.edit(.color(.working, "#12ab34")))
        XCTAssertTrue(store.edit(.saveProfile("Focus")))
        XCTAssertFalse(store.edit(.color(.working, "not-hex")))
        XCTAssertEqual(memStore.currentPreferences?.globalHotkeys, true)
        XCTAssertEqual(memStore.currentPreferences?.colors["working"], "12AB34")
        XCTAssertEqual(memStore.currentPreferences?.profiles.map(\.name), ["Focus"])
    }

    func testPreferenceStoreAsyncSerializedWriteCoalescingFlushCorruptProtectionAndLegacyMigration() throws {
        let dir = try makeTempDir()

        // 1. Legacy key migration (`followSlot`, `running`/`waiting`/`done`/`unknown`)
        let legacyURL = dir.appendingPathComponent("legacy.json")
        let legacyJSON = """
        {
          "followSlot": -1,
          "colors": {
            "running": "#112233",
            "waiting": "#445566",
            "done": "#778899",
            "unknown": "#aabbcc"
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)
        let legacyStore = PreferenceStore(url: legacyURL, writeMode: .asynchronous)
        let loadedLegacy = legacyStore.load(defaultProject: nil)
        XCTAssertNil(loadedLegacy.warning)
        XCTAssertFalse(loadedLegacy.value.ambientEnabled, "Legacy followSlot == -1 must migrate to ambientEnabled == false")
        XCTAssertEqual(loadedLegacy.value.colors["working"], "112233")
        XCTAssertEqual(loadedLegacy.value.colors["waiting_input"], "445566")
        XCTAssertEqual(loadedLegacy.value.colors["finished"], "778899")
        XCTAssertEqual(loadedLegacy.value.colors["stale"], "AABBCC")

        // 2. Rapid burst of async edits serializes cleanly and persists latest value on flush()
        let asyncURL = dir.appendingPathComponent("async-prefs.json")
        let asyncStore = PreferenceStore(url: asyncURL, writeMode: .asynchronous)
        var current = asyncStore.load(defaultProject: nil).value
        for idx in 1...12 {
            let hex = String(format: "%06X", idx * 0x010101)
            current = try asyncStore.apply(.color(.working, hex), to: current)
        }
        current = try asyncStore.apply(.menuBarLightEnabled(true), to: current)
        current = try asyncStore.apply(.menuBarIconEnabled(false), to: current)
        asyncStore.flush()

        let reloaded = PreferenceStore(url: asyncURL).load(defaultProject: nil).value
        XCTAssertEqual(reloaded.colors["working"], "0C0C0C")
        XCTAssertEqual(reloaded.menuBarLightEnabled, true)
        XCTAssertEqual(reloaded.menuBarIconEnabled, false)

        // 3. Corrupt-file invariant: never overwrite an unreadable preferences.json (even in async mode,
        //    and even if externally corrupted AFTER a valid load/save!)
        let corruptPayload = Data("{corrupt json!!!".utf8)
        try corruptPayload.write(to: asyncURL)
        do {
            _ = try asyncStore.apply(.hotkeys(true), to: current)
            XCTFail("Expected PreferenceStore.Rejection when disk file was externally corrupted")
        } catch is PreferenceStore.Rejection {
            XCTAssertEqual(try Data(contentsOf: asyncURL), corruptPayload, "Corrupt file bytes must remain untouched")
        }

        // Also verify initial corrupt file is never overwritten in async mode.
        let brokenURL = dir.appendingPathComponent("broken-async.json")
        try corruptPayload.write(to: brokenURL)
        let brokenStore = PreferenceStore(url: brokenURL, writeMode: .asynchronous)
        let brokenLoaded = brokenStore.load(defaultProject: nil)
        XCTAssertNotNil(brokenLoaded.warning)
        do {
            _ = try brokenStore.apply(.notifications(true), to: brokenLoaded.value)
            XCTFail("Expected PreferenceStore.Rejection on initially corrupt file")
        } catch is PreferenceStore.Rejection {
            XCTAssertEqual(try Data(contentsOf: brokenURL), corruptPayload)
        }
    }

    // MARK: - 3. Pure SessionStateEngine Dirty Watermarks & Async Serialized Read-State Writer

    @MainActor
    func testPureSessionStateEngineEmitsDirtyWatermarksWithoutSyncDiskIOAndDeckStoreFlushesOnStop() throws {
        struct SimulatedDiskError: Error {}

        let readStore = SpySessionReadStateStore()
        var engine = SessionStateEngine(readStateStore: readStore)

        let finished = makeAggregate(id: "codex:done-1", harness: .codex, state: .finished, reason: "turn_completed")
        let errorAgg = makeAggregate(id: "claude:err-1", harness: .claude, state: .error, reason: "runtime_error")
        let snapshot = MonitorSnapshot(capturedAt: "2026-12-25T05:40:00.000Z", sessions: [finished, errorAgg])

        let ingestUpdate = engine.ingest(snapshot: snapshot)
        XCTAssertNil(ingestUpdate.dirtyWatermarks)
        XCTAssertEqual(readStore.saveCallCount, 0)

        let ackUpdate = engine.acknowledge(sessionID: finished.sessionId)
        XCTAssertNotNil(ackUpdate.dirtyWatermarks?[finished.sessionId])
        XCTAssertEqual(readStore.saveCallCount, 0, "Pure SessionStateEngine.acknowledge must never call readStateStore.save synchronously")

        let selectUpdate = engine.select(sessionID: errorAgg.sessionId, acknowledge: true)
        XCTAssertEqual(Set((selectUpdate.dirtyWatermarks ?? [:]).keys), [finished.sessionId, errorAgg.sessionId])
        XCTAssertEqual(readStore.saveCallCount, 0, "Pure SessionStateEngine.select must never call readStateStore.save synchronously")

        // Now verify DeckStore dispatches dirty watermarks asynchronously off @MainActor and flushes on stopMonitoring(synchronously: true).
        let deckReadStore = SpySessionReadStateStore()
        let store = DeckStore(
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil,
            readStateStore: deckReadStore
        )
        store.ingestSnapshot(snapshot)
        store.acknowledgeSession(finished.sessionId)
        store.selectSession(errorAgg.sessionId, acknowledge: true)
        store.stopMonitoring(synchronously: true)

        XCTAssertEqual(Set(deckReadStore.watermarks.keys), [finished.sessionId, errorAgg.sessionId])
        XCTAssertTrue(deckReadStore.allSavesRanOffMainThread, "Watermark persistence must execute off @MainActor")

        // Verify background read-state save error surfaces cleanly on flush.
        deckReadStore.setSaveFailure(SimulatedDiskError())
        let third = makeAggregate(id: "claude:err-2", harness: .claude, state: .error, reason: "runtime_error")
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-25T05:41:00.000Z", sessions: [third]))
        store.acknowledgeSession(third.sessionId)
        store.flushPersistence()
        XCTAssertEqual(store.message, "已读记录保存失败，重启后可能再次提醒。")
        XCTAssertEqual(store.feedbackBannerSlice.message, "已读记录保存失败，重启后可能再次提醒。")
    }

    // MARK: - 4. Focused CLT-Safe StoreSlices Isolated Change Notifications

    @MainActor
    func testStoreSlicesEmitIsolatedNotificationsOnlyWhenTheirOwnSliceChanges() async throws {
        let dir = try makeTempDir()
        let ws = dir.appendingPathComponent("repo-slice", isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)

        let streamControl = ControlledMonitorStream()
        let performer = RecordingHostActionPerformer(hostKind: .t3, isActionAvailable: true)
        let store = DeckStore(
            monitor: streamControl,
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(),
            defaultProject: ws.path,
            hostResolver: StaticSliceHostResolver(hosts: [
                "claude:t3-1": .t3(.init(threadId: "thr-slice-1", workspaceRoot: ws.path, environmentId: "env-slice"))
            ]),
            actionPerformers: [performer]
        )

        var prefCount = 0
        var gateCount = 0
        var feedbackCount = 0
        var monitorCount = 0
        let c1 = store.preferencesSlice.objectWillChange.sink { _ in prefCount += 1 }
        let c2 = store.commandGateSlice.objectWillChange.sink { _ in gateCount += 1 }
        let c3 = store.feedbackBannerSlice.objectWillChange.sink { _ in feedbackCount += 1 }
        let c4 = store.monitorStatusSlice.objectWillChange.sink { _ in monitorCount += 1 }
        defer { c1.cancel(); c2.cancel(); c3.cancel(); c4.cancel() }

        func resetCounts() {
            prefCount = 0
            gateCount = 0
            feedbackCount = 0
            monitorCount = 0
        }

        // 1. Feedback banner updates notify ONLY feedbackBannerSlice (and duplicate values emit 0).
        store.message = "Hello banner"
        store.message = "Hello banner"
        store.hotkeyMessage = "Hotkey ready"
        store.ambientMessage = "Ambient ready"
        XCTAssertEqual(feedbackCount, 3)
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(monitorCount, 0)
        XCTAssertEqual(store.feedbackBannerSlice.message, "Hello banner")
        XCTAssertEqual(store.feedbackBannerSlice.hotkeyMessage, "Hotkey ready")
        XCTAssertEqual(store.feedbackBannerSlice.ambientMessage, "Ambient ready")

        // 2. Preference edit notifies ONLY preferencesSlice.
        resetCounts()
        XCTAssertTrue(store.edit(.menuBarStyle(.statusDot)))
        XCTAssertEqual(prefCount, 1)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(feedbackCount, 0)
        XCTAssertEqual(monitorCount, 0)
        XCTAssertEqual(store.preferencesSlice.preferences.menuBarStyle, .statusDot)

        // 3. Ingesting first snapshot updates monitorStatusSlice (lastRefresh) and commandGateSlice (selection now supports action),
        //    while repeated identical heartbeat snapshots emit ZERO notifications on ALL 4 slices!
        let snap = MonitorSnapshot(
            capturedAt: "2026-12-25T05:42:00.000Z",
            sessions: [makeAggregate(id: "claude:t3-1", state: .working, cwd: ws.path)]
        )
        store.ingestSnapshot(snap)
        resetCounts()
        for _ in 0..<4 {
            store.ingestSnapshot(snap)
        }
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(feedbackCount, 0)
        XCTAssertEqual(monitorCount, 0)

        // 4. CommandGate prepare/cancel notifies ONLY commandGateSlice.
        resetCounts()
        store.prepareSend("Run unit tests")
        XCTAssertEqual(gateCount, 1)
        XCTAssertNotNil(store.commandGateSlice.intent)
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(feedbackCount, 0)
        XCTAssertEqual(monitorCount, 0)

        resetCounts()
        store.cancelIntent()
        XCTAssertEqual(gateCount, 1)
        XCTAssertNil(store.commandGateSlice.intent)
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(feedbackCount, 0)
        XCTAssertEqual(monitorCount, 0)

        // 5. Monitor status lifecycle notifies ONLY monitorStatusSlice.
        resetCounts()
        store.startMonitoring()
        XCTAssertEqual(store.monitorStatusSlice.connectionState, .connecting)
        XCTAssertEqual(monitorCount, 1)
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(feedbackCount, 0)

        resetCounts()
        streamControl.yield(.disconnected(reason: "daemon offline"))
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            store.monitorStatusSlice.connectionState == .error("daemon offline")
        }
        XCTAssertEqual(store.monitorStatusSlice.monitorError, "daemon offline")
        XCTAssertEqual(prefCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(feedbackCount, 0)
        store.stopMonitoring(synchronously: false)
    }

    // MARK: - 5. HostReadStateProvider & HostActionPerforming Protocol Seams

    @MainActor
    func testCustomHostReadStateProviderDrivesHostResolverAndDeckStoreVisitMonitoringWithoutHardcoding() async throws {
        // Verify concrete production adapters conform to HostReadStateProvider.
        let t3Provider: any HostReadStateProvider = T3HostAdapter.noop()
        let codexProvider: any HostReadStateProvider = CodexSQLiteOriginatorReader.disabled
        XCTAssertEqual(t3Provider.hostKind, .t3)
        XCTAssertEqual(codexProvider.hostKind, .codexDesktop)

        // Register a custom HostReadStateProvider for `.cursor` (neither T3 nor Codex Desktop).
        let customProvider = MockHostReadStateProvider(hostKind: .cursor)
        let customResolver = CustomReadStateHostResolver(provider: customProvider)
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil,
            hostResolver: customResolver
        )
        store.startMonitoring()
        defer { store.stopMonitoring(synchronously: false) }

        let finished = makeAggregate(
            id: "claude:cursor-done",
            harness: .claude,
            state: .finished,
            reason: "turn_completed",
            updatedAt: "2026-12-25T05:45:00.000Z"
        )
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-25T05:45:00.000Z", sessions: [finished]))
        XCTAssertEqual(store.finishedCount, 1)
        XCTAssertEqual(store.sessions.first?.host.kind, .cursor)

        // Flip custom provider to report a visit change after completion — DeckStore's 1Hz hostVisitTask
        // must poll it off @MainActor and clear unread state without any .t3/.codexDesktop hardcoding!
        let visitDate = try XCTUnwrap(DeckSession.parseISO8601("2026-12-25T05:45:05.000Z"))
        customResolver.setVisitedAt(visitDate, for: finished.sessionId)
        customProvider.setHasChanges(true)

        await TestSupport.waitUntil(timeout: .seconds(3)) {
            store.finishedCount == 0
        }
        XCTAssertTrue(store.attentionQueue.isEmpty)
        XCTAssertTrue(customProvider.checkedOffMainThread, "hasVisitChanges must be checked off @MainActor")
        XCTAssertTrue(customResolver.resolvedOffMainThread, "Visit-triggered re-resolve must run off @MainActor")

        // Also verify HostResolver forwards additionalReadStateProviders cleanly.
        let composedResolver = HostResolver(
            t3Host: .unavailable(),
            codexOriginatorReader: .disabled,
            additionalReadStateProviders: [customProvider]
        )
        XCTAssertTrue(composedResolver.monitoredReadStateHostKinds(t3Enabled: false).contains(.cursor))
        customProvider.setHasChanges(true)
        XCTAssertTrue(composedResolver.hasVisitChanges)
        customProvider.setHasChanges(false)
        XCTAssertFalse(composedResolver.hasVisitChanges)
    }

    @MainActor
    func testHostActionPerformingProtocolSeamDecouplesDeckStoreFromConcreteT3HostAdapter() async throws {
        let dir = try makeTempDir()
        let ws = dir.appendingPathComponent("repo-action", isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)

        // 1. Verify NoopHostActionPerformer conformance
        let noop: any HostActionPerforming = NoopHostActionPerformer(hostKind: .t3, isActionAvailable: true, defaultTargetSessionId: "noop-thr-1")
        let noopReceipt = try await noop.performAction(ActionIntent(
            hostKind: .t3,
            target: .new(project: DeckProject(path: ws.path)),
            prompt: "hello"
        ))
        XCTAssertEqual(noopReceipt.targetSessionId, "noop-thr-1")
        XCTAssertEqual(noopReceipt.delivery, "noop")

        // 2. Wire a mock HostActionPerforming into DeckStore with T3HostAdapter.unavailable()!
        let mockPerformer = RecordingHostActionPerformer(
            hostKind: .t3,
            isActionAvailable: true,
            returnedTargetSessionId: "mock-thr-42"
        )
        let router = RecordingJumpRouter()
        let store = DeckStore(
            t3Host: .unavailable(),
            persistence: InMemoryPreferenceStore(),
            defaultProject: ws.path,
            hostResolver: StaticSliceHostResolver(hosts: [
                "claude:act-1": .t3(.init(threadId: "existing-thr-1", workspaceRoot: ws.path, environmentId: "env-mock"))
            ]),
            hostRouter: router,
            actionPerformers: [mockPerformer]
        )

        XCTAssertEqual(store.enabledActionHosts, [.t3], "enabledActionHosts must honor injected HostActionPerforming")
        XCTAssertTrue(store.commandGateSlice.enabledActionHosts.contains(.t3))

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T05:50:00.000Z",
            sessions: [makeAggregate(id: "claude:act-1", state: .working, cwd: ws.path)]
        ))
        store.prepareSend("Explain architecture")
        let intent = try XCTUnwrap(store.commandGateSlice.intent)
        store.confirm(intent)

        await TestSupport.waitUntil(timeout: .seconds(2)) {
            !store.commandGateSlice.isSending && mockPerformer.performedIntents.count == 1
        }
        XCTAssertEqual(mockPerformer.performedIntents.first?.prompt, "Explain architecture")
        XCTAssertEqual(store.commandGateSlice.recentActions.count, 1)
        XCTAssertEqual(store.commandGateSlice.recentActions.first?.succeeded, true)
        XCTAssertEqual(store.commandGateSlice.recentActions.first?.hostKind, .t3)
        XCTAssertEqual(router.t3Jumps.last?.threadId, "mock-thr-42")
    }

    // MARK: - 6. HostRouter.jumpToTmux Single-Client Selection, Batching & T3 CLI Override

    @MainActor
    func testHostRouterJumpToTmuxSelectsSingleMatchingClientAndBatchesCommands() async throws {
        // Case A: Client 2 is ALREADY attached to target session "work" -> batch select-window + select-pane ONLY
        // (ZERO switch-client calls, leaving Client 1 on "scratch" undisturbed!) and activate Client 2's app.
        let backendA = Wave2HostExecutionBackend(bundleByPID: [
            1001: "com.mitchellh.ghostty",
            1002: "com.github.wez.wezterm"
        ])
        backendA.stubCLI(matchingArg: "display-message", result: .init(exitCode: 0, stdout: "work\t@7\n"))
        backendA.stubCLI(
            matchingArg: "list-clients",
            result: .init(exitCode: 0, stdout: "/dev/ttys001\tscratch\t1001\n/dev/ttys002\twork\t1002\n")
        )
        let routerA = HostRouter(backend: backendA)
        let sessionA = DeckSession(
            sessionId: "claude:tm-a",
            state: .waitingInput,
            host: .tmux(paneId: "%12", socketPath: "/tmp/tmux-501/default", outerAppBundleId: "com.mitchellh.ghostty")
        )
        let outcomeA = await routerA.jump(to: sessionA, t3Enabled: true)
        XCTAssertTrue(outcomeA.didJump)
        // Total tmux CLI calls = display-message + list-clients + 1 batched command (3 total, no switch-client!)
        XCTAssertEqual(backendA.cliCalls.count, 3)
        XCTAssertEqual(
            backendA.cliCalls.last?.arguments,
            ["-S", "/tmp/tmux-501/default", "select-window", "-t", "@7", ";", "select-pane", "-t", "%12"]
        )
        XCTAssertEqual(backendA.activatedBundles, ["com.github.wez.wezterm"])

        // Case B: Neither client is on "work", but Client 2 matches outerAppBundleId ("com.github.wez.wezterm") ->
        // switch ONLY Client 2 in the single batched invocation, leaving Client 1 untouched!
        let backendB = Wave2HostExecutionBackend(bundleByPID: [
            2001: "com.mitchellh.ghostty",
            2002: "com.github.wez.wezterm"
        ])
        backendB.stubCLI(matchingArg: "display-message", result: .init(exitCode: 0, stdout: "work\t@8\n"))
        backendB.stubCLI(
            matchingArg: "list-clients",
            result: .init(exitCode: 0, stdout: "/dev/ttys001\tother1\t2001\n/dev/ttys002\tother2\t2002\n")
        )
        let routerB = HostRouter(backend: backendB)
        let sessionB = DeckSession(
            sessionId: "claude:tm-b",
            state: .waitingInput,
            host: .tmux(paneId: "%15", socketPath: nil, outerAppBundleId: "com.github.wez.wezterm")
        )
        let outcomeB = await routerB.jump(to: sessionB, t3Enabled: true)
        XCTAssertTrue(outcomeB.didJump)
        XCTAssertEqual(backendB.cliCalls.count, 3)
        XCTAssertEqual(
            backendB.cliCalls.last?.arguments,
            ["select-window", "-t", "@8", ";", "select-pane", "-t", "%15", ";", "switch-client", "-c", "/dev/ttys002", "-t", "work"]
        )
        XCTAssertEqual(backendB.activatedBundles, ["com.github.wez.wezterm"])

        // Case C: Pure unit test for selectTmuxClient preferring (session + outerBundle) over session-only.
        let clients = [
            HostRouter.TmuxClient(name: "/dev/ttys001", session: "work", pid: 3001),
            HostRouter.TmuxClient(name: "/dev/ttys002", session: "work", pid: 3002)
        ]
        let chosen = HostRouter.selectTmuxClient(
            clients: clients,
            targetSessionName: "work",
            outerAppBundleId: "com.github.wez.wezterm",
            bundleIdentifierForPID: { $0 == 3001 ? "com.mitchellh.ghostty" : "com.github.wez.wezterm" }
        )
        XCTAssertEqual(chosen?.client.name, "/dev/ttys002")
        XCTAssertEqual(chosen?.matchedBundleId, "com.github.wez.wezterm")
    }

    @MainActor
    func testHostRouterOpenNewSessionInT3RespectsT3HostAdapterExecutableOverride() async throws {
        let dir = try makeTempDir()
        let customCLI = dir.appendingPathComponent("custom-t3-cli")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: customCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customCLI.path)

        let backend = Wave2HostExecutionBackend()
        let t3Host = T3HostAdapter(
            executable: customCLI.path,
            applicationDirectories: [],
            cliSearchPaths: [],
            system: NoopT3SystemBackend()
        )
        let router = HostRouter(backend: backend, t3Host: t3Host)

        let outcome = await router.openNewSessionInHost(
            workspacePath: dir.path,
            preferredHost: .t3,
            t3Enabled: true
        )
        XCTAssertTrue(outcome.didJump)
        XCTAssertEqual(backend.cliCalls.count, 1)
        XCTAssertEqual(backend.cliCalls.first?.executable, T3Paths.normalizePath(customCLI.path))
        XCTAssertEqual(backend.cliCalls.first?.arguments, ["app", T3Paths.normalizePath(dir.path)])
    }
}

// MARK: - Test Doubles

private final class LockedValueBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ initial: T) { self.value = initial }
    func get() -> T { lock.withLock { value } }
    func set(_ next: T) { lock.withLock { value = next } }
}

private final class ControlledMonitorStream: AgentMonitorStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<AgentMonitorStreamEvent>.Continuation?
    private var buffered: [AgentMonitorStreamEvent] = []

    func events() -> AsyncStream<AgentMonitorStreamEvent> {
        AsyncStream { continuation in
            let pending = lock.withLock { () -> [AgentMonitorStreamEvent] in
                self.continuation = continuation
                defer { self.buffered.removeAll() }
                return self.buffered
            }
            for event in pending {
                continuation.yield(event)
            }
        }
    }

    func yield(_ event: AgentMonitorStreamEvent) {
        let target = lock.withLock { () -> AsyncStream<AgentMonitorStreamEvent>.Continuation? in
            if let continuation { return continuation }
            buffered.append(event)
            return nil
        }
        target?.yield(event)
    }

    func stop() {
        let cont = lock.withLock { () -> AsyncStream<AgentMonitorStreamEvent>.Continuation? in
            defer { continuation = nil }
            return continuation
        }
        cont?.finish()
    }

    func stopSynchronously(timeoutMilliseconds: Int) {
        stop()
    }
}

private final class GatedAsyncTestHostResolver: SessionHostResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var semaphores: [String: DispatchSemaphore] = [:]
    private var entered: Set<String> = []
    private var completed: Set<String> = []
    private var sawMainThread = false
    private var _resolvedCount = 0

    var allCallsRanOffMainThread: Bool { lock.withLock { !sawMainThread } }
    var resolvedCount: Int { lock.withLock { _resolvedCount } }

    func blockSnapshot(capturedAt: String) {
        lock.withLock { semaphores[capturedAt] = DispatchSemaphore(value: 0) }
    }

    func releaseSnapshot(capturedAt: String) {
        let sem = lock.withLock { semaphores[capturedAt] }
        sem?.signal()
    }

    func hasEntered(capturedAt: String) -> Bool {
        lock.withLock { entered.contains(capturedAt) }
    }

    func hasCompleted(capturedAt: String) -> Bool {
        lock.withLock { completed.contains(capturedAt) }
    }

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        let isMain = Thread.isMainThread
        let sem: DispatchSemaphore? = lock.withLock {
            if isMain { sawMainThread = true }
            entered.insert(snapshot.capturedAt)
            return semaphores[snapshot.capturedAt]
        }
        _ = sem?.wait(timeout: .now() + .seconds(5))
        lock.withLock {
            _resolvedCount += 1
            completed.insert(snapshot.capturedAt)
        }
        var hosts: [String: DeckHost] = [:]
        for agg in snapshot.sessions {
            hosts[agg.sessionId] = .vscode(workspacePath: agg.preferredWorkspacePath)
        }
        return ResolvedSnapshotHosts(hostsBySessionID: hosts)
    }
}

private final class ThreadCheckingT3Backend: T3SystemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var appURL: URL?
    private var _sawOffMain = false
    private var _sawMain = false

    var sawOffMainCall: Bool { lock.withLock { _sawOffMain } }
    var sawMainThreadCall: Bool { lock.withLock { _sawMain } }

    func setResolvedAppURL(_ url: URL?) {
        lock.withLock { appURL = url }
    }

    func resetThreadChecks() {
        lock.withLock {
            _sawOffMain = false
            _sawMain = false
        }
    }

    func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        let isMain = Thread.isMainThread
        return lock.withLock {
            if isMain { _sawMain = true } else { _sawOffMain = true }
            return appURL
        }
    }

    func isExecutableFile(atPath path: String) -> Bool { true }

    func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        SubprocessOutput(exitCode: 0, stdout: Data("{}".utf8))
    }

    @MainActor func activateT3App(fallbackAppURL: URL?) async -> Bool { true }
    @MainActor func isAccessibilityTrusted(prompt: Bool) -> Bool { true }
    @MainActor func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool { true }
}

private final class SpySessionReadStateStore: SessionReadStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: SessionStateWatermark] = [:]
    private var _saveCallCount = 0
    private var sawMainThreadSave = false
    private var failure: (any Error)?

    var watermarks: [String: SessionStateWatermark] { lock.withLock { storage } }
    var saveCallCount: Int { lock.withLock { _saveCallCount } }
    var allSavesRanOffMainThread: Bool { lock.withLock { _saveCallCount > 0 && !sawMainThreadSave } }

    func setSaveFailure(_ error: (any Error)?) {
        lock.withLock { failure = error }
    }

    func load() -> [String: SessionStateWatermark] {
        lock.withLock { storage }
    }

    func save(_ watermarks: [String: SessionStateWatermark]) throws {
        let isMain = Thread.isMainThread
        try lock.withLock {
            _saveCallCount += 1
            if isMain { sawMainThreadSave = true }
            if let failure { throw failure }
            storage = watermarks
        }
    }
}

private struct StaticSliceHostResolver: SessionHostResolving {
    let hosts: [String: DeckHost]

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts(hostsBySessionID: hosts)
    }
}

private final class MockHostReadStateProvider: HostReadStateProvider, @unchecked Sendable {
    let hostKind: DeckHostKind
    private let lock = NSLock()
    private var dirty = false
    private var _checkedOffMain = false

    init(hostKind: DeckHostKind) {
        self.hostKind = hostKind
    }

    var checkedOffMainThread: Bool { lock.withLock { _checkedOffMain } }

    func setHasChanges(_ value: Bool) {
        lock.withLock { dirty = value }
    }

    var hasVisitChanges: Bool {
        let isMain = Thread.isMainThread
        return lock.withLock {
            if !isMain { _checkedOffMain = true }
            return dirty
        }
    }
}

private final class CustomReadStateHostResolver: SessionHostResolving, @unchecked Sendable {
    private let provider: MockHostReadStateProvider
    private let lock = NSLock()
    private var visits: [String: Date] = [:]
    private var _resolvedOffMain = false

    init(provider: MockHostReadStateProvider) {
        self.provider = provider
    }

    var resolvedOffMainThread: Bool { lock.withLock { _resolvedOffMain } }

    func setVisitedAt(_ date: Date, for sessionID: String) {
        lock.withLock { visits[sessionID] = date }
    }

    var hasVisitChanges: Bool {
        provider.hasVisitChanges
    }

    func monitoredReadStateHostKinds(t3Enabled: Bool) -> Set<DeckHostKind> {
        provider.isMonitoringEnabled(t3Enabled: t3Enabled) ? [provider.hostKind] : []
    }

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        let isMain = Thread.isMainThread
        let currentVisits: [String: Date] = lock.withLock {
            if !isMain { _resolvedOffMain = true }
            return visits
        }
        provider.setHasChanges(false)
        var hosts: [String: DeckHost] = [:]
        for agg in snapshot.sessions {
            hosts[agg.sessionId] = .cursor(workspacePath: agg.preferredWorkspacePath)
        }
        return ResolvedSnapshotHosts(
            hostsBySessionID: hosts,
            lastVisitedAtBySessionID: currentVisits
        )
    }
}

private final class RecordingHostActionPerformer: HostActionPerforming, @unchecked Sendable {
    let hostKind: DeckHostKind
    let isActionAvailable: Bool
    private let returnedTargetSessionId: String?
    private let lock = NSLock()
    private var _performed: [ActionIntent] = []

    init(
        hostKind: DeckHostKind,
        isActionAvailable: Bool,
        returnedTargetSessionId: String? = nil
    ) {
        self.hostKind = hostKind
        self.isActionAvailable = isActionAvailable
        self.returnedTargetSessionId = returnedTargetSessionId
    }

    var performedIntents: [ActionIntent] { lock.withLock { _performed } }

    func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        lock.withLock { _performed.append(intent) }
        return HostActionReceipt(
            hostKind: hostKind,
            targetSessionId: returnedTargetSessionId,
            delivery: "mock-sent"
        )
    }
}

private final class RecordingJumpRouter: HostRouting, @unchecked Sendable {
    private let lock = NSLock()
    private var _t3Jumps: [(threadId: String, environmentId: String?)] = []

    var t3Jumps: [(threadId: String, environmentId: String?)] { lock.withLock { _t3Jumps } }

    @MainActor func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        .jumped(host: session.host.kind, detail: session.id)
    }

    @MainActor func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        lock.withLock { _t3Jumps.append((threadId, environmentId)) }
        return .jumped(host: .t3, detail: threadId)
    }

    @MainActor func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        .jumped(host: preferredHost, detail: workspacePath)
    }
}

private final class Wave2HostExecutionBackend: HostExecutionBackend, @unchecked Sendable {
    struct CLICall: Equatable, Sendable {
        let executable: String
        let arguments: [String]
        let environmentOverrides: [String: String]
    }

    private let lock = NSLock()
    private let bundleByPID: [Int: String]
    private var stubs: [(matchingArg: String, result: HostCommandResult)] = []
    private var _cliCalls: [CLICall] = []
    private var _activatedBundles: [String] = []
    private var _activatedPIDs: [Int] = []

    init(bundleByPID: [Int: String] = [:]) {
        self.bundleByPID = bundleByPID
    }

    var cliCalls: [CLICall] { lock.withLock { _cliCalls } }
    var activatedBundles: [String] { lock.withLock { _activatedBundles } }
    var activatedPIDs: [Int] { lock.withLock { _activatedPIDs } }

    func stubCLI(matchingArg: String, result: HostCommandResult) {
        lock.withLock { stubs.append((matchingArg, result)) }
    }

    func resolveExecutable(named name: String, candidates: [String]) -> String? {
        "/mock/bin/\(name)"
    }

    func runCLI(
        executable: String,
        arguments: [String],
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) async throws -> HostCommandResult {
        lock.withLock {
            _cliCalls.append(CLICall(executable: executable, arguments: arguments, environmentOverrides: environmentOverrides))
            for stub in stubs where arguments.contains(stub.matchingArg) {
                return stub.result
            }
            return HostCommandResult(exitCode: 0)
        }
    }

    @MainActor func openURL(_ url: URL, applicationBundleIdentifier: String?) async -> Bool { true }

    @MainActor func activateApplication(bundleIdentifier: String) async -> Bool {
        lock.withLock { _activatedBundles.append(bundleIdentifier) }
        return true
    }

    @MainActor func activateApplication(pid: Int) async -> Bool {
        lock.withLock { _activatedPIDs.append(pid) }
        return true
    }

    @MainActor func resolveApplicationBundleIdentifier(forPID pid: Int) -> String? {
        bundleByPID[pid]
    }
}
