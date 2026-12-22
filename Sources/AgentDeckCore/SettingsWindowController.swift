import AppKit
import ServiceManagement
import SwiftUI

public enum SettingsPane: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case harnesses
    case workspaces
    case hardware
    case automation
    case profiles
    case permissions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "通用与菜单栏"
        case .harnesses: "Harness 接入"
        case .workspaces: "项目与空间锚点"
        case .hardware: "实体硬件"
        case .automation: "快捷键与通知"
        case .profiles: "配置档"
        case .permissions: "权限与安全"
        }
    }

    public var subtitle: String {
        switch self {
        case .general: "外观、菜单栏样式与启动方式"
        case .harnesses: "Claude / Codex / AGY / Pi 健康度与一键配置"
        case .workspaces: "监控工程与 0…N 恒定空间锚点（Anchor）"
        case .hardware: "MADE90 201 颗环境灯箱与可选 97 键状态灯"
        case .automation: "自由录制全局快捷键、速切浮窗与系统通知"
        case .profiles: "保存与切换场景方案"
        case .permissions: "按需授予 macOS 系统权限"
        }
    }

    public var icon: String {
        switch self {
        case .general: "gearshape.fill"
        case .harnesses: "point.3.connected.trianglepath.dotted"
        case .workspaces: "folder.fill"
        case .hardware: "keyboard.fill"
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
    public static let all: [SettingsSearchEntry] = [
        // General
        SettingsSearchEntry(id: "appearance", pane: .general, title: "外观主题", subtitle: "跟随系统、浅色或深色", keywords: ["theme", "dark", "light", "appearance", "暗黑", "深色", "浅色", "主题"]),
        SettingsSearchEntry(id: "menubar-style", pane: .general, title: "菜单栏状态样式", subtitle: "图标与计数、状态光点或极简图标", keywords: ["menubar", "status", "icon", "badge", "notch", "菜单栏", "图标", "计数", "光点"]),
        SettingsSearchEntry(id: "launch-window", pane: .general, title: "启动时打开主控制台", subtitle: "关闭后仅静默驻留于顶部菜单栏", keywords: ["startup", "launch", "window", "silent", "静默", "启动", "窗口"]),
        SettingsSearchEntry(id: "login-item", pane: .general, title: "登录时自动启动", subtitle: "开机登录后自动在后台运行 AgentDeck", keywords: ["login", "autostart", "boot", "smappservice", "开机", "自启", "登录"]),

        // Harnesses (4-Harness Integration Health & Onboarding + T3 Host Integration)
        SettingsSearchEntry(id: "harness-onboarding", pane: .harnesses, title: "四端 Harness 接入与健康检查", subtitle: "Claude Code、Codex、Antigravity (AGY) 与 Pi 接入状态、变更预览、自动备份与一键配置", keywords: ["harness", "claude", "codex", "agy", "antigravity", "pi", "hook", "extension", "setup", "uninstall", "backup", "agent-monitor", "接入", "健康", "备份", "卸载", "预览"]),
        SettingsSearchEntry(id: "t3-host-integration", pane: .harnesses, title: "T3 Code 宿主集成与自动探测", subtitle: "自动探测本机 T3 CLI / 应用与只读身份关联，支持手动开关 T3 宿主跳转与 Host Action", keywords: ["t3", "t3code", "host", "deep link", "sqlite", "action", "宿主", "集成", "开关", "自动探测"]),

        // Workspaces & Anchors
        SettingsSearchEntry(id: "watch-all-t3", pane: .workspaces, title: "监听全局 T3 工程", subtitle: "自动发现本机全部已注册 T3 项目", keywords: ["t3", "project", "auto", "discover", "workspace", "自动发现", "项目", "目录"], requiresT3: true),
        SettingsSearchEntry(id: "manual-projects", pane: .workspaces, title: "手动项目目录", subtitle: "添加或移除额外监控的本地项目路径", keywords: ["folder", "path", "add", "remove", "文件夹", "路径", "添加"]),
        SettingsSearchEntry(id: "anchors", pane: .workspaces, title: "空间锚点（Anchor）工作区与会话捷径", subtitle: "配置 0…N 恒定不漂移的工作区或钉住会话快捷键及 97 键矩阵物理指示灯", keywords: ["anchor", "workspace", "session", "pin", "f13", "f20", "t3 app", "codex app", "锚点", "工作区", "钉住", "新建"]),

        // Hardware
        SettingsSearchEntry(id: "made90-ambient", pane: .hardware, title: "顶部 201 颗氛围灯控制（0xFF60）", subtitle: "接管顶部光学光幕并按单一全局最高优状态动态渲染", keywords: ["made90", "201", "led", "ambient", "0xff60", "light", "rgb", "氛围灯", "光幕", "灯光", "灯箱"]),
        SettingsSearchEntry(id: "made90-key-matrix", pane: .hardware, title: "MADE90 97 键矩阵状态灯（可选）", subtitle: "按需点亮已绑定的功能指示键并为其余按键铺设可配置的静默底色，默认关闭以保留原厂按键背光", keywords: ["made90", "97", "key", "matrix", "backlight", "background", "0xff60", "按键灯", "矩阵", "底色", "背光", "指示灯"]),

        // Automation
        SettingsSearchEntry(id: "global-hotkeys", pane: .automation, title: "自由录制全局快捷键（兼容 F13–F20 单键）", subtitle: "录制 Attention Queue 下一待处理、速切浮窗、Anchor 与 T3 ⌘1–9 全局热键", keywords: ["hotkey", "shortcut", "global", "f13", "f14", "f15", "f16", "f17", "f18", "f19", "f20", "f21", "f22", "f23", "f24", "attention", "quick switcher", "快捷键", "热键", "录制", "待处理", "速切"]),
        SettingsSearchEntry(id: "quick-switcher", pane: .automation, title: "速切浮窗（Quick Switcher）快捷键", subtitle: "一键呼出键盘检索浮窗，回车静默秒跳任意活跃会话", keywords: ["quick", "switcher", "panel", "search", "jump", "速切", "浮窗", "检索", "跳转"]),
        SettingsSearchEntry(id: "t3-sidebar-hotkeys", pane: .automation, title: "T3 侧边栏 ⌘1–9 全局快切与预设 Host Action", subtitle: "启用 T3 集成时将全局快捷键转发至 T3 ⌘1–9 或预设指令", keywords: ["t3", "cmd", "1", "9", "sidebar", "host action", "侧边栏", "转发"], requiresT3: true),
        SettingsSearchEntry(id: "notifications", pane: .automation, title: "系统隐私通知", subtitle: "任务完成、等待处理或失败时推送安全横幅", keywords: ["notification", "alert", "banner", "privacy", "通知", "提醒", "推送"]),

        // Profiles
        SettingsSearchEntry(id: "profiles-save", pane: .profiles, title: "保存与应用配置档", subtitle: "保存当前 7 个命令键、按键配色与光幕动效为快照", keywords: ["profile", "preset", "snapshot", "backup", "配置档", "快照", "方案"]),

        // Permissions
        SettingsSearchEntry(id: "perm-accessibility", pane: .permissions, title: "辅助功能权限", subtitle: "仅在启用 T3 集成且绑定了 T3 ⌘1–9 侧边栏全局快切时需要", keywords: ["accessibility", "ax", "privacy", "辅助功能", "权限"]),
        SettingsSearchEntry(id: "perm-notifications", pane: .permissions, title: "系统通知权限", subtitle: "允许 macOS 推送状态变更横幅提醒", keywords: ["notification", "permission", "通知权限"]),
        SettingsSearchEntry(id: "perm-tcc-reset", pane: .permissions, title: "签名状态与清理旧授权", subtitle: "清理旧签名残留的 TCC 缓存、访达定位与重启应用", keywords: ["tcc", "tccutil", "sign", "codesign", "relaunch", "finder", "清理", "签名", "重启", "访达"])
    ]

    public static func search(_ query: String, includeT3: Bool = true) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return all.filter { entry in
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

    func refresh() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            isEnabled = true
            requiresApproval = false
        case .requiresApproval:
            isEnabled = true
            requiresApproval = true
        default:
            isEnabled = false
            requiresApproval = false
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
                statusNote = "已在系统登录项注册，请在「系统设置 → 通用 → 登录项」中允许 AgentDeck。"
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
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: DeckStore
    private let deckUI: DeckViewState
    private let permissions: DeckPermissionsMonitor
    private let hotkeyCenter: HotkeyCenter
    private let navigation = SettingsNavigationState()
    private let loginManager = LaunchAtLoginManager()
    private let harnessOnboarding = HarnessOnboardingController()
    private let visibility = DeckWindowVisibility(isVisible: false)
    private let onOpenQuickSwitcher: () -> Void
    private let onOpenLighting: () -> Void
    private var window: NSWindow?
    var onVisibilityChanged: ((Bool) -> Void)?

    init(
        store: DeckStore,
        deckUI: DeckViewState,
        permissions: DeckPermissionsMonitor,
        hotkeyCenter: HotkeyCenter,
        onOpenQuickSwitcher: @escaping () -> Void = {},
        onOpenLighting: @escaping () -> Void
    ) {
        self.store = store
        self.deckUI = deckUI
        self.permissions = permissions
        self.hotkeyCenter = hotkeyCenter
        self.onOpenQuickSwitcher = onOpenQuickSwitcher
        self.onOpenLighting = onOpenLighting
        super.init()
    }

    var isVisible: Bool { visibility.isVisible }

    func open(pane: SettingsPane? = nil) {
        if let pane {
            navigation.selectedPane = pane
            navigation.searchQuery = ""
        }
        ensureWindow()
        permissions.refresh()
        loginManager.refresh()
        Task { await harnessOnboarding.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        syncVisibility()
    }

    func close() {
        window?.close()
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let rootView = SettingsWindowView(
            store: store,
            ui: deckUI,
            permissions: permissions,
            hotkeyCenter: hotkeyCenter,
            navigation: navigation,
            loginManager: loginManager,
            harnessOnboarding: harnessOnboarding,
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

    func windowDidChangeOcclusionState(_ notification: Notification) { syncVisibility() }
    func windowWillClose(_ notification: Notification) {
        hotkeyCenter.endRecording()
        let wasVisible = visibility.isVisible
        visibility.update(false)
        if wasVisible { onVisibilityChanged?(false) }
    }
    func windowDidMiniaturize(_ notification: Notification) {
        hotkeyCenter.endRecording()
        let wasVisible = visibility.isVisible
        visibility.update(false)
        if wasVisible { onVisibilityChanged?(false) }
    }
    func windowDidDeminiaturize(_ notification: Notification) { syncVisibility() }
    func windowDidBecomeKey(_ notification: Notification) {
        permissions.refresh()
        loginManager.refresh()
        syncVisibility()
    }
}
