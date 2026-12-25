import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import Combine
import SwiftUI

// MARK: - Lightweight Floating Confirmation Panel for Background Global Hotkey Host Actions

@MainActor
public final class CommandConfirmationPanelController: NSObject {
    private let store: DeckStore
    private let panelHost: FloatingPanelHost<NSHostingController<AnyView>>
    nonisolated(unsafe) private var intentCancellable: AnyCancellable?
    private var activeIntent: ActionIntent?
    private(set) var intentSignalCount: Int = 0

    var onVisibilityChanged: ((Bool) -> Void)? {
        get { panelHost.onVisibilityChanged }
        set { panelHost.onVisibilityChanged = newValue }
    }

    var visibility: DeckWindowVisibility {
        panelHost.visibility
    }

    var hasActiveStoreSubscription: Bool {
        intentCancellable != nil
    }

    var hasActiveDismissMonitors: Bool {
        panelHost.dismissMonitors.isActive
    }

    public convenience init(store: DeckStore) {
        self.init(store: store, monitorBackend: LiveDismissMonitorBackend.shared)
    }

    init(
        store: DeckStore,
        monitorBackend: any DismissMonitorBackend,
        currentProcessIdentifier: @escaping @Sendable () -> pid_t = { ProcessInfo.processInfo.processIdentifier }
    ) {
        self.store = store
        self.panelHost = FloatingPanelHost(
            configuration: .spotlightUtility,
            monitorBackend: monitorBackend,
            currentProcessIdentifier: currentProcessIdentifier
        )
        super.init()
    }

    deinit {
        intentCancellable?.cancel()
    }

    public var isVisible: Bool {
        panelHost.isVisible
    }

    public func present(intent: ActionIntent) {
        let panel = ensurePanel()
        activeIntent = intent

        let sheet = CommandConfirmationPanelView(
            intent: intent,
            visibility: panelHost.visibility,
            onCancel: { [weak self] in
                self?.cancelPending()
            },
            onConfirm: { [weak self] in
                self?.confirmAndSend()
            }
        )

        panelHost.contentViewController?.rootView = AnyView(sheet)
        panelHost.contentViewController?.view.layoutSubtreeIfNeeded()
        let fitting = panelHost.contentViewController?.view.fittingSize ?? NSSize(width: 500, height: 360)
        let size = NSSize(width: max(500, fitting.width), height: max(300, fitting.height))

        let frame: NSRect
        if let screen = FloatingPanelHost<NSHostingController<AnyView>>.activeScreen() {
            let vis = screen.visibleFrame
            frame = NSRect(
                x: (vis.midX - size.width * 0.5).rounded(),
                y: (vis.midY - size.height * 0.5 + 36).rounded(),
                width: size.width,
                height: size.height
            )
        } else {
            frame = NSRect(origin: panel.frame.origin, size: size)
        }

        panelHost.show(frame: frame)
        installMonitors()
    }

    public func cancelPending() {
        activeIntent = nil
        store.cancelIntent()
        close()
    }

    public func confirmAndSend() {
        guard let target = store.intent ?? activeIntent else {
            close()
            return
        }
        activeIntent = nil
        store.confirm(target)
        close()
    }

    @discardableResult
    public func handleKeyEquivalent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let cleanMods = modifiers.intersection(.deviceIndependentFlagsMask)
        if keyCode == 53 { // Escape
            cancelPending()
            return true
        }
        if (keyCode == 36 || keyCode == 76) && cleanMods.contains(.command) { // ⌘↩ / ⌘KeypadEnter
            confirmAndSend()
            return true
        }
        return false
    }

    @discardableResult
    public func handleOutsideClick(atScreenPoint point: NSPoint, panelFrame: NSRect? = nil) -> Bool {
        guard panelHost.isPointOutsidePanel(point, panelFrame: panelFrame) else {
            return false
        }
        cancelPending()
        return true
    }

    public func close() {
        removeMonitors()
        activeIntent = nil
        panelHost.close()
    }

    @discardableResult
    private func ensurePanel() -> NonActivatingFloatingPanel {
        panelHost.ensurePanel(initialRect: NSRect(x: 0, y: 0, width: 500, height: 360)) {
            NSHostingController(rootView: AnyView(EmptyView()))
        }
    }

    private func installMonitors() {
        removeMonitors()

        // Observe only `commandGateSlice.$intent` while the confirmation sheet is open so
        // unrelated monitor snapshot ticks never wake this controller.
        intentCancellable = store.commandGateSlice.$intent
            .dropFirst()
            .sink { [weak self] nextIntent in
                guard let self else { return }
                self.intentSignalCount += 1
                guard nextIntent == nil, self.isVisible || self.panelHost.visibility.isVisible else { return }
                self.close()
            }

        panelHost.dismissMonitors.install(
            globalMask: DismissMonitorToken.defaultMouseMask,
            onGlobalEvent: { [weak self] in
                guard let self, self.isVisible || self.panelHost.visibility.isVisible else { return }
                _ = self.handleOutsideClick(atScreenPoint: NSEvent.mouseLocation)
            },
            localMask: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
            onLocalEvent: { [weak self] event in
                guard let self, self.isVisible, let panel = self.panelHost.panel else {
                    return event
                }
                if event.type == .keyDown {
                    if event.window === panel,
                       self.handleKeyEquivalent(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                        return nil
                    }
                    return event
                }
                if event.window !== panel {
                    _ = self.handleOutsideClick(atScreenPoint: NSEvent.mouseLocation)
                }
                return event
            },
            onOtherApplicationActivated: { [weak self] in
                guard let self, self.isVisible || self.panelHost.visibility.isVisible else { return }
                self.cancelPending()
            }
        )
    }

    private func removeMonitors() {
        intentCancellable?.cancel()
        intentCancellable = nil
        panelHost.dismissMonitors.invalidate()
    }
}

private struct CommandConfirmationPanelView: View {
    let intent: ActionIntent
    @ObservedObject var visibility: DeckWindowVisibility
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @AppStorage(DeckAppearance.storageKey) private var appearanceRaw = DeckAppearance.system.rawValue

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        ConfirmationSheet(
            intent: intent,
            onCancel: onCancel,
            onConfirm: onConfirm
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
    }
}

// MARK: - High-Trust Confirmation Sheet

struct ConfirmationSheet: View {
    @Environment(\.colorScheme) private var scheme
    let intent: ActionIntent
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var isNewSession: Bool {
        if case .new = intent.target { return true }
        return false
    }

    private var targetProjectName: String {
        switch intent.target {
        case .existing(_, let title, let project): return project.workspaceName ?? title
        case .new(let project): return project.name
        }
    }

    private var targetSessionTitle: String? {
        switch intent.target {
        case .existing(_, let title, _): return title
        case .new: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DeckPalette.surfaceRecessed)
                    Image(systemName: isNewSession ? "plus.bubble" : "paperplane")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                }
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 0.8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(isNewSession ? "在 T3 中新建会话" : "向 T3 发送指令")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    Text("切换会话不会改变发送目标")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                }
                Spacer()
            }

            // Target Summary Card
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.accent)
                Text(targetProjectName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DeckPalette.textPrimary)
                if let title = targetSessionTitle, title != targetProjectName {
                    Text("/")
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DeckPalette.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(DeckPalette.surfaceRecessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DeckPalette.border, lineWidth: 1))

            // Prompt Preview
            VStack(alignment: .leading, spacing: 6) {
                Text("指令内容")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckPalette.textSecondary)
                ScrollView {
                    Text(intent.prompt)
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(minHeight: 110, maxHeight: 230)
                .background(DeckPalette.inputWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DeckPalette.borderStrong, lineWidth: 1))
            }

            // Safety note
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 12))
                    .foregroundStyle(DeckPalette.textSecondary)
                    .padding(.top, 1)
                Text("T3 会按工作区权限和会话设置执行。运行中的会话将在下一轮处理指令。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeckPalette.textSecondary)
            }

            StudioDivider()

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button {
                    onConfirm()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isNewSession ? "plus.circle.fill" : "paperplane.fill")
                            .font(.system(size: 12))
                        Text(isNewSession ? "确认新建" : "确认发送")
                        Text("⌘↩")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .opacity(0.75)
                    }
                }
                .buttonStyle(DeckProminentButtonStyle(tint: DeckPalette.accent))
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 500)
        .background(DeckPalette.surface)
    }
}
