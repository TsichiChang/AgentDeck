import AgentDeckDomain
import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

// MARK: - AppKit NSEvent Bridges for Pure-Foundation HotkeyModels

public extension HotkeyModifiers {
    init(eventFlags: NSEvent.ModifierFlags) {
        var bits: UInt32 = 0
        if eventFlags.contains(.control) { bits |= UInt32(controlKey) }
        if eventFlags.contains(.option) { bits |= UInt32(optionKey) }
        if eventFlags.contains(.shift) { bits |= UInt32(shiftKey) }
        if eventFlags.contains(.command) { bits |= UInt32(cmdKey) }
        self.init(rawValue: bits)
    }
}

public extension HotkeyRecordedKeyEvent {
    init(event: NSEvent) {
        self.init(
            keyCode: event.keyCode,
            modifierFlags: HotkeyModifiers(eventFlags: event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            specialFunctionNumber: HotkeyShortcut.extractSpecialFunctionNumber(from: event)
        )
    }
}

public extension HotkeyShortcut {
    static func extractSpecialFunctionNumber(from event: NSEvent) -> Int? {
        guard let special = event.specialKey else { return nil }
        let raw = special.rawValue
        let f1Raw = NSEvent.SpecialKey.f1.rawValue
        let f35Raw = NSEvent.SpecialKey.f35.rawValue
        guard raw >= f1Raw && raw <= f35Raw else { return nil }
        return (raw - f1Raw) + 1
    }

    static func evaluateRecording(event: NSEvent) -> HotkeyRecordingDecision {
        evaluateRecording(HotkeyRecordedKeyEvent(event: event))
    }
}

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

public struct HotkeyRecordingRejection: Equatable, Sendable {
    public let target: DeckHotkeyTarget
    public let message: String

    public init(target: DeckHotkeyTarget, message: String) {
        self.target = target
        self.message = message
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

    var isCarbonRegistrationFailure: Bool {
        if case .carbonRegistrationFailed = self { return true }
        return false
    }
}

public enum HotkeyBindOutcome: Equatable, Sendable {
    case bound(HotkeyShortcut)
    case unbound
    case rejected(HotkeyConflictKind)
}

/// Unified platform port owned by `HotkeyCenter` covering:
/// 1. Global Carbon hotkey registration & press dispatch (`RegisterEventHotKey`, zero-TCC)
/// 2. Reading macOS system symbolic hotkey conflicts (`CopySymbolicHotKeys`)
/// 3. Suspending/restoring system symbolic hotkeys during recording (`PushSymbolicHotKeyMode`/`PopSymbolicHotKeyMode`)
/// 4. Installing/removing the local keyDown event monitor for interactive shortcut recording
@MainActor
public protocol HotkeyPlatformBackend: AnyObject {
    var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)? { get set }

    func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus
    func unregisterHotKey(token: HotkeyRegistrationToken)
    func unregisterAll()

    func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey]
    func suspendSystemSymbolicHotKeys()
    func resumeSystemSymbolicHotKeys()

    /// Installs (or replaces) a local keyDown event monitor for interactive shortcut recording.
    /// The handler returns `true` when the event is consumed by recording, or `false` to pass it through.
    func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool)
    func removeKeyDownMonitor()
}

/// Default safe no-op backend for headless environments and unit tests that do not need custom stubbing.
@MainActor
public final class NoopHotkeyPlatformBackend: HotkeyPlatformBackend {
    public var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    public private(set) var isSymbolicHotKeysSuspended: Bool = false
    public private(set) var suspendCount: Int = 0
    public private(set) var resumeCount: Int = 0
    public private(set) var hasKeyDownMonitor: Bool = false

    public init() {}

    public func registerHotKey(token: HotkeyRegistrationToken, keyCode: UInt16, carbonModifiers: UInt32) -> OSStatus {
        noErr
    }

    public func unregisterHotKey(token: HotkeyRegistrationToken) {}
    public func unregisterAll() {}
    public func enabledSymbolicHotKeys() -> [SystemSymbolicHotKey] { [] }

    public func suspendSystemSymbolicHotKeys() {
        guard !isSymbolicHotKeysSuspended else { return }
        isSymbolicHotKeysSuspended = true
        suspendCount += 1
    }

    public func resumeSystemSymbolicHotKeys() {
        guard isSymbolicHotKeysSuspended else { return }
        isSymbolicHotKeysSuspended = false
        resumeCount += 1
    }

    public func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool) {
        hasKeyDownMonitor = true
    }

    public func removeKeyDownMonitor() {
        hasKeyDownMonitor = false
    }
}

/// Live macOS backend combining Carbon HIToolbox (`RegisterEventHotKey`, `CopySymbolicHotKeys`,
/// `PushSymbolicHotKeyMode`/`PopSymbolicHotKeyMode`) and `NSEvent.addLocalMonitorForEvents`.
@MainActor
public final class MacHotkeyPlatformBackend: HotkeyPlatformBackend {
    /// Thread-safe weak owner box bridged into Carbon's `InstallEventHandler` `userData`.
    /// Retained by Carbon for the handler's lifetime and strongly captured by any in-flight
    /// `DispatchQueue.main.async` press dispatch so backend deallocation can never cause a UAF.
    final class CallbackBox: @unchecked Sendable {
        private let lock = NSLock()
        private weak var owner: MacHotkeyPlatformBackend?

        init(owner: MacHotkeyPlatformBackend) {
            self.owner = owner
        }

        func invalidate() {
            lock.lock()
            owner = nil
            lock.unlock()
        }

        func snapshotOwner() -> MacHotkeyPlatformBackend? {
            lock.lock()
            defer { lock.unlock() }
            return owner
        }

        func dispatchPress(token: HotkeyRegistrationToken) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.snapshotOwner()?.onHotKeyPressed?(token)
                }
            }
        }
    }

    private static let signature: OSType = 0x4147_444B // 'AGDK'
    public var onHotKeyPressed: ((HotkeyRegistrationToken) -> Void)?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    nonisolated(unsafe) private var handlerContext: UnsafeMutableRawPointer?
    nonisolated(unsafe) private var callbackBox: CallbackBox?
    nonisolated(unsafe) private var refsByToken: [HotkeyRegistrationToken: EventHotKeyRef] = [:]
    nonisolated(unsafe) private var symbolicModeToken: UnsafeMutableRawPointer?
    nonisolated(unsafe) private var keyDownMonitor: Any?

    public init() {}

    deinit {
        if let token = symbolicModeToken {
            PopSymbolicHotKeyMode(token)
        }
        for (_, ref) in refsByToken {
            UnregisterEventHotKey(ref)
        }
        callbackBox?.invalidate()
        callbackBox = nil
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
        if let handlerContext {
            Unmanaged<CallbackBox>.fromOpaque(handlerContext).release()
        }
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func makeCallbackBoxForTesting() -> CallbackBox {
        let box = CallbackBox(owner: self)
        callbackBox = box
        return box
    }

    private func removeEventHandler() {
        callbackBox?.invalidate()
        callbackBox = nil
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        if let handlerContext {
            self.handlerContext = nil
            Unmanaged<CallbackBox>.fromOpaque(handlerContext).release()
        }
    }

    private func ensureEventHandlerInstalled() -> OSStatus {
        if handlerRef != nil { return noErr }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let box = CallbackBox(owner: self)
        let retainedPtr = Unmanaged.passRetained(box).toOpaque()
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
                guard err == noErr, hotKeyID.signature == MacHotkeyPlatformBackend.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let callbackBox = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                callbackBox.dispatchPress(token: hotKeyID.id)
                return noErr
            },
            1,
            &spec,
            retainedPtr,
            &installed
        )
        if status == noErr {
            handlerRef = installed
            handlerContext = retainedPtr
            callbackBox = box
        } else {
            box.invalidate()
            Unmanaged<CallbackBox>.fromOpaque(retainedPtr).release()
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
        removeEventHandler()
    }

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

    public func suspendSystemSymbolicHotKeys() {
        guard symbolicModeToken == nil else { return }
        symbolicModeToken = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabled))
    }

    public func resumeSystemSymbolicHotKeys() {
        guard let current = symbolicModeToken else { return }
        symbolicModeToken = nil
        PopSymbolicHotKeyMode(current)
    }

    public func installKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyRecordedKeyEvent) -> Bool) {
        removeKeyDownMonitor()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let recorded = HotkeyRecordedKeyEvent(event: event)
            let consumed = MainActor.assumeIsolated {
                handler(recorded)
            }
            return consumed ? nil : event
        }
    }

    public func removeKeyDownMonitor() {
        guard let current = keyDownMonitor else { return }
        keyDownMonitor = nil
        NSEvent.removeMonitor(current)
    }
}

/// Manages 3-layer global hotkey validation, Carbon registration lifecycle, interactive shortcut recording
/// (including monitor lifecycle and system symbolic hotkey suspension), and silent action dispatch.
@MainActor
public final class HotkeyCenter: ObservableObject {
    @Published public private(set) var issuesByTarget: [DeckHotkeyTarget: HotkeyConflictKind] = [:]
    @Published public private(set) var activeTargetsByToken: [HotkeyRegistrationToken: DeckHotkeyTarget] = [:]
    @Published public private(set) var lastFeedback: String?
    @Published public private(set) var isRecordingSuspended: Bool = false
    @Published public private(set) var activeRecordingTarget: DeckHotkeyTarget? = nil
    @Published public private(set) var recordingRejection: HotkeyRecordingRejection? = nil

    public let store: DeckStore
    private let backend: any HotkeyPlatformBackend
    private var hasInstalledKeyDownMonitor = false
    private var activeRecordingCommitHandler: ((HotkeyShortcut?, HotkeyBindOutcome) -> Void)?
    private var tokenByTarget: [DeckHotkeyTarget: HotkeyRegistrationToken] = [:]
    private var comboByToken: [HotkeyRegistrationToken: HotkeyKeyCombo] = [:]
    private var nextToken: HotkeyRegistrationToken = 1
    private var suppressSyncDepth: Int = 0
    private(set) var syncExecutionCount: Int = 0

    public var onSummonQuickSwitcher: (() -> Void)?
    public var onToggleDashboard: (() -> Void)?
    public var onPresentCommandConfirmation: ((ActionIntent) -> Void)?
    public var onRecordingCommitted: ((DeckHotkeyTarget, HotkeyShortcut?, HotkeyBindOutcome) -> Void)?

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
        backend: any HotkeyPlatformBackend = NoopHotkeyPlatformBackend()
    ) {
        self.store = store
        self.backend = backend
        self.backend.onHotKeyPressed = { [weak self] token in
            self?.handlePressed(token: token)
        }
    }

    public func recordingRejection(for target: DeckHotkeyTarget) -> String? {
        guard let rejection = recordingRejection, rejection.target == target else { return nil }
        return rejection.message
    }

    public func noticeMessage(for outcome: HotkeyBindOutcome, target: DeckHotkeyTarget) -> String {
        switch outcome {
        case .bound(let bound):
            return "已绑定 \(bound.displayString) → \(title(for: target))"
        case .unbound:
            return "已解除「\(title(for: target))」快捷键"
        case .rejected(let conflict):
            return conflict.message
        }
    }

    /// Starts an interactive shortcut recording session for `target`.
    /// Owns the single local keyDown monitor, suspends active Carbon hotkeys and macOS system symbolic
    /// hotkeys once across target switches, and auto-clears any prior recording rejection.
    public func beginRecording(
        for target: DeckHotkeyTarget,
        onCommit: ((HotkeyShortcut?, HotkeyBindOutcome) -> Void)? = nil
    ) {
        if hasInstalledKeyDownMonitor {
            backend.removeKeyDownMonitor()
            hasInstalledKeyDownMonitor = false
        }
        recordingRejection = nil
        activeRecordingTarget = target
        activeRecordingCommitHandler = onCommit

        if !isRecordingSuspended {
            isRecordingSuspended = true
            unregisterAll()
            backend.suspendSystemSymbolicHotKeys()
        }

        hasInstalledKeyDownMonitor = true
        backend.installKeyDownMonitor { [weak self] event in
            self?.handleRecordedKeyEvent(event, for: target) ?? false
        }
    }

    /// Ends recording for `target` (or unconditionally when `target == nil`), tears down the local keyDown
    /// monitor, clears any transient rejection, and restores system symbolic hotkeys and global registrations.
    public func endRecording(for target: DeckHotkeyTarget? = nil) {
        if let target, let active = activeRecordingTarget, active != target {
            return
        }
        if target != nil, activeRecordingTarget == nil, !isRecordingSuspended, !hasInstalledKeyDownMonitor {
            return
        }
        tearDownRecordingSession(restoreRegistrations: true)
    }

    /// Temporarily suspends or restores Carbon registrations and macOS system symbolic hotkeys.
    public func setRecordingSuspended(_ suspended: Bool) {
        if suspended {
            guard !isRecordingSuspended else { return }
            isRecordingSuspended = true
            unregisterAll()
            backend.suspendSystemSymbolicHotKeys()
        } else {
            tearDownRecordingSession(restoreRegistrations: true)
        }
    }

    private func tearDownRecordingSession(restoreRegistrations: Bool) {
        if hasInstalledKeyDownMonitor {
            backend.removeKeyDownMonitor()
            hasInstalledKeyDownMonitor = false
        }
        activeRecordingCommitHandler = nil
        activeRecordingTarget = nil
        recordingRejection = nil

        let wasSuspended = isRecordingSuspended
        isRecordingSuspended = false
        if wasSuspended {
            backend.resumeSystemSymbolicHotKeys()
        }

        guard restoreRegistrations, wasSuspended else { return }
        let existingIssues = issuesByTarget
        sync()
        if !existingIssues.isEmpty {
            var merged = issuesByTarget
            for (issueTarget, issue) in existingIssues where merged[issueTarget] == nil {
                merged[issueTarget] = issue
            }
            issuesByTarget = merged
        }
    }

    private func handleRecordedKeyEvent(
        _ event: HotkeyRecordedKeyEvent,
        for expectedTarget: DeckHotkeyTarget
    ) -> Bool {
        guard activeRecordingTarget == expectedTarget else { return false }

        switch HotkeyShortcut.evaluateRecording(event) {
        case .ignoreModifierOnly:
            return true
        case .cancelRecording:
            endRecording(for: expectedTarget)
            return true
        case .clearBinding:
            commitRecordedShortcut(nil, for: expectedTarget)
            return true
        case .rejected(let reason):
            recordingRejection = HotkeyRecordingRejection(target: expectedTarget, message: reason)
            return true
        case .accepted(let shortcut):
            commitRecordedShortcut(shortcut, for: expectedTarget)
            return true
        }
    }

    private func commitRecordedShortcut(_ shortcut: HotkeyShortcut?, for target: DeckHotkeyTarget) {
        let onCommit = activeRecordingCommitHandler
        let previousOtherIssues = issuesByTarget.filter { $0.key != target }

        tearDownRecordingSession(restoreRegistrations: false)

        let outcome = bind(shortcut, to: target)
        if case .rejected(let conflict) = outcome, !conflict.isCarbonRegistrationFailure {
            sync(preservingIssueFor: target, issue: conflict)
        }

        if !previousOtherIssues.isEmpty {
            var merged = issuesByTarget
            for (otherTarget, issue) in previousOtherIssues where merged[otherTarget] == nil {
                merged[otherTarget] = issue
            }
            issuesByTarget = merged
        }

        onCommit?(shortcut, outcome)
        onRecordingCommitted?(target, shortcut, outcome)
    }

    public func title(for target: DeckHotkeyTarget) -> String {
        switch target {
        case .attentionQueue:
            return "下一条待处理"
        case .quickSwitcher:
            return "搜索会话"
        case .toggleDashboard:
            return "控制台"
        case .anchor(let id):
            let label = store.preferences.anchors.first(where: { $0.id == id })?.label
            return label.map { "快捷入口 · \($0)" } ?? "快捷入口"
        case .t3Sidebar(digit: let digit):
            return "T3 侧边栏 ⌘\(digit)"
        case .t3HostCommand(let id):
            let cmdTitle = store.preferences.commands.first(where: { $0.id == id })?.title
            return cmdTitle.map { "T3 命令 · \($0)" } ?? "T3 命令"
        }
    }

    public func currentShortcut(for target: DeckHotkeyTarget) -> HotkeyShortcut? {
        store.preferences.shortcut(for: target)
    }

    public func allConfiguredBindings(includingDisabledT3: Bool = true) -> [(DeckHotkeyTarget, HotkeyShortcut)] {
        store.preferences.configuredShortcuts(includeT3: includingDisabledT3 || store.isT3Enabled)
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

        let symbolicMatches = backend.enabledSymbolicHotKeys()
        if symbolicMatches.contains(where: { $0.enabled && $0.combo == combo }) {
            return .systemSymbolicHotKey(
                description: "该快捷键（\(shortcut.displayString)）已被 macOS 系统快捷键占用，请在系统设置中关闭或更换其他按键。"
            )
        }

        return nil
    }

    private func withSuppressedSync<T>(_ body: () -> T) -> T {
        suppressSyncDepth += 1
        defer { suppressSyncDepth -= 1 }
        return body()
    }

    @discardableResult
    public func bind(_ shortcut: HotkeyShortcut?, to target: DeckHotkeyTarget) -> HotkeyBindOutcome {
        let targetTitle = title(for: target)
        if recordingRejection?.target == target {
            recordingRejection = nil
        }

        guard let shortcut else {
            issuesByTarget.removeValue(forKey: target)
            withSuppressedSync {
                applyShortcutInPreferences(nil, for: target)
            }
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
        withSuppressedSync {
            if !store.preferences.globalHotkeys {
                _ = store.edit(.hotkeys(true))
            }
            applyShortcutInPreferences(shortcut, for: target)
        }
        issuesByTarget.removeValue(forKey: target)
        sync()

        if let registrationIssue = issuesByTarget[target] {
            // Revert un-registrable binding so failed shortcut isn't persisted as active, while retaining the error badge
            withSuppressedSync {
                applyShortcutInPreferences(previousShortcut, for: target)
            }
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
        _ = store.edit(.setHotkey(target, shortcut))
    }

    /// Synchronizes desired active shortcuts against the platform backend, unregistering removed/disabled keys
    /// and recording per-target Layer 3 Carbon registration failures (`-9878`, `-9868`, etc.).
    public func sync(
        preservingIssueFor preservedTarget: DeckHotkeyTarget? = nil,
        issue preservedIssue: HotkeyConflictKind? = nil
    ) {
        guard suppressSyncDepth == 0 else { return }
        syncExecutionCount += 1
        guard !isRecordingSuspended else {
            unregisterAll()
            if let preservedTarget, let preservedIssue {
                issuesByTarget[preservedTarget] = preservedIssue
            }
            return
        }
        guard store.preferences.globalHotkeys else {
            unregisterAll()
            var preserved: [DeckHotkeyTarget: HotkeyConflictKind] = [:]
            if let preservedTarget, let preservedIssue {
                preserved[preservedTarget] = preservedIssue
            }
            issuesByTarget = preserved
            store.hotkeyMessage = preservedIssue?.message ?? "快捷键已暂停，原有绑定已保留。"
            return
        }

        let desiredList = allConfiguredBindings(includingDisabledT3: false)
        let desiredMap = Dictionary(uniqueKeysWithValues: desiredList)

        // 1. Unregister any removed or disabled targets
        let currentTargets = Array(tokenByTarget.keys)
        for existingTarget in currentTargets where desiredMap[existingTarget] == nil {
            if let token = tokenByTarget.removeValue(forKey: existingTarget) {
                backend.unregisterHotKey(token: token)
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
                backend.unregisterHotKey(token: existingToken)
                comboByToken.removeValue(forKey: existingToken)
                activeTargetsByToken.removeValue(forKey: existingToken)
            }

            let token = allocateToken()
            let status = backend.registerHotKey(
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
        backend.unregisterAll()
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
            message = "其他应用正在使用 \(shortcut.displayString)，请换一个快捷键（\(code)）。"
        } else if code == -9868 || status == OSStatus(eventHotKeyInvalidErr) {
            message = "系统不支持 \(shortcut.displayString)，请在 HIVE 中改为 F13–F20（\(code)）。"
        } else {
            message = "注册失败：无法注册快捷键 \(shortcut.displayString)（错误码 \(code)）。"
        }
        return .carbonRegistrationFailed(status: code, message: message)
    }

    private func updateSummaryMessage(desiredCount: Int) {
        let activeCount = activeTargetsByToken.count
        if desiredCount == 0 {
            store.hotkeyMessage = "尚未绑定快捷键。"
        } else if issuesByTarget.isEmpty {
            store.hotkeyMessage = "已有 \(activeCount) 个快捷键生效。"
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
        case .anchor(let id):
            store.triggerAnchor(id: id)
        case .t3Sidebar(digit: let digit):
            store.triggerT3SidebarShortcut(digit)
        case .t3HostCommand(let commandID):
            if store.triggerT3HostCommandShortcut(id: commandID),
               let intent = store.intent {
                onPresentCommandConfirmation?(intent)
            }
        }
    }
}
