@testable import AgentDeckDomain
@testable import AgentDeckRuntime
@testable import AgentDeckUI
import Foundation
import Made90Lighting
import XCTest

final class Wave3DomainCoreTests: XCTestCase {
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
            .appendingPathComponent("agentdeck-wave3-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeSession(
        id: String,
        state: DeckState,
        updatedAt: String = "2026-12-25T10:00:00.000Z",
        workspace: String = "/tmp/repo-alpha",
        host: DeckHost = .vscode(workspacePath: "/tmp/repo-alpha"),
        blockers: Int = 0,
        hasUnseenError: Bool? = nil,
        hasUnseenFinished: Bool? = nil
    ) -> DeckSession {
        let pending = (0..<blockers).map { idx in
            MonitorPendingBlocker(
                blockerId: "blk-\(id)-\(idx)",
                kind: "approval",
                summary: "Blocker \(idx)",
                requestedAt: updatedAt
            )
        }
        return DeckSession(
            sessionId: id,
            state: state,
            title: id,
            cwd: workspace,
            workspaceRoot: workspace,
            project: DeckProject(path: workspace),
            updatedAt: updatedAt,
            pendingBlockers: pending,
            host: host,
            hasUnseenError: hasUnseenError,
            hasUnseenFinished: hasUnseenFinished
        )
    }

    // MARK: - 1. PathNormalizer

    func testPathNormalizerStandardizesTildeDotSegmentsAndContainment() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(PathNormalizer.normalize("~/Projects/../Projects/agent-deck/"), "\(home)/Projects/agent-deck")
        XCTAssertEqual(PathNormalizer.normalize("/tmp/a/./b/../c/"), "/tmp/a/c")
        XCTAssertEqual(DeckProject.normalizePath("/tmp/x/../y/"), PathNormalizer.normalize("/tmp/x/../y/"))

        XCTAssertTrue(PathNormalizer.isSameOrDescendant("/tmp/app", of: "/tmp/app/"))
        XCTAssertTrue(PathNormalizer.isSameOrDescendant("/tmp/app/sub/dir", of: "/tmp/app"))
        XCTAssertFalse(PathNormalizer.isSameOrDescendant("/tmp/app2", of: "/tmp/app"))
        XCTAssertFalse(PathNormalizer.isSameOrDescendant("/tmp/app2/sub", of: "/tmp/app"))
        XCTAssertTrue(PathNormalizer.isSameOrDescendant("/anything", of: "/"))
    }

    // MARK: - 2. RFC3339DateParser

    func testRFC3339DateParserParsesOffsetsFractionalSecondsLeapYearsAndOrdering() throws {
        let utc = try XCTUnwrap(RFC3339DateParser.parse("2026-12-25T10:00:00Z"))
        let utcFrac = try XCTUnwrap(RFC3339DateParser.parse("2026-12-25T10:00:00.500Z"))
        let shanghai = try XCTUnwrap(RFC3339DateParser.parse("2026-12-25T18:00:00+08:00"))
        let nyMinus = try XCTUnwrap(RFC3339DateParser.parse("2026-12-25T05:00:00-05:00"))
        let compactOffset = try XCTUnwrap(RFC3339DateParser.parse("2026-12-25t18:00:00+0800"))

        XCTAssertEqual(utc.timeIntervalSince1970, shanghai.timeIntervalSince1970, accuracy: 0.0001)
        XCTAssertEqual(utc.timeIntervalSince1970, nyMinus.timeIntervalSince1970, accuracy: 0.0001)
        XCTAssertEqual(utc.timeIntervalSince1970, compactOffset.timeIntervalSince1970, accuracy: 0.0001)
        XCTAssertEqual(utcFrac.timeIntervalSince1970 - utc.timeIntervalSince1970, 0.5, accuracy: 0.0001)

        // Forwarding parity on DeckSession.parseISO8601
        XCTAssertEqual(DeckSession.parseISO8601("2026-12-25T18:00:00+08:00"), shanghai)

        // Leap year validation
        XCTAssertNotNil(RFC3339DateParser.parse("2024-02-29T12:00:00Z"))
        XCTAssertNil(RFC3339DateParser.parse("2026-02-29T12:00:00Z"))
        XCTAssertNil(RFC3339DateParser.parse("2026-13-01T00:00:00Z"))
        XCTAssertNil(RFC3339DateParser.parse("2026-12-25T24:00:00Z"))
        XCTAssertNil(RFC3339DateParser.parse("2026-12-25T10:00:00."))
        XCTAssertNil(RFC3339DateParser.parse("2026-12-25T10:00:00Zextra"))
        XCTAssertNil(RFC3339DateParser.parse(""))
        XCTAssertNil(RFC3339DateParser.parse(nil))

        // Chronological descending comparison across timezones
        // 18:00:01+08:00 == 10:00:01Z (newer than 10:00:00Z -> orderedAscending in descending sort)
        XCTAssertEqual(
            RFC3339DateParser.compareDescending("2026-12-25T18:00:01+08:00", "2026-12-25T10:00:00Z"),
            .orderedAscending
        )
        XCTAssertEqual(
            RFC3339DateParser.compareDescending("2026-12-25T18:00:00+08:00", "2026-12-25T10:00:00Z"),
            .orderedSame
        )
        XCTAssertEqual(
            RFC3339DateParser.compareDescending("2026-12-25T09:59:59Z", "2026-12-25T18:00:00+08:00"),
            .orderedDescending
        )
    }

    // MARK: - 3. DeckColor & DeckColorHex

    func testDeckColorParsingHexRoundTripCodableAndMade90Bridge() throws {
        let parsed = try XCTUnwrap(DeckColor(hex: " #58a7Ff "))
        XCTAssertEqual(parsed, DeckColor(r: 0x58, g: 0xA7, b: 0xFF))
        XCTAssertEqual(parsed.rgbValue, 0x58A7FF)
        XCTAssertEqual(parsed.hexString, "58A7FF")
        XCTAssertEqual(DeckColor(rgbValue: 0x58A7FF), parsed)
        XCTAssertEqual(DeckColorHex.deckColor("#58a7ff"), parsed)

        XCTAssertNil(DeckColor(hex: "##58A7FF"))
        XCTAssertNil(DeckColor(hex: "12345"))
        XCTAssertNil(DeckColor(hex: "ZZZZZZ"))
        XCTAssertEqual(DeckColor(hex: "bad", fallback: .white), .white)

        let encoded = try JSONEncoder().encode(parsed)
        let decoded = try JSONDecoder().decode(DeckColor.self, from: encoded)
        XCTAssertEqual(decoded, parsed)

        let hw = parsed.made90Color
        XCTAssertEqual(hw, Made90Color(r: 0x58, g: 0xA7, b: 0xFF))
        XCTAssertEqual(DeckColor(hw), parsed)
        XCTAssertEqual(DeckColorHex.made90Color("#58a7ff"), hw)
    }

    // MARK: - 4. AttentionQueueNavigator

    func testAttentionQueueNavigatorOrderingRoutingCyclingAndDynamicPreemption() {
        let w2 = makeSession(id: "claude:w2", state: .waitingInput, updatedAt: "2026-12-25T10:01:00Z", blockers: 2)
        let w1 = makeSession(id: "claude:w1", state: .waitingInput, updatedAt: "2026-12-25T10:05:00Z", blockers: 1)
        let err = makeSession(id: "codex:err", state: .error, updatedAt: "2026-12-25T10:06:00Z")
        let fin = makeSession(id: "claude:fin", state: .finished, updatedAt: "2026-12-25T10:07:00Z")
        let work = makeSession(id: "claude:work", state: .working, updatedAt: "2026-12-25T10:08:00Z")
        let ackErr = makeSession(id: "codex:ack", state: .error, updatedAt: "2026-12-25T10:09:00Z", hasUnseenError: false)
        let nonRoutable = makeSession(
            id: "dsh:obs",
            state: .waitingInput,
            updatedAt: "2026-12-25T10:10:00Z",
            host: .statusOnly(kind: .observer),
            blockers: 3
        )

        let ordered = AttentionQueueNavigator.orderedQueue(from: [work, fin, ackErr, err, w1, w2])
        XCTAssertEqual(ordered.map(\.id), ["claude:w2", "claude:w1", "codex:err", "claude:fin"])

        // Prefers jump-capable candidates when available; falls back to observer-only when none can jump.
        XCTAssertEqual(
            AttentionQueueNavigator.navigationCandidates(from: [nonRoutable, w2, err]).map(\.id),
            ["claude:w2", "codex:err"]
        )
        XCTAssertEqual(
            AttentionQueueNavigator.navigationCandidates(from: [nonRoutable]).map(\.id),
            ["dsh:obs"]
        )

        var navigator = AttentionQueueNavigator()
        let queue1 = [w2, w1, err]

        // Full cycle through candidates with wrap-around
        XCTAssertEqual(navigator.nextSession(from: queue1)?.id, "claude:w2")
        XCTAssertEqual(navigator.nextSession(from: queue1)?.id, "claude:w1")
        XCTAssertEqual(navigator.nextSession(from: queue1)?.id, "codex:err")
        XCTAssertEqual(navigator.nextSession(from: queue1)?.id, "claude:w2")

        // Dynamic removal of next successor skips cleanly to the next surviving successor
        XCTAssertEqual(navigator.nextSession(from: [w2, err])?.id, "codex:err")

        // New top-priority session preempts cycling and immediately activates index 0
        let urgent = makeSession(id: "claude:urgent", state: .waitingInput, updatedAt: "2026-12-25T10:20:00Z", blockers: 5)
        XCTAssertEqual(navigator.nextSession(from: [urgent, w2, err])?.id, "claude:urgent")

        // Empty queue resets state cleanly
        XCTAssertNil(navigator.nextSession(from: []))
        XCTAssertTrue(navigator.cycleSnapshotIDs.isEmpty)
        XCTAssertTrue(navigator.nextSuccessorIDs.isEmpty)

        // Predicate cycling
        XCTAssertEqual(
            AttentionQueueNavigator.nextMatchingSession(in: [w2, w1, err], currentSelectedID: "claude:w2") { $0.state == .waitingInput }?.id,
            "claude:w1"
        )
        XCTAssertEqual(
            AttentionQueueNavigator.nextMatchingSession(in: [w2, w1, err], currentSelectedID: "claude:w1") { $0.state == .waitingInput }?.id,
            "claude:w2"
        )
    }

    // MARK: - 5. AnchorCoordinator

    func testAnchorCoordinatorUrgencyMatchingActivationPlansAndSurfaceMetadata() {
        let coordinator = AnchorCoordinator()
        let repoA = "/tmp/ws-alpha"
        let repoEmpty = "/tmp/ws-empty"

        let stale = makeSession(id: "claude:stale", state: .stale, workspace: repoA)
        let working = makeSession(id: "claude:work", state: .working, updatedAt: "2026-12-25T10:05:00Z", workspace: repoA)
        let waitingObserver = makeSession(
            id: "dsh:wait",
            state: .waitingInput,
            updatedAt: "2026-12-25T10:06:00Z",
            workspace: repoA,
            host: .statusOnly(kind: .observer)
        )
        let waitingJumpable = makeSession(
            id: "claude:wait",
            state: .waitingInput,
            updatedAt: "2026-12-25T10:04:00Z",
            workspace: repoA,
            host: .vscode(workspacePath: repoA)
        )
        let ackFinished = makeSession(
            id: "claude:ack-fin",
            state: .finished,
            updatedAt: "2026-12-25T10:09:00Z",
            workspace: repoA,
            hasUnseenFinished: false
        )

        XCTAssertEqual(AnchorCoordinator.urgencyTier(for: waitingJumpable), 0)
        XCTAssertEqual(AnchorCoordinator.urgencyTier(for: working), 3)
        XCTAssertEqual(AnchorCoordinator.urgencyTier(for: ackFinished), 4)
        XCTAssertEqual(AnchorCoordinator.urgencyTier(for: stale), 5)

        let alphaAnchor = DeckAnchor(
            label: "Alpha",
            target: .workspace(path: repoA, preferredHost: .t3),
            indicatorKey: .numpad1
        )
        let emptyAnchor = DeckAnchor(
            label: "Empty",
            target: .workspace(path: repoEmpty, preferredHost: .codexDesktop),
            indicatorKey: .numpad2
        )
        let offlineSessionAnchor = DeckAnchor(
            label: "Pinned",
            target: .session(sessionId: "claude:gone", titleHint: "Missing Thread"),
            indicatorKey: .numpad3
        )

        let sessions = [stale, ackFinished, working, waitingObserver, waitingJumpable]

        // Stale excluded; waitingJumpable beats waitingObserver because supportsJump outranks observer within tier
        let matches = coordinator.matchingSessions(for: alphaAnchor, in: sessions)
        XCTAssertEqual(matches.map(\.id), ["claude:wait", "dsh:wait", "claude:work", "claude:ack-fin"])
        XCTAssertEqual(coordinator.primarySession(for: alphaAnchor, in: sessions)?.id, "claude:wait")
        XCTAssertEqual(coordinator.anchors(matching: working, in: [alphaAnchor, emptyAnchor, offlineSessionAnchor]), [alphaAnchor])

        // Activation plans
        XCTAssertEqual(coordinator.activationPlan(for: alphaAnchor, in: sessions), .jumpToSession(waitingJumpable))
        XCTAssertEqual(
            coordinator.activationPlan(for: emptyAnchor, in: sessions),
            .openWorkspace(path: PathNormalizer.normalize(repoEmpty), preferredHost: .codexDesktop)
        )
        if case .offlineSession(let msg) = coordinator.activationPlan(for: offlineSessionAnchor, in: sessions) {
            XCTAssertTrue(msg.contains("Pinned"))
            XCTAssertTrue(msg.contains("Missing Thread"))
        } else {
            XCTFail("Expected .offlineSession plan for missing pinned session")
        }

        // Single-pass surface metadata: anchor labels + physical key indicators + attention key merge
        let errSession = makeSession(id: "codex:err", state: .error, workspace: "/tmp/other")
        let metadata = coordinator.surfaceMetadata(
            anchors: [alphaAnchor, emptyAnchor],
            attentionIndicatorKey: .numpad0,
            sessions: sessions + [errSession],
            attentionQueue: [waitingJumpable, errSession]
        )
        XCTAssertEqual(metadata.labelsBySessionID["claude:wait"], ["Alpha"])
        XCTAssertEqual(metadata.labelsBySessionID["claude:work"], ["Alpha"])
        XCTAssertNil(metadata.labelsBySessionID["codex:err"])
        XCTAssertEqual(metadata.indicators[.numpad1], .state(.waitingInput))
        XCTAssertNil(metadata.indicators[.numpad2])
        XCTAssertEqual(metadata.indicators[.numpad0], .state(.waitingInput))
    }

    // MARK: - 6. HostActionCoordinator

    @MainActor
    func testHostActionCoordinatorDraftConfirmDispatchRoutingAndCallbacks() async throws {
        let project = DeckProject(path: "/tmp/ws-action")
        let t3Session = makeSession(
            id: "claude:t3-1",
            state: .working,
            workspace: project.path,
            host: .t3(.init(threadId: "thr-1", workspaceRoot: project.path, environmentId: "env-42"))
        )
        let performer = StubWave3ActionPerformer(
            hostKind: .t3,
            isActionAvailable: true,
            returnedTargetSessionId: "thr-updated-9"
        )
        let router = RecordingWave3HostRouter()
        let coordinator = HostActionCoordinator(actionPerformers: [performer], hostRouter: router)

        var willChangeCount = 0
        var didChangeCount = 0
        coordinator.onWillChange = { willChangeCount += 1 }
        coordinator.onDidChange = { didChangeCount += 1 }

        let prefs = DeckPreferences(projects: [project])
        let enabledHosts = coordinator.enabledActionHosts(preferences: prefs, isT3Enabled: true)
        XCTAssertEqual(enabledHosts, [.t3])
        XCTAssertTrue(coordinator.canSendHostAction(to: t3Session, preferences: prefs, isT3Enabled: true))
        XCTAssertEqual(
            coordinator.resolveShortcutTarget(
                selection: nil,
                attentionQueue: [],
                sessions: [t3Session],
                preferences: prefs,
                isT3Enabled: true
            )?.id,
            t3Session.id
        )

        // Rejected empty draft must NOT trigger willChange / didChange
        XCTAssertThrowsError(try coordinator.prepareSend(selection: t3Session, prompt: "   ", enabledActionHosts: enabledHosts))
        XCTAssertEqual(willChangeCount, 0)
        XCTAssertEqual(didChangeCount, 0)

        // Cancelling when idle must be a silent no-op
        XCTAssertFalse(coordinator.cancel())
        XCTAssertEqual(willChangeCount, 0)

        // Valid draft triggers willChange + didChange once
        try coordinator.prepareSend(selection: t3Session, prompt: "Run unit tests", enabledActionHosts: enabledHosts)
        let pending = try XCTUnwrap(coordinator.intent)
        XCTAssertEqual(willChangeCount, 1)
        XCTAssertEqual(didChangeCount, 1)

        // Confirm dispatches performer, records history, reports success message, and routes back to T3 thread
        var messages: [String] = []
        let context = HostActionCoordinator.ExecutionContext(
            sessions: [t3Session],
            allProjects: [project],
            preferences: prefs,
            t3Availability: .unavailable,
            isT3Enabled: true
        )
        let task = coordinator.confirm(
            pending,
            contextProvider: { context },
            onMessage: { messages.append($0) }
        )
        XCTAssertTrue(coordinator.isSending)
        XCTAssertNil(coordinator.intent)

        // Duplicate confirm while sending is a harmless no-op
        XCTAssertNil(coordinator.confirm(pending, contextProvider: { context }, onMessage: { messages.append($0) }))

        await task?.value
        XCTAssertFalse(coordinator.isSending)
        XCTAssertEqual(performer.receivedPrompts, ["Run unit tests"])
        XCTAssertEqual(coordinator.recentActions.count, 1)
        XCTAssertEqual(coordinator.recentActions.first?.succeeded, true)
        XCTAssertEqual(messages, ["操作已发送。"])
        XCTAssertEqual(router.t3Jumps.count, 1)
        XCTAssertEqual(router.t3Jumps.first?.threadId, "thr-updated-9")
        XCTAssertEqual(router.t3Jumps.first?.environmentId, "env-42")
    }

    // MARK: - 7. HarnessCatalog Standalone Bundled Resolution

    func testHarnessCatalogResolvesStandaloneWithoutAgentMonitorRuntime() throws {
        let root = try makeTempDir()
        let harnessesPayload = """
        [
          { "id": "claude", "displayName": "Claude Code", "shortLabel": "Claude" },
          { "id": "custom-wave3", "displayName": "Wave3 Agent", "shortLabel": "W3" }
        ]
        """

        // 1. Upward source-tree walk from a deeply nested future SPM target file
        let vendorSrc = root.appendingPathComponent("Vendor/agent-monitor/src", isDirectory: true)
        let deepSourceFile = root
            .appendingPathComponent("Sources/AgentDeckDomain/Nested/Deep/DeckHarness.swift")
        try FileManager.default.createDirectory(at: vendorSrc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deepSourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(harnessesPayload.utf8).write(to: vendorSrc.appendingPathComponent("harnesses.json"))
        try Data().write(to: deepSourceFile)

        let walkedDir = HarnessCatalog.locateBundledRuntimeDirectory(
            environment: [:],
            bundleResourceURL: nil,
            startingFrom: deepSourceFile.path
        )
        XCTAssertEqual(walkedDir?.standardizedFileURL, root.appendingPathComponent("Vendor/agent-monitor").standardizedFileURL)
        let walkedCatalog = HarnessCatalog.loadBundledDefault(
            environment: [:],
            bundleResourceURL: nil,
            startingFrom: deepSourceFile.path
        )
        let customID = try XCTUnwrap(DeckHarness(rawValue: "custom-wave3"))
        XCTAssertEqual(walkedCatalog.displayName(for: customID), "Wave3 Agent")
        XCTAssertEqual(walkedCatalog.shortLabel(for: customID), "W3")

        // 2. Bundle resource lookup takes precedence over source walk
        let bundleRes = root.appendingPathComponent("BundleResources", isDirectory: true)
        let bundleMonitorSrc = bundleRes.appendingPathComponent("agent-monitor/src", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleMonitorSrc, withIntermediateDirectories: true)
        try Data("""
        [{ "id": "bundle-agent", "displayName": "Bundled Only" }]
        """.utf8).write(to: bundleMonitorSrc.appendingPathComponent("harnesses.json"))

        let bundledCatalog = HarnessCatalog.loadBundledDefault(
            environment: [:],
            bundleResourceURL: bundleRes,
            startingFrom: deepSourceFile.path
        )
        XCTAssertEqual(bundledCatalog.displayName(for: try XCTUnwrap(DeckHarness(rawValue: "bundle-agent"))), "Bundled Only")

        // 3. AGENTDECK_MONITOR_BUNDLE_DIR override takes highest precedence
        let envOverrideDir = root.appendingPathComponent("EnvOverride", isDirectory: true)
        try FileManager.default.createDirectory(at: envOverrideDir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("""
        [{ "id": "env-agent", "displayName": "Env Override Agent" }]
        """.utf8).write(to: envOverrideDir.appendingPathComponent("src/harnesses.json"))

        let envCatalog = HarnessCatalog.loadBundledDefault(
            environment: ["AGENTDECK_MONITOR_BUNDLE_DIR": envOverrideDir.path],
            bundleResourceURL: bundleRes,
            startingFrom: deepSourceFile.path
        )
        XCTAssertEqual(envCatalog.displayName(for: try XCTUnwrap(DeckHarness(rawValue: "env-agent"))), "Env Override Agent")

        // 4. Missing harnesses.json everywhere returns empty catalog cleanly
        let emptyRoot = try makeTempDir()
        let emptyCatalog = HarnessCatalog.loadBundledDefault(
            environment: [:],
            bundleResourceURL: nil,
            startingFrom: emptyRoot.appendingPathComponent("Nowhere.swift").path
        )
        XCTAssertTrue(emptyCatalog.definitions.isEmpty)

        // 5. Real repository bundledDefault still resolves core harnesses
        XCTAssertNotNil(HarnessCatalog.bundledDefault[.claude])
        XCTAssertNotNil(HarnessCatalog.bundledDefault[.codex])
    }

    // MARK: - 8. DeckNotificationService (Forced Permission Refresh & Generation Guard)

    @MainActor
    func testDeckNotificationServiceForcesPermissionRefreshAndDropsStaleAuthCallbacks() async {
        let pendingAuth = LockedClosureQueue<(Bool, String?)>()
        let delivered = LockedDeliveryLog()
        var forcedRefreshCalls = 0
        var errorMessages: [String] = []

        let bridge = NotificationCenterBridge(
            requestAuthorization: { completion in
                pendingAuth.enqueue { allowed, err in completion(allowed, err) }
            },
            queryAuthorization: { completion in completion(false) },
            deliver: { title, body in
                delivered.append((title, body))
            }
        )

        let service = DeckNotificationService(
            bridge: bridge,
            currentPermissionGranted: { false },
            refreshPermissionsForced: { forcedRefreshCalls += 1 },
            onErrorMessage: { errorMessages.append($0) }
        )

        // Enable -> disable -> re-enable before first callback returns; stale callback 1 must be ignored!
        service.updateEnabled(true, requestPermission: true)
        service.updateEnabled(false, requestPermission: true)
        service.updateEnabled(true, requestPermission: true)

        XCTAssertEqual(pendingAuth.count, 2)
        pendingAuth.invokeFirst((false, "stale error"))
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(forcedRefreshCalls, 0, "Stale authorization callback must not refresh permissions")
        XCTAssertTrue(errorMessages.isEmpty)

        // Second (current) callback completes with granted=true -> invokes forced refresh and permits delivery.
        pendingAuth.invokeFirst((true, nil))
        await TestSupport.waitUntil(timeout: .seconds(2)) {
            forcedRefreshCalls == 1 && service.isAllowed
        }
        XCTAssertEqual(forcedRefreshCalls, 1)
        XCTAssertTrue(errorMessages.isEmpty)

        service.notify(makeSession(id: "claude:n1", state: .waitingInput))
        XCTAssertEqual(delivered.items.count, 1)
        XCTAssertEqual(delivered.items.first?.0, "AgentDeck · 等待输入")
    }
}

// MARK: - Test Doubles

private final class StubWave3ActionPerformer: HostActionPerforming, @unchecked Sendable {
    let hostKind: DeckHostKind
    let isActionAvailable: Bool
    let returnedTargetSessionId: String?
    private let lock = NSLock()
    private var prompts: [String] = []

    var receivedPrompts: [String] { lock.withLock { prompts } }

    init(hostKind: DeckHostKind, isActionAvailable: Bool, returnedTargetSessionId: String?) {
        self.hostKind = hostKind
        self.isActionAvailable = isActionAvailable
        self.returnedTargetSessionId = returnedTargetSessionId
    }

    func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        lock.withLock { prompts.append(intent.prompt) }
        return HostActionReceipt(hostKind: hostKind, targetSessionId: returnedTargetSessionId, delivery: "dispatched")
    }
}

private final class RecordingWave3HostRouter: HostRouting, @unchecked Sendable {
    struct T3Jump: Equatable, Sendable {
        let threadId: String
        let environmentId: String?
        let fallbackWorkspacePath: String?
    }

    private let lock = NSLock()
    private var recordedT3Jumps: [T3Jump] = []

    var t3Jumps: [T3Jump] { lock.withLock { recordedT3Jumps } }

    @MainActor
    func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        .jumped(host: session.host.kind, detail: session.id)
    }

    @MainActor
    func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        lock.withLock {
            recordedT3Jumps.append(
                T3Jump(threadId: threadId, environmentId: environmentId, fallbackWorkspacePath: fallbackWorkspacePath)
            )
        }
        return .jumped(host: .t3, detail: threadId)
    }

    @MainActor
    func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        .jumped(host: preferredHost, detail: workspacePath)
    }
}

private final class LockedClosureQueue<Arg>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [@Sendable (Arg) -> Void] = []

    var count: Int { lock.withLock { items.count } }

    func enqueue(_ handler: @escaping @Sendable (Arg) -> Void) {
        lock.withLock { items.append(handler) }
    }

    func invokeFirst(_ arg: Arg) {
        let next: (@Sendable (Arg) -> Void)? = lock.withLock {
            guard !items.isEmpty else { return nil }
            return items.removeFirst()
        }
        next?(arg)
    }
}

private final class LockedDeliveryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(String, String)] = []

    var items: [(String, String)] { lock.withLock { entries } }

    func append(_ entry: (String, String)) {
        lock.withLock { entries.append(entry) }
    }
}
