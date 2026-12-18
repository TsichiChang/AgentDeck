import AppKit
import SwiftUI
import Carbon.HIToolbox
import UserNotifications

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
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)
            guard result == noErr, hotkeyID.signature == 0x4147444B else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            let id = Int(hotkeyID.id)
            DispatchQueue.main.async { owner.dispatch(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return "全局快捷键注册失败（\(result)）。" }
        var failed: [String] = []
        for (index, binding) in bindings.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4147444B, id: UInt32(index + 1))
            let status = RegisterEventHotKey(UInt32(binding.code), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.append(binding.name) }
        }
        return failed.isEmpty ? "已注册 \(refs.count) 个全局快捷键。" : "已注册 \(refs.count)/\(bindings.count)；冲突或不可用：\(failed.joined(separator: ", "))。"
    }
    func unregister() {
        for ref in refs { UnregisterEventHotKey(ref) }; refs.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: DeckStore!
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private let windowVisibility = DeckWindowVisibility(isVisible: true)
    private let hotkeys = Hotkeys()
    private let hardware = Made90HIDController()
    private let ambient = Made90AmbientController()
    private var lastStatusCounts: (running: Int, pending: Int)?
    private var nativeKeyboardEnabled = false
    private var nativeCommandsEnabled = false
    private var nativeAmbientEnabled = false
    private var hotkeysEnabled = false
    private var notificationsEnabled = false
    private var notificationAllowed = false
    private var notificationGeneration = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let defaultProject = defaultProjectPath()
        store = DeckStore(client: T3Client.discover(), persistence: .standard(), defaultProject: defaultProject, desktop: MacT3DesktopController())
        let hosting = NSHostingController(rootView: DeckView(store: store, visibility: windowVisibility))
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
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 AgentDeck", action: #selector(showDashboard), keyEquivalent: "")
        menu.addItem(withTitle: "立即刷新", action: #selector(refresh), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 AgentDeck", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        statusItem.menu = menu
        store.isWindowVisible = { [weak self] in self?.windowVisibility.isVisible ?? false }
        store.didUpdate = { [weak self] in
            guard let self else { return }
            self.updateStatusItem()
            if self.nativeKeyboardEnabled { self.hardware.syncNow() }
            if self.nativeAmbientEnabled { self.ambient.syncNow() }
        }
        store.preferencesChanged = { [weak self] in self?.updatePreferences() }
        store.didTransition = { [weak self] session in self?.notify(session) }
        store.ambientPreviewRequested = { [weak self] request in
            guard let self, self.nativeAmbientEnabled else { return }
            self.ambient.triggerPreview(request, config: self.store.preferences.lighting)
        }
        hotkeys.action = { [weak self] input in
            guard let self else { return }
            if let input { self.store.input(input) }
            self.showDashboard()
        }
        updatePreferences(requestPermission: false); updateStatusItem(); showDashboard(); syncWindowVisibility(); store.startPolling()
    }
    private func defaultProjectPath() -> String? {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--project"), args.indices.contains(index+1) { return args[index+1] }
        if let env = ProcessInfo.processInfo.environment["AGENTDECK_PROJECT"] { return env }
        // The application repository may live outside any registered T3 project.
        return nil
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
    @objc private func showDashboard() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        syncWindowVisibility()
    }
    @objc private func refresh() { store.input(.refresh) }
    @objc private func quit() { NSApp.terminate(nil) }
    private func updateStatusItem() {
        let counts = (running: store.runningCount, pending: store.pendingCount)
        if let last = lastStatusCounts, last == counts { return }
        lastStatusCounts = counts
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "AgentDeck")
        button.title = counts.pending > 0 ? " !\(counts.pending)" : counts.running > 0 ? " \(counts.running)" : ""
        button.toolTip = "AgentDeck：\(counts.running) 工作中，\(counts.pending) 等待处理"
    }
    private func updatePreferences(requestPermission: Bool = true) {
        if store.preferences.nativeKeyboard != nativeKeyboardEnabled || store.preferences.nativeCommands != nativeCommandsEnabled {
            nativeKeyboardEnabled = store.preferences.nativeKeyboard
            nativeCommandsEnabled = store.preferences.nativeCommands
            if nativeKeyboardEnabled { hardware.start(store: store, bindActions: nativeCommandsEnabled) }
            else { hardware.stop() }
        } else if nativeKeyboardEnabled {
            hardware.syncNow()
        }
        if store.preferences.nativeAmbient != nativeAmbientEnabled {
            nativeAmbientEnabled = store.preferences.nativeAmbient
            if nativeAmbientEnabled {
                ambient.start(store: store, isWindowVisible: { [weak self] in self?.windowVisibility.isVisible ?? false })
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
            notificationAllowed = false
            notificationGeneration += 1
            let generation = notificationGeneration
            if notificationsEnabled {
                let center = UNUserNotificationCenter.current()
                if requestPermission {
                    center.requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, error in
                        DispatchQueue.main.async {
                            guard let self, self.notificationGeneration == generation else { return }
                            self.notificationAllowed = allowed
                            if !allowed { self.store.message = error?.localizedDescription ?? "通知权限未授权。" }
                        }
                    }
                } else {
                    center.getNotificationSettings { [weak self] settings in
                        DispatchQueue.main.async {
                            guard let self, self.notificationGeneration == generation else { return }
                            self.notificationAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                        }
                    }
                }
            }
        } else if notificationsEnabled && !notificationAllowed {
            notificationGeneration += 1
            let generation = notificationGeneration
            UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
                DispatchQueue.main.async {
                    guard let self, self.notificationGeneration == generation else { return }
                    self.notificationAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                }
            }
        }
    }
    private func notify(_ session: DeckSession) {
        guard notificationsEnabled, notificationAllowed else { return }
        let content = UNMutableNotificationContent()
        content.title = "AgentDeck · \(session.state.title)"
        // Avoid leaking project or thread names in lock-screen previews.
        content.body = "一个 T3 会话状态已更新。打开 AgentDeck 查看。"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { ambient.stopSynchronously(); hardware.stop(); store.stopPolling(); hotkeys.unregister() }
}

@main struct AgentDeckMain {
    private static func replayPaths(in args: [String], at index: Int, fixtureArgument: String) -> (fixture: String, project: String) {
        guard args.indices.contains(index + 1),
              let projectIndex = args.firstIndex(of: "--project"), args.indices.contains(projectIndex + 1) else {
            print("Usage: AgentDeck \(args[index]) <\(fixtureArgument)> --project <registered-project>")
            exit(1)
        }
        return (args[index + 1], args[projectIndex + 1])
    }

    @MainActor private static func replayStore(project: String, preferencesPrefix: String) -> DeckStore {
        let preferencesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(preferencesPrefix)-\(UUID().uuidString).json")
        return DeckStore(client: ReplayReadOnlyT3(base: T3Client.discover()),
                         persistence: PreferenceStore(url: preferencesURL), defaultProject: project)
    }

    private static func printReplay(_ output: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        FileHandle.standardOutput.write(try encoder.encode(output))
        print()
    }

    @MainActor static func main() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--replay-signals") {
            let (fixture, project) = replayPaths(in: args, at: index, fixtureArgument: "fixture.json")
            Task {
                do {
                    let trace = try DeckSignalTrace.decode(Data(contentsOf: URL(fileURLWithPath: fixture)))
                    let store = replayStore(project: project, preferencesPrefix: "agentdeck-replay")
                    await store.refresh()
                    let steps = await DeckSignalReplay.run(trace, store: store)
                    struct Output: Encodable {
                        let format: String
                        let hiveVerified = false // No native MADE90 device or proprietary protocol validation.
                        let readOnly = true
                        let sessionCount: Int
                        let readErrors: [String]
                        let steps: [DeckSignalReplay.Step]
                    }
                    try printReplay(Output(format: trace.sourceFormat, sessionCount: store.sessions.count, readErrors: store.errors, steps: steps))
                    exit(store.errors.isEmpty ? 0 : 1)
                } catch { print("Signal replay failed: \(error.localizedDescription)"); exit(1) }
            }
            RunLoop.main.run()
        } else if let index = args.firstIndex(of: "--replay-codex-reports") {
            let (fixture, project) = replayPaths(in: args, at: index, fixtureArgument: "scenario.json")
            Task {
                do {
                    let scenario = try Made90CodexScenario.decode(Data(contentsOf: URL(fileURLWithPath: fixture)))
                    let store = replayStore(project: project, preferencesPrefix: "agentdeck-wire-replay")
                    await store.refresh()
                    let steps = try await Made90CodexReplay.run(scenario, store: store)
                    struct Output: Encodable {
                        let format: String
                        let synthetic = true
                        let hiveVerified = false
                        let hardwareVerified = false
                        let readOnly = true
                        let sessionCount: Int
                        let readErrors: [String]
                        let steps: [Made90CodexReplay.Step]
                    }
                    try printReplay(Output(format: scenario.format, sessionCount: store.sessions.count, readErrors: store.errors, steps: steps))
                    exit(store.errors.isEmpty ? 0 : 1)
                } catch { print("Codex report replay failed: \(error.localizedDescription)"); exit(1) }
            }
            RunLoop.main.run()
        } else if args.contains("--made90-ambient-check") {
            guard let options = Made90AmbientCheck.Options(arguments: Array(args.dropFirst())) else {
                print("Usage: AgentDeck --made90-ambient-check [--seconds 1...20]"); exit(1)
            }
            Task { exit(await Made90AmbientCheck.run(options)) }
            RunLoop.main.run()
        } else if args.contains("--made90-check") {
            guard let options = Made90ArrivalCheck.Options(arguments: Array(args.dropFirst())) else {
                print("Usage: AgentDeck --made90-check [--seconds 1...120] [--lights]"); exit(1)
            }
            Task { exit(await Made90ArrivalCheck.run(options)) }
            RunLoop.main.run()
        } else if args.contains("--made90-doctor") {
            do { FileHandle.standardOutput.write(try Made90HIDController.diagnostic()); print() }
            catch { print("MADE90 diagnostic failed: \(error.localizedDescription)"); exit(1) }
        } else if args.contains("--list-hid") {
            do { FileHandle.standardOutput.write(try HIDInventory.json()); print() }
            catch { print("HID inventory failed: \(error.localizedDescription)"); exit(1) }
        } else if let index = args.firstIndex(of: "--probe"), args.indices.contains(index+1) {
            let path = args[index+1]
            Task {
                do {
                    let client = T3Client.discover(), rows = try await client.list(project: DeckProject(path: path))
                    print("T3 live probe: \(rows.count) sessions")
                    let grouped = Dictionary(grouping: rows, by: \.status).mapValues(\.count)
                    print("States: \(grouped)")
                    if let row = rows.first { let detail = try await client.detail(id: row.id); print("Detail (zero messages): status=\(detail.status), pendingRequests=\(detail.pendingRequestCount ?? 0)") }
                    exit(0)
                } catch { print("Probe failed: \(error.localizedDescription)"); exit(1) }
            }
            RunLoop.main.run()
        } else {
            let app = NSApplication.shared
            let delegate = DeckAppDelegate()
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        }
    }
}
