import Foundation

/// The v1 wire identifier is open-ended. A catalog entry adds presentation and
/// integration capabilities but is never a prerequisite for displaying a session.
public struct DeckHarness: RawRepresentable, Codable, Identifiable, Hashable, Sendable {
    public let rawValue: String
    public var id: String { rawValue }

    public init?(rawValue: String) {
        guard rawValue.utf8.count <= 32, rawValue.wholeMatch(of: /[a-z][a-z0-9_-]*/) != nil else { return nil }
        self.rawValue = rawValue
    }

    var definition: HarnessDefinition? { HarnessDefinition.byID[self] }
    public var displayName: String { definition?.displayName ?? rawValue }
    public var shortLabel: String { definition?.shortLabel ?? displayName }
    var usesProcessHost: Bool { definition?.processHost == true }
}

/// Read once from the same embedded runtime that handles setup and scanning.
struct HarnessDefinition: Decodable, Identifiable, Sendable {
    let id: DeckHarness
    let displayName: String
    let shortLabel: String?
    let setupHint: String?
    let processHost: Bool?
    let nativeID: String?
    let driverAliases: [String]?
    let desktopHost: String?
    let launch: [String]?

    static let catalog: [Self] = {
        let url = AgentMonitorRuntimeSync.defaultBundledRuntimeDirectory().appendingPathComponent("src/harnesses.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()
    static let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    // Manual plugins are opt-in per launch. Never execute a command from the catalog.
    func launchCommand(runtime: String) -> String? {
        guard var arguments = launch, let file = arguments.popLast() else { return nil }
        arguments.append(URL(fileURLWithPath: runtime).appendingPathComponent(file).path)
        return arguments.map { arg in
            if !arg.isEmpty && arg.allSatisfy({ $0.isLetter || $0.isNumber || "-_./".contains($0) }) { return arg }
            return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }
}
