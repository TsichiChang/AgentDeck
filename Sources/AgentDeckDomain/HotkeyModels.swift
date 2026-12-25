import Foundation

/// Pure-Foundation macOS Carbon modifier bitmask & virtual keycode constants
/// keeping `AgentDeckDomain` strictly free of `AppKit` and `Carbon.HIToolbox`.
private enum MacVirtualKeyConstants {
    // Carbon EventModifiers bitmasks
    static let cmdKeyMask: UInt32 = 0x0100
    static let shiftKeyMask: UInt32 = 0x0200
    static let optionKeyMask: UInt32 = 0x0800
    static let controlKeyMask: UInt32 = 0x1000

    // Unicode Private Use Area function key scalar bounds (`NSEvent.SpecialKey.f1...f35`)
    static let f1ScalarRaw: Int = 0xF704
    static let f35ScalarRaw: Int = 0xF726

    // Virtual key codes (`kVK_*`)
    static let ansiA: UInt16 = 0x00
    static let ansiS: UInt16 = 0x01
    static let ansiD: UInt16 = 0x02
    static let ansiF: UInt16 = 0x03
    static let ansiH: UInt16 = 0x04
    static let ansiG: UInt16 = 0x05
    static let ansiZ: UInt16 = 0x06
    static let ansiX: UInt16 = 0x07
    static let ansiC: UInt16 = 0x08
    static let ansiV: UInt16 = 0x09
    static let ansiB: UInt16 = 0x0B
    static let ansiQ: UInt16 = 0x0C
    static let ansiW: UInt16 = 0x0D
    static let ansiE: UInt16 = 0x0E
    static let ansiR: UInt16 = 0x0F
    static let ansiY: UInt16 = 0x10
    static let ansiT: UInt16 = 0x11
    static let ansi1: UInt16 = 0x12
    static let ansi2: UInt16 = 0x13
    static let ansi3: UInt16 = 0x14
    static let ansi4: UInt16 = 0x15
    static let ansi6: UInt16 = 0x16
    static let ansi5: UInt16 = 0x17
    static let ansiEqual: UInt16 = 0x18
    static let ansi9: UInt16 = 0x19
    static let ansi7: UInt16 = 0x1A
    static let ansiMinus: UInt16 = 0x1B
    static let ansi8: UInt16 = 0x1C
    static let ansi0: UInt16 = 0x1D
    static let ansiRightBracket: UInt16 = 0x1E
    static let ansiO: UInt16 = 0x1F
    static let ansiU: UInt16 = 0x20
    static let ansiLeftBracket: UInt16 = 0x21
    static let ansiI: UInt16 = 0x22
    static let ansiP: UInt16 = 0x23
    static let returnKey: UInt16 = 0x24
    static let ansiL: UInt16 = 0x25
    static let ansiJ: UInt16 = 0x26
    static let ansiQuote: UInt16 = 0x27
    static let ansiK: UInt16 = 0x28
    static let ansiSemicolon: UInt16 = 0x29
    static let ansiBackslash: UInt16 = 0x2A
    static let ansiComma: UInt16 = 0x2B
    static let ansiSlash: UInt16 = 0x2C
    static let ansiN: UInt16 = 0x2D
    static let ansiM: UInt16 = 0x2E
    static let ansiPeriod: UInt16 = 0x2F
    static let tab: UInt16 = 0x30
    static let space: UInt16 = 0x31
    static let ansiGrave: UInt16 = 0x32
    static let delete: UInt16 = 0x33
    static let escape: UInt16 = 0x35
    static let rightCommand: UInt16 = 0x36
    static let command: UInt16 = 0x37
    static let shift: UInt16 = 0x38
    static let capsLock: UInt16 = 0x39
    static let option: UInt16 = 0x3A
    static let control: UInt16 = 0x3B
    static let rightShift: UInt16 = 0x3C
    static let rightOption: UInt16 = 0x3D
    static let rightControl: UInt16 = 0x3E
    static let function: UInt16 = 0x3F
    static let f17: UInt16 = 0x40
    static let keypadDecimal: UInt16 = 0x41
    static let keypadMultiply: UInt16 = 0x43
    static let keypadPlus: UInt16 = 0x45
    static let keypadClear: UInt16 = 0x47
    static let keypadDivide: UInt16 = 0x4B
    static let keypadEnter: UInt16 = 0x4C
    static let keypadMinus: UInt16 = 0x4E
    static let f18: UInt16 = 0x4F
    static let f19: UInt16 = 0x50
    static let keypadEquals: UInt16 = 0x51
    static let keypad0: UInt16 = 0x52
    static let keypad1: UInt16 = 0x53
    static let keypad2: UInt16 = 0x54
    static let keypad3: UInt16 = 0x55
    static let keypad4: UInt16 = 0x56
    static let keypad5: UInt16 = 0x57
    static let keypad6: UInt16 = 0x58
    static let keypad7: UInt16 = 0x59
    static let f20: UInt16 = 0x5A
    static let keypad8: UInt16 = 0x5B
    static let keypad9: UInt16 = 0x5C
    static let f5: UInt16 = 0x60
    static let f6: UInt16 = 0x61
    static let f7: UInt16 = 0x62
    static let f3: UInt16 = 0x63
    static let f8: UInt16 = 0x64
    static let f9: UInt16 = 0x65
    static let f11: UInt16 = 0x67
    static let f13: UInt16 = 0x69
    static let f16: UInt16 = 0x6A
    static let f14: UInt16 = 0x6B
    static let f10: UInt16 = 0x6D
    static let f12: UInt16 = 0x6F
    static let f15: UInt16 = 0x71
    static let help: UInt16 = 0x72
    static let home: UInt16 = 0x73
    static let pageUp: UInt16 = 0x74
    static let forwardDelete: UInt16 = 0x75
    static let f4: UInt16 = 0x76
    static let end: UInt16 = 0x77
    static let f2: UInt16 = 0x78
    static let pageDown: UInt16 = 0x79
    static let f1: UInt16 = 0x7A
    static let leftArrow: UInt16 = 0x7B
    static let rightArrow: UInt16 = 0x7C
    static let downArrow: UInt16 = 0x7D
    static let upArrow: UInt16 = 0x7E
}

/// Carbon-compatible modifier bitmask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
/// An empty set (`rawValue == 0`) represents a bare single-key shortcut (such as `F13–F20`).
public struct HotkeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue & Self.allSupportedMask
    }

    public static let command = HotkeyModifiers(rawValue: MacVirtualKeyConstants.cmdKeyMask)
    public static let shift = HotkeyModifiers(rawValue: MacVirtualKeyConstants.shiftKeyMask)
    public static let option = HotkeyModifiers(rawValue: MacVirtualKeyConstants.optionKeyMask)
    public static let control = HotkeyModifiers(rawValue: MacVirtualKeyConstants.controlKeyMask)

    private static let allSupportedMask: UInt32 =
        MacVirtualKeyConstants.cmdKeyMask
        | MacVirtualKeyConstants.shiftKeyMask
        | MacVirtualKeyConstants.optionKeyMask
        | MacVirtualKeyConstants.controlKeyMask
    public static let allSupported: HotkeyModifiers = [.control, .option, .shift, .command]

    public init(carbonModifiers: UInt32) {
        self.init(rawValue: carbonModifiers)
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

    public static func extractSpecialFunctionNumber(from charactersIgnoringModifiers: String?) -> Int? {
        guard let scalar = charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        let raw = Int(scalar.value)
        guard raw >= MacVirtualKeyConstants.f1ScalarRaw && raw <= MacVirtualKeyConstants.f35ScalarRaw else { return nil }
        return (raw - MacVirtualKeyConstants.f1ScalarRaw) + 1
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

    /// Logical `DeckKeyCode` inferred directly when `modifiers.isEmpty` (bare single-key bindings) and `keyCode`
    /// corresponds to an un-remapped switch on a standard 97-key layout.
    /// Returns `nil` for modifier combinations (preventing base typing keys from lighting involuntarily) and for `F13–F24`
    /// (which use an explicit `DeckKeyIndicatorMode.explicit(...)` when remapped).
    public var inferredKeyCode: DeckKeyCode? {
        guard modifiers.isEmpty else { return nil }
        return DeckKeyCode.defaultLogicalKey(forMacVirtualKeyCode: keyCode)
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
        case 1: MacVirtualKeyConstants.f1
        case 2: MacVirtualKeyConstants.f2
        case 3: MacVirtualKeyConstants.f3
        case 4: MacVirtualKeyConstants.f4
        case 5: MacVirtualKeyConstants.f5
        case 6: MacVirtualKeyConstants.f6
        case 7: MacVirtualKeyConstants.f7
        case 8: MacVirtualKeyConstants.f8
        case 9: MacVirtualKeyConstants.f9
        case 10: MacVirtualKeyConstants.f10
        case 11: MacVirtualKeyConstants.f11
        case 12: MacVirtualKeyConstants.f12
        case 13: MacVirtualKeyConstants.f13
        case 14: MacVirtualKeyConstants.f14
        case 15: MacVirtualKeyConstants.f15
        case 16: MacVirtualKeyConstants.f16
        case 17: MacVirtualKeyConstants.f17
        case 18: MacVirtualKeyConstants.f18
        case 19: MacVirtualKeyConstants.f19
        case 20: MacVirtualKeyConstants.f20
        default: nil
        }
    }

    public static func functionNumber(forKeyCode keyCode: UInt16) -> Int? {
        switch keyCode {
        case MacVirtualKeyConstants.f1: 1
        case MacVirtualKeyConstants.f2: 2
        case MacVirtualKeyConstants.f3: 3
        case MacVirtualKeyConstants.f4: 4
        case MacVirtualKeyConstants.f5: 5
        case MacVirtualKeyConstants.f6: 6
        case MacVirtualKeyConstants.f7: 7
        case MacVirtualKeyConstants.f8: 8
        case MacVirtualKeyConstants.f9: 9
        case MacVirtualKeyConstants.f10: 10
        case MacVirtualKeyConstants.f11: 11
        case MacVirtualKeyConstants.f12: 12
        case MacVirtualKeyConstants.f13: 13
        case MacVirtualKeyConstants.f14: 14
        case MacVirtualKeyConstants.f15: 15
        case MacVirtualKeyConstants.f16: 16
        case MacVirtualKeyConstants.f17: 17
        case MacVirtualKeyConstants.f18: 18
        case MacVirtualKeyConstants.f19: 19
        case MacVirtualKeyConstants.f20: 20
        default: nil
        }
    }

    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case MacVirtualKeyConstants.command, MacVirtualKeyConstants.rightCommand,
             MacVirtualKeyConstants.shift, MacVirtualKeyConstants.rightShift,
             MacVirtualKeyConstants.option, MacVirtualKeyConstants.rightOption,
             MacVirtualKeyConstants.control, MacVirtualKeyConstants.rightControl,
             MacVirtualKeyConstants.capsLock, MacVirtualKeyConstants.function:
            true
        default:
            false
        }
    }

    public static func isNumpadKeyCode(_ keyCode: UInt16) -> Bool {
        switch keyCode {
        case MacVirtualKeyConstants.keypad0, MacVirtualKeyConstants.keypad1, MacVirtualKeyConstants.keypad2,
             MacVirtualKeyConstants.keypad3, MacVirtualKeyConstants.keypad4, MacVirtualKeyConstants.keypad5,
             MacVirtualKeyConstants.keypad6, MacVirtualKeyConstants.keypad7, MacVirtualKeyConstants.keypad8,
             MacVirtualKeyConstants.keypad9, MacVirtualKeyConstants.keypadDecimal,
             MacVirtualKeyConstants.keypadMultiply, MacVirtualKeyConstants.keypadPlus,
             MacVirtualKeyConstants.keypadClear, MacVirtualKeyConstants.keypadDivide,
             MacVirtualKeyConstants.keypadEnter, MacVirtualKeyConstants.keypadMinus,
             MacVirtualKeyConstants.keypadEquals:
            true
        default:
            false
        }
    }

    public static func evaluateRecording(_ event: HotkeyRecordedKeyEvent) -> HotkeyRecordingDecision {
        evaluateRecording(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            specialFunctionNumber: event.specialFunctionNumber
        )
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
            if keyCode == MacVirtualKeyConstants.escape {
                return .cancelRecording
            }
            if keyCode == MacVirtualKeyConstants.delete || keyCode == MacVirtualKeyConstants.forwardDelete {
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
        switch keyCode {
        case MacVirtualKeyConstants.ansiA: return "A"
        case MacVirtualKeyConstants.ansiB: return "B"
        case MacVirtualKeyConstants.ansiC: return "C"
        case MacVirtualKeyConstants.ansiD: return "D"
        case MacVirtualKeyConstants.ansiE: return "E"
        case MacVirtualKeyConstants.ansiF: return "F"
        case MacVirtualKeyConstants.ansiG: return "G"
        case MacVirtualKeyConstants.ansiH: return "H"
        case MacVirtualKeyConstants.ansiI: return "I"
        case MacVirtualKeyConstants.ansiJ: return "J"
        case MacVirtualKeyConstants.ansiK: return "K"
        case MacVirtualKeyConstants.ansiL: return "L"
        case MacVirtualKeyConstants.ansiM: return "M"
        case MacVirtualKeyConstants.ansiN: return "N"
        case MacVirtualKeyConstants.ansiO: return "O"
        case MacVirtualKeyConstants.ansiP: return "P"
        case MacVirtualKeyConstants.ansiQ: return "Q"
        case MacVirtualKeyConstants.ansiR: return "R"
        case MacVirtualKeyConstants.ansiS: return "S"
        case MacVirtualKeyConstants.ansiT: return "T"
        case MacVirtualKeyConstants.ansiU: return "U"
        case MacVirtualKeyConstants.ansiV: return "V"
        case MacVirtualKeyConstants.ansiW: return "W"
        case MacVirtualKeyConstants.ansiX: return "X"
        case MacVirtualKeyConstants.ansiY: return "Y"
        case MacVirtualKeyConstants.ansiZ: return "Z"
        case MacVirtualKeyConstants.ansi0: return "0"
        case MacVirtualKeyConstants.ansi1: return "1"
        case MacVirtualKeyConstants.ansi2: return "2"
        case MacVirtualKeyConstants.ansi3: return "3"
        case MacVirtualKeyConstants.ansi4: return "4"
        case MacVirtualKeyConstants.ansi5: return "5"
        case MacVirtualKeyConstants.ansi6: return "6"
        case MacVirtualKeyConstants.ansi7: return "7"
        case MacVirtualKeyConstants.ansi8: return "8"
        case MacVirtualKeyConstants.ansi9: return "9"
        case MacVirtualKeyConstants.ansiMinus: return "-"
        case MacVirtualKeyConstants.ansiEqual: return "="
        case MacVirtualKeyConstants.ansiLeftBracket: return "["
        case MacVirtualKeyConstants.ansiRightBracket: return "]"
        case MacVirtualKeyConstants.ansiBackslash: return "\\"
        case MacVirtualKeyConstants.ansiSemicolon: return ";"
        case MacVirtualKeyConstants.ansiQuote: return "'"
        case MacVirtualKeyConstants.ansiComma: return ","
        case MacVirtualKeyConstants.ansiPeriod: return "."
        case MacVirtualKeyConstants.ansiSlash: return "/"
        case MacVirtualKeyConstants.ansiGrave: return "`"
        case MacVirtualKeyConstants.space: return "Space"
        case MacVirtualKeyConstants.returnKey: return "↩"
        case MacVirtualKeyConstants.tab: return "⇥"
        case MacVirtualKeyConstants.delete: return "⌫"
        case MacVirtualKeyConstants.forwardDelete: return "⌦"
        case MacVirtualKeyConstants.escape: return "⎋"
        case MacVirtualKeyConstants.leftArrow: return "←"
        case MacVirtualKeyConstants.rightArrow: return "→"
        case MacVirtualKeyConstants.downArrow: return "↓"
        case MacVirtualKeyConstants.upArrow: return "↑"
        case MacVirtualKeyConstants.home: return "↖"
        case MacVirtualKeyConstants.end: return "↘"
        case MacVirtualKeyConstants.pageUp: return "⇞"
        case MacVirtualKeyConstants.pageDown: return "⇟"
        case MacVirtualKeyConstants.help: return "Help"
        case MacVirtualKeyConstants.keypad0: return "Num0"
        case MacVirtualKeyConstants.keypad1: return "Num1"
        case MacVirtualKeyConstants.keypad2: return "Num2"
        case MacVirtualKeyConstants.keypad3: return "Num3"
        case MacVirtualKeyConstants.keypad4: return "Num4"
        case MacVirtualKeyConstants.keypad5: return "Num5"
        case MacVirtualKeyConstants.keypad6: return "Num6"
        case MacVirtualKeyConstants.keypad7: return "Num7"
        case MacVirtualKeyConstants.keypad8: return "Num8"
        case MacVirtualKeyConstants.keypad9: return "Num9"
        case MacVirtualKeyConstants.keypadDecimal: return "Num."
        case MacVirtualKeyConstants.keypadMultiply: return "Num*"
        case MacVirtualKeyConstants.keypadPlus: return "Num+"
        case MacVirtualKeyConstants.keypadClear: return "NumClear"
        case MacVirtualKeyConstants.keypadDivide: return "Num/"
        case MacVirtualKeyConstants.keypadEnter: return "Num↩"
        case MacVirtualKeyConstants.keypadMinus: return "Num-"
        case MacVirtualKeyConstants.keypadEquals: return "Num="
        default:
            return String(format: "Key(0x%02X)", keyCode)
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

    // Preserves legacy `made90IndicatorKey` / `made90IndicatorMode` JSON keys for 100% wire compatibility.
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
    public var indicatorKeyMode: DeckKeyIndicatorMode

    public var indicatorKey: DeckKeyCode? {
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
        indicatorKey: DeckKeyCode? = nil,
        indicatorKeyMode: DeckKeyIndicatorMode? = nil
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
        } else if let indicatorKey {
            self.indicatorKeyMode = .explicit(indicatorKey)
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
        let explicitKey = try container.decodeIfPresent(DeckKeyCode.self, forKey: .made90IndicatorKey)
        let mode: DeckKeyIndicatorMode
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

    public var resolvedKeyCode: DeckKeyCode? {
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
package final class DeckAnchorMatcher {
    private var paths: [String: String] = [:]

    package init() {}

    private func normalized(_ path: String) -> String {
        if let cached = paths[path] { return cached }
        let value = DeckProject.normalizePath(path)
        paths[path] = value
        return value
    }

    package func matches(_ anchor: DeckAnchor, _ session: DeckSession) -> Bool {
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
    public var attentionQueueIndicatorMode: DeckKeyIndicatorMode
    public var quickSwitcher: HotkeyShortcut?
    public var toggleDashboard: HotkeyShortcut?
    public var t3Sidebar: [Int: HotkeyShortcut]
    public var t3Commands: [UUID: HotkeyShortcut]

    public var attentionQueueIndicatorKey: DeckKeyCode? {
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
        attentionQueueIndicatorKey: DeckKeyCode? = nil,
        attentionQueueIndicatorMode: DeckKeyIndicatorMode? = nil,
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
        let explicitKey = try container.decodeIfPresent(DeckKeyCode.self, forKey: .attentionQueueIndicatorKey)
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

    public var resolvedAttentionIndicatorKey: DeckKeyCode? {
        attentionQueueIndicatorMode.resolve(for: attentionQueue)
    }
}
