import AppKit
import Carbon.HIToolbox
import Foundation
import Made90Lighting

/// Carbon-compatible modifier bitmask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
/// An empty set (`rawValue == 0`) represents a bare single-key shortcut (such as `F13–F20`).
public struct HotkeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue & Self.allSupportedMask
    }

    public static let command = HotkeyModifiers(rawValue: UInt32(cmdKey))
    public static let shift = HotkeyModifiers(rawValue: UInt32(shiftKey))
    public static let option = HotkeyModifiers(rawValue: UInt32(optionKey))
    public static let control = HotkeyModifiers(rawValue: UInt32(controlKey))

    private static let allSupportedMask: UInt32 = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    public static let allSupported: HotkeyModifiers = [.control, .option, .shift, .command]

    public init(carbonModifiers: UInt32) {
        self.init(rawValue: carbonModifiers)
    }

    public init(eventFlags: NSEvent.ModifierFlags) {
        var bits: UInt32 = 0
        if eventFlags.contains(.control) { bits |= UInt32(controlKey) }
        if eventFlags.contains(.option) { bits |= UInt32(optionKey) }
        if eventFlags.contains(.shift) { bits |= UInt32(shiftKey) }
        if eventFlags.contains(.command) { bits |= UInt32(cmdKey) }
        self.init(rawValue: bits)
    }

    public var carbonModifiers: UInt32 {
        rawValue & Self.allSupportedMask
    }

    public var hasCommandOrAltOrCtrl: Bool {
        !intersection([.control, .option, .command]).isEmpty
    }

    public var displaySymbols: String {
        var out = ""
        if contains(.control) { out.append("⌃") }
        if contains(.option) { out.append("⌥") }
        if contains(.shift) { out.append("⇧") }
        if contains(.command) { out.append("⌘") }
        return out
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(UInt32.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(carbonModifiers)
    }
}

/// Physical Carbon registration tuple (`(keyCode, carbonModifiers)`).
public struct HotkeyKeyCombo: Equatable, Hashable, Comparable, Sendable {
    public let keyCode: UInt16
    public let carbonModifiers: UInt32

    public init(keyCode: UInt16, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & HotkeyModifiers.allSupported.carbonModifiers
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.keyCode != rhs.keyCode { return lhs.keyCode < rhs.keyCode }
        return lhs.carbonModifiers < rhs.carbonModifiers
    }
}

public enum HotkeyRecordingDecision: Equatable, Sendable {
    case ignoreModifierOnly
    case cancelRecording
    case clearBinding
    case accepted(HotkeyShortcut)
    case rejected(String)
}

/// Platform-neutral keyDown value delivered from `HotkeyPlatformBackend` into `HotkeyCenter` during recording,
/// keeping the recording state machine completely decoupled from AppKit `NSEvent` construction.
public struct HotkeyRecordedKeyEvent: Equatable, Hashable, Sendable {
    public let keyCode: UInt16
    public let modifierFlags: HotkeyModifiers
    public let charactersIgnoringModifiers: String?
    public let specialFunctionNumber: Int?

    public init(
        keyCode: UInt16,
        modifierFlags: HotkeyModifiers = [],
        charactersIgnoringModifiers: String? = nil,
        specialFunctionNumber: Int? = nil
    ) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.specialFunctionNumber = specialFunctionNumber
            ?? Self.extractSpecialFunctionNumber(from: charactersIgnoringModifiers)
    }

    public init(event: NSEvent) {
        self.init(
            keyCode: event.keyCode,
            modifierFlags: HotkeyModifiers(eventFlags: event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            specialFunctionNumber: HotkeyShortcut.extractSpecialFunctionNumber(from: event)
        )
    }

    public static func extractSpecialFunctionNumber(from charactersIgnoringModifiers: String?) -> Int? {
        guard let scalar = charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        let raw = Int(scalar.value)
        let f1Raw = NSEvent.SpecialKey.f1.rawValue
        let f35Raw = NSEvent.SpecialKey.f35.rawValue
        guard raw >= f1Raw && raw <= f35Raw else { return nil }
        return (raw - f1Raw) + 1
    }
}

/// User-recorded global shortcut supporting both modifier combos and bare function/numpad single keys (`F13–F20`, etc.).
public struct HotkeyShortcut: Codable, Equatable, Hashable, Sendable {
    public static let maxSupportedCarbonKeyCode: UInt16 = 0x7E

    public var keyCode: UInt16
    public var modifiers: HotkeyModifiers
    /// Optional function key number (`1...35`) captured from `NSEvent.specialKey`, preserving labels
    /// such as `F21–F24` when an external remapper maps them onto a valid virtual keycode (`<= 0x7E`).
    public var specialFunctionNumber: Int?

    public init(
        keyCode: UInt16,
        modifiers: HotkeyModifiers = [],
        specialFunctionNumber: Int? = nil
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.specialFunctionNumber = specialFunctionNumber ?? Self.functionNumber(forKeyCode: keyCode)
    }

    public var combo: HotkeyKeyCombo {
        HotkeyKeyCombo(keyCode: keyCode, carbonModifiers: modifiers.carbonModifiers)
    }

    /// Physical `Made90Key` inferred directly when `modifiers.isEmpty` (bare single-key bindings) and `keyCode`
    /// corresponds to an un-remapped switch on MADE90's 97-key layout.
    /// Returns `nil` for modifier combinations (preventing base typing keys from lighting involuntarily) and for `F13–F24`
    /// (which use an explicit `Made90KeyIndicatorMode.explicit(...)` when mapped via MelGeek HIVE).
    public var inferredMade90Key: Made90Key? {
        guard modifiers.isEmpty else { return nil }
        return Made90Key.defaultPhysicalKey(forMacVirtualKeyCode: keyCode)
    }

    public var displayString: String {
        let keyLabel: String
        if let fn = specialFunctionNumber ?? Self.functionNumber(forKeyCode: keyCode) {
            keyLabel = "F\(fn)"
        } else {
            keyLabel = Self.keyDisplayLabel(for: keyCode)
        }
        return modifiers.displaySymbols + keyLabel
    }

    public static func functionKey(_ number: Int, modifiers: HotkeyModifiers = []) -> HotkeyShortcut? {
        guard let code = functionKeyCode(for: number) else { return nil }
        return HotkeyShortcut(keyCode: code, modifiers: modifiers, specialFunctionNumber: number)
    }

    public static func functionKeyCode(for number: Int) -> UInt16? {
        switch number {
        case 1: UInt16(kVK_F1)   // 0x7A
        case 2: UInt16(kVK_F2)   // 0x78
        case 3: UInt16(kVK_F3)   // 0x63
        case 4: UInt16(kVK_F4)   // 0x76
        case 5: UInt16(kVK_F5)   // 0x60
        case 6: UInt16(kVK_F6)   // 0x61
        case 7: UInt16(kVK_F7)   // 0x62
        case 8: UInt16(kVK_F8)   // 0x64
        case 9: UInt16(kVK_F9)   // 0x65
        case 10: UInt16(kVK_F10) // 0x6D
        case 11: UInt16(kVK_F11) // 0x67
        case 12: UInt16(kVK_F12) // 0x6F
        case 13: UInt16(kVK_F13) // 0x69
        case 14: UInt16(kVK_F14) // 0x6B
        case 15: UInt16(kVK_F15) // 0x71
        case 16: UInt16(kVK_F16) // 0x6A
        case 17: UInt16(kVK_F17) // 0x40
        case 18: UInt16(kVK_F18) // 0x4F
        case 19: UInt16(kVK_F19) // 0x50
        case 20: UInt16(kVK_F20) // 0x5A
        default: nil
        }
    }

    public static func functionNumber(forKeyCode keyCode: UInt16) -> Int? {
        switch Int(keyCode) {
        case kVK_F1: 1
        case kVK_F2: 2
        case kVK_F3: 3
        case kVK_F4: 4
        case kVK_F5: 5
        case kVK_F6: 6
        case kVK_F7: 7
        case kVK_F8: 8
        case kVK_F9: 9
        case kVK_F10: 10
        case kVK_F11: 11
        case kVK_F12: 12
        case kVK_F13: 13
        case kVK_F14: 14
        case kVK_F15: 15
        case kVK_F16: 16
        case kVK_F17: 17
        case kVK_F18: 18
        case kVK_F19: 19
        case kVK_F20: 20
        default: nil
        }
    }

    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand,
             kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            true
        default:
            false
        }
    }

    public static func isNumpadKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3,
             kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7,
             kVK_ANSI_Keypad8, kVK_ANSI_Keypad9, kVK_ANSI_KeypadDecimal,
             kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadClear,
             kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadEnter, kVK_ANSI_KeypadMinus,
             kVK_ANSI_KeypadEquals:
            true
        default:
            false
        }
    }

    public static func extractSpecialFunctionNumber(from event: NSEvent) -> Int? {
        guard let special = event.specialKey else { return nil }
        let raw = special.rawValue
        let f1Raw = NSEvent.SpecialKey.f1.rawValue
        let f35Raw = NSEvent.SpecialKey.f35.rawValue
        guard raw >= f1Raw && raw <= f35Raw else { return nil }
        return (raw - f1Raw) + 1
    }

    public static func evaluateRecording(_ event: HotkeyRecordedKeyEvent) -> HotkeyRecordingDecision {
        evaluateRecording(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            specialFunctionNumber: event.specialFunctionNumber
        )
    }

    public static func evaluateRecording(event: NSEvent) -> HotkeyRecordingDecision {
        evaluateRecording(HotkeyRecordedKeyEvent(event: event))
    }

    public static func evaluateRecording(
        keyCode: UInt16,
        modifiers: HotkeyModifiers,
        specialFunctionNumber: Int? = nil
    ) -> HotkeyRecordingDecision {
        if isModifierKeyCode(keyCode) {
            return .ignoreModifierOnly
        }
        if modifiers.isEmpty {
            if Int(keyCode) == kVK_Escape {
                return .cancelRecording
            }
            if Int(keyCode) == kVK_Delete || Int(keyCode) == kVK_ForwardDelete {
                return .clearBinding
            }
        }
        guard keyCode <= maxSupportedCarbonKeyCode else {
            let hex = String(keyCode, radix: 16, uppercase: true)
            if let fn = specialFunctionNumber, (21...24).contains(fn) {
                return .rejected("无法直接录制 F\(fn)。请在 HIVE 中映射为 F13–F20 后重试。")
            }
            return .rejected("macOS 不支持该按键（0x\(hex)），请尝试 F13–F20。")
        }

        let resolvedFn = specialFunctionNumber ?? functionNumber(forKeyCode: keyCode)
        let isAllowedSingleKey = (resolvedFn != nil) || isNumpadKeyCode(keyCode)

        if !modifiers.hasCommandOrAltOrCtrl {
            guard isAllowedSingleKey else {
                return .rejected("请同时按住 ⌘、⌥ 或 ⌃，或单独使用 F13–F20。")
            }
        }

        return .accepted(
            HotkeyShortcut(
                keyCode: keyCode,
                modifiers: modifiers,
                specialFunctionNumber: resolvedFn
            )
        )
    }

    public static func keyDisplayLabel(for keyCode: UInt16) -> String {
        if let fn = functionNumber(forKeyCode: keyCode) {
            return "F\(fn)"
        }
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Help: return "Help"
        case kVK_ANSI_Keypad0: return "Num0"
        case kVK_ANSI_Keypad1: return "Num1"
        case kVK_ANSI_Keypad2: return "Num2"
        case kVK_ANSI_Keypad3: return "Num3"
        case kVK_ANSI_Keypad4: return "Num4"
        case kVK_ANSI_Keypad5: return "Num5"
        case kVK_ANSI_Keypad6: return "Num6"
        case kVK_ANSI_Keypad7: return "Num7"
        case kVK_ANSI_Keypad8: return "Num8"
        case kVK_ANSI_Keypad9: return "Num9"
        case kVK_ANSI_KeypadDecimal: return "Num."
        case kVK_ANSI_KeypadMultiply: return "Num*"
        case kVK_ANSI_KeypadPlus: return "Num+"
        case kVK_ANSI_KeypadClear: return "NumClear"
        case kVK_ANSI_KeypadDivide: return "Num/"
        case kVK_ANSI_KeypadEnter: return "Num↩"
        case kVK_ANSI_KeypadMinus: return "Num-"
        case kVK_ANSI_KeypadEquals: return "Num="
        default:
            return String(format: "Key(0x%02X)", keyCode)
        }
    }
}

/// Explicit 3-way MADE90 97-key indicator assignment for an Attention Queue trigger or Spatial Anchor:
/// - `.automatic`: infer physical key ONLY for bare single-key shortcuts (`modifiers.isEmpty`); modifier combos stay dark
/// - `.disabled`: explicit `"不点亮按键"` opt-out (keeps the switch on quiet background even for bare single-key bindings)
/// - `.explicit(Made90Key)`: light the chosen physical switch (e.g. when MelGeek HIVE remaps a physical key to `F13–F20`)
public enum Made90KeyIndicatorMode: Equatable, Hashable, Sendable {
    case automatic
    case disabled
    case explicit(Made90Key)

    public var explicitKey: Made90Key? {
        if case .explicit(let key) = self { return key }
        return nil
    }

    public func resolve(for shortcut: HotkeyShortcut?) -> Made90Key? {
        switch self {
        case .disabled:
            return nil
        case .explicit(let key):
            return key
        case .automatic:
            return shortcut?.inferredMade90Key
        }
    }
}

/// Constant, non-drifting spatial Anchor pointing to a workspace directory or a pinned Session (`0…N` configurable).
public struct DeckAnchor: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Target: Codable, Equatable, Hashable, Sendable {
        case workspace(path: String, preferredHost: DeckHostKind)
        case session(sessionId: String, titleHint: String?)

        private enum CodingKeys: String, CodingKey {
            case kind
            case path
            case preferredHost
            case sessionId
            case titleHint
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try container.decode(String.self, forKey: .kind)
            switch kind {
            case "workspace":
                let path = try container.decode(String.self, forKey: .path)
                let host = try container.decodeIfPresent(DeckHostKind.self, forKey: .preferredHost) ?? .t3
                self = .workspace(path: DeckProject.normalizePath(path), preferredHost: host)
            case "session":
                let sid = try container.decode(String.self, forKey: .sessionId)
                let hint = try container.decodeIfPresent(String.self, forKey: .titleHint)
                self = .session(sessionId: sid, titleHint: hint)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .kind,
                    in: container,
                    debugDescription: "Unknown DeckAnchor.Target kind: \(kind)"
                )
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .workspace(let path, let preferredHost):
                try container.encode("workspace", forKey: .kind)
                try container.encode(DeckProject.normalizePath(path), forKey: .path)
                try container.encode(preferredHost, forKey: .preferredHost)
            case .session(let sessionId, let titleHint):
                try container.encode("session", forKey: .kind)
                try container.encode(sessionId, forKey: .sessionId)
                try container.encodeIfPresent(titleHint, forKey: .titleHint)
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case target
        case shortcut
        case made90IndicatorKey
        case made90IndicatorMode
    }

    public var id: UUID
    public var label: String
    public var target: Target
    public var shortcut: HotkeyShortcut?
    public var indicatorKeyMode: Made90KeyIndicatorMode

    public var made90IndicatorKey: Made90Key? {
        get { indicatorKeyMode.explicitKey }
        set {
            if let newValue {
                indicatorKeyMode = .explicit(newValue)
            } else if case .explicit = indicatorKeyMode {
                indicatorKeyMode = .automatic
            }
        }
    }

    public init(
        id: UUID = UUID(),
        label: String,
        target: Target,
        shortcut: HotkeyShortcut? = nil,
        made90IndicatorKey: Made90Key? = nil,
        indicatorKeyMode: Made90KeyIndicatorMode? = nil
    ) {
        self.id = id
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            switch target {
            case .workspace(let path, _):
                let name = URL(fileURLWithPath: path).lastPathComponent
                self.label = name.isEmpty ? path : name
            case .session(let sid, let hint):
                self.label = hint?.nonEmptyTrimmed ?? sid
            }
        } else {
            self.label = trimmed
        }
        self.target = target
        self.shortcut = shortcut
        if let indicatorKeyMode {
            self.indicatorKeyMode = indicatorKeyMode
        } else if let made90IndicatorKey {
            self.indicatorKeyMode = .explicit(made90IndicatorKey)
        } else {
            self.indicatorKeyMode = .automatic
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        let decodedTarget = try container.decode(Target.self, forKey: .target)
        let decodedShortcut = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .shortcut)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .made90IndicatorMode)
        let explicitKey = try container.decodeIfPresent(Made90Key.self, forKey: .made90IndicatorKey)
        let mode: Made90KeyIndicatorMode
        if rawMode == "disabled" {
            mode = .disabled
        } else if let explicitKey {
            mode = .explicit(explicitKey)
        } else {
            mode = .automatic
        }
        self.init(
            id: decodedID,
            label: decodedLabel,
            target: decodedTarget,
            shortcut: decodedShortcut,
            indicatorKeyMode: mode
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(target, forKey: .target)
        try container.encodeIfPresent(shortcut, forKey: .shortcut)
        switch indicatorKeyMode {
        case .automatic:
            break
        case .disabled:
            try container.encode("disabled", forKey: .made90IndicatorMode)
        case .explicit(let key):
            try container.encode("explicit", forKey: .made90IndicatorMode)
            try container.encode(key, forKey: .made90IndicatorKey)
        }
    }

    public var resolvedMade90Key: Made90Key? {
        indicatorKeyMode.resolve(for: shortcut)
    }

    public var targetSummary: String {
        switch target {
        case .workspace(let path, let host):
            return "\(path) · 空工作区通过 \(host.displayName) 打开"
        case .session(let sessionId, let hint):
            if let hint = hint?.nonEmptyTrimmed {
                return "\(hint) (\(sessionId))"
            }
            return sessionId
        }
    }

    public func matches(_ session: DeckSession) -> Bool {
        DeckAnchorMatcher().matches(self, session)
    }
}

/// One snapshot or search pass can compare many Anchors with the same paths.
/// Keep normalization local to the pass so edits and moves take effect immediately.
final class DeckAnchorMatcher {
    private var paths: [String: String] = [:]

    private func normalized(_ path: String) -> String {
        if let cached = paths[path] { return cached }
        let value = DeckProject.normalizePath(path)
        paths[path] = value
        return value
    }

    func matches(_ anchor: DeckAnchor, _ session: DeckSession) -> Bool {
        switch anchor.target {
        case .workspace(let path, _):
            let root = normalized(path)
            guard !root.isEmpty else { return false }
            func contains(_ raw: String?) -> Bool {
                guard let raw else { return false }
                let candidate = normalized(raw)
                return candidate == root || (root != "/" && candidate.hasPrefix(root + "/"))
            }
            if contains(session.workspaceRoot) || contains(session.cwd) || contains(session.project.path) {
                return true
            }
            return session.host.workspacePaths.contains(where: contains)
        case .session(let sessionId, _):
            return session.id == sessionId || session.nativeSessionId == sessionId
        }
    }
}

/// Identifies any bindable global hotkey target in AgentDeck.
public enum DeckHotkeyTarget: Hashable, Sendable, Identifiable {
    case attentionQueue
    case quickSwitcher
    case toggleDashboard
    case anchor(UUID)
    case t3Sidebar(digit: Int)
    case t3HostCommand(UUID)

    public var id: String {
        switch self {
        case .attentionQueue: "attention-queue"
        case .quickSwitcher: "quick-switcher"
        case .toggleDashboard: "toggle-dashboard"
        case .anchor(let id): "anchor:\(id.uuidString)"
        case .t3Sidebar(digit: let digit): "t3-sidebar:\(digit)"
        case .t3HostCommand(let id): "t3-command:\(id.uuidString)"
        }
    }

    public var requiresT3Integration: Bool {
        switch self {
        case .t3Sidebar, .t3HostCommand:
            true
        case .attentionQueue, .quickSwitcher, .toggleDashboard, .anchor:
            false
        }
    }
}

/// User-recorded global hotkey bindings persisted in `preferences.json`.
/// Ships with ZERO pre-occupied fixed shortcuts by default.
public struct DeckHotkeyBindings: Codable, Equatable, Sendable {
    public var attentionQueue: HotkeyShortcut?
    public var attentionQueueIndicatorMode: Made90KeyIndicatorMode
    public var quickSwitcher: HotkeyShortcut?
    public var toggleDashboard: HotkeyShortcut?
    public var t3Sidebar: [Int: HotkeyShortcut]
    public var t3Commands: [UUID: HotkeyShortcut]

    public var attentionQueueIndicatorKey: Made90Key? {
        get { attentionQueueIndicatorMode.explicitKey }
        set {
            if let newValue {
                attentionQueueIndicatorMode = .explicit(newValue)
            } else if case .explicit = attentionQueueIndicatorMode {
                attentionQueueIndicatorMode = .automatic
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case attentionQueue
        case attentionQueueIndicatorKey
        case attentionQueueIndicatorMode
        case quickSwitcher
        case toggleDashboard
        case t3Sidebar
        case t3Commands
    }

    public init(
        attentionQueue: HotkeyShortcut? = nil,
        attentionQueueIndicatorKey: Made90Key? = nil,
        attentionQueueIndicatorMode: Made90KeyIndicatorMode? = nil,
        quickSwitcher: HotkeyShortcut? = nil,
        toggleDashboard: HotkeyShortcut? = nil,
        t3Sidebar: [Int: HotkeyShortcut] = [:],
        t3Commands: [UUID: HotkeyShortcut] = [:]
    ) {
        self.attentionQueue = attentionQueue
        if let attentionQueueIndicatorMode {
            self.attentionQueueIndicatorMode = attentionQueueIndicatorMode
        } else if let attentionQueueIndicatorKey {
            self.attentionQueueIndicatorMode = .explicit(attentionQueueIndicatorKey)
        } else {
            self.attentionQueueIndicatorMode = .automatic
        }
        self.quickSwitcher = quickSwitcher
        self.toggleDashboard = toggleDashboard
        self.t3Sidebar = t3Sidebar.filter { (1...9).contains($0.key) }
        self.t3Commands = t3Commands
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        attentionQueue = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .attentionQueue)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .attentionQueueIndicatorMode)
        let explicitKey = try container.decodeIfPresent(Made90Key.self, forKey: .attentionQueueIndicatorKey)
        if rawMode == "disabled" {
            attentionQueueIndicatorMode = .disabled
        } else if let explicitKey {
            attentionQueueIndicatorMode = .explicit(explicitKey)
        } else {
            attentionQueueIndicatorMode = .automatic
        }
        quickSwitcher = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .quickSwitcher)
        toggleDashboard = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .toggleDashboard)

        let rawSidebar = try container.decodeIfPresent([String: HotkeyShortcut].self, forKey: .t3Sidebar) ?? [:]
        var parsedSidebar: [Int: HotkeyShortcut] = [:]
        for (rawDigit, shortcut) in rawSidebar {
            if let digit = Int(rawDigit), (1...9).contains(digit) {
                parsedSidebar[digit] = shortcut
            }
        }
        t3Sidebar = parsedSidebar

        let rawCommands = try container.decodeIfPresent([String: HotkeyShortcut].self, forKey: .t3Commands) ?? [:]
        var parsedCommands: [UUID: HotkeyShortcut] = [:]
        for (rawID, shortcut) in rawCommands {
            if let id = UUID(uuidString: rawID) {
                parsedCommands[id] = shortcut
            }
        }
        t3Commands = parsedCommands
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(attentionQueue, forKey: .attentionQueue)
        switch attentionQueueIndicatorMode {
        case .automatic:
            break
        case .disabled:
            try container.encode("disabled", forKey: .attentionQueueIndicatorMode)
        case .explicit(let key):
            try container.encode("explicit", forKey: .attentionQueueIndicatorMode)
            try container.encode(key, forKey: .attentionQueueIndicatorKey)
        }
        try container.encodeIfPresent(quickSwitcher, forKey: .quickSwitcher)
        try container.encodeIfPresent(toggleDashboard, forKey: .toggleDashboard)

        var encodedSidebar: [String: HotkeyShortcut] = [:]
        for (digit, shortcut) in t3Sidebar where (1...9).contains(digit) {
            encodedSidebar[String(digit)] = shortcut
        }
        try container.encode(encodedSidebar, forKey: .t3Sidebar)

        var encodedCommands: [String: HotkeyShortcut] = [:]
        for (id, shortcut) in t3Commands {
            encodedCommands[id.uuidString] = shortcut
        }
        try container.encode(encodedCommands, forKey: .t3Commands)
    }

    public var isEmpty: Bool {
        attentionQueue == nil
            && quickSwitcher == nil
            && toggleDashboard == nil
            && t3Sidebar.isEmpty
            && t3Commands.isEmpty
    }

    public var hasAnyT3SidebarShortcut: Bool {
        !t3Sidebar.isEmpty
    }

    public var resolvedAttentionIndicatorKey: Made90Key? {
        attentionQueueIndicatorMode.resolve(for: attentionQueue)
    }
}
