import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import SwiftUI

public struct MenuBarStatusSignature: Equatable, Sendable {
    public let running: Int
    public let pending: Int
    public let errors: Int
    public let finished: Int
    public let unknown: Int
    public let hasSyncError: Bool
    public let iconEnabled: Bool
    public let style: MenuBarDisplayStyle
    public let lightBarEnabled: Bool
    public let lightBarDisplayTarget: ScreenLightDisplayTarget
    public let ambientActive: Bool
    public let priorityOrder: [AmbientStateKey]
    private let resolvedIndicatorState: AmbientStateKey?
    private(set) var lightBar: MenuBarLight?

    private func count(for key: AmbientStateKey) -> Int {
        switch key {
        case .error: errors
        case .waitingInput: pending
        case .finished: finished
        case .working: running
        case .idle: 0
        }
    }

    /// The menu icon, count badge, light strip, and Settings previews always follow the same priority order.
    var indicator: (tone: MenuBarSemanticTone, count: Int) {
        if let state = resolvedIndicatorState {
            return (MenuBarSemanticTone(ambientState: state), count(for: state))
        }
        return (hasSyncError ? .syncWarning : .idle, 0)
    }

    public init(
        running: Int,
        pending: Int,
        errors: Int,
        finished: Int = 0,
        unknown: Int = 0,
        hasSyncError: Bool,
        iconEnabled: Bool = true,
        style: MenuBarDisplayStyle,
        lightBarEnabled: Bool = false,
        lightBarDisplayTarget: ScreenLightDisplayTarget = .all,
        ambientActive: Bool,
        lighting: AmbientLightingConfig? = .standard,
        priorityOrder: [AmbientStateKey]? = nil
    ) {
        self.running = running
        self.pending = pending
        self.errors = errors
        self.finished = finished
        self.unknown = unknown
        self.hasSyncError = hasSyncError
        self.iconEnabled = iconEnabled
        self.style = style
        self.lightBarEnabled = lightBarEnabled
        self.lightBarDisplayTarget = lightBarDisplayTarget.normalized()
        self.ambientActive = ambientActive

        var effectiveConfig = (lighting ?? .standard).normalized()
        if let priorityOrder {
            effectiveConfig.priorityOrder = priorityOrder
            effectiveConfig = effectiveConfig.normalized()
        }
        self.priorityOrder = effectiveConfig.priorityOrder

        let isActive: (AmbientStateKey) -> Bool = { key in
            switch key {
            case .error: errors > 0
            case .waitingInput: pending > 0
            case .finished: finished > 0
            case .working: running > 0
            case .idle: false
            }
        }

        // Route macro light priority through AmbientActivity so disabling a higher-priority
        // rule (e.g. .error) cleanly falls through to the next enabled active state instead of
        // blanking the menu bar strip. When all active states are disabled, fall back to the
        // highest-priority active state for the icon/badge while keeping lightBar nil.
        let enabledState: AmbientStateKey? = lighting != nil
            ? AmbientActivity.highestPriority(
                in: effectiveConfig,
                includeIdle: false,
                requireEnabled: true,
                isActive: isActive
            )
            : nil
        let fallbackState = AmbientActivity.highestPriority(
            in: effectiveConfig,
            includeIdle: false,
            requireEnabled: false,
            isActive: isActive
        )
        self.resolvedIndicatorState = enabledState ?? fallbackState

        if lightBarEnabled, lighting != nil, let enabledState {
            lightBar = MenuBarLight(state: enabledState, lighting: effectiveConfig)
        }
    }

    public init(snapshot: DeckSurfaceSnapshot) {
        self.init(
            running: snapshot.workingCount,
            pending: snapshot.waitingInputCount,
            errors: snapshot.unseenErrorCount,
            finished: snapshot.unseenFinishedCount,
            unknown: snapshot.sessions.count(where: \.isStale),
            hasSyncError: snapshot.hasMonitorError,
            iconEnabled: snapshot.menuBarIconEnabled,
            style: snapshot.menuBarStyle,
            lightBarEnabled: snapshot.menuBarLightEnabled,
            lightBarDisplayTarget: snapshot.menuBarLightDisplayTarget,
            ambientActive: snapshot.ambientHardwareActive,
            lighting: snapshot.menuBarLighting,
            priorityOrder: snapshot.menuBarLighting.priorityOrder
        )
    }
}

public enum MenuBarSemanticTone: Equatable, Sendable {
    case error
    case waiting
    case running
    case finished
    case syncWarning
    case idle

    public init(ambientState: AmbientStateKey) {
        switch ambientState {
        case .error: self = .error
        case .waitingInput: self = .waiting
        case .working: self = .running
        case .finished: self = .finished
        case .idle: self = .idle
        }
    }

    public var ambientStateKey: AmbientStateKey? {
        switch self {
        case .error: .error
        case .waiting: .waitingInput
        case .running: .working
        case .finished: .finished
        case .idle, .syncWarning: nil
        }
    }

    var dotColor: NSColor? {
        switch self {
        case .error: NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
        case .waiting: NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
        case .running: NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
        case .finished: NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
        case .syncWarning: NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
        case .idle: nil
        }
    }
}

public enum StatusBarIconSurface {
    public static func tone(for state: MenuBarStatusSignature) -> MenuBarSemanticTone {
        state.indicator.tone
    }

    public static func badgeTitle(for state: MenuBarStatusSignature) -> String {
        let count = state.indicator.count
        return state.style.showsCount && count > 0 ? " \(count)" : ""
    }

    public static func tooltip(for state: MenuBarStatusSignature) -> String {
        var parts: [String] = []
        if state.errors > 0 { parts.append("\(state.errors) 个异常") }
        if state.pending > 0 { parts.append("\(state.pending) 个等待处理") }
        if state.running > 0 { parts.append("\(state.running) 个工作中") }
        if state.finished > 0 { parts.append("\(state.finished) 个待验收") }
        if state.unknown > 0 { parts.append("\(state.unknown) 个状态未知") }
        if state.hasSyncError { parts.append("同步异常") }
        if parts.isEmpty { parts.append("暂无待处理会话") }
        if state.ambientActive {
            parts.append("MADE90 键盘灯已连接")
        }
        return "AgentDeck · " + parts.joined(separator: " · ")
    }

    static func makeIcon(for state: MenuBarStatusSignature, lightVisible: Bool = false) -> NSImage {
        let semantic = tone(for: state)
        let showDot = state.style.showsDot && semantic.dotColor != nil
        let symbolName = (semantic == .error || semantic == .waiting) ? "command.square.fill" : "command.square"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)

        if !showDot {
            let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AgentDeck")?
                .withSymbolConfiguration(config) ?? NSImage(size: NSSize(width: 18, height: 18))
            base.isTemplate = true
            return base
        }

        let dotColor = semantic.dotColor!
        let size = NSSize(width: 21, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AgentDeck")?
                .withSymbolConfiguration(config) else {
                return false
            }

            let symSize = symbol.size
            let drawRect = NSRect(
                x: max(0, (17 - symSize.width) * 0.5),
                y: max(0, (size.height - symSize.height) * 0.5),
                width: symSize.width,
                height: symSize.height
            )

            // Render crisp monochrome Retina vector glyph tinted to labelColor, then notch
            // an optical cutout for the semantic status dot inside an isolated transparency layer.
            let cutoutRect = NSRect(x: 13.0, y: 10.2, width: 7.4, height: 7.4)
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.setBlendMode(.sourceIn)
                NSColor.labelColor.setFill()
                ctx.fill(drawRect)
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: cutoutRect)
                ctx.endTransparencyLayer()
            } else {
                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }

            // Draw crisp semantic LED dot
            let dotRect = NSRect(x: 14.1, y: 11.3, width: 5.2, height: 5.2)
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

private final class TopAnchoredHostingController<Content: View>: NSHostingController<Content> {
    var onLayoutSizeChange: ((NSSize) -> Void)?
    private var lastReportedSize: NSSize = .zero

    override func viewDidLayout() {
        super.viewDidLayout()
        let fitting = view.fittingSize
        guard fitting.width > 10, fitting.height > 10 else { return }
        if abs(fitting.width - lastReportedSize.width) > 0.5 || abs(fitting.height - lastReportedSize.height) > 0.5 {
            lastReportedSize = fitting
            onLayoutSizeChange?(fitting)
        }
    }
}

@MainActor
package final class MenuBarController: NSObject, DisplaySurface {
    package let surfaceID = "menubar"

    package struct Actions {
        package let openDashboard: () -> Void
        package let openQuickSwitcher: () -> Void
        package let inspectSession: (DeckSession) -> Void
        package let prepareCommand: (DeckSession, String) -> Void
        package let openSettings: (SettingsPane) -> Void
        package let openUpdates: (Bool) -> Void
        package let openLighting: () -> Void
        package let quit: () -> Void

        package init(
            openDashboard: @escaping () -> Void,
            openQuickSwitcher: @escaping () -> Void,
            inspectSession: @escaping (DeckSession) -> Void,
            prepareCommand: @escaping (DeckSession, String) -> Void,
            openSettings: @escaping (SettingsPane) -> Void,
            openUpdates: @escaping (Bool) -> Void,
            openLighting: @escaping () -> Void,
            quit: @escaping () -> Void
        ) {
            self.openDashboard = openDashboard
            self.openQuickSwitcher = openQuickSwitcher
            self.inspectSession = inspectSession
            self.prepareCommand = prepareCommand
            self.openSettings = openSettings
            self.openUpdates = openUpdates
            self.openLighting = openLighting
            self.quit = quit
        }
    }

    private let store: DeckStore
    private let permissions: DeckPermissionsMonitor
    private let updater: AppUpdater
    private let actions: Actions
    private let statusItem: NSStatusItem
    private let lightBar = MenuBarLightController()
    private let interaction = PopoverInteractionModel()
    private let panelHost: FloatingPanelHost<TopAnchoredHostingController<MenuBarPopoverView>>
    private var lastSignature: MenuBarStatusSignature?
    private var panelOpenDate: Date = .distantPast
    private var panelAnimationToken = 0
    package var onVisibilityChanged: ((Bool) -> Void)? {
        get { panelHost.onVisibilityChanged }
        set { panelHost.onVisibilityChanged = newValue }
    }
    package var isPinned: Bool { interaction.isPinned }

    package convenience init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        updater: AppUpdater,
        actions: Actions
    ) {
        self.init(
            store: store,
            permissions: permissions,
            updater: updater,
            actions: actions,
            monitorBackend: LiveDismissMonitorBackend.shared
        )
    }

    init(
        store: DeckStore,
        permissions: DeckPermissionsMonitor,
        updater: AppUpdater,
        actions: Actions,
        monitorBackend: any DismissMonitorBackend = LiveDismissMonitorBackend.shared
    ) {
        self.store = store
        self.permissions = permissions
        self.updater = updater
        self.actions = actions
        self.panelHost = FloatingPanelHost(
            configuration: .menuBarPopover,
            monitorBackend: monitorBackend
        )
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem.isVisible = store.preferences.menuBarIconEnabled
        super.init()

        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        lightBar.visibilityChanged = { [weak self] in self?.updateStatusItem(force: true) }
        store.registerSurface(interaction)
        store.registerSurface(self)
        updateStatusItem(force: true)
    }

    package var isPanelVisible: Bool {
        panelHost.isVisible
    }

    var isStatusItemVisible: Bool {
        statusItem.isVisible
    }

    package func render(snapshot: DeckSurfaceSnapshot) {
        applyStatusSignature(MenuBarStatusSignature(snapshot: snapshot), force: false)
    }

    package func updateStatusItem(force: Bool = false) {
        applyStatusSignature(MenuBarStatusSignature(snapshot: store.surfaceSnapshot), force: force)
    }

    private func applyStatusSignature(_ signature: MenuBarStatusSignature, force: Bool) {
        if !force, lastSignature == signature { return }
        lastSignature = signature
        lightBar.update(signature.lightBar, displayTarget: signature.lightBarDisplayTarget)

        if statusItem.isVisible != signature.iconEnabled {
            if !signature.iconEnabled {
                closePanel()
            }
            statusItem.isVisible = signature.iconEnabled
        }

        guard signature.iconEnabled, let button = statusItem.button else { return }
        button.image = StatusBarIconSurface.makeIcon(for: signature, lightVisible: lightBar.isVisible)
        let titleText = StatusBarIconSurface.badgeTitle(for: signature)
        if titleText.isEmpty {
            button.title = ""
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.attributedTitle = NSAttributedString(
                string: titleText,
                attributes: [.font: font]
            )
        }
        let tip = StatusBarIconSurface.tooltip(for: signature)
        button.toolTip = tip
        button.setAccessibilityTitle(tip)
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isContextClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)

        if isContextClick {
            closePanel()
            showContextMenu(from: sender)
        } else {
            togglePanel()
        }
    }

    func togglePanel() {
        if isPanelVisible {
            closePanel()
        } else {
            openPanel()
        }
    }

    func openPanel() {
        guard statusItem.isVisible, let button = statusItem.button else { return }
        let panel = ensurePanel()

        permissions.refresh()
        panelOpenDate = Date()
        panelAnimationToken &+= 1
        let token = panelAnimationToken

        let size = currentPreferredSize()
        let targetFrame = anchoredFrame(for: size, relativeTo: button)
        var startFrame = targetFrame
        startFrame.origin.y += 6

        // Keep panel shortcuts active without initially focusing the search button.
        panelHost.show(
            frame: startFrame,
            resetFirstResponder: true,
            beforeOrderFront: { $0.alphaValue = 0 }
        )
        button.highlight(true)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor [weak self, weak panel] in
                guard let self, let panel, self.panelAnimationToken == token, panel.isVisible else { return }
                panel.alphaValue = 1
            }
        })

        installDismissMonitors()
    }

    func closePanel() {
        panelAnimationToken &+= 1
        statusItem.button?.highlight(false)
        interaction.resetTransientOnClose()
        panelHost.close { panel in
            panel.alphaValue = 1
        }
    }

    package func shutdown() {
        closePanel()
        lightBar.update(nil)
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: - Panel Construction & Geometry

    @discardableResult
    private func ensurePanel() -> NonActivatingFloatingPanel {
        if let existing = panelHost.panel {
            return existing
        }

        let rootView = MenuBarPopoverView(
            store: store,
            visibility: panelHost.visibility,
            permissions: permissions,
            interaction: interaction,
            updater: updater,
            onOpenDashboard: { [weak self] in
                self?.closePanel()
                self?.actions.openDashboard()
            },
            onOpenQuickSwitcher: { [weak self] in
                self?.closePanel()
                self?.actions.openQuickSwitcher()
            },
            onInspectSession: { [weak self] session in
                self?.closePanel()
                self?.actions.inspectSession(session)
            },
            onPrepareCommand: { [weak self] session, prompt in
                self?.closePanel()
                self?.actions.prepareCommand(session, prompt)
            },
            onOpenSettings: { [weak self] pane in
                self?.closePanel()
                self?.actions.openSettings(pane)
            },
            onOpenUpdates: { [weak self] triggerCheck in
                self?.closePanel()
                self?.actions.openUpdates(triggerCheck)
            },
            onOpenLighting: { [weak self] in
                self?.closePanel()
                self?.actions.openLighting()
            },
            onDismissIfUnpinned: { [weak self] in
                guard let self, !self.isPinned else { return }
                self.closePanel()
            },
            onQuit: { [weak self] in
                self?.closePanel()
                self?.actions.quit()
            }
        )

        let controller = TopAnchoredHostingController(rootView: rootView)
        controller.onLayoutSizeChange = { [weak self] newSize in
            self?.repositionPanelForSize(newSize)
        }
        let initialSize = controller.view.fittingSize
        let resolvedSize = NSSize(
            width: max(376, initialSize.width),
            height: max(220, min(680, initialSize.height))
        )

        return panelHost.ensurePanel(initialRect: NSRect(origin: .zero, size: resolvedSize)) {
            controller
        }
    }

    private func currentPreferredSize() -> NSSize {
        guard let hostingController = panelHost.contentViewController else {
            return NSSize(width: 376, height: 460)
        }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.view.fittingSize
        return NSSize(
            width: 376,
            height: max(220, min(680, fitting.height))
        )
    }

    private func repositionPanelForSize(_ size: NSSize) {
        guard statusItem.isVisible, let panel = panelHost.panel, panel.isVisible, let button = statusItem.button else { return }
        let clamped = NSSize(width: 376, height: max(220, min(680, size.height)))
        let target = anchoredFrame(for: clamped, relativeTo: button)
        if abs(panel.frame.height - target.height) > 0.5 || abs(panel.frame.origin.y - target.origin.y) > 0.5 {
            panel.setFrame(target, display: true, animate: false)
        }
    }

    private func anchoredFrame(for size: NSSize, relativeTo button: NSStatusBarButton) -> NSRect {
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = button.window?.convertToScreen(buttonRectInWindow) ?? .zero

        guard let screen = button.window?.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            return NSRect(origin: .zero, size: size)
        }

        let visible = screen.visibleFrame
        let full = screen.frame
        let margin: CGFloat = 10

        var originX = buttonRectOnScreen.midX - size.width * 0.5
        originX = max(full.minX + margin, min(full.maxX - size.width - margin, originX))

        // Anchor tightly beneath the menu bar regardless of standard vs notched MacBook display height.
        let topAnchor = min(visible.maxY, buttonRectOnScreen.minY > 0 ? buttonRectOnScreen.minY : visible.maxY)
        var originY = topAnchor - size.height - 6
        originY = max(visible.minY + margin, originY)

        return NSRect(x: originX.rounded(), y: originY.rounded(), width: size.width, height: size.height)
    }

    // MARK: - Dismiss Monitors

    private func installDismissMonitors() {
        panelHost.dismissMonitors.install(
            globalMask: DismissMonitorToken.defaultMouseMask,
            onGlobalEvent: { [weak self] in
                guard let self, self.isPanelVisible, !self.isPinned else { return }
                if self.panelHost.isPointOutsidePanel(
                    NSEvent.mouseLocation,
                    exemptRects: self.statusButtonExemptRects()
                ) {
                    self.closePanel()
                }
            },
            localMask: [.keyDown, .leftMouseDown, .rightMouseDown],
            onLocalEvent: { [weak self] event in
                guard let self, self.isPanelVisible else { return event }
                if event.type == .keyDown {
                    // Never hijack keystrokes destined for Dashboard or Settings when the popover is pinned.
                    guard let panel = self.panelHost.panel, event.window === panel else { return event }
                    let isEditingText = (panel.firstResponder is NSTextView)
                    let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                    // Escape: layered dismissal (drawer -> filter -> popover)
                    if event.keyCode == 53 {
                        if isEditingText {
                            panel.makeFirstResponder(nil)
                        }
                        if !self.interaction.handleEscape() {
                            self.closePanel()
                        }
                        return nil
                    }

                    // Command shortcuts always work (even while editing)
                    if mods.contains(.command) {
                        switch event.charactersIgnoringModifiers?.lowercased() {
                        case ",":
                            self.closePanel()
                            self.actions.openSettings(.general)
                            return nil
                        case "r":
                            self.store.input(.refresh)
                            return nil
                        case "o":
                            self.closePanel()
                            self.actions.openDashboard()
                            return nil
                        case "q":
                            self.closePanel()
                            self.actions.quit()
                            return nil
                        case "p":
                            self.interaction.isPinned.toggle()
                            return nil
                        case "k":
                            if let target = self.interaction.focusedSession(in: self.store),
                               self.store.canSendHostAction(to: target) {
                                self.interaction.toggleQuickCommands(for: target.id)
                                return nil
                            }
                        default:
                            if event.keyCode == 36 || event.keyCode == 76 { // Cmd+Return
                                if isEditingText,
                                   let sessionID = self.interaction.quickCommandSessionID,
                                   let session = self.interaction.snapshot.sessions.first(where: { $0.id == sessionID }) {
                                    let prompt = self.interaction.quickPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !prompt.isEmpty {
                                        self.closePanel()
                                        self.actions.prepareCommand(session, prompt)
                                        return nil
                                    }
                                } else if let target = self.interaction.focusedSession(in: self.store) {
                                    self.closePanel()
                                    self.actions.inspectSession(target)
                                    return nil
                                }
                            }
                        }
                    }

                    // Navigation shortcuts only when NOT actively typing in the quick-prompt field
                    if !isEditingText && !mods.contains(.command) && !mods.contains(.option) {
                        switch event.keyCode {
                        case 125: // Down Arrow
                            self.interaction.moveFocus(by: 1, store: self.store)
                            return nil
                        case 126: // Up Arrow
                            self.interaction.moveFocus(by: -1, store: self.store)
                            return nil
                        case 36, 76: // Return / Enter
                            if let target = self.interaction.focusedSession(in: self.store) {
                                self.store.openSession(target)
                                if !self.isPinned { self.closePanel() }
                                return nil
                            }
                        case 48: // Tab cycles filter pills
                            self.interaction.filter = self.interaction.filter.next
                            self.interaction.quickCommandSessionID = nil
                            return nil
                        case 49: // Space toggles quick commands on focused T3 session
                            if let target = self.interaction.focusedSession(in: self.store),
                               self.store.canSendHostAction(to: target) {
                                self.interaction.toggleQuickCommands(for: target.id)
                                return nil
                            }
                        default:
                            if mods.contains(.control), let ch = event.charactersIgnoringModifiers?.lowercased() {
                                if ch == "n" {
                                    self.interaction.moveFocus(by: 1, store: self.store)
                                    return nil
                                } else if ch == "p" {
                                    self.interaction.moveFocus(by: -1, store: self.store)
                                    return nil
                                }
                            }
                        }
                    }
                } else if !self.isPinned {
                    if Date().timeIntervalSince(self.panelOpenDate) > 0.12,
                       self.panelHost.isPointOutsidePanel(
                           NSEvent.mouseLocation,
                           exemptRects: self.statusButtonExemptRects()
                       ) {
                        self.closePanel()
                    }
                }
                return event
            },
            onOtherApplicationActivated: { [weak self] in
                guard let self, self.isPanelVisible, !self.isPinned else { return }
                self.closePanel()
            }
        )
    }

    private func statusButtonExemptRects() -> [NSRect] {
        guard let button = statusItem.button, let window = button.window else { return [] }
        return [window.convertToScreen(button.convert(button.bounds, to: nil))]
    }

    // MARK: - Right-Click Native Context Menu

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "控制台", action: #selector(contextOpenDashboard), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let quickSwitchItem = NSMenuItem(title: "搜索会话…", action: #selector(contextOpenQuickSwitcher), keyEquivalent: "")
        quickSwitchItem.target = self
        menu.addItem(quickSwitchItem)

        let refreshItem = NSMenuItem(title: "刷新工作区目录", action: #selector(contextRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let pinItem = NSMenuItem(title: interaction.isPinned ? "取消置顶浮窗" : "置顶浮窗", action: #selector(contextTogglePin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        let appearanceRoot = NSMenuItem(title: "外观主题", action: nil, keyEquivalent: "")
        let appearanceSub = NSMenu()
        let currentRaw = UserDefaults.standard.string(forKey: DeckAppearance.storageKey) ?? DeckAppearance.system.rawValue
        for mode in DeckAppearance.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(contextSelectAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode.rawValue == currentRaw) ? .on : .off
            appearanceSub.addItem(item)
        }
        appearanceRoot.submenu = appearanceSub
        menu.addItem(appearanceRoot)

        if !store.preferences.profiles.isEmpty {
            menu.addItem(.separator())
            let profilesRoot = NSMenuItem(title: "切换方案", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for profile in store.preferences.profiles {
                let item = NSMenuItem(title: profile.name, action: #selector(contextApplyProfile(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = profile.id
                sub.addItem(item)
            }
            profilesRoot.submenu = sub
            menu.addItem(profilesRoot)
        }

        menu.addItem(.separator())

        let updateTitle: String
        if let available = updater.availableUpdate {
            updateTitle = "发现新版本 \(available.tagName)…"
        } else {
            updateTitle = "检查更新…"
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(contextCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(contextOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 AgentDeck", action: #selector(contextQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func contextOpenDashboard() { actions.openDashboard() }
    @objc private func contextOpenQuickSwitcher() { actions.openQuickSwitcher() }
    @objc private func contextRefresh() { store.input(.refresh) }
    @objc private func contextTogglePin() {
        interaction.isPinned.toggle()
        if interaction.isPinned && !isPanelVisible { openPanel() }
    }
    @objc private func contextSelectAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        UserDefaults.standard.set(raw, forKey: DeckAppearance.storageKey)
    }
    @objc private func contextCheckForUpdates() { actions.openUpdates(true) }
    @objc private func contextOpenSettings() { actions.openSettings(.general) }
    @objc private func contextQuit() { actions.quit() }
    @objc private func contextApplyProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        _ = store.edit(.applyProfile(id))
    }
}
