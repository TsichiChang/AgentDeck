import AppKit
import Combine
import Foundation
import SwiftUI

/// Pure, testable presentation & keyboard-navigation model for the Quick Switcher floating panel.
@MainActor
public final class QuickSwitcherModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "quick-switcher"

    public enum Scope: String, CaseIterable, Identifiable, Sendable {
        case all
        case unboundOnly

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "全部"
            case .unboundOnly: "未设快捷入口"
            }
        }
    }

    public struct Item: Equatable, Identifiable, Sendable {
        public let projected: DeckSurfaceSessionItem
        public var session: DeckSession { projected.session }
        public var id: String { projected.id }
        public let matchingAnchors: [DeckAnchor]
        public var isUnboundFromAnchors: Bool { matchingAnchors.isEmpty }
        public let matchScore: Int
    }

    public enum SubmitOutcome: Equatable, Sendable {
        case jumpedAndShouldDismiss(DeckSession, HostJumpOutcome)
        case statusOnlyHint(String)
        case noSelection
    }

    public enum EscapeAction: Equatable, Sendable {
        case shouldDismiss
    }

    // DeckStore holds only weak DisplaySurface references and our Combine sink captures [weak self],
    // so a strong reference here avoids retain cycles while eliminating unowned teardown traps.
    public let store: DeckStore
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public var query: String = "" {
        didSet {
            statusHint = nil
            rebuildResults()
        }
    }
    @Published public var scope: Scope = .all {
        didSet {
            statusHint = nil
            rebuildResults()
        }
    }
    @Published public var prioritizeUnbound: Bool = true {
        didSet { rebuildResults() }
    }
    @Published public private(set) var results: [Item] = []
    @Published public private(set) var selectedSessionID: String?
    @Published public private(set) var statusHint: String?
    @Published public private(set) var focusTrigger: Int = 0

    private var preferencesCancellable: AnyCancellable?

    public init(store: DeckStore) {
        self.store = store
        self.snapshot = store.surfaceSnapshot
        store.registerSurface(self)
        rebuildResults()

        preferencesCancellable = store.$preferences
            .map(\.anchors)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.rebuildResults()
            }
    }

    public func render(snapshot: DeckSurfaceSnapshot) {
        self.snapshot = snapshot
        rebuildResults()
    }

    public var selectedItem: Item? {
        guard !results.isEmpty else { return nil }
        if let id = selectedSessionID, let match = results.first(where: { $0.id == id }) {
            return match
        }
        return results.first
    }

    public func resetForPresentation(defaultScope: Scope? = nil) {
        statusHint = nil
        if let defaultScope {
            scope = defaultScope
        }
        if query != "" {
            query = ""
        } else {
            rebuildResults()
        }
        selectedSessionID = results.first?.id
        focusTrigger &+= 1
    }

    public func toggleScope() {
        scope = (scope == .all) ? .unboundOnly : .all
    }

    public func select(sessionID: String) {
        guard results.contains(where: { $0.id == sessionID }) else { return }
        statusHint = nil
        selectedSessionID = sessionID
    }

    public func moveSelection(by delta: Int) {
        guard !results.isEmpty else {
            selectedSessionID = nil
            return
        }
        statusHint = nil
        guard let current = selectedSessionID,
              let currentIndex = results.firstIndex(where: { $0.id == current }) else {
            selectedSessionID = delta >= 0 ? results.first?.id : results.last?.id
            return
        }
        let count = results.count
        let nextIndex = ((currentIndex + delta) % count + count) % count
        selectedSessionID = results[nextIndex].id
    }

    @discardableResult
    public func submitSelection() async -> SubmitOutcome {
        guard let target = selectedItem?.session else {
            return .noSelection
        }
        guard target.host.supportsJump else {
            let hint = "\(target.host.displayName)：\(DeckHost.statusOnlyHint)"
            statusHint = hint
            return .statusOnlyHint(hint)
        }
        statusHint = nil
        let outcome = await store.jumpSilently(to: target)
        return .jumpedAndShouldDismiss(target, outcome)
    }

    public func handleEscape() -> EscapeAction {
        statusHint = nil
        return .shouldDismiss
    }

    // MARK: - Search & Ranking

    private func rebuildResults() {
        let anchors = store.preferences.anchors
        let matcher = DeckAnchorMatcher()
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        var matchedItems: [Item] = []
        matchedItems.reserveCapacity(snapshot.sessions.count)

        for projected in snapshot.projectedItems {
            let session = projected.session
            let matchingAnchors = anchors.isEmpty ? [] : anchors.filter { matcher.matches($0, session) }
            if scope == .unboundOnly && !matchingAnchors.isEmpty {
                continue
            }

            let score: Int
            if tokens.isEmpty {
                score = 0
            } else if let computed = Self.scoreMatch(
                tokens: tokens,
                projected: projected,
                anchors: matchingAnchors
            ) {
                score = computed
            } else {
                continue
            }

            matchedItems.append(
                Item(
                    projected: projected,
                    matchingAnchors: matchingAnchors,
                    matchScore: score
                )
            )
        }

        matchedItems.sort { lhs, rhs in
            if !tokens.isEmpty && lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            let lTier = DeckStore.anchorUrgencyTier(for: lhs.session)
            let rTier = DeckStore.anchorUrgencyTier(for: rhs.session)
            if lTier != rTier {
                return lTier < rTier
            }
            if prioritizeUnbound && lhs.isUnboundFromAnchors != rhs.isUnboundFromAnchors {
                return lhs.isUnboundFromAnchors && !rhs.isUnboundFromAnchors
            }
            if lhs.session.host.supportsJump != rhs.session.host.supportsJump {
                return lhs.session.host.supportsJump && !rhs.session.host.supportsJump
            }
            let cmp = DeckSession.compareUpdatedAtDescending(lhs.session, rhs.session)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        results = matchedItems
        if let current = selectedSessionID,
           results.contains(where: { $0.id == current }) {
            // Preserve current selection
        } else {
            selectedSessionID = results.first?.id
        }
    }

    private static func scoreMatch(
        tokens: [String],
        projected: DeckSurfaceSessionItem,
        anchors: [DeckAnchor]
    ) -> Int? {
        let session = projected.session
        let fields: [(text: String, weight: Int)] = [
            (session.title.lowercased(), 120),
            ((session.branchLabel ?? "").lowercased(), 90),
            (projected.workspaceName.lowercased(), 105),
            (anchors.map { $0.label.lowercased() }.joined(separator: " "), 95),
            (session.harness.displayName.lowercased() + " " + session.harness.shortLabel.lowercased() + " " + session.harness.rawValue.lowercased(), 85),
            (session.host.displayName.lowercased() + " " + session.host.shortLabel.lowercased() + " " + session.host.kind.rawValue.lowercased(), 85),
            (session.state.title.lowercased() + " " + session.state.rawValue.lowercased(), 75),
            ((projected.blockingSummary ?? session.summary ?? "").lowercased(), 70),
            (projected.workspacePath.lowercased(), 60)
        ]

        var totalScore = 0
        for token in tokens {
            var bestForToken: Int?
            for (fieldText, weight) in fields where !fieldText.isEmpty {
                if fieldText == token {
                    bestForToken = max(bestForToken ?? 0, weight + 60)
                } else if fieldText.hasPrefix(token) {
                    bestForToken = max(bestForToken ?? 0, weight + 40)
                } else if fieldText.contains(token) {
                    bestForToken = max(bestForToken ?? 0, weight + 20)
                } else if let fuzzyBonus = subsequenceScore(needle: token, haystack: fieldText) {
                    bestForToken = max(bestForToken ?? 0, max(10, weight / 2 + fuzzyBonus))
                }
            }
            guard let matchedScore = bestForToken else {
                return nil
            }
            totalScore += matchedScore
        }
        return totalScore
    }

    private static func subsequenceScore(needle: String, haystack: String) -> Int? {
        guard needle.count >= 2 else { return nil }
        var hIndex = haystack.startIndex
        var consecutive = 0
        var bonus = 0
        for ch in needle {
            guard let found = haystack[hIndex...].firstIndex(of: ch) else {
                return nil
            }
            if found == hIndex {
                consecutive += 1
                bonus += consecutive * 3
            } else {
                consecutive = 0
            }
            hIndex = haystack.index(after: found)
        }
        return bonus
    }
}

// MARK: - Non-Activating Spotlight-Style Floating Panel Controller

@MainActor
final class QuickSwitcherPanelController: NSObject {
    let model: QuickSwitcherModel
    private let panelHost: FloatingPanelHost<NSHostingController<QuickSwitcherView>>

    var onVisibilityChanged: ((Bool) -> Void)? {
        get { panelHost.onVisibilityChanged }
        set { panelHost.onVisibilityChanged = newValue }
    }

    var visibility: DeckWindowVisibility {
        panelHost.visibility
    }

    init(
        store: DeckStore,
        monitorBackend: any DismissMonitorBackend = LiveDismissMonitorBackend.shared,
        currentProcessIdentifier: @escaping @Sendable () -> pid_t = { ProcessInfo.processInfo.processIdentifier }
    ) {
        self.model = QuickSwitcherModel(store: store)
        self.panelHost = FloatingPanelHost(
            configuration: .spotlightUtility,
            monitorBackend: monitorBackend,
            currentProcessIdentifier: currentProcessIdentifier
        )
        super.init()
    }

    var isVisible: Bool {
        panelHost.isVisible
    }

    func toggle() {
        if isVisible {
            close()
        } else {
            show()
        }
    }

    func show() {
        ensurePanel()
        model.resetForPresentation()

        let size = NSSize(width: 596, height: 428)
        // Show without calling NSApp.activate so the active Host app stays active underneath!
        panelHost.show(frame: centeredTopThirdFrame(size: size))
        installMonitors()
    }

    func close() {
        panelHost.close()
    }

    private func ensurePanel() {
        panelHost.ensurePanel(initialRect: NSRect(x: 0, y: 0, width: 596, height: 428)) {
            NSHostingController(rootView: makeView())
        }
    }

    private func makeView() -> QuickSwitcherView {
        QuickSwitcherView(
            model: model,
            visibility: panelHost.visibility,
            onActivateItem: { [weak self] item in
                self?.activateItem(item)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
    }

    private func activateItem(_ item: QuickSwitcherModel.Item) {
        model.select(sessionID: item.id)
        submitCurrentSelection()
    }

    private func submitCurrentSelection() {
        guard let selected = model.selectedItem else { return }
        if selected.session.host.supportsJump {
            // Dismiss immediately before triggering silent Host jump so focus lands cleanly on target Host
            close()
            Task { @MainActor [model] in
                _ = await model.submitSelection()
            }
        } else {
            Task { @MainActor [model] in
                _ = await model.submitSelection()
            }
        }
    }

    private func centeredTopThirdFrame(size: NSSize) -> NSRect {
        guard let screen = FloatingPanelHost<NSHostingController<QuickSwitcherView>>.activeScreen() else {
            return NSRect(origin: .zero, size: size)
        }
        let visible = screen.visibleFrame
        let x = visible.midX - size.width * 0.5
        let topAnchor = visible.minY + visible.height * 0.78
        let y = max(visible.minY + 24, min(visible.maxY - size.height - 24, topAnchor - size.height))
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private func installMonitors() {
        panelHost.dismissMonitors.install(
            globalMask: DismissMonitorToken.defaultMouseMask,
            onGlobalEvent: { [weak self] in
                guard let self, self.isVisible || self.panelHost.visibility.isVisible else { return }
                if self.panelHost.isPointOutsidePanel(NSEvent.mouseLocation) {
                    self.close()
                }
            },
            localMask: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
            onLocalEvent: { [weak self] event in
                guard let self, self.isVisible, let panel = self.panelHost.panel else {
                    return event
                }
                if event.type != .keyDown {
                    if event.window !== panel {
                        self.close()
                    }
                    return event
                }
                guard event.window === panel else {
                    return event
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                switch event.keyCode {
                case 53: // Escape
                    if self.model.handleEscape() == .shouldDismiss {
                        self.close()
                    }
                    return nil
                case 125: // Down Arrow
                    self.model.moveSelection(by: 1)
                    return nil
                case 126: // Up Arrow
                    self.model.moveSelection(by: -1)
                    return nil
                case 48: // Tab -> toggle All / Unbound scope
                    if !mods.contains(.command) && !mods.contains(.option) && !mods.contains(.control) {
                        self.model.toggleScope()
                        return nil
                    }
                case 36, 76: // Return / Keypad Enter
                    self.submitCurrentSelection()
                    return nil
                default:
                    if mods == [.control], let ch = event.charactersIgnoringModifiers?.lowercased() {
                        if ch == "n" {
                            self.model.moveSelection(by: 1)
                            return nil
                        } else if ch == "p" {
                            self.model.moveSelection(by: -1)
                            return nil
                        }
                    }
                }
                return event
            },
            onOtherApplicationActivated: { [weak self] in
                guard let self, self.isVisible || self.panelHost.visibility.isVisible else { return }
                self.close()
            }
        )
    }
}

// MARK: - Auto-Focusing AppKit Search TextField + Quick Switcher SwiftUI View

private struct AutoFocusingSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTrigger: Int

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoFocusingSearchField
        var lastFocusTrigger: Int = -1

        init(_ parent: AutoFocusingSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .medium)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                guard let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectedRange = NSRange(location: nsView.stringValue.utf16.count, length: 0)
                }
            }
        }
    }
}

struct QuickSwitcherView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var visibility: DeckWindowVisibility
    let onActivateItem: (QuickSwitcherModel.Item) -> Void
    let onClose: () -> Void
    @AppStorage("agentdeck.appearance") private var appearanceRaw = DeckAppearance.system.rawValue

    private var appearance: DeckAppearance {
        DeckAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                .frame(height: 1)

            if let hint = model.statusHint {
                HStack(spacing: 7) {
                    Image(systemName: "eye")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckPalette.signalAmber)
                    Text(hint)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DeckPalette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7.5)
                .background(DeckPalette.surfaceRecessed.opacity(0.75))
            }

            resultsList

            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                .frame(height: 1)
            footerHints
        }
        .frame(width: 596, height: 428)
        .background(
            ZStack {
                StudioVisualEffectView(material: .popover, blendingMode: .behindWindow, state: .active)
                (scheme == .dark
                    ? Color(red: 0.11, green: 0.11, blue: 0.125).opacity(0.82)
                    : Color(red: 0.968, green: 0.970, blue: 0.980).opacity(0.82))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.white.opacity(0.24), Color.white.opacity(0.07)]
                            : [Color.white.opacity(0.92), Color.black.opacity(0.11)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .environment(\.deckWindowVisible, visibility.isVisible)
        .preferredColorScheme(appearance.colorScheme)
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DeckPalette.accent)

            AutoFocusingSearchField(
                text: $model.query,
                placeholder: "搜索会话、工作区或应用…",
                focusTrigger: model.focusTrigger
            )
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)

            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(DeckPalette.textTertiary)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 2) {
                ForEach(QuickSwitcherModel.Scope.allCases) { itemScope in
                    let active = model.scope == itemScope
                    Button {
                        model.scope = itemScope
                    } label: {
                        Text(itemScope.title)
                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? DeckPalette.textPrimary : DeckPalette.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                active
                                    ? (scheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(
                scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.055),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var emptyResultsTitle: String {
        if !model.snapshot.sessions.isEmpty { return "没有匹配的会话" }
        if model.snapshot.hasMonitorError { return "会话同步失败" }
        return model.store.lastRefresh == nil ? "正在同步会话…" : "暂无活跃会话"
    }

    private var resultsList: some View {
        Group {
            if model.results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 22))
                        .foregroundStyle(DeckPalette.textTertiary)
                    Text(emptyResultsTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DeckPalette.textPrimary)
                    if model.scope == .unboundOnly && !model.snapshot.sessions.isEmpty {
                        Button("切换到全部（⇥）") {
                            model.scope = .all
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(DeckPalette.accent)
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 4) {
                            ForEach(model.results) { item in
                                quickRow(item)
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: model.selectedSessionID) { _, nextID in
                        if let nextID {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(nextID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func quickRow(_ item: QuickSwitcherModel.Item) -> some View {
        let session = item.session
        let selected = (model.selectedItem?.id == item.id)
        let signal = DeckSessionSignal(session: session)

        return Button {
            onActivateItem(item)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color(deckHex: item.projected.stateColorHex))
                    .frame(width: 7.5, height: 7.5)

                KeycapBadge(
                    text: item.projected.harnessLabel,
                    highlighted: selected,
                    accent: DeckPalette.accent,
                    fontSize: 9.5
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(session.title)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .foregroundStyle(DeckPalette.textPrimary)
                            .lineLimit(1)

                        ForEach(item.matchingAnchors) { anchor in
                            HStack(spacing: 3) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 7.5))
                                Text(anchor.label)
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(DeckPalette.accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(DeckPalette.accentSoft, in: Capsule())
                        }
                    }

                    let subtitle = [item.projected.subtitle, item.projected.blockingSummary]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(DeckPalette.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if !session.host.supportsJump {
                    Text("仅查看")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DeckPalette.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DeckPalette.surfaceRecessed, in: Capsule())
                } else {
                    QuietStatusLabel(
                        title: signal.compactLabel,
                        dotColor: signal.dotColor,
                        textColor: signal.textColor
                    )
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        selected
                            ? (scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.96))
                            : Color.clear
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? DeckPalette.accent.opacity(0.75) : .clear, lineWidth: 1.15)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(item.projected.sessionHelp)
    }

    private var footerHints: some View {
        HStack(spacing: 12) {
            Text("↑↓ 选择")
            Text("↩ 打开会话")
            Text("⇥ 切换范围")
            Spacer()
            Text("\(model.results.count) 个会话")
                .monospacedDigit()
            Button("Esc 关闭", action: onClose)
                .buttonStyle(.plain)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(DeckPalette.textTertiary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

