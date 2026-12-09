import AppKit
import SwiftUI
import Carbon.HIToolbox
import UserNotifications

@MainActor final class Hotkeys {
    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    var action: ((Int) -> Void)?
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
            DispatchQueue.main.async { owner.action?(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return "全局快捷键注册失败（\(result)）。" }
        let keyCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_D]
        let names = ["1", "2", "3", "4", "5", "6", "D"]
        var failed: [String] = []
        for (index, code) in keyCodes.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4147444B, id: UInt32(index + 1))
            let status = RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.append(names[index]) }
        }
        return failed.isEmpty ? "已注册 7 个全局快捷键。" : "已注册 \(refs.count)/7；冲突或不可用：\(failed.joined(separator: ", "))。"
    }
    func unregister() {
        for ref in refs { UnregisterEventHotKey(ref) }; refs.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

@MainActor final class DeckAppDelegate: NSObject, NSApplicationDelegate {
    private var store: DeckStore!
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private let hotkeys = Hotkeys()
    private var hotkeysEnabled = false
    private var notificationsEnabled = false
    private var notificationAllowed = false
    private var notificationGeneration = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let defaultProject = defaultProjectPath()
        store = DeckStore(client: T3Client.discover(), persistence: .standard(), defaultProject: defaultProject)
        let hosting = NSHostingController(rootView: DeckView(store: store))
        window = NSWindow(contentViewController: hosting)
        window.title = "AgentDeck · T3 Code"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 940, height: 710))
        window.minSize = NSSize(width: 780, height: 600)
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
        store.didUpdate = { [weak self] in self?.updateStatusItem() }
        store.preferencesChanged = { [weak self] in self?.updatePreferences() }
        store.didTransition = { [weak self] session in self?.notify(session) }
        hotkeys.action = { [weak self] id in
            guard let self else { return }
            if id >= 1 && id <= 6 { self.store.input(.slot(id - 1)) }
            self.showDashboard()
        }
        updatePreferences(requestPermission: false); updateStatusItem(); showDashboard(); store.startPolling()
    }
    private func defaultProjectPath() -> String? {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--project"), args.indices.contains(index+1) { return args[index+1] }
        if let env = ProcessInfo.processInfo.environment["AGENTDECK_PROJECT"] { return env }
        // The application repository may live outside any registered T3 project.
        return nil
    }
    @objc private func showDashboard() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func refresh() { store.input(.refresh) }
    @objc private func quit() { NSApp.terminate(nil) }
    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "AgentDeck")
        button.title = store.pendingCount > 0 ? " !\(store.pendingCount)" : store.runningCount > 0 ? " \(store.runningCount)" : ""
        button.toolTip = "AgentDeck：\(store.runningCount) 工作中，\(store.pendingCount) 等待处理"
    }
    private func updatePreferences(requestPermission: Bool = true) {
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
    func applicationWillTerminate(_ notification: Notification) { store.stopPolling(); hotkeys.unregister() }
}

@main struct AgentDeckMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--probe"), args.indices.contains(index+1) {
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
