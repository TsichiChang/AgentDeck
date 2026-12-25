import AgentDeckDomain
import AgentDeckRuntime
import AppKit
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

@MainActor
final class MenuBarLightController: NSObject {
    private var light: MenuBarLight?
    private var panels: [MenuBarLightPanel] = []
    private var reduceMotion = false
    var isVisible: Bool { !panels.isEmpty }
    var visibilityChanged: (() -> Void)?

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func update(_ next: MenuBarLight?) {
        guard next != light else { return }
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
        refresh(lightChanged: true)
    }

    @objc private func environmentChanged() {
        let wasVisible = isVisible
        refresh(lightChanged: false)
        if wasVisible != isVisible { visibilityChanged?() }
    }

    /// NSScreen uses global bottom-left coordinates. Only the reserved strip
    /// above the visible frame belongs to the menu bar, including on a notched display.
    static func frame(screen: NSRect, visible: NSRect) -> NSRect? {
        let height = screen.maxY - visible.maxY
        guard height >= 16, height <= 64, screen.width > 0 else { return nil }
        return NSRect(x: screen.minX, y: visible.maxY, width: screen.width, height: height)
    }

    static func frames(
        screens: [(frame: NSRect, visible: NSRect)], separateSpaces: Bool, menuBarVisible: Bool
    ) -> [NSRect] {
        // With independent Spaces, one display can enter full screen while another
        // keeps its menu bar. NSMenu's app-wide flag cannot describe both.
        let independent = separateSpaces && screens.count > 1
        guard independent || menuBarVisible else { return [] }
        var bars: [NSRect] = []
        // NSScreen.screens puts the primary display first. Mirrors share a frame.
        for screen in screens.prefix(independent ? screens.count : 1) {
            guard let bar = frame(screen: screen.frame, visible: screen.visible),
                  !bars.contains(bar) else { continue }
            bars.append(bar)
        }
        return bars
    }

    private func refresh(lightChanged: Bool) {
        guard let light else { return }
        let workspace = NSWorkspace.shared
        let frames = workspace.accessibilityDisplayShouldReduceTransparency ? [] : Self.frames(
            screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) },
            separateSpaces: NSScreen.screensHaveSeparateSpaces,
            menuBarVisible: NSMenu.menuBarVisible()
        )
        let geometryChanged = panels.map(\.frame) != frames
        let motionChanged = reduceMotion != workspace.accessibilityDisplayShouldReduceMotion
        reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
        if geometryChanged {
            removePanels()
            panels = frames.map(MenuBarLightPanel.init(frame:))
        }
        for panel in panels {
            if lightChanged || geometryChanged || motionChanged {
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
