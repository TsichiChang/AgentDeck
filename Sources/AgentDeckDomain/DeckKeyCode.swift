import Foundation

/// Hardware-agnostic logical physical key identifier (`0..<97`, matching standard 97-key compact layout).
/// Built strictly on `Foundation` with 100% JSON wire compatibility with legacy `Made90Key` integer raw values
/// (encoding as canonical integer `rawValue` and decoding both integer raw values and string identifiers).
public enum DeckKeyCode: Int, CaseIterable, Equatable, Hashable, Codable, Sendable {
    // Row 0 (0...12)
    case escape = 0
    case f1 = 1
    case f2 = 2
    case f3 = 3
    case f4 = 4
    case f5 = 5
    case f6 = 6
    case f7 = 7
    case f8 = 8
    case f9 = 9
    case f10 = 10
    case f11 = 11
    case f12 = 12

    // Row 1 (13...31)
    case grave = 13
    case digit1 = 14
    case digit2 = 15
    case digit3 = 16
    case digit4 = 17
    case digit5 = 18
    case digit6 = 19
    case digit7 = 20
    case digit8 = 21
    case digit9 = 22
    case digit0 = 23
    case minus = 24
    case equal = 25
    case backspace = 26
    case home = 27
    case numLock = 28
    case numpadDivide = 29
    case numpadMultiply = 30
    case numpadMinus = 31

    // Row 2 (32...49)
    case tab = 32
    case q = 33
    case w = 34
    case e = 35
    case r = 36
    case t = 37
    case y = 38
    case u = 39
    case i = 40
    case o = 41
    case p = 42
    case leftBracket = 43
    case rightBracket = 44
    case backslash = 45
    case forwardDelete = 46
    case numpad7 = 47
    case numpad8 = 48
    case numpad9 = 49

    // Row 3 (50...67)
    case capsLock = 50
    case a = 51
    case s = 52
    case d = 53
    case f = 54
    case g = 55
    case h = 56
    case j = 57
    case k = 58
    case l = 59
    case semicolon = 60
    case quote = 61
    case returnOrEnter = 62
    case pageUp = 63
    case numpad4 = 64
    case numpad5 = 65
    case numpad6 = 66
    case numpadPlus = 67

    // Row 4 (68...84)
    case leftShift = 68
    case z = 69
    case x = 70
    case c = 71
    case v = 72
    case b = 73
    case n = 74
    case m = 75
    case comma = 76
    case period = 77
    case slash = 78
    case rightShift = 79
    case upArrow = 80
    case pageDown = 81
    case numpad1 = 82
    case numpad2 = 83
    case numpad3 = 84

    // Row 5 (85...96)
    case leftControl = 85
    case leftModifier2 = 86
    case leftModifier3 = 87
    case space = 88
    case rightModifier1 = 89
    case fn = 90
    case leftArrow = 91
    case downArrow = 92
    case rightArrow = 93
    case numpad0 = 94
    case numpadDecimal = 95
    case numpadEnter = 96

    /// Stable case-name string identifier (e.g. `"numpad1"`, `"f12"`, `"escape"`).
    public var identifier: String { String(describing: self) }

    /// Case-insensitive lookup by `identifier` or numeric raw string.
    public init?(identifier: String) {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let found = Self.identifierLookup[normalized] {
            self = found
            return
        }
        if let rawInt = Int(normalized), let found = Self(rawValue: rawInt) {
            self = found
            return
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int.self) {
            guard let key = Self(rawValue: intValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown DeckKeyCode rawValue: \(intValue)"
                )
            }
            self = key
            return
        }
        let stringValue = try container.decode(String.self)
        guard let key = Self(identifier: stringValue) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown DeckKeyCode identifier: \(stringValue)"
            )
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var legend: String { metadata.legend }
    public var defaultMacVirtualKeyCode: UInt16? { metadata.macKeyCode }

    // MARK: - Convenience Key Groups

    public static let functionRowKeys: [DeckKeyCode] = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12
    ]

    public static let numberRowDigits: [DeckKeyCode] = [
        .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9, .digit0
    ]

    public static let numpadDigits: [DeckKeyCode] = [
        .numpad0, .numpad1, .numpad2, .numpad3, .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9
    ]

    public static let numpad1Through9: [DeckKeyCode] = [
        .numpad1, .numpad2, .numpad3, .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9
    ]

    public static let numpadOperators: [DeckKeyCode] = [
        .numLock, .numpadDivide, .numpadMultiply, .numpadMinus, .numpadPlus, .numpadDecimal, .numpadEnter
    ]

    public static let navigationColumn: [DeckKeyCode] = [
        .home, .forwardDelete, .pageUp, .pageDown
    ]

    public static let arrowCluster: [DeckKeyCode] = [
        .upArrow, .leftArrow, .downArrow, .rightArrow
    ]

    /// Resolves the default logical `DeckKeyCode` for an un-remapped macOS virtual key code (`kVK_*`).
    /// Returns `nil` for virtual key codes without a dedicated native switch (such as `F13–F20`).
    public static func defaultLogicalKey(forMacVirtualKeyCode keyCode: UInt16) -> DeckKeyCode? {
        macVirtualKeyLookup[keyCode]
    }

    // MARK: - Metadata Table

    private struct Metadata: Sendable {
        let legend: String
        let macKeyCode: UInt16?
    }

    private var metadata: Metadata {
        Self.metadataTable[rawValue]
    }

    private static let identifierLookup: [String: DeckKeyCode] = {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0.identifier.lowercased(), $0) })
    }()

    private static let macVirtualKeyLookup: [UInt16: DeckKeyCode] = {
        var map: [UInt16: DeckKeyCode] = [:]
        for key in allCases {
            if let code = key.defaultMacVirtualKeyCode {
                map[code] = key
            }
        }
        // In Windows DIP-switch mode, rightModifier1 emits Right Alt / kVK_RightOption (0x3D).
        if map[0x3D] == nil {
            map[0x3D] = .rightModifier1
        }
        return map
    }()

    private static let metadataTable: [Metadata] = [
        // Row 0 (0...12)
        Metadata(legend: "Esc", macKeyCode: 0x35),
        Metadata(legend: "F1", macKeyCode: 0x7A),
        Metadata(legend: "F2", macKeyCode: 0x78),
        Metadata(legend: "F3", macKeyCode: 0x63),
        Metadata(legend: "F4", macKeyCode: 0x76),
        Metadata(legend: "F5", macKeyCode: 0x60),
        Metadata(legend: "F6", macKeyCode: 0x61),
        Metadata(legend: "F7", macKeyCode: 0x62),
        Metadata(legend: "F8", macKeyCode: 0x64),
        Metadata(legend: "F9", macKeyCode: 0x65),
        Metadata(legend: "F10", macKeyCode: 0x6D),
        Metadata(legend: "F11", macKeyCode: 0x67),
        Metadata(legend: "F12", macKeyCode: 0x6F),

        // Row 1 (13...31)
        Metadata(legend: "`", macKeyCode: 0x32),
        Metadata(legend: "1", macKeyCode: 0x12),
        Metadata(legend: "2", macKeyCode: 0x13),
        Metadata(legend: "3", macKeyCode: 0x14),
        Metadata(legend: "4", macKeyCode: 0x15),
        Metadata(legend: "5", macKeyCode: 0x17),
        Metadata(legend: "6", macKeyCode: 0x16),
        Metadata(legend: "7", macKeyCode: 0x1A),
        Metadata(legend: "8", macKeyCode: 0x1C),
        Metadata(legend: "9", macKeyCode: 0x19),
        Metadata(legend: "0", macKeyCode: 0x1D),
        Metadata(legend: "-", macKeyCode: 0x1B),
        Metadata(legend: "=", macKeyCode: 0x18),
        Metadata(legend: "Backspace", macKeyCode: 0x33),
        Metadata(legend: "Home", macKeyCode: 0x73),
        Metadata(legend: "NumLock", macKeyCode: 0x47),
        Metadata(legend: "Numpad /", macKeyCode: 0x4B),
        Metadata(legend: "Numpad *", macKeyCode: 0x43),
        Metadata(legend: "Numpad -", macKeyCode: 0x4E),

        // Row 2 (32...49)
        Metadata(legend: "Tab", macKeyCode: 0x30),
        Metadata(legend: "Q", macKeyCode: 0x0C),
        Metadata(legend: "W", macKeyCode: 0x0D),
        Metadata(legend: "E", macKeyCode: 0x0E),
        Metadata(legend: "R", macKeyCode: 0x0F),
        Metadata(legend: "T", macKeyCode: 0x11),
        Metadata(legend: "Y", macKeyCode: 0x10),
        Metadata(legend: "U", macKeyCode: 0x20),
        Metadata(legend: "I", macKeyCode: 0x22),
        Metadata(legend: "O", macKeyCode: 0x1F),
        Metadata(legend: "P", macKeyCode: 0x23),
        Metadata(legend: "[", macKeyCode: 0x21),
        Metadata(legend: "]", macKeyCode: 0x1E),
        Metadata(legend: "\\", macKeyCode: 0x2A),
        Metadata(legend: "Del", macKeyCode: 0x75),
        Metadata(legend: "Numpad 7", macKeyCode: 0x59),
        Metadata(legend: "Numpad 8", macKeyCode: 0x5B),
        Metadata(legend: "Numpad 9", macKeyCode: 0x5C),

        // Row 3 (50...67)
        Metadata(legend: "Caps Lock", macKeyCode: 0x39),
        Metadata(legend: "A", macKeyCode: 0x00),
        Metadata(legend: "S", macKeyCode: 0x01),
        Metadata(legend: "D", macKeyCode: 0x02),
        Metadata(legend: "F", macKeyCode: 0x03),
        Metadata(legend: "G", macKeyCode: 0x05),
        Metadata(legend: "H", macKeyCode: 0x04),
        Metadata(legend: "J", macKeyCode: 0x26),
        Metadata(legend: "K", macKeyCode: 0x28),
        Metadata(legend: "L", macKeyCode: 0x25),
        Metadata(legend: ";", macKeyCode: 0x29),
        Metadata(legend: "'", macKeyCode: 0x27),
        Metadata(legend: "Return", macKeyCode: 0x24),
        Metadata(legend: "PgUp", macKeyCode: 0x74),
        Metadata(legend: "Numpad 4", macKeyCode: 0x56),
        Metadata(legend: "Numpad 5", macKeyCode: 0x57),
        Metadata(legend: "Numpad 6", macKeyCode: 0x58),
        Metadata(legend: "Numpad +", macKeyCode: 0x45),

        // Row 4 (68...84)
        Metadata(legend: "Left Shift", macKeyCode: 0x38),
        Metadata(legend: "Z", macKeyCode: 0x06),
        Metadata(legend: "X", macKeyCode: 0x07),
        Metadata(legend: "C", macKeyCode: 0x08),
        Metadata(legend: "V", macKeyCode: 0x09),
        Metadata(legend: "B", macKeyCode: 0x0B),
        Metadata(legend: "N", macKeyCode: 0x2D),
        Metadata(legend: "M", macKeyCode: 0x2E),
        Metadata(legend: ",", macKeyCode: 0x2B),
        Metadata(legend: ".", macKeyCode: 0x2F),
        Metadata(legend: "/", macKeyCode: 0x2C),
        Metadata(legend: "Right Shift", macKeyCode: 0x3C),
        Metadata(legend: "Up", macKeyCode: 0x7E),
        Metadata(legend: "PgDn", macKeyCode: 0x79),
        Metadata(legend: "Numpad 1", macKeyCode: 0x53),
        Metadata(legend: "Numpad 2", macKeyCode: 0x54),
        Metadata(legend: "Numpad 3", macKeyCode: 0x55),

        // Row 5 (85...96)
        Metadata(legend: "Left Ctrl", macKeyCode: 0x3B),
        Metadata(legend: "Left Opt / Win", macKeyCode: 0x3A),
        Metadata(legend: "Left Cmd / Alt", macKeyCode: 0x37),
        Metadata(legend: "Space", macKeyCode: 0x31),
        Metadata(legend: "Right Cmd / Alt", macKeyCode: 0x36),
        Metadata(legend: "Fn", macKeyCode: nil),
        Metadata(legend: "Left", macKeyCode: 0x7B),
        Metadata(legend: "Down", macKeyCode: 0x7D),
        Metadata(legend: "Right", macKeyCode: 0x7C),
        Metadata(legend: "Numpad 0", macKeyCode: 0x52),
        Metadata(legend: "Numpad .", macKeyCode: 0x41),
        Metadata(legend: "Numpad Enter", macKeyCode: 0x4C)
    ]
}

/// Explicit 3-way keyboard key indicator assignment for an Attention Queue trigger or Spatial Anchor:
/// - `.automatic`: infer logical key ONLY for bare single-key shortcuts (`modifiers.isEmpty`); modifier combos stay dark
/// - `.disabled`: explicit `"不点亮按键"` opt-out (keeps the switch on quiet background even for bare single-key bindings)
/// - `.explicit(DeckKeyCode)`: light the chosen logical key (e.g. when remapped to `F13–F20`)
public enum DeckKeyIndicatorMode: Equatable, Hashable, Sendable {
    case automatic
    case disabled
    case explicit(DeckKeyCode)

    public var explicitKey: DeckKeyCode? {
        if case .explicit(let key) = self { return key }
        return nil
    }

    public func resolve(for shortcut: HotkeyShortcut?) -> DeckKeyCode? {
        switch self {
        case .disabled:
            return nil
        case .explicit(let key):
            return key
        case .automatic:
            return shortcut?.inferredKeyCode
        }
    }
}
