import Foundation

/// Conservative identity filter. A vendor ID or a product name alone is not
/// sufficient: require the actual Codex collection as well. Wired MADE90 Codex
/// mode enumerates under 0x303A:0x8360 with MelGeek manufacturer and MADE90
/// product strings; require both so original Work Louder hardware is excluded.
struct Made90HardwareIdentity {
    let vendorID: Int
    let productID: Int
    let manufacturer: String
    let product: String
    let hasCodexCollection: Bool

    init(vendorID: Int, productID: Int, manufacturer: String = "", product: String, hasCodexCollection: Bool) {
        self.vendorID = vendorID
        self.productID = productID
        self.manufacturer = manufacturer
        self.product = product
        self.hasCodexCollection = hasCodexCollection
    }

    static let melgeekVendors = [0x3854, 0x0416]
    static let codexUSBVendor = 0x303A
    static let codexUSBProduct = 0x8360
    static let candidateVendors = melgeekVendors + [codexUSBVendor]

    static func matchesManufacturer(_ manufacturer: String) -> Bool {
        manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains("melgeek")
    }

    static func matchesModel(_ product: String) -> Bool {
        let name = product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["made90", "made 90", "melgeek made90", "melgeek made 90"].contains { model in
            name == model || name.hasPrefix(model + " ") || name.hasPrefix(model + "-")
        }
    }

    static func commonRejectionReasons(vendorID: Int, productID: Int, manufacturer: String, product: String) -> [String] {
        var reasons: [String] = []
        if !candidateVendors.contains(vendorID) {
            reasons.append("unsupportedVendorID")
        } else if vendorID == codexUSBVendor {
            if productID != codexUSBProduct { reasons.append("unsupportedProductID") }
            if !matchesManufacturer(manufacturer) { reasons.append("manufacturerMismatch") }
        }
        if productID <= 0 { reasons.append("missingProductID") }
        if !matchesModel(product) { reasons.append("productNameMismatch") }
        return reasons
    }

    var matchesManufacturer: Bool { Self.matchesManufacturer(manufacturer) }
    var matchesModel: Bool { Self.matchesModel(product) }

    var rejectionReasons: [String] {
        var reasons = Self.commonRejectionReasons(
            vendorID: vendorID, productID: productID, manufacturer: manufacturer, product: product
        )
        if !hasCodexCollection { reasons.append("missingCodexCollection") }
        return reasons
    }

    var matches: Bool { rejectionReasons.isEmpty }
}

/// Transport-independent connection gate. Only a correlated read-only version
/// response identifying MADE90 unlocks input routing and light notifications.
/// The layouts are candidates from the original Micro and static firmware.
struct Made90HardwareSession {
    enum State: Equatable { case disconnected, probing, ready, failed }
    struct Result {
        var inputs: [DeckInput] = []
        var reports: [Data] = []
    }
    private struct VersionReply: Decodable { let id: Int; let result: String }
    private struct VersionRequest: Encodable { let m = "sys.version"; let id: Int }
    private var probeWire = Made90CodexWire()
    private var adapter = Made90CodexAdapter()
    private var layouts: [Made90CodexWire.Layout] = []
    private var attempt = 0
    private var nonce = 0
    private var deadline = ContinuousClock.now
    private var statusLights = true
    private(set) var state: State = .disconnected
    private(set) var version: String?
    // Diagnostic only; a different correlated version never unlocks input.
    private(set) var lastReportedVersion: String?
    private(set) var layout: Made90CodexWire.Layout = .bare

    mutating func start(preferredLayout: Made90CodexWire.Layout, nonce: Int, now: ContinuousClock.Instant, actionBindings: [String: Int] = [:], statusLights: Bool = true) throws -> [Data] {
        disconnect()
        lastReportedVersion = nil
        self.statusLights = statusLights
        adapter = Made90CodexAdapter(actionBindings: actionBindings)
        layouts = [preferredLayout, preferredLayout == .bare ? .prefixed : .bare]
        self.nonce = nonce
        attempt = 0
        return try probe(now: now)
    }

    private mutating func probe(now: ContinuousClock.Instant) throws -> [Data] {
        probeWire.reset()
        layout = layouts[attempt]
        state = .probing
        deadline = now.advanced(by: .seconds(2))
        let message = try JSONEncoder().encode(VersionRequest(id: nonce))
        return try Made90CodexWire.encode(message, layout: layout)
    }

    /// A timeout allows exactly one alternate framing probe. No device settings
    /// and no light data are written until the version response is accepted.
    mutating func tick(now: ContinuousClock.Instant, frame: DeckFrame) throws -> [Data] {
        if state == .probing, now >= deadline {
            if attempt + 1 < layouts.count {
                attempt += 1
                nonce += 1
                return try probe(now: now)
            }
            state = .failed
            probeWire.reset()
        }
        return state == .ready && statusLights ? try adapter.update(frame: frame) : []
    }

    mutating func receive(reportID: Int, bytes: Data, frame: DeckFrame, now: ContinuousClock.Instant = .now) throws -> Result {
        guard reportID == Made90CodexWire.reportID else { return Result() }
        // Callback buffers can include an ID independently of output framing.
        let incoming: Made90CodexWire.Layout = bytes.count == 64 ? .prefixed : .bare
        switch state {
        case .probing:
            guard now < deadline else { return Result() }
            let messages = try probeWire.feed(reportID: reportID, bytes: bytes, layout: incoming)
            for message in messages {
                guard let reply = try? JSONDecoder().decode(VersionReply.self, from: message), reply.id == nonce else { continue }
                lastReportedVersion = String(reply.result.prefix(128))
                guard reply.result == "0.4.1-made90" else { continue }
                let reports = try adapter.connect(layout: layout, frame: frame)
                version = reply.result
                state = .ready
                probeWire.reset()
                return Result(reports: statusLights ? reports : [])
            }
            return Result()
        case .ready:
            return Result(inputs: try adapter.receive(reportID: reportID, bytes: bytes, incomingLayout: incoming))
        case .disconnected, .failed:
            return Result()
        }
    }

    mutating func disconnect() {
        adapter.disconnect(); probeWire.reset(); state = .disconnected; version = nil
    }
}
