@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Combine
import CryptoKit
import Foundation
import Made90Lighting
import XCTest

final class Wave1CoreHardeningTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() {
        BlockingDownloadURLProtocol.reset()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-wave1-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "org.agentdeck.tests.wave1core.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makePreferencesURL() throws -> URL {
        try makeTempDir().appendingPathComponent("preferences.json")
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 1. No-op Snapshot Refresh Storm Guard

    @MainActor
    func testNoOpSnapshotDoesNotPublishLastRefreshChurn() throws {
        let prefsURL = try makePreferencesURL()
        let store = DeckStore(
            persistence: PreferenceStore(url: prefsURL),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        store.isWindowVisible = { true }

        let initialSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T05:00:00Z",
            sessions: [
                TestSupport.aggregate(
                    id: "claude:steady",
                    harness: .claude,
                    state: .working,
                    cwd: "/tmp/repo-steady",
                    title: "Steady Thread"
                )
            ]
        )

        XCTAssertNil(store.lastRefresh)
        store.ingestSnapshot(initialSnapshot)
        let firstRefresh = try XCTUnwrap(store.lastRefresh)

        var objectChanges = 0
        var lastRefreshChanges = 0
        let cancellable1 = store.objectWillChange.sink { _ in objectChanges += 1 }
        let cancellable2 = store.$lastRefresh.dropFirst().sink { _ in lastRefreshChanges += 1 }
        defer {
            cancellable1.cancel()
            cancellable2.cancel()
        }

        // Re-ingesting identical heartbeat snapshots while UI is visible must NOT churn lastRefresh or objectWillChange.
        for _ in 0..<5 {
            store.ingestSnapshot(initialSnapshot)
        }
        XCTAssertEqual(store.lastRefresh, firstRefresh)
        XCTAssertEqual(lastRefreshChanges, 0)
        XCTAssertEqual(objectChanges, 0)

        // A real state transition updates lastRefresh and publishes once.
        let changedSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T05:00:05Z",
            sessions: [
                TestSupport.aggregate(
                    id: "claude:steady",
                    harness: .claude,
                    state: .waitingInput,
                    cwd: "/tmp/repo-steady",
                    title: "Steady Thread"
                )
            ]
        )
        store.ingestSnapshot(changedSnapshot)
        XCTAssertEqual(lastRefreshChanges, 1)
        XCTAssertGreaterThan(objectChanges, 0)
        XCTAssertNotNil(store.lastRefresh)
    }

    // MARK: - 2. Precomputed Surface Snapshot & Memoized Dashboard Projections

    @MainActor
    func testPrecomputedSnapshotAnchorsFavoritesAndDashboardSurfaceMemoization() throws {
        let dir = try makeTempDir()
        let repoA = dir.appendingPathComponent("repo-alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("repo-beta", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)

        let prefsURL = dir.appendingPathComponent("preferences.json")
        let workspaceAnchor = DeckAnchor(
            label: "Alpha",
            target: .workspace(path: repoA.path, preferredHost: .t3),
            indicatorKey: .numpad1
        )
        let pinnedAnchor = DeckAnchor(
            label: "Pinned",
            target: .session(sessionId: "claude:a", titleHint: "Alpha Session"),
            indicatorKey: .numpad2
        )

        var initialPrefs = DeckPreferences(projects: [DeckProject(path: repoA.path), DeckProject(path: repoB.path)])
        initialPrefs.anchors = [workspaceAnchor, pinnedAnchor]
        initialPrefs.favorites = ["claude:a"]
        try JSONEncoder().encode(initialPrefs).write(to: prefsURL)

        let store = DeckStore(
            persistence: PreferenceStore(url: prefsURL),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let spySurface = SpyDisplaySurface(surfaceID: "spy-menubar")
        store.registerSurface(spySurface)
        let rendersAfterRegister = spySurface.snapshots.count

        let snapshot = MonitorSnapshot(
            capturedAt: "2026-12-25T05:10:00Z",
            sessions: [
                TestSupport.aggregate(
                    id: "claude:a",
                    harness: .claude,
                    state: .working,
                    cwd: repoA.path,
                    title: "Alpha Session"
                ),
                TestSupport.aggregate(
                    id: "codex:b",
                    harness: .codex,
                    state: .waitingInput,
                    cwd: repoB.path,
                    title: "Beta Session"
                )
            ]
        )
        store.ingestSnapshot(snapshot)

        let surfaceSnap = store.surfaceSnapshot
        XCTAssertEqual(surfaceSnap.anchorLabelsBySessionID["claude:a"], ["Alpha", "Pinned"])
        XCTAssertNil(surfaceSnap.anchorLabelsBySessionID["codex:b"])
        XCTAssertEqual(surfaceSnap.favoriteSessionIDs, ["claude:a"])
        XCTAssertEqual(surfaceSnap.attentionRankMap, ["codex:b": 1])
        XCTAssertEqual(surfaceSnap.keyIndicators[.numpad1], .state(.working))
        XCTAssertEqual(surfaceSnap.keyIndicators[.numpad2], .state(.working))

        let itemA = try XCTUnwrap(surfaceSnap.projectedItems.first(where: { $0.id == "claude:a" }))
        let itemB = try XCTUnwrap(surfaceSnap.projectedItems.first(where: { $0.id == "codex:b" }))
        XCTAssertEqual(itemA.anchorLabels, ["Alpha", "Pinned"])
        XCTAssertTrue(itemA.isFavorite)
        XCTAssertNil(itemA.attentionRank)
        XCTAssertEqual(itemB.anchorLabels, [])
        XCTAssertFalse(itemB.isFavorite)
        XCTAssertEqual(itemB.attentionRank, 1)
        XCTAssertEqual(surfaceSnap.projectedAttentionItems, [itemB])

        // DashboardSurfaceModel serves memoized items & updates cleanly on filters without rebroadcasting surface snapshots.
        XCTAssertEqual(store.dashboardSurface.items, surfaceSnap.projectedItems)
        XCTAssertEqual(store.dashboardSurface.attentionItems, [itemB])

        let rendersBeforeFilter = spySurface.snapshots.count
        XCTAssertGreaterThan(rendersBeforeFilter, rendersAfterRegister)

        store.setHarnessFilter(.codex)
        XCTAssertEqual(store.dashboardSurface.items, [itemB])
        XCTAssertEqual(store.dashboardSurface.attentionItems, [itemB])
        XCTAssertEqual(spySurface.snapshots.count, rendersBeforeFilter, "Filter-only changes must not rebroadcast DeckSurfaceSnapshot")

        store.setHarnessFilter(nil)
        XCTAssertEqual(store.dashboardSurface.items, surfaceSnap.projectedItems)

        // Toggling favorite updates precomputed favorite flags and broadcasts to DisplaySurfaces.
        store.toggleFavorite(itemB.session)
        XCTAssertTrue(store.surfaceSnapshot.favoriteSessionIDs.contains("codex:b"))
        XCTAssertEqual(store.dashboardSurface.items.first(where: { $0.id == "codex:b" })?.isFavorite, true)
        XCTAssertGreaterThan(spySurface.snapshots.count, rendersBeforeFilter)

        // MenuBar preference edits always broadcast a fresh snapshot to registered DisplaySurfaces (e.g. MenuBarController).
        let rendersBeforeMenuStyle = spySurface.snapshots.count
        XCTAssertTrue(store.edit(.menuBarLightEnabled(true)))
        XCTAssertEqual(spySurface.snapshots.count, rendersBeforeMenuStyle + 1)
        XCTAssertEqual(spySurface.snapshots.last?.menuBarLightEnabled, true)

        XCTAssertTrue(store.edit(.menuBarIconEnabled(false)))
        XCTAssertEqual(spySurface.snapshots.count, rendersBeforeMenuStyle + 2)
        XCTAssertEqual(spySurface.snapshots.last?.menuBarIconEnabled, false)

        let target = ScreenLightDisplayTarget(mode: .specific, displayIDs: ["disp-a"], displayNames: ["disp-a": "Studio Display"])
        XCTAssertTrue(store.edit(.menuBarLightDisplayTarget(target)))
        XCTAssertEqual(spySurface.snapshots.count, rendersBeforeMenuStyle + 3)
        XCTAssertEqual(spySurface.snapshots.last?.menuBarLightDisplayTarget, target)

        var customMenuBarLighting = store.preferences.menuBarLighting
        customMenuBarLighting.brightness = 0.55
        XCTAssertTrue(store.edit(.updateMenuBarLighting(customMenuBarLighting)))
        XCTAssertEqual(spySurface.snapshots.count, rendersBeforeMenuStyle + 4)
        XCTAssertEqual(spySurface.snapshots.last?.menuBarLighting.brightness, 0.55)
    }

    // MARK: - 3. refreshDiscoveredProjects Out-of-Order & Stop Cancellation Guard

    @MainActor
    func testRefreshDiscoveredProjectsIgnoresOutOfOrderAndStopMonitoringCancelsInFlight() async throws {
        let dir = try makeTempDir()
        let prefsURL = dir.appendingPathComponent("preferences.json")
        let store = DeckStore(
            persistence: PreferenceStore(url: prefsURL),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(true)))
        XCTAssertTrue(store.edit(.watchAllT3Projects(true)))

        let staleProject = DeckProject(path: "/tmp/stale-project")
        let freshProject = DeckProject(path: "/tmp/fresh-project")

        let gate = AsyncProjectRefreshGate()
        store.discoverProjectsOverride = {
            await gate.nextBatch()
        }

        // Start Call 1 (slow, will return staleProject later)
        let call1 = Task { @MainActor in
            await store.refreshDiscoveredProjects()
        }
        let call1Index = await gate.waitForArrival(callNumber: 1)
        XCTAssertEqual(call1Index, 1)

        // Start Call 2 (fast, returns freshProject immediately)
        let call2 = Task { @MainActor in
            await store.refreshDiscoveredProjects()
        }
        _ = await gate.waitForArrival(callNumber: 2)
        await gate.resume(callNumber: 2, with: [freshProject])
        await call2.value
        XCTAssertEqual(store.discoveredProjects, [freshProject])

        // Now resolve slow Call 1 with staleProject — generation guard must drop it!
        await gate.resume(callNumber: 1, with: [staleProject])
        await call1.value
        XCTAssertEqual(store.discoveredProjects, [freshProject])

        // Verify stopMonitoring cancels an in-flight scheduled discovery task and blocks stale writes.
        let postStopProject = DeckProject(path: "/tmp/post-stop-project")
        store.startMonitoring()
        _ = await gate.waitForArrival(callNumber: 3)
        store.stopMonitoring(synchronously: false)
        let wasCancelled = await gate.waitForCancellation(callNumber: 3)
        XCTAssertTrue(wasCancelled)
        await gate.resume(callNumber: 3, with: [postStopProject])
        await Task.yield()
        XCTAssertEqual(store.discoveredProjects, [freshProject])
    }

    // MARK: - 4. AppUpdater Cancellation, Throttling, Silent Failure & ISO-8601

    func testURLSessionAppUpdateTransportDownloadCancelsUnderlyingURLSessionTask() async throws {
        let dir = try makeTempDir()
        let dest = dir.appendingPathComponent("download.zip")

        let startedExpectation = expectation(description: "URLProtocol started loading")
        let stoppedExpectation = expectation(description: "URLProtocol received stopLoading on cancel")
        BlockingDownloadURLProtocol.configure(
            onStart: { startedExpectation.fulfill() },
            onStop: { stoppedExpectation.fulfill() }
        )

        let transport = URLSessionAppUpdateTransport(userAgent: "AgentDeckTests/1.0") {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [BlockingDownloadURLProtocol.self]
            return config
        }

        let downloadURL = URL(string: "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck.zip")!
        let task = Task {
            try await transport.download(url: downloadURL, to: dest, onProgress: { _ in })
        }

        await fulfillment(of: [startedExpectation], timeout: 2.0)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError when download task is cancelled")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }

        await fulfillment(of: [stoppedExpectation], timeout: 2.0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
    }

    @MainActor
    func testAppUpdaterDownloadCancellationRevertsToAvailableAndCleansStaging() async throws {
        let tempDir = try makeTempDir()
        let fakeApp = tempDir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)

        let expectedHash = sha256Hex(Data("zip-bytes".utf8))
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "published_at": "2026-12-25T05:15:30.250Z",
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "digest": "sha256:\(expectedHash)"
            }
          ]
        }
        """.data(using: .utf8)!

        let downloadEntered = expectation(description: "download entered")
        let stagingDirBox = LockedBox<URL?>(nil)

        let transport = CancellableStubTransport(
            fetchHandler: { _, _, _ in AppUpdateHTTPResponse(statusCode: 200, data: releaseJSON) },
            onDownloadStart: { downloadEntered.fulfill() }
        )
        let installer = TrackingStubInstaller(baseDir: tempDir) { dir in
            stagingDirBox.set(dir)
        }
        let updater = AppUpdater(
            currentVersion: AppVersion(major: 0, minor: 1, patch: 0),
            bundleURL: fakeApp,
            architecture: .arm64,
            transport: transport,
            installer: installer,
            defaults: makeIsolatedDefaults(),
            onTerminateForInstall: {},
            openExternalURL: { _ in }
        )

        await updater.checkForUpdates(manual: true)
        guard case .available(let update) = updater.state else {
            return XCTFail("Expected .available, got \(updater.state)")
        }
        XCTAssertNotNil(update.publishedAt)

        let downloadTask = Task { @MainActor in
            await updater.downloadAndInstallUpdate()
        }
        await fulfillment(of: [downloadEntered], timeout: 2.0)
        downloadTask.cancel()
        await downloadTask.value

        XCTAssertEqual(updater.state, .available(update))
        if let stagingRoot = stagingDirBox.get() {
            XCTAssertFalse(FileManager.default.fileExists(atPath: stagingRoot.path))
        } else {
            XCTFail("Expected staging directory to have been created")
        }
    }

    @MainActor
    func testAppUpdaterThrottlesDownloadProgressAndSilentCheckDoesNotPublishOnFailure() async throws {
        // Unit-test DownloadProgressThrottle directly with deterministic instants.
        let throttle = DownloadProgressThrottle(minInterval: .milliseconds(80), minDelta: 0.01)
        let t0 = ContinuousClock.now
        XCTAssertTrue(throttle.shouldEmit(0.0, now: t0))
        XCTAssertFalse(throttle.shouldEmit(0.005, now: t0 + .milliseconds(10)))
        XCTAssertFalse(throttle.shouldEmit(0.50, now: t0 + .milliseconds(40)))
        XCTAssertFalse(throttle.shouldEmit(0.005, now: t0 + .milliseconds(100))) // <1% delta
        XCTAssertTrue(throttle.shouldEmit(0.25, now: t0 + .milliseconds(80)))
        XCTAssertTrue(throttle.shouldEmit(1.0, now: t0 + .milliseconds(81))) // 100% boundary always emits
        XCTAssertFalse(throttle.shouldEmit(1.0, now: t0 + .milliseconds(200))) // duplicate 100% suppressed

        // Verify AppUpdater throttles a 250-chunk download burst and emits zero objectWillChange on silent failure.
        let tempDir = try makeTempDir()
        let fakeApp = tempDir.appendingPathComponent("AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)

        let payload = Data("payload-for-throttle-test".utf8)
        let expectedHash = sha256Hex(payload)
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/TsichiChang/agent-deck/releases/tag/v0.2.0",
          "published_at": "2026-12-25T05:15:30+08:00",
          "assets": [
            {
              "name": "AgentDeck-v0.2.0-macos-arm64.zip",
              "browser_download_url": "https://github.com/TsichiChang/agent-deck/releases/download/v0.2.0/AgentDeck-v0.2.0-macos-arm64.zip",
              "digest": "sha256:\(expectedHash)"
            }
          ]
        }
        """.data(using: .utf8)!

        let failFetch = LockedBox(false)
        let transport = BurstProgressStubTransport(
            fetchHandler: { _, _, _ in
                if failFetch.get() {
                    throw URLError(.notConnectedToInternet)
                }
                return AppUpdateHTTPResponse(statusCode: 200, data: releaseJSON)
            },
            payload: payload,
            chunkCount: 250
        )
        let installer = TrackingStubInstaller(baseDir: tempDir) { _ in }
        let updater = AppUpdater(
            currentVersion: AppVersion(major: 0, minor: 1, patch: 0),
            bundleURL: fakeApp,
            architecture: .arm64,
            transport: transport,
            installer: installer,
            defaults: makeIsolatedDefaults(),
            onTerminateForInstall: {},
            openExternalURL: { _ in }
        )

        XCTAssertEqual(updater.bundleIdentifier, AppUpdater.defaultBundleIdentifier)

        await updater.checkForUpdates(manual: false)
        guard case .available(let update) = updater.state else {
            return XCTFail("Expected .available, got \(updater.state)")
        }
        XCTAssertNotNil(update.publishedAt)

        // Silent failure must NOT publish objectWillChange.
        var silentFailurePublishes = 0
        let silentCancellable = updater.objectWillChange.sink { _ in silentFailurePublishes += 1 }
        failFetch.set(true)
        await updater.checkForUpdates(manual: false)
        silentCancellable.cancel()
        XCTAssertEqual(silentFailurePublishes, 0)
        XCTAssertEqual(updater.state, .available(update))

        // 250 rapid synchronous progress updates must be throttled heavily.
        var downloadingStateCount = 0
        let stateCancellable = updater.$state.dropFirst().sink { state in
            if case .downloading = state {
                downloadingStateCount += 1
            }
        }
        await updater.downloadAndInstallUpdate()
        // Drain any scheduled MainActor progress tasks
        await Task.yield()
        stateCancellable.cancel()

        XCTAssertLessThanOrEqual(downloadingStateCount, 5)
        if case .installing = updater.state {
            // expected
        } else {
            XCTFail("Expected .installing, got \(updater.state)")
        }
    }

    // MARK: - 5. Preferences Configured Shortcuts Cleanup

    func testConfiguredShortcutsIncludesBoundT3CommandsAndOmitsOrphans() {
        var prefs = DeckPreferences(projects: [])
        let cmd = prefs.commands[0]
        let orphanID = UUID()
        let shortcut = HotkeyShortcut(keyCode: 105, modifiers: []) // F13
        prefs.hotkeyBindings.t3Commands[cmd.id] = shortcut
        prefs.hotkeyBindings.t3Commands[orphanID] = HotkeyShortcut(keyCode: 107, modifiers: [])

        let withT3 = prefs.configuredShortcuts(includeT3: true)
        XCTAssertEqual(withT3.count, 1)
        XCTAssertEqual(withT3.first?.0, .t3HostCommand(cmd.id))
        XCTAssertEqual(withT3.first?.1, shortcut)

        let withoutT3 = prefs.configuredShortcuts(includeT3: false)
        XCTAssertTrue(withoutT3.isEmpty)
    }
}

// MARK: - Test Support Helpers

@MainActor
private final class SpyDisplaySurface: DisplaySurface {
    let surfaceID: String
    private(set) var snapshots: [DeckSurfaceSnapshot] = []

    init(surfaceID: String) {
        self.surfaceID = surfaceID
    }

    func render(snapshot: DeckSurfaceSnapshot) {
        snapshots.append(snapshot)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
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

    func swap(_ next: T) -> T {
        lock.withLock {
            let old = value
            value = next
            return old
        }
    }
}

private actor AsyncProjectRefreshGate {
    private var callCounter = 0
    private var arrivalWaiters: [Int: CheckedContinuation<Int, Never>] = [:]
    private var arrivedCalls: Set<Int> = []
    private var batchContinuations: [Int: CheckedContinuation<[DeckProject], Never>] = [:]
    private var cancelledCalls: Set<Int> = []
    private var cancellationWaiters: [Int: CheckedContinuation<Bool, Never>] = [:]

    func nextBatch() async -> [DeckProject] {
        callCounter += 1
        let myCall = callCounter
        arrivedCalls.insert(myCall)
        if let waiter = arrivalWaiters.removeValue(forKey: myCall) {
            waiter.resume(returning: myCall)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                batchContinuations[myCall] = continuation
            }
        } onCancel: {
            Task { await self.markCancelled(callNumber: myCall) }
        }
    }

    private func markCancelled(callNumber: Int) {
        cancelledCalls.insert(callNumber)
        if let waiter = cancellationWaiters.removeValue(forKey: callNumber) {
            waiter.resume(returning: true)
        }
    }

    func waitForArrival(callNumber: Int) async -> Int {
        if arrivedCalls.contains(callNumber) {
            return callNumber
        }
        return await withCheckedContinuation { continuation in
            arrivalWaiters[callNumber] = continuation
        }
    }

    func waitForCancellation(callNumber: Int) async -> Bool {
        if cancelledCalls.contains(callNumber) {
            return true
        }
        return await withCheckedContinuation { continuation in
            cancellationWaiters[callNumber] = continuation
        }
    }

    func resume(callNumber: Int, with projects: [DeckProject]) {
        if let cont = batchContinuations.removeValue(forKey: callNumber) {
            cont.resume(returning: projects)
        }
    }
}

private final class BlockingDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var onStartHandler: (@Sendable () -> Void)?
    private nonisolated(unsafe) static var onStopHandler: (@Sendable () -> Void)?

    static func configure(
        onStart: @escaping @Sendable () -> Void,
        onStop: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            onStartHandler = onStart
            onStopHandler = onStop
        }
    }

    static func reset() {
        lock.withLock {
            onStartHandler = nil
            onStopHandler = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock { Self.onStartHandler }
        handler?()
    }

    override func stopLoading() {
        let handler = Self.lock.withLock {
            let current = Self.onStopHandler
            Self.onStopHandler = nil
            return current
        }
        handler?()
    }
}

private final class CancellableStubTransport: AppUpdateTransport, @unchecked Sendable {
    let fetchHandler: @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse
    let onDownloadStart: @Sendable () -> Void

    init(
        fetchHandler: @escaping @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse,
        onDownloadStart: @escaping @Sendable () -> Void
    ) {
        self.fetchHandler = fetchHandler
        self.onDownloadStart = onDownloadStart
    }

    func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse {
        try await fetchHandler(url, accept, ifNoneMatch)
    }

    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int {
        onDownloadStart()
        let continuationBox = LockedBox<CheckedContinuation<Int, Error>?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                continuationBox.set(continuation)
                if Task.isCancelled, let cont = continuationBox.swap(nil) {
                    cont.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            if let cont = continuationBox.swap(nil) {
                cont.resume(throwing: CancellationError())
            }
        }
    }
}

private final class BurstProgressStubTransport: AppUpdateTransport, @unchecked Sendable {
    let fetchHandler: @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse
    let payload: Data
    let chunkCount: Int

    init(
        fetchHandler: @escaping @Sendable (URL, String?, String?) async throws -> AppUpdateHTTPResponse,
        payload: Data,
        chunkCount: Int
    ) {
        self.fetchHandler = fetchHandler
        self.payload = payload
        self.chunkCount = chunkCount
    }

    func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse {
        try await fetchHandler(url, accept, ifNoneMatch)
    }

    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int {
        for step in 1...chunkCount {
            onProgress(Double(step) / Double(chunkCount))
        }
        try payload.write(to: destinationURL)
        return 200
    }
}

private final class TrackingStubInstaller: AppUpdateInstaller, @unchecked Sendable {
    let baseDir: URL
    let onStagingCreated: @Sendable (URL) -> Void

    init(baseDir: URL, onStagingCreated: @escaping @Sendable (URL) -> Void) {
        self.baseDir = baseDir
        self.onStagingCreated = onStagingCreated
    }

    func stagingDirectory() throws -> URL {
        let dir = baseDir.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        onStagingCreated(dir)
        return dir
    }

    func extractAndValidate(
        archiveURL: URL,
        stagingRootURL: URL,
        expectedVersion: AppVersion,
        expectedBundleID: String
    ) async throws -> StagedAppUpdate {
        let appURL = stagingRootURL.appendingPathComponent("extracted/AgentDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        return StagedAppUpdate(
            stagingRootURL: stagingRootURL,
            appBundleURL: appURL,
            version: expectedVersion,
            buildNumber: "62"
        )
    }

    func scheduleReplacementAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingRootURL: URL,
        currentPID: Int32
    ) throws {}
}
