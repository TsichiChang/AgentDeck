import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

public typealias HotkeyRegistrationToken = UInt32

public struct SystemSymbolicHotKey: Equatable, Hashable, Sendable {
    public let keyCode: UInt16
    public let carbonModifiers: UInt32
    public let enabled: Bool

    public init(keyCode: UInt16, carbonModifiers: UInt32, enabled: Bool = true) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & HotkeyModifiers.allSupported.carbonModifiers
        self.enabled = enabled
    }

    public var combo: HotkeyKeyCombo {
        HotkeyKeyCombo(keyCode: keyCode, carbonModifiers: carbonModifiers)
    }
}

public protocol SymbolicHotKeyProviding: Sendable {
    func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey]
}

public struct NoopSymbolicHotKeyProvider: SymbolicHotKeyProviding {
    public init() {}
    public func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] { [] }
}

/// Reads enabled macOS system shortcuts via Carbon `CopySymbolicHotKeys` (Spotlight, Mission Control, Screenshots, etc.).
public struct MacSymbolicHotKeyProvider: SymbolicHotKeyProviding {
    public init() {}

    public func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] {
        var unmanagedArray: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&unmanagedArray)
        guard status == noErr,
              let cfArray = unmanagedArray?.takeRetainedValue() as? [[String: Any]] else {
            return []
        }
        var results: [SystemSymbolicHotKey] = []
        results.reserveCapacity(cfArray.count)
        for entry in cfArray {
            let enabled = (entry[kHISymbolicHotKeyEnabled as String] as? Bool) ?? false
            guard enabled,
                  let rawCode = entry[kHISymbolicHotKeyCode as String] as? Int,
                  rawCode >= 0,
                  rawCode <= Int(HotkeyShortcut.maxSupportedCarbonKeyCode),
                  let rawMods = entry[kHISymbolicHotKeyModifiers as String] as? Int else {
                continue
            }
            results.append(
                SystemSymbolicHotKey(
                    keyCode: UInt16(rawCode),
                    carbonModifiers: UInt32(truncatingIfNeeded: rawMods),
                    enabled: true
                )
            )
        }
        return results
    }
}

@MainActor
public protocol CarbonHotkeyRegistering: AnyObject {
    var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)? { get set }
    func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus
    func unregisterHotKey(token: HotkeyRegistrationToken)
    func unregisterAll()
}

@MainActor
public final class NoopCarbonHotkeyRegistrar: CarbonHotkeyRegistering {
    public var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    public init() {}
    public func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus { noErr }
    public func unregisterHotKey(token: HotkeyRegistrationToken) {}
    public func unregisterAll() {}
}

/// Production Carbon `RegisterEventHotKey` / `UnregisterEventHotKey` registrar (`kEventHotKeyExclusive`, zero TCC required).
@MainActor
public final class MacCarbonHotkeyRegistrar: CarbonHotkeyRegistering {
    private static let signature: OSType = 0x4147_444B // 'AGDK'
    public var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    private var handlerRef: EventHandlerRef?
    private var refsByToken: [HotkeyRegistrationToken: EventHotKeyRef] = [:]

    public init() {}

    private func ensureEventHandlerInstalled() -> OSStatus {
        if handlerRef != nil { return noErr }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var installed: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == MacCarbonHotkeyRegistrar.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let rawContext = UInt(bitPattern: context)
                let token = hotKeyID.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let ptr = UnsafeMutableRawPointer(bitPattern: rawContext) else { return }
                        let owner = Unmanaged<MacCarbonHotkeyRegistrar>.fromOpaque(ptr).takeUnretainedValue()
                        owner.onHotKeyPressed?(token)
                    }
                }
                return noErr
            },
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &installed
        )
        if status == noErr {
            handlerRef = installed
        }
        return status
    }

    public func registerHotKey(
        token: HotkeyRegistrationToken,
        keyCode: UInt16,
        carbonModifiers: UInt32
    ) -> OSStatus {
        unregisterHotKey(token: token)
        let handlerStatus = ensureEventHandlerInstalled()
        guard handlerStatus == noErr else { return handlerStatus }

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: token)
        let status = RegisterEventHotKey(
            UInt32(keyCode),
            carbonModifiers,
            id,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &ref
        )
        if status == noErr, let ref {
            refsByToken[token] = ref
        }
        return status
    }

    public func unregisterHotKey(token: HotkeyRegistrationToken) {
        if let ref = refsByToken.removeValue(forKey: token) {
            UnregisterEventHotKey(ref)
        }
    }

    public func unregisterAll() {
        for (_, ref) in refsByToken {
            UnregisterEventHotKey(ref)
        }
        refsByToken.removeAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}

public enum HotkeyConflictKind: Equatable, Sendable {
    case inAppDuplicate(conflictingTarget: DeckHotkeyTarget, conflictingTitle: String)
    case reservedAppMenuShortcut(description: String)
    case systemSymbolicHotKey(description: String)
    case carbonRegistrationFailed(status: Int32, message: String)

    public var message: String {
        switch self {
        case .inAppDuplicate(_, let title):
            "与「\(title)」快捷键冲突，请先解除原绑定或更换按键。"
        case .reservedAppMenuShortcut(let description):
            description
        case .systemSymbolicHotKey(let description):
            description
        case .carbonRegistrationFailed(_, let message):
            message
        }
    }
}

public enum HotkeyBindOutcome: Equatable, Sendable {
    case bound(HotkeyShortcut)
    case unbound
    case rejected(HotkeyConflictKind)
}

/// Manages 3-layer global hotkey validation, Carbon registration lifecycle, and silent action dispatch.
@MainActor
public final class HotkeyCenter: ObservableObject {
    @Published public private(set) var issuesByTarget: [DeckHotkeyTarget: HotkeyConflictKind] = [:]
    @Published public private(set) var activeTargetsByToken: [HotkeyRegistrationToken: DeckHotkeyTarget] = [:]
    @Published public private(set) var lastFeedback: String?

    public let store: DeckStore
    private let registrar: any CarbonHotkeyRegistering
    private let symbolicProvider: any SymbolicHotKeyProviding
    private var tokenByTarget: [DeckHotkeyTarget: HotkeyRegistrationToken] = [:]
    private var comboByToken: [HotkeyRegistrationToken: HotkeyKeyCombo] = [:]
    private var nextToken: HotkeyRegistrationToken = 1

    public var onSummonQuickSwitcher: (() -> Void)?
    public var onToggleDashboard: (() -> Void)?
    public var onPresentCommandConfirmation: ((ActionIntent) -> Void)?

    private static let reservedAppMenuCombos: Set<HotkeyKeyCombo> = [
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_W), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Comma), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_H), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_H), modifiers: [.command, .option]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_M), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_X), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift]).combo
    ]

    private static let reservedWindowServerCombos: Set<HotkeyKeyCombo> = [
        HotkeyShortcut(keyCode: UInt16(kVK_Tab), modifiers: [.command]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_Tab), modifiers: [.command, .shift]).combo,
        HotkeyShortcut(keyCode: UInt16(kVK_ANSI_Q), modifiers: [.command, .control]).combo
    ]

    public init(
        store: DeckStore,
        registrar: any CarbonHotkeyRegistering = NoopCarbonHotkeyRegistrar(),
        symbolicProvider: any SymbolicHotKeyProviding = NoopSymbolicHotKeyProvider()
    ) {
        self.store = store
        self.registrar = registrar
        self.symbolicProvider = symbolicProvider
        self.registrar.onHotKeyPressed = { [weak self] token in
            self?.handlePressed(token: token)
        }
    }

    public func title(for target: DeckHotkeyTarget) -> String {
        switch target {
        case .attentionQueue:
            return "Attention Queue · 下一待处理"
        case .quickSwitcher:
            return "速切浮窗（Quick Switcher）"
        case .toggleDashboard:
            return "主控制台"
        case .refreshWorkspaces:
            return "刷新工作区目录"
        case .anchor(let id):
            let label = store.preferences.anchors.first(where: { $0.id == id })?.label ?? "空间锚点"
            return "Anchor · \(label)"
        case .t3Sidebar(let slot):
            return "T3 侧边栏 ⌘\(slot)"
        case .t3HostCommand(let id):
            let cmdTitle = store.preferences.commands.first(where: { $0.id == id })?.title ?? "T3 预设指令"
            return "T3 指令 · \(cmdTitle)"
        }
    }

    public func currentShortcut(for target: DeckHotkeyTarget) -> HotkeyShortcut? {
        let bindings = store.preferences.hotkeyBindings
        switch target {
        case .attentionQueue: return bindings.attentionQueue
        case .quickSwitcher: return bindings.quickSwitcher
        case .toggleDashboard: return bindings.toggleDashboard
        case .refreshWorkspaces: return bindings.refreshWorkspaces
        case .anchor(let id): return store.preferences.anchors.first(where: { $0.id == id })?.shortcut
        case .t3Sidebar(let slot): return bindings.t3Sidebar[slot]
        case .t3HostCommand(let id): return bindings.t3Commands[id]
        }
    }

    public func allConfiguredBindings(includingDisabledT3: Bool = true) -> [(DeckHotkeyTarget, HotkeyShortcut)] {
        let prefs = store.preferences
        let bindings = prefs.hotkeyBindings
        var list: [(DeckHotkeyTarget, HotkeyShortcut)] = []
        if let s = bindings.attentionQueue { list.append((.attentionQueue, s)) }
        if let s = bindings.quickSwitcher { list.append((.quickSwitcher, s)) }
        if let s = bindings.toggleDashboard { list.append((.toggleDashboard, s)) }
        if let s = bindings.refreshWorkspaces { list.append((.refreshWorkspaces, s)) }
        for anchor in prefs.anchors {
            if let s = anchor.shortcut {
                list.append((.anchor(anchor.id), s))
            }
        }
        if includingDisabledT3 || store.isT3Enabled {
            for slot in 1...9 {
                if let s = bindings.t3Sidebar[slot] {
                    list.append((.t3Sidebar(slot), s))
                }
            }
            let validCommandIDs = Set(prefs.commands.map(\.id))
            for cmd in prefs.commands where validCommandIDs.contains(cmd.id) {
                if let s = bindings.t3Commands[cmd.id] {
                    list.append((.t3HostCommand(cmd.id), s))
                }
            }
        }
        return list
    }

    /// Runs Layer 1 (in-app collision + standard app menu equivalents) and Layer 2 (`CopySymbolicHotKeys` + WindowServer) checks.
    public func validateLayers1And2(
        _ shortcut: HotkeyShortcut,
        for target: DeckHotkeyTarget
    ) -> HotkeyConflictKind? {
        let combo = shortcut.combo

        for (existingTarget, existingShortcut) in allConfiguredBindings(includingDisabledT3: true)
        where existingTarget != target && existingShortcut.combo == combo {
            return .inAppDuplicate(
                conflictingTarget: existingTarget,
                conflictingTitle: title(for: existingTarget)
            )
        }

        if Self.reservedAppMenuCombos.contains(combo) {
            return .reservedAppMenuShortcut(
                description: "该组合键（\(shortcut.displayString)）为 macOS 标准应用菜单快捷键，请更换其他组合。"
            )
        }

        if Self.reservedWindowServerCombos.contains(combo) {
            return .systemSymbolicHotKey(
                description: "该快捷键（\(shortcut.displayString)）已被 macOS 系统快捷键保留，无法覆盖。"
            )
        }

        let symbolicMatches = symbolicProvider.enabledSymbolicHotKeys()
        if symbolicMatches.contains(where: { $0.enabled && $0.combo == combo }) {
            return .systemSymbolicHotKey(
                description: "该快捷键（\(shortcut.displayString)）已被 macOS 系统快捷键占用，请在系统设置中关闭或更换其他按键。"
            )
        }

        return nil
    }

    @discardableResult
    public func bind(_ shortcut: HotkeyShortcut?, to target: DeckHotkeyTarget) -> HotkeyBindOutcome {
        let targetTitle = title(for: target)

        guard let shortcut else {
            issuesByTarget.removeValue(forKey: target)
            applyShortcutInPreferences(nil, for: target)
            sync()
            let msg = "已解除「\(targetTitle)」快捷键绑定。"
            lastFeedback = msg
            store.hotkeyMessage = msg
            return .unbound
        }

        if let conflict = validateLayers1And2(shortcut, for: target) {
            issuesByTarget[target] = conflict
            lastFeedback = conflict.message
            store.hotkeyMessage = conflict.message
            return .rejected(conflict)
        }

        let previousShortcut = currentShortcut(for: target)
        if !store.preferences.globalHotkeys {
            _ = store.edit(.hotkeys(true))
        }
        applyShortcutInPreferences(shortcut, for: target)
        issuesByTarget.removeValue(forKey: target)
        sync()

        if let registrationIssue = issuesByTarget[target] {
            // Revert un-registrable binding so failed shortcut isn't persisted as active, while retaining the error badge
            applyShortcutInPreferences(previousShortcut, for: target)
            sync(preservingIssueFor: target, issue: registrationIssue)
            lastFeedback = registrationIssue.message
            store.hotkeyMessage = registrationIssue.message
            return .rejected(registrationIssue)
        }

        let msg = "已将「\(targetTitle)」绑定为 \(shortcut.displayString)。"
        lastFeedback = msg
        store.hotkeyMessage = msg
        return .bound(shortcut)
    }

    private func applyShortcutInPreferences(_ shortcut: HotkeyShortcut?, for target: DeckHotkeyTarget) {
        switch target {
        case .attentionQueue, .quickSwitcher, .toggleDashboard, .refreshWorkspaces, .t3Sidebar, .t3HostCommand:
            _ = store.edit(.setHotkey(target, shortcut))
        case .anchor(let id):
            guard var anchor = store.preferences.anchors.first(where: { $0.id == id }) else { return }
            anchor.shortcut = shortcut
            _ = store.edit(.upsertAnchor(anchor))
        }
    }

    /// Synchronizes desired active shortcuts against the Carbon registrar, unregistering removed/disabled keys
    /// and recording per-target Layer 3 Carbon registration failures (`-9878`, `-9868`, etc.).
    public func sync(
        preservingIssueFor preservedTarget: DeckHotkeyTarget? = nil,
        issue preservedIssue: HotkeyConflictKind? = nil
    ) {
        guard store.preferences.globalHotkeys else {
            unregisterAll()
            var preserved: [DeckHotkeyTarget: HotkeyConflictKind] = [:]
            if let preservedTarget, let preservedIssue {
                preserved[preservedTarget] = preservedIssue
            }
            issuesByTarget = preserved
            store.hotkeyMessage = "全局快捷键已暂停（配置已保留）。"
            return
        }

        let desiredList = allConfiguredBindings(includingDisabledT3: false)
        let desiredMap = Dictionary(uniqueKeysWithValues: desiredList)

        // 1. Unregister any removed or disabled targets
        let currentTargets = Array(tokenByTarget.keys)
        for existingTarget in currentTargets where desiredMap[existingTarget] == nil {
            if let token = tokenByTarget.removeValue(forKey: existingTarget) {
                registrar.unregisterHotKey(token: token)
                comboByToken.removeValue(forKey: token)
                activeTargetsByToken.removeValue(forKey: token)
            }
        }

        var nextIssues: [DeckHotkeyTarget: HotkeyConflictKind] = [:]
        if let preservedTarget, let preservedIssue {
            nextIssues[preservedTarget] = preservedIssue
        }

        // 2. Register new or changed shortcuts
        for (target, shortcut) in desiredList {
            let combo = shortcut.combo
            if let existingToken = tokenByTarget[target], comboByToken[existingToken] == combo {
                activeTargetsByToken[existingToken] = target
                continue
            }
            if let existingToken = tokenByTarget.removeValue(forKey: target) {
                registrar.unregisterHotKey(token: existingToken)
                comboByToken.removeValue(forKey: existingToken)
                activeTargetsByToken.removeValue(forKey: existingToken)
            }

            let token = allocateToken()
            let status = registrar.registerHotKey(
                token: token,
                keyCode: combo.keyCode,
                carbonModifiers: combo.carbonModifiers
            )
            if status == noErr {
                tokenByTarget[target] = token
                comboByToken[token] = combo
                activeTargetsByToken[token] = target
            } else {
                nextIssues[target] = Self.describeCarbonFailure(status: status, shortcut: shortcut)
            }
        }

        issuesByTarget = nextIssues
        updateSummaryMessage(desiredCount: desiredList.count)
    }

    public func unregisterAll() {
        registrar.unregisterAll()
        tokenByTarget.removeAll()
        comboByToken.removeAll()
        activeTargetsByToken.removeAll()
    }

    private func allocateToken() -> HotkeyRegistrationToken {
        defer { nextToken &+= 1 }
        if nextToken == 0 { nextToken = 1 }
        return nextToken
    }

    private static func describeCarbonFailure(status: OSStatus, shortcut: HotkeyShortcut) -> HotkeyConflictKind {
        let code = Int32(status)
        let message: String
        if status == OSStatus(eventHotKeyExistsErr) {
            message = "注册失败：快捷键 \(shortcut.displayString) 已被其他运行中的应用独占（\(code)）。"
        } else if code == -9868 || status == OSStatus(eventHotKeyInvalidErr) {
            message = "注册失败：系统不支持该键码 \(shortcut.displayString)（\(code)），建议在 HIVE 普通模式改键为 F13–F20。"
        } else {
            message = "注册失败：无法注册快捷键 \(shortcut.displayString)（错误码 \(code)）。"
        }
        return .carbonRegistrationFailed(status: code, message: message)
    }

    private func updateSummaryMessage(desiredCount: Int) {
        let activeCount = activeTargetsByToken.count
        if desiredCount == 0 {
            store.hotkeyMessage = "未绑定固定组合键；可按需自由录制单键（F13–F20）或修饰组合键。"
        } else if issuesByTarget.isEmpty {
            store.hotkeyMessage = "已激活 \(activeCount) 个自定义全局快捷键。"
        } else if let firstIssue = issuesByTarget.values.first {
            store.hotkeyMessage = firstIssue.message
        }
    }

    private func handlePressed(token: HotkeyRegistrationToken) {
        guard let target = activeTargetsByToken[token] else { return }
        dispatch(target)
    }

    public func dispatch(_ target: DeckHotkeyTarget) {
        switch target {
        case .attentionQueue:
            _ = store.activateNextAttentionSession()
        case .quickSwitcher:
            onSummonQuickSwitcher?()
        case .toggleDashboard:
            onToggleDashboard?()
        case .refreshWorkspaces:
            store.input(.refresh)
        case .anchor(let id):
            store.triggerAnchor(id: id)
        case .t3Sidebar(let slot):
            store.triggerT3SidebarShortcut(slot)
        case .t3HostCommand(let commandID):
            if store.triggerT3HostCommandShortcut(id: commandID),
               let intent = store.intent {
                onPresentCommandConfirmation?(intent)
            }
        }
    }
}
