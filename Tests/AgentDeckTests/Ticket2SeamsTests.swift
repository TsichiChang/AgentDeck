import AgentDeckCore
import Foundation
import Made90Lighting
import XCTest

final class Ticket2SeamsTests: XCTestCase {
    // MARK: - Seam 1: SwiftPM AgentDeckCore & Legacy DeckPreferences Migration

    func testLegacyPreferencesWithRemovedCodexKeysDecodeAndStripRetiredKeysOnSave() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-seam1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefsURL = tempDir.appendingPathComponent("preferences.json")
        let legacyJSON = """
        {
          "favorites": ["sess-42"],
          "globalHotkeys": true,
          "menuBarStyle": "statusDot",
          "nativeAmbient": false,
          "nativeCommands": true,
          "nativeKeyboard": true,
          "openWindowOnLaunch": false,
          "projects": [],
          "refreshSeconds": 10
        }
        """
        try Data(legacyJSON.utf8).write(to: prefsURL)

        let store = PreferenceStore(url: prefsURL)
        let loaded = store.load(defaultProject: nil)
        XCTAssertNil(loaded.warning)
        XCTAssertTrue(loaded.value.globalHotkeys)
        XCTAssertEqual(loaded.value.favorites, ["sess-42"])
        XCTAssertEqual(loaded.value.menuBarStyle, .statusDot)
        XCTAssertFalse(loaded.value.openWindowOnLaunch)
        XCTAssertEqual(loaded.value.refreshSeconds, 10)
        XCTAssertFalse(loaded.value.nativeAmbient)

        let updated = try store.apply(.nativeAmbient(true), to: loaded.value)
        XCTAssertTrue(updated.nativeAmbient)

        let rawSaved = try Data(contentsOf: prefsURL)
        let savedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: rawSaved) as? [String: Any]
        )
        XCTAssertEqual(savedObject["nativeAmbient"] as? Bool, true)
        XCTAssertNil(savedObject["nativeKeyboard"], "Retired nativeKeyboard key must be stripped on save")
        XCTAssertNil(savedObject["nativeCommands"], "Retired nativeCommands key must be stripped on save")
    }

    // MARK: - Seam 2: Permission Surface (Accessibility & Notifications Only)

    func testPermissionsExposeOnlyAccessibilityAndNotifications() {
        XCTAssertEqual(DeckPermissionKind.allCases, [.accessibility, .notifications])
        XCTAssertTrue(DeckPermissionKind.allCases.allSatisfy { !$0.requiresRestartAfterGrant })
        XCTAssertTrue(
            DeckPermissionKind.allCases.allSatisfy { $0.systemSettingsURL?.scheme == "x-apple.systempreferences" }
        )

        let snap = DeckPermissionSnapshot(accessibility: .granted, notifications: .denied)
        XCTAssertEqual(snap.totalCount, 2)
        XCTAssertEqual(snap.grantedCount, 1)

        var prefs = DeckPreferences.initial(project: "/tmp/repo")
        let projectID = prefs.projects[0].id
        for slot in 1...SessionBoard.size {
            prefs.slotProjects[String(slot)] = projectID
        }
        prefs.nativeAmbient = true
        prefs.notifications = true

        let requirements = DeckPermissionRequirement.evaluate(
            snapshot: DeckPermissionSnapshot(accessibility: .denied, notifications: .denied),
            preferences: prefs
        )
        XCTAssertEqual(requirements.map(\.kind), [.accessibility, .notifications])
        XCTAssertEqual(requirements.first { $0.kind == .accessibility }?.neededByCurrentConfig, false)
        XCTAssertEqual(requirements.first { $0.kind == .notifications }?.needsAttention, true)
    }

    // MARK: - Seam 3: Made90LightingAdapter Lifecycle, Waveform, Keepalive & 400ms Sync Release

    @MainActor
    func testMade90LightingAdapterDrivesAmbientWaveformsReleaseNativeLiveMirrorAndSynchronousStop() async throws {
        let clock = SeamTestClock()
        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1410_0000,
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
            id: "fake-made90-wired",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let adapter = Made90LightingAdapter(
            transport: transport,
            keepaliveInterval: .milliseconds(600),
            nowProvider: clock.now
        )

        let project = DeckProject(path: "/tmp/project")
        let runningSession = DeckSession(
            thread: T3Thread(
                threadId: "run-1",
                projectId: "p",
                title: "Running",
                link: nil,
                status: "running",
                model: nil,
                providerInstanceId: nil,
                updatedAt: "2026-12-21T00:00:00Z",
                pinned: false,
                settled: false,
                blockedOnThreadWait: false,
                pendingRequestCount: 0,
                archived: false
            ),
            project: project
        )

        var currentSource: Made90AmbientSource = .dynamic(sessions: [runningSession], config: .focus)
        var statusLog: [String] = []
        var latestLive: AmbientLiveSnapshot = .inactive
        var windowVisible = true

        adapter.start(
            source: { currentSource },
            status: { statusLog.append($0) },
            live: { latestLive = $0 },
            isWindowVisible: { windowVisible }
        )

        // 1. Dynamic running waveform under .focus claims 0x85(1) + 0x83(0x02) + 12 ambient packets
        await adapter.syncAndSendNow()
        let firstSnap = adapter.snapshot()
        XCTAssertTrue(firstSnap.connected)
        XCTAssertTrue(firstSnap.active)
        XCTAssertEqual(firstSnap.framesSent, 1)
        XCTAssertEqual(firstSnap.ackTakeoverCount, 1)
        XCTAssertEqual(firstSnap.ackZonesCount, 1)
        XCTAssertEqual(firstSnap.ackFrameCount, 1)
        XCTAssertEqual(firstSnap.writeFailures, 0)
        XCTAssertTrue(firstSnap.message.contains("顶部 201 颗氛围灯已接管"))
        XCTAssertTrue(latestLive.hardwareActive)
        XCTAssertEqual(latestLive.rgb?.count, 201 * 3)

        let connection = try XCTUnwrap(transport.currentConnection())
        let initialWrites = connection.snapshotWrites()
        XCTAssertEqual(initialWrites.count, 14)
        XCTAssertEqual(initialWrites[0], Made90Protocol.takeoverPacket(enabled: true, target: .wired))
        XCTAssertEqual(initialWrites[1], Made90Protocol.setZonesPacket(zone: .ambientOnly, target: .wired))
        XCTAssertTrue(initialWrites.dropFirst(2).allSatisfy { $0[1] == Made90Protocol.cmdRGBChunk })

        // 2. Hidden window suppresses 603-byte live mirror buffer while continuing hardware updates
        windowVisible = false
        clock.advance(by: .milliseconds(250))
        await adapter.syncAndSendNow()
        XCTAssertEqual(adapter.snapshot().framesSent, 2)
        XCTAssertTrue(latestLive.hardwareActive)
        XCTAssertNil(latestLive.rgb)

        // 3. Idle under .focus emits .releaseNative (0x85(0)) while keeping connection open
        windowVisible = true
        currentSource = .dynamic(sessions: [], config: .focus)
        clock.advance(by: .milliseconds(250))
        await adapter.syncAndSendNow()
        let releasedSnap = adapter.snapshot()
        XCTAssertTrue(releasedSnap.connected)
        XCTAssertFalse(releasedSnap.active)
        XCTAssertFalse(latestLive.hardwareActive)
        XCTAssertNil(latestLive.rgb)
        XCTAssertEqual(connection.snapshotWrites().last, Made90Protocol.takeoverPacket(enabled: false, target: .wired))

        // 4. Solid #112233 re-acquires ambient zone and refreshes on 600ms keepalive
        currentSource = .solid("112233")
        clock.advance(by: .milliseconds(100))
        await adapter.syncAndSendNow()
        XCTAssertTrue(adapter.snapshot().active)
        XCTAssertEqual(adapter.snapshot().framesSent, 3)
        XCTAssertEqual(latestLive.rgb?.count, 201 * 3)
        XCTAssertEqual(Array(latestLive.rgb?.prefix(3) ?? []), [0x11, 0x22, 0x33])

        clock.advance(by: .milliseconds(650))
        await adapter.syncAndSendNow()
        XCTAssertEqual(adapter.snapshot().framesSent, 4, "Stationary frame must refresh once keepalive window elapses")

        // 5. Synchronous 400ms termination flushes 0x85(0) release and closes HID handle before returning
        adapter.stopSynchronously(timeoutMilliseconds: 400)
        XCTAssertTrue(connection.closedState())
        XCTAssertEqual(connection.snapshotWrites().last, Made90Protocol.takeoverPacket(enabled: false, target: .wired))
        XCTAssertFalse(statusLog.isEmpty)
    }

    // MARK: - Seam 4: CLI Diagnostics, Self-Check & Retired Codex Flag Rejection

    @MainActor
    func testCLIDiagnosticsAndAmbientSelfCheckUseMade90LightingAndRejectRemovedCodexFlags() async throws {
        // 1. CLI routing accepts supported flags, launches app cleanly with --project, and rejects retired Codex/replay flags
        XCTAssertEqual(AgentDeckCLI.parseAction(arguments: ["AgentDeck"]), .launchApp)
        XCTAssertEqual(AgentDeckCLI.parseAction(arguments: ["AgentDeck", "--project", "/tmp/demo"]), .launchApp)
        XCTAssertEqual(AgentDeckCLI.parseAction(arguments: ["AgentDeck", "--made90-doctor"]), .made90Doctor)
        XCTAssertEqual(AgentDeckCLI.parseAction(arguments: ["AgentDeck", "--list-hid"]), .listHID)
        XCTAssertEqual(
            AgentDeckCLI.parseAction(arguments: ["AgentDeck", "--made90-ambient-check", "--seconds", "10"]),
            .ambientCheck(try XCTUnwrap(Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "10"])))
        )
        XCTAssertNil(Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "0"]))
        XCTAssertNil(Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "25"]))

        for retired in [
            ["AgentDeck", "--made90-check"],
            ["AgentDeck", "--replay-codex-reports", "scenario.json", "--project", "/tmp/p"],
            ["AgentDeck", "--replay-signals", "trace.json", "--project", "/tmp/p"]
        ] {
            if case .invalidUsage = AgentDeckCLI.parseAction(arguments: retired) {
                // Expected rejection without launching GUI
            } else {
                XCTFail("Retired flag \(retired) must be rejected instead of launching NSApplication")
            }
        }

        // 2. Read-only --made90-doctor delegates to Made90HIDDiagnostics (0 opened devices, Work Louder rejected, Wired + 2.4G accepted)
        let interfaces = [
            Made90HIDInterfaceInfo(
                locationID: 1,
                vendorID: 0x303A,
                productID: 0x8360,
                manufacturer: "Work Louder",
                product: "Codex Micro",
                transport: "USB",
                usagePage: 0xFF60,
                usage: 0x61,
                maxInputReportSize: 64,
                maxOutputReportSize: 64,
                maxFeatureReportSize: 0
            ),
            Made90HIDInterfaceInfo(
                locationID: 2,
                vendorID: 0x3854,
                productID: 0x0303,
                manufacturer: "MelGeek",
                product: "MADE90 PW-2.4G",
                transport: "USB",
                usagePage: 0xFF60,
                usage: 0x61,
                maxInputReportSize: 64,
                maxOutputReportSize: 64,
                maxFeatureReportSize: 0
            )
        ]
        let doctorData = try AgentDeckDiagnostics.made90DoctorJSON(interfaces: interfaces)
        let report = try JSONDecoder().decode(Made90DiagnosticReport.self, from: doctorData)
        XCTAssertEqual(report.openedDevices, 0)
        XCTAssertEqual(report.candidateCount, 1)
        XCTAssertEqual(report.interfaces.first { $0.matches }?.target, .wireless24G)

        // 3. --made90-ambient-check runs all 4 stages via Made90LightingAdapter, verifies firmware ACKs, and releases on exit
        let wirelessInterface = interfaces[1]
        let descriptor = Made90DeviceDescriptor(
            id: "fake-24g",
            interface: wirelessInterface,
            identity: Made90DeviceIdentity(interface: wirelessInterface)
        )
        let checkClock = SeamTestClock()
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let options = try XCTUnwrap(Made90AmbientCheck.Options(arguments: ["--made90-ambient-check", "--seconds", "4"]))
        let exitCode = await Made90AmbientCheck.run(
            options,
            transport: transport,
            nowProvider: checkClock.now,
            stepSleep: { checkClock.advance(by: $0) }
        )
        XCTAssertEqual(exitCode, 0)
        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertTrue(conn.closedState())
        // 1 takeover(true) + 1 setZones(0x02) + 4 stages * 12 packets + 1 takeover(false) = 51 packets
        XCTAssertEqual(conn.snapshotWrites().count, 51)
        XCTAssertEqual(conn.snapshotWrites().last, Made90Protocol.takeoverPacket(enabled: false, target: .wireless24G))
    }

    // MARK: - Seam 5: Navigation, Search Index & Menu Bar Reflect Ambient Surface Only

    func testNavigationSearchAndMenuBarReflectAmbientSurfaceOnly() {
        XCTAssertEqual(DeckTab.allCases, [.dashboard, .commands, .lighting])
        XCTAssertEqual(DeckTab.allCases.map(\.title), ["控制台", "命令", "灯光"])

        XCTAssertEqual(SettingsSearchIndex.search("made90").map(\.id), ["made90-ambient"])
        let allEntryIDs = Set(SettingsSearchIndex.all.map(\.id))
        XCTAssertTrue(allEntryIDs.contains("made90-ambient"))
        XCTAssertFalse(allEntryIDs.contains("made90-hid"))
        XCTAssertFalse(allEntryIDs.contains("made90-commands"))
        XCTAssertFalse(allEntryIDs.contains("perm-input"))
        XCTAssertTrue(SettingsSearchIndex.search("codex").isEmpty)
        XCTAssertTrue(SettingsSearchIndex.search("输入监控").isEmpty)

        let activeSig = MenuBarStatusSignature(
            running: 1,
            pending: 2,
            errors: 0,
            hasSyncError: false,
            style: .smartCount,
            ambientActive: true
        )
        XCTAssertEqual(StatusBarIconRenderer.tone(for: activeSig), .waiting)
        XCTAssertEqual(StatusBarIconRenderer.badgeTitle(for: activeSig), " 2")
        XCTAssertTrue(StatusBarIconRenderer.tooltip(for: activeSig).contains("MADE90 光幕已接管"))

        let inactiveSig = MenuBarStatusSignature(
            running: 0,
            pending: 0,
            errors: 0,
            hasSyncError: false,
            style: .iconOnly,
            ambientActive: false
        )
        XCTAssertFalse(StatusBarIconRenderer.tooltip(for: inactiveSig).contains("MADE90"))
    }
}

// MARK: - External System Boundary Test Doubles (Made90HIDTransport)

final class SeamTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ContinuousClock.Instant = .now

    func now() -> ContinuousClock.Instant {
        lock.withLock { current }
    }

    func advance(by duration: Duration) {
        lock.withLock { current = current.advanced(by: duration) }
    }
}

final class SeamFakeMade90Connection: Made90HIDConnection, @unchecked Sendable {
    private let lock = NSLock()
    private let target: Made90TransportTarget
    private let onInputReport: @Sendable (Data) -> Void
    private var writtenReports: [Data] = []
    private var closed = false

    init(target: Made90TransportTarget, onInputReport: @escaping @Sendable (Data) -> Void) {
        self.target = target
        self.onInputReport = onInputReport
    }

    func snapshotWrites() -> [Data] {
        lock.withLock { writtenReports }
    }

    func closedState() -> Bool {
        lock.withLock { closed }
    }

    func writeOutputReport(_ report: Data) throws {
        var ackCommand: UInt8?
        lock.withLock {
            writtenReports.append(report)
            guard report.count == 64, report[0] == Made90Protocol.magicPrefix else { return }
            let cmd = report[1]
            if cmd == Made90Protocol.cmdTakeover || cmd == Made90Protocol.cmdSetZones {
                ackCommand = cmd & 0x7F
            } else if cmd == Made90Protocol.cmdRGBChunk && report[8] == 0x01 {
                ackCommand = cmd & 0x7F
            }
        }
        if let ackCommand,
           let ack = try? Made90Protocol.controlPacket(
               command: ackCommand,
               payload: [0x00, 0x00, 0x00, 0x00],
               target: target
           ) {
            onInputReport(ack)
        }
    }

    func close() {
        lock.withLock { closed = true }
    }
}

final class SeamFakeMade90Transport: Made90HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [Made90DeviceDescriptor]
    private var lastConnection: SeamFakeMade90Connection?

    init(devices: [Made90DeviceDescriptor]) {
        self.devices = devices
    }

    func start() {}
    func stop() {}

    func discoverDevices() -> [Made90DeviceDescriptor] {
        lock.withLock { devices }
    }

    func currentConnection() -> SeamFakeMade90Connection? {
        lock.withLock { lastConnection }
    }

    func open(
        _ descriptor: Made90DeviceDescriptor,
        onInputReport: @escaping @Sendable (Data) -> Void
    ) throws -> any Made90HIDConnection {
        lock.withLock {
            let conn = SeamFakeMade90Connection(target: descriptor.identity.target, onInputReport: onInputReport)
            lastConnection = conn
            return conn
        }
    }
}
