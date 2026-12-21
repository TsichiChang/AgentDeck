import AppKit
import Carbon.HIToolbox
import Made90Lighting
import SwiftUI
@preconcurrency import UserNotifications

@MainActor final class Hotkeys {
    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    private let bindings: [(code: Int, name: String, input: DeckInput?)] = [
        (kVK_ANSI_1, "1", .slot(0)), (kVK_ANSI_2, "2", .slot(1)), (kVK_ANSI_3, "3", .slot(2)),
        (kVK_ANSI_4, "4", .slot(3)), (kVK_ANSI_5, "5", .slot(4)), (kVK_ANSI_6, "6", .slot(5)),
        (kVK_ANSI_D, "D", nil),
        (kVK_ANSI_Q, "Q", .command(0)), (kVK_ANSI_W, "W", .command(1)), (kVK_ANSI_E, "E", .command(2)),
        (kVK_ANSI_R, "R", .command(3)), (kVK_ANSI_T, "T", .command(4)), (kVK_ANSI_Y, "Y", .command(5)),
        (kVK_ANSI_U, "U", .command(6)),
        (kVK_ANSI_LeftBracket, "[", .previousPage), (kVK_ANSI_RightBracket, "]", .nextPage),
        (kVK_ANSI_0, "0", .refresh)
    ]
    var action: ((DeckInput?) -> Void)?
    private func dispatch(_ id: Int) {
        guard bindings.indices.contains(id - 1) else { return }
        action?(bindings[id - 1].input)
    }
    func register() -> String {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotkeyID = EventHotKeyID()
            let result = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotkeyID
            )
            guard result == noErr, hotkeyID.signature == 0x4147444B else { return OSStatus(eventNotHandledErr) }
            let rawContext = UInt(bitPattern: context)
            let id = Int(hotkeyID.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let ptr = UnsafeMutableRawPointer(bitPattern: rawContext) else { return }
                    let owner = Unmanaged<Hotkeys>.fromOpaque(ptr).takeUnretainedValue()
                    owner.dispatch(id)
                }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return "全局快捷键注册失败（\(result)）。" }
        var failed: [String] = []
        for (index, binding) in bindings.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4147444B, id: UInt32(index + 1))
            let status = RegisterEventHotKey(
                UInt32(binding.code),
                UInt32(controlKey | optionKey | cmdKey),
                id,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref { refs.append(ref) } else { failed.append(binding.name) }
        }
        return failed.isEmpty
            ? "已注册 \(refs.count) 个全局快捷键。"
            : "已注册 \(refs.count)/\(bindings.count)；冲突或不可用：\(failed.joined(separator: ", "))。"
    }
    func unregister() {
        for ref in refs { UnregisterEventHotKey(ref) }; refs.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: DeckStore!
    private var window: NSWindow!
    private var menuBar: MenuBarController!
    private var settingsWindow: SettingsWindowController!
    private let deckUI = DeckViewState()
    private let permissions = DeckPermissionsMonitor()
    private let windowVisibility = DeckWindowVisibility(isVisible: false)
    private let hotkeys = Hotkeys()
    private let ambient = Made90LightingAdapter()
    private var nativeAmbientEnabled = false
    private var hotkeysEnabled = false
    private var notificationsEnabled = false
    private var notificationAllowed = false
    private var notificationGeneration = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        let defaultProject = defaultProjectPath()
        store = DeckStore(
            client: T3Client.discover(),
            persistence: .standard(),
            defaultProject: defaultProject,
            desktop: MacT3DesktopController()
        )
        let hosting = NSHostingController(rootView: DeckView(
            store: store,
            ui: deckUI,
            visibility: windowVisibility,
            permissions: permissions,
            onOpenSettings: { [weak self] pane in self?.openSettings(pane: pane) }
        ))
        window = NSWindow(contentViewController: hosting)
        window.delegate = self
        window.title = "AgentDeck · T3 Code"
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

        settingsWindow = SettingsWindowController(
            store: store,
            deckUI: deckUI,
            permissions: permissions,
            onOpenLighting: { [weak self] in self?.showDashboard(tab: 2) }
        )

        menuBar = MenuBarController(
            store: store,
            permissions: permissions,
            actions: .init(
                openDashboard: { [weak self] in self?.showDashboard(tab: 0) },
                inspectSession: { [weak self] session in
                    guard let self else { return }
                    self.store.selectSession(session.id)
                    self.deckUI.newMode = false
                    self.showDashboard(tab: 0)
                },
                prepareCommand: { [weak self] session, prompt in
                    guard let self else { return }
                    self.store.selectSession(session.id)
                    self.deckUI.newMode = false
                    self.store.prepareSend(prompt)
                    self.showDashboard(tab: 0)
                },
                openSettings: { [weak self] pane in self?.openSettings(pane: pane) },
                openLighting: { [weak self] in self?.showDashboard(tab: 2) },
                quit: { [weak self] in self?.quit() }
            )
        )

        let handleAnyVisibilityChange: (Bool) -> Void = { [weak self] visible in
            guard let self, visible, self.nativeAmbientEnabled else { return }
            self.ambient.syncNow()
        }
        menuBar.onVisibilityChanged = handleAnyVisibilityChange
        settingsWindow.onVisibilityChanged = handleAnyVisibilityChange

        permissions.onSnapshotChanged = { [weak self] snapshot in
            guard let self else { return }
            self.notificationAllowed = snapshot.notifications.isGranted
            self.menuBar.updateStatusItem()
        }

        store.isWindowVisible = { [weak self] in
            self?.isAnyUIVisible() ?? false
        }
        store.didUpdate = { [weak self] in
            guard let self else { return }
            self.menuBar.updateStatusItem()
            if self.nativeAmbientEnabled { self.ambient.syncNow() }
        }
        store.preferencesChanged = { [weak self] in
            self?.updatePreferences()
            self?.menuBar.updateStatusItem()
        }
        store.didTransition = { [weak self] session in self?.notify(session) }
        store.ambientPreviewRequested = { [weak self] request in
            guard let self, self.nativeAmbientEnabled else { return }
            self.ambient.triggerPreview(request, config: self.store.preferences.lighting)
        }
        hotkeys.action = { [weak self] input in
            guard let self else { return }
            if let input { self.store.input(input) }
            self.showDashboard(tab: 0)
        }
        permissions.refresh()
        updatePreferences(requestPermission: false)
        menuBar.updateStatusItem(force: true)
        if store.preferences.openWindowOnLaunch {
            showDashboard()
        }
        syncWindowVisibility()
        store.startPolling()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "AgentDeck")
        appMenu.addItem(withTitle: "打开主控制台", action: #selector(openMainWindow), keyEquivalent: "o")
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettingsMenuAction), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 AgentDeck", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 AgentDeck", action: #selector(quit), keyEquivalent: "q")
        for item in appMenu.items where item.target == nil && (item.action == #selector(openMainWindow) || item.action == #selector(openSettingsMenuAction) || item.action == #selector(quit)) {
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
        let refreshItem = viewMenu.addItem(withTitle: "立即刷新 T3 会话", action: #selector(refresh), keyEquivalent: "r")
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
        windowVisibility.isVisible || menuBar.isPanelVisible || settingsWindow.isVisible
    }

    private func syncWindowVisibility() {
        guard let window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !NSApp.isHidden
        let wasVisible = windowVisibility.isVisible
        windowVisibility.update(visible)
        if visible && !wasVisible && nativeAmbientEnabled {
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

    private func showDashboard(tab: Int? = nil) {
        if let tab { deckUI.tab = tab }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        syncWindowVisibility()
    }

    @objc private func openSettingsMenuAction() {
        openSettings(pane: nil)
    }

    private func openSettings(pane: SettingsPane?) {
        settingsWindow.open(pane: pane)
    }

    @objc private func refresh() { store.input(.refresh) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func updatePreferences(requestPermission: Bool = true) {
        if store.preferences.nativeAmbient != nativeAmbientEnabled {
            nativeAmbientEnabled = store.preferences.nativeAmbient
            if nativeAmbientEnabled {
                ambient.start(store: store, isWindowVisible: { [weak self] in self?.isAnyUIVisible() ?? false })
            } else {
                ambient.stop()
            }
        } else if nativeAmbientEnabled {
            ambient.syncNow()
        }
        if store.preferences.globalHotkeys != hotkeysEnabled {
            hotkeysEnabled = store.preferences.globalHotkeys
            if hotkeysEnabled { store.hotkeyMessage = hotkeys.register() }
            else { hotkeys.unregister(); store.hotkeyMessage = "全局快捷键已关闭。" }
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
                            if !allowed { self.store.message = errorMessage ?? "通知权限未授权。" }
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
        content.body = "一个 T3 会话状态已更新。打开 AgentDeck 查看。"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        menuBar?.shutdown()
        ambient.stopSynchronously()
        store.stopPolling()
        hotkeys.unregister()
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
                FileHandle.standardOutput.write(try AgentDeckDiagnostics.made90DoctorJSON())
                print()
            } catch {
                print("MADE90 diagnostic failed: \(error.localizedDescription)")
                exit(1)
            }

        case .listHID:
            do {
                FileHandle.standardOutput.write(try AgentDeckDiagnostics.listHIDJSON())
                print()
            } catch {
                print("HID inventory failed: \(error.localizedDescription)")
                exit(1)
            }

        case .probe(let path):
            Task {
                do {
                    let client = T3Client.discover()
                    let rows = try await client.list(project: DeckProject(path: path))
                    print("T3 live probe: \(rows.count) sessions")
                    let grouped = Dictionary(grouping: rows, by: \.status).mapValues(\.count)
                    print("States: \(grouped)")
                    if let row = rows.first {
                        let detail = try await client.detail(id: row.id)
                        print("Detail (zero messages): status=\(detail.status), pendingRequests=\(detail.pendingRequestCount ?? 0)")
                    }
                    exit(0)
                } catch {
                    print("Probe failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
            RunLoop.main.run()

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
