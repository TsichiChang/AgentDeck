import Foundation
import Made90Lighting

public enum DeckColorHex {
    public static let emptyStateColor = "51565F"

    public static func normalizedHex(_ raw: String) -> String? {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && (utf8[start] == 0x23 || utf8[start] == 0x20) {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x23 || utf8[prev] == 0x20 { end = prev } else { break }
        }
        guard utf8.distance(from: start, to: end) == 6 else { return nil }
        var storage: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        return withUnsafeMutableBytes(of: &storage) { buffer in
            var cursor = start
            for i in 0..<6 {
                var byte = utf8[cursor]
                if byte >= 97 && byte <= 102 { byte -= 32 }
                guard (48...57).contains(byte) || (65...70).contains(byte) else { return nil }
                buffer[i] = byte
                cursor = utf8.index(after: cursor)
            }
            return String(decoding: buffer, as: UTF8.self)
        }
    }

    public static func rgbValue(_ hex: String) -> UInt32? {
        let utf8 = hex.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && utf8[start] == 0x20 {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x20 { end = prev } else { break }
        }
        if start < end && utf8[start] == 0x23 {
            start = utf8.index(after: start)
        }
        guard utf8.distance(from: start, to: end) == 6 else { return nil }
        var value: UInt32 = 0
        var cursor = start
        for _ in 0..<6 {
            let byte = utf8[cursor]
            let nibble: UInt32
            if byte >= 48 && byte <= 57 {
                nibble = UInt32(byte - 48)
            } else if byte >= 65 && byte <= 70 {
                nibble = UInt32(byte - 55)
            } else if byte >= 97 && byte <= 102 {
                nibble = UInt32(byte - 87)
            } else {
                return nil
            }
            value = (value << 4) | nibble
            cursor = utf8.index(after: cursor)
        }
        return value
    }

    public static func rgbBytes(_ hex: String) -> (UInt8, UInt8, UInt8)? {
        guard let value = rgbValue(hex) else { return nil }
        return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
    }

    public static func made90Color(_ hex: String, fallback: Made90Color = .black) -> Made90Color {
        guard let (r, g, b) = rgbBytes(hex) else { return fallback }
        return Made90Color(r: r, g: g, b: b)
    }
}

/// Logical status indicator assigned to a physical `Made90Key` (e.g. an Attention Queue trigger key or Anchor key).
public enum DeckKeyIndicator: Equatable, Hashable, Sendable {
    case state(DeckState)
    case color(Made90Color)

    public func resolvedColor(stateColors: [String: String]) -> Made90Color {
        switch self {
        case .state(let deckState):
            let hex = stateColors[deckState.rawValue] ?? deckState.hex
            return DeckColorHex.made90Color(hex, fallback: DeckColorHex.made90Color(deckState.hex))
        case .color(let explicit):
            return explicit
        }
    }
}

/// Unified, device-agnostic state snapshot broadcast to every registered `DisplaySurface`.
public struct DeckSurfaceSnapshot: Equatable, Sendable {
    public let sessions: [DeckSession]
    public let attentionQueue: [DeckSession]
    public let macroState: AmbientStateKey?
    public let macroColorHex: String?
    public let waitingInputCount: Int
    public let unseenErrorCount: Int
    public let workingCount: Int
    public let unseenFinishedCount: Int
    public let isMonitorConnected: Bool
    public let monitorErrors: [String]
    public var hasMonitorError: Bool { !monitorErrors.isEmpty }
    public let menuBarStyle: MenuBarDisplayStyle
    public let ambientEnabled: Bool
    public let nativeAmbientEnabled: Bool
    public let ambientHardwareActive: Bool
    public let lighting: AmbientLightingConfig
    public var keyMatrixEnabled: Bool { lighting.keyMatrixEnabled }
    public var keyMatrixBackgroundColor: Made90Color { lighting.resolvedKeyMatrixBackgroundColor }
    public let stateColors: [String: String]
    public let keyIndicators: [Made90Key: DeckKeyIndicator]
    public let keyColors: [Made90Key: Made90Color]

    public init(
        sessions: [DeckSession],
        attentionQueue: [DeckSession],
        waitingInputCount: Int = 0,
        unseenErrorCount: Int = 0,
        workingCount: Int = 0,
        unseenFinishedCount: Int = 0,
        isMonitorConnected: Bool = false,
        monitorErrors: [String] = [],
        menuBarStyle: MenuBarDisplayStyle = .smartCount,
        ambientEnabled: Bool = true,
        nativeAmbientEnabled: Bool = false,
        ambientHardwareActive: Bool = false,
        lighting: AmbientLightingConfig = .standard,
        colorOverrides: [String: String] = [:],
        keyIndicators: [Made90Key: DeckKeyIndicator] = [:]
    ) {
        let normalizedLighting = lighting.normalized()
        let resolvedStateColors = normalizedLighting.effectiveKeyColors(overrides: colorOverrides)
        let distilledMacro = Self.resolveMacroState(sessions: sessions, lighting: normalizedLighting)
        let resolvedMacroHex: String? = {
            guard ambientEnabled, let distilledMacro else { return nil }
            let rule = normalizedLighting.rule(for: distilledMacro)
            guard rule.enabled, rule.style != .releaseNative else { return nil }
            return rule.color
        }()
        var resolvedKeys: [Made90Key: Made90Color] = [:]
        resolvedKeys.reserveCapacity(keyIndicators.count)
        for (key, indicator) in keyIndicators {
            resolvedKeys[key] = indicator.resolvedColor(stateColors: resolvedStateColors)
        }

        self.sessions = sessions
        self.attentionQueue = attentionQueue
        self.macroState = distilledMacro
        self.macroColorHex = resolvedMacroHex
        self.waitingInputCount = waitingInputCount
        self.unseenErrorCount = unseenErrorCount
        self.workingCount = workingCount
        self.unseenFinishedCount = unseenFinishedCount
        self.isMonitorConnected = isMonitorConnected
        self.monitorErrors = monitorErrors
        self.menuBarStyle = menuBarStyle
        self.ambientEnabled = ambientEnabled
        self.nativeAmbientEnabled = nativeAmbientEnabled
        self.ambientHardwareActive = ambientHardwareActive
        self.lighting = normalizedLighting
        self.stateColors = resolvedStateColors
        self.keyIndicators = keyIndicators
        self.keyColors = resolvedKeys
    }

    public static let empty = DeckSurfaceSnapshot(sessions: [], attentionQueue: [])

    public func colorHex(for state: DeckState) -> String {
        stateColors[state.rawValue] ?? state.hex
    }

    public func projectItem(for session: DeckSession, attentionRanks: [String: Int]) -> DeckSurfaceSessionItem {
        let resolvedSummary: String? = {
            if let direct = session.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
                return direct
            }
            for blocker in session.pendingBlockers {
                if let text = blocker.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    return text
                }
            }
            return nil
        }()
        return DeckSurfaceSessionItem(
            session: session,
            harness: session.harness,
            harnessLabel: session.harness.shortLabel,
            workspaceName: session.project.name,
            workspacePath: session.workspacePath ?? session.project.path,
            state: session.state,
            stateColorHex: colorHex(for: session.state),
            blockingSummary: resolvedSummary,
            attentionRank: attentionRanks[session.id]
        )
    }

    public var attentionRankMap: [String: Int] {
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(attentionQueue.count)
        for (idx, session) in attentionQueue.enumerated() {
            ranks[session.id] = idx + 1
        }
        return ranks
    }

    public var projectedItems: [DeckSurfaceSessionItem] {
        let ranks = attentionRankMap
        return sessions.map { projectItem(for: $0, attentionRanks: ranks) }
    }

    public var projectedAttentionItems: [DeckSurfaceSessionItem] {
        let ranks = attentionRankMap
        return attentionQueue.map { projectItem(for: $0, attentionRanks: ranks) }
    }

    /// Distills the single global highest-priority macro state across all active non-stale sessions
    /// according to `lighting.priorityOrder` (default: unseen `error` > `waiting_input` > `working` > unseen `finished` > `idle`).
    public static func resolveMacroState(
        sessions: [DeckSession],
        lighting: AmbientLightingConfig = .standard
    ) -> AmbientStateKey? {
        let normalized = lighting.normalized()
        var hasUnseenError = false
        var hasWaitingInput = false
        var hasWorking = false
        var hasUnseenFinished = false

        for session in sessions where !session.isStale {
            switch session.state {
            case .error where session.hasUnseenError:
                hasUnseenError = true
            case .waitingInput:
                hasWaitingInput = true
            case .working:
                hasWorking = true
            case .finished where session.hasUnseenFinished:
                hasUnseenFinished = true
            default:
                break
            }
        }

        for candidate in normalized.priorityOrder {
            guard normalized.rule(for: candidate).enabled else { continue }
            switch candidate {
            case .error where hasUnseenError:
                return .error
            case .waitingInput where hasWaitingInput:
                return .waitingInput
            case .working where hasWorking:
                return .working
            case .finished where hasUnseenFinished:
                return .finished
            case .idle:
                return .idle
            default:
                continue
            }
        }
        return nil
    }
}

/// Hardware or graphical Display Surface receiving unified state snapshots from `DeckStore`.
@MainActor
public protocol DisplaySurface: AnyObject {
    var surfaceID: String { get }
    func render(snapshot: DeckSurfaceSnapshot)
}

/// Projected active Session item consumed by graphical Display Surfaces (Menu Bar Popover & Main Dashboard).
public struct DeckSurfaceSessionItem: Equatable, Identifiable, Sendable {
    public let session: DeckSession
    public var id: String { session.id }
    public let harness: DeckHarness
    public let harnessLabel: String
    public let workspaceName: String
    public let workspacePath: String
    public let state: DeckState
    public let stateColorHex: String
    public let blockingSummary: String?
    public let attentionRank: Int?
    public var isInAttentionQueue: Bool { attentionRank != nil }

    public init(
        session: DeckSession,
        harness: DeckHarness,
        harnessLabel: String,
        workspaceName: String,
        workspacePath: String,
        state: DeckState,
        stateColorHex: String,
        blockingSummary: String?,
        attentionRank: Int?
    ) {
        self.session = session
        self.harness = harness
        self.harnessLabel = harnessLabel
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        self.state = state
        self.stateColorHex = stateColorHex
        self.blockingSummary = blockingSummary
        self.attentionRank = attentionRank
    }
}

/// Built-in graphical Display Surface backing the Main Dashboard's unbounded concurrent active Session stage.
@MainActor
public final class DashboardSurfaceModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "main-dashboard"
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public var selectedProjectID: UUID? = nil
    @Published public var selectedHarness: DeckHarness? = nil
    @Published public var selectedHostKind: DeckHostKind? = nil

    public init() {}

    public func render(snapshot: DeckSurfaceSnapshot) {
        self.snapshot = snapshot
    }

    public var activeHarnesses: [DeckHarness] {
        let present = Set(snapshot.sessions.map(\.harness))
        return DeckHarness.allCases.filter { present.contains($0) }
    }

    public var activeHostKinds: [DeckHostKind] {
        let present = Set(snapshot.sessions.map { $0.host.kind })
        return DeckHostKind.allCases.filter { present.contains($0) }
    }

    public var items: [DeckSurfaceSessionItem] {
        snapshot.projectedItems.filter(matchesFilter)
    }

    public var attentionItems: [DeckSurfaceSessionItem] {
        snapshot.projectedAttentionItems.filter(matchesFilter)
    }

    private func matchesFilter(_ item: DeckSurfaceSessionItem) -> Bool {
        if let selectedProjectID, item.session.project.id != selectedProjectID {
            return false
        }
        if let selectedHarness, item.harness != selectedHarness {
            return false
        }
        if let selectedHostKind, item.session.host.kind != selectedHostKind {
            return false
        }
        return true
    }
}
