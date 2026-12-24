import Foundation
import Made90Lighting

public enum DeckColorHex {
    public static let emptyStateColor = "51565F"

    public static func normalizedHex(_ raw: String) -> String? {
        let utf8 = raw.utf8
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
        guard let normalized = normalizedHex(hex) else { return nil }
        return UInt32(normalized, radix: 16)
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

extension DeckSession {
    var displaySummary: String? {
        if let text = summary?.nonEmptyTrimmed, text != title { return text }
        for blocker in pendingBlockers {
            if let text = blocker.summary?.nonEmptyTrimmed, text != title { return text }
        }
        return nil
    }
}

enum KeyboardLightStatus {
    case disabled, factory, waiting, connected

    var title: String {
        switch self {
        case .disabled: "灯控已关闭"
        case .factory: "原厂灯效"
        case .waiting: "键盘灯未就绪"
        case .connected: "键盘灯已连接"
        }
    }
}

/// Unified, device-agnostic state snapshot broadcast to every registered `DisplaySurface`.
public struct DeckSurfaceSnapshot: Equatable, Sendable {
    public let sessions: [DeckSession]
    private let showsHostNames: Bool
    public let attentionQueue: [DeckSession]
    let ambientActivity: AmbientActivity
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
    public let menuBarLighting: AmbientLightingConfig
    public var keyMatrixEnabled: Bool { lighting.keyMatrixEnabled }
    var keyboardLightStatus: KeyboardLightStatus {
        guard nativeAmbientEnabled || keyMatrixEnabled else { return .disabled }
        // A preset can deliberately release the light bar while the keys remain active.
        if !keyMatrixEnabled && macroColorHex == nil { return .factory }
        return ambientHardwareActive ? .connected : .waiting
    }
    public var keyMatrixBackgroundColor: Made90Color { lighting.resolvedKeyMatrixBackgroundColor }
    public let stateColors: [String: String]
    public let keyIndicators: [Made90Key: DeckKeyIndicator]
    public let keyColors: [Made90Key: Made90Color]
    public let harnessCatalog: HarnessCatalog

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
        menuBarLighting: AmbientLightingConfig? = nil,
        colorOverrides: [String: String] = [:],
        keyIndicators: [Made90Key: DeckKeyIndicator] = [:],
        harnessCatalog: HarnessCatalog = .bundledDefault
    ) {
        let normalizedLighting = lighting.normalized()
        let normalizedMenuBarLighting = (menuBarLighting ?? lighting).normalized()
        let resolvedStateColors = normalizedLighting.effectiveKeyColors(overrides: colorOverrides)
        let activity = AmbientActivity(sessions)
        let distilledMacro = activity.highestPriority(in: normalizedLighting)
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
        let firstHost = sessions.first?.host.shortLabel
        self.showsHostNames = sessions.dropFirst().contains { $0.host.shortLabel != firstHost }
        self.attentionQueue = attentionQueue
        self.ambientActivity = activity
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
        self.menuBarLighting = normalizedMenuBarLighting
        self.stateColors = resolvedStateColors
        self.keyIndicators = keyIndicators
        self.keyColors = resolvedKeys
        self.harnessCatalog = harnessCatalog
    }

    public static let empty = DeckSurfaceSnapshot(sessions: [], attentionQueue: [])

    public func colorHex(for state: DeckState) -> String {
        stateColors[state.rawValue] ?? state.hex
    }

    public func projectItem(for session: DeckSession, attentionRanks: [String: Int]) -> DeckSurfaceSessionItem {
        DeckSurfaceSessionItem(
            session: session,
            harness: session.harness,
            harnessLabel: harnessCatalog.shortLabel(for: session.harness),
            workspaceName: session.project.name,
            workspacePath: session.workspacePath ?? session.project.path,
            state: session.state,
            stateColorHex: colorHex(for: session.state),
            blockingSummary: session.displaySummary,
            attentionRank: attentionRanks[session.id],
            showHost: showsHostNames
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
    /// according to `lighting.priorityOrder` (default: unseen `error` > `waiting_input` > unseen `finished` > `working` > `idle`).
    public static func resolveMacroState(
        sessions: [DeckSession],
        lighting: AmbientLightingConfig = .standard
    ) -> AmbientStateKey? {
        AmbientActivity(sessions).highestPriority(in: lighting.normalized())
    }
}

/// Hardware or graphical Display Surface receiving unified state snapshots from `DeckStore`.
@MainActor
public protocol DisplaySurface: AnyObject {
    var surfaceID: String { get }
    func render(snapshot: DeckSurfaceSnapshot)
}

extension DeckSession {
    // When a Host authoritatively owns thread lineage, defer to it. For monitor-only sessions,
    // a child's inherited history must never turn its containing session into a fork.
    var branchLabel: String? {
        if let hostLineage = host.lineageMetadata {
            return hostLineage.branchLabel
        }
        guard let root = instances.first(where: { $0.instanceId == (rootInstanceId ?? id) }) else { return nil }
        if let source = root.forkedFrom?.nonEmptyTrimmed {
            let native = MonitorSessionProjector.extractNativeSessionID(from: source, harness: harness)
            return "分支 · 来自 " + native.suffix(8)
        }
        return root.role == "fork" ? "分支" : nil
    }
}

/// Projected active Session item consumed by graphical Display Surfaces (Menu Bar Popover & Main Dashboard).
public struct DeckSurfaceSessionItem: Equatable, Identifiable, Sendable {
    public let session: DeckSession
    public var id: String { session.id }
    public let harness: DeckHarness
    public let harnessLabel: String
    public let workspaceName: String
    public let workspacePath: String
    public let subtitle: String?
    public let state: DeckState
    public let stateColorHex: String
    public let blockingSummary: String?
    public let attentionRank: Int?
    public var isInAttentionQueue: Bool { attentionRank != nil }

    var sessionHelp: String {
        let path = workspacePath == DeckProject.unspecifiedPath ? nil : workspacePath
        return [session.title, session.branchLabel, session.host.displayName, path].compactMap { $0 }.joined(separator: " · ")
    }

    public init(
        session: DeckSession,
        harness: DeckHarness,
        harnessLabel: String,
        workspaceName: String,
        workspacePath: String,
        state: DeckState,
        stateColorHex: String,
        blockingSummary: String?,
        attentionRank: Int?,
        showHost: Bool = true
    ) {
        self.session = session
        self.harness = harness
        self.harnessLabel = harnessLabel
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        let workspace = workspacePath == DeckProject.unspecifiedPath || workspaceName == session.title ? nil : workspaceName
        let host = showHost ? session.host.shortLabel : nil
        self.subtitle = [session.branchLabel, workspace, host].compactMap { $0 }.joined(separator: " · ").nonEmptyTrimmed
        self.state = state
        self.stateColorHex = stateColorHex
        self.blockingSummary = blockingSummary
        self.attentionRank = attentionRank
    }
}

/// Built-in graphical Display Surface backing the Main Dashboard's unbounded concurrent active Session stage.
/// Purely read-only snapshot view model: all filtering, selection, Attention Queue ordering, and counts
/// are computed authoritatively by `SessionStateEngine` and pushed one-way from `DeckStore`.
@MainActor
public final class DashboardSurfaceModel: ObservableObject, DisplaySurface {
    public let surfaceID: String = "main-dashboard"
    @Published public private(set) var snapshot: DeckSurfaceSnapshot = .empty
    @Published public private(set) var board: SessionBoardState = .empty
    private var hasBoardProjection = false

    public init() {}

    public func render(snapshot: DeckSurfaceSnapshot) {
        guard self.snapshot != snapshot else { return }
        self.snapshot = snapshot
        if !hasBoardProjection {
            self.board = SessionStateEngine.boardState(from: snapshot)
        }
    }

    public func render(board: SessionBoardState, snapshot: DeckSurfaceSnapshot? = nil) {
        hasBoardProjection = true
        if self.board != board {
            self.board = board
        }
        if let snapshot, self.snapshot != snapshot {
            self.snapshot = snapshot
        }
    }

    public var visibleSessions: [DeckSession] { board.visibleSessions }
    public var visibleAttentionQueue: [DeckSession] { board.visibleAttentionQueue }
    public var selectedSessionID: String? { board.selectedSessionID }
    public var projectFilter: UUID? { board.projectFilter }
    public var hostFilter: DeckHostKind? { board.hostFilter }
    public var harnessFilter: DeckHarness? { board.harnessFilter }
    public var activeHarnesses: [DeckHarness] { board.activeHarnesses }
    public var activeHostKinds: [DeckHostKind] { board.activeHostKinds }
    public var workspaceCounts: [UUID: Int] { board.workspaceCounts }
    public var hostCounts: [DeckHostKind: Int] { board.hostCounts }
    public var harnessCounts: [DeckHarness: Int] { board.harnessCounts }
    public var pendingCount: Int { board.pendingCount }
    public var runningCount: Int { board.runningCount }
    public var finishedCount: Int { board.finishedCount }
    public var errorCount: Int { board.errorCount }

    public var items: [DeckSurfaceSessionItem] {
        let ranks = snapshot.attentionRankMap
        return board.visibleSessions.map { snapshot.projectItem(for: $0, attentionRanks: ranks) }
    }

    public var attentionItems: [DeckSurfaceSessionItem] {
        let ranks = snapshot.attentionRankMap
        return board.visibleAttentionQueue.map { snapshot.projectItem(for: $0, attentionRanks: ranks) }
    }
}
