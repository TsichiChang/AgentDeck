import AgentDeckDomain
import AgentDeckRuntime
import AgentDeckUI
import AppKit
import SwiftUI

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    @MainActor
    private struct AppSession {
        let monitorService: SupervisedAgentMonitorService
        let store: DeckStore
        let window: NSWindow
        let menuBar: MenuBarController
        let settingsWindow: SettingsWindowController
        let updater: AppUpdater
        let hotkeyCenter: HotkeyCenter
        let quickSwitcher: QuickSwitcherPanelController
        let commandConfirmationPanel: CommandConfirmationPanelController
        let notifications: DeckNotificationService
        var lastT3AcpScanEnabled: Bool
    }

    private let monitorRuntime = AgentMonitorRuntime()
    private let deckUI = DeckViewState()
    private let permissions = DeckPermissionsMonitor()
    private let windowVisibility = DeckWindowVisibility(isVisible: false)
    private let ambient = Made90LightingAdapter()
    private var session: AppSession?
    private var catalogSyncTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        let defaultProject = defaultProjectPath()
        let monitorService = monitorRuntime.makeMonitorService()
        let t3Host = T3HostAdapter.live()
        let store = DeckStore(
            monitor: monitorService,
            t3Host: t3Host,
            persistence: PreferenceStore.standard(),
            defaultProject: defaultProject,
            hostResolver: HostResolver.live(t3Host: t3Host),
            hostRouter: HostRouter(t3Host: t3Host),
            harnessCatalog: monitorRuntime.harnessCatalog,
            harnessCatalogProvider: { [monitorRuntime] in monitorRuntime.harnessCatalog }
        )
        syncActivationPolicy(menuBarIconEnabled: store.preferences.menuBarIconEnabled, activateIfNeeded: false)
        let initialT3AcpScanEnabled = store.isT3Enabled
        monitorService.setT3AcpScanEnabled(initialT3AcpScanEnabled)

        let hosting = NSHostingController(rootView: DeckView(
            store: store,
            ui: deckUI,
            visibility: windowVisibility,
            permissions: permissions,
            onOpenSettings: { [weak self] pane in self?.openSettings(pane: pane) }
        ))
        let window = NSWindow(contentViewController: hosting)
        window.delegate = self
        window.title = "AgentDeck"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.setContentSize(NSSize(width: 1040, height: 740))
        window.minSize = NSSize(width: 900, height: 640)
        window.isReleasedWhenClosed = false
        window.center()

        let hotkeyCenter = HotkeyCenter(
            store: store,
            backend: MacHotkeyPlatformBackend()
        )
        let quickSwitcher = QuickSwitcherPanelController(store: store)
        let commandConfirmationPanel = CommandConfirmationPanelController(store: store)
        let updater = AppUpdater.live(onTerminateForInstall: { NSApp.terminate(nil) })
        let notifications = DeckNotificationService(
            currentPermissionGranted: { [permissions] in permissions.snapshot.notifications.isGranted },
            refreshPermissionsForced: { [permissions] in permissions.refresh(force: true) },
            onErrorMessage: { [weak store] message in store?.message = message }
        )

        let settingsWindow = SettingsWindowController(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            harnessOnboarding: HarnessOnboardingController(service: monitorRuntime.makeSetupService()),
            updater: updater,
            onOpenQuickSwitcher: { [weak self] in self?.session?.quickSwitcher.show() },
            onOpenLighting: { [weak self] in self?.showDashboard(tab: .lighting) }
        )

        let menuBar = MenuBarController(
            store: store,
            permissions: permissions,
            updater: updater,
            actions: .init(
                openDashboard: { [weak self] in self?.showDashboard(tab: .dashboard) },
                openQuickSwitcher: { [weak self] in self?.session?.quickSwitcher.show() },
                inspectSession: { [weak self] targetSession in
                    guard let self, let appSession = self.session else { return }
                    appSession.store.selectSession(targetSession.id)
                    self.deckUI.newMode = false
                    self.showDashboard(tab: .dashboard)
                },
                prepareCommand: { [weak self] targetSession, prompt in
                    guard let self, let appSession = self.session else { return }
                    appSession.store.selectSession(targetSession.id)
                    self.deckUI.newMode = false
                    appSession.store.prepareSend(prompt)
                    self.showDashboard(tab: .dashboard)
                },
                openSettings: { [weak self] pane in self?.openSettings(pane: pane) },
                openUpdates: { [weak self] triggerCheck in self?.openUpdates(triggerCheck: triggerCheck) },
                openLighting: { [weak self] in self?.showDashboard(tab: .lighting) },
                quit: { [weak self] in self?.quit() }
            )
        )

        let handleAnyVisibilityChange: (Bool) -> Void = { [weak self] visible in
            guard let self, visible else { return }
            self.ambient.syncNow()
        }
        menuBar.onVisibilityChanged = handleAnyVisibilityChange
        settingsWindow.onVisibilityChanged = handleAnyVisibilityChange
        quickSwitcher.onVisibilityChanged = handleAnyVisibilityChange

        permissions.onSnapshotChanged = { [weak self] snapshot in
            self?.session?.notifications.syncPermissionSnapshot(snapshot)
        }

        store.isWindowVisible = { [weak self] in
            self?.isAnyUIVisible() ?? false
        }
        ambient.bind(to: store, isWindowVisible: { [weak self] in
            self?.isAnyUIVisible() ?? false
        })
        store.preferencesChanged = { [weak self] in
            self?.updatePreferences()
        }
        store.didTransition = { [weak self] transitionedSession in
            self?.session?.notifications.notify(transitionedSession)
        }
        store.ambientPreviewRequested = { [weak self] request in
            guard let self, let appSession = self.session else { return }
            self.ambient.triggerPreview(request, config: appSession.store.preferences.lighting)
        }
        hotkeyCenter.onSummonQuickSwitcher = { [weak self] in
            self?.session?.quickSwitcher.toggle()
        }
        hotkeyCenter.onToggleDashboard = { [weak self] in
            self?.toggleDashboard()
        }
        hotkeyCenter.onPresentCommandConfirmation = { [weak self] intent in
            guard let self, let appSession = self.session else { return }
            if self.windowVisibility.isVisible {
                self.showDashboard(tab: .dashboard)
            } else {
                appSession.commandConfirmationPanel.present(intent: intent)
            }
        }

        self.session = AppSession(
            monitorService: monitorService,
            store: store,
            window: window,
            menuBar: menuBar,
            settingsWindow: settingsWindow,
            updater: updater,
            hotkeyCenter: hotkeyCenter,
            quickSwitcher: quickSwitcher,
            commandConfirmationPanel: commandConfirmationPanel,
            notifications: notifications,
            lastT3AcpScanEnabled: initialT3AcpScanEnabled
        )

        permissions.refresh()
        updatePreferences(requestPermission: false)
        menuBar.updateStatusItem(force: true)
        if store.preferences.openWindowOnLaunch {
            showDashboard()
        }
        syncWindowVisibility()
        store.startMonitoring()
        catalogSyncTask = Task { [weak self, monitorRuntime] in
            guard let prepared = try? await monitorRuntime.prepareAsync() else { return }
            guard !Task.isCancelled, let self, let appSession = self.session else { return }
            appSession.store.updateHarnessCatalog(prepared.harnessCatalog)
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "AgentDeck")
        appMenu.addItem(withTitle: "控制台", action: #selector(openMainWindow), keyEquivalent: "o")
        appMenu.addItem(withTitle: "搜索会话…", action: #selector(openQuickSwitcherMenuAction), keyEquivalent: "")
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        appMenu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdatesMenuAction), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 AgentDeck", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 AgentDeck", action: #selector(quit), keyEquivalent: "q")
        for item in appMenu.items where item.target == nil && (item.action == #selector(openMainWindow) || item.action == #selector(openQuickSwitcherMenuAction) || item.action == #selector(openSettingsMenuAction) || item.action == #selector(checkForUpdatesMenuAction) || item.action == #selector(quit)) {
            item.target = self
        }
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Edit Menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // View Menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "显示")
        let refreshItem = viewMenu.addItem(withTitle: "刷新会话和工作区", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // Window Menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func defaultProjectPath() -> String? {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--project"), args.indices.contains(index + 1) { return args[index + 1] }
        if let env = ProcessInfo.processInfo.environment["AGENTDECK_PROJECT"] { return env }
        return nil
    }

    private func isAnyUIVisible() -> Bool {
        guard let session else { return windowVisibility.isVisible }
        return windowVisibility.isVisible
            || session.menuBar.isPanelVisible
            || session.settingsWindow.isVisible
            || session.quickSwitcher.isVisible
    }

    private func syncWindowVisibility() {
        guard let window = session?.window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !NSApp.isHidden
        let wasVisible = windowVisibility.isVisible
        windowVisibility.update(visible)
        if visible && !wasVisible {
            ambient.syncNow()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { syncWindowVisibility() }
    func windowWillClose(_ notification: Notification) { windowVisibility.update(false) }
    func windowDidMiniaturize(_ notification: Notification) { windowVisibility.update(false) }
    func windowDidDeminiaturize(_ notification: Notification) { syncWindowVisibility() }
    func applicationDidHide(_ notification: Notification) { windowVisibility.update(false) }
    func applicationDidUnhide(_ notification: Notification) { syncWindowVisibility() }
    func applicationDidBecomeActive(_ notification: Notification) { permissions.refresh() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showDashboard()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    private func syncActivationPolicy(menuBarIconEnabled: Bool, activateIfNeeded: Bool) {
        let desired: NSApplication.ActivationPolicy = menuBarIconEnabled ? .accessory : .regular
        guard NSApp.activationPolicy() != desired else { return }
        let wasActive = NSApp.isActive
        let frontWindow = NSApp.keyWindow ?? NSApp.mainWindow
        NSApp.setActivationPolicy(desired)
        if activateIfNeeded && wasActive {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                frontWindow?.makeKeyAndOrderFront(nil)
            }
        }
    }

    @objc private func openMainWindow() {
        showDashboard(tab: nil)
    }

    @objc private func openQuickSwitcherMenuAction() {
        session?.quickSwitcher.toggle()
    }

    private func toggleDashboard() {
        guard let session else { return }
        if session.window.isVisible && session.window.isKeyWindow && !NSApp.isHidden {
            session.window.orderOut(nil)
            windowVisibility.update(false)
        } else {
            showDashboard(tab: .dashboard)
        }
    }

    private func showDashboard(tab: DeckTab? = nil) {
        guard let session else { return }
        if let tab { deckUI.tab = tab.rawValue }
        let wasVisible = session.window.isVisible
        NSApp.activate(ignoringOtherApps: true)
        session.window.makeKeyAndOrderFront(nil)
        // AppKit focuses the first tab on open when keyboard navigation is enabled.
        // Keep explicit focus when raising an existing window or resuming an edit.
        if !wasVisible, !(session.window.firstResponder is NSTextView) {
            session.window.makeFirstResponder(nil)
        }
        syncWindowVisibility()
    }

    @objc private func openSettingsMenuAction() {
        openSettings(pane: nil)
    }

    @objc private func checkForUpdatesMenuAction() {
        openUpdates(triggerCheck: true)
    }

    private func openSettings(pane: SettingsPane?) {
        session?.settingsWindow.open(pane: pane)
    }

    private func openUpdates(triggerCheck: Bool) {
        guard let session else { return }
        session.settingsWindow.open(pane: .general, highlight: "software-updates")
        if triggerCheck, !session.updater.isBusy, session.updater.availableUpdate == nil {
            Task { await session.updater.checkForUpdates(manual: true) }
        }
    }

    @objc private func refresh() { session?.store.input(.refresh) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func updatePreferences(requestPermission: Bool = true) {
        guard let session else { return }
        syncActivationPolicy(
            menuBarIconEnabled: session.store.preferences.menuBarIconEnabled,
            activateIfNeeded: requestPermission
        )
        session.hotkeyCenter.sync()
        session.updater.setAutomaticChecksEnabled(session.store.preferences.autoCheckUpdates)
        let currentT3Enabled = session.store.isT3Enabled
        if currentT3Enabled != session.lastT3AcpScanEnabled {
            self.session?.lastT3AcpScanEnabled = currentT3Enabled
            session.monitorService.setT3AcpScanEnabled(currentT3Enabled)
            session.store.restartMonitoring()
        }
        session.notifications.updateEnabled(
            session.store.preferences.notifications,
            requestPermission: requestPermission
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        catalogSyncTask?.cancel()
        catalogSyncTask = nil
        if let session {
            session.updater.stop()
            session.quickSwitcher.close()
            session.commandConfirmationPanel.close()
            session.menuBar.shutdown()
            ambient.stopSynchronously()
            session.store.stopMonitoring(synchronously: true)
            session.hotkeyCenter.endRecording()
            session.hotkeyCenter.unregisterAll()
            self.session = nil
        } else {
            ambient.stopSynchronously()
        }
    }
}

enum AgentDeckApp {
    @MainActor
    static func runMain(arguments: [String] = CommandLine.arguments) {
        switch AgentDeckCLI.parseAction(arguments: arguments) {
        case .ambientCheck(let options):
            Task { exit(await Made90AmbientCheck.run(options)) }
            RunLoop.main.run()

        case .made90Doctor:
            do {
                FileHandle.standardOutput.write(try AgentDeckCLI.diagnoseMade90JSON())
                print()
            } catch {
                print("MADE90 diagnostic failed: \(error.localizedDescription)")
                exit(1)
            }

        case .listHID:
            do {
                FileHandle.standardOutput.write(try AgentDeckCLI.listHIDInterfacesJSON())
                print()
            } catch {
                print("HID inventory failed: \(error.localizedDescription)")
                exit(1)
            }

        case .invalidUsage(let usage):
            print(usage)
            exit(1)

        case .launchApp:
            let app = NSApplication.shared
            let delegate = DeckAppDelegate()
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        }
    }
}
