import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import Foundation

// MARK: - Floating Panel Configuration & Shared Non-Activating NSPanel

public struct FloatingPanelConfiguration: Equatable, Sendable {
    public var level: NSWindow.Level
    public var collectionBehavior: NSWindow.CollectionBehavior
    public var animationBehavior: NSWindow.AnimationBehavior
    public var hasShadow: Bool
    public var isMovableByWindowBackground: Bool
    public var hidesOnDeactivate: Bool

    public init(
        level: NSWindow.Level = .floating,
        collectionBehavior: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ],
        animationBehavior: NSWindow.AnimationBehavior = .utilityWindow,
        hasShadow: Bool = true,
        isMovableByWindowBackground: Bool = false,
        hidesOnDeactivate: Bool = false
    ) {
        self.level = level
        self.collectionBehavior = collectionBehavior
        self.animationBehavior = animationBehavior
        self.hasShadow = hasShadow
        self.isMovableByWindowBackground = isMovableByWindowBackground
        self.hidesOnDeactivate = hidesOnDeactivate
    }

    public static let menuBarPopover = FloatingPanelConfiguration(
        level: .popUpMenu,
        collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient],
        animationBehavior: .none
    )

    public static let spotlightUtility = FloatingPanelConfiguration(
        level: .floating,
        collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle],
        animationBehavior: .utilityWindow
    )
}

/// Shared borderless non-activating floating `NSPanel` for MenuBarPopover, QuickSwitcher,
/// and CommandConfirmation panels. Accepts key events (`canBecomeKey == true`) without
/// stealing active-application focus (`canBecomeMain == false`).
public final class NonActivatingFloatingPanel: NSPanel {
    public let configuration: FloatingPanelConfiguration

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init(
        contentRect: NSRect,
        configuration: FloatingPanelConfiguration = .spotlightUtility
    ) {
        self.configuration = configuration
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        isReleasedWhenClosed = false
        level = configuration.level
        collectionBehavior = configuration.collectionBehavior
        isOpaque = false
        backgroundColor = .clear
        hasShadow = configuration.hasShadow
        hidesOnDeactivate = configuration.hidesOnDeactivate
        isMovableByWindowBackground = configuration.isMovableByWindowBackground
        animationBehavior = configuration.animationBehavior
    }
}

// MARK: - Dismiss Monitor Backend & RAII Token

/// Abstraction over AppKit global/local `NSEvent` monitors and `NSWorkspace` activation
/// notifications so `DismissMonitorToken` lifecycle and teardown are deterministically testable.
public protocol DismissMonitorBackend: AnyObject {
    func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any?

    @MainActor
    func addLocalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> Any?

    func removeEventMonitor(_ monitor: Any)

    func addWorkspaceActivationObserver(
        handler: @escaping @Sendable (_ activatedProcessIdentifier: pid_t?) -> Void
    ) -> NSObjectProtocol

    func removeWorkspaceObserver(_ observer: NSObjectProtocol)
}

public final class LiveDismissMonitorBackend: DismissMonitorBackend, @unchecked Sendable {
    public static let shared = LiveDismissMonitorBackend()

    private init() {}

    public func addGlobalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping (NSEvent) -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
    }

    @MainActor
    public func addLocalMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
    }

    public func removeEventMonitor(_ monitor: Any) {
        NSEvent.removeMonitor(monitor)
    }

    public func addWorkspaceActivationObserver(
        handler: @escaping @Sendable (_ activatedProcessIdentifier: pid_t?) -> Void
    ) -> NSObjectProtocol {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            handler(app?.processIdentifier)
        }
    }

    public func removeWorkspaceObserver(_ observer: NSObjectProtocol) {
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
}

/// Manages global outside-click `NSEvent` monitoring, local key/click `NSEvent` monitoring,
/// and `NSWorkspace.didActivateApplicationNotification` observation with guaranteed `deinit` cleanup.
@MainActor
public final class DismissMonitorToken {
    public static let defaultMouseMask: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown
    ]

    nonisolated(unsafe) private let backend: any DismissMonitorBackend
    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var workspaceObserver: NSObjectProtocol?
    private let currentProcessIdentifier: @Sendable () -> pid_t
    private var generation: UInt64 = 0

    public init(
        backend: any DismissMonitorBackend = LiveDismissMonitorBackend.shared,
        currentProcessIdentifier: @escaping @Sendable () -> pid_t = { ProcessInfo.processInfo.processIdentifier }
    ) {
        self.backend = backend
        self.currentProcessIdentifier = currentProcessIdentifier
    }

    deinit {
        if let globalMonitor {
            backend.removeEventMonitor(globalMonitor)
        }
        if let localMonitor {
            backend.removeEventMonitor(localMonitor)
        }
        if let workspaceObserver {
            backend.removeWorkspaceObserver(workspaceObserver)
        }
    }

    public var isActive: Bool {
        globalMonitor != nil || localMonitor != nil || workspaceObserver != nil
    }

    public var hasGlobalMonitor: Bool { globalMonitor != nil }
    public var hasLocalMonitor: Bool { localMonitor != nil }
    public var hasWorkspaceObserver: Bool { workspaceObserver != nil }

    public func install(
        globalMask: NSEvent.EventTypeMask = DismissMonitorToken.defaultMouseMask,
        onGlobalEvent: (@MainActor @Sendable () -> Void)? = nil,
        localMask: NSEvent.EventTypeMask = [],
        onLocalEvent: (@MainActor (NSEvent) -> NSEvent?)? = nil,
        onOtherApplicationActivated: (@MainActor @Sendable () -> Void)? = nil
    ) {
        invalidate()
        let expectedGeneration = generation

        if let onGlobalEvent, !globalMask.isEmpty {
            globalMonitor = backend.addGlobalMonitor(matching: globalMask) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == expectedGeneration else { return }
                    onGlobalEvent()
                }
            }
        }

        if let onLocalEvent, !localMask.isEmpty {
            localMonitor = backend.addLocalMonitor(matching: localMask) { [weak self] event in
                guard let self, self.generation == expectedGeneration else { return event }
                return onLocalEvent(event)
            }
        }

        if let onOtherApplicationActivated {
            let pidProvider = currentProcessIdentifier
            workspaceObserver = backend.addWorkspaceActivationObserver { [weak self] activatedPID in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == expectedGeneration else { return }
                    if activatedPID != pidProvider() {
                        onOtherApplicationActivated()
                    }
                }
            }
        }
    }

    public func invalidate() {
        generation &+= 1
        if let globalMonitor {
            backend.removeEventMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            backend.removeEventMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let workspaceObserver {
            backend.removeWorkspaceObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }
}

// MARK: - Shared Floating Panel Host

/// Coordinates a `NonActivatingFloatingPanel`, its hosting view controller, `DeckWindowVisibility`,
/// and `DismissMonitorToken` across all floating panel surfaces.
@MainActor
final class FloatingPanelHost<ContentController: NSViewController> {
    let configuration: FloatingPanelConfiguration
    let visibility: DeckWindowVisibility
    let dismissMonitors: DismissMonitorToken
    private(set) var panel: NonActivatingFloatingPanel?
    private(set) var contentViewController: ContentController?
    var onVisibilityChanged: ((Bool) -> Void)?

    init(
        configuration: FloatingPanelConfiguration = .spotlightUtility,
        visibility: DeckWindowVisibility = DeckWindowVisibility(isVisible: false),
        monitorBackend: any DismissMonitorBackend = LiveDismissMonitorBackend.shared,
        currentProcessIdentifier: @escaping @Sendable () -> pid_t = { ProcessInfo.processInfo.processIdentifier }
    ) {
        self.configuration = configuration
        self.visibility = visibility
        self.dismissMonitors = DismissMonitorToken(
            backend: monitorBackend,
            currentProcessIdentifier: currentProcessIdentifier
        )
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    @discardableResult
    func ensurePanel(
        initialRect: NSRect,
        makeContentController: () -> ContentController
    ) -> NonActivatingFloatingPanel {
        if let panel {
            return panel
        }
        let controller = makeContentController()
        let created = NonActivatingFloatingPanel(contentRect: initialRect, configuration: configuration)
        created.contentViewController = controller
        self.contentViewController = controller
        self.panel = created
        return created
    }

    /// Shows the panel without calling `NSApp.activate` so the underlying Host app remains active.
    func show(
        frame: NSRect,
        resetFirstResponder: Bool = false,
        beforeOrderFront: ((NonActivatingFloatingPanel) -> Void)? = nil
    ) {
        guard let panel else { return }
        let wasVisible = visibility.isVisible
        visibility.update(true)
        if !wasVisible {
            onVisibilityChanged?(true)
        }
        panel.setFrame(frame, display: true)
        beforeOrderFront?(panel)
        panel.orderFrontRegardless()
        panel.makeKey()
        if resetFirstResponder {
            panel.makeFirstResponder(nil)
        }
    }

    func close(afterOrderOut: ((NonActivatingFloatingPanel) -> Void)? = nil) {
        dismissMonitors.invalidate()
        let wasTrackedVisible = visibility.isVisible
        visibility.update(false)
        guard let panel else {
            if wasTrackedVisible {
                onVisibilityChanged?(false)
            }
            return
        }
        let panelWasVisible = panel.isVisible
        if panelWasVisible {
            panel.orderOut(nil)
            afterOrderOut?(panel)
        }
        if panelWasVisible || wasTrackedVisible {
            onVisibilityChanged?(false)
        }
    }

    func isPointOutsidePanel(
        _ screenPoint: NSPoint,
        panelFrame overrideFrame: NSRect? = nil,
        exemptRects: [NSRect] = []
    ) -> Bool {
        guard let frame = overrideFrame ?? panel?.frame else {
            return false
        }
        if frame.contains(screenPoint) {
            return false
        }
        for rect in exemptRects where rect.contains(screenPoint) {
            return false
        }
        return true
    }

    static func activeScreen(forMouseLocation mouse: NSPoint = NSEvent.mouseLocation) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
