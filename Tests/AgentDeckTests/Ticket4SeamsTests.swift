import AgentDeckCore
import Foundation
import Made90Lighting
import XCTest

final class Ticket4SeamsTests: XCTestCase {
    // MARK: - Seam 1: Device-Agnostic DisplaySurface Broadcast Contract & Legacy followSlot Migration

    @MainActor
    func testDeckStoreBroadcastsUnifiedSnapshotToDisplaySurfacesAndMigratesLegacyFollowSlot() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t4-seam1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Legacy preferences.json with retired per-slot/followSelected followSlot values decodes cleanly
        //    into ambientEnabled and strips followSlot on save.
        let legacyOffURL = tempDir.appendingPathComponent("legacy-off.json")
        try Data("""
        {"followSlot": -1, "projects": []}
        """.utf8).write(to: legacyOffURL)
        let loadedOff = PreferenceStore(url: legacyOffURL).load(defaultProject: nil)
        XCTAssertNil(loadedOff.warning)
        XCTAssertFalse(loadedOff.value.ambientEnabled)

        let prefsURL = tempDir.appendingPathComponent("preferences.json")
        let legacySlotJSON = """
        {
          "followSlot": 3,
          "nativeAmbient": true,
          "projects": [],
          "profiles": [
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "name": "Legacy Slot Profile",
              "commands": [],
              "colors": {},
              "followSlot": -2
            }
          ]
        }
        """
        try Data(legacySlotJSON.utf8).write(to: prefsURL)

        let prefStore = PreferenceStore(url: prefsURL)
        let store = DeckStore(persistence: prefStore, defaultProject: nil)
        XCTAssertNil(store.message)
        XCTAssertTrue(store.preferences.ambientEnabled)
        XCTAssertEqual(store.preferences.profiles.first?.ambientEnabled, true)

        XCTAssertTrue(store.edit(.ambientEnabled(false)))
        XCTAssertFalse(store.preferences.ambientEnabled)
        XCTAssertTrue(store.edit(.applyLightingPreset(.standard)))
        XCTAssertTrue(store.preferences.ambientEnabled)

        let savedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: prefsURL)) as? [String: Any]
        )
        XCTAssertEqual(savedJSON["ambientEnabled"] as? Bool, true)
        XCTAssertNil(savedJSON["followSlot"], "Retired followSlot key must be stripped on save")
        let savedProfiles = try XCTUnwrap(savedJSON["profiles"] as? [[String: Any]])
        XCTAssertEqual(savedProfiles.first?["ambientEnabled"] as? Bool, true)
        XCTAssertNil(savedProfiles.first?["followSlot"], "Retired profile followSlot key must be stripped on save")

        // 2. Registering a DisplaySurface immediately delivers the current snapshot, then broadcasts
        //    unbounded active sessions, ordered Attention Queue, single macroState, and keyColors.
        let surface = RecordingDisplaySurface(surfaceID: "test-surface-1")
        store.registerSurface(surface)
        XCTAssertEqual(surface.snapshots.count, 1)
        XCTAssertEqual(surface.lastSnapshot?.sessions.count, 0)
        XCTAssertEqual(surface.lastSnapshot?.macroState, .idle)

        let monitorSnapshot = MonitorSnapshot(
            capturedAt: "2026-12-21T07:00:00.000Z",
            sessions: [
                Self.aggregate(id: "claude:w1", harness: .claude, state: .working, cwd: "/tmp/ws-1", title: "Work 1", updatedAt: "2026-12-21T06:59:01.000Z"),
                Self.aggregate(id: "claude:w2", harness: .claude, state: .working, cwd: "/tmp/ws-2", title: "Work 2", updatedAt: "2026-12-21T06:59:02.000Z"),
                Self.aggregate(id: "codex:w3", harness: .codex, state: .working, cwd: "/tmp/ws-3", title: "Work 3", updatedAt: "2026-12-21T06:59:03.000Z"),
                Self.aggregate(id: "agy:w4", harness: .agy, state: .working, cwd: "/tmp/ws-4", title: "Work 4", updatedAt: "2026-12-21T06:59:04.000Z"),
                Self.aggregate(id: "pi:1001:wait1", harness: .pi, state: .waitingInput, reason: "permission_approval", cwd: "/tmp/ws-5", title: "Wait Pi", updatedAt: "2026-12-21T06:59:20.000Z", blockerSummary: "Approve bash test"),
                Self.aggregate(id: "codex:err1", harness: .codex, state: .error, reason: "runtime_error", cwd: "/tmp/ws-6", title: "Err Codex", updatedAt: "2026-12-21T06:59:15.000Z", errorMessage: "Build failed"),
                Self.aggregate(id: "agy:fin1", harness: .agy, state: .finished, reason: "turn_completed", cwd: "/tmp/ws-7", title: "Done AGY", updatedAt: "2026-12-21T06:59:10.000Z"),
                Self.aggregate(id: "claude:idle1", harness: .claude, state: .idle, reason: "initialized", cwd: "/tmp/ws-8", title: "Idle Claude", updatedAt: "2026-12-21T06:58:00.000Z"),
                Self.aggregate(id: "codex:stale1", harness: .codex, state: .stale, reason: "heartbeat_timeout", cwd: "/tmp/ws-9", title: "Stale Codex", updatedAt: "2026-12-21T06:57:00.000Z")
            ]
        )
        store.ingestSnapshot(monitorSnapshot)

        let postIngest = try XCTUnwrap(surface.lastSnapshot)
        XCTAssertEqual(postIngest.sessions.count, 9, "All 9 active sessions must broadcast without 6-slot truncation")
        XCTAssertEqual(
            postIngest.attentionQueue.map(\.id),
            ["pi:1001:wait1", "codex:err1", "agy:fin1"],
            "Attention Queue strictly orders waiting_input > unseen error > unseen finished"
        )
        XCTAssertEqual(
            postIngest.macroState,
            .error,
            "Default macro state priority distills unseen error > waiting_input > unseen finished > working > idle"
        )

        // 3. Acknowledging unseen error immediately broadcasts updated macroState (.waitingInput)
        store.acknowledgeSession("codex:err1")
        XCTAssertEqual(surface.lastSnapshot?.macroState, .waitingInput)
        XCTAssertEqual(surface.lastSnapshot?.attentionQueue.map(\.id), ["pi:1001:wait1", "agy:fin1"])

        // 3b. With waiting_input absent, unseen finished takes precedence over working by default,
        // and acknowledging finished falls back to working.
        let finishedOverWorking = DeckSurfaceSnapshot.resolveMacroState(
            sessions: postIngest.sessions.filter { $0.id == "claude:w1" || $0.id == "agy:fin1" }
        )
        XCTAssertEqual(finishedOverWorking, .finished)

        // 4. Customizing lighting priorityOrder (promoting .working above .waitingInput and .finished) broadcasts immediately
        var customLighting = store.preferences.lighting
        customLighting.movePriority(.working, by: -2)
        XCTAssertTrue(store.edit(.updateLighting(customLighting)))
        XCTAssertEqual(surface.lastSnapshot?.macroState, .working)

        // 5. Updating Made90Key indicators broadcasts resolved Made90Color map ready for Ticket #6 bindings
        store.setKeyIndicatorStates([
            .f12: .waitingInput,
            .numpad1: .working
        ])
        XCTAssertEqual(
            surface.lastSnapshot?.keyColors[.f12],
            Made90Color(r: 0xFF, g: 0xB8, b: 0x00)
        )
        XCTAssertEqual(
            surface.lastSnapshot?.keyColors[.numpad1],
            Made90Color(r: 0x24, g: 0x84, b: 0xFF)
        )

        store.setKeyIndicators([
            .escape: .color(Made90Color(r: 0x12, g: 0x34, b: 0x56)),
            .numpad2: .state(.finished)
        ])
        XCTAssertEqual(
            surface.lastSnapshot?.keyColors[.escape],
            Made90Color(r: 0x12, g: 0x34, b: 0x56)
        )
        XCTAssertEqual(
            surface.lastSnapshot?.keyColors[.numpad2],
            Made90Color(r: 0x30, g: 0xD1, b: 0x58)
        )

        // 6. Unregistering stops further broadcasts to that surface
        let countBeforeUnregister = surface.snapshots.count
        store.unregisterSurface(id: surface.surfaceID)
        store.acknowledgeSession("agy:fin1")
        XCTAssertEqual(surface.snapshots.count, countBeforeUnregister)
    }

    // MARK: - Seam 2: MADE90 201-LED Single-Hue Global Priority Ambient Lightbox Surface

    private static func wiredTransport() -> SeamFakeMade90Transport {
        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1420_0000,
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
            id: "fake-made90-seam2",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        return SeamFakeMade90Transport(devices: [descriptor])
    }

    @MainActor
    func testTransitionDemoAdvancesFromNativeIdleWithoutAnOpenKeyboardConnection() async {
        let clock = SeamTestClock()
        let transport = Self.wiredTransport()
        let adapter = Made90LightingAdapter(transport: transport, nowProvider: clock.now)
        defer { adapter.stopSynchronously() }
        adapter.start(source: { .dynamic(sessions: [], config: .focus) }, status: { _ in })
        await adapter.syncAndSendNow()
        XCTAssertNil(transport.currentConnection(), "Idle should preserve onboard lighting without opening HID")
        adapter.triggerPreview(.transitionDemo(), config: .focus)
        clock.advance(by: .milliseconds(1300))
        // No monitor event or explicit sync is needed to move from idle to the working preview.
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(1)) { adapter.snapshot().active }
        XCTAssertTrue(adapter.snapshot().active)
        XCTAssertTrue(adapter.snapshot().currentMode?.contains("预览") == true)
        clock.advance(by: .seconds(12))
        await Ticket3SeamsTests.waitUntil(timeout: .seconds(1)) { !adapter.snapshot().active }
        XCTAssertFalse(adapter.snapshot().active)
        XCTAssertEqual(transport.currentConnection()?.snapshotWrites().last,
                       Made90Protocol.takeoverPacket(enabled: false, target: .wired))
    }

    @MainActor
    func testMade90AmbientDisplaySurfaceProjectsSingleGlobalPriorityStateAndConfigurableFinishedRule() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t4-seam2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = SeamTestClock()
        let transport = Self.wiredTransport()
        let adapter = Made90LightingAdapter(
            transport: transport,
            keepaliveInterval: .milliseconds(600),
            nowProvider: clock.now
        )

        let prefStore = PreferenceStore(url: tempDir.appendingPathComponent("preferences.json"))
        let store = DeckStore(persistence: prefStore, defaultProject: nil)

        var config = AmbientLightingConfig.standard
        config.brightness = 1.0
        config.transitionSeconds = 0.0
        config.urgentTransitionSeconds = 0.0
        config.transitionCurve = .none
        config.setRule(
            AmbientStateRule(
                enabled: true, color: "FFAA00", style: .steady,
                periodSeconds: 1.0, minBrightness: 0.2, maxBrightness: 1.0,
                flashCount: 2, flashOnSeconds: 0.3, flashGapSeconds: 0.2
            ),
            for: .waitingInput
        )
        config.setRule(
            AmbientStateRule(
                enabled: true, color: "0088FF", style: .pingPong,
                periodSeconds: 2.0, minBrightness: 0.2, maxBrightness: 1.0,
                flashCount: 2, flashOnSeconds: 0.3, flashGapSeconds: 0.2
            ),
            for: .working
        )
        config.setRule(
            AmbientStateRule(
                enabled: true, color: "00CC66", style: .steady,
                periodSeconds: 1.5, minBrightness: 0.2, maxBrightness: 1.0,
                flashCount: 2, flashOnSeconds: 0.3, flashGapSeconds: 0.2
            ),
            for: .finished
        )
        config.setRule(
            AmbientStateRule(
                enabled: true, color: "F5F8FF", style: .releaseNative,
                periodSeconds: 4.0, minBrightness: 0.15, maxBrightness: 0.7,
                flashCount: 2, flashOnSeconds: 0.3, flashGapSeconds: 0.2
            ),
            for: .idle
        )
        XCTAssertTrue(store.edit(.updateLighting(config)))
        XCTAssertTrue(store.edit(.nativeAmbient(true)))

        adapter.bind(to: store)
        XCTAssertTrue(store.registeredSurfaceIDs.contains(adapter.surfaceID))

        // 1. Concurrent multi-state sessions (waiting_input + 2 working + 2 unseen finished + idle):
        //    All 201 LEDs must project ONLY waiting_input (#FFAA00), never segmenting or mixing colors.
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T08:00:00.000Z",
            sessions: [
                Self.aggregate(id: "pi:2001:wait", harness: .pi, state: .waitingInput, reason: "permission_approval", cwd: "/tmp/a", title: "Wait", blockerSummary: "Approve cmd"),
                Self.aggregate(id: "claude:work1", harness: .claude, state: .working, cwd: "/tmp/b", title: "Work 1"),
                Self.aggregate(id: "codex:work2", harness: .codex, state: .working, cwd: "/tmp/c", title: "Work 2"),
                Self.aggregate(id: "agy:fin1", harness: .agy, state: .finished, reason: "turn_completed", cwd: "/tmp/d", title: "Fin 1"),
                Self.aggregate(id: "claude:fin2", harness: .claude, state: .finished, reason: "turn_completed", cwd: "/tmp/e", title: "Fin 2"),
                Self.aggregate(id: "codex:idle1", harness: .codex, state: .idle, reason: "initialized", cwd: "/tmp/f", title: "Idle 1")
            ]
        ))
        await adapter.syncAndSendNow()

        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertEqual(adapter.snapshot().activeZone, .ambientOnly)
        let waitingAmbientColors = try Self.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertEqual(waitingAmbientColors.count, 201)
        XCTAssertTrue(
            waitingAmbientColors.allSatisfy { $0 == Made90Color(r: 0xFF, g: 0xAA, b: 0x00) },
            "All 201 ambient LEDs must render the single highest-priority waiting_input hue without mixing working/finished colors"
        )

        // A steady color edit does not change the mode label or schedule a future animation tick.
        var updated = config.rule(for: .waitingInput)
        updated.color = "00AAFF"
        config.setRule(updated, for: .waitingInput)
        XCTAssertTrue(store.edit(.updateLighting(config)))
        XCTAssertEqual(store.ambientLive.snapshot.rgb.map { Array($0.prefix(3)) }, [0x00, 0xAA, 0xFF])

        // 2. When waiting_input resolves, unseen finished (2 sessions) wins over working (2 sessions) by default:
        //    Configurable `finished` rule (#00CC66) projects uniformly across all 201 LEDs.
        clock.advance(by: .milliseconds(350))
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T08:00:10.000Z",
            sessions: [
                Self.aggregate(id: "claude:work1", harness: .claude, state: .working, cwd: "/tmp/b", title: "Work 1"),
                Self.aggregate(id: "codex:work2", harness: .codex, state: .working, cwd: "/tmp/c", title: "Work 2"),
                Self.aggregate(id: "agy:fin1", harness: .agy, state: .finished, reason: "turn_completed", cwd: "/tmp/d", title: "Fin 1"),
                Self.aggregate(id: "claude:fin2", harness: .claude, state: .finished, reason: "turn_completed", cwd: "/tmp/e", title: "Fin 2")
            ]
        ))
        await adapter.syncAndSendNow()
        let finishedAmbientColors = try Self.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertEqual(finishedAmbientColors.count, 201)
        XCTAssertTrue(
            finishedAmbientColors.allSatisfy { $0 == Made90Color(r: 0x00, g: 0xCC, b: 0x66) },
            "Configurable finished rule must drive all 201 LEDs when unseen finished outranks working"
        )

        // 3. Acknowledging unseen finished immediately yields back to working (2 sessions):
        //    Spatial ping-pong varies brightness across the 201 LEDs while keeping 100% single-hue #0088FF (r == 0).
        store.acknowledgeSession("agy:fin1")
        store.acknowledgeSession("claude:fin2")
        clock.advance(by: .milliseconds(250))
        await adapter.syncAndSendNow()
        let workingAmbientColors = try Self.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertEqual(workingAmbientColors.count, 201)
        XCTAssertTrue(workingAmbientColors.allSatisfy { $0.r == 0 && $0.b > $0.g })
        let maxBlue = workingAmbientColors.map(\.b).max() ?? 0
        let minBlue = workingAmbientColors.map(\.b).min() ?? 255
        XCTAssertGreaterThan(maxBlue, minBlue, "Ping-pong spatial waveform must modulate across the 201-LED lightbox")

        // 4. When remaining sessions settle to idle, macro state releases native lighting (.releaseNative -> 0x85(0)).
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T08:00:20.000Z",
            sessions: [
                Self.aggregate(id: "agy:fin1", harness: .agy, state: .finished, reason: "turn_completed", cwd: "/tmp/d", title: "Fin 1"),
                Self.aggregate(id: "codex:idle1", harness: .codex, state: .idle, reason: "initialized", cwd: "/tmp/f", title: "Idle 1")
            ]
        ))
        clock.advance(by: .milliseconds(100))
        await adapter.syncAndSendNow()
        XCTAssertFalse(adapter.snapshot().active)
        XCTAssertNil(adapter.snapshot().activeZone)
        XCTAssertEqual(conn.snapshotWrites().last, Made90Protocol.takeoverPacket(enabled: false, target: .wired))

        adapter.stopSynchronously()
    }

    static func extractLatestAmbientColors(from reports: [Data]) throws -> [Made90Color] {
        var lampMap: [Int: Made90Color] = [:]
        var collecting = false
        for packet in reports.reversed() {
            guard packet.count == 64,
                  packet[0] == Made90Protocol.magicPrefix,
                  packet[1] == Made90Protocol.cmdRGBChunk else {
                if collecting { break }
                continue
            }
            let isFinal = (packet[8] == 0x01)
            if !collecting {
                guard isFinal else { continue }
                collecting = true
            }
            let count = Int(packet[9]) | (Int(packet[10]) << 8)
            let hwStart = Int(packet[11]) | (Int(packet[12]) << 8)
            for idx in 0..<count {
                let offset = 13 + idx * 3
                lampMap[hwStart + idx] = Made90Color(
                    r: packet[offset],
                    g: packet[offset + 1],
                    b: packet[offset + 2]
                )
            }
            if hwStart == Made90Geometry.ambientStartLampID || hwStart == 0 {
                break
            }
        }
        return try (0..<Made90Geometry.ambientLampCount).map { offset in
            try XCTUnwrap(lampMap[Made90Geometry.ambientStartLampID + offset])
        }
    }

    // MARK: - Seam 3: Optional MADE90 97-Key Matrix Status Light Mode & Clean Factory Backlight Restore

    @MainActor
    func testOptionalMade90KeyMatrixModeDrivesBoundIndicatorKeysQuietBackgroundAndRestoresFactoryBacklight() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t4-seam3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = SeamTestClock()
        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1430_0000,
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
            id: "fake-made90-seam3",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let adapter = Made90LightingAdapter(
            transport: transport,
            keepaliveInterval: .milliseconds(600),
            nowProvider: clock.now
        )

        let prefsURL = tempDir.appendingPathComponent("preferences.json")
        let prefStore = PreferenceStore(url: prefsURL)
        let store = DeckStore(persistence: prefStore, defaultProject: nil)

        // 1. Default off: preserves factory key backlights (0x02 ambient-only even when key indicators exist)
        XCTAssertFalse(store.preferences.lighting.keyMatrixEnabled)
        XCTAssertFalse(store.surfaceSnapshot.keyMatrixEnabled)
        XCTAssertTrue(store.edit(.nativeAmbient(true)))
        adapter.bind(to: store)

        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-21T09:00:00.000Z",
            sessions: [
                Self.aggregate(id: "claude:w1", harness: .claude, state: .working, cwd: "/tmp/a", title: "Work")
            ]
        ))
        store.setKeyIndicators([
            .f12: .state(.waitingInput),
            .numpad1: .state(.working),
            .escape: .color(Made90Color(r: 0x99, g: 0x11, b: 0xEE))
        ])
        await adapter.syncAndSendNow()

        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertEqual(adapter.snapshot().activeZone, .ambientOnly)
        XCTAssertNil(Self.extractLatestKeyMatrixColors(from: conn.snapshotWrites()),
                     "Key LEDs 0..<97 must never be written while 97-key status mode is disabled")

        // 2. Configure quiet background color & enable 97-key status mode -> .full (0x03, 18 RGB packets)
        XCTAssertTrue(store.edit(.keyMatrixBackgroundColor(" #0a0E14 ")))
        XCTAssertFalse(store.edit(.keyMatrixBackgroundColor("invalid-hex")))
        XCTAssertEqual(store.preferences.lighting.keyMatrixBackgroundColor, "0A0E14")
        XCTAssertEqual(store.surfaceSnapshot.keyMatrixBackgroundColor, Made90Color(r: 0x0A, g: 0x0E, b: 0x14))

        XCTAssertTrue(store.edit(.keyMatrixEnabled(true)))
        XCTAssertTrue(store.preferences.lighting.keyMatrixEnabled)
        XCTAssertTrue(store.surfaceSnapshot.keyMatrixEnabled)
        XCTAssertEqual(prefStore.load(defaultProject: nil).value.lighting.keyMatrixEnabled, true)
        XCTAssertEqual(prefStore.load(defaultProject: nil).value.lighting.keyMatrixBackgroundColor, "0A0E14")

        clock.advance(by: .milliseconds(100))
        await adapter.syncAndSendNow()
        XCTAssertEqual(adapter.snapshot().activeZone, .full)

        let keyColors = try XCTUnwrap(Self.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertEqual(keyColors.count, 97)
        XCTAssertEqual(keyColors[Made90Key.f12.ledIndex], Made90Color(r: 0xFF, g: 0xB8, b: 0x00))
        XCTAssertEqual(keyColors[Made90Key.numpad1.ledIndex], Made90Color(r: 0x24, g: 0x84, b: 0xFF))
        XCTAssertEqual(keyColors[Made90Key.escape.ledIndex], Made90Color(r: 0x99, g: 0x11, b: 0xEE))

        let boundIndices: Set<Int> = [
            Made90Key.f12.ledIndex,
            Made90Key.numpad1.ledIndex,
            Made90Key.escape.ledIndex
        ]
        for ledIndex in 0..<Made90Geometry.keyLampCount where !boundIndices.contains(ledIndex) {
            XCTAssertEqual(
                keyColors[ledIndex],
                Made90Color(r: 0x0A, g: 0x0E, b: 0x14),
                "Unbound key LED \(ledIndex) must be filled with configured quiet background color"
            )
        }

        // 3. Disabling 97-key mode while ambient stays active sends 0x85(0) release + 0x85(1) + 0x83(0x02) downgrade
        let writesBeforeDowngrade = conn.snapshotWrites().count
        XCTAssertTrue(store.edit(.keyMatrixEnabled(false)))
        clock.advance(by: .milliseconds(100))
        await adapter.syncAndSendNow()
        XCTAssertEqual(adapter.snapshot().activeZone, .ambientOnly)

        let downgradeBatch = Array(conn.snapshotWrites().dropFirst(writesBeforeDowngrade))
        XCTAssertGreaterThanOrEqual(downgradeBatch.count, 15)
        XCTAssertEqual(downgradeBatch[0], Made90Protocol.takeoverPacket(enabled: false, target: .wired))
        XCTAssertEqual(downgradeBatch[1], Made90Protocol.takeoverPacket(enabled: true, target: .wired))
        XCTAssertEqual(downgradeBatch[2], Made90Protocol.setZonesPacket(zone: .ambientOnly, target: .wired))

        // 4. Re-enabling 97-key mode and exiting synchronously flushes 0x85(0) and closes handle
        XCTAssertTrue(store.edit(.keyMatrixEnabled(true)))
        clock.advance(by: .milliseconds(100))
        await adapter.syncAndSendNow()
        XCTAssertEqual(adapter.snapshot().activeZone, .full)

        adapter.stopSynchronously(timeoutMilliseconds: 400)
        XCTAssertFalse(store.registeredSurfaceIDs.contains(adapter.surfaceID))
        XCTAssertFalse(store.isAmbientHardwareActive)
        XCTAssertTrue(conn.closedState())
        XCTAssertEqual(conn.snapshotWrites().last, Made90Protocol.takeoverPacket(enabled: false, target: .wired))

        // 5. Settings search index discovers MADE90 97-key matrix status light mode
        XCTAssertTrue(SettingsSearchIndex.search("97").contains { $0.id == "made90-key-matrix" && $0.pane == .hardware })
        XCTAssertTrue(SettingsSearchIndex.search("按键灯").contains { $0.id == "made90-key-matrix" })
    }

    static func extractLatestKeyMatrixColors(from reports: [Data]) -> [Made90Color]? {
        var lampMap: [Int: Made90Color] = [:]
        var collecting = false
        for packet in reports.reversed() {
            guard packet.count == 64,
                  packet[0] == Made90Protocol.magicPrefix,
                  packet[1] == Made90Protocol.cmdRGBChunk else {
                if collecting { break }
                continue
            }
            let isFinal = (packet[8] == 0x01)
            if !collecting {
                guard isFinal else { continue }
                collecting = true
            }
            let count = Int(packet[9]) | (Int(packet[10]) << 8)
            let hwStart = Int(packet[11]) | (Int(packet[12]) << 8)
            for idx in 0..<count {
                let offset = 13 + idx * 3
                lampMap[hwStart + idx] = Made90Color(
                    r: packet[offset],
                    g: packet[offset + 1],
                    b: packet[offset + 2]
                )
            }
            if hwStart == 0 || hwStart == Made90Geometry.ambientStartLampID {
                break
            }
        }
        guard (0..<Made90Geometry.keyLampCount).allSatisfy({ lampMap[$0] != nil }) else {
            return nil
        }
        return (0..<Made90Geometry.keyLampCount).compactMap { lampMap[$0] }
    }

    // MARK: - Seam 4: Built-In Graphical DisplaySurfaces (Menu Bar Icon, Popover, Main Dashboard) With 12+ Sessions

    @MainActor
    func testGraphicalDisplaySurfacesProjectTwelveConcurrentCrossHarnessSessionsWithoutSixItemTruncation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-t4-seam4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefStore = PreferenceStore(url: tempDir.appendingPathComponent("preferences.json"))
        let store = DeckStore(persistence: prefStore, defaultProject: nil)

        let popoverSurface = PopoverInteractionModel()
        store.registerSurface(popoverSurface)
        let dashboardSurface = store.dashboardSurface
        XCTAssertTrue(store.registeredSurfaceIDs.contains(popoverSurface.surfaceID))
        XCTAssertTrue(store.registeredSurfaceIDs.contains(dashboardSurface.surfaceID))

        // Ingest 12 concurrent active sessions spanning all 4 Harnesses (claude, codex, agy, pi),
        // multiple workspaces, and all 6 canonical states with explicit blocking summaries.
        let aggregates: [MonitorSessionAggregate] = [
            Self.aggregate(
                id: "pi:3001:wait-a", harness: .pi, state: .waitingInput, reason: "permission_approval",
                cwd: "/Users/dev/Repos/Alpha/sub", workspaceRoot: "/Users/dev/Repos/Alpha",
                title: "Pi Approval Alpha", updatedAt: "2026-12-21T10:00:12.000Z",
                blockerSummary: "Approve bash: rm -rf build"
            ),
            Self.aggregate(
                id: "claude:wait-b", harness: .claude, state: .waitingInput, reason: "user_question",
                cwd: "/Users/dev/Repos/Beta",
                title: "Claude Question Beta", updatedAt: "2026-12-21T10:00:11.000Z",
                blockerSummary: "Select target database schema"
            ),
            Self.aggregate(
                id: "codex:err-a", harness: .codex, state: .error, reason: "runtime_error",
                cwd: "/Users/dev/Repos/Alpha",
                title: "Codex Crash Alpha", updatedAt: "2026-12-21T10:00:10.000Z",
                errorMessage: "Sandbox network timeout"
            ),
            Self.aggregate(
                id: "agy:fin-a", harness: .agy, state: .finished, reason: "turn_completed",
                cwd: "/Users/dev/Repos/Gamma",
                title: "AGY Completed Gamma", updatedAt: "2026-12-21T10:00:09.000Z"
            ),
            Self.aggregate(
                id: "claude:work-1", harness: .claude, state: .working,
                cwd: "/Users/dev/Repos/Alpha", title: "Claude Work 1", updatedAt: "2026-12-21T10:00:08.000Z"
            ),
            Self.aggregate(
                id: "codex:work-2", harness: .codex, state: .working,
                cwd: "/Users/dev/Repos/Beta", title: "Codex Work 2", updatedAt: "2026-12-21T10:00:07.000Z"
            ),
            Self.aggregate(
                id: "agy:work-3", harness: .agy, state: .working,
                cwd: "/Users/dev/Repos/Gamma", title: "AGY Work 3", updatedAt: "2026-12-21T10:00:06.000Z"
            ),
            Self.aggregate(
                id: "pi:3002:work-4", harness: .pi, state: .working,
                cwd: "/Users/dev/Repos/Delta", title: "Pi Work 4", updatedAt: "2026-12-21T10:00:05.000Z"
            ),
            Self.aggregate(
                id: "claude:work-5", harness: .claude, state: .working,
                cwd: "/Users/dev/Repos/Epsilon", title: "Claude Work 5", updatedAt: "2026-12-21T10:00:04.000Z"
            ),
            Self.aggregate(
                id: "codex:idle-1", harness: .codex, state: .idle, reason: "initialized",
                cwd: "/Users/dev/Repos/Zeta", title: "Codex Idle 1", updatedAt: "2026-12-21T10:00:03.000Z"
            ),
            Self.aggregate(
                id: "agy:idle-2", harness: .agy, state: .idle, reason: "initialized",
                cwd: "/Users/dev/Repos/Eta", title: "AGY Idle 2", updatedAt: "2026-12-21T10:00:02.000Z"
            ),
            Self.aggregate(
                id: "claude:stale-1", harness: .claude, state: .stale, reason: "heartbeat_timeout",
                cwd: "/Users/dev/Repos/Theta", title: "Claude Stale 1", updatedAt: "2026-12-21T10:00:01.000Z"
            )
        ]

        store.ingestSnapshot(MonitorSnapshot(capturedAt: "2026-12-21T10:00:15.000Z", sessions: aggregates))

        // 1. Menu Bar Status Icon Surface consumes DeckSurfaceSnapshot accurately
        let menuSignature = MenuBarStatusSignature(snapshot: store.surfaceSnapshot)
        XCTAssertEqual(menuSignature.errors, 1)
        XCTAssertEqual(menuSignature.pending, 2)
        XCTAssertEqual(menuSignature.running, 5)
        XCTAssertEqual(menuSignature.finished, 1)
        XCTAssertEqual(StatusBarIconSurface.tone(for: menuSignature), .error)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: menuSignature), " 1")
        let tip = StatusBarIconSurface.tooltip(for: menuSignature)
        XCTAssertTrue(tip.contains("1 个异常"))
        XCTAssertTrue(tip.contains("2 个等待处理"))
        XCTAssertTrue(tip.contains("5 个工作中"))

        // 2. Menu Bar Popover DisplaySurface renders ALL 12 sessions (4 attention + 8 secondary), zero 6-item cap!
        let popoverParts = popoverSurface.partitionItems()
        XCTAssertEqual(
            popoverParts.attention.map(\.id),
            ["pi:3001:wait-a", "claude:wait-b", "codex:err-a", "agy:fin-a"]
        )
        XCTAssertEqual(popoverParts.secondary.count, 8, "Secondary popover list must not truncate to 6 slots")
        XCTAssertEqual(popoverSurface.visibleItems.count, 12)

        let piWaitItem = try XCTUnwrap(popoverParts.attention.first { $0.id == "pi:3001:wait-a" })
        XCTAssertEqual(piWaitItem.harness, .pi)
        XCTAssertEqual(piWaitItem.harnessLabel, "Pi")
        XCTAssertEqual(piWaitItem.workspaceName, "Alpha")
        XCTAssertEqual(piWaitItem.workspacePath, "/Users/dev/Repos/Alpha")
        XCTAssertEqual(piWaitItem.state, .waitingInput)
        XCTAssertEqual(piWaitItem.blockingSummary, "Approve bash: rm -rf build")
        XCTAssertEqual(piWaitItem.attentionRank, 1)

        let codexErrItem = try XCTUnwrap(popoverParts.attention.first { $0.id == "codex:err-a" })
        XCTAssertEqual(codexErrItem.harnessLabel, "Codex")
        XCTAssertEqual(codexErrItem.blockingSummary, "Sandbox network timeout")
        XCTAssertEqual(codexErrItem.attentionRank, 3)

        popoverSurface.toggleFilter(.running)
        XCTAssertEqual(popoverSurface.visibleItems.count, 5)
        popoverSurface.toggleFilter(.running)
        XCTAssertEqual(popoverSurface.visibleItems.count, 12)

        // 3. Main Dashboard DisplaySurface renders ALL 12 concurrent active sessions with Harness & workspace filtering
        XCTAssertEqual(dashboardSurface.items.count, 12, "Main Dashboard must project all 12 active sessions without 6-card cap")
        XCTAssertEqual(dashboardSurface.attentionItems.count, 4)
        XCTAssertEqual(Set(dashboardSurface.activeHarnesses), Set([DeckHarness.claude, .codex, .agy, .pi]))

        store.harnessFilter = .claude
        XCTAssertEqual(dashboardSurface.harnessFilter, .claude)
        XCTAssertEqual(dashboardSurface.items.map(\.id), ["claude:wait-b", "claude:work-1", "claude:work-5", "claude:stale-1"])
        store.harnessFilter = nil
        XCTAssertNil(dashboardSurface.harnessFilter)

        let alphaProject = try XCTUnwrap(store.allProjects.first { $0.name == "Alpha" })
        store.filter = alphaProject.id
        XCTAssertEqual(dashboardSurface.projectFilter, alphaProject.id)
        XCTAssertEqual(
            Set(dashboardSurface.items.map(\.id)),
            Set(["pi:3001:wait-a", "codex:err-a", "claude:work-1"])
        )
        store.filter = nil
        XCTAssertNil(dashboardSurface.projectFilter)
        XCTAssertEqual(dashboardSurface.items.count, 12)
    }

    // MARK: - Fixture Helpers

    static func aggregate(
        id: String,
        harness: DeckHarness,
        state: DeckState,
        lifecycle: MonitorLifecycle = .alive,
        reason: String = "running",
        cwd: String,
        workspaceRoot: String? = nil,
        title: String,
        updatedAt: String = "2026-12-21T07:00:00.000Z",
        turnGeneration: Int = 1,
        blockerSummary: String? = nil,
        errorMessage: String? = nil
    ) -> MonitorSessionAggregate {
        let blockers: [MonitorPendingBlocker] = blockerSummary.map {
            [MonitorPendingBlocker(blockerId: "blk-\(id)", kind: "permission_approval", summary: $0, toolName: "Bash")]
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
            turnGeneration: turnGeneration,
            pendingBlockers: blockers,
            metadata: MonitorInstanceMetadata(
                cwd: cwd,
                workspaceRoot: workspaceRoot,
                title: title,
                model: "test-model"
            ),
            errorMessage: errorMessage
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
}

@MainActor
private final class RecordingDisplaySurface: DisplaySurface {
    let surfaceID: String
    private(set) var snapshots: [DeckSurfaceSnapshot] = []
    var lastSnapshot: DeckSurfaceSnapshot? { snapshots.last }

    init(surfaceID: String) {
        self.surfaceID = surfaceID
    }

    func render(snapshot: DeckSurfaceSnapshot) {
        snapshots.append(snapshot)
    }
}
