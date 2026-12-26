@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import AppKit
import Carbon.HIToolbox
import Combine
import Darwin
import Foundation
import Made90Lighting
import ServiceManagement
import SwiftUI
import XCTest

// MARK: - Interactive Test Doubles & AppKit View Introspection Helpers

private final class InteractiveDismissBackend: DismissMonitorBackend, @unchecked Sendable {
    private final class Token: NSObject {
        let id: Int
        init(id: Int) { self.id = id }
    }

    private let lock = NSLock()
    private var nextID = 0
    private var globalHandlers: [Int: (NSEvent) -> Void] = [:]
    private var localHandlers: [Int: @MainActor (NSEvent) -> NSEvent?] = [:]
    private var workspaceHandlers: [Int: @Sendable (pid_t?) -> Void] = [:]

    var totalActiveCount: Int {
        lock.withLock { globalHandlers.count + localHandlers.count + workspaceHandlers.count }
    }
    var activeGlobalCount: Int { lock.withLock { globalHandlers.count } }
    var activeLocalCount: Int { lock.withLock { localHandlers.count } }
    var activeWorkspaceCount: Int { lock.withLock { workspaceHandlers.count } }

    func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any? {
        lock.withLock {
            nextID += 1
            let id = nextID
            globalHandlers[id] = handler
            return Token(id: id)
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
            localHandlers[id] = handler
            return Token(id: id)
        }
    }

    func removeEventMonitor(_ monitor: Any) {
        guard let token = monitor as? Token else { return }
        lock.withLock {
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
            workspaceHandlers[id] = handler
            return Token(id: id)
        }
    }

    func removeWorkspaceObserver(_ observer: NSObjectProtocol) {
        guard let token = observer as? Token else { return }
        lock.withLock {
            _ = workspaceHandlers.removeValue(forKey: token.id)
        }
    }

    @MainActor
    func fireGlobalMouseDown() {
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
        for handler in handlers { handler(event) }
    }

    @MainActor
    @discardableResult
    func fireLocalKeyDown(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        characters: String = "",
        windowNumber: Int
    ) -> NSEvent? {
        let handlers = lock.withLock { Array(localHandlers.values) }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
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

    func fireWorkspaceActivation(pid: pid_t?) {
        let handlers = lock.withLock { Array(workspaceHandlers.values) }
        for handler in handlers { handler(pid) }
    }
}

private final class InteractiveHostRouter: HostRouting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var jumpedSessionIDs: [String] = []
    private(set) var jumpedT3Threads: [String] = []
    private(set) var openedWorkspaces: [(path: String, host: DeckHostKind)] = []

    func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        lock.withLock { jumpedSessionIDs.append(session.id) }
        return .jumped(host: session.host.kind, detail: session.id)
    }

    func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        lock.withLock { jumpedT3Threads.append(threadId) }
        return .jumped(host: .t3, detail: threadId)
    }

    func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        lock.withLock { openedWorkspaces.append((workspacePath, preferredHost)) }
        return .jumped(host: preferredHost, detail: workspacePath)
    }

    func snapshotJumpedSessionIDs() -> [String] { lock.withLock { jumpedSessionIDs } }
    func snapshotJumpedT3Threads() -> [String] { lock.withLock { jumpedT3Threads } }
    func snapshotOpenedWorkspaces() -> [(path: String, host: DeckHostKind)] { lock.withLock { openedWorkspaces } }
}

private final class InteractiveHostActionPerformer: HostActionPerforming, @unchecked Sendable {
    let hostKind: DeckHostKind
    private let lock = NSLock()
    private var _isAvailable: Bool
    private var performedIntents: [ActionIntent] = []

    init(hostKind: DeckHostKind = .t3, isAvailable: Bool = true) {
        self.hostKind = hostKind
        self._isAvailable = isAvailable
    }

    var isActionAvailable: Bool {
        lock.withLock { _isAvailable }
    }

    func setAvailable(_ value: Bool) {
        lock.withLock { _isAvailable = value }
    }

    func snapshotPerformedIntents() -> [ActionIntent] {
        lock.withLock { performedIntents }
    }

    func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        lock.withLock { performedIntents.append(intent) }
        let targetID: String?
        switch intent.target {
        case .existing(let sessionID, _, _): targetID = sessionID
        case .new: targetID = "t3-created-\(intent.id.uuidString.prefix(6))"
        }
        return HostActionReceipt(hostKind: hostKind, targetSessionId: targetID, delivery: "dispatched")
    }
}

private final class InteractiveMonitorStream: AgentMonitorStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<AgentMonitorStreamEvent>.Continuation?
    private(set) var stopCount = 0
    private(set) var syncStopCount = 0

    func events() -> AsyncStream<AgentMonitorStreamEvent> {
        AsyncStream { continuation in
            self.lock.withLock { self.continuation = continuation }
        }
    }

    func yield(_ event: AgentMonitorStreamEvent) {
        let cont = lock.withLock { continuation }
        cont?.yield(event)
    }

    func stop() {
        let cont = lock.withLock { () -> AsyncStream<AgentMonitorStreamEvent>.Continuation? in
            stopCount += 1
            defer { continuation = nil }
            return continuation
        }
        cont?.finish()
    }

    func stopSynchronously(timeoutMilliseconds: Int) {
        let cont = lock.withLock { () -> AsyncStream<AgentMonitorStreamEvent>.Continuation? in
            syncStopCount += 1
            defer { continuation = nil }
            return continuation
        }
        cont?.finish()
    }
}

private final class InteractiveHostResolver: SessionHostResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var resolverBlock: @Sendable (MonitorSnapshot, Bool) -> ResolvedSnapshotHosts
    private var offMainThreadCalls = 0
    private var mainThreadCalls = 0

    init(_ block: @escaping @Sendable (MonitorSnapshot, Bool) -> ResolvedSnapshotHosts) {
        self.resolverBlock = block
    }

    var offMainCalls: Int { lock.withLock { offMainThreadCalls } }
    var onMainCalls: Int { lock.withLock { mainThreadCalls } }

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        let isMain = Thread.isMainThread
        lock.withLock {
            if isMain { mainThreadCalls += 1 } else { offMainThreadCalls += 1 }
        }
        return resolverBlock(snapshot, t3Enabled)
    }
}

@MainActor
private final class InteractiveHotkeyBackend: HotkeyPlatformBackend {
    var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    var symbolicHotKeys: [SystemSymbolicHotKey] = []
    var failingCombos: [HotkeyKeyCombo: OSStatus] = [:]

    private(set) var registered: [HotkeyRegistrationToken: HotkeyKeyCombo] = [:]
    private(set) var suspendCount = 0
    private(set) var resumeCount = 0
    private(set) var isSuspended = false
    private(set) var keyDownHandler: (@MainActor (HotkeyRecordedKeyEvent) -> Bool)?

    func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus {
        let combo = HotkeyKeyCombo(keyCode: keyCode, carbonModifiers: carbonModifiers)
        if let status = failingCombos[combo] {
            return status
        }
        registered[token] = combo
        return noErr
    }

    func unregisterHotKey(token: HotkeyRegistrationToken) {
        registered.removeValue(forKey: token)
    }

    func unregisterAll() {
        registered.removeAll()
    }

    func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] {
        symbolicHotKeys
    }

    func suspendSystemSymbolicHotKeys() {
        guard !isSuspended else { return }
        isSuspended = true
        suspendCount += 1
    }

    func resumeSystemSymbolicHotKeys() {
        guard isSuspended else { return }
        isSuspended = false
        resumeCount += 1
    }

    func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool) {
        keyDownHandler = handler
    }

    func removeKeyDownMonitor() {
        keyDownHandler = nil
    }

    @discardableResult
    func simulateKeyDown(_ event: HotkeyRecordedKeyEvent) -> Bool {
        keyDownHandler?(event) ?? false
    }

    func simulateHotKeyPress(token: HotkeyRegistrationToken) {
        onHotKeyPressed?(token)
    }
}

private final class MutableT3SystemBackend: T3SystemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var appBundleURL: URL?

    init(appBundleURL: URL?) {
        self.appBundleURL = appBundleURL
    }

    func setAppBundleURL(_ url: URL?) {
        lock.withLock { appBundleURL = url }
    }

    func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? {
        lock.withLock { appBundleURL }
    }

    func isExecutableFile(atPath path: String) -> Bool { false }

    func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        SubprocessOutput(exitCode: 0, stdout: Data(), stderr: Data(), timedOut: false)
    }

    @MainActor func activateT3App(fallbackAppURL: URL?) async -> Bool { true }
    @MainActor func isAccessibilityTrusted(prompt: Bool) -> Bool { true }
    @MainActor func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool { true }
}

private final class InteractiveClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class AtomicBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) { self.value = initial }
    func get() -> T { lock.withLock { value } }
    func set(_ next: T) { lock.withLock { value = next } }
    func mutate(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

/// Hosts a SwiftUI view inside an offscreen `NSWindow` backed by `NSHostingController`
/// so real SwiftUI state invalidation, layout, and rendered output can be verified deterministically.
@MainActor
private final class OffscreenViewHost<Content: View> {
    let window: NSWindow
    let controller: NSHostingController<Content>

    init(rootView: Content, size: NSSize = NSSize(width: 960, height: 680)) {
        let app = NSApplication.shared
        if app.activationPolicy() == .regular {
            app.setActivationPolicy(.prohibited)
        }
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: -16_000, y: -16_000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.setContentSize(size)
        win.orderBack(nil)
        self.window = win
        self.controller = hosting
        pumpLayout()
    }

    func pumpLayout(duration: TimeInterval = 0.04) {
        let size = window.contentLayoutRect.size
        if controller.view.frame.size != size {
            controller.view.frame = NSRect(origin: .zero, size: size)
        }
        controller.view.needsLayout = true
        controller.view.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: duration))
        controller.view.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
    }

    func renderSnapshotData() -> Data {
        pumpLayout(duration: 0.05)
        let bounds = controller.view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = controller.view.bitmapImageRepForCachingDisplay(in: bounds) else {
            return Data()
        }
        controller.view.cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    func teardown() {
        window.orderOut(nil)
        window.close()
    }
}

// MARK: - Interactive End-to-End Functional Parity Test Suite

final class InteractiveFunctionalTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir(prefix: String = "agentdeck-e2e") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    // =========================================================================
    // MARK: - Journey 1: Slice & Surface Reactivity Parity + Real SwiftUI Layout
    // =========================================================================

    @MainActor
    func testEveryDeckStoreMutationFiresExactSlicesAndSurfaces() async throws {
        let dir = try makeTempDir(prefix: "e2e-j1")
        let repoA = dir.appendingPathComponent("alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)

        let projA = DeckProject(path: repoA.path)
        let projB = DeckProject(path: repoB.path)

        let appsDir = dir.appendingPathComponent("Apps", isDirectory: true)
        let fakeT3App = appsDir.appendingPathComponent("T3 Code.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeT3App, withIntermediateDirectories: true)

        let stream = InteractiveMonitorStream()
        let router = InteractiveHostRouter()
        let performer = InteractiveHostActionPerformer(hostKind: .t3, isAvailable: true)
        let t3System = MutableT3SystemBackend(appBundleURL: fakeT3App)
        let t3Host = T3HostAdapter(
            homeDirectory: dir.path,
            environment: [:],
            userdataDirectoryPath: dir.appendingPathComponent("t3-ud").path,
            stateDatabasePath: dir.appendingPathComponent("t3-ud/statev2.sqlite").path,
            executable: "/nonexistent/t3",
            applicationDirectories: [appsDir.path],
            cliSearchPaths: [],
            system: t3System
        )
        let resolver = InteractiveHostResolver { [repoA, repoB] snapshot, t3Enabled in
            var map: [String: DeckHost] = [:]
            var persistent = Set<String>()
            for agg in snapshot.sessions {
                if agg.sessionId == "claude:a1" && t3Enabled {
                    map[agg.sessionId] = .t3(T3ThreadIdentity(
                        threadId: "t3-a1",
                        workspaceRoot: repoA.path,
                        environmentId: "env-1"
                    ))
                    persistent.insert(agg.sessionId)
                } else if agg.sessionId == "codex:b1" {
                    map[agg.sessionId] = .codexDesktop(nativeSessionId: "b1", workspacePath: repoB.path)
                } else {
                    map[agg.sessionId] = .cursor(workspacePath: repoA.path)
                }
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map, persistentHostSessionIDs: persistent)
        }

        let store = DeckStore(
            monitor: stream,
            t3Host: t3Host,
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [projA, projB])),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router,
            readStateStore: InMemorySessionReadStateStore(),
            actionPerformers: [performer]
        )

        let popover = PopoverInteractionModel()
        store.registerSurface(popover)
        let switcher = QuickSwitcherModel(store: store)

        var prefsCount = 0
        var gateCount = 0
        var bannerCount = 0
        var monitorCount = 0
        var dashCount = 0
        var popoverCount = 0
        var switcherCount = 0
        var ambientStatusCount = 0
        var ambientFrameCount = 0
        var cancellables: Set<AnyCancellable> = []

        store.preferencesSlice.objectWillChange.sink { _ in prefsCount += 1 }.store(in: &cancellables)
        store.commandGateSlice.objectWillChange.sink { _ in gateCount += 1 }.store(in: &cancellables)
        store.feedbackBannerSlice.objectWillChange.sink { _ in bannerCount += 1 }.store(in: &cancellables)
        store.monitorStatusSlice.objectWillChange.sink { _ in monitorCount += 1 }.store(in: &cancellables)
        store.dashboardSurface.objectWillChange.sink { _ in dashCount += 1 }.store(in: &cancellables)
        popover.objectWillChange.sink { _ in popoverCount += 1 }.store(in: &cancellables)
        switcher.objectWillChange.sink { _ in switcherCount += 1 }.store(in: &cancellables)
        store.ambientLive.objectWillChange.sink { _ in ambientStatusCount += 1 }.store(in: &cancellables)
        store.ambientLive.frame.objectWillChange.sink { _ in ambientFrameCount += 1 }.store(in: &cancellables)

        func resetCounts() {
            prefsCount = 0; gateCount = 0; bannerCount = 0; monitorCount = 0
            dashCount = 0; popoverCount = 0; switcherCount = 0
            ambientStatusCount = 0; ambientFrameCount = 0
        }

        // 1. Monitor stream lifecycle: connecting -> connected -> snapshot -> disconnected(error)
        store.startMonitoring()
        XCTAssertEqual(store.monitorStatusSlice.connectionState, .connecting)
        XCTAssertGreaterThan(monitorCount, 0)
        resetCounts()

        stream.yield(.connected)
        await TestSupport.waitUntil { store.monitorStatusSlice.isMonitorConnected }
        XCTAssertEqual(store.monitorStatusSlice.connectionState, .connected)
        XCTAssertGreaterThan(monitorCount, 0)
        XCTAssertGreaterThan(dashCount, 0)
        XCTAssertEqual(prefsCount, 0)
        resetCounts()

        // 2. Snapshot ingestion updates board, dashboardSurface, popover, switcher, monitorStatusSlice.lastRefresh
        let snap1 = MonitorSnapshot(
            capturedAt: "2026-12-25T14:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:a1", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Alpha T3", updatedAt: "2026-12-25T14:00:00.000Z"),
                TestSupport.aggregate(id: "codex:b1", harness: .codex, state: .working, cwd: repoB.path, title: "Beta Codex", updatedAt: "2026-12-25T13:59:00.000Z")
            ]
        )
        store.ingestSnapshot(snap1)
        XCTAssertGreaterThan(dashCount, 0)
        XCTAssertGreaterThan(popoverCount, 0)
        XCTAssertGreaterThan(switcherCount, 0)
        XCTAssertNotNil(store.monitorStatusSlice.lastRefresh)
        XCTAssertGreaterThan(monitorCount, 0)
        XCTAssertTrue(store.commandGateSlice.canUseQuickCommandsOnSelection)
        XCTAssertGreaterThan(gateCount, 0)
        XCTAssertEqual(prefsCount, 0)
        XCTAssertEqual(bannerCount, 0)
        resetCounts()

        // 3. Filter / hostFilter / harnessFilter / selection changes -> dashboardSurface (and commandGateSlice when actionability flips), NOT prefs/banner/monitor
        store.filter = projB.id
        XCTAssertGreaterThan(dashCount, 0)
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["codex:b1"])
        XCTAssertFalse(store.commandGateSlice.canUseQuickCommandsOnSelection)
        XCTAssertGreaterThan(gateCount, 0)
        XCTAssertEqual(prefsCount, 0)
        XCTAssertEqual(bannerCount, 0)
        XCTAssertEqual(monitorCount, 0)
        resetCounts()

        store.filter = nil
        store.hostFilter = .t3
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["claude:a1"])
        XCTAssertGreaterThan(dashCount, 0)
        resetCounts()

        store.hostFilter = nil
        store.harnessFilter = .codex
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["codex:b1"])
        XCTAssertGreaterThan(dashCount, 0)
        store.harnessFilter = nil
        store.selectSession("claude:a1", acknowledge: false)
        XCTAssertEqual(store.dashboardSurface.selectedSessionID, "claude:a1")
        resetCounts()

        // 4. Preferences edit, favorites, anchors
        XCTAssertTrue(store.edit(.notifications(true)))
        XCTAssertGreaterThan(prefsCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(bannerCount, 0)
        XCTAssertEqual(monitorCount, 0)
        resetCounts()

        store.toggleFavorite(try XCTUnwrap(store.sessions.first(where: { $0.id == "codex:b1" })))
        XCTAssertGreaterThan(prefsCount, 0)
        XCTAssertGreaterThan(dashCount, 0)
        XCTAssertGreaterThan(popoverCount, 0)
        XCTAssertTrue(store.dashboardSurface.items.first(where: { $0.id == "codex:b1" })?.isFavorite == true)
        resetCounts()

        let anchor = DeckAnchor(
            label: "AlphaPin",
            target: .workspace(path: repoA.path, preferredHost: .t3),
            indicatorKey: .numpad1
        )
        XCTAssertTrue(store.edit(.upsertAnchor(anchor)))
        XCTAssertGreaterThan(prefsCount, 0)
        XCTAssertGreaterThan(dashCount, 0)
        XCTAssertGreaterThan(switcherCount, 0)
        XCTAssertEqual(store.dashboardSurface.items.first(where: { $0.id == "claude:a1" })?.anchorLabels, ["AlphaPin"])
        XCTAssertEqual(switcher.results.first(where: { $0.id == "claude:a1" })?.matchingAnchors.map(\.label), ["AlphaPin"])
        resetCounts()

        // 5. CommandGate prepare -> cancel -> prepare -> confirm
        store.selectSession("claude:a1", acknowledge: false)
        resetCounts()
        store.prepareSend("Run smoke check")
        XCTAssertNotNil(store.commandGateSlice.intent)
        XCTAssertGreaterThan(gateCount, 0)
        XCTAssertEqual(prefsCount, 0)
        XCTAssertEqual(monitorCount, 0)
        resetCounts()

        store.cancelIntent()
        XCTAssertNil(store.commandGateSlice.intent)
        XCTAssertGreaterThan(gateCount, 0)
        resetCounts()

        store.prepareSend("Execute verified check")
        let pending = try XCTUnwrap(store.commandGateSlice.intent)
        store.confirm(pending)
        await TestSupport.waitUntil { !store.commandGateSlice.isSending && !store.commandGateSlice.recentActions.isEmpty }
        XCTAssertEqual(performer.snapshotPerformedIntents().count, 1)
        XCTAssertEqual(store.commandGateSlice.recentActions.first?.succeeded, true)
        XCTAssertEqual(store.feedbackBannerSlice.message, "操作已发送。")
        XCTAssertGreaterThan(gateCount, 0)
        XCTAssertGreaterThan(bannerCount, 0)
        resetCounts()

        // 6. Feedback banner mutations: message / hotkeyMessage / ambientMessage
        store.message = "Banner A"
        XCTAssertEqual(store.feedbackBannerSlice.message, "Banner A")
        store.hotkeyMessage = "Hotkey B"
        XCTAssertEqual(store.feedbackBannerSlice.hotkeyMessage, "Hotkey B")
        store.ambientMessage = "Ambient C"
        XCTAssertEqual(store.feedbackBannerSlice.ambientMessage, "Ambient C")
        XCTAssertGreaterThanOrEqual(bannerCount, 3)
        XCTAssertEqual(prefsCount, 0)
        XCTAssertEqual(gateCount, 0)
        XCTAssertEqual(monitorCount, 0)
        resetCounts()

        // 7. discoveredProjects update
        let discoveredDir = dir.appendingPathComponent("discovered-t3", isDirectory: true)
        try FileManager.default.createDirectory(at: discoveredDir, withIntermediateDirectories: true)
        let discoveredProj = DeckProject(path: discoveredDir.path)
        store.discoverProjectsOverride = { [discoveredProj] }
        await store.refreshDiscoveredProjects()
        XCTAssertEqual(store.preferencesSlice.discoveredProjects, [discoveredProj])
        XCTAssertGreaterThan(prefsCount, 0)
        XCTAssertTrue(store.allProjects.contains(where: { $0.path == discoveredProj.path }))
        resetCounts()

        // 8. T3 availability flip (true -> false -> true)
        store.hostFilter = .t3
        store.prepareSend("Should cancel on T3 disable")
        XCTAssertNotNil(store.commandGateSlice.intent)
        resetCounts()

        try FileManager.default.removeItem(at: fakeT3App)
        performer.setAvailable(false)
        await store.refreshT3AvailabilityAsync()
        XCTAssertFalse(store.preferencesSlice.t3Available)
        XCTAssertFalse(store.preferencesSlice.isT3Enabled)
        XCTAssertFalse(store.preferencesSlice.availableHosts.contains(.t3))
        XCTAssertNil(store.commandGateSlice.intent, "Disabling T3 must cancel pending command intent")
        XCTAssertFalse(store.commandGateSlice.enabledActionHosts.contains(.t3))
        XCTAssertNil(store.dashboardSurface.hostFilter, "Disabling T3 must clear active .t3 hostFilter")
        XCTAssertGreaterThan(prefsCount, 0)
        XCTAssertGreaterThan(gateCount, 0)
        XCTAssertGreaterThan(dashCount, 0)
        resetCounts()

        try FileManager.default.createDirectory(at: fakeT3App, withIntermediateDirectories: true)
        performer.setAvailable(true)
        await store.refreshT3AvailabilityAsync()
        XCTAssertTrue(store.preferencesSlice.t3Available)
        XCTAssertTrue(store.preferencesSlice.isT3Enabled)
        XCTAssertTrue(store.preferencesSlice.availableHosts.contains(.t3))
        XCTAssertGreaterThan(prefsCount, 0)
        resetCounts()

        // 9. Monitor disconnect error -> MonitorStatusSlice
        stream.yield(.disconnected(reason: "agent-monitor socket lost"))
        await TestSupport.waitUntil { store.monitorStatusSlice.monitorError != nil }
        XCTAssertEqual(store.monitorStatusSlice.connectionState, .error("agent-monitor socket lost"))
        XCTAssertEqual(store.monitorStatusSlice.errors, ["agent-monitor socket lost"])
        XCTAssertGreaterThan(monitorCount, 0)
        resetCounts()

        // 10. AmbientLiveState status vs 25Hz RGB frame isolation
        XCTAssertTrue(store.edit(.nativeAmbient(true)))
        resetCounts()

        let rgbFrame0 = Array(repeating: UInt8(10), count: 201 * 3)
        store.ambientLive.update(AmbientLiveSnapshot(rgb: rgbFrame0, label: "工作中", hardwareActive: true))
        XCTAssertEqual(ambientStatusCount, 1, "Status transition must notify AmbientLiveState")
        XCTAssertEqual(ambientFrameCount, 1, "Initial frame must notify AmbientLiveFrameState")
        XCTAssertTrue(store.surfaceSnapshot.ambientHardwareActive)
        XCTAssertGreaterThan(dashCount, 0, "hardwareActive flip must broadcast to surfaces")
        resetCounts()

        // Simulate 25Hz RGB animation ticks with identical status metadata
        for tick in 1...25 {
            let nextRGB = Array(repeating: UInt8((tick * 9) % 255), count: 201 * 3)
            store.ambientLive.update(AmbientLiveSnapshot(rgb: nextRGB, label: "工作中", hardwareActive: true))
        }
        XCTAssertEqual(ambientFrameCount, 25, "Every distinct RGB frame must notify AmbientLiveFrameState")
        XCTAssertEqual(ambientStatusCount, 0, "25Hz RGB-only ticks must NEVER fire AmbientLiveState.objectWillChange")
        XCTAssertEqual(dashCount, 0, "25Hz RGB-only ticks must NEVER broadcast surface snapshots")
        XCTAssertEqual(prefsCount, 0)

        store.stopMonitoring(synchronously: true)
    }

    @MainActor
    func testAllPrimarySwiftUIViewsHostAndPumpLayoutAcrossStateTransitions() throws {
        let dir = try makeTempDir(prefix: "e2e-j1-views")
        let repo = dir.appendingPathComponent("workspace-ui", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let project = DeckProject(path: repo.path)

        let t3Host = T3HostAdapter.noop(availability: .available())
        let resolver = InteractiveHostResolver { [repo] snapshot, t3Enabled in
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                map[agg.sessionId] = t3Enabled
                    ? .t3(T3ThreadIdentity(threadId: "t3-\(agg.sessionId)", workspaceRoot: repo.path, environmentId: "env"))
                    : .cursor(workspacePath: repo.path)
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }
        let store = DeckStore(
            t3Host: t3Host,
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [project])),
            defaultProject: nil,
            hostResolver: resolver,
            readStateStore: InMemorySessionReadStateStore()
        )

        let ui = DeckViewState()
        let visibility = DeckWindowVisibility(isVisible: true)
        let permissions = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .denied, notifications: .notDetermined),
            signingStatus: .adHoc,
            probes: DeckPermissionProbes(
                checkAccessibility: { false },
                hasBundleIdentifier: { false },
                checkNotifications: { $0(.unavailable) }
            )
        )
        let navigation = SettingsNavigationState()
        let loginManager = LaunchAtLoginManager()
        let hotkeyCenter = HotkeyCenter(store: store, backend: InteractiveHotkeyBackend())
        let isolatedRuntime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: .init(destinationDirectory: dir.appendingPathComponent("ui-runtime", isDirectory: true)),
                homeDir: dir.path,
                probeLoginShellPath: false
            )
        )
        let onboarding = HarnessOnboardingController(
            service: isolatedRuntime.makeSetupService(options: .init(isolateEnvironment: true, pathEnvOverride: ""))
        )
        let updater = AppUpdater.live(onTerminateForInstall: {})
        let popoverInteraction = PopoverInteractionModel()
        store.registerSurface(popoverInteraction)
        let switcherModel = QuickSwitcherModel(store: store)

        // 1. DeckView across all tabs + T3 disabled clamping + toast + command intent
        let deckHost = OffscreenViewHost(rootView: DeckView(
            store: store,
            ui: ui,
            visibility: visibility,
            permissions: permissions
        ))
        defer { deckHost.teardown() }

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T14:10:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:ui-1", harness: .claude, state: .waitingInput, cwd: repo.path, title: "Waiting Approval", blockerSummary: "Approve bash"),
                TestSupport.aggregate(id: "codex:ui-2", harness: .codex, state: .working, cwd: repo.path, title: "Building Module"),
                TestSupport.aggregate(id: "agy:ui-3", harness: .agy, state: .error, cwd: repo.path, title: "Failed Task", errorMessage: "Exit 1")
            ]
        ))
        store.message = "Transient toast"
        deckHost.pumpLayout()

        ui.tab = DeckTab.commands.rawValue
        deckHost.pumpLayout()
        ui.tab = DeckTab.lighting.rawValue
        deckHost.pumpLayout()
        ui.tab = DeckTab.commands.rawValue
        deckHost.pumpLayout()
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        deckHost.pumpLayout()
        XCTAssertEqual(ui.tab, DeckTab.dashboard.rawValue, "DeckView must clamp active Commands tab back to Dashboard when T3 disables")
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(true)))
        deckHost.pumpLayout()

        // 2. DashboardView standalone + newMode transition
        let dashHost = OffscreenViewHost(rootView: DashboardView(store: store, ui: ui, editCommands: {}))
        defer { dashHost.teardown() }
        ui.newMode = true
        dashHost.pumpLayout()
        ui.newMode = false
        dashHost.pumpLayout()

        // 3. CommandsView standalone
        let commandsHost = OffscreenViewHost(rootView: CommandsView(store: store))
        defer { commandsHost.teardown() }
        commandsHost.pumpLayout()

        // 4. LightingView standalone across presets + keyMatrix toggle
        let lightingHost = OffscreenViewHost(rootView: LightingView(store: store))
        defer { lightingHost.teardown() }
        _ = store.edit(.applyLightingPreset(.focus))
        _ = store.edit(.keyMatrixEnabled(true))
        lightingHost.pumpLayout()

        // 5. MenuBarPopoverView standalone across filter + quick command drawer
        let popoverHost = OffscreenViewHost(
            rootView: MenuBarPopoverView(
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
            ),
            size: NSSize(width: 396, height: 640)
        )
        defer { popoverHost.teardown() }
        popoverInteraction.toggleQuickCommands(for: "claude:ui-1")
        popoverHost.pumpLayout()
        popoverInteraction.filter = .attention
        popoverHost.pumpLayout()
        popoverInteraction.filter = .all
        popoverHost.pumpLayout()

        // 6. QuickSwitcherView standalone across search & scope toggles
        let switcherHost = OffscreenViewHost(
            rootView: QuickSwitcherView(
                model: switcherModel,
                visibility: visibility,
                onActivateItem: { _ in },
                onClose: {}
            ),
            size: NSSize(width: 620, height: 460)
        )
        defer { switcherHost.teardown() }
        switcherModel.query = "Waiting"
        switcherHost.pumpLayout()
        switcherModel.toggleScope()
        switcherHost.pumpLayout()
        switcherModel.resetForPresentation()
        switcherHost.pumpLayout()

        // 7. SettingsWindowView across all 8 panes + search mode
        let settingsHost = OffscreenViewHost(
            rootView: SettingsWindowView(
                store: store,
                permissions: permissions,
                hotkeyCenter: hotkeyCenter,
                navigation: navigation,
                loginManager: loginManager,
                harnessOnboarding: onboarding,
                updater: updater,
                visibility: visibility,
                openLighting: {}
            ),
            size: NSSize(width: 840, height: 660)
        )
        defer { settingsHost.teardown() }
        for pane in SettingsPane.allCases {
            navigation.selectedPane = pane
            settingsHost.pumpLayout(duration: 0.02)
        }
        navigation.searchQuery = "灯带"
        settingsHost.pumpLayout(duration: 0.02)
        navigation.searchQuery = ""
        settingsHost.pumpLayout(duration: 0.02)
    }

    // MARK: - Diagnostic Hosted-View Parity Tests (Live Surface/Slice Reactivity vs a5525fc)

    /// Positive control verifying `OffscreenViewHost.renderSnapshotData()` reliably detects live SwiftUI
    /// updates on a properly slice-subscribed view (`DashboardView` observes `store.dashboardSurface`).
    @MainActor
    func testHostedDashboardViewPositiveControlReactsToLiveSessionIngest() throws {
        let dir = try makeTempDir(prefix: "e2e-ctrl-dashboard")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.ambientEnabled = false
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let ui = DeckViewState()
        let size = NSSize(width: 960, height: 640)
        let liveHost = OffscreenViewHost(
            rootView: DashboardView(store: store, ui: ui, editCommands: {}).environment(\.deckWindowVisible, false),
            size: size
        )
        defer { liveHost.teardown() }

        let before = liveHost.renderSnapshotData()
        XCTAssertFalse(before.isEmpty)

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:ctrl-1", harness: .claude, state: .waitingInput, cwd: repo.path, title: "Live Card")
            ]
        ))

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(
            rootView: DashboardView(store: store, ui: ui, editCommands: {}).environment(\.deckWindowVisible, false),
            size: size
        )
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh render differs after session ingest")
        XCTAssertNotEqual(before, afterLive, "Control: DashboardView observes dashboardSurface and re-renders live")
        XCTAssertEqual(afterLive, expectedFresh, "Control: live DashboardView render matches fresh render")
    }

    /// Regression #1: `LightingView` reads `store.surfaceSnapshot.keyColors.count` directly in `body`
    /// without observing `store.dashboardSurface` (in `a5525fc`, it observed `@ObservedObject var store`).
    @MainActor
    func testHostedLightingViewReactsToLiveKeyMatrixBoundCount() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-lighting")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.ambientEnabled = false
        prefs.lighting.keyMatrixEnabled = true
        prefs.anchors = [
            DeckAnchor(label: "Alpha", target: .workspace(path: repo.path, preferredHost: .t3), indicatorKey: .numpad1)
        ]

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let size = NSSize(width: 900, height: 900)
        let liveHost = OffscreenViewHost(
            rootView: LightingView(store: store).environment(\.deckWindowVisible, false),
            size: size
        )
        defer { liveHost.teardown() }

        XCTAssertEqual(store.surfaceSnapshot.keyColors.count, 0)
        let before = liveHost.renderSnapshotData()

        // Live session arrives in anchored workspace -> surfaceSnapshot.keyColors.count transitions 0 -> 1.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:k1", harness: .claude, state: .working, cwd: repo.path, title: "Active Key")
            ]
        ))
        XCTAssertEqual(store.surfaceSnapshot.keyColors.count, 1)

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(
            rootView: LightingView(store: store).environment(\.deckWindowVisible, false),
            size: size
        )
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: LightingView renders differently for '已绑定 1 个按键' vs '已绑定 0 个按键'")
        XCTAssertNotEqual(
            before,
            afterLive,
            "REGRESSION vs a5525fc: LightingView does not observe store.dashboardSurface, so boundKeyCount stays frozen on '已绑定 0 个按键' after live sessions arrive"
        )
    }

    /// Regression #2: `SettingsGeneralPane` reads `MenuBarStatusSignature(snapshot: store.surfaceSnapshot)`
    /// directly in `body` without observing `store.dashboardSurface`.
    @MainActor
    func testHostedSettingsGeneralPaneReactsToLiveMenuBarStatusHint() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-general")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.menuBarLightEnabled = true
        var errRule = prefs.menuBarLighting.rule(for: .error)
        errRule.enabled = false
        prefs.menuBarLighting.setRule(errRule, for: .error)

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let nav = SettingsNavigationState()
        let login = LaunchAtLoginManager()
        let updater = AppUpdater.live(onTerminateForInstall: {})
        let size = NSSize(width: 720, height: 900)
        let makeView = {
            SettingsGeneralPane(
                store: store,
                navigation: nav,
                loginManager: login,
                updater: updater,
                appearanceRaw: .constant(DeckAppearance.system.rawValue)
            )
            .environment(\.deckWindowVisible, false)
        }

        let liveHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { liveHost.teardown() }
        let before = liveHost.renderSnapshotData()

        // Unseen error session arrives while error light rule is disabled -> lightBar becomes nil while count == 1.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:01:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:err1", harness: .claude, state: .error, cwd: repo.path, title: "Boom")
            ]
        ))
        let liveSig = MenuBarStatusSignature(snapshot: store.surfaceSnapshot)
        XCTAssertEqual(liveSig.indicator.count, 1)
        XCTAssertNil(liveSig.lightBar)

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh SettingsGeneralPane reflects new menu bar status count & disabled lightBar hint")
        XCTAssertNotEqual(
            before,
            afterLive,
            "REGRESSION vs a5525fc: SettingsGeneralPane does not observe store.dashboardSurface, so menu bar style previews and lightBarHint stay frozen on live session updates"
        )
    }

    /// Regression #3: `SettingsHardwarePane` reads `store.surfaceSnapshot.keyColors.count` and
    /// `store.surfaceSnapshot.keyboardLightStatus` directly in `body` without observing `store.dashboardSurface`.
    @MainActor
    func testHostedSettingsHardwarePaneReactsToLiveKeyMatrixBoundCount() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-hardware")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.nativeAmbient = false
        prefs.lighting.keyMatrixEnabled = true
        prefs.anchors = [
            DeckAnchor(label: "Alpha", target: .workspace(path: repo.path, preferredHost: .t3), indicatorKey: .numpad2)
        ]

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let nav = SettingsNavigationState()
        let size = NSSize(width: 720, height: 700)
        let makeView = {
            SettingsHardwarePane(store: store, navigation: nav, openLighting: {})
                .environment(\.deckWindowVisible, false)
        }

        let liveHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { liveHost.teardown() }
        let before = liveHost.renderSnapshotData()

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:02:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:k2", harness: .claude, state: .waitingInput, cwd: repo.path, title: "Waiting Key")
            ]
        ))
        XCTAssertEqual(store.surfaceSnapshot.keyColors.count, 1)

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh SettingsHardwarePane renders '已绑定 1 个按键'")
        XCTAssertNotEqual(
            before,
            afterLive,
            "REGRESSION vs a5525fc: SettingsHardwarePane does not observe store.dashboardSurface, so Made90KeyMatrixSectionCard.boundKeyCount stays frozen"
        )
    }

    /// Regression #3b (`LightingView.swift:199` & `SettingsGeneralAndHardwarePane.swift:572`):
    /// Master card subtitle switches between `feedbackBannerSlice.ambientMessage` and default subtitle when
    /// `surfaceSnapshot.keyboardLightStatus` flips between `.factory`, `.waiting`, and `.connected`
    /// without `ambientMessage` changing.
    @MainActor
    func testHostedHardwareLightingSubtitleReactsToKeyboardLightStatusTransition() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-hw-subtitle")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.ambientEnabled = true
        prefs.nativeAmbient = true
        prefs.lighting = .focus // idle -> factory (macroColorHex == nil), active -> waiting/connected

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        store.ambientMessage = "等待接入 MADE90 键盘（测试提示）"
        let nav = SettingsNavigationState()
        let size = NSSize(width: 760, height: 700)

        let makeLighting = {
            LightingView(store: store).environment(\.deckWindowVisible, false)
        }
        let makeSettingsHW = {
            SettingsHardwarePane(store: store, navigation: nav, openLighting: {})
                .environment(\.deckWindowVisible, false)
        }

        let liveLighting = OffscreenViewHost(rootView: makeLighting(), size: size)
        let liveSettingsHW = OffscreenViewHost(rootView: makeSettingsHW(), size: size)
        defer {
            liveLighting.teardown()
            liveSettingsHW.teardown()
        }

        XCTAssertEqual(store.surfaceSnapshot.keyboardLightStatus, .factory)
        let lightingBefore = liveLighting.renderSnapshotData()
        let hwBefore = liveSettingsHW.renderSnapshotData()

        // 1. Live working session flips keyboardLightStatus `.factory -> .waiting` without mutating ambientMessage
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:02:30.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:focus-1", harness: .claude, state: .working, cwd: repo.path, title: "Focus Active")
            ]
        ))
        XCTAssertEqual(store.surfaceSnapshot.keyboardLightStatus, .waiting)

        let lightingWaiting = liveLighting.renderSnapshotData()
        let hwWaiting = liveSettingsHW.renderSnapshotData()
        let freshLightingWaiting = OffscreenViewHost(rootView: makeLighting(), size: size)
        let freshHWWaiting = OffscreenViewHost(rootView: makeSettingsHW(), size: size)
        defer {
            freshLightingWaiting.teardown()
            freshHWWaiting.teardown()
        }
        XCTAssertNotEqual(lightingBefore, lightingWaiting)
        XCTAssertEqual(lightingWaiting, freshLightingWaiting.renderSnapshotData())
        XCTAssertNotEqual(hwBefore, hwWaiting)
        XCTAssertEqual(hwWaiting, freshHWWaiting.renderSnapshotData())

        // 2. Hardware connects -> flips keyboardLightStatus `.waiting -> .connected` without mutating ambientMessage
        store.ambientLive.update(AmbientLiveSnapshot(rgb: nil, label: "MADE90 已连接", hardwareActive: true))
        XCTAssertEqual(store.surfaceSnapshot.keyboardLightStatus, .connected)

        let lightingConnected = liveLighting.renderSnapshotData()
        let hwConnected = liveSettingsHW.renderSnapshotData()
        let freshLightingConnected = OffscreenViewHost(rootView: makeLighting(), size: size)
        let freshHWConnected = OffscreenViewHost(rootView: makeSettingsHW(), size: size)
        defer {
            freshLightingConnected.teardown()
            freshHWConnected.teardown()
        }
        XCTAssertNotEqual(lightingWaiting, lightingConnected)
        XCTAssertEqual(lightingConnected, freshLightingConnected.renderSnapshotData())
        XCTAssertNotEqual(hwWaiting, hwConnected)
        XCTAssertEqual(hwConnected, freshHWConnected.renderSnapshotData())
    }

    /// Regression #4: `SettingsMenuBarLightPane` reads `MenuBarStatusSignature(snapshot: store.surfaceSnapshot)`
    /// inside `simulatedMenuBarPreview` without observing `store.dashboardSurface`.
    @MainActor
    func testHostedSettingsMenuBarLightPaneReactsToLiveSessionState() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-menubar-light")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.menuBarLightEnabled = true

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let nav = SettingsNavigationState()
        let size = NSSize(width: 720, height: 800)
        let makeView = {
            SettingsMenuBarLightPane(store: store, navigation: nav)
                .environment(\.deckWindowVisible, false)
        }

        let liveHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { liveHost.teardown() }
        let before = liveHost.renderSnapshotData()

        // Live working session arrives -> simulatedMenuBarPreview should transition from fallback red (.error) to blue (.working).
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:03:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:w1", harness: .claude, state: .working, cwd: repo.path, title: "Working Now")
            ]
        ))

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh SettingsMenuBarLightPane renders working preview instead of fallback error preview")
        XCTAssertNotEqual(
            before,
            afterLive,
            "REGRESSION vs a5525fc: SettingsMenuBarLightPane does not observe store.dashboardSurface, so simulatedMenuBarPreview stays frozen on fallback '异常'"
        )
    }

    /// Regression #5: `SettingsWorkspacesAndAnchorsPane` reads `store.allProjects` directly in `anchorStudioSection`
    /// without observing `store.dashboardSurface`, so live session-derived workspaces never appear in the quick-pick menu.
    @MainActor
    func testHostedSettingsWorkspacesPaneReactsToLiveSessionDerivedProjects() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-workspaces")
        let repo = dir.appendingPathComponent("live-derived-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var prefs = DeckPreferences(projects: [])
        prefs.watchAllT3Projects = false

        let store = DeckStore(
            t3Host: .noop(availability: .unavailable),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let nav = SettingsNavigationState()
        let hotkeyCenter = HotkeyCenter(store: store, backend: InteractiveHotkeyBackend())
        let size = NSSize(width: 760, height: 800)
        let makeView = {
            SettingsWorkspacesAndAnchorsPane(store: store, hotkeyCenter: hotkeyCenter, navigation: nav)
                .environment(\.deckWindowVisible, false)
        }

        let liveHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { liveHost.teardown() }
        XCTAssertTrue(store.allProjects.isEmpty)
        let before = liveHost.renderSnapshotData()

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:04:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:ws1", harness: .claude, state: .working, cwd: repo.path, title: "Live WS")
            ]
        ))
        XCTAssertEqual(store.allProjects.count, 1)

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh SettingsWorkspacesAndAnchorsPane renders the folder quick-pick menu once allProjects is non-empty")
        XCTAssertEqual(
            afterLive,
            expectedFresh,
            "REGRESSION vs a5525fc: SettingsWorkspacesAndAnchorsPane does not observe store.dashboardSurface, so store.allProjects quick-pick folder menu stays missing after live sessions arrive"
        )
    }

    /// Bug #6: `QuickSwitcherView` reads `model.store.monitorStatusSlice.lastRefresh` without observing
    /// `monitorStatusSlice`; when the monitor connects and delivers an initial empty snapshot, `surfaceSnapshot`
    /// is unchanged so `QuickSwitcherView` remains stuck showing `"正在同步会话…"`.
    @MainActor
    func testHostedQuickSwitcherViewUpdatesEmptyTitleAfterFirstEmptySnapshot() async throws {
        let stream = InteractiveMonitorStream()
        let store = DeckStore(
            monitor: stream,
            t3Host: .noop(availability: .unavailable),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [])),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let model = QuickSwitcherModel(store: store)
        let visibility = DeckWindowVisibility(isVisible: false)

        store.startMonitoring()
        stream.yield(.connected)
        await TestSupport.waitUntil { store.monitorStatusSlice.isMonitorConnected }

        let size = NSSize(width: 596, height: 428)
        let makeView = {
            QuickSwitcherView(model: model, visibility: visibility, onActivateItem: { _ in }, onClose: {})
        }
        let liveHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer {
            liveHost.teardown()
            store.stopMonitoring(synchronously: true)
        }

        XCTAssertNil(store.monitorStatusSlice.lastRefresh)
        let before = liveHost.renderSnapshotData()

        // First snapshot arrives with 0 sessions -> lastRefresh becomes non-nil while surfaceSnapshot is equal.
        stream.yield(.snapshot(MonitorSnapshot(capturedAt: "2026-12-25T15:05:00.000Z", sessions: [])))
        await TestSupport.waitUntil { store.monitorStatusSlice.lastRefresh != nil }

        let afterLive = liveHost.renderSnapshotData()
        let freshHost = OffscreenViewHost(rootView: makeView(), size: size)
        defer { freshHost.teardown() }
        let expectedFresh = freshHost.renderSnapshotData()

        XCTAssertNotEqual(before, expectedFresh, "Precondition: fresh QuickSwitcherView shows '暂无活跃会话' instead of '正在同步会话…'")
        XCTAssertNotEqual(
            before,
            afterLive,
            "BUG: QuickSwitcherView reads model.store.monitorStatusSlice.lastRefresh without observing monitorStatusSlice, staying stuck on '正在同步会话…' after first empty snapshot"
        )
    }

    /// Bug #7: `QuickSwitcherModel.preferencesCancellable` sinks `store.preferencesSlice.$preferences` (which fires
    /// in `willSet`) and calls `rebuildResults()` reading `store.preferencesSlice.preferences.anchors` (still stale!).
    /// When an anchor replacement keeps `surfaceSnapshot.anchorLabelsBySessionID` identical (same label), `render(snapshot:)`
    /// does not run a second time and `QuickSwitcherModel.results` keeps the stale anchor ID.
    @MainActor
    func testQuickSwitcherModelUpdatesMatchingAnchorsEvenWhenAnchorLabelIsUnchanged() throws {
        let dir = try makeTempDir(prefix: "e2e-reg-qs-willset")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let oldAnchor = DeckAnchor(label: "Main", target: .workspace(path: repo.path, preferredHost: .t3))
        var prefs = DeckPreferences(projects: [DeckProject(path: repo.path)])
        prefs.anchors = [oldAnchor]

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: prefs),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:06:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:ws", harness: .claude, state: .working, cwd: repo.path, title: "Alpha")
            ]
        ))

        let model = QuickSwitcherModel(store: store)
        XCTAssertEqual(model.results.first?.matchingAnchors.map(\.id), [oldAnchor.id])

        // Replace anchor in-place with same label & matching target, new shortcut (does not alter surfaceSnapshot!)
        var updatedAnchor = oldAnchor
        updatedAnchor.shortcut = try XCTUnwrap(HotkeyShortcut.functionKey(14))
        XCTAssertTrue(store.edit(.upsertAnchor(updatedAnchor)))

        XCTAssertEqual(
            model.results.first?.matchingAnchors.first?.shortcut,
            updatedAnchor.shortcut,
            "BUG: QuickSwitcherModel.preferencesCancellable reads store.preferencesSlice.preferences.anchors during Combine willSet before the new value is committed"
        )
    }

    /// Bug #8 (`DeckStore.swift:454-494`): `performRefreshT3Availability` mutates `t3Availability = next`
    /// BEFORE awaiting off-MainActor `resolver.resolveHosts(...)`. If a rapid second `refreshT3Availability()`
    /// cancels Call 1 mid-resolution, Call 2 probes the same `next` and early-returns on
    /// `guard t3Availability != next else { return }`, permanently dropping `reapplyContext`, host re-resolution,
    /// `publishBoardUpdate`, and `preferencesChanged?()`.
    @MainActor
    func testRapidT3AvailabilityRefreshCancellationMustNotDropHostReResolutionOrCallbacks() async throws {
        let dir = try makeTempDir(prefix: "e2e-reg-t3-cancel")
        let repo = dir.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let appsDir = dir.appendingPathComponent("Apps", isDirectory: true)
        let fakeT3App = appsDir.appendingPathComponent("T3 Code.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeT3App, withIntermediateDirectories: true)

        let t3System = MutableT3SystemBackend(appBundleURL: fakeT3App)
        let t3Host = T3HostAdapter(
            homeDirectory: dir.path,
            environment: [:],
            userdataDirectoryPath: dir.appendingPathComponent("t3-ud").path,
            stateDatabasePath: dir.appendingPathComponent("t3-ud/statev2.sqlite").path,
            executable: "/nonexistent/t3",
            applicationDirectories: [appsDir.path],
            cliSearchPaths: [],
            system: t3System
        )

        let enterResolveSem = DispatchSemaphore(value: 0)
        let releaseResolveSem = DispatchSemaphore(value: 0)
        let resolveCallNumber = AtomicBox(0)

        let blockingResolver = InteractiveHostResolver { [repo] snapshot, t3Enabled in
            var currentCall = 0
            resolveCallNumber.mutate {
                $0 += 1
                currentCall = $0
            }
            if currentCall == 2 {
                // Signal test that Call 1 of refreshT3Availability entered off-MainActor resolveHosts
                enterResolveSem.signal()
                _ = releaseResolveSem.wait(timeout: .now() + 2.0)
            }
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                map[agg.sessionId] = t3Enabled
                    ? .t3(T3ThreadIdentity(threadId: "t3-live", workspaceRoot: repo.path))
                    : .statusOnly(kind: .unknownTerminal, terminalName: "T3 Code（未启用集成）")
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }

        let store = DeckStore(
            t3Host: t3Host,
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [DeckProject(path: repo.path)])),
            defaultProject: nil,
            hostResolver: blockingResolver,
            readStateStore: InMemorySessionReadStateStore()
        )
        var preferencesChangedCount = 0
        store.preferencesChanged = { preferencesChangedCount += 1 }

        // Initial snapshot resolves with T3 enabled (call #1)
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T15:07:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:t3-1", harness: .claude, state: .working, cwd: repo.path, title: "T3 Session")
            ]
        ))
        XCTAssertEqual(store.sessions.first?.host.kind, .t3)
        store.hostFilter = .t3

        // Flip T3 to unavailable and start Refresh #1 (blocks inside off-MainActor resolveHosts, call #2)
        try FileManager.default.removeItem(at: fakeT3App)
        store.refreshT3Availability()

        // Wait until Refresh #1 has updated `t3Availability` and entered resolveHosts
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: enterResolveSem.wait(timeout: .now() + 2.0) == .success)
            }
        }
        XCTAssertTrue(entered, "Refresh #1 must enter off-MainActor resolveHosts")

        // Rapid Refresh #2 arrives while Refresh #1 is mid-resolution -> cancels Refresh #1!
        let refresh2Task = Task { @MainActor in
            await store.refreshT3AvailabilityAsync()
        }
        releaseResolveSem.signal()
        await refresh2Task.value

        XCTAssertFalse(store.isT3Enabled)
        XCTAssertNotEqual(
            store.sessions.first?.host.kind,
            .t3,
            "BUG: Cancelling Refresh #1 mid-resolveHosts after mutating t3Availability caused Refresh #2 to early-return and permanently drop host re-resolution"
        )
        XCTAssertNil(store.hostFilter, "BUG: Active .t3 hostFilter was never cleared after T3 became unavailable")
        XCTAssertGreaterThan(preferencesChangedCount, 0, "BUG: preferencesChanged callback was permanently dropped")
    }

    /// Regression #9 (`SettingsWindowController.swift`): When the app becomes active while the Settings
    /// window is visible (even non-key beside the main window), `loginManager.refresh()` must run so
    /// System Settings -> Login Items approvals reflect immediately, WITHOUT duplicating `permissions.refresh()`
    /// (already owned by `DeckAppDelegate.applicationDidBecomeActive`) and WITHOUT running while closed.
    @MainActor
    func testSettingsWindowRefreshesLoginManagerOnAppBecomeActiveWhenVisibleWithoutDuplicatingPermissions() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "e2e-reg-login-active")
        let store = DeckStore(
            t3Host: .noop(availability: .unavailable),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [])),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )
        let hotkeyCenter = HotkeyCenter(store: store, backend: InteractiveHotkeyBackend())

        let permProbes = AtomicBox(0)
        let permissions = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .granted, notifications: .granted),
            signingStatus: .adHoc,
            coalescingInterval: 0,
            probes: DeckPermissionProbes(
                checkAccessibility: {
                    permProbes.mutate { $0 += 1 }
                    return true
                },
                hasBundleIdentifier: { true },
                checkNotifications: { completion in completion(.granted) }
            )
        )

        var currentLoginStatus: SMAppService.Status = .requiresApproval
        var loginRefreshCalls = 0
        let loginManager = LaunchAtLoginManager {
            loginRefreshCalls += 1
            return currentLoginStatus
        }
        let center = NotificationCenter()
        let runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: .init(destinationDirectory: dir.appendingPathComponent("rt", isDirectory: true)),
                homeDir: dir.path,
                probeLoginShellPath: false
            )
        )
        let onboarding = HarnessOnboardingController(
            service: runtime.makeSetupService(options: .init(isolateEnvironment: true, pathEnvOverride: ""))
        )
        let updater = AppUpdater.live(onTerminateForInstall: {})
        let controller = SettingsWindowController(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            harnessOnboarding: onboarding,
            updater: updater,
            loginManager: loginManager,
            notificationCenter: center,
            onOpenLighting: {}
        )
        defer { controller.close() }

        // Before Settings is ever opened, didBecomeActive does not refresh loginManager.
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(loginRefreshCalls, 0)

        // Open Settings -> initial refresh observes `.requiresApproval`.
        controller.open(pane: .general)
        let loginCallsAfterOpen = loginRefreshCalls
        let permCallsAfterOpen = permProbes.get()
        XCTAssertGreaterThanOrEqual(loginCallsAfterOpen, 1)
        XCTAssertTrue(loginManager.isEnabled)
        XCTAssertTrue(loginManager.requiresApproval)

        // User approves Login Item in System Settings and activates AgentDeck (even if main window is key).
        currentLoginStatus = .enabled
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        XCTAssertEqual(loginRefreshCalls, loginCallsAfterOpen + 1, "Visible Settings must refresh loginManager on NSApplication.didBecomeActiveNotification")
        XCTAssertTrue(loginManager.isEnabled)
        XCTAssertFalse(loginManager.requiresApproval)
        XCTAssertEqual(permProbes.get(), permCallsAfterOpen, "Settings must NOT duplicate permissions.refresh() on didBecomeActiveNotification")

        // Close Settings -> didBecomeActive must not trigger loginManager.refresh() while hidden.
        controller.close()
        currentLoginStatus = .notRegistered
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(loginRefreshCalls, loginCallsAfterOpen + 1, "Closed Settings must not refresh loginManager on didBecomeActiveNotification")
        XCTAssertTrue(loginManager.isEnabled)
    }

    // =========================================================================
    // MARK: - Journey 2: Main Window & Dashboard Interactions
    // =========================================================================

    @MainActor
    func testMainWindowDashboardFiltersSelectionReadStateFavoritesAnchorsAndAttentionQueue() async throws {
        let dir = try makeTempDir(prefix: "e2e-j2")
        let repoA = dir.appendingPathComponent("alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("beta", isDirectory: true)
        let repoEmpty = dir.appendingPathComponent("empty-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoEmpty, withIntermediateDirectories: true)

        let projA = DeckProject(path: repoA.path)
        let projB = DeckProject(path: repoB.path)
        let readStateStore = InMemorySessionReadStateStore()
        let router = InteractiveHostRouter()
        let resolver = InteractiveHostResolver { [repoA, repoB] snapshot, t3Enabled in
            var hosts: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                switch agg.sessionId {
                case "claude:a-wait":
                    hosts[agg.sessionId] = t3Enabled
                        ? .t3(T3ThreadIdentity(threadId: "t3-aw", workspaceRoot: repoA.path))
                        : .cursor(workspacePath: repoA.path)
                case "codex:a-err":
                    hosts[agg.sessionId] = .codexDesktop(nativeSessionId: "a-err", workspacePath: repoA.path)
                case "agy:b-fin":
                    hosts[agg.sessionId] = .cursor(workspacePath: repoB.path)
                case "claude:b-work":
                    hosts[agg.sessionId] = .vscode(workspacePath: repoB.path)
                default:
                    hosts[agg.sessionId] = .cursor(workspacePath: repoA.path)
                }
            }
            return ResolvedSnapshotHosts(hostsBySessionID: hosts)
        }

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [projA, projB])),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router,
            readStateStore: readStateStore
        )

        // 1. DeckTab availability toggling
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .commands, .lighting])
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .lighting])
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(nil)))
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .commands, .lighting])

        // 2. Ingest multi-project, multi-host, multi-harness, multi-state sessions
        let initialSessions = [
            TestSupport.aggregate(id: "claude:a-wait", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "A Wait", updatedAt: "2026-12-25T10:00:00.000Z", blockerSummary: "Need approval"),
            TestSupport.aggregate(id: "codex:a-err", harness: .codex, state: .error, cwd: repoA.path, title: "A Error", updatedAt: "2026-12-25T10:01:00.000Z", errorMessage: "Build failed"),
            TestSupport.aggregate(id: "agy:b-fin", harness: .agy, state: .finished, cwd: repoB.path, title: "B Finished", updatedAt: "2026-12-25T10:02:00.000Z"),
            TestSupport.aggregate(id: "claude:b-work", harness: .claude, state: .working, cwd: repoB.path, title: "B Working", updatedAt: "2026-12-25T10:03:00.000Z")
        ]
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-25T10:03:00.000Z", sessions: initialSessions))

        // Verify counts & Attention Queue order: waiting_input > unseen error > unseen finished
        XCTAssertEqual(store.dashboardSurface.pendingCount, 1)
        XCTAssertEqual(store.dashboardSurface.errorCount, 1)
        XCTAssertEqual(store.dashboardSurface.finishedCount, 1)
        XCTAssertEqual(store.dashboardSurface.runningCount, 1)
        XCTAssertEqual(store.attentionQueue.map(\.id), ["claude:a-wait", "codex:a-err", "agy:b-fin"])

        // 3. Filter combinations & selection sync WITHOUT auto-acknowledging unread sessions
        store.filter = projB.id
        XCTAssertEqual(Set(store.dashboardSurface.visibleSessions.map(\.id)), ["agy:b-fin", "claude:b-work"])
        XCTAssertEqual(store.dashboardSurface.selectedSessionID, "claude:b-work")

        // Filtering directly onto the unread finished session selects it WITHOUT auto-acknowledging!
        store.harnessFilter = .agy
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["agy:b-fin"])
        XCTAssertEqual(store.dashboardSurface.selectedSessionID, "agy:b-fin")
        XCTAssertTrue(
            try XCTUnwrap(store.sessions.first(where: { $0.id == "agy:b-fin" })).hasUnseenFinished,
            "Filter-induced selection sync must NOT auto-acknowledge unread finished sessions"
        )

        store.harnessFilter = .claude
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["claude:b-work"])
        store.hostFilter = .vscode
        XCTAssertEqual(store.dashboardSurface.visibleSessions.map(\.id), ["claude:b-work"])
        store.hostFilter = .codexDesktop
        XCTAssertTrue(store.dashboardSurface.visibleSessions.isEmpty)
        XCTAssertNil(store.dashboardSurface.selectedSessionID)

        // Reset filters and select unseen error with acknowledge: false -> still unread!
        store.filter = nil
        store.hostFilter = nil
        store.harnessFilter = nil
        store.selectSession("codex:a-err", acknowledge: false)
        XCTAssertEqual(store.selectedID, "codex:a-err")
        XCTAssertTrue(try XCTUnwrap(store.sessions.first(where: { $0.id == "codex:a-err" })).hasUnseenError)

        // Manual acknowledge clears unseen error & persists watermark asynchronously (verified via flush)
        store.acknowledgeSession("codex:a-err")
        store.flushPersistence()
        XCTAssertFalse(try XCTUnwrap(store.sessions.first(where: { $0.id == "codex:a-err" })).hasUnseenError)
        XCTAssertNotNil(readStateStore.watermarks["codex:a-err"])
        XCTAssertEqual(store.attentionQueue.map(\.id), ["claude:a-wait", "agy:b-fin"])

        // 4. Favorite toggle promotes session in sidebar without altering Attention Queue order
        let workSession = try XCTUnwrap(store.sessions.first(where: { $0.id == "claude:b-work" }))
        store.toggleFavorite(workSession)
        XCTAssertEqual(store.dashboardSurface.visibleSessions.first?.id, "claude:b-work")
        XCTAssertEqual(store.attentionQueue.map(\.id), ["claude:a-wait", "agy:b-fin"])

        // 5. Anchor binding & urgency activation
        let wsAnchor = DeckAnchor(label: "RepoA", target: .workspace(path: repoA.path, preferredHost: .t3), indicatorKey: .numpad1)
        let emptyAnchor = DeckAnchor(label: "EmptyWS", target: .workspace(path: repoEmpty.path, preferredHost: .codexDesktop))
        let offlineAnchor = DeckAnchor(label: "Gone", target: .session(sessionId: "claude:offline", titleHint: "Old Thread"))
        XCTAssertTrue(store.edit(.upsertAnchor(wsAnchor)))
        XCTAssertTrue(store.edit(.upsertAnchor(emptyAnchor)))
        XCTAssertTrue(store.edit(.upsertAnchor(offlineAnchor)))

        // RepoA has both waitingInput ("claude:a-wait") and acknowledged error ("codex:a-err") -> urgency chooses waitingInput!
        XCTAssertEqual(store.primarySession(for: wsAnchor)?.id, "claude:a-wait")
        XCTAssertEqual(store.surfaceSnapshot.keyIndicators[.numpad1], .state(.waitingInput))
        let jumpOutcome = await store.activateAnchor(wsAnchor)
        XCTAssertEqual(jumpOutcome?.didJump, true)
        XCTAssertEqual(router.snapshotJumpedSessionIDs().last, "claude:a-wait")

        // Empty workspace anchor launches preferred host directly
        let launchOutcome = await store.activateAnchor(emptyAnchor)
        XCTAssertEqual(launchOutcome?.didJump, true)
        XCTAssertEqual(router.snapshotOpenedWorkspaces().last?.path, DeckProject.normalizePath(repoEmpty.path))
        XCTAssertEqual(router.snapshotOpenedWorkspaces().last?.host, .codexDesktop)

        // Offline session anchor shows offline message
        let offlineOutcome = await store.activateAnchor(offlineAnchor)
        XCTAssertNil(offlineOutcome)
        XCTAssertTrue(store.feedbackBannerSlice.message?.contains("已离线") == true)

        // 6. Attention Queue round-robin cycling + urgent preemption
        // Re-ingest 3 waiting_input sessions (waiting_input stays in queue after activation until blocker resolves)
        let q1 = TestSupport.aggregate(id: "claude:q1", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Q1", updatedAt: "2026-12-25T11:03:00.000Z")
        let q2 = TestSupport.aggregate(id: "claude:q2", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Q2", updatedAt: "2026-12-25T11:02:00.000Z")
        let q3 = TestSupport.aggregate(id: "claude:q3", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Q3", updatedAt: "2026-12-25T11:01:00.000Z")
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-25T11:03:00.000Z", sessions: [q1, q2, q3]))
        XCTAssertEqual(store.attentionQueue.map(\.id), ["claude:q1", "claude:q2", "claude:q3"])

        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q1")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q2")

        // Brand-new top-priority session enters at index 0 (2 pending blockers) -> MUST preempt round-robin!
        let urgentPreempt = MonitorSessionAggregate(
            sessionId: "claude:q0-urgent",
            harness: .claude,
            rootInstanceId: "claude:q0-urgent",
            aggregatedState: .waitingInput,
            updatedAt: "2026-12-25T11:05:00.000Z",
            instances: [
                MonitorInstanceState(
                    instanceId: "claude:q0-urgent",
                    sessionId: "claude:q0-urgent",
                    harness: .claude,
                    primaryState: .waitingInput,
                    lifecycle: .alive,
                    stateSince: "2026-12-25T11:05:00.000Z",
                    lastSeenAt: "2026-12-25T11:05:00.000Z",
                    pendingBlockers: [
                        MonitorPendingBlocker(blockerId: "b1", kind: "approval", summary: "B1"),
                        MonitorPendingBlocker(blockerId: "b2", kind: "approval", summary: "B2")
                    ],
                    metadata: .init(cwd: repoA.path, title: "Q0 Urgent")
                )
            ]
        )
        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-25T11:05:00.000Z", sessions: [urgentPreempt, q1, q2, q3]))
        XCTAssertEqual(store.attentionQueue.first?.id, "claude:q0-urgent")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q0-urgent", "New top-priority entry must preempt round-robin cycle")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q1")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q2")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q3")
        XCTAssertEqual(store.activateNextAttentionSession()?.id, "claude:q0-urgent", "Cycle wraps back to index 0")
    }

    // =========================================================================
    // MARK: - Journey 3: MenuBar Popover, Keyboard Nav, Quick Command Drawer & Light Strip
    // =========================================================================

    @MainActor
    func testMenuBarPopoverPinningKeyboardNavAndStaleProjectFilter() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "e2e-j3-popover")
        let repoA = dir.appendingPathComponent("alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        let projA = DeckProject(path: repoA.path)
        let projB = DeckProject(path: repoB.path)

        let router = InteractiveHostRouter()
        let resolver = InteractiveHostResolver { [repoA, repoB] snapshot, _ in
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                if agg.sessionId == "claude:p1" {
                    map[agg.sessionId] = .t3(T3ThreadIdentity(threadId: "t3-p1", workspaceRoot: repoA.path))
                } else {
                    map[agg.sessionId] = .cursor(workspacePath: repoB.path)
                }
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [projA, projB])),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router,
            readStateStore: InMemorySessionReadStateStore()
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:p1", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Urgent T3", updatedAt: "2026-12-25T12:00:00.000Z"),
                TestSupport.aggregate(id: "codex:p2", harness: .codex, state: .working, cwd: repoB.path, title: "Working Secondary", updatedAt: "2026-12-25T11:59:00.000Z")
            ]
        ))

        let backend = InteractiveDismissBackend()
        let permissions = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .granted, notifications: .granted),
            signingStatus: .adHoc,
            probes: DeckPermissionProbes(
                checkAccessibility: { true },
                hasBundleIdentifier: { true },
                checkNotifications: { $0(.granted) }
            )
        )
        let updater = AppUpdater.live(onTerminateForInstall: {})
        var preparedCommands: [(String, String)] = []
        var visibilityLog: [Bool] = []

        let menuBar = MenuBarController(
            store: store,
            permissions: permissions,
            updater: updater,
            actions: .init(
                openDashboard: {},
                openQuickSwitcher: {},
                inspectSession: { _ in },
                prepareCommand: { session, prompt in
                    preparedCommands.append((session.id, prompt))
                },
                openSettings: { _ in },
                openUpdates: { _ in },
                openLighting: {},
                quit: {}
            ),
            monitorBackend: backend
        )
        defer { menuBar.shutdown() }
        menuBar.onVisibilityChanged = { visibilityLog.append($0) }

        // Open popover
        menuBar.openPanel()
        XCTAssertTrue(menuBar.isPanelVisible)
        XCTAssertEqual(backend.totalActiveCount, 3)
        XCTAssertEqual(visibilityLog, [true])

        let popoverPanel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? NonActivatingFloatingPanel }
                .first { $0.configuration == .menuBarPopover && $0.isVisible }
        )

        // Pin via ⌘P -> outside click and workspace switch MUST NOT dismiss
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command], characters: "p", windowNumber: popoverPanel.windowNumber))
        XCTAssertTrue(menuBar.isPinned)
        backend.fireGlobalMouseDown()
        backend.fireWorkspaceActivation(pid: 99_999)
        await Task.yield()
        XCTAssertTrue(menuBar.isPanelVisible, "Pinned popover must resist outside clicks and app switches")

        // Navigate with ↓ -> focuses first partitioned item ("claude:p1"), ↓ -> "codex:p2", ↑ -> "claude:p1"
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_DownArrow), windowNumber: popoverPanel.windowNumber))
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_DownArrow), windowNumber: popoverPanel.windowNumber))
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_UpArrow), windowNumber: popoverPanel.windowNumber))

        // Open Quick Command Drawer via ⌘K on focused T3 session -> Esc #1 closes drawer (popover stays open!)
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command], characters: "k", windowNumber: popoverPanel.windowNumber))
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Escape), windowNumber: popoverPanel.windowNumber))
        XCTAssertTrue(menuBar.isPanelVisible, "First Esc must close quick command drawer without closing popover")

        // Tab cycles filter to .attention -> Esc #1 resets filter (popover stays open!) -> Esc #2 closes popover
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Tab), windowNumber: popoverPanel.windowNumber))
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Escape), windowNumber: popoverPanel.windowNumber))
        XCTAssertTrue(menuBar.isPanelVisible, "Esc with active filter resets filter before dismissing popover")

        // Unpin via ⌘P, press Enter on focused item -> opens session and auto-dismisses unpinned popover
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command], characters: "p", windowNumber: popoverPanel.windowNumber))
        XCTAssertFalse(menuBar.isPinned)
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Return), windowNumber: popoverPanel.windowNumber))
        XCTAssertFalse(menuBar.isPanelVisible, "Enter on unpinned popover opens session and dismisses")
        XCTAssertEqual(backend.totalActiveCount, 0)
        await TestSupport.waitUntil { !router.snapshotJumpedSessionIDs().isEmpty }
        XCTAssertEqual(router.snapshotJumpedSessionIDs().last, "claude:p1")

        // Reopen -> Esc directly dismisses cleanly
        menuBar.openPanel()
        XCTAssertTrue(menuBar.isPanelVisible)
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Escape), windowNumber: popoverPanel.windowNumber))
        XCTAssertFalse(menuBar.isPanelVisible)
        XCTAssertEqual(backend.totalActiveCount, 0)

        // Verify stale project filter parity: keyboard ↑/↓/focusedSession matches rendered partitioned items
        let standaloneInteraction = PopoverInteractionModel()
        store.registerSurface(standaloneInteraction)
        standaloneInteraction.selectedProjectID = UUID() // Stale project ID no longer in store.allProjects
        XCTAssertNil(standaloneInteraction.effectiveProjectID(in: store))
        let rendered = standaloneInteraction.partitionItems(in: store)
        XCTAssertEqual((rendered.attention + rendered.secondary).map(\.id), ["claude:p1", "codex:p2"])
        standaloneInteraction.moveFocus(by: 1, store: store)
        XCTAssertEqual(standaloneInteraction.focusedSession(in: store)?.id, "claude:p1")
        standaloneInteraction.moveFocus(by: 1, store: store)
        XCTAssertEqual(standaloneInteraction.focusedSession(in: store)?.id, "codex:p2")
        standaloneInteraction.moveFocus(by: -1, store: store)
        XCTAssertEqual(standaloneInteraction.focusedSession(in: store)?.id, "claude:p1")
        XCTAssertTrue(preparedCommands.isEmpty)
    }

    @MainActor
    func testQuickCommandPrepareAndConfirmationPanelFullLifecycle() async throws {
        let dir = try makeTempDir(prefix: "e2e-j3-confirm")
        let repo = dir.appendingPathComponent("confirm-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let project = DeckProject(path: repo.path)

        let router = InteractiveHostRouter()
        let performer = InteractiveHostActionPerformer(hostKind: .t3, isAvailable: true)
        let resolver = InteractiveHostResolver { [repo] snapshot, _ in
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                map[agg.sessionId] = .t3(T3ThreadIdentity(threadId: "t3-thread-1", workspaceRoot: repo.path, environmentId: "env-1"))
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [project])),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router,
            readStateStore: InMemorySessionReadStateStore(),
            actionPerformers: [performer]
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:10:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:t3-1", harness: .claude, state: .waitingInput, cwd: repo.path, title: "Confirm Target")
            ]
        ))

        let backend = InteractiveDismissBackend()
        let ownPID: pid_t = 4444
        let controller = CommandConfirmationPanelController(
            store: store,
            monitorBackend: backend,
            currentProcessIdentifier: { ownPID }
        )

        // 1. Prepare -> present -> Esc cancels intent & dismisses
        store.prepareSend("Check test status")
        let intent1 = try XCTUnwrap(store.commandGateSlice.intent)
        controller.present(intent: intent1)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handleKeyEquivalent(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(store.commandGateSlice.intent)
        XCTAssertEqual(backend.totalActiveCount, 0)

        // 2. Prepare -> present -> ⌘↩ confirms & dispatches to performer + routes to T3 thread
        store.prepareSend("Ship verified patch")
        let intent2 = try XCTUnwrap(store.commandGateSlice.intent)
        controller.present(intent: intent2)
        XCTAssertTrue(controller.handleKeyEquivalent(keyCode: UInt16(kVK_Return), modifiers: [.command]))
        XCTAssertFalse(controller.isVisible)
        await TestSupport.waitUntil { !store.commandGateSlice.isSending && !store.commandGateSlice.recentActions.isEmpty }
        XCTAssertEqual(performer.snapshotPerformedIntents().map(\.prompt), ["Ship verified patch"])
        XCTAssertEqual(router.snapshotJumpedT3Threads(), ["t3-thread-1"])
        XCTAssertEqual(store.commandGateSlice.recentActions.first?.succeeded, true)

        // 3. Prepare -> present -> workspace switch (foreign PID) auto-dismisses & cancels intent
        store.prepareSend("Cancel on switch")
        let intent3 = try XCTUnwrap(store.commandGateSlice.intent)
        controller.present(intent: intent3)
        backend.fireWorkspaceActivation(pid: ownPID)
        await Task.yield()
        XCTAssertTrue(controller.isVisible)
        XCTAssertNotNil(store.commandGateSlice.intent)

        backend.fireWorkspaceActivation(pid: 8888)
        await Task.yield()
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(store.commandGateSlice.intent)
        XCTAssertEqual(backend.totalActiveCount, 0)

        // 4. Prepare -> present -> outside click cancels intent & dismisses
        store.prepareSend("Cancel on outside click")
        let intent4 = try XCTUnwrap(store.commandGateSlice.intent)
        controller.present(intent: intent4)
        let panelFrame = NSRect(x: 400, y: 400, width: 500, height: 360)
        XCTAssertFalse(controller.handleOutsideClick(atScreenPoint: NSPoint(x: 450, y: 450), panelFrame: panelFrame))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handleOutsideClick(atScreenPoint: NSPoint(x: 50, y: 50), panelFrame: panelFrame))
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(store.commandGateSlice.intent)
    }

    func testMenuBarLightDisabledRuleFallthroughAndStyleToggles() {
        var lighting = AmbientLightingConfig.standard
        var errorRule = lighting.rule(for: .error)
        errorRule.enabled = false
        lighting.setRule(errorRule, for: .error)

        // Disabled higher-priority .error falls through to enabled .waitingInput for BOTH lightBar & badge tone!
        let fallthroughSig = MenuBarStatusSignature(
            running: 2,
            pending: 3,
            errors: 1,
            finished: 1,
            hasSyncError: false,
            style: .smartCount,
            lightBarEnabled: true,
            ambientActive: false,
            lighting: lighting
        )
        XCTAssertEqual(StatusBarIconSurface.tone(for: fallthroughSig), .waiting)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: fallthroughSig), " 3")
        XCTAssertEqual(fallthroughSig.lightBar?.rule.color, lighting.rule(for: .waitingInput).color)

        // Disable ALL active rules -> lightBar becomes nil, icon/badge falls back to highest-priority active state (.error)
        for key in [AmbientStateKey.waitingInput, .finished, .working] {
            var rule = lighting.rule(for: key)
            rule.enabled = false
            lighting.setRule(rule, for: key)
        }
        let allDisabledSig = MenuBarStatusSignature(
            running: 2,
            pending: 3,
            errors: 1,
            finished: 1,
            hasSyncError: false,
            style: .smartCount,
            lightBarEnabled: true,
            ambientActive: false,
            lighting: lighting
        )
        XCTAssertNil(allDisabledSig.lightBar)
        XCTAssertEqual(StatusBarIconSurface.tone(for: allDisabledSig), .error)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: allDisabledSig), " 1")

        // Style toggles across all 3 orthogonal MenuBarDisplayStyle cases x lightBarEnabled combinations
        for style in MenuBarDisplayStyle.allCases {
            for lightBarEnabled in [false, true] {
                let sig = MenuBarStatusSignature(
                    running: 2,
                    pending: 0,
                    errors: 0,
                    finished: 0,
                    hasSyncError: false,
                    style: style,
                    lightBarEnabled: lightBarEnabled,
                    ambientActive: false,
                    lighting: .standard
                )
                XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: sig), style.showsCount ? " 2" : "")
                XCTAssertEqual(sig.lightBar != nil, lightBarEnabled)
                let icon = StatusBarIconSurface.makeIcon(for: sig, lightVisible: lightBarEnabled)
                XCTAssertGreaterThan(icon.size.width, 0)
                XCTAssertEqual(icon.isTemplate, !style.showsDot)
            }
        }
    }

    // =========================================================================
    // MARK: - Journey 4: Quick Switcher Interactive Flow
    // =========================================================================

    @MainActor
    func testQuickSwitcherEndToEndSearchNavJumpReopenAndEscDismiss() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "e2e-j4-qs")
        let repoA = dir.appendingPathComponent("alpha", isDirectory: true)
        let repoB = dir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)

        let router = InteractiveHostRouter()
        let resolver = InteractiveHostResolver { [repoA, repoB] snapshot, _ in
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                switch agg.sessionId {
                case "claude:alpha-1":
                    map[agg.sessionId] = .cursor(workspacePath: repoA.path)
                case "codex:alpha-2":
                    map[agg.sessionId] = .vscode(workspacePath: repoA.path)
                case "agy:beta-statusonly":
                    map[agg.sessionId] = .statusOnly(kind: .observer)
                default:
                    map[agg.sessionId] = .cursor(workspacePath: repoB.path)
                }
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [DeckProject(path: repoA.path), DeckProject(path: repoB.path)])),
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router,
            readStateStore: InMemorySessionReadStateStore()
        )
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T13:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:alpha-1", harness: .claude, state: .waitingInput, cwd: repoA.path, title: "Alpha First", updatedAt: "2026-12-25T13:02:00.000Z"),
                TestSupport.aggregate(id: "codex:alpha-2", harness: .codex, state: .finished, cwd: repoA.path, title: "Alpha Second", updatedAt: "2026-12-25T13:01:00.000Z"),
                TestSupport.aggregate(id: "agy:beta-statusonly", harness: .agy, state: .working, cwd: repoB.path, title: "Beta Observer", updatedAt: "2026-12-25T13:00:00.000Z")
            ]
        ))

        let backend = InteractiveDismissBackend()
        let controller = QuickSwitcherPanelController(
            store: store,
            monitorBackend: backend,
            currentProcessIdentifier: { 7777 }
        )
        defer { controller.close() }

        // 1. Open -> capture panel & NSHostingController identity
        controller.show()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.focusTrigger, 1)
        XCTAssertEqual(controller.model.query, "")
        XCTAssertEqual(backend.totalActiveCount, 3)

        let qsPanel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? NonActivatingFloatingPanel }
                .first { $0.configuration == .spotlightUtility && $0.isVisible }
        )
        let initialHostingController = try XCTUnwrap(qsPanel.contentViewController)

        // 2. Search query filter -> narrows strictly to "Alpha" sessions
        controller.model.query = "alpha"
        XCTAssertEqual(controller.model.results.map(\.id), ["claude:alpha-1", "codex:alpha-2"])
        XCTAssertEqual(controller.model.selectedSessionID, "claude:alpha-1")

        // 3. Keyboard ↓ -> selects "codex:alpha-2", ↑ -> back to "claude:alpha-1", ↓ -> "codex:alpha-2"
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_DownArrow), windowNumber: qsPanel.windowNumber))
        XCTAssertEqual(controller.model.selectedSessionID, "codex:alpha-2")
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_UpArrow), windowNumber: qsPanel.windowNumber))
        XCTAssertEqual(controller.model.selectedSessionID, "claude:alpha-1")
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_DownArrow), windowNumber: qsPanel.windowNumber))
        XCTAssertEqual(controller.model.selectedSessionID, "codex:alpha-2")

        // 4. Enter -> immediately dismisses, jumps via HostRouter, acknowledges finished session
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Return), windowNumber: qsPanel.windowNumber))
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(backend.totalActiveCount, 0)
        await TestSupport.waitUntil { router.snapshotJumpedSessionIDs().contains("codex:alpha-2") }
        XCTAssertFalse(try XCTUnwrap(store.sessions.first(where: { $0.id == "codex:alpha-2" })).hasUnseenFinished)

        // 5. Reopen -> focusTrigger increments cleanly, search resets, same rootView hosting controller preserved!
        controller.show()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.focusTrigger, 2)
        XCTAssertEqual(controller.model.query, "")
        XCTAssertEqual(controller.model.results.count, 3)
        XCTAssertTrue(qsPanel.contentViewController === initialHostingController, "Reopening QuickSwitcher must preserve rootView hosting controller")

        // 6. Status-only session stays open with hint on Enter
        controller.model.query = "Observer"
        XCTAssertEqual(controller.model.selectedSessionID, "agy:beta-statusonly")
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Return), windowNumber: qsPanel.windowNumber))
        await TestSupport.waitUntil { controller.model.statusHint != nil }
        XCTAssertTrue(controller.isVisible, "Status-only session must keep panel open and show statusOnlyHint")
        XCTAssertTrue(controller.model.statusHint?.contains(DeckHost.statusOnlyHint) == true)

        // 7. Esc dismisses cleanly and removes all monitors
        XCTAssertNil(backend.fireLocalKeyDown(keyCode: UInt16(kVK_Escape), windowNumber: qsPanel.windowNumber))
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(backend.totalActiveCount, 0)
    }

    // =========================================================================
    // MARK: - Journey 5: Lighting & Commands Draft Editors + Persistence Round-Trip
    // =========================================================================

    @MainActor
    func testDraftEditorsCoalescingExternalProtectionAndPersistenceRoundTripWithLegacyMade90Key() async throws {
        let dir = try makeTempDir(prefix: "e2e-j5-persist")
        let asyncPrefsURL = dir.appendingPathComponent("async-preferences.json")
        let syncPrefsURL = dir.appendingPathComponent("sync-preferences.json")

        let asyncPersistence = PreferenceStore(url: asyncPrefsURL, writeMode: .asynchronous)
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: asyncPersistence,
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )

        // 1. MADE90 Lighting draft: rapid edits coalesce + external sync does NOT clobber active draft
        var made90Commits = 0
        let made90Draft = DebouncedPreferenceDraft<AmbientLightingConfig>(
            initialValue: store.preferences.lighting,
            debounceInterval: .milliseconds(60),
            normalize: { $0.normalized() },
            onCommit: { updated in
                made90Commits += 1
                _ = store.edit(.updateLighting(updated))
            }
        )

        made90Draft.stage { $0.brightness = 0.55 }
        made90Draft.stage { $0.brightness = 0.65 }
        made90Draft.stage {
            $0.brightness = 0.75
            $0.keyMatrixEnabled = true
            $0.keyMatrixBackgroundColor = "171412"
            var workRule = $0.rule(for: .working)
            workRule.color = "00AAFF"
            workRule.style = .flowRight
            $0.setRule(workRule, for: .working)
        }
        XCTAssertTrue(made90Draft.isDirty)
        XCTAssertTrue(made90Draft.hasPendingSave)
        XCTAssertEqual(made90Commits, 0)

        // External store tick updates lighting differently while user is actively editing -> must NOT clobber draft!
        var externalLighting = AmbientLightingConfig.standard
        externalLighting.brightness = 0.40
        made90Draft.syncExternal(externalLighting)
        XCTAssertEqual(made90Draft.value.brightness, 0.75, "External sync must never clobber active draft")
        XCTAssertTrue(made90Draft.isDirty)

        await TestSupport.waitUntil(timeout: .seconds(1)) { made90Commits == 1 }
        XCTAssertEqual(made90Commits, 1, "Rapid edits must coalesce into a single commit")
        XCTAssertFalse(made90Draft.isDirty)
        XCTAssertEqual(store.preferences.lighting.brightness, 0.75, accuracy: 0.001)
        XCTAssertEqual(store.preferences.lighting.rule(for: .working).color, "00AAFF")
        XCTAssertTrue(store.preferences.lighting.keyMatrixEnabled)

        // 2. MenuBar Lighting draft + immediate flush()
        var menuBarCommits = 0
        let menuBarDraft = DebouncedPreferenceDraft<AmbientLightingConfig>(
            initialValue: store.preferences.menuBarLighting,
            debounceInterval: .seconds(5),
            normalize: { $0.normalized() },
            onCommit: { updated in
                menuBarCommits += 1
                _ = store.edit(.updateMenuBarLighting(updated))
            }
        )
        menuBarDraft.stage {
            $0.brightness = 0.68
            LightingTransitionPreset.extraSoft.apply(to: &$0)
        }
        XCTAssertTrue(menuBarDraft.flush())
        XCTAssertFalse(menuBarDraft.flush(), "Second flush on clean draft must be a no-op")
        XCTAssertEqual(menuBarCommits, 1)
        XCTAssertEqual(store.preferences.menuBarLighting.brightness, 0.68, accuracy: 0.001)
        XCTAssertEqual(store.preferences.menuBarLighting.urgentTransitionSeconds, 0.26, accuracy: 0.001)

        // 3. Commands preset draft editor + flush()
        let firstCmd = try XCTUnwrap(store.preferences.commands.first)
        struct CommandDraft: Equatable {
            var title: String
            var prompt: String
        }
        var cmdCommits = 0
        let cmdDraft = DebouncedPreferenceDraft<CommandDraft>(
            initialValue: CommandDraft(title: firstCmd.title, prompt: firstCmd.prompt),
            debounceInterval: .seconds(5),
            onCommit: { updated in
                cmdCommits += 1
                _ = store.edit(.commandTitle(firstCmd.id, updated.title))
                _ = store.edit(.commandPrompt(firstCmd.id, updated.prompt))
            }
        )
        cmdDraft.stage { $0.title = "Deep Review" }
        cmdDraft.stage { $0.prompt = "Audit edge cases and regression parity." }
        XCTAssertTrue(cmdDraft.flush())
        XCTAssertEqual(cmdCommits, 1)

        // 4. Explicit DeckKeyCode bindings & anchors (verifying legacy integer wire compatibility with Made90Key)
        let anchor = DeckAnchor(
            label: "Numpad1Anchor",
            target: .workspace(path: dir.path, preferredHost: .t3),
            shortcut: try XCTUnwrap(HotkeyShortcut.functionKey(13)),
            indicatorKeyMode: .explicit(.numpad1)
        )
        XCTAssertTrue(store.edit(.upsertAnchor(anchor)))
        XCTAssertTrue(store.edit(.setAttentionIndicatorMode(.explicit(.f12))))

        // Flush async PreferenceStore to disk and reload from disk
        store.flushPersistence()
        let rawJSON = try String(contentsOf: asyncPrefsURL, encoding: .utf8)
        XCTAssertTrue(
            rawJSON.contains("\"made90IndicatorKey\" : \(Made90Key.numpad1.rawValue)"),
            "DeckKeyCode must encode as legacy Made90Key integer rawValue (\(Made90Key.numpad1.rawValue))"
        )
        XCTAssertTrue(
            rawJSON.contains("\"attentionQueueIndicatorKey\" : \(Made90Key.f12.rawValue)"),
            "Attention indicator key must encode as legacy Made90Key integer rawValue (\(Made90Key.f12.rawValue))"
        )

        let reloadedAsync = PreferenceStore(url: asyncPrefsURL, writeMode: .synchronous).load(defaultProject: nil)
        XCTAssertNil(reloadedAsync.warning)
        XCTAssertEqual(reloadedAsync.value.lighting, store.preferences.lighting)
        XCTAssertEqual(reloadedAsync.value.menuBarLighting, store.preferences.menuBarLighting)
        XCTAssertEqual(reloadedAsync.value.commands.first?.title, "Deep Review")
        XCTAssertEqual(reloadedAsync.value.commands.first?.prompt, "Audit edge cases and regression parity.")
        XCTAssertEqual(reloadedAsync.value.anchors.first?.indicatorKeyMode, .explicit(.numpad1))
        XCTAssertEqual(reloadedAsync.value.hotkeyBindings.attentionQueueIndicatorMode, .explicit(.f12))

        // 5. Synchronous PreferenceStore round-trip
        let syncStore = PreferenceStore(url: syncPrefsURL, writeMode: .synchronous)
        try syncStore.saveSynchronously(store.preferences)
        let reloadedSync = syncStore.load(defaultProject: nil)
        XCTAssertNil(reloadedSync.warning)
        XCTAssertEqual(reloadedSync.value, reloadedAsync.value)

        // 6. Legacy pre-refactor (a5525fc) JSON round-trip: integer Made90Key, followSlot, legacy state keys, omitted menuBarLighting
        let legacyURL = dir.appendingPathComponent("legacy-a5525fc.json")
        let legacyJSON = """
        {
          "followSlot": 0,
          "globalHotkeys": true,
          "hotkeyBindings": {
            "attentionQueueIndicatorMode": "explicit",
            "attentionQueueIndicatorKey": \(Made90Key.numpad9.rawValue)
          },
          "anchors": [
            {
              "id": "\(UUID().uuidString)",
              "label": "LegacyAnchor",
              "target": { "kind": "workspace", "path": "\(dir.path)", "preferredHost": "t3" },
              "made90IndicatorMode": "explicit",
              "made90IndicatorKey": \(Made90Key.f1.rawValue)
            }
          ],
          "lighting": {
            "brightness": 0.85,
            "priorityOrder": ["error", "waiting", "done", "running", "idle"],
            "rules": {
              "running": {
                "enabled": true, "color": "112233", "style": "steady",
                "periodSeconds": 2.0, "minBrightness": 0.2, "maxBrightness": 0.9,
                "flashCount": 2, "flashOnSeconds": 0.3, "flashGapSeconds": 0.2
              }
            }
          }
        }
        """
        try legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)
        let loadedLegacy = PreferenceStore(url: legacyURL, writeMode: .synchronous).load(defaultProject: nil)
        XCTAssertNil(loadedLegacy.warning)
        XCTAssertTrue(loadedLegacy.value.ambientEnabled)
        XCTAssertEqual(loadedLegacy.value.hotkeyBindings.attentionQueueIndicatorMode, .explicit(.numpad9))
        XCTAssertEqual(loadedLegacy.value.anchors.first?.indicatorKeyMode, .explicit(.f1))
        XCTAssertEqual(loadedLegacy.value.lighting.rule(for: .working).color, "112233")
        XCTAssertEqual(loadedLegacy.value.menuBarLighting, loadedLegacy.value.lighting, "Omitted menuBarLighting must inherit migrated lighting")
    }

    // =========================================================================
    // MARK: - Journey 6: Settings, Hotkeys, Permissions & HarnessCatalog Sync
    // =========================================================================

    @MainActor
    func testSettingsNavigationHotkeysPermissionsAndHarnessCatalogRuntimeSync() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "e2e-j6-settings")
        let repo = dir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: InMemoryPreferenceStore(initial: DeckPreferences(projects: [DeckProject(path: repo.path)])),
            defaultProject: nil,
            readStateStore: InMemorySessionReadStateStore()
        )

        // 1. SettingsPane ⌘1–⌘8 all 8 panes + SettingsSearchIndex + SettingsWindowController lifecycle
        XCTAssertEqual(SettingsPane.allCases.count, 8)
        XCTAssertEqual(SettingsPane.allCases.map(\.shortcutNumber), Array(1...8))

        let nav = SettingsNavigationState()
        for pane in SettingsPane.allCases {
            nav.navigate(to: pane, highlight: "entry-\(pane.shortcutNumber)")
            XCTAssertEqual(nav.selectedPane, pane)
            XCTAssertEqual(nav.highlightedEntryID, "entry-\(pane.shortcutNumber)")
        }

        let t3SearchIncluded = SettingsSearchIndex.search("t3", includeT3: true)
        let t3SearchExcluded = SettingsSearchIndex.search("t3", includeT3: false)
        XCTAssertTrue(t3SearchIncluded.contains(where: { $0.id == "watch-all-t3" }))
        XCTAssertFalse(t3SearchExcluded.contains(where: { $0.id == "watch-all-t3" }))

        let customHarness = try XCTUnwrap(DeckHarness(rawValue: "myagent"))
        let customCatalog = HarnessCatalog(definitions: [
            HarnessDefinition(id: customHarness, displayName: "MyAgent", shortLabel: "MYA", setupHint: nil, launch: nil, hostMetadata: .observerDefault)
        ])
        let customSearch = SettingsSearchIndex.search("myagent", includeT3: true, catalog: customCatalog)
        XCTAssertEqual(customSearch.map(\.id), ["harness-onboarding"])

        let hotkeyBackend = InteractiveHotkeyBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: hotkeyBackend)
        let permissionsClock = InteractiveClock()
        let axGranted = AtomicBox(false)
        let notifCalls = AtomicBox(0)
        let notifCompletions = AtomicBox<[@Sendable (DeckPermissionStatus) -> Void]>([])
        let permissions = DeckPermissionsMonitor(
            initialSnapshot: DeckPermissionSnapshot(accessibility: .notDetermined, notifications: .notDetermined),
            signingStatus: .adHoc,
            coalescingInterval: 0.25,
            now: { permissionsClock.now() },
            probes: DeckPermissionProbes(
                checkAccessibility: { axGranted.get() },
                hasBundleIdentifier: { true },
                checkNotifications: { completion in
                    notifCalls.mutate { $0 += 1 }
                    notifCompletions.mutate { $0.append(completion) }
                }
            )
        )
        let isolatedRuntime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: .init(destinationDirectory: dir.appendingPathComponent("settings-runtime", isDirectory: true)),
                homeDir: dir.path,
                probeLoginShellPath: false
            )
        )
        let onboarding = HarnessOnboardingController(
            service: isolatedRuntime.makeSetupService(options: .init(isolateEnvironment: true, pathEnvOverride: ""))
        )
        let updater = AppUpdater.live(onTerminateForInstall: {})
        let settingsController = SettingsWindowController(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            harnessOnboarding: onboarding,
            updater: updater,
            onOpenLighting: {}
        )
        // Navigate via SettingsWindowController across panes and close cleanly
        settingsController.open(pane: .automation, highlight: "global-hotkeys")
        settingsController.open(pane: .permissions)
        settingsController.close()

        // 2. HotkeyCenter record -> bind -> single sync() -> conflict -> Layer-3 revert -> clear
        store.preferencesChanged = { [weak hotkeyCenter] in
            hotkeyCenter?.sync()
        }

        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        let f14 = try XCTUnwrap(HotkeyShortcut.functionKey(14))
        let f15 = try XCTUnwrap(HotkeyShortcut.functionKey(15))
        let f16 = try XCTUnwrap(HotkeyShortcut.functionKey(16))

        // Interactive recording: reject bare 'A', then accept F13 with single sync()
        var recordedOutcome: HotkeyBindOutcome?
        let syncBeforeRecord = hotkeyCenter.syncExecutionCount
        hotkeyCenter.beginRecording(for: .quickSwitcher) { _, outcome in
            recordedOutcome = outcome
        }
        XCTAssertTrue(hotkeyCenter.isRecordingSuspended)
        XCTAssertEqual(hotkeyBackend.suspendCount, 1)
        XCTAssertNotNil(hotkeyBackend.keyDownHandler)

        XCTAssertTrue(hotkeyBackend.simulateKeyDown(HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_ANSI_A))))
        XCTAssertNotNil(hotkeyCenter.recordingRejection(for: .quickSwitcher))
        XCTAssertEqual(hotkeyCenter.activeRecordingTarget, .quickSwitcher)

        XCTAssertTrue(hotkeyBackend.simulateKeyDown(HotkeyRecordedKeyEvent(keyCode: f13.keyCode, specialFunctionNumber: 13)))
        XCTAssertEqual(recordedOutcome, .bound(f13))
        XCTAssertFalse(hotkeyCenter.isRecordingSuspended)
        XCTAssertEqual(hotkeyBackend.resumeCount, 1)
        XCTAssertNil(hotkeyBackend.keyDownHandler)
        XCTAssertEqual(hotkeyCenter.syncExecutionCount - syncBeforeRecord, 1, "Single bind must execute exactly 1 sync()")
        XCTAssertEqual(store.preferences.hotkeyBindings.quickSwitcher, f13)

        // Dispatch press -> fires onSummonQuickSwitcher
        var summoned = 0
        hotkeyCenter.onSummonQuickSwitcher = { summoned += 1 }
        let qsToken = try XCTUnwrap(hotkeyCenter.activeTargetsByToken.first(where: { $0.value == .quickSwitcher })?.key)
        hotkeyBackend.simulateHotKeyPress(token: qsToken)
        XCTAssertEqual(summoned, 1)

        // Layer 1 duplicate conflict
        let dupOutcome = hotkeyCenter.bind(f13, to: .toggleDashboard)
        guard case .rejected(.inAppDuplicate(.quickSwitcher, _)) = dupOutcome else {
            return XCTFail("Expected inAppDuplicate, got \(dupOutcome)")
        }

        // Layer 1 reserved app menu shortcut (⌘Q)
        let cmdQ = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command])
        let menuOutcome = hotkeyCenter.bind(cmdQ, to: .toggleDashboard)
        guard case .rejected(.reservedAppMenuShortcut) = menuOutcome else {
            return XCTFail("Expected reservedAppMenuShortcut, got \(menuOutcome)")
        }

        // Layer 2 system symbolic hotkey conflict
        hotkeyBackend.symbolicHotKeys = [SystemSymbolicHotKey(keyCode: f14.keyCode, carbonModifiers: 0, enabled: true)]
        let symOutcome = hotkeyCenter.bind(f14, to: .toggleDashboard)
        guard case .rejected(.systemSymbolicHotKey) = symOutcome else {
            return XCTFail("Expected systemSymbolicHotKey, got \(symOutcome)")
        }

        // Layer 3 Carbon registration failure -> reverts persisted preference while keeping issue badge
        let syncBeforeBindF15 = hotkeyCenter.syncExecutionCount
        XCTAssertEqual(hotkeyCenter.bind(f15, to: .toggleDashboard), .bound(f15))
        XCTAssertEqual(hotkeyCenter.syncExecutionCount - syncBeforeBindF15, 1, "Direct bind must execute exactly 1 sync()")

        hotkeyBackend.failingCombos[f16.combo] = OSStatus(eventHotKeyExistsErr)
        let carbonFail = hotkeyCenter.bind(f16, to: .toggleDashboard)
        guard case .rejected(.carbonRegistrationFailed(let status, _)) = carbonFail else {
            return XCTFail("Expected carbonRegistrationFailed, got \(carbonFail)")
        }
        XCTAssertEqual(status, Int32(eventHotKeyExistsErr))
        XCTAssertEqual(store.preferences.hotkeyBindings.toggleDashboard, f15, "Layer-3 failure must revert persisted binding to previous shortcut")
        XCTAssertNotNil(hotkeyCenter.issuesByTarget[.toggleDashboard])

        // Clear binding executes exactly 1 sync()
        let syncBeforeClear = hotkeyCenter.syncExecutionCount
        XCTAssertEqual(hotkeyCenter.bind(nil, to: .toggleDashboard), .unbound)
        XCTAssertEqual(hotkeyCenter.syncExecutionCount - syncBeforeClear, 1, "Clearing a binding must execute exactly 1 sync()")
        XCTAssertNil(store.preferences.hotkeyBindings.toggleDashboard)

        // 3. DeckPermissionsMonitor unified evaluation & force: true refresh
        permissions.refresh(force: true)
        let callsAfterForce = notifCalls.get()
        permissionsClock.advance(by: 0.05)
        permissions.refresh(force: false) // coalesced
        XCTAssertEqual(notifCalls.get(), callsAfterForce)

        axGranted.set(true)
        permissions.refresh(force: true) // bypasses coalescing
        XCTAssertEqual(notifCalls.get(), callsAfterForce + 1)
        XCTAssertEqual(permissions.snapshot.accessibility, .granted)
        notifCompletions.get().last?(.granted)
        await Task.yield()
        XCTAssertEqual(permissions.snapshot.notifications, .granted)

        XCTAssertTrue(store.edit(.notifications(true)))
        XCTAssertEqual(permissions.requirementsSummary(for: store).missingCount, 0)

        // 4. HarnessCatalog runtime sync via real AgentMonitorRuntime.prepareAsync() + store.updateHarnessCatalog(_:)
        let runtimeDest = dir.appendingPathComponent("runtime", isDirectory: true)
        let runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: AgentMonitorRuntimeSync(destinationDirectory: runtimeDest),
                homeDir: dir.path,
                probeLoginShellPath: false
            )
        )
        let prepared = try await runtime.prepareAsync()
        XCTAssertFalse(prepared.harnessCatalog.definitions.isEmpty, "Bundled Vendor/agent-monitor catalog must load non-empty harness definitions")

        store.updateHarnessCatalog(customCatalog)
        XCTAssertEqual(store.surfaceSnapshot.harnessCatalog, customCatalog)
        XCTAssertEqual(store.dashboardSurface.snapshot.harnessCatalog.shortLabel(for: customHarness), "MYA")
        store.updateHarnessCatalog(prepared.harnessCatalog)
        XCTAssertEqual(store.surfaceSnapshot.harnessCatalog, prepared.harnessCatalog)
    }

    // =========================================================================
    // MARK: - Journey 7: Live Node Monitor + Async Host Resolution + Read-State Sync
    // =========================================================================

    @MainActor
    func testLiveNodeMonitorAsyncHostResolutionReadStateFlushAndZeroOrphans() async throws {
        guard let realNode = NodeRuntimeResolver.resolve(probeLoginShellPath: false) else {
            throw XCTSkip("Node.js >= 22.5 not available in environment")
        }

        let dir = try makeTempDir(prefix: "e2e-j7-live-node")
        let fakeHome = dir.appendingPathComponent("home", isDirectory: true)
        let runtimeDest = dir.appendingPathComponent("runtime", isDirectory: true)
        let repo = dir.appendingPathComponent("live-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        // Private 0700 socket directory under /tmp to stay well within macOS 104-byte sockaddr_un limit
        let socketDir = URL(fileURLWithPath: "/tmp/ad-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: socketDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: socketDir) }
        let socketURL = socketDir.appendingPathComponent("ingest.sock")

        let runtime = AgentMonitorRuntime(
            configuration: .init(
                runtimeSync: AgentMonitorRuntimeSync(destinationDirectory: runtimeDest),
                homeDir: fakeHome.path,
                nodeOverride: realNode,
                probeLoginShellPath: false
            )
        )
        let service = runtime.makeMonitorService(options: .init(
            socketPath: socketURL.path,
            watchedHarnesses: [],
            scanIntervalMilliseconds: 250,
            initialRestartBackoff: .milliseconds(200),
            maxRestartBackoff: .seconds(1),
            enableT3AcpScan: false
        ))

        let prefsURL = dir.appendingPathComponent("preferences.json")
        let readStateStore = FileSessionReadStateStore(preferencesURL: prefsURL)
        let resolver = InteractiveHostResolver { snapshot, _ in
            var map: [String: DeckHost] = [:]
            for agg in snapshot.sessions {
                map[agg.sessionId] = .cursor(workspacePath: agg.preferredWorkspacePath)
            }
            return ResolvedSnapshotHosts(hostsBySessionID: map)
        }

        let store = DeckStore(
            monitor: service,
            t3Host: .noop(availability: .unavailable),
            persistence: PreferenceStore(url: prefsURL, writeMode: .asynchronous),
            defaultProject: repo.path,
            hostResolver: resolver,
            readStateStore: readStateStore,
            harnessCatalog: runtime.harnessCatalog,
            harnessCatalogProvider: { [runtime] in runtime.harnessCatalog }
        )
        defer { store.stopMonitoring(synchronously: true) }

        // 1. Start live Node monitor daemon and wait for connected + first snapshot committed via async off-MainActor host resolution
        store.startMonitoring()
        await TestSupport.waitUntil(timeout: .seconds(6)) {
            store.monitorStatusSlice.isMonitorConnected && store.monitorStatusSlice.lastRefresh != nil
        }
        XCTAssertTrue(store.monitorStatusSlice.isMonitorConnected, "Live Node agent-monitor daemon must connect")
        XCTAssertNotNil(store.monitorStatusSlice.lastRefresh, "First live snapshot must commit on @MainActor")
        XCTAssertGreaterThan(resolver.offMainCalls, 0, "Host resolution from live stream must run off @MainActor")
        XCTAssertEqual(resolver.onMainCalls, 0, "Live stream host resolution must never run on @MainActor")

        let firstChildPID = try XCTUnwrap(service.currentChildPID(), "Live Node child process PID must be tracked")
        XCTAssertEqual(Darwin.kill(firstChildPID, 0), 0, "Spawned Node daemon must be alive")

        // 2. Test async host resolution + read-state watermark round-trip on disk
        await store.ingestSnapshotAsync(MonitorSnapshot(
            capturedAt: "2026-12-25T16:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:live-fin", harness: .claude, state: .finished, cwd: repo.path, title: "Live Finished", updatedAt: "2026-12-25T16:00:00.000Z")
            ]
        ))
        XCTAssertEqual(store.finishedCount, 1)
        store.acknowledgeSession("claude:live-fin")
        XCTAssertEqual(store.finishedCount, 0)

        // 3. Non-blocking stop() returns promptly without stalling @MainActor
        let nonBlockingStart = ContinuousClock.now
        store.stopMonitoring(synchronously: false)
        let nonBlockingElapsed = nonBlockingStart.duration(to: .now)
        XCTAssertLessThan(nonBlockingElapsed, .milliseconds(150), "Non-blocking stopMonitoring must not block @MainActor")
        XCTAssertFalse(store.monitorStatusSlice.isMonitorConnected)

        await TestSupport.waitUntil(timeout: .seconds(2)) {
            Darwin.kill(firstChildPID, 0) != 0
        }
        XCTAssertNotEqual(Darwin.kill(firstChildPID, 0), 0, "Non-blocking stop must reap first Node child process")

        // 4. Restart live daemon, then verify synchronous shutdown stop + flushPersistence leaves zero orphans and persists read-state
        store.startMonitoring()
        await TestSupport.waitUntil(timeout: .seconds(6)) {
            store.monitorStatusSlice.isMonitorConnected && service.currentChildPID() != nil
        }
        let secondChildPID = try XCTUnwrap(service.currentChildPID())
        XCTAssertNotEqual(secondChildPID, firstChildPID)
        XCTAssertEqual(Darwin.kill(secondChildPID, 0), 0)

        store.stopMonitoring(synchronously: true)
        XCTAssertNil(service.currentChildPID())
        XCTAssertNotEqual(Darwin.kill(secondChildPID, 0), 0, "Synchronous shutdown must leave zero orphan child processes")

        // Verify persisted watermark survives reload into a brand-new SessionStateEngine
        let reloadedWatermarks = readStateStore.load()
        XCTAssertNotNil(reloadedWatermarks["claude:live-fin"], "Synchronous shutdown flush must persist acknowledged read-state watermark to disk")
        var freshEngine = SessionStateEngine(readStateStore: readStateStore)
        freshEngine.ingest(snapshot: MonitorSnapshot(
            capturedAt: "2026-12-25T16:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:live-fin", harness: .claude, state: .finished, cwd: repo.path, title: "Live Finished", updatedAt: "2026-12-25T16:00:00.000Z")
            ]
        ))
        XCTAssertEqual(freshEngine.finishedCount, 0, "Reloaded read-state watermark must suppress duplicate unread finished alert")
    }
}
