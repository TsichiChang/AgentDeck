import AgentDeckDomain
import Combine
import Foundation

/// Combines a readable value with a Combine `CurrentValueSubject` projection (`$value`)
/// without triggering the enclosing `ObservableObject`'s `objectWillChange`.
@MainActor
@propertyWrapper
public struct NonNotifyingPublished<Value> {
    private let subject: CurrentValueSubject<Value, Never>

    public var wrappedValue: Value {
        get { subject.value }
        set { subject.send(newValue) }
    }

    public var projectedValue: CurrentValueSubject<Value, Never> {
        subject
    }

    public init(wrappedValue: Value) {
        self.subject = CurrentValueSubject(wrappedValue)
    }
}

/// High-frequency (up to 25 Hz) hardware RGB frame buffer isolated from low-frequency
/// status metadata so SwiftUI headers and controls do not redraw on every animation frame.
@MainActor public final class AmbientLiveFrameState: ObservableObject {
    @Published public private(set) var rgb: [UInt8]?

    public init(rgb: [UInt8]? = nil) {
        self.rgb = rgb
    }

    public func update(_ next: [UInt8]?) {
        guard rgb != next else { return }
        rgb = next
    }
}

@MainActor public final class AmbientLiveState: ObservableObject {
    /// High-frequency RGB buffer observed strictly by the lightbar pixel canvas.
    public let frame = AmbientLiveFrameState()

    /// Low-frequency status observed by headers and surface chrome.
    /// Does not emit `objectWillChange` on RGB-only animation ticks.
    @Published public private(set) var status: AmbientLiveStatus = .inactive

    /// Backwards-compatible snapshot storage and `$snapshot` publisher (e.g. for `DeckStore`)
    /// that intentionally avoids firing `AmbientLiveState.objectWillChange` on 25 Hz RGB frames.
    @NonNotifyingPublished public var snapshot: AmbientLiveSnapshot = .inactive

    public var label: String { status.label }
    public var hardwareActive: Bool { status.hardwareActive }
    public var hasHardwareFrame: Bool { status.hasHardwareFrame }
    public var rgb: [UInt8]? { frame.rgb }

    public init() {}

    public func update(_ next: AmbientLiveSnapshot) {
        let nextStatus = AmbientLiveStatus(
            label: next.label,
            hardwareActive: next.hardwareActive,
            hasHardwareFrame: next.rgb != nil
        )
        let statusChanged = (status != nextStatus)
        let rgbChanged = (frame.rgb != next.rgb)
        guard statusChanged || rgbChanged else { return }
        if statusChanged {
            status = nextStatus
        }
        if rgbChanged {
            frame.update(next.rgb)
        }
        snapshot = next
    }
}
