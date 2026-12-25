import Foundation

/// Pure `Foundation` filesystem path normalization and containment utilities
/// shared across domain models, anchor matching, and workspace indexing.
public enum PathNormalizer {
    public static func normalize(_ raw: String) -> String {
        URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// Returns `true` when `candidate` equals `root` or resides strictly inside `root`
    /// along path component boundaries (e.g. `"/app2"` is never a descendant of `"/app"`).
    public static func isSameOrDescendant(_ candidate: String, of root: String) -> Bool {
        let normalizedRoot = normalize(root)
        guard !normalizedRoot.isEmpty else { return false }
        let normalizedCandidate = normalize(candidate)
        if normalizedCandidate == normalizedRoot {
            return true
        }
        if normalizedRoot == "/" {
            return normalizedCandidate.hasPrefix("/")
        }
        return normalizedCandidate.hasPrefix(normalizedRoot + "/")
    }
}

/// Zero-allocation, thread-safe parser for standard RFC 3339 / ISO-8601 timestamps
/// (`YYYY-MM-DDTHH:MM:SS(.frac)?(Z|±HH:MM)`), with `Date.ISO8601FormatStyle` fallback
/// for non-canonical valid inputs. Shared across session projection and release parsing.
public enum RFC3339DateParser {
    private enum FastResult {
        case matched(Date)
        case invalid
        case fallback
    }

    public static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        switch parseFast(raw) {
        case .matched(let date):
            return date
        case .invalid:
            return nil
        case .fallback:
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) {
                return date
            }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(raw)
        }
    }

    /// Compares two RFC 3339 / ISO-8601 timestamp strings newest-first using parsed `Date` instants
    /// so mixed timezone offsets sort chronologically.
    public static func compareDescending(_ lhsRaw: String, _ rhsRaw: String) -> ComparisonResult {
        if lhsRaw == rhsRaw { return .orderedSame }
        if let lhsDate = parse(lhsRaw), let rhsDate = parse(rhsRaw) {
            if lhsDate > rhsDate { return .orderedAscending }
            if lhsDate < rhsDate { return .orderedDescending }
            return .orderedSame
        }
        return lhsRaw > rhsRaw ? .orderedAscending : .orderedDescending
    }

    private static func parseFast(_ raw: String) -> FastResult {
        let utf8 = raw.utf8
        guard utf8.count >= 20 else { return .fallback }
        var cursor = utf8.startIndex
        let end = utf8.endIndex

        @inline(__always)
        func nextByte() -> UInt8? {
            guard cursor < end else { return nil }
            let byte = utf8[cursor]
            cursor = utf8.index(after: cursor)
            return byte
        }

        @inline(__always)
        func readDigit() -> Int? {
            guard let byte = nextByte(), byte >= 48, byte <= 57 else { return nil }
            return Int(byte - 48)
        }

        @inline(__always)
        func read2() -> Int? {
            guard let d1 = readDigit(), let d2 = readDigit() else { return nil }
            return d1 * 10 + d2
        }

        @inline(__always)
        func read4() -> Int? {
            guard let a = read2(), let b = read2() else { return nil }
            return a * 100 + b
        }

        guard let year = read4(),
              nextByte() == 0x2D,
              let month = read2(),
              nextByte() == 0x2D,
              let day = read2(),
              let sep = nextByte(), (sep == 0x54 || sep == 0x74),
              let hour = read2(),
              nextByte() == 0x3A,
              let minute = read2(),
              nextByte() == 0x3A,
              let second = read2() else { return .fallback }

        guard (1...12).contains(month) else { return .invalid }
        let maxDay: Int
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        guard (1...maxDay).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else { return .invalid }

        var fraction = 0.0
        if cursor < end, utf8[cursor] == 0x2E {
            cursor = utf8.index(after: cursor)
            var digits = 0
            var place = 0.1
            while cursor < end {
                let byte = utf8[cursor]
                guard byte >= 48, byte <= 57 else { break }
                if digits < 9 {
                    fraction += Double(byte - 48) * place
                    place *= 0.1
                }
                digits += 1
                cursor = utf8.index(after: cursor)
            }
            guard digits > 0 else { return .invalid }
        }

        guard let tzMarker = nextByte() else { return .invalid }
        let tzOffsetSeconds: Int
        if tzMarker == 0x5A || tzMarker == 0x7A {
            tzOffsetSeconds = 0
        } else if tzMarker == 0x2B || tzMarker == 0x2D {
            let sign = tzMarker == 0x2B ? 1 : -1
            guard let tzHour = read2(), (0...23).contains(tzHour) else { return .invalid }
            if cursor < end, utf8[cursor] == 0x3A {
                cursor = utf8.index(after: cursor)
            }
            guard let tzMinute = read2(), (0...59).contains(tzMinute) else { return .invalid }
            tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .invalid
        }

        guard cursor == end else { return .invalid }

        let adjYear = year - (month <= 2 ? 1 : 0)
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let seconds = Double(days) * 86_400.0 + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds) + fraction
        return .matched(Date(timeIntervalSince1970: seconds))
    }
}

/// Hardware-agnostic RGB/hex value type built strictly on `Foundation`,
/// ready for hardware-SDK-free domain targets.
public struct DeckColor: Equatable, Hashable, Codable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public static let black = DeckColor(r: 0, g: 0, b: 0)
    public static let white = DeckColor(r: 255, g: 255, b: 255)

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(rgbValue: UInt32) {
        self.r = UInt8((rgbValue >> 16) & 0xFF)
        self.g = UInt8((rgbValue >> 8) & 0xFF)
        self.b = UInt8(rgbValue & 0xFF)
    }

    public init?(hex: String) {
        guard let (r, g, b) = DeckColorHex.rgbBytes(hex) else { return nil }
        self.init(r: r, g: g, b: b)
    }

    public init(hex: String, fallback: DeckColor = .black) {
        if let parsed = DeckColor(hex: hex) {
            self = parsed
        } else {
            self = fallback
        }
    }

    public var rgbValue: UInt32 {
        (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
    }

    public var rgbBytes: (UInt8, UInt8, UInt8) {
        (r, g, b)
    }

    /// Canonical 6-character uppercase hexadecimal string (without leading `#`).
    public var hexString: String {
        @inline(__always)
        func nibble(_ value: UInt8) -> UInt8 {
            value < 10 ? (48 + value) : (55 + value)
        }
        var storage: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            nibble(r >> 4), nibble(r & 0x0F),
            nibble(g >> 4), nibble(g & 0x0F),
            nibble(b >> 4), nibble(b & 0x0F)
        )
        return withUnsafeBytes(of: &storage) { buffer in
            String(decoding: buffer, as: UTF8.self)
        }
    }
}

/// Zero-dependency hex normalization and RGB parsing helpers.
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

    public static func deckColor(_ hex: String, fallback: DeckColor = .black) -> DeckColor {
        DeckColor(hex: hex, fallback: fallback)
    }
}

public extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
