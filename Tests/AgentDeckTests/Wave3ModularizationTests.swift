import AgentDeckDomain
import AgentDeckRuntime
import AgentDeckUI
import Foundation
import Made90Lighting
import XCTest

/// Architectural guard tests for Wave 3B 4-target SPM modularization:
/// 1. Legacy `Made90Key` JSON wire compatibility for `DeckKeyCode` and `DeckColor` in `preferences.json`.
/// 2. Exhaustive 97-key bijection between `AgentDeckDomain.DeckKeyCode` and `Made90Lighting.Made90Key`.
/// 3. Device-agnostic `DeckSurfaceSnapshot` (`DeckKeyCode` + `DeckColor`) round-trip through `Made90LightingAdapter`.
/// 4. Off-main safety of `MacAppActivation.resolveSystemInstalledAppURL` & `/Applications` scan fallback.
/// 5. Pure UI derivation of `DeckTab.availableTabs(t3Enabled:)`.
final class Wave3ModularizationTests: XCTestCase {

    // MARK: - 1. DeckKeyCode & DeckColor Legacy JSON Wire Compatibility

    func testDeckKeyCodeAndPreferencesLegacyMade90KeyJSONRoundTrip() throws {
        // Legacy preferences.json written by earlier versions encoded `Made90Key` as raw integer LED indices
        // (e.g., `82` == `.numpad1`, `94` == `.numpad0`, `12` == `.f12`).
        let legacyJSON = """
        {
          "ambientEnabled": true,
          "anchors": [
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "label": "LegacyIntAnchor",
              "made90IndicatorKey": 82,
              "made90IndicatorMode": "explicit",
              "target": {
                "kind": "workspace",
                "path": "/tmp/legacy-repo",
                "preferredHost": "codexDesktop"
              }
            },
            {
              "id": "22222222-3333-4444-5555-666666666666",
              "label": "StringIdentifierAnchor",
              "made90IndicatorKey": "f12",
              "made90IndicatorMode": "explicit",
              "target": {
                "kind": "workspace",
                "path": "/tmp/string-repo",
                "preferredHost": "vscode"
              }
            },
            {
              "id": "33333333-4444-5555-6666-777777777777",
              "label": "DisabledAnchor",
              "made90IndicatorMode": "disabled",
              "target": {
                "kind": "session",
                "sessionId": "claude:s1",
                "titleHint": "Pinned"
              }
            }
          ],
          "hotkeyBindings": {
            "attentionQueueIndicatorKey": 94,
            "attentionQueueIndicatorMode": "explicit",
            "t3Commands": {},
            "t3Sidebar": {}
          },
          "lighting": {
            "keyMatrixBackgroundColor": "0A0E14",
            "keyMatrixEnabled": true
          },
          "projects": []
        }
        """

        let decoded = try JSONDecoder().decode(DeckPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.hotkeyBindings.attentionQueueIndicatorMode, .explicit(.numpad0))
        XCTAssertEqual(decoded.hotkeyBindings.attentionQueueIndicatorKey, .numpad0)
        XCTAssertEqual(decoded.hotkeyBindings.resolvedAttentionIndicatorKey, .numpad0)

        let intAnchor = try XCTUnwrap(decoded.anchors.first { $0.label == "LegacyIntAnchor" })
        XCTAssertEqual(intAnchor.indicatorKeyMode, .explicit(.numpad1))
        XCTAssertEqual(intAnchor.indicatorKey, .numpad1)
        XCTAssertEqual(intAnchor.resolvedKeyCode, .numpad1)
        XCTAssertEqual(intAnchor.resolvedMade90Key, .numpad1)

        let stringAnchor = try XCTUnwrap(decoded.anchors.first { $0.label == "StringIdentifierAnchor" })
        XCTAssertEqual(stringAnchor.indicatorKeyMode, .explicit(.f12))
        XCTAssertEqual(stringAnchor.resolvedMade90Key, .f12)

        let disabledAnchor = try XCTUnwrap(decoded.anchors.first { $0.label == "DisabledAnchor" })
        XCTAssertEqual(disabledAnchor.indicatorKeyMode, .disabled)
        XCTAssertNil(disabledAnchor.resolvedKeyCode)

        XCTAssertEqual(decoded.lighting.resolvedKeyMatrixBackgroundColor, DeckColor(r: 0x0A, g: 0x0E, b: 0x14))

        // Re-encoding MUST preserve integer wire values matching `Made90Key.rawValue` 1:1.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let reencoded = try encoder.encode(decoded)
        let rootObject = try XCTUnwrap(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        let bindingsObject = try XCTUnwrap(rootObject["hotkeyBindings"] as? [String: Any])
        XCTAssertEqual(bindingsObject["attentionQueueIndicatorKey"] as? Int, Made90Key.numpad0.rawValue)
        XCTAssertEqual(bindingsObject["attentionQueueIndicatorMode"] as? String, "explicit")

        let anchorsArray = try XCTUnwrap(rootObject["anchors"] as? [[String: Any]])
        let encodedIntAnchor = try XCTUnwrap(anchorsArray.first { ($0["label"] as? String) == "LegacyIntAnchor" })
        XCTAssertEqual(encodedIntAnchor["made90IndicatorKey"] as? Int, Made90Key.numpad1.rawValue)
        let encodedStringAnchor = try XCTUnwrap(anchorsArray.first { ($0["label"] as? String) == "StringIdentifierAnchor" })
        XCTAssertEqual(encodedStringAnchor["made90IndicatorKey"] as? Int, Made90Key.f12.rawValue)

        // Decoding raw `Made90Key` directly from re-encoded `DeckKeyCode` JSON succeeds identically.
        let encodedKeyData = try JSONEncoder().encode(DeckKeyCode.numpad1)
        let decodedLegacyMade90Key = try JSONDecoder().decode(Made90Key.self, from: encodedKeyData)
        XCTAssertEqual(decodedLegacyMade90Key, .numpad1)
    }

    func testDeckKeyCodeAndMade90KeyExhaustive97KeyBijection() throws {
        XCTAssertEqual(DeckKeyCode.allCases.count, 97)
        XCTAssertEqual(Made90Key.allCases.count, 97)

        for made90Key in Made90Key.allCases {
            let domainKey = try XCTUnwrap(DeckKeyCode(rawValue: made90Key.rawValue))
            XCTAssertEqual(DeckKeyCode(made90Key), domainKey)
            XCTAssertEqual(domainKey.made90Key, made90Key)
            XCTAssertEqual(domainKey.made90LEDIndex, made90Key.ledIndex)
            XCTAssertEqual(domainKey.identifier, made90Key.identifier)
            XCTAssertEqual(domainKey.legend, made90Key.legend)
            XCTAssertEqual(domainKey.defaultMacVirtualKeyCode, made90Key.defaultMacVirtualKeyCode)
            XCTAssertEqual(DeckKeyCode(identifier: made90Key.identifier), domainKey)

            if let vk = made90Key.defaultMacVirtualKeyCode {
                XCTAssertEqual(
                    DeckKeyCode.defaultLogicalKey(forMacVirtualKeyCode: vk)?.made90Key,
                    Made90Key.defaultPhysicalKey(forMacVirtualKeyCode: vk)
                )
            }
        }
        // Windows DIP-switch Right Alt (`0x3D`) also maps identically.
        XCTAssertEqual(
            DeckKeyCode.defaultLogicalKey(forMacVirtualKeyCode: 0x3D)?.made90Key,
            Made90Key.defaultPhysicalKey(forMacVirtualKeyCode: 0x3D)
        )
    }

    // MARK: - 2. Device-Agnostic DeckSurfaceSnapshot Round-Trip Through Made90LightingAdapter

    @MainActor
    func testDeviceAgnosticDeckSurfaceSnapshotRoundTripsThroughMade90LightingAdapter() async throws {
        let wiredInterface = Made90HIDInterfaceInfo(
            locationID: 0x1499_0000,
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
            id: "fake-made90-wave3b",
            interface: wiredInterface,
            identity: Made90DeviceIdentity(interface: wiredInterface)
        )
        let transport = SeamFakeMade90Transport(devices: [descriptor])
        let adapter = Made90LightingAdapter(transport: transport)

        var lighting = AmbientLightingConfig.standard
        lighting.keyMatrixEnabled = true
        lighting.keyMatrixBackgroundColor = "101820"
        var workingRule = lighting.rule(for: .working)
        workingRule.style = .steady
        workingRule.color = "3366FF"
        lighting.setRule(workingRule, for: .working)

        let explicitAccent = DeckColor(r: 0xAA, g: 0x22, b: 0xCC)
        let store = DeckStore(
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil
        )
        XCTAssertTrue(store.edit(.updateLighting(lighting)))
        XCTAssertTrue(store.edit(.nativeAmbient(true)))
        store.ingestSnapshot(MonitorSnapshot(
            capturedAt: "2026-12-25T12:00:00.000Z",
            sessions: [
                TestSupport.aggregate(id: "claude:w1", harness: .claude, state: .working, cwd: "/tmp/proj", title: "Work")
            ]
        ))
        store.setKeyIndicators([
            .f12: .state(.waitingInput),
            .escape: .color(explicitAccent)
        ])

        // Domain snapshot carries strictly hardware-agnostic `DeckKeyCode` and `DeckColor`.
        let snap = store.surfaceSnapshot
        XCTAssertEqual(snap.keyMatrixBackgroundColor, DeckColor(r: 0x10, g: 0x18, b: 0x20))
        XCTAssertEqual(snap.keyColors[.f12], DeckColorHex.deckColor(snap.colorHex(for: .waitingInput)))
        XCTAssertEqual(snap.keyColors[.escape], explicitAccent)

        // Runtime adapter translates domain snapshot into exact `Made90Key` LEDs & `Made90Color` HID reports.
        adapter.bind(to: store)
        await adapter.syncAndSendNow()

        let conn = try XCTUnwrap(transport.currentConnection())
        XCTAssertEqual(adapter.snapshot().activeZone, .full)

        let matrixColors = try XCTUnwrap(TestSupport.extractLatestKeyMatrixColors(from: conn.snapshotWrites()))
        XCTAssertEqual(matrixColors[Made90Key.f12.ledIndex], snap.keyColors[.f12]?.made90Color)
        XCTAssertEqual(matrixColors[Made90Key.escape.ledIndex], explicitAccent.made90Color)
        XCTAssertEqual(matrixColors[Made90Key.space.ledIndex], Made90Color(r: 0x10, g: 0x18, b: 0x20))

        let ambientColors = try TestSupport.extractLatestAmbientColors(from: conn.snapshotWrites())
        XCTAssertEqual(ambientColors.count, 201)
        XCTAssertTrue(ambientColors.allSatisfy { $0 == Made90Color(r: 0x33, g: 0x66, b: 0xFF) })

        adapter.stopSynchronously()
    }

    // MARK: - 3. MacAppActivation Off-Main Safety

    func testMacAppActivationSkipsRunningApplicationsOffMainAndFallsBackToLaunchServicesAndApplicationsScan() async throws {
        var runningLookupCalledOffMain = false
        var queriedLaunchServicesIDs: [String] = []
        let expectedLSURL = URL(fileURLWithPath: "/Applications/Codex.app")

        let resolvedOffMain = MacAppActivation.resolveSystemInstalledAppURL(
            bundleIdentifiers: ["com.openai.codex"],
            isMainThread: false,
            runningAppLookup: { _, _ in
                runningLookupCalledOffMain = true
                return URL(fileURLWithPath: "/ShouldNotBeCalledOffMain.app")
            },
            launchServicesLookup: { id in
                queriedLaunchServicesIDs.append(id)
                return expectedLSURL
            }
        )
        XCTAssertFalse(runningLookupCalledOffMain, "Off-main lookup must never read NSWorkspace.shared.runningApplications")
        XCTAssertEqual(queriedLaunchServicesIDs, ["com.openai.codex"])
        XCTAssertEqual(resolvedOffMain?.path, "/Applications/Codex.app")

        // On main thread, running applications are consulted first before LaunchServices.
        var runningLookupCalledOnMain = false
        var launchServicesCalledOnMain = false
        let runningURL = URL(fileURLWithPath: "/Applications/T3 Code (Beta).app")
        let resolvedOnMain = MacAppActivation.resolveSystemInstalledAppURL(
            bundleIdentifiers: ["com.t3tools.t3code"],
            isMainThread: true,
            runningAppLookup: { _, _ in
                runningLookupCalledOnMain = true
                return runningURL
            },
            launchServicesLookup: { _ in
                launchServicesCalledOnMain = true
                return nil
            }
        )
        XCTAssertTrue(runningLookupCalledOnMain)
        XCTAssertFalse(launchServicesCalledOnMain)
        XCTAssertEqual(resolvedOnMain?.path, "/Applications/T3 Code (Beta).app")

        // When both off-main running check is skipped and LaunchServices returns nil,
        // `resolveAppBundleURL` falls back to scanning applicationDirectories off-main.
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-wave3b-apps-\(UUID().uuidString)", isDirectory: true)
        let fakeApp = sandbox.appendingPathComponent("T3 Code (Beta).app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let scannedURL = await Task.detached(priority: .utility) { () -> URL? in
            XCTAssertFalse(Thread.isMainThread)
            // Calling real public `resolveSystemInstalledAppURL` off-main with an unknown bundle ID
            // must safely skip `runningApplications` and return nil without trapping.
            let unknown = MacAppActivation.resolveSystemInstalledAppURL(
                bundleIdentifiers: ["org.agentdeck.nonexistent.\(UUID().uuidString)"]
            )
            XCTAssertNil(unknown)

            return MacAppActivation.resolveAppBundleURL(
                for: DeckHostKind.t3.descriptor,
                homeDirectory: sandbox.path,
                applicationDirectories: [sandbox.path],
                systemAppResolver: { ids in
                    MacAppActivation.resolveSystemInstalledAppURL(
                        bundleIdentifiers: ids,
                        isMainThread: Thread.isMainThread,
                        runningAppLookup: { _, _ in
                            XCTFail("runningAppLookup must not be called off-main")
                            return nil
                        },
                        launchServicesLookup: { _ in nil }
                    )
                }
            )
        }.value

        XCTAssertEqual(scannedURL?.path, PathNormalizer.normalize(fakeApp.path))
    }

    // MARK: - 4. UI-Owned DeckTab Derivation

    @MainActor
    func testDeckTabAvailableTabsDerivesPurelyFromT3EnabledState() {
        let store = DeckStore(
            t3Host: .noop(availability: .unavailable),
            persistence: InMemoryPreferenceStore(),
            defaultProject: nil
        )
        XCTAssertFalse(store.isT3Enabled)
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.isT3Enabled), [.dashboard, .lighting])
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .lighting])

        XCTAssertTrue(store.edit(.t3IntegrationEnabled(true)))
        XCTAssertTrue(store.isT3Enabled)
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.isT3Enabled), [.dashboard, .commands, .lighting])
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .commands, .lighting])

        XCTAssertTrue(store.edit(.t3IntegrationEnabled(false)))
        XCTAssertFalse(store.isT3Enabled)
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.isT3Enabled), [.dashboard, .lighting])
        XCTAssertEqual(DeckTab.availableTabs(t3Enabled: store.preferencesSlice.isT3Enabled), [.dashboard, .lighting])
    }
}
