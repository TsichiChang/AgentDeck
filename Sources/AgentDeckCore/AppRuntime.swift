import AppKit
import Made90Lighting
import SwiftUI
@preconcurrency import UserNotifications

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitorRuntime = AgentMonitorRuntime()
    private var monitorService: SupervisedAgentMonitorService!
    private var lastT3AcpScanEnabled = true
    private var store: DeckStore!
    private var window: NSWindow!
    private var menuBar: MenuBarController!
    private var settingsWindow: SettingsWindowController!
    private var updater: AppUpdater!
    private var hotkeyCenter: HotkeyCenter!
    private var quickSwitcher: QuickSwitcherPanelController!
    private var commandConfirmationPanel: CommandConfirmationPanelController!
    private let deckUI = DeckViewState()
    private let permissions = DeckPermissionsMonitor()
    private let windowVisibility = DeckWindowVisibility(isVisible: false)
    private let ambient = Made90LightingAdapter()
    private var notificationsEnabled = false
    private var notificationAllowed = false
    private var notificationGeneration = 0
    private var catalogSyncTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        let defaultProject = defaultProjectPath()
        monitorService = monitorRuntime.makeMonitorService()
        let t3Host = T3HostAdapter.live()
        store = DeckStore(
            monitor: monitorService,
            t3Host: t3Host,
            persistence: PreferenceStore.standard(),
            defaultProject: defaultProject,
            hostResolver: HostResolver.live(t3Host: t3Host),
            hostRouter: HostRouter(t3Host: t3Host),
            harnessCatalog: monitorRuntime.harnessCatalog,
            harnessCatalogProvider: { [monitorRuntime] in monitorRuntime.harnessCatalog }
        )
        lastT3AcpScanEnabled = store.isT3Enabled
        monitorService.setT3AcpScanEnabled(store.isT3Enabled)
        let hosting = NSHostingController(rootView: DeckView(
            store: store,
            ui: deckUI,
            visibility: windowVisibility,
            permissions: permissions,
            onOpenSettings: { [weak self] pane in self?.openSettings(pane: pane) }
        ))
        window = NSWindow(contentViewController: hosting)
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

        hotkeyCenter = HotkeyCenter(
            store: store,
            backend: MacHotkeyPlatformBackend()
        )
        quickSwitcher = QuickSwitcherPanelController(store: store)
        commandConfirmationPanel = CommandConfirmationPanelController(store: store)

        updater = AppUpdater.live(onTerminateForInstall: { NSApp.terminate(nil) })

        settingsWindow = SettingsWindowController(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            harnessOnboarding: HarnessOnboardingController(service: monitorRuntime.makeSetupService()),
            updater: updater,
            onOpenQuickSwitcher: { [weak self] in self?.quickSwitcher.show() },
            onOpenLighting: { [weak self] in self?.showDashboard(tab: .lighting) }
        )

        menuBar = MenuBarController(
            store: store,
            permissions: permissions,
            updater: updater,
            actions: .init(
                openDashboard: { [weak self] in self?.showDashboard(tab: .dashboard) },
                openQuickSwitcher: { [weak self] in self?.quickSwitcher.show() },
                inspectSession: { [weak self] session in
                    guard let self else { return }
                    self.store.selectSession(session.id)
                    self.deckUI.newMode = false
                    self.showDashboard(tab: .dashboard)
                },
                prepareCommand: { [weak self] session, prompt in
                    guard let self else { return }
                    self.store.selectSession(session.id)
                    self.deckUI.newMode = false
                    self.store.prepareSend(prompt)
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
            guard let self else { return }
            self.notificationAllowed = snapshot.notifications.isGranted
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
        store.didTransition = { [weak self] session in self?.notify(session) }
        store.ambientPreviewRequested = { [weak self] request in
            guard let self else { return }
            self.ambient.triggerPreview(request, config: self.store.preferences.lighting)
        }
        hotkeyCenter.onSummonQuickSwitcher = { [weak self] in
            self?.quickSwitcher.toggle()
        }
        hotkeyCenter.onToggleDashboard = { [weak self] in
            self?.toggleDashboard()
        }
        hotkeyCenter.onPresentCommandConfirmation = { [weak self] intent in
            guard let self else { return }
            if self.windowVisibility.isVisible {
                self.showDashboard(tab: .dashboard)
            } else {
                self.commandConfirmationPanel.present(intent: intent)
            }
        }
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
            guard !Task.isCancelled, let self else { return }
            self.store.updateHarnessCatalog(prepared.harnessCatalog)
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
        windowVisibility.isVisible
            || menuBar.isPanelVisible
            || settingsWindow.isVisible
            || (quickSwitcher?.isVisible ?? false)
    }

    private func syncWindowVisibility() {
        guard let window else { return }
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

    @objc private func openMainWindow() {
        showDashboard(tab: nil)
    }

    @objc private func openQuickSwitcherMenuAction() {
        quickSwitcher?.toggle()
    }

    private func toggleDashboard() {
        if window.isVisible && window.isKeyWindow && !NSApp.isHidden {
            window.orderOut(nil)
            windowVisibility.update(false)
        } else {
            showDashboard(tab: .dashboard)
        }
    }

    private func showDashboard(tab: DeckTab? = nil) {
        if let tab { deckUI.tab = tab.rawValue }
        let wasVisible = window.isVisible
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // AppKit focuses the first tab on open when keyboard navigation is enabled.
        // Keep explicit focus when raising an existing window or resuming an edit.
        if !wasVisible, !(window.firstResponder is NSTextView) {
            window.makeFirstResponder(nil)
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
        settingsWindow.open(pane: pane)
    }

    private func openUpdates(triggerCheck: Bool) {
        settingsWindow.open(pane: .general, highlight: "software-updates")
        if triggerCheck, let updater, !updater.isBusy, updater.availableUpdate == nil {
            Task { await updater.checkForUpdates(manual: true) }
        }
    }

    @objc private func refresh() { store.input(.refresh) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func updatePreferences(requestPermission: Bool = true) {
        hotkeyCenter?.sync()
        updater?.setAutomaticChecksEnabled(store.preferences.autoCheckUpdates)
        if store.isT3Enabled != lastT3AcpScanEnabled {
            lastT3AcpScanEnabled = store.isT3Enabled
            monitorService?.setT3AcpScanEnabled(store.isT3Enabled)
            store.restartMonitoring()
        }
        if store.preferences.notifications != notificationsEnabled {
            notificationsEnabled = store.preferences.notifications
            notificationAllowed = permissions.snapshot.notifications.isGranted
            notificationGeneration += 1
            let generation = notificationGeneration
            if notificationsEnabled {
                let center = UNUserNotificationCenter.current()
                if requestPermission {
                    center.requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, error in
                        let errorMessage = error?.localizedDescription
                        Task { @MainActor [weak self] in
                            guard let self, self.notificationGeneration == generation else { return }
                            self.notificationAllowed = allowed
                            self.permissions.refresh()
                            if !allowed { self.store.message = errorMessage ?? "请允许 AgentDeck 发送通知。" }
                        }
                    }
                } else {
                    center.getNotificationSettings { [weak self] settings in
                        let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                        Task { @MainActor [weak self] in
                            guard let self, self.notificationGeneration == generation else { return }
                            self.notificationAllowed = allowed
                        }
                    }
                }
            }
        }
    }

    private func notify(_ session: DeckSession) {
        guard notificationsEnabled, notificationAllowed else { return }
        let content = UNMutableNotificationContent()
        content.title = "AgentDeck · \(session.state.title)"
        content.body = "打开 AgentDeck 查看会话。"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        catalogSyncTask?.cancel()
        catalogSyncTask = nil
        updater?.stop()
        quickSwitcher?.close()
        commandConfirmationPanel?.close()
        menuBar?.shutdown()
        ambient.stopSynchronously()
        store.stopMonitoring(synchronously: true)
        hotkeyCenter?.endRecording()
        hotkeyCenter?.unregisterAll()
    }
}

public enum AgentDeckRuntime {
    @MainActor
    public static func runMain(arguments: [String] = CommandLine.arguments) {
        switch AgentDeckCLI.parseAction(arguments: arguments) {
        case .ambientCheck(let options):
            Task { exit(await Made90AmbientCheck.run(options)) }
            RunLoop.main.run()

        case .made90Doctor:
            do {
                FileHandle.standardOutput.write(try Made90HIDDiagnostics.diagnoseJSON())
                print()
            } catch {
                print("MADE90 diagnostic failed: \(error.localizedDescription)")
                exit(1)
            }

        case .listHID:
            do {
                FileHandle.standardOutput.write(try Made90HIDDiagnostics.listInterfacesJSON())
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
