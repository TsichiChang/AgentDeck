import Foundation

/// Logical status indicator assigned to a physical `DeckKeyCode` (e.g. an Attention Queue trigger key or Anchor key).
public enum DeckKeyIndicator: Equatable, Hashable, Sendable {
    case state(DeckState)
    case color(DeckColor)

    public func resolvedColor(stateColors: [String: String]) -> DeckColor {
        switch self {
        case .state(let deckState):
            let hex = stateColors[deckState.rawValue] ?? deckState.hex
            return DeckColorHex.deckColor(hex, fallback: DeckColorHex.deckColor(deckState.hex))
        case .color(let explicit):
            return explicit
        }
    }
}

extension DeckSession {
    package var displaySummary: String? {
        if let text = summary?.nonEmptyTrimmed, text != title { return text }
        for blocker in pendingBlockers {
            if let text = blocker.summary?.nonEmptyTrimmed, text != title { return text }
        }
        return nil
    }
}

package enum KeyboardLightStatus {
    case disabled, factory, waiting, connected

    package var title: String {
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
    package let ambientActivity: AmbientActivity
    public let macroState: AmbientStateKey?
    public let macroColorHex: String?
    public let waitingInputCount: Int
    public let unseenErrorCount: Int
    public let workingCount: Int
    public let unseenFinishedCount: Int
    public let isMonitorConnected: Bool
    public let monitorErrors: [String]
    public var hasMonitorError: Bool { !monitorErrors.isEmpty }
    public let menuBarIconEnabled: Bool
    public let menuBarStyle: MenuBarDisplayStyle
    public let menuBarLightEnabled: Bool
    public let menuBarLightDisplayTarget: ScreenLightDisplayTarget
    public let ambientEnabled: Bool
    public let nativeAmbientEnabled: Bool
    public let ambientHardwareActive: Bool
    public let lighting: AmbientLightingConfig
    public let menuBarLighting: AmbientLightingConfig
    public var keyMatrixEnabled: Bool { lighting.keyMatrixEnabled }
    package var keyboardLightStatus: KeyboardLightStatus {
        guard nativeAmbientEnabled || keyMatrixEnabled else { return .disabled }
        // A preset can deliberately release the light bar while the keys remain active.
        if !keyMatrixEnabled && macroColorHex == nil { return .factory }
        return ambientHardwareActive ? .connected : .waiting
    }
    public var keyMatrixBackgroundColor: DeckColor { lighting.resolvedKeyMatrixBackgroundColor }
    public let stateColors: [String: String]
    public let keyIndicators: [DeckKeyCode: DeckKeyIndicator]
    public let keyColors: [DeckKeyCode: DeckColor]
    public let harnessCatalog: HarnessCatalog
    public let anchorLabelsBySessionID: [String: [String]]
    public let favoriteSessionIDs: Set<String>
    public let attentionRankMap: [String: Int]
    public let projectedItems: [DeckSurfaceSessionItem]
    public let projectedAttentionItems: [DeckSurfaceSessionItem]
    private let projectedItemsByID: [String: DeckSurfaceSessionItem]
    package let sourceSessionsRevision: UInt64

    public init(
        sessions: [DeckSession],
        attentionQueue: [DeckSession],
        waitingInputCount: Int = 0,
        unseenErrorCount: Int = 0,
        workingCount: Int = 0,
        unseenFinishedCount: Int = 0,
        isMonitorConnected: Bool = false,
        monitorErrors: [String] = [],
        menuBarIconEnabled: Bool = true,
        menuBarStyle: MenuBarDisplayStyle = .smartCount,
        menuBarLightEnabled: Bool = false,
        menuBarLightDisplayTarget: ScreenLightDisplayTarget = .all,
        ambientEnabled: Bool = true,
        nativeAmbientEnabled: Bool = false,
        ambientHardwareActive: Bool = false,
        lighting: AmbientLightingConfig = .standard,
        menuBarLighting: AmbientLightingConfig? = nil,
        colorOverrides: [String: String] = [:],
        keyIndicators: [DeckKeyCode: DeckKeyIndicator] = [:],
        harnessCatalog: HarnessCatalog = .bundledDefault,
        anchorLabelsBySessionID: [String: [String]] = [:],
        favoriteSessionIDs: Set<String> = []
    ) {
        self.init(
            sessions: sessions,
            attentionQueue: attentionQueue,
            waitingInputCount: waitingInputCount,
            unseenErrorCount: unseenErrorCount,
            workingCount: workingCount,
            unseenFinishedCount: unseenFinishedCount,
            isMonitorConnected: isMonitorConnected,
            monitorErrors: monitorErrors,
            menuBarIconEnabled: menuBarIconEnabled,
            menuBarStyle: menuBarStyle,
            menuBarLightEnabled: menuBarLightEnabled,
            menuBarLightDisplayTarget: menuBarLightDisplayTarget,
            ambientEnabled: ambientEnabled,
            nativeAmbientEnabled: nativeAmbientEnabled,
            ambientHardwareActive: ambientHardwareActive,
            lighting: lighting,
            menuBarLighting: menuBarLighting,
            colorOverrides: colorOverrides,
            keyIndicators: keyIndicators,
            harnessCatalog: harnessCatalog,
            anchorLabelsBySessionID: anchorLabelsBySessionID,
            favoriteSessionIDs: favoriteSessionIDs,
            sourceSessionsRevision: 0
        )
    }

    package init(
        sessions: [DeckSession],
        attentionQueue: [DeckSession],
        waitingInputCount: Int = 0,
        unseenErrorCount: Int = 0,
        workingCount: Int = 0,
        unseenFinishedCount: Int = 0,
        isMonitorConnected: Bool = false,
        monitorErrors: [String] = [],
        menuBarIconEnabled: Bool = true,
        menuBarStyle: MenuBarDisplayStyle = .smartCount,
        menuBarLightEnabled: Bool = false,
        menuBarLightDisplayTarget: ScreenLightDisplayTarget = .all,
        ambientEnabled: Bool = true,
        nativeAmbientEnabled: Bool = false,
        ambientHardwareActive: Bool = false,
        lighting: AmbientLightingConfig = .standard,
        menuBarLighting: AmbientLightingConfig? = nil,
        colorOverrides: [String: String] = [:],
        keyIndicators: [DeckKeyCode: DeckKeyIndicator] = [:],
        harnessCatalog: HarnessCatalog = .bundledDefault,
        anchorLabelsBySessionID: [String: [String]] = [:],
        favoriteSessionIDs: Set<String> = [],
        sourceSessionsRevision: UInt64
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
        var resolvedKeys: [DeckKeyCode: DeckColor] = [:]
        resolvedKeys.reserveCapacity(keyIndicators.count)
        for (key, indicator) in keyIndicators {
            resolvedKeys[key] = indicator.resolvedColor(stateColors: resolvedStateColors)
        }

        let firstHost = sessions.first?.host.shortLabel
        let computedShowsHostNames = sessions.dropFirst().contains { $0.host.shortLabel != firstHost }

        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(attentionQueue.count)
        for (idx, session) in attentionQueue.enumerated() {
            ranks[session.id] = idx + 1
        }

        var builtItems: [DeckSurfaceSessionItem] = []
        builtItems.reserveCapacity(sessions.count)
        var builtItemsByID: [String: DeckSurfaceSessionItem] = [:]
        builtItemsByID.reserveCapacity(sessions.count)
        for session in sessions {
            let item = Self.makeProjectedItem(
                for: session,
                attentionRank: ranks[session.id],
                stateColors: resolvedStateColors,
                harnessCatalog: harnessCatalog,
                showsHostNames: computedShowsHostNames,
                anchorLabels: anchorLabelsBySessionID[session.id] ?? [],
                isFavorite: favoriteSessionIDs.contains(session.id)
            )
            builtItems.append(item)
            builtItemsByID[session.id] = item
        }

        var builtAttentionItems: [DeckSurfaceSessionItem] = []
        builtAttentionItems.reserveCapacity(attentionQueue.count)
        for session in attentionQueue {
            if let existing = builtItemsByID[session.id],
               (sourceSessionsRevision != 0 || existing.session == session) {
                builtAttentionItems.append(existing)
            } else {
                builtAttentionItems.append(Self.makeProjectedItem(
                    for: session,
                    attentionRank: ranks[session.id],
                    stateColors: resolvedStateColors,
                    harnessCatalog: harnessCatalog,
                    showsHostNames: computedShowsHostNames,
                    anchorLabels: anchorLabelsBySessionID[session.id] ?? [],
                    isFavorite: favoriteSessionIDs.contains(session.id)
                ))
            }
        }

        self.sessions = sessions
        self.showsHostNames = computedShowsHostNames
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
        self.menuBarIconEnabled = menuBarIconEnabled
        self.menuBarStyle = menuBarStyle
        self.menuBarLightEnabled = menuBarLightEnabled
        self.menuBarLightDisplayTarget = menuBarLightDisplayTarget.normalized()
        self.ambientEnabled = ambientEnabled
        self.nativeAmbientEnabled = nativeAmbientEnabled
        self.ambientHardwareActive = ambientHardwareActive
        self.lighting = normalizedLighting
        self.menuBarLighting = normalizedMenuBarLighting
        self.stateColors = resolvedStateColors
        self.keyIndicators = keyIndicators
        self.keyColors = resolvedKeys
        self.harnessCatalog = harnessCatalog
        self.anchorLabelsBySessionID = anchorLabelsBySessionID
        self.favoriteSessionIDs = favoriteSessionIDs
        self.attentionRankMap = ranks
        self.projectedItems = builtItems
        self.projectedAttentionItems = builtAttentionItems
        self.projectedItemsByID = builtItemsByID
        self.sourceSessionsRevision = sourceSessionsRevision
    }

    public static let empty = DeckSurfaceSnapshot(sessions: [], attentionQueue: [])

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.waitingInputCount == rhs.waitingInputCount,
              lhs.unseenErrorCount == rhs.unseenErrorCount,
              lhs.workingCount == rhs.workingCount,
              lhs.unseenFinishedCount == rhs.unseenFinishedCount,
              lhs.isMonitorConnected == rhs.isMonitorConnected,
              lhs.menuBarIconEnabled == rhs.menuBarIconEnabled,
              lhs.menuBarStyle == rhs.menuBarStyle,
              lhs.menuBarLightEnabled == rhs.menuBarLightEnabled,
              lhs.menuBarLightDisplayTarget == rhs.menuBarLightDisplayTarget,
              lhs.ambientEnabled == rhs.ambientEnabled,
              lhs.nativeAmbientEnabled == rhs.nativeAmbientEnabled,
              lhs.ambientHardwareActive == rhs.ambientHardwareActive,
              lhs.macroState == rhs.macroState,
              lhs.macroColorHex == rhs.macroColorHex,
              lhs.monitorErrors == rhs.monitorErrors,
              lhs.stateColors == rhs.stateColors,
              lhs.keyIndicators == rhs.keyIndicators,
              lhs.lighting == rhs.lighting,
              lhs.menuBarLighting == rhs.menuBarLighting,
              lhs.favoriteSessionIDs == rhs.favoriteSessionIDs,
              lhs.anchorLabelsBySessionID == rhs.anchorLabelsBySessionID,
              lhs.harnessCatalog == rhs.harnessCatalog else {
            return false
        }
        if lhs.sourceSessionsRevision != 0 && lhs.sourceSessionsRevision == rhs.sourceSessionsRevision {
            return true
        }
        return lhs.attentionQueue == rhs.attentionQueue && lhs.sessions == rhs.sessions
    }

    public func colorHex(for state: DeckState) -> String {
        stateColors[state.rawValue] ?? state.hex
    }

    private static func makeProjectedItem(
        for session: DeckSession,
        attentionRank: Int?,
        stateColors: [String: String],
        harnessCatalog: HarnessCatalog,
        showsHostNames: Bool,
        anchorLabels: [String],
        isFavorite: Bool
    ) -> DeckSurfaceSessionItem {
        DeckSurfaceSessionItem(
            session: session,
            harness: session.harness,
            harnessLabel: harnessCatalog.shortLabel(for: session.harness),
            workspaceName: session.project.name,
            workspacePath: session.workspacePath ?? session.project.path,
            state: session.state,
            stateColorHex: stateColors[session.state.rawValue] ?? session.state.hex,
            blockingSummary: session.displaySummary,
            attentionRank: attentionRank,
            showHost: showsHostNames,
            anchorLabels: anchorLabels,
            isFavorite: isFavorite
        )
    }

    public func projectItem(for session: DeckSession, attentionRanks: [String: Int]) -> DeckSurfaceSessionItem {
        Self.makeProjectedItem(
            for: session,
            attentionRank: attentionRanks[session.id],
            stateColors: stateColors,
            harnessCatalog: harnessCatalog,
            showsHostNames: showsHostNames,
            anchorLabels: anchorLabelsBySessionID[session.id] ?? [],
            isFavorite: favoriteSessionIDs.contains(session.id)
        )
    }

    public func projectedItem(for session: DeckSession) -> DeckSurfaceSessionItem {
        if let cached = projectedItemsByID[session.id], cached.session == session {
            return cached
        }
        return projectItem(for: session, attentionRanks: attentionRankMap)
    }

    package func projectedItemForMatchingRevision(session: DeckSession) -> DeckSurfaceSessionItem {
        projectedItemsByID[session.id] ?? projectItem(for: session, attentionRanks: attentionRankMap)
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
    package var branchLabel: String? {
        if let hostLineage = host.lineageMetadata {
            return hostLineage.branchLabel
        }
        guard !instances.isEmpty,
              let root = instances.first(where: { $0.instanceId == (rootInstanceId ?? id) }) else { return nil }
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
    public let anchorLabels: [String]
    public let isFavorite: Bool
    public var isInAttentionQueue: Bool { attentionRank != nil }

    package var sessionHelp: String {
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
        showHost: Bool = true,
        anchorLabels: [String] = [],
        isFavorite: Bool = false
    ) {
        self.session = session
        self.harness = harness
        self.harnessLabel = harnessLabel
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        let branch = session.branchLabel
        let workspace = workspacePath == DeckProject.unspecifiedPath || workspaceName == session.title ? nil : workspaceName
        let host = showHost ? session.host.shortLabel : nil
        var combined = ""
        if let branch {
            combined = branch
        }
        if let workspace {
            if !combined.isEmpty { combined += " · " }
            combined += workspace
        }
        if let host {
            if !combined.isEmpty { combined += " · " }
            combined += host
        }
        self.subtitle = combined.isEmpty ? nil : combined.nonEmptyTrimmed
        self.state = state
        self.stateColorHex = stateColorHex
        self.blockingSummary = blockingSummary
        self.attentionRank = attentionRank
        self.anchorLabels = anchorLabels
        self.isFavorite = isFavorite
    }
}
