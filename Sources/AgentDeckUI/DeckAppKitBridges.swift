import AgentDeckDomain
import AgentDeckRuntime
import AppKit
import QuartzCore
import SwiftUI

// MARK: - Window Visibility Environment

private struct DeckWindowVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var deckWindowVisible: Bool {
        get { self[DeckWindowVisibleKey.self] }
        set { self[DeckWindowVisibleKey.self] = newValue }
    }
}

@MainActor package final class DeckWindowVisibility: ObservableObject {
    @Published package private(set) var isVisible: Bool

    package init(isVisible: Bool = true) {
        self.isVisible = isVisible
    }

    package func update(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
    }
}

// MARK: - Pure Core Animation GPU Pulse Halo

/// Pure Core Animation GPU pulse halo so pulsing LEDs consume ~0% main-thread CPU
/// instead of triggering 60-120 Hz SwiftUI layout & ViewGraph invalidations.
struct PulseHaloLayerView: NSViewRepresentable {
    let color: NSColor
    let size: CGFloat
    let active: Bool

    final class HaloNSView: NSView {
        private let haloLayer = CAShapeLayer()
        private var currentSize: CGFloat = 0
        private var isAnimating = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = false
            haloLayer.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(), "fillColor": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(haloLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            syncGeometry()
        }

        func configure(color: NSColor, size: CGFloat, active: Bool) {
            currentSize = size
            haloLayer.fillColor = color.cgColor
            syncGeometry()
            if active {
                startAnimatingIfNeeded()
            } else {
                stopAnimating()
            }
        }

        private func syncGeometry() {
            let diameter = max(1, currentSize * 1.45)
            haloLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            haloLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            haloLayer.path = CGPath(ellipseIn: haloLayer.bounds, transform: nil)
        }

        private func startAnimatingIfNeeded() {
            guard !isAnimating else { return }
            isAnimating = true
            haloLayer.opacity = 0.85

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 2.15 / 1.45

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0.0

            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.45
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            haloLayer.add(group, forKey: "deckPulse")
        }

        private func stopAnimating() {
            guard isAnimating else {
                haloLayer.opacity = 0
                return
            }
            isAnimating = false
            haloLayer.removeAnimation(forKey: "deckPulse")
            haloLayer.opacity = 0
        }
    }

    func makeNSView(context: Context) -> HaloNSView {
        let view = HaloNSView()
        view.configure(color: color, size: size, active: active)
        return view
    }

    func updateNSView(_ nsView: HaloNSView, context: Context) {
        nsView.configure(color: color, size: size, active: active)
    }
}

// MARK: - Native AppKit Vibrancy Backdrop

/// Native AppKit vibrancy backdrop for translucent Control Center panels and macOS Settings sidebars.
struct StudioVisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != state { nsView.state = state }
    }
}
