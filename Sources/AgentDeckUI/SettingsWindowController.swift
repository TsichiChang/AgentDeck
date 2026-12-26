import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import Combine
import ServiceManagement
import SwiftUI

public enum SettingsPane: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case menuBarLight
    case hardware
    case harnesses
    case workspaces
    case automation
    case profiles
    case permissions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "通用与菜单栏"
        case .menuBarLight: "Mac 顶部灯带"
        case .hardware: "MADE90 灯光"
        case .harnesses: "接入 Agent"
        case .workspaces: "工作区与快捷入口"
        case .automation: "快捷键与通知"
        case .profiles: "配置方案"
        case .permissions: "权限与安全"
        }
    }

    public var subtitle: String {
        switch self {
        case .general: "外观、菜单栏图标、启动与软件更新"
        case .menuBarLight: "设置 Mac 屏幕顶部灯带的显示屏幕、颜色、亮度与优先级"
        case .hardware: "设置 MADE90 顶部 201 颗灯带和 97 键按键背光"
        case .harnesses: "配置会话监控、只读插件和 T3 集成"
        case .workspaces: "管理工作区和常用会话的快捷入口"
        case .automation: "设置全局快捷键和会话提醒"
        case .profiles: "保存或切换命令和灯光设置"
        case .permissions: "管理辅助功能和通知权限"
        }
    }

    public var icon: String {
        switch self {
        case .general: "gearshape.fill"
        case .menuBarLight: "rectangle.topthird.inset.filled"
        case .hardware: "keyboard.fill"
        case .harnesses: "point.3.connected.trianglepath.dotted"
        case .workspaces: "folder.fill"
        case .automation: "bolt.fill"
        case .profiles: "tray.full.fill"
        case .permissions: "checkmark.shield.fill"
        }
    }

    public var shortcutNumber: Int {
        (Self.allCases.firstIndex(of: self) ?? 0) + 1
    }
}

public struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let pane: SettingsPane
    public let title: String
    public let subtitle: String
    public let keywords: [String]
    public let requiresT3: Bool
    private let searchableText: String

    public init(id: String, pane: SettingsPane, title: String, subtitle: String, keywords: [String], requiresT3: Bool = false) {
        self.id = id
        self.pane = pane
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.requiresT3 = requiresT3
        self.searchableText = ([title, subtitle, pane.title] + keywords).joined(separator: " ").lowercased()
    }

    public func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace)
        return tokens.allSatisfy { searchableText.contains($0) }
    }
}

public enum SettingsSearchIndex {
    public static var all: [SettingsSearchEntry] {
        entries(catalog: .bundledDefault)
    }

    public static func entries(catalog: HarnessCatalog = .bundledDefault) -> [SettingsSearchEntry] {
        [
            // General
            SettingsSearchEntry(id: "appearance", pane: .general, title: "外观", subtitle: "跟随系统、浅色或深色", keywords: ["theme", "dark", "light", "appearance", "暗黑", "深色", "浅色", "主题"]),
            SettingsSearchEntry(id: "menubar-style", pane: .general, title: "菜单栏与屏幕灯带", subtitle: "独立开关菜单栏图标与屏幕顶部灯带，并选择图标样式", keywords: ["menubar", "menu bar", "light", "status", "icon", "badge", "notch", "hide", "隐藏菜单栏", "菜单栏图标", "菜单栏灯带", "灯箱", "背光", "光点", "灯光"]),
            SettingsSearchEntry(id: "launch-window", pane: .general, title: "启动时打开控制台", subtitle: "关闭后仅在后台运行或显示菜单栏图标", keywords: ["startup", "launch", "window", "silent", "静默", "启动", "窗口", "主控制台"]),
            SettingsSearchEntry(id: "login-item", pane: .general, title: "登录时自动启动", subtitle: "登录 Mac 后启动 AgentDeck", keywords: ["login", "autostart", "boot", "smappservice", "开机", "自启", "登录"]),
            SettingsSearchEntry(id: "software-updates", pane: .general, title: "软件更新", subtitle: "通过 GitHub Releases 自动检查并安装新版本", keywords: ["update", "upgrade", "release", "github", "version", "auto", "更新", "升级", "版本", "自动更新", "检查更新"]),

            // Mac Menu Bar Light Strip
            SettingsSearchEntry(id: "menubar-light", pane: .menuBarLight, title: "Mac 顶部灯带", subtitle: "独立控制屏幕菜单栏后方的状态灯带、亮度与预设", keywords: ["mac", "menubar", "menu bar", "light", "lightbar", "notch", "顶部灯带", "菜单栏灯带", "屏幕顶部", "灯箱", "背光", "灯光", "亮度", "预设"]),
            SettingsSearchEntry(id: "menubar-light-displays", pane: .menuBarLight, title: "Mac 顶部灯带显示屏幕", subtitle: "多显示器时选择在所有屏幕或指定屏幕上展示顶部灯带", keywords: ["mac", "menubar", "display", "screen", "monitor", "multi", "多屏", "多显示器", "显示器", "屏幕", "指定屏幕", "所有屏幕", "副屏", "外接"]),
            SettingsSearchEntry(id: "menubar-light-rules", pane: .menuBarLight, title: "Mac 顶部灯带状态优先级", subtitle: "自定义异常、等待输入、待验收与工作中的颜色和动效", keywords: ["mac", "menubar", "priority", "color", "rule", "顶部灯带", "优先级", "颜色", "动效", "闪烁", "呼吸"]),
            SettingsSearchEntry(id: "menubar-light-transition", pane: .menuBarLight, title: "Mac 顶部灯带颜色过渡", subtitle: "调整屏幕顶部灯带切换颜色时的渐变时长", keywords: ["mac", "menubar", "transition", "fade", "过渡", "渐变", "时长"]),

            // MADE90 Hardware Lighting
            SettingsSearchEntry(id: "made90-ambient", pane: .hardware, title: "MADE90 顶部 201 颗灯带", subtitle: "同步会话灯效到 MelGeek MADE90 键盘", keywords: ["made90", "201", "led", "ambient", "0xff60", "light", "rgb", "氛围灯", "光幕", "灯光", "灯箱", "灯控", "硬件", "灯效", "同步", "颜色", "键盘灯光"]),
            SettingsSearchEntry(id: "made90-key-matrix", pane: .hardware, title: "MADE90 97 键按键背光", subtitle: "设置状态指示键和其他按键的静默底色", keywords: ["made90", "97", "key", "matrix", "backlight", "background", "0xff60", "按键灯", "矩阵", "底色", "背光", "指示灯", "灯控", "硬件", "状态灯", "97 键", "键盘灯光"]),

            // Harnesses (Integration Health & Onboarding + T3 Host Integration)
            SettingsSearchEntry(id: "harness-onboarding", pane: .harnesses, title: "接入 Agent", subtitle: "检查接入状态，配置或移除只读插件", keywords: ["harness", "hook", "extension", "setup", "uninstall", "backup", "agent-monitor", "接入", "健康", "备份", "卸载", "预览", "插件"] + catalog.definitions.flatMap { [$0.id.rawValue, $0.displayName, catalog.shortLabel(for: $0.id)] }),
            SettingsSearchEntry(id: "t3-host-integration", pane: .harnesses, title: "T3 集成", subtitle: "在 T3 中打开会话、发送指令或新建会话", keywords: ["t3", "t3code", "host", "deep link", "sqlite", "action", "宿主", "集成", "开关", "自动探测", "cli", "自动检测"]),

            // Workspaces & Anchors
            SettingsSearchEntry(id: "watch-all-t3", pane: .workspaces, title: "自动发现 T3 工作区", subtitle: "显示本机 T3 的所有工作区", keywords: ["t3", "project", "auto", "discover", "workspace", "自动发现", "项目", "目录", "工程", "监听"], requiresT3: true),
            SettingsSearchEntry(id: "manual-projects", pane: .workspaces, title: "本地工作区", subtitle: "添加或移除文件夹", keywords: ["folder", "path", "add", "remove", "文件夹", "路径", "添加", "项目", "目录", "手动"]),
            SettingsSearchEntry(id: "anchors", pane: .workspaces, title: "快捷入口", subtitle: "用快捷键打开工作区或常用会话", keywords: ["anchor", "workspace", "session", "pin", "f13", "f20", "t3 app", "codex app", "锚点", "工作区", "钉住", "新建", "空间锚点", "固定", "按键灯", "97"]),

            // Automation
            SettingsSearchEntry(id: "global-hotkeys", pane: .automation, title: "全局快捷键", subtitle: "打开控制台或下一条待处理会话", keywords: ["hotkey", "shortcut", "global", "f13", "f14", "f15", "f16", "f17", "f18", "f19", "f20", "f21", "f22", "f23", "f24", "attention", "quick switcher", "快捷键", "热键", "录制", "待处理", "速切", "attention queue", "anchor", "组合键", "单键"]),
            SettingsSearchEntry(id: "quick-switcher", pane: .automation, title: "搜索会话", subtitle: "用快捷键打开搜索，按回车跳转", keywords: ["quick", "switcher", "panel", "search", "jump", "速切", "浮窗", "检索", "跳转", "速切浮窗", "quick switcher"]),
            SettingsSearchEntry(id: "t3-sidebar-hotkeys", pane: .automation, title: "T3 快捷键", subtitle: "切换侧边栏会话或使用快捷命令", keywords: ["t3", "cmd", "1", "9", "sidebar", "host action", "侧边栏", "转发", "快切", "预设"], requiresT3: true),
            SettingsSearchEntry(id: "notifications", pane: .automation, title: "系统通知", subtitle: "在需要回复、完成或失败时提醒", keywords: ["notification", "alert", "banner", "privacy", "通知", "提醒", "推送", "隐私", "横幅"]),

            // Profiles
            SettingsSearchEntry(id: "profiles-save", pane: .profiles, title: "配置方案", subtitle: "保存或切换命令、配色和灯效", keywords: ["profile", "preset", "snapshot", "backup", "配置档", "快照", "方案", "光幕", "应用"]),

            // Permissions
            SettingsSearchEntry(id: "perm-accessibility", pane: .permissions, title: "辅助功能", subtitle: "使用快捷键切换 T3 侧边栏会话时需要", keywords: ["accessibility", "ax", "privacy", "辅助功能", "权限", "快切", "⌘1"]),
            SettingsSearchEntry(id: "perm-notifications", pane: .permissions, title: "通知权限", subtitle: "允许 AgentDeck 发送系统通知", keywords: ["notification", "permission", "通知权限", "系统通知", "横幅"]),
            SettingsSearchEntry(id: "perm-tcc-reset", pane: .permissions, title: "签名与授权排查", subtitle: "重置辅助功能授权或重启应用", keywords: ["tcc", "tccutil", "sign", "codesign", "relaunch", "finder", "清理", "签名", "重启", "访达", "缓存", "旧授权"])
        ]
    }

    public static func search(_ query: String, includeT3: Bool = true, catalog: HarnessCatalog = .bundledDefault) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return entries(catalog: catalog).filter { entry in
            (includeT3 || !entry.requiresT3) && entry.matches(trimmed)
        }
    }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published var selectedPane: SettingsPane = .general
    @Published var searchQuery: String = ""
    @Published var highlightedEntryID: String?
    @Published var focusSearchTrigger: Int = 0
    @Published var inlineNotice: String?
    private var highlightTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    func navigate(to pane: SettingsPane, highlight entryID: String? = nil) {
        selectedPane = pane
        highlightTask?.cancel()
        highlightTask = nil
        if let entryID {
            highlightedEntryID = entryID
            highlightTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled, let self, self.highlightedEntryID == entryID else { return }
                self.highlightedEntryID = nil
            }
        } else {
            highlightedEntryID = nil
        }
    }

    func showNotice(_ text: String) {
        noticeTask?.cancel()
        inlineNotice = text
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled, let self, self.inlineNotice == text else { return }
            self.inlineNotice = nil
        }
    }
}

@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var requiresApproval: Bool = false
    @Published private(set) var statusNote: String?

    private let statusProvider: () -> SMAppService.Status

    init(statusProvider: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status }) {
        self.statusProvider = statusProvider
    }

    func refresh() {
        let status = statusProvider()
        let nextEnabled: Bool
        let nextRequiresApproval: Bool
        switch status {
        case .enabled:
            nextEnabled = true
            nextRequiresApproval = false
        case .requiresApproval:
            nextEnabled = true
            nextRequiresApproval = true
        default:
            nextEnabled = false
            nextRequiresApproval = false
        }
        if isEnabled != nextEnabled {
            isEnabled = nextEnabled
        }
        if requiresApproval != nextRequiresApproval {
            requiresApproval = nextRequiresApproval
        }
    }

    func setEnabled(_ enabled: Bool) {
        statusNote = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
            if requiresApproval {
                statusNote = "请在「系统设置 → 通用 → 登录项」中允许 AgentDeck。"
            }
        } catch {
            refresh()
            statusNote = "未能修改登录项：\(error.localizedDescription)（请确认 AgentDeck.app 位于「应用程序」目录后重试）"
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
package final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: DeckStore
    private let permissions: DeckPermissionsMonitor
    private let hotkeyCenter: HotkeyCenter
    private let navigation = SettingsNavigationState()
    private let loginManager: LaunchAtLoginManager
    private let harnessOnboarding: HarnessOnboardingController
    private let updater: AppUpdater
    private let visibility = DeckWindowVisibility(isVisible: false)
    private let onOpenQuickSwitcher: () -> Void
    private let onOpenLighting: () -> Void
    private var appDidBecomeActiveCancellable: AnyCancellable?
    private var window: NSWindow?
    package var onVisibilityChanged: ((Bool) -> Void)?

    package convenience init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        hotkeyCenter: HotkeyCenter,
        harnessOnboarding: HarnessOnboardingController,
        updater: AppUpdater,
        onOpenQuickSwitcher: @escaping () -> Void = {},
        onOpenLighting: @escaping () -> Void
    ) {
        self.init(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            harnessOnboarding: harnessOnboarding,
            updater: updater,
            loginManager: LaunchAtLoginManager(),
            notificationCenter: .default,
            onOpenQuickSwitcher: onOpenQuickSwitcher,
            onOpenLighting: onOpenLighting
        )
    }

    init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        hotkeyCenter: HotkeyCenter,
        harnessOnboarding: HarnessOnboardingController,
        updater: AppUpdater,
        loginManager: LaunchAtLoginManager,
        notificationCenter: NotificationCenter = .default,
        onOpenQuickSwitcher: @escaping () -> Void = {},
        onOpenLighting: @escaping () -> Void
    ) {
        self.store = store
        self.permissions = permissions
        self.hotkeyCenter = hotkeyCenter
        self.harnessOnboarding = harnessOnboarding
        self.updater = updater
        self.loginManager = loginManager
        self.onOpenQuickSwitcher = onOpenQuickSwitcher
        self.onOpenLighting = onOpenLighting
        super.init()
        appDidBecomeActiveCancellable = notificationCenter
            .publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.handleApplicationDidBecomeActive()
            }
    }

    private func handleApplicationDidBecomeActive() {
        guard let window, window.isVisible, !window.isMiniaturized else { return }
        loginManager.refresh()
    }

    package var isVisible: Bool { visibility.isVisible }

    package func open(pane: SettingsPane? = nil, highlight entryID: String? = nil) {
        if let pane {
            navigation.searchQuery = ""
            navigation.navigate(to: pane, highlight: entryID)
        }
        ensureWindow()
        permissions.refresh()
        loginManager.refresh()
        Task { await harnessOnboarding.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        syncVisibility()
    }

    package func close() {
        window?.close()
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let rootView = SettingsWindowView(
            store: store,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            navigation: navigation,
            loginManager: loginManager,
            harnessOnboarding: harnessOnboarding,
            updater: updater,
            visibility: visibility,
            openQuickSwitcher: { [weak self] in self?.onOpenQuickSwitcher() },
            openLighting: { [weak self] in self?.onOpenLighting() }
        )
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.delegate = self
        win.title = "AgentDeck 设置"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.toolbar = NSToolbar()
        win.toolbarStyle = .unified
        win.titlebarSeparatorStyle = .none
        win.standardWindowButton(.zoomButton)?.isEnabled = false
        win.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        win.setContentSize(NSSize(width: 820, height: 640))
        win.minSize = NSSize(width: 740, height: 560)
        win.maxSize = NSSize(width: 1120, height: 880)
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("AgentDeckSettingsWindow")
        if win.frame.origin == .zero {
            win.center()
        }
        window = win
    }

    private func syncVisibility() {
        let wasVisible = visibility.isVisible
        guard let window else {
            visibility.update(false)
            if wasVisible { onVisibilityChanged?(false) }
            return
        }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !NSApp.isHidden
        visibility.update(visible)
        if visible != wasVisible {
            onVisibilityChanged?(visible)
        }
    }

    package func windowDidChangeOcclusionState(_ notification: Notification) { syncVisibility() }
    package func windowWillClose(_ notification: Notification) {
        hotkeyCenter.endRecording()
        let wasVisible = visibility.isVisible
        visibility.update(false)
        if wasVisible { onVisibilityChanged?(false) }
    }
    package func windowDidMiniaturize(_ notification: Notification) {
        hotkeyCenter.endRecording()
        let wasVisible = visibility.isVisible
        visibility.update(false)
        if wasVisible { onVisibilityChanged?(false) }
    }
    package func windowDidDeminiaturize(_ notification: Notification) { syncVisibility() }
    package func windowDidBecomeKey(_ notification: Notification) {
        loginManager.refresh()
        syncVisibility()
    }
}
