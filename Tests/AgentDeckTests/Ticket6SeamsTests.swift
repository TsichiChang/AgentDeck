import AgentDeckCore
import Carbon.HIToolbox
import Foundation
import Made90Lighting
import XCTest

final class Ticket6SeamsTests: XCTestCase {
    // MARK: - Seam 1: Free-Recorded Global Hotkeys, Bare F13–F20 Single Keys, 3-Layer Conflict Feedback & Legacy JSON Migration

    @MainActor
    func testFreeRecordedHotkeysDefaultEmptySupportBareF13ToF20ValidateThreeLayerConflictsAndMigrateLegacyPreferences() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam1-\(UUID().uuidString)", isDirectory: true)
        let alphaDir = sandbox.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: alphaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Backward-compatible JSON decoding: retired 6-slot keys decode without warning, ship with ZERO pre-occupied
        //    shortcuts by default, and strip retired keys on save.
        let prefsURL = sandbox.appendingPathComponent("preferences.json")
        let legacyJSON = """
        {
          "projects": [{"id": "11111111-2222-3333-4444-555555555555", "path": "\(alphaDir.path)"}],
          "globalHotkeys": true,
          "liveSlotOrder": true,
          "slotProjects": {"1": "11111111-2222-3333-4444-555555555555"}
        }
        """
        try Data(legacyJSON.utf8).write(to: prefsURL)

        let prefStore = PreferenceStore(url: prefsURL)
        let loaded = prefStore.load(defaultProject: nil)
        XCTAssertNil(loaded.warning)
        XCTAssertTrue(loaded.value.hotkeyBindings.isEmpty, "Fresh/migrated preferences must pre-occupy ZERO fixed global shortcuts")
        XCTAssertTrue(loaded.value.anchors.isEmpty)

        // 2. Recording evaluation: accepts bare F13–F20 (irregular Carbon keyCodes with modifiers == 0), F1–F12,
        //    remapped F21–F24 specialFunctionNumber, and modifier combos; rejects bare typing keys; handles Esc / Delete.
        let expectedF13ToF20Codes: [(Int, UInt16)] = [
            (13, 0x69), (14, 0x6B), (15, 0x71), (16, 0x6A),
            (17, 0x40), (18, 0x4F), (19, 0x50), (20, 0x5A)
        ]
        for (fnNumber, expectedCode) in expectedF13ToF20Codes {
            let decision = HotkeyShortcut.evaluateRecording(keyCode: expectedCode, modifiers: [])
            guard case .accepted(let shortcut) = decision else {
                return XCTFail("Bare F\(fnNumber) (0x\(String(expectedCode, radix: 16))) must be accepted with modifiers == 0")
            }
            XCTAssertEqual(shortcut.keyCode, expectedCode)
            XCTAssertEqual(shortcut.modifiers.carbonModifiers, 0)
            XCTAssertEqual(shortcut.displayString, "F\(fnNumber)")
        }

        // Remapped F21–F24 delivered on a valid virtual keyCode (<= 0x7E) via specialFunctionNumber
        if case .accepted(let f24) = HotkeyShortcut.evaluateRecording(keyCode: 0x6C, modifiers: [], specialFunctionNumber: 24) {
            XCTAssertEqual(f24.displayString, "F24")
        } else {
            XCTFail("Driver-mapped F24 on valid virtual keycode must be accepted")
        }

        // Unsupported raw keyCode > 0x7E rejected with clear guidance
        if case .rejected(let msg) = HotkeyShortcut.evaluateRecording(keyCode: 0x7F, modifiers: []) {
            XCTAssertTrue(msg.contains("F13–F20"))
        } else {
            XCTFail("Out-of-range keyCode 0x7F must be rejected")
        }

        // Bare typing keys (e.g. 'A', '1', Space) rejected so normal typing is never swallowed
        if case .rejected = HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_ANSI_A), modifiers: []) {} else {
            XCTFail("Bare 'A' must be rejected")
        }
        if case .rejected = HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_ANSI_1), modifiers: []) {} else {
            XCTFail("Bare top-row '1' must be rejected")
        }
        if case .rejected = HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_Space), modifiers: []) {} else {
            XCTFail("Bare Space must be rejected")
        }

        // Escape cancels recording; Delete clears binding
        XCTAssertEqual(
            HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_Escape), modifiers: []),
            .cancelRecording
        )
        XCTAssertEqual(
            HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_Delete), modifiers: []),
            .clearBinding
        )

        // Modifier combo accepted
        let optSpace = HotkeyShortcut(keyCode: UInt16(kVK_Space), modifiers: [.option])
        XCTAssertEqual(
            HotkeyShortcut.evaluateRecording(keyCode: UInt16(kVK_Space), modifiers: [.option]),
            .accepted(optSpace)
        )
        XCTAssertEqual(optSpace.displayString, "⌥Space")

        // 3. Wire HotkeyCenter with injectable FakeHotkeyPlatformBackend
        let backend = FakeHotkeyPlatformBackend(symbolicHotKeys: [
            // Spotlight Cmd+Space occupied by macOS
            SystemSymbolicHotKey(keyCode: UInt16(kVK_Space), carbonModifiers: UInt32(cmdKey), enabled: true)
        ])
        let store = DeckStore(persistence: prefStore, defaultProject: nil)
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)

        // Zero pre-occupied registrations on initial sync even with globalHotkeys == true!
        hotkeyCenter.sync()
        XCTAssertTrue(backend.registeredByToken.isEmpty, "Zero global hotkeys may be registered before user binds any")

        // Bind bare F13 to Attention Queue -> registers cleanly in Carbon with modifiers == 0
        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        let bindF13Outcome = hotkeyCenter.bind(f13, to: .attentionQueue)
        XCTAssertEqual(bindF13Outcome, .bound(f13))
        XCTAssertEqual(store.preferences.hotkeyBindings.attentionQueue, f13)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // Layer 1 conflict: In-app duplicate binding rejected with conflicting action title
        let dupOutcome = hotkeyCenter.bind(f13, to: .quickSwitcher)
        if case .rejected(let conflict) = dupOutcome,
           case .inAppDuplicate(let target, let title) = conflict {
            XCTAssertEqual(target, .attentionQueue)
            XCTAssertTrue(title.contains("下一条待处理"))
        } else {
            XCTFail("Expected Layer 1 in-app duplicate conflict, got \(dupOutcome)")
        }
        XCTAssertNil(store.preferences.hotkeyBindings.quickSwitcher)

        // Layer 1b: Reserved standard app menu shortcut (Cmd+Q) rejected
        let cmdQ = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command])
        if case .rejected(.reservedAppMenuShortcut) = hotkeyCenter.bind(cmdQ, to: .quickSwitcher) {} else {
            XCTFail("Cmd+Q must be rejected as reserved app menu shortcut")
        }

        // Layer 2 conflict: macOS system symbolic hotkey (Cmd+Space) rejected
        let cmdSpace = HotkeyShortcut(keyCode: UInt16(kVK_Space), modifiers: [.command])
        if case .rejected(.systemSymbolicHotKey(let msg)) = hotkeyCenter.bind(cmdSpace, to: .quickSwitcher) {
            XCTAssertTrue(msg.contains("系统快捷键"))
        } else {
            XCTFail("Cmd+Space must be rejected via Layer 2 CopySymbolicHotKeys check")
        }

        // Layer 3 conflict: Carbon RegisterEventHotKey returns eventHotKeyExistsErr (-9878)
        let f14 = try XCTUnwrap(HotkeyShortcut.functionKey(14))
        backend.stubStatus(OSStatus(eventHotKeyExistsErr), for: f14.combo)
        let exclusiveFailOutcome = hotkeyCenter.bind(f14, to: .quickSwitcher)
        if case .rejected(.carbonRegistrationFailed(let code, let msg)) = exclusiveFailOutcome {
            XCTAssertEqual(code, Int32(eventHotKeyExistsErr))
            XCTAssertTrue(msg.contains("-9878"))
        } else {
            XCTFail("Expected Layer 3 Carbon -9878 conflict, got \(exclusiveFailOutcome)")
        }
        XCTAssertEqual(hotkeyCenter.issuesByTarget[.quickSwitcher], .carbonRegistrationFailed(
            status: Int32(eventHotKeyExistsErr),
            message: "其他应用正在使用 F14，请换一个快捷键（-9878）。"
        ))

        // Valid binding for Quick Switcher (Opt+Space) clears prior issue and persists
        XCTAssertEqual(hotkeyCenter.bind(optSpace, to: .quickSwitcher), .bound(optSpace))
        XCTAssertNil(hotkeyCenter.issuesByTarget[.quickSwitcher])
        XCTAssertEqual(Set(backend.registeredCombos), [f13.combo, optSpace.combo])

        // Unbinding Attention Queue calls UnregisterEventHotKey cleanly and sets explicit feedback
        XCTAssertEqual(hotkeyCenter.bind(nil, to: .attentionQueue), .unbound)
        XCTAssertNil(store.preferences.hotkeyBindings.attentionQueue)
        XCTAssertEqual(backend.registeredCombos, [optSpace.combo])
        XCTAssertGreaterThanOrEqual(backend.unregisterCallCount, 1)
        XCTAssertTrue(store.hotkeyMessage?.contains("已解除") == true)

        // Verify persisted JSON strips legacy slotProjects / liveSlotOrder and round-trips HotkeyShortcut
        let savedDict = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: prefsURL)) as? [String: Any]
        )
        XCTAssertNil(savedDict["slotProjects"])
        XCTAssertNil(savedDict["liveSlotOrder"])
        let reloaded = PreferenceStore(url: prefsURL).load(defaultProject: nil).value
        XCTAssertEqual(reloaded.hotkeyBindings.quickSwitcher, optSpace)
        XCTAssertNil(reloaded.hotkeyBindings.attentionQueue)
    }

    // MARK: - Seam 2: Attention Queue "Next Pending" Single-Key Silent Jump & Multi-Item Deterministic Cycling

    @MainActor
    func testAttentionQueueHotkeySilentlyJumpsAndCyclesAcrossMultiplePendingSessionsWithoutOpeningDashboard() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let router = RecordingSilentHostRouter()
        let resolver = StaticMapHostResolver(hosts: [
            "pi:101:wait-newer": .kitty(windowId: "11", listenOn: "unix:/tmp/k1"),
            "claude:wait-older": .tmux(paneId: "%2", socketPath: "/tmp/tmux-1", outerAppBundleId: "com.github.wez.wezterm"),
            "codex:err-1": .codexDesktop(nativeSessionId: "err-1", workspacePath: "/tmp/cx"),
            "agy:fin-1": .cursor(workspacePath: "/tmp/agy"),
            "claude:wait-status-only": .statusOnly(kind: .terminalApp)
        ])
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        let backend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)
        var dashboardToggleCount = 0
        hotkeyCenter.onToggleDashboard = { dashboardToggleCount += 1 }

        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        XCTAssertEqual(hotkeyCenter.bind(f13, to: .attentionQueue), .bound(f13))

        // Ingest 5 pending sessions (including a non-routable Terminal.app waiting_input, two routable waiting_input
        // sessions that stay in queue after viewing, one unseen error, and one unseen finished) + 1 working session.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T11:00:10.000Z",
            sessions: [
                Self.makeAggregate(id: "claude:wait-status-only", harness: .claude, state: .waitingInput, cwd: "/tmp/term", updatedAt: "2026-12-21T11:00:09.000Z"),
                Self.makeAggregate(id: "pi:101:wait-newer", harness: .pi, state: .waitingInput, cwd: "/tmp/pi", updatedAt: "2026-12-21T11:00:08.000Z"),
                Self.makeAggregate(id: "claude:wait-older", harness: .claude, state: .waitingInput, cwd: "/tmp/tm", updatedAt: "2026-12-21T11:00:07.000Z"),
                Self.makeAggregate(id: "codex:err-1", harness: .codex, state: .error, reason: "runtime_error", cwd: "/tmp/cx", updatedAt: "2026-12-21T11:00:06.000Z"),
                Self.makeAggregate(id: "agy:fin-1", harness: .agy, state: .finished, reason: "turn_completed", cwd: "/tmp/agy", updatedAt: "2026-12-21T11:00:05.000Z"),
                Self.makeAggregate(id: "claude:work-1", harness: .claude, state: .working, cwd: "/tmp/wk", updatedAt: "2026-12-21T11:00:04.000Z")
            ]
        ))

        // Consecutive F13 presses must silently jump through every routable pending session in strict priority order:
        // Press 1 -> pi:101:wait-newer (waiting_input #1, skips status-only Terminal.app)
        // Press 2 -> claude:wait-older (waiting_input #2, even though #1 stayed in Attention Queue!)
        // Press 3 -> codex:err-1 (unseen error, acknowledged on jump)
        // Press 4 -> agy:fin-1 (unseen finished, NOT skipped even though err-1 just left the queue!)
        // Press 5 -> wraps back to pi:101:wait-newer (remaining waiting_input #1)
        for expectedID in [
            "pi:101:wait-newer",
            "claude:wait-older",
            "codex:err-1",
            "agy:fin-1",
            "pi:101:wait-newer"
        ] {
            let countBefore = router.jumpedSessionIDs.count
            XCTAssertTrue(backend.simulatePress(f13))
            await Self.waitUntil { router.jumpedSessionIDs.count == countBefore + 1 }
            XCTAssertEqual(router.jumpedSessionIDs.last, expectedID)
        }

        // AgentDeck's main window was NEVER opened or focused during any silent jump!
        XCTAssertEqual(dashboardToggleCount, 0)
    }

    // MARK: - Seam 3: 0…N Variable Spatial Anchors (Workspace Urgency Jump, Empty Workspace CLI Launch & Pinned Session)

    @MainActor
    func testVariableAnchorsMatchWorkspacesAndPinnedSessionsJumpByUrgencyAndOpenEmptyWorkspaceWithoutConfirmation() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam3-\(UUID().uuidString)", isDirectory: true)
        let repoAlpha = sandbox.appendingPathComponent("Alpha", isDirectory: true)
        let repoEmptyT3 = sandbox.appendingPathComponent("EmptyT3", isDirectory: true)
        let repoEmptyCodex = sandbox.appendingPathComponent("EmptyCodex", isDirectory: true)
        try FileManager.default.createDirectory(at: repoAlpha, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoEmptyT3, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoEmptyCodex, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let router = RecordingSilentHostRouter()
        let resolver = StaticMapHostResolver(hosts: [
            "claude:alpha-idle": .vscode(workspacePath: repoAlpha.path),
            "codex:alpha-wait": .codexDesktop(nativeSessionId: "alpha-wait", workspacePath: repoAlpha.path),
            "agy:alpha-work": .cursor(workspacePath: repoAlpha.path),
            "pi:777:pinned": .wezterm(paneId: "9", unixSocket: "/tmp/wez.sock")
        ])
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(
            t3Host: .noop(availability: .available()),
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        let backend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)
        var dashboardToggleCount = 0
        hotkeyCenter.onToggleDashboard = { dashboardToggleCount += 1 }

        let f15 = try XCTUnwrap(HotkeyShortcut.functionKey(15))
        let f16 = try XCTUnwrap(HotkeyShortcut.functionKey(16))
        let f17 = try XCTUnwrap(HotkeyShortcut.functionKey(17))
        let f18 = try XCTUnwrap(HotkeyShortcut.functionKey(18))

        let anchorAlpha = DeckAnchor(
            label: "Alpha",
            target: .workspace(path: repoAlpha.path, preferredHost: .t3),
            shortcut: f15
        )
        let anchorEmptyT3 = DeckAnchor(
            label: "EmptyT3",
            target: .workspace(path: repoEmptyT3.path, preferredHost: .t3),
            shortcut: f16
        )
        let anchorEmptyCodex = DeckAnchor(
            label: "EmptyCodex",
            target: .workspace(path: repoEmptyCodex.path, preferredHost: .codexDesktop),
            shortcut: f17
        )
        let anchorPinned = DeckAnchor(
            label: "Pinned Pi",
            target: .session(sessionId: "pi:777:pinned", titleHint: "Pi Hotfix"),
            shortcut: f18
        )

        for anchor in [anchorAlpha, anchorEmptyT3, anchorEmptyCodex, anchorPinned] {
            XCTAssertTrue(store.edit(.upsertAnchor(anchor)))
        }
        XCTAssertTrue(store.edit(.hotkeys(true)))
        hotkeyCenter.sync()
        XCTAssertEqual(store.preferences.anchors.count, 4)

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T11:10:00.000Z",
            sessions: [
                Self.makeAggregate(id: "claude:alpha-idle", harness: .claude, state: .idle, cwd: repoAlpha.path, updatedAt: "2026-12-21T11:09:59.000Z"),
                Self.makeAggregate(id: "agy:alpha-work", harness: .agy, state: .working, cwd: repoAlpha.appendingPathComponent("packages/core").path, updatedAt: "2026-12-21T11:09:58.000Z"),
                Self.makeAggregate(id: "codex:alpha-wait", harness: .codex, state: .waitingInput, cwd: repoAlpha.path, updatedAt: "2026-12-21T11:09:50.000Z"),
                Self.makeAggregate(id: "pi:777:pinned", harness: .pi, state: .working, cwd: "/tmp/elsewhere", updatedAt: "2026-12-21T11:09:55.000Z")
            ]
        ))

        // 1. Constant Anchor badge matching on active sessions
        let alphaWaitSession = try XCTUnwrap(store.sessions.first { $0.id == "codex:alpha-wait" })
        XCTAssertEqual(store.anchors(matching: alphaWaitSession).map(\.label), ["Alpha"])
        let pinnedSession = try XCTUnwrap(store.sessions.first { $0.id == "pi:777:pinned" })
        XCTAssertEqual(store.anchors(matching: pinnedSession).map(\.label), ["Pinned Pi"])

        // 2. Pressing Workspace Anchor (F15) with 3 active sessions jumps silently to highest-urgency session (waiting_input)
        XCTAssertTrue(backend.simulatePress(f15))
        await Self.waitUntil { router.jumpedSessionIDs.count == 1 }
        XCTAssertEqual(router.jumpedSessionIDs.last, "codex:alpha-wait")

        // 3. Pressing Empty Workspace Anchors (F16 -> t3 app, F17 -> codex app) opens new session UI directly WITHOUT confirmation!
        XCTAssertTrue(backend.simulatePress(f16))
        await Self.waitUntil { router.openedWorkspaces.count == 1 }
        XCTAssertNil(store.intent, "Empty workspace Anchor must bypass CommandGate confirmation")
        XCTAssertEqual(router.openedWorkspaces[0].path, T3Paths.normalizePath(repoEmptyT3.path))
        XCTAssertEqual(router.openedWorkspaces[0].host, .t3)

        XCTAssertTrue(backend.simulatePress(f17))
        await Self.waitUntil { router.openedWorkspaces.count == 2 }
        XCTAssertNil(store.intent)
        XCTAssertEqual(router.openedWorkspaces[1].path, T3Paths.normalizePath(repoEmptyCodex.path))
        XCTAssertEqual(router.openedWorkspaces[1].host, .codexDesktop)

        // 4. Pressing Pinned Session Anchor (F18) jumps directly to that pinned session
        XCTAssertTrue(backend.simulatePress(f18))
        await Self.waitUntil { router.jumpedSessionIDs.count == 2 }
        XCTAssertEqual(router.jumpedSessionIDs.last, "pi:777:pinned")
        XCTAssertEqual(dashboardToggleCount, 0)
    }

    // MARK: - Seam 4: T3 ⌘1…⌘9 Non-Contiguous KeyCodes, Preset T3 Host Action Hotkeys & Accessibility Permission Gating

    @MainActor
    func testT3SidebarCmd1To9KeyCodesForwardingHostActionCommandGateAndDynamicAccessibilityPermission() async throws {
        // 1. Exact Carbon non-contiguous virtual keyCodes for T3 ⌘1…⌘9 (5=0x17, 6=0x16, 7=0x1A, 8=0x1C, 9=0x19)
        let expectedCodes: [Int: CGKeyCode] = [
            1: 0x12, 2: 0x13, 3: 0x14, 4: 0x15, 5: 0x17,
            6: 0x16, 7: 0x1A, 8: 0x1C, 9: 0x19
        ]
        for digit in 1...9 {
            XCTAssertEqual(
                T3HostAdapter.keyCode(forSidebarDigit: digit),
                expectedCodes[digit],
                "Mismatch for T3 ⌘\(digit) Carbon virtual keyCode"
            )
        }
        XCTAssertNil(T3HostAdapter.keyCode(forSidebarDigit: 0))
        XCTAssertNil(T3HostAdapter.keyCode(forSidebarDigit: 10))

        // 2. Wire store + T3HostAdapter with RecordingT3SystemBackend + HotkeyCenter
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let t3System = RecordingT3SystemBackend()
        let t3Host = T3HostAdapter.noop(availability: .available(), system: t3System)
        let router = RecordingSilentHostRouter()
        let resolver = StaticMapHostResolver(hosts: [
            "claude:t3-live": .t3(.init(threadId: "t3-thr-77", workspaceRoot: "/tmp/t3-ws", environmentId: "env-1"))
        ])
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(
            t3Host: t3Host,
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        let backend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)
        var presentedConfirmations: [ActionIntent] = []
        hotkeyCenter.onPresentCommandConfirmation = { presentedConfirmations.append($0) }

        // Initially no T3 ⌘1…⌘9 shortcut bound -> Accessibility permission NOT needed
        let deniedSnap = DeckPermissionSnapshot(accessibility: .denied, notifications: .denied)
        let reqInitial = DeckPermissionRequirement.evaluate(
            snapshot: deniedSnap,
            preferences: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
        XCTAssertEqual(reqInitial.first { $0.kind == .accessibility }?.neededByCurrentConfig, false)

        // Bind F19 -> T3 ⌘8 and F20 -> first preset T3 Host Action ("Code Review")
        let f19 = try XCTUnwrap(HotkeyShortcut.functionKey(19))
        let f20 = try XCTUnwrap(HotkeyShortcut.functionKey(20))
        let firstCommand = try XCTUnwrap(store.preferences.commands.first)
        XCTAssertEqual(hotkeyCenter.bind(f19, to: .t3Sidebar(digit: 8)), .bound(f19))
        XCTAssertEqual(hotkeyCenter.bind(f20, to: .t3HostCommand(firstCommand.id)), .bound(f20))

        // Accessibility permission is NOW needed because T3 is enabled AND T3 ⌘8 is bound!
        let reqWithT3Sidebar = DeckPermissionRequirement.evaluate(
            snapshot: deniedSnap,
            preferences: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
        XCTAssertEqual(reqWithT3Sidebar.first { $0.kind == .accessibility }?.neededByCurrentConfig, true)

        // Pressing F19 silently activates T3 and forwards ⌘8 (Carbon keyCode 0x1C)
        XCTAssertTrue(backend.simulatePress(f19))
        await Self.waitUntil { t3System.postedKeyCodes == [CGKeyCode(kVK_ANSI_8)] }
        XCTAssertEqual(t3System.postedKeyCodes, [CGKeyCode(kVK_ANSI_8)])
        XCTAssertEqual(t3System.activateCount, 1)

        // Verify Accessibility-denied path prompts only once and reports actionable Chinese warning
        t3System.accessibilityTrusted = false
        let warning1 = await t3Host.activateAndSelectShortcut(3)
        XCTAssertTrue(warning1?.contains("辅助功能") == true)
        XCTAssertEqual(t3System.accessibilityPromptCount, 1)
        let warning2 = await t3Host.activateAndSelectShortcut(4)
        XCTAssertTrue(warning2?.contains("辅助功能") == true)
        XCTAssertEqual(t3System.accessibilityPromptCount, 1, "Accessibility prompt must only be shown once per session")
        XCTAssertEqual(t3System.postedKeyCodes, [CGKeyCode(kVK_ANSI_8)], "No CGEvent may be posted while Accessibility is denied")
        t3System.accessibilityTrusted = true

        // Ingest a T3-hosted session and press F20 -> drafts CommandGate intent & invokes confirmation presenter
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T11:20:00.000Z",
            sessions: [
                Self.makeAggregate(id: "claude:t3-live", harness: .claude, state: .waitingInput, cwd: "/tmp/t3-ws")
            ]
        ))
        XCTAssertTrue(backend.simulatePress(f20))
        XCTAssertEqual(presentedConfirmations.count, 1)
        XCTAssertEqual(store.intent?.prompt, firstCommand.prompt)
        store.cancelIntent()

        // Disabling T3 integration unregisters both T3 global hotkeys AND drops Accessibility requirement to false!
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        hotkeyCenter.sync()
        XCTAssertFalse(backend.registeredCombos.contains(f19.combo))
        XCTAssertFalse(backend.registeredCombos.contains(f20.combo))
        let reqT3Disabled = DeckPermissionRequirement.evaluate(
            snapshot: deniedSnap,
            preferences: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
        XCTAssertEqual(reqT3Disabled.first { $0.kind == .accessibility }?.neededByCurrentConfig, false)

        // Re-enabling T3 integration restores registration of saved T3 hotkeys
        XCTAssertTrue(store.edit(.t3IntegrationEnabled(true)))
        hotkeyCenter.sync()
        XCTAssertTrue(backend.registeredCombos.contains(f19.combo))
        XCTAssertTrue(backend.registeredCombos.contains(f20.combo))
    }

    // MARK: - Seam 5: Quick Switcher Keyboard Search, Unbound/All Filtering, Arrow Navigation & Silent Enter Jump

    @MainActor
    func testQuickSwitcherSummonsViaHotkeySearchesAcrossSessionFieldsFiltersUnboundNavigatesAndSilentlyJumps() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam5-\(UUID().uuidString)", isDirectory: true)
        let anchoredRepo = sandbox.appendingPathComponent("AnchoredCore", isDirectory: true)
        let freeRepoA = sandbox.appendingPathComponent("PaymentsAPI", isDirectory: true)
        let freeRepoB = sandbox.appendingPathComponent("MobileShell", isDirectory: true)
        try FileManager.default.createDirectory(at: anchoredRepo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freeRepoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freeRepoB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let router = RecordingSilentHostRouter()
        let resolver = StaticMapHostResolver(hosts: [
            "claude:anchored-work": .vscode(workspacePath: anchoredRepo.path),
            "codex:unbound-pay": .codexDesktop(nativeSessionId: "unbound-pay", workspacePath: freeRepoA.path),
            "pi:901:unbound-mob": .wezterm(paneId: "5", unixSocket: "/tmp/wez.sock"),
            "agy:status-only": .statusOnly(kind: .iterm2)
        ])
        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(
            persistence: prefStore,
            defaultProject: nil,
            hostResolver: resolver,
            hostRouter: router
        )
        XCTAssertTrue(store.edit(.upsertAnchor(
            DeckAnchor(label: "Core", target: .workspace(path: anchoredRepo.path, preferredHost: .vscode))
        )))

        let switcher = QuickSwitcherModel(store: store)
        let backend = FakeHotkeyPlatformBackend()
        let hotkeyCenter = HotkeyCenter(store: store, backend: backend)
        var summonCount = 0
        hotkeyCenter.onSummonQuickSwitcher = { summonCount += 1 }

        let optK = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.option])
        XCTAssertEqual(hotkeyCenter.bind(optK, to: .quickSwitcher), .bound(optK))
        XCTAssertTrue(backend.simulatePress(optK))
        XCTAssertEqual(summonCount, 1)

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T12:00:10.000Z",
            sessions: [
                Self.makeAggregate(
                    id: "claude:anchored-work", harness: .claude, state: .working,
                    cwd: anchoredRepo.path, title: "Core migration", updatedAt: "2026-12-21T12:00:09.000Z"
                ),
                Self.makeAggregate(
                    id: "codex:unbound-pay", harness: .codex, state: .working,
                    cwd: freeRepoA.path, title: "Stripe webhook retry", updatedAt: "2026-12-21T12:00:05.000Z"
                ),
                Self.makeAggregate(
                    id: "pi:901:unbound-mob", harness: .pi, state: .waitingInput,
                    cwd: freeRepoB.path, title: "Device pairing flow", updatedAt: "2026-12-21T12:00:04.000Z",
                    blockerSummary: "Approve USB entitlement"
                ),
                Self.makeAggregate(
                    id: "agy:status-only", harness: .agy, state: .working,
                    cwd: "/tmp/iterm-ws", title: "iTerm observer", updatedAt: "2026-12-21T12:00:03.000Z"
                )
            ]
        ))

        // 1. Default view prioritizes Attention Queue (pi:901:unbound-mob) and ranks unbound working ahead of anchored working
        XCTAssertEqual(switcher.results.count, 4)
        XCTAssertEqual(switcher.results.first?.id, "pi:901:unbound-mob")
        XCTAssertEqual(switcher.selectedItem?.id, "pi:901:unbound-mob")

        // 2. Toggle to `.unboundOnly` scope filters out sessions already bound to a DeckAnchor
        switcher.toggleScope()
        XCTAssertEqual(switcher.scope, .unboundOnly)
        XCTAssertFalse(switcher.results.contains { $0.id == "claude:anchored-work" })
        XCTAssertEqual(Set(switcher.results.map(\.id)), ["pi:901:unbound-mob", "codex:unbound-pay", "agy:status-only"])

        // 3. Substring & fuzzy search across title / workspace / Harness / Host / blocker summary
        switcher.query = "stripe codex"
        XCTAssertEqual(switcher.results.map(\.id), ["codex:unbound-pay"])
        XCTAssertEqual(switcher.selectedItem?.id, "codex:unbound-pay")

        switcher.query = "entitlement wezterm"
        XCTAssertEqual(switcher.results.map(\.id), ["pi:901:unbound-mob"])

        // 4. Arrow navigation (`↓` / `↑` wrap-around) + `↩` instant silent Host jump & dismiss signal
        switcher.query = ""
        XCTAssertEqual(switcher.results.map(\.id), ["pi:901:unbound-mob", "codex:unbound-pay", "agy:status-only"])
        switcher.moveSelection(by: 1)
        XCTAssertEqual(switcher.selectedItem?.id, "codex:unbound-pay")

        let submitRoutable = await switcher.submitSelection()
        if case .jumpedAndShouldDismiss(let jumpedSession, let outcome) = submitRoutable {
            XCTAssertEqual(jumpedSession.id, "codex:unbound-pay")
            XCTAssertTrue(outcome.didJump)
        } else {
            XCTFail("Expected .jumpedAndShouldDismiss, got \(submitRoutable)")
        }
        XCTAssertEqual(router.jumpedSessionIDs, ["codex:unbound-pay"])

        // 5. Pressing `↩` on a status-only terminal surfaces non-fatal inline hint without broken scripting
        switcher.moveSelection(by: 1)
        XCTAssertEqual(switcher.selectedItem?.id, "agy:status-only")
        let submitStatusOnly = await switcher.submitSelection()
        if case .statusOnlyHint(let hint) = submitStatusOnly {
            XCTAssertTrue(hint.contains("请在原应用中打开会话"))
        } else {
            XCTFail("Expected .statusOnlyHint for iTerm2 session, got \(submitStatusOnly)")
        }
        XCTAssertEqual(router.jumpedSessionIDs, ["codex:unbound-pay"])

        // 6. Escape signals immediate panel dismissal & SettingsSearchIndex exposes Ticket #6 entries while retiring 6-slot entries
        XCTAssertEqual(switcher.handleEscape(), .shouldDismiss)
        XCTAssertTrue(SettingsSearchIndex.search("anchor").contains { $0.id == "anchors" && $0.pane == .workspaces })
        XCTAssertTrue(SettingsSearchIndex.search("f13").contains { $0.id == "global-hotkeys" && $0.pane == .automation })
        XCTAssertTrue(SettingsSearchIndex.search("速切").contains { $0.id == "quick-switcher" && $0.pane == .automation })
        XCTAssertTrue(SettingsSearchIndex.search("侧边栏").contains { $0.id == "t3-sidebar-hotkeys" && $0.pane == .automation })
        let allIDs = Set(SettingsSearchIndex.all.map(\.id))
        XCTAssertFalse(allIDs.contains("slot-bindings"))
        XCTAssertFalse(allIDs.contains("live-slot-order"))
    }

    // MARK: - Seam 6: MADE90 97-Key Status Light Real-Time Sync for Attention Queue & 0…N Anchors

    @MainActor
    func testMade90KeyMatrixAutoSyncsAttentionQueueAndAnchorPhysicalKeysIncludingHiveF13Overrides() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam6-\(UUID().uuidString)", isDirectory: true)
        let repoA = sandbox.appendingPathComponent("RepoA", isDirectory: true)
        let repoB = sandbox.appendingPathComponent("RepoB", isDirectory: true)
        let repoIdle = sandbox.appendingPathComponent("RepoEmpty", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoIdle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1460_0000,
            vendorID: 0x3854,
            productID: 0x0101,
            manufacturer: "MelGeek",
            product: "MADE90 PW-USB",
            transport: "USB",
            usagePage: 0xFF60,
            usage: 0x61,
            maxInputReportSize: 64,
            maxOutputReportSize: 64,
            maxFeatureReportSize: 0
        )
        let descriptor = Made90DeviceDescriptor(
            id: "fake-made90-t6",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let adapter = Made90LightingAdapter(transport: transport)

        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(persistence: prefStore, defaultProject: nil)

        // Configure Attention Queue on HIVE-remapped F13 -> explicit physical key `.numpad0`,
        // Anchor A on HIVE-remapped F14 -> explicit physical key `.numpad1`,
        // Anchor B on native physical `.numpad2` (`kVK_ANSI_Keypad2`, auto-inferred without explicit override!),
        // Anchor Empty on HIVE-remapped F15 -> explicit physical key `.numpad3` (0 active sessions -> quiet background!).
        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        let f14 = try XCTUnwrap(HotkeyShortcut.functionKey(14))
        let f15 = try XCTUnwrap(HotkeyShortcut.functionKey(15))
        let numpad2Shortcut = HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Keypad2), modifiers: [])
        XCTAssertEqual(numpad2Shortcut.inferredMade90Key, .numpad2)
        XCTAssertNil(f13.inferredMade90Key, "F13 has no dedicated MADE90 switch and requires explicit HIVE physical key")

        XCTAssertTrue(store.edit(.setHotkey(.attentionQueue, f13)))
        XCTAssertTrue(store.edit(.setAttentionIndicatorMode(.explicit(.numpad0))))
        XCTAssertTrue(store.edit(.upsertAnchor(DeckAnchor(
            label: "RepoA",
            target: .workspace(path: repoA.path, preferredHost: .t3),
            shortcut: f14,
            made90IndicatorKey: .numpad1
        ))))
        XCTAssertTrue(store.edit(.upsertAnchor(DeckAnchor(
            label: "RepoB",
            target: .workspace(path: repoB.path, preferredHost: .codexDesktop),
            shortcut: numpad2Shortcut,
            made90IndicatorKey: nil
        ))))
        XCTAssertTrue(store.edit(.upsertAnchor(DeckAnchor(
            label: "RepoEmpty",
            target: .workspace(path: repoIdle.path, preferredHost: .t3),
            shortcut: f15,
            made90IndicatorKey: .numpad3
        ))))

        XCTAssertTrue(store.edit(.keyMatrixBackgroundColor("0A0E14")))
        XCTAssertTrue(store.edit(.keyMatrixEnabled(true)))
        adapter.bind(to: store)

        // Ingest sessions:
        // - RepoA has both `.working` and `.error` -> Anchor A physical key (.numpad1) must reflect highest urgency (.error)!
        // - RepoB has `.working` -> Anchor B auto-inferred physical key (.numpad2) reflects `.working`!
        // - Pi session elsewhere has `.waitingInput` -> Attention Queue top item is `.waitingInput`, so `.numpad0` reflects `.waitingInput`!
        // - RepoEmpty has 0 active sessions -> `.numpad3` stays quiet background color (#0A0E14)!
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T12:15:00.000Z",
            sessions: [
                Self.makeAggregate(id: "claude:repoA-work", harness: .claude, state: .working, cwd: repoA.path, updatedAt: "2026-12-21T12:14:01.000Z"),
                Self.makeAggregate(id: "codex:repoA-err", harness: .codex, state: .error, reason: "runtime_error", cwd: repoA.path, updatedAt: "2026-12-21T12:14:05.000Z"),
                Self.makeAggregate(id: "agy:repoB-work", harness: .agy, state: .working, cwd: repoB.path, updatedAt: "2026-12-21T12:14:06.000Z"),
                Self.makeAggregate(id: "pi:500:wait", harness: .pi, state: .waitingInput, cwd: "/tmp/other", updatedAt: "2026-12-21T12:14:09.000Z")
            ]
        ))

        let snap = store.surfaceSnapshot
        let waitingColor = DeckColorHex.made90Color(snap.colorHex(for: .waitingInput))
        let errorColor = DeckColorHex.made90Color(snap.colorHex(for: .error))
        let workingColor = DeckColorHex.made90Color(snap.colorHex(for: .working))
        let quietBg = Made90Color(r: 0x0A, g: 0x0E, b: 0x14)

        XCTAssertEqual(snap.keyColors[.numpad0], waitingColor, "Attention Queue key reflects top pending waiting_input color")
        XCTAssertEqual(snap.keyColors[.numpad1], errorColor, "RepoA Anchor key reflects highest-urgency unseen error color")
        XCTAssertEqual(snap.keyColors[.numpad2], workingColor, "RepoB Anchor auto-inferred numpad2 key reflects working color")
        XCTAssertNil(snap.keyColors[.numpad3], "Empty workspace Anchor omits indicator override so quiet background applies")

        await adapter.syncAndSendNow()
        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertEqual(adapter.snapshot().activeZone, .full)
        let matrixColors = try XCTUnwrap(Ticket4SeamsTests.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertEqual(matrixColors[Made90Key.numpad0.ledIndex], waitingColor)
        XCTAssertEqual(matrixColors[Made90Key.numpad1.ledIndex], errorColor)
        XCTAssertEqual(matrixColors[Made90Key.numpad2.ledIndex], workingColor)
        XCTAssertEqual(matrixColors[Made90Key.numpad3.ledIndex], quietBg)

        // When RepoA's error is acknowledged, RepoA's highest urgency drops to `.working` -> `.numpad1` updates in real time!
        store.acknowledgeSession("codex:repoA-err")
        await adapter.syncAndSendNow()
        let updatedMatrix = try XCTUnwrap(Ticket4SeamsTests.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertEqual(updatedMatrix[Made90Key.numpad1.ledIndex], workingColor)

        adapter.stopSynchronously()
    }

    // MARK: - Seam 7: Internalized HotkeyCenter Recording Lifecycle & Pure Settings Form Helpers

    @MainActor
    func testHotkeyCenterRecordingLifecycleSuspendsRestoresSwitchesTargetsAndEvaluatesSyntheticKeyEvents() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t6-seam7-recording-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let prefStore = PreferenceStore(url: sandbox.appendingPathComponent("preferences.json"))
        let store = DeckStore(persistence: prefStore, defaultProject: nil)
        let backend = FakeHotkeyPlatformBackend(symbolicHotKeys: [
            SystemSymbolicHotKey(keyCode: UInt16(kVK_Space), carbonModifiers: UInt32(cmdKey), enabled: true)
        ])
        let center = HotkeyCenter(store: store, backend: backend)

        var centerCommits: [(DeckHotkeyTarget, HotkeyShortcut?, HotkeyBindOutcome)] = []
        center.onRecordingCommitted = { target, shortcut, outcome in
            centerCommits.append((target, shortcut, outcome))
        }

        let f13 = try XCTUnwrap(HotkeyShortcut.functionKey(13))
        let optSpace = HotkeyShortcut(keyCode: UInt16(kVK_Space), modifiers: [.option])
        XCTAssertEqual(center.bind(f13, to: .attentionQueue), .bound(f13))
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // 1. Start recording suspends global hotkeys & disables system symbolic hotkeys; endRecording() restores both
        center.beginRecording(for: .quickSwitcher)
        XCTAssertTrue(center.isRecordingSuspended)
        XCTAssertEqual(center.activeRecordingTarget, .quickSwitcher)
        XCTAssertTrue(backend.registeredCombos.isEmpty)
        XCTAssertTrue(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.suspendSymbolicCount, 1)
        XCTAssertEqual(backend.resumeSymbolicCount, 0)
        XCTAssertTrue(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.activeMonitorCount, 1)
        XCTAssertEqual(backend.installMonitorCount, 1)
        XCTAssertEqual(backend.removeMonitorCount, 0)

        // Mismatched endRecording(for:) is ignored while recording another target
        center.endRecording(for: .toggleDashboard)
        XCTAssertEqual(center.activeRecordingTarget, .quickSwitcher)
        XCTAssertTrue(backend.hasKeyDownMonitor)

        center.endRecording()
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.suspendSymbolicCount, 1)
        XCTAssertEqual(backend.resumeSymbolicCount, 1)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.activeMonitorCount, 0)
        XCTAssertEqual(backend.removeMonitorCount, 1)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // 2. Switching directly from Target A to Target B tears down Target A's monitor and keeps symbolic hotkeys balanced
        center.beginRecording(for: .quickSwitcher)
        XCTAssertEqual(backend.installMonitorCount, 2)
        XCTAssertEqual(backend.removeMonitorCount, 1)
        XCTAssertEqual(backend.activeMonitorCount, 1)
        XCTAssertEqual(backend.suspendSymbolicCount, 2)
        XCTAssertEqual(backend.resumeSymbolicCount, 1)

        // Trigger a rejection on Target A first to confirm switching clears Target A's rejection
        let bareA = HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_ANSI_A), modifierFlags: [], charactersIgnoringModifiers: "a")
        XCTAssertTrue(backend.sendKeyDown(bareA))
        XCTAssertNotNil(center.recordingRejection(for: .quickSwitcher))

        center.beginRecording(for: .toggleDashboard)
        XCTAssertEqual(center.activeRecordingTarget, .toggleDashboard)
        XCTAssertNil(center.recordingRejection)
        XCTAssertNil(center.recordingRejection(for: .quickSwitcher))
        XCTAssertEqual(backend.installMonitorCount, 3, "Target B must install a fresh monitor")
        XCTAssertEqual(backend.removeMonitorCount, 2, "Switching A -> B must tear down Target A's monitor first")
        XCTAssertEqual(backend.activeMonitorCount, 1)
        XCTAssertEqual(backend.suspendSymbolicCount, 2, "Symbolic hotkeys must NOT be double-suspended across target switches")
        XCTAssertEqual(backend.resumeSymbolicCount, 1)

        center.endRecording(for: .toggleDashboard)
        XCTAssertEqual(backend.removeMonitorCount, 3)
        XCTAssertEqual(backend.activeMonitorCount, 0)
        XCTAssertEqual(backend.suspendSymbolicCount, 2)
        XCTAssertEqual(backend.resumeSymbolicCount, 2, "Symbolic hotkeys must be restored exactly once on final end")
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // 3. Synthetic keyDown evaluation: modifier-only ignored, F21-F24 rejected, Esc cancels, valid commits, Delete clears
        var sessionCommits: [(HotkeyShortcut?, HotkeyBindOutcome)] = []
        center.beginRecording(for: .quickSwitcher) { shortcut, outcome in
            sessionCommits.append((shortcut, outcome))
        }

        // 3a. Modifier-only keyDown is consumed and ignored; remains recording
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_Command), modifierFlags: [.command])))
        XCTAssertEqual(center.activeRecordingTarget, .quickSwitcher)
        XCTAssertTrue(backend.hasKeyDownMonitor)
        XCTAssertNil(center.recordingRejection)
        XCTAssertTrue(sessionCommits.isEmpty)

        // 3b. Unmapped F21 (encoded via charactersIgnoringModifiers Unicode scalar NSF21FunctionKey) sets recordingRejection
        let f21Scalar = String(UnicodeScalar(NSF21FunctionKey)!)
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(
            keyCode: 0x80,
            modifierFlags: [],
            charactersIgnoringModifiers: f21Scalar
        )))
        XCTAssertEqual(center.activeRecordingTarget, .quickSwitcher, "Rejection keeps recorder armed so user can retry")
        XCTAssertTrue(center.recordingRejection(for: .quickSwitcher)?.contains("F21") == true)
        XCTAssertTrue(center.recordingRejection(for: .quickSwitcher)?.contains("F13–F20") == true)
        XCTAssertNil(center.recordingRejection(for: .toggleDashboard))
        XCTAssertTrue(sessionCommits.isEmpty)

        // 3c. Esc cancels recording, clears rejection, tears down monitor, restores symbolic hotkeys & global registrations
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_Escape), modifierFlags: [])))
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertNil(center.recordingRejection)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])
        XCTAssertTrue(sessionCommits.isEmpty)

        // 3d. Re-enter recording, reject F24 first, then commit valid Opt+Space -> clears rejection, binds & re-registers
        center.beginRecording(for: .quickSwitcher) { shortcut, outcome in
            sessionCommits.append((shortcut, outcome))
        }
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: 0x81, modifierFlags: [], specialFunctionNumber: 24)))
        XCTAssertTrue(center.recordingRejection(for: .quickSwitcher)?.contains("F24") == true)

        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(
            keyCode: UInt16(kVK_Space),
            modifierFlags: [.option],
            charactersIgnoringModifiers: " "
        )))
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertNil(center.recordingRejection)
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(store.preferences.hotkeyBindings.quickSwitcher, optSpace)
        XCTAssertEqual(Set(backend.registeredCombos), [f13.combo, optSpace.combo])
        XCTAssertEqual(sessionCommits.count, 1)
        XCTAssertEqual(sessionCommits.last?.0, optSpace)
        XCTAssertEqual(sessionCommits.last?.1, .bound(optSpace))
        XCTAssertEqual(centerCommits.last?.0, .quickSwitcher)
        XCTAssertEqual(centerCommits.last?.1, optSpace)
        XCTAssertEqual(center.noticeMessage(for: .bound(optSpace), target: .quickSwitcher), "已绑定 ⌥Space → 搜索会话")

        // 3e. Delete clears existing binding, tears down monitor, restores symbolic hotkeys & keeps other hotkeys active
        center.beginRecording(for: .quickSwitcher) { shortcut, outcome in
            sessionCommits.append((shortcut, outcome))
        }
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_Delete), modifierFlags: [])))
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertNil(store.preferences.hotkeyBindings.quickSwitcher)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])
        XCTAssertEqual(sessionCommits.count, 2)
        XCTAssertNil(sessionCommits.last?.0)
        XCTAssertEqual(sessionCommits.last?.1, .unbound)
        XCTAssertEqual(center.noticeMessage(for: .unbound, target: .quickSwitcher), "已解除「搜索会话」快捷键")

        // 4. Window-close teardown (`endRecording()`) after target switch & rejection leaks ZERO monitors or symbolic suppression
        center.beginRecording(for: .quickSwitcher)
        XCTAssertTrue(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: 0x80, modifierFlags: [], specialFunctionNumber: 22)))
        XCTAssertNotNil(center.recordingRejection(for: .quickSwitcher))
        center.beginRecording(for: .toggleDashboard)
        XCTAssertEqual(backend.activeMonitorCount, 1)

        // Simulate NSWindowDelegate.windowWillClose / windowDidMiniaturize calling endRecording() unconditionally
        center.endRecording()
        XCTAssertNil(center.activeRecordingTarget)
        XCTAssertFalse(center.isRecordingSuspended)
        XCTAssertNil(center.recordingRejection)
        XCTAssertEqual(backend.activeMonitorCount, 0)
        XCTAssertFalse(backend.hasKeyDownMonitor)
        XCTAssertEqual(backend.installMonitorCount, backend.removeMonitorCount)
        XCTAssertFalse(backend.isSymbolicHotKeysSuspended)
        XCTAssertEqual(backend.suspendSymbolicCount, backend.resumeSymbolicCount)
        XCTAssertEqual(backend.registeredCombos, [f13.combo])

        // Post-teardown keyDown is not consumed & repeated endRecording() is idempotent
        XCTAssertFalse(backend.sendKeyDown(HotkeyRecordedKeyEvent(keyCode: UInt16(kVK_Space), modifierFlags: [.option])))
        let resumeBefore = backend.resumeSymbolicCount
        let removeBefore = backend.removeMonitorCount
        center.endRecording()
        XCTAssertEqual(backend.resumeSymbolicCount, resumeBefore)
        XCTAssertEqual(backend.removeMonitorCount, removeBefore)
    }

    func testSettingsAnchorDraftAndPermissionsOrderingHelpers() throws {
        // 1. Empty workspace host choices gate T3 cleanly and effectiveHost falls back to Codex Desktop
        XCTAssertTrue(SettingsAnchorDraft.availableEmptyWorkspaceHosts(t3Enabled: true).contains(.t3))
        XCTAssertFalse(SettingsAnchorDraft.availableEmptyWorkspaceHosts(t3Enabled: false).contains(.t3))

        var draft = SettingsAnchorDraft()
        XCTAssertFalse(draft.canSubmit)
        XCTAssertNil(draft.buildWorkspaceAnchor(t3Enabled: true))
        XCTAssertEqual(draft.effectiveHost(t3Enabled: true), .t3)
        XCTAssertEqual(draft.effectiveHost(t3Enabled: false), .codexDesktop)

        draft.preferredHost = .cursor
        XCTAssertEqual(draft.effectiveHost(t3Enabled: false), .cursor)

        // 2. Applying selected workspace populates path and fills blank label without clobbering custom label
        draft.applySelectedWorkspace(path: "  /tmp/my-repo  ", suggestedLabel: "my-repo")
        XCTAssertTrue(draft.canSubmit)
        XCTAssertEqual(draft.label, "my-repo")
        draft.label = "Custom Name"
        draft.applySelectedWorkspace(path: "/tmp/other-repo", suggestedLabel: "other-repo")
        XCTAssertEqual(draft.label, "Custom Name")

        draft.preferredHost = .t3
        let built = try XCTUnwrap(draft.buildWorkspaceAnchor(t3Enabled: false))
        XCTAssertEqual(built.label, "Custom Name")
        XCTAssertEqual(built.target, .workspace(path: "/tmp/other-repo", preferredHost: .codexDesktop))

        let updatedHost = SettingsAnchorDraft.updatingWorkspaceHost(built, to: .vscode)
        XCTAssertEqual(updatedHost.target, .workspace(path: "/tmp/other-repo", preferredHost: .vscode))

        let updatedIndicator = SettingsAnchorDraft.updatingIndicatorMode(updatedHost, to: .explicit(.numpad4))
        XCTAssertEqual(updatedIndicator.indicatorKeyMode, .explicit(.numpad4))

        draft.reset()
        XCTAssertFalse(draft.canSubmit)
        XCTAssertEqual(draft.label, "")
        XCTAssertEqual(draft.path, "")

        // 3. Permissions ordering places items needing attention first while preserving group order
        var prefs = DeckPreferences(projects: [])
        prefs.notifications = true
        let snapshot = DeckPermissionSnapshot(accessibility: .granted, notifications: .denied)
        let evaluated = DeckPermissionRequirement.evaluate(
            snapshot: snapshot,
            preferences: prefs,
            t3DetectedAvailable: false
        )
        let ordered = SettingsPermissionsOrdering.prioritized(evaluated)
        XCTAssertEqual(ordered.first?.kind, .notifications)
        XCTAssertTrue(ordered.first?.needsAttention == true)
        XCTAssertFalse(SettingsPermissionsOrdering.defaultTroubleshootingExpanded(
            missingPermissionCount: 0,
            signingIsStable: true,
            highlightedEntryID: nil
        ))
        XCTAssertTrue(SettingsPermissionsOrdering.defaultTroubleshootingExpanded(
            missingPermissionCount: 0,
            signingIsStable: true,
            highlightedEntryID: "perm-tcc-reset"
        ))
    }

    // MARK: - Helpers

    static func makeAggregate(
        id: String,
        harness: DeckHarness,
        state: DeckState,
        reason: String = "running",
        lifecycle: MonitorLifecycle = .alive,
        cwd: String,
        title: String? = nil,
        updatedAt: String = "2026-12-21T10:00:00.000Z",
        blockerSummary: String? = nil
    ) -> MonitorSessionAggregate {
        let blockers = blockerSummary.map {
            [MonitorPendingBlocker(blockerId: "b-\(id)", kind: "permission_approval", summary: $0)]
        } ?? []
        let inst = MonitorInstanceState(
            instanceId: id,
            sessionId: id,
            harness: harness,
            primaryState: state,
            reason: reason,
            lifecycle: lifecycle,
            stateSince: updatedAt,
            lastSeenAt: updatedAt,
            pendingBlockers: blockers,
            metadata: MonitorInstanceMetadata(cwd: cwd, title: title ?? id)
        )
        return MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: state,
            rootState: state,
            rootReason: reason,
            updatedAt: updatedAt,
            instances: [inst]
        )
    }

    @MainActor
    static func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

// MARK: - Unified Boundary Double for HotkeyPlatformBackend

@MainActor
final class FakeHotkeyPlatformBackend: HotkeyPlatformBackend {
    var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    var symbolicHotKeys: [SystemSymbolicHotKey]

    private(set) var registeredByToken: [HotkeyRegistrationToken: HotkeyKeyCombo] = [:]
    private(set) var unregisterCallCount = 0
    private(set) var isSymbolicHotKeysSuspended = false
    private(set) var suspendSymbolicCount = 0
    private(set) var resumeSymbolicCount = 0
    private(set) var installMonitorCount = 0
    private(set) var removeMonitorCount = 0
    private(set) var activeMonitorCount = 0

    private var stubbedStatuses: [HotkeyKeyCombo: OSStatus] = [:]
    private var keyDownHandler: (@MainActor (HotkeyRecordedKeyEvent) -> Bool)?

    init(symbolicHotKeys: [SystemSymbolicHotKey] = []) {
        self.symbolicHotKeys = symbolicHotKeys
    }

    var registeredCombos: [HotkeyKeyCombo] {
        registeredByToken.keys.sorted().compactMap { registeredByToken[$0] }
    }

    var hasKeyDownMonitor: Bool {
        keyDownHandler != nil
    }

    func stubStatus(_ status: OSStatus, for combo: HotkeyKeyCombo) {
        stubbedStatuses[combo] = status
    }

    func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus {
        let combo = HotkeyKeyCombo(keyCode: keyCode, carbonModifiers: carbonModifiers)
        if let stubbed = stubbedStatuses[combo], stubbed != noErr {
            return stubbed
        }
        registeredByToken[token] = combo
        return noErr
    }

    func unregisterHotKey(token: HotkeyRegistrationToken) {
        if registeredByToken.removeValue(forKey: token) != nil {
            unregisterCallCount += 1
        }
    }

    func unregisterAll() {
        unregisterCallCount += registeredByToken.count
        registeredByToken.removeAll()
    }

    func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] {
        symbolicHotKeys.filter(\.enabled)
    }

    func suspendSystemSymbolicHotKeys() {
        guard !isSymbolicHotKeysSuspended else { return }
        isSymbolicHotKeysSuspended = true
        suspendSymbolicCount += 1
    }

    func resumeSystemSymbolicHotKeys() {
        guard isSymbolicHotKeysSuspended else { return }
        isSymbolicHotKeysSuspended = false
        resumeSymbolicCount += 1
    }

    func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool) {
        if keyDownHandler != nil {
            removeMonitorCount += 1
            activeMonitorCount -= 1
        }
        keyDownHandler = handler
        installMonitorCount += 1
        activeMonitorCount += 1
    }

    func removeKeyDownMonitor() {
        guard keyDownHandler != nil else { return }
        keyDownHandler = nil
        removeMonitorCount += 1
        activeMonitorCount -= 1
    }

    @discardableResult
    func simulatePress(_ shortcut: HotkeyShortcut) -> Bool {
        guard let token = registeredByToken.first(where: { $0.value == shortcut.combo })?.key else {
            return false
        }
        onHotKeyPressed?(token)
        return true
    }

    @discardableResult
    func sendKeyDown(_ event: HotkeyRecordedKeyEvent) -> Bool {
        keyDownHandler?(event) ?? false
    }
}

struct StaticMapHostResolver: SessionHostResolving {
    let hosts: [String: DeckHost]

    func resolveHosts(for snapshot: MonitorSnapshot, t3Enabled: Bool) -> ResolvedSnapshotHosts {
        ResolvedSnapshotHosts(hostsBySessionID: hosts)
    }
}

@MainActor
final class RecordingSilentHostRouter: HostRouting {
    struct OpenedWorkspace: Equatable {
        let path: String
        let host: DeckHostKind
    }

    private(set) var jumpedSessionIDs: [String] = []
    private(set) var jumpedT3ThreadIDs: [String] = []
    private(set) var openedWorkspaces: [OpenedWorkspace] = []

    func jump(to session: DeckSession, t3Enabled: Bool) async -> HostJumpOutcome {
        guard session.host.supportsJump else {
            return .statusOnly(hostName: session.host.displayName, message: DeckHost.statusOnlyHint)
        }
        jumpedSessionIDs.append(session.id)
        return .jumped(host: session.host.kind, detail: session.id)
    }

    func jumpToT3Thread(
        threadId: String,
        environmentId: String?,
        fallbackWorkspacePath: String?,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        guard t3Enabled else { return .failed(host: .t3, message: "T3 disabled") }
        jumpedT3ThreadIDs.append(threadId)
        return .jumped(host: .t3, detail: threadId)
    }

    func openNewSessionInHost(
        workspacePath: String,
        preferredHost: DeckHostKind,
        t3Enabled: Bool
    ) async -> HostJumpOutcome {
        if preferredHost == .t3 && !t3Enabled {
            return .failed(host: .t3, message: "T3 集成未启用。")
        }
        openedWorkspaces.append(.init(path: workspacePath, host: preferredHost))
        return .jumped(host: preferredHost, detail: workspacePath)
    }
}

@MainActor
final class RecordingT3SystemBackend: T3SystemBackend, @unchecked Sendable {
    var accessibilityTrusted = true
    private(set) var activateCount = 0
    private(set) var accessibilityPromptCount = 0
    private(set) var postedKeyCodes: [CGKeyCode] = []

    nonisolated func resolveInstalledAppURL(bundleIdentifiers: [String]) -> URL? { nil }
    nonisolated func isExecutableFile(atPath path: String) -> Bool { true }

    nonisolated func runCLI(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        gracePeriod: TimeInterval
    ) async throws -> SubprocessOutput {
        SubprocessOutput(exitCode: 0, stdout: Data("{}".utf8))
    }

    func activateT3App(fallbackAppURL: URL?) async -> Bool {
        activateCount += 1
        return true
    }

    func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if !accessibilityTrusted && prompt {
            accessibilityPromptCount += 1
        }
        return accessibilityTrusted
    }

    func postCommandKeyShortcut(keyCode: CGKeyCode) async -> Bool {
        postedKeyCodes.append(keyCode)
        return true
    }
}


