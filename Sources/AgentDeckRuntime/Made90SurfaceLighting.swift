import AgentDeckDomain
import Made90Lighting

/// Prepares the constant part of the hardware output once per surface update.
/// The animation timer only needs the clock and the current engine.
enum Made90SurfaceLighting: Equatable {
    case off
    case invalidColor
    case solid(String, Made90AmbientFrame)
    case keysOnly(Made90KeyMatrixFrame)
    case animated(AmbientActivity, AmbientLightingConfig, Made90KeyMatrixFrame?)

    static func makeKeyMatrixFrame(from snapshot: DeckSurfaceSnapshot) -> Made90KeyMatrixFrame? {
        guard snapshot.keyMatrixEnabled else { return nil }
        var mappedKeyColors: [Made90Key: Made90Color] = [:]
        mappedKeyColors.reserveCapacity(snapshot.keyColors.count)
        for (code, color) in snapshot.keyColors {
            if let hardwareKey = code.made90Key {
                mappedKeyColors[hardwareKey] = color.made90Color
            }
        }
        return Made90KeyMatrixFrame(
            background: snapshot.keyMatrixBackgroundColor.made90Color,
            keyColors: mappedKeyColors
        )
    }

    init(_ source: Made90AmbientSource) {
        switch source {
        case .off:
            self = .off
        case .solid(let raw):
            if let hex = DeckColorHex.normalizedHex(raw), let frame = try? Made90AmbientFrame.solid(hex: hex) {
                self = .solid(hex, frame)
            } else {
                self = .invalidColor
            }
        case .dynamic(let sessions, let config):
            self = .animated(AmbientActivity(sessions), config, nil)
        case .surface(let snapshot):
            let keys = Self.makeKeyMatrixFrame(from: snapshot)
            if snapshot.nativeAmbientEnabled && snapshot.ambientEnabled {
                self = .animated(snapshot.ambientActivity, snapshot.lighting, keys)
            } else if let keys {
                self = .keysOnly(keys)
            } else {
                self = .off
            }
        }
    }

    struct Frame {
        let output: Made90LightingOutput
        let label: String
        let rgb: [UInt8]?
        let needsAnimation: Bool

        init(ambient: Made90AmbientFrame? = nil, keys: Made90KeyMatrixFrame? = nil, label: String, needsAnimation: Bool = false) {
            self.needsAnimation = needsAnimation
            rgb = ambient?.rgbBytes
            if let keys {
                // The matrix requires a full frame even when the lightbox is off or idle.
                output = .full(keys: keys, ambient: ambient ?? .solid(.black))
                self.label = ambient == nil ? "按键背光 · \(label)" : "\(label) · 按键背光"
            } else {
                output = ambient.map(Made90LightingOutput.ambient) ?? .releaseNative
                self.label = label
            }
        }
    }

    func render(at now: Double, using engine: inout Made90AmbientEngine) -> Frame {
        switch self {
        case .off:
            return Frame(label: "原厂灯效")
        case .invalidColor:
            return Frame(label: "颜色格式无效")
        case .solid(let hex, let frame):
            return Frame(ambient: frame, label: "单色跟随 #\(hex)")
        case .keysOnly(let keys):
            return Frame(keys: keys, label: "灯带已关闭")
        case .animated(let activity, let config, let keys):
            engine.observe(activity, now: now)
            let rendered = engine.render(at: now, config: config)
            let animate = engine.needsAnimation(at: now, config: config)
            switch rendered {
            case .releaseNative:
                return Frame(keys: keys, label: keys == nil ? rendered.statusLabel : config.inactiveLightBarLabel, needsAnimation: animate)
            case .frame(_, _, let rgb):
                let label = engine.isPreviewActive ? "预览 · \(rendered.statusLabel)" : rendered.statusLabel
                return Frame(ambient: try? Made90AmbientFrame(rgbBytes: rgb), keys: keys, label: label, needsAnimation: animate)
            }
        }
    }
}
