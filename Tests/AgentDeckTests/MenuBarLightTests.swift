@testable import AgentDeckCore
import AppKit
import XCTest

final class MenuBarLightTests: XCTestCase {
    func testLightBarIsAnOptInMenuStyleWithACount() throws {
        let original = DeckPreferences.initial(project: nil)
        XCTAssertEqual(original.menuBarStyle, .smartCount)
        let style = try XCTUnwrap(MenuBarDisplayStyle(rawValue: "lightBar"))
        var preferences = original
        preferences.menuBarStyle = style
        let data = try JSONEncoder().encode(preferences)
        XCTAssertEqual(try JSONDecoder().decode(DeckPreferences.self, from: data).menuBarStyle, style)
        let status = MenuBarStatusSignature(
            running: 2, pending: 0, errors: 0, hasSyncError: false, style: style, ambientActive: false
        )
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: status), " 2")
        for query in ["菜单栏灯带", "灯箱", "屏幕顶部", "menu bar light"] {
            XCTAssertTrue(SettingsSearchIndex.search(query).contains { $0.id == "menubar-style" }, query)
        }
    }

    func testLightAndMenuCountFollowConfiguredLightingPriorityOrder() {
        // Default priority puts unseen finished (green) above working (blue) so completed
        // sessions alert immediately even while another session is still running.
        let defaultSig = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [], attentionQueue: [], waitingInputCount: 0, unseenErrorCount: 0,
            workingCount: 3, unseenFinishedCount: 2, menuBarStyle: .lightBar, lighting: .standard
        ))
        XCTAssertEqual(StatusBarIconSurface.tone(for: defaultSig), .finished)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: defaultSig), " 2")
        XCTAssertEqual(defaultSig.lightBar?.rule, AmbientLightingConfig.standard.rule(for: .finished))

        // After the finished sessions are read, the light and count fall back to working (blue).
        let afterReadSig = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
            sessions: [], attentionQueue: [], waitingInputCount: 0, unseenErrorCount: 0,
            workingCount: 3, unseenFinishedCount: 0, menuBarStyle: .lightBar, lighting: .standard
        ))
        XCTAssertEqual(StatusBarIconSurface.tone(for: afterReadSig), .running)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: afterReadSig), " 3")
        XCTAssertEqual(afterReadSig.lightBar?.rule, AmbientLightingConfig.standard.rule(for: .working))

        // Customizing lighting.priorityOrder controls both the badge count and light strip in sync.
        var config = AmbientLightingConfig.standard
        config.priorityOrder = [.finished, .working, .waitingInput, .error, .idle]
        config.brightness = 0.65
        var working = config.rule(for: .working)
        working.color = "7048FF"
        working.style = .flowRight
        config.setRule(working, for: .working)

        func check(_ errors: Int, _ pending: Int, _ running: Int, _ finished: Int, key: AmbientStateKey, badge: String) {
            let signature = MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
                sessions: [], attentionQueue: [], waitingInputCount: pending, unseenErrorCount: errors,
                workingCount: running, unseenFinishedCount: finished, menuBarStyle: .lightBar, lighting: config
            ))
            XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: signature), badge)
            XCTAssertEqual(signature.lightBar?.rule, config.rule(for: key))
            XCTAssertEqual(signature.lightBar?.brightness, 0.65)
            XCTAssertFalse(signature.ambientActive)
        }
        check(1, 2, 3, 4, key: .finished, badge: " 4")
        check(1, 2, 3, 0, key: .working, badge: " 3")
        check(1, 2, 0, 0, key: .waitingInput, badge: " 2")
        check(1, 0, 0, 0, key: .error, badge: " 1")
    }

    func testQuietStatesAndDisabledLightsDoNotCreateABackdrop() {
        func status(style: MenuBarDisplayStyle = .lightBar, running: Int = 1,
                    enabled: Bool = true, config: AmbientLightingConfig = .standard) -> MenuBarStatusSignature {
            MenuBarStatusSignature(snapshot: DeckSurfaceSnapshot(
                sessions: [.init(sessionId: "old", state: .stale)], attentionQueue: [],
                workingCount: running, menuBarStyle: style, ambientEnabled: enabled, lighting: config
            ))
        }
        for style in [MenuBarDisplayStyle.smartCount, .statusDot, .iconOnly] {
            XCTAssertNil(status(style: style).lightBar)
        }
        XCTAssertNil(status(running: 0).lightBar)
        XCTAssertNil(status(enabled: false).lightBar)
        var config = AmbientLightingConfig.standard
        config.rules[AmbientStateKey.working.rawValue]?.enabled = false
        XCTAssertNil(status(config: config).lightBar)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: status(config: config)), " 1")
        XCTAssertNotNil(status().lightBar)
        XCTAssertEqual(status().lightBar, status(running: 2).lightBar)
    }

    @MainActor
    func testFrameUsesOnlyTheReservedMenuAreaOnEachScreen() {
        let laptop = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let work = NSRect(x: 0, y: 58, width: 1728, height: 1026)
        XCTAssertEqual(MenuBarLightController.frame(screen: laptop, visible: work),
                       NSRect(x: 0, y: 1084, width: 1728, height: 33))
        let external = NSRect(x: -1920, y: -120, width: 1920, height: 1080)
        let leftDock = NSRect(x: -1850, y: -120, width: 1850, height: 1056)
        XCTAssertEqual(MenuBarLightController.frame(screen: external, visible: leftDock),
                       NSRect(x: -1920, y: 936, width: 1920, height: 24))
        XCTAssertNil(MenuBarLightController.frame(screen: external, visible: external))
        XCTAssertNil(MenuBarLightController.frame(screen: laptop, visible: .zero))
    }

    @MainActor
    func testIndependentDisplaysKeepVisibleBarsWhenAnotherScreenGoesFullScreen() {
        let main = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let above = NSRect(x: -180, y: 1117, width: 2560, height: 1440)
        let mainWork = NSRect(x: 0, y: 0, width: 1728, height: 1084)
        let aboveWork = NSRect(x: -180, y: 1117, width: 2560, height: 1416)
        let mainBar = NSRect(x: 0, y: 1084, width: 1728, height: 33)
        let aboveBar = NSRect(x: -180, y: 2533, width: 2560, height: 24)

        XCTAssertEqual(MenuBarLightController.frames(
            screens: [(main, mainWork), (above, aboveWork)], separateSpaces: true, menuBarVisible: true
        ), [mainBar, aboveBar])
        XCTAssertEqual(MenuBarLightController.frames(
            screens: [(main, main), (above, aboveWork)], separateSpaces: true, menuBarVisible: false
        ), [aboveBar])
        XCTAssertEqual(MenuBarLightController.frames(
            screens: [(main, mainWork), (above, above)], separateSpaces: true, menuBarVisible: true
        ), [mainBar])
        XCTAssertTrue(MenuBarLightController.frames(
            screens: [(main, main), (above, above)], separateSpaces: true, menuBarVisible: false
        ).isEmpty)
    }

    @MainActor
    func testSharedSpacesAndMirroredScreensDoNotDuplicateTheLight() {
        let laptop = (NSRect(x: 0, y: 0, width: 1728, height: 1117), NSRect(x: 0, y: 0, width: 1728, height: 1084))
        let external = (NSRect(x: -1920, y: 0, width: 1920, height: 1080), NSRect(x: -1920, y: 0, width: 1920, height: 1056))
        let laptopBar = NSRect(x: 0, y: 1084, width: 1728, height: 33)
        let externalBar = NSRect(x: -1920, y: 1056, width: 1920, height: 24)
        XCTAssertEqual(MenuBarLightController.frames(
            screens: [laptop, laptop], separateSpaces: true, menuBarVisible: true
        ), [laptopBar])
        XCTAssertEqual(MenuBarLightController.frames(
            screens: [laptop, external], separateSpaces: false, menuBarVisible: true
        ), [laptopBar])
        XCTAssertEqual(MenuBarLightController.frames(
            screens: [external, laptop], separateSpaces: false, menuBarVisible: true
        ), [externalBar])
        XCTAssertTrue(MenuBarLightController.frames(
            screens: [external, laptop], separateSpaces: false, menuBarVisible: false
        ).isEmpty)
        XCTAssertTrue(MenuBarLightController.frames(
            screens: [laptop], separateSpaces: true, menuBarVisible: false
        ).isEmpty)
    }

    @MainActor
    func testStatusDotRemainsAvailableWhenTheBackdropCannotBeShown() {
        _ = NSApplication.shared
        let status = MenuBarStatusSignature(
            running: 3, pending: 0, errors: 0, hasSyncError: false, style: .lightBar, ambientActive: false
        )
        XCTAssertTrue(StatusBarIconSurface.makeIcon(for: status, lightVisible: true).isTemplate)
        XCTAssertFalse(StatusBarIconSurface.makeIcon(for: status, lightVisible: false).isTemplate)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: status), " 3")
        let warning = MenuBarStatusSignature(
            running: 0, pending: 0, errors: 0, hasSyncError: true, style: .lightBar, ambientActive: false
        )
        XCTAssertNil(warning.lightBar)
        XCTAssertFalse(StatusBarIconSurface.makeIcon(for: warning).isTemplate)
        XCTAssertEqual(StatusBarIconSurface.badgeTitle(for: warning), "")
    }

    @MainActor
    func testPanelLeavesMenuInputAloneAndHonorsReduceMotion() throws {
        _ = NSApplication.shared
        let panel = MenuBarLightPanel(frame: NSRect(x: 0, y: 100, width: 900, height: 24))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.mainMenu.rawValue)
        XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle))
        let light = try XCTUnwrap(MenuBarLight(tone: .running, lighting: .standard))
        panel.display(light, reduceMotion: false)
        let band = try XCTUnwrap(panel.contentView?.layer?.sublayers?.first as? CAGradientLayer)
        XCTAssertNotNil(band.mask?.sublayers?.first?.animation(forKey: "sweep"))
        let error = try XCTUnwrap(MenuBarLight(tone: .error, lighting: .standard))
        panel.display(error, reduceMotion: false)
        XCTAssertNil(band.mask)
        XCTAssertEqual(band.animation(forKey: "pulse")?.repeatCount, Float(error.rule.flashCount))
        panel.display(light, reduceMotion: true)
        XCTAssertNil(band.mask)
        XCTAssertTrue(band.animationKeys()?.isEmpty ?? true)
        XCTAssertGreaterThan(band.opacity, 0)
    }
}
