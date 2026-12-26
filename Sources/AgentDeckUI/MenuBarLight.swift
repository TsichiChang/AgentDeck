import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import ColorSync
import Combine
import CoreGraphics
import QuartzCore

/// Keep the menu bar light and badge count aligned with the configured lighting
/// priority order. Neither an attached keyboard nor an open window is required.
struct MenuBarLight: Equatable, Sendable {
    let rule: AmbientStateRule
    let brightness: Double
    let transition: Double

    init?(state key: AmbientStateKey, lighting: AmbientLightingConfig) {
        guard key != .idle else { return nil }
        let normalized = lighting.normalized()
        let rule = normalized.rule(for: key)
        guard rule.enabled, rule.style != .releaseNative else { return nil }
        self.rule = rule
        brightness = normalized.brightness
        let urgent = key == .error || key == .waitingInput
        let duration = urgent ? normalized.urgentTransitionSeconds : normalized.transitionSeconds
        transition = normalized.transitionCurve == .none ? 0 : duration
    }

    init?(tone: MenuBarSemanticTone, lighting: AmbientLightingConfig) {
        guard let key = tone.ambientStateKey else { return nil }
        self.init(state: key, lighting: lighting)
    }
}

struct ConnectedDisplayInfo: Identifiable, Equatable, Sendable {
    let id: String
    let displayID: UInt32
    let name: String
    let frame: NSRect
    let visibleFrame: NSRect
    let isPrimary: Bool
    let isBuiltIn: Bool
    let positionLabel: String?

    var hasMenuBar: Bool {
        MenuBarLightController.frame(screen: frame, visible: visibleFrame) != nil
    }

    var resolutionText: String {
        "\(Int(frame.width.rounded())) × \(Int(frame.height.rounded()))"
    }

    var displayLabel: String {
        if let positionLabel {
            return "\(name)（\(positionLabel)）"
        }
        return name
    }
}

enum ScreenDisplayIdentity {
    @MainActor
    static func connectedDisplays(screens: [NSScreen] = NSScreen.screens) -> [ConnectedDisplayInfo] {
        var raw: [(id: String, displayID: UInt32, name: String, frame: NSRect, visible: NSRect, isPrimary: Bool, isBuiltIn: Bool)] = []
        var seenFrames: [NSRect] = []
        for (index, screen) in screens.enumerated() {
            if seenFrames.contains(screen.frame) { continue }
            seenFrames.append(screen.frame)
            let number = displayNumber(for: screen)
            let id = persistentID(for: number, fallbackIndex: index)
            let isBuiltIn = number != 0 && CGDisplayIsBuiltin(number) != 0
            let trimmed = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? (isBuiltIn ? "内置显示器" : "显示器 \(index + 1)") : trimmed
            raw.append((id, number, name, screen.frame, screen.visibleFrame, index == 0, isBuiltIn))
        }

        let labels = positionLabels(for: raw.map { ($0.name, $0.frame) })
        return raw.enumerated().map { idx, item in
            ConnectedDisplayInfo(
                id: item.id,
                displayID: item.displayID,
                name: item.name,
                frame: item.frame,
                visibleFrame: item.visible,
                isPrimary: item.isPrimary,
                isBuiltIn: item.isBuiltIn,
                positionLabel: labels[idx]
            )
        }
    }

    @MainActor
    static func screenGeometries(screens: [NSScreen] = NSScreen.screens) -> [MenuBarLightController.ScreenGeometry] {
        screens.enumerated().map { index, screen in
            let number = displayNumber(for: screen)
            return MenuBarLightController.ScreenGeometry(
                id: persistentID(for: number, fallbackIndex: index),
                frame: screen.frame,
                visible: screen.visibleFrame
            )
        }
    }

    @MainActor
    static func displayNumber(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func persistentID(for displayID: CGDirectDisplayID, fallbackIndex: Int) -> String {
        guard displayID != 0 else { return "screen-index-\(fallbackIndex)" }
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let str = CFUUIDCreateString(nil, uuid) as String?,
           !str.isEmpty {
            return str
        }
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let serial = CGDisplaySerialNumber(displayID)
        if vendor != 0 || model != 0 || serial != 0 {
            return "cg-\(vendor)-\(model)-\(serial)-\(displayID)"
        }
        return "cg-\(displayID)"
    }

    /// Assigns concise spatial labels (e.g. "左侧" / "右侧" / "上方" / "下方") when multiple
    /// connected displays share the same localized name.
    static func positionLabels(for items: [(name: String, frame: NSRect)]) -> [String?] {
        var result = Array<String?>(repeating: nil, count: items.count)
        var groups: [String: [Int]] = [:]
        for (idx, item) in items.enumerated() {
            groups[item.name, default: []].append(idx)
        }
        for (_, indices) in groups where indices.count > 1 {
            let xs = indices.map { items[$0].frame.midX }
            let ys = indices.map { items[$0].frame.midY }
            let xSpread = (xs.max() ?? 0) - (xs.min() ?? 0)
            let ySpread = (ys.max() ?? 0) - (ys.min() ?? 0)
            if xSpread >= ySpread {
                let sorted = indices.sorted { items[$0].frame.midX < items[$1].frame.midX }
                for (pos, idx) in sorted.enumerated() {
                    if sorted.count == 2 {
                        result[idx] = pos == 0 ? "左侧" : "右侧"
                    } else if sorted.count == 3 {
                        result[idx] = pos == 0 ? "左侧" : (pos == 1 ? "中间" : "右侧")
                    } else {
                        result[idx] = "左 \(pos + 1)"
                    }
                }
            } else {
                // macOS global screen Y increases upward.
                let sorted = indices.sorted { items[$0].frame.midY > items[$1].frame.midY }
                for (pos, idx) in sorted.enumerated() {
                    if sorted.count == 2 {
                        result[idx] = pos == 0 ? "上方" : "下方"
                    } else if sorted.count == 3 {
                        result[idx] = pos == 0 ? "上方" : (pos == 1 ? "中间" : "下方")
                    } else {
                        result[idx] = "上 \(pos + 1)"
                    }
                }
            }
        }
        return result
    }
}

@MainActor
final class ScreenInventoryMonitor: ObservableObject {
    @Published private(set) var displays: [ConnectedDisplayInfo] = []
    @Published private(set) var screensHaveSeparateSpaces: Bool = true
    private var cancellables: Set<AnyCancellable> = []

    init() {
        refresh()
        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    func refresh() {
        let nextDisplays = ScreenDisplayIdentity.connectedDisplays()
        let nextSeparate = NSScreen.screensHaveSeparateSpaces
        if displays != nextDisplays {
            displays = nextDisplays
        }
        if screensHaveSeparateSpaces != nextSeparate {
            screensHaveSeparateSpaces = nextSeparate
        }
    }
}

@MainActor
final class MenuBarLightController: NSObject {
    struct ScreenGeometry: Equatable, Sendable {
        let id: String
        let frame: NSRect
        let visible: NSRect
    }

    private var light: MenuBarLight?
    private var displayTarget: ScreenLightDisplayTarget = .all
    private var panels: [MenuBarLightPanel] = []
    private var reduceMotion = false
    var isVisible: Bool { !panels.isEmpty }
    var visibilityChanged: (() -> Void)?

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func update(_ next: MenuBarLight?, displayTarget nextTarget: ScreenLightDisplayTarget = .all) {
        let normalizedTarget = nextTarget.normalized()
        guard next != light || normalizedTarget != displayTarget else { return }
        let lightChanged = next != light
        displayTarget = normalizedTarget
        guard let next else {
            light = nil
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            removePanels()
            return
        }
        if light == nil {
            NotificationCenter.default.addObserver(
                self, selector: #selector(environmentChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
                         NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(environmentChanged), name: name, object: nil)
            }
        }
        light = next
        refresh(lightChanged: lightChanged)
    }

    @objc private func environmentChanged() {
        let wasVisible = isVisible
        refresh(lightChanged: false)
        if wasVisible != isVisible { visibilityChanged?() }
    }

    /// NSScreen uses global bottom-left coordinates. Only the reserved strip
    /// above the visible frame belongs to the menu bar, including on a notched display.
    nonisolated static func frame(screen: NSRect, visible: NSRect) -> NSRect? {
        let height = screen.maxY - visible.maxY
        guard height >= 16, height <= 64, screen.width > 0 else { return nil }
        return NSRect(x: screen.minX, y: visible.maxY, width: screen.width, height: height)
    }

    nonisolated static func frames(
        screens: [ScreenGeometry],
        separateSpaces: Bool,
        menuBarVisible: Bool,
        target: ScreenLightDisplayTarget = .all
    ) -> [NSRect] {
        // With independent Spaces, one display can enter full screen while another
        // keeps its menu bar. NSMenu's app-wide flag cannot describe both.
        let independent = separateSpaces && screens.count > 1
        guard independent || menuBarVisible else { return [] }
        let normalizedTarget = target.normalized()
        var bars: [NSRect] = []
        // NSScreen.screens puts the primary display first. Mirrors share a frame.
        for screen in screens.prefix(independent ? screens.count : 1) {
            guard normalizedTarget.includes(displayID: screen.id),
                  let bar = frame(screen: screen.frame, visible: screen.visible),
                  !bars.contains(bar) else { continue }
            bars.append(bar)
        }
        return bars
    }

    nonisolated static func frames(
        screens: [(frame: NSRect, visible: NSRect)], separateSpaces: Bool, menuBarVisible: Bool
    ) -> [NSRect] {
        let geometries = screens.enumerated().map { index, item in
            ScreenGeometry(id: "screen-\(index)", frame: item.frame, visible: item.visible)
        }
        return frames(
            screens: geometries,
            separateSpaces: separateSpaces,
            menuBarVisible: menuBarVisible,
            target: .all
        )
    }

    private func refresh(lightChanged: Bool) {
        guard let light else { return }
        let workspace = NSWorkspace.shared
        let frames = workspace.accessibilityDisplayShouldReduceTransparency ? [] : Self.frames(
            screens: ScreenDisplayIdentity.screenGeometries(),
            separateSpaces: NSScreen.screensHaveSeparateSpaces,
            menuBarVisible: NSMenu.menuBarVisible(),
            target: displayTarget
        )
        let motionChanged = reduceMotion != workspace.accessibilityDisplayShouldReduceMotion
        reduceMotion = workspace.accessibilityDisplayShouldReduceMotion

        // Reuse existing panels whose frame is unchanged to avoid flickering active animations
        // when another screen is toggled or plugged in.
        var remaining = panels
        var nextPanels: [MenuBarLightPanel] = []
        var createdIDs = Set<ObjectIdentifier>()
        for rect in frames {
            if let idx = remaining.firstIndex(where: { $0.frame == rect }) {
                nextPanels.append(remaining.remove(at: idx))
            } else {
                let panel = MenuBarLightPanel(frame: rect)
                nextPanels.append(panel)
                createdIDs.insert(ObjectIdentifier(panel))
            }
        }
        for obsolete in remaining {
            obsolete.orderOut(nil)
        }
        panels = nextPanels

        for panel in panels {
            if lightChanged || motionChanged || createdIDs.contains(ObjectIdentifier(panel)) {
                panel.display(light, reduceMotion: reduceMotion)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    private func removePanels() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }
}

/// The system draws the menu text and handles all clicks above this layer.
/// Core Animation moves the diffuser without a display link or an app-side timer.
@MainActor
final class MenuBarLightPanel: NSPanel {
    private let band = CAGradientLayer()

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .init(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        canHide = false
        setAccessibilityElement(false)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        band.frame = view.bounds
        band.startPoint = CGPoint(x: 0.5, y: 1)
        band.endPoint = CGPoint(x: 0.5, y: 0)
        band.locations = [0, 0.14, 0.55, 1]
        view.layer?.addSublayer(band)
        contentView = view
        setFrame(frame, display: false)
    }

    func display(_ light: MenuBarLight, reduceMotion: Bool) {
        guard let (r, g, b) = DeckColorHex.rgbBytes(light.rule.color) else { return }
        let color = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        let rule = light.rule
        let peak = Float(light.brightness * rule.maxBrightness)
        let floor = max(0.19, Float(rule.minBrightness / rule.maxBrightness))
        let oldColors = band.presentation()?.colors ?? band.colors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        band.removeAllAnimations()
        band.mask = nil
        band.colors = [0.94, 0.72, 0.46, 0.08].map { color.withAlphaComponent($0).cgColor }
        band.opacity = peak
        guard !reduceMotion else { return }

        if let oldColors, light.transition > 0 {
            let fade = CABasicAnimation(keyPath: "colors")
            fade.fromValue = oldColors
            fade.toValue = band.colors
            fade.duration = light.transition
            band.add(fade, forKey: "tint")
        }
        switch rule.style {
        case .pingPong, .flowRight:
            let returns = rule.style == .pingPong
            let mask = CALayer()
            mask.frame = band.bounds
            mask.backgroundColor = NSColor.white.withAlphaComponent(CGFloat(floor)).cgColor
            let beam = CAGradientLayer()
            let width = band.bounds.width
            beam.frame = CGRect(x: 0, y: 0, width: width * 0.96, height: band.bounds.height)
            beam.startPoint = CGPoint(x: 0, y: 0.5)
            beam.endPoint = CGPoint(x: 1, y: 0.5)
            beam.colors = [0, 0.12, 0.61, 1, 0.61, 0.12, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            mask.addSublayer(beam)
            band.mask = mask
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = width * (returns ? 0.06 : -0.48)
            sweep.toValue = width * (returns ? 0.94 : 1.48)
            sweep.duration = max(3, rule.periodSeconds) / (returns ? 2 : 1)
            sweep.timingFunction = CAMediaTimingFunction(name: returns ? .easeInEaseOut : .linear)
            sweep.autoreverses = returns
            sweep.repeatCount = .infinity
            beam.add(sweep, forKey: "sweep")
        case .breath, .flash:
            // A screen-wide flash uses a gentle, bounded pulse, then holds its color.
            let flash = rule.style == .flash
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = peak
            pulse.toValue = peak * max(floor, 0.36)
            pulse.duration = max(1.5, flash ? rule.flashCycleSeconds : rule.periodSeconds) / 2
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.autoreverses = true
            pulse.repeatCount = flash ? Float(rule.flashCount) : .infinity
            band.add(pulse, forKey: "pulse")
        case .steady, .releaseNative:
            break
        }
    }
}
