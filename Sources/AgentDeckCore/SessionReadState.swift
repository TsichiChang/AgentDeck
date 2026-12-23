import Foundation

/// Store only the last acknowledged occurrence per session, separately from user settings.
struct SessionReadState {
    private let url: URL
    private(set) var watermarks: [String: SessionStateWatermark]

    init(preferencesURL: URL) {
        url = preferencesURL.deletingPathExtension().appendingPathExtension("read-state.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([String: SessionStateWatermark].self, from: data) {
            watermarks = saved
        } else {
            watermarks = [:]
        }
    }

    mutating func record(_ changes: [String: SessionStateWatermark], sessions: [DeckSession]) throws {
        guard !changes.isEmpty else { return }
        watermarks.merge(changes) { _, new in new }

        // A startup snapshot can be empty or partial. Only prune inactive history under pressure.
        let limit = 2048
        if watermarks.count > limit {
            let active = Set(sessions.map(\.id))
            let inactive = watermarks.filter { !active.contains($0.key) }.sorted {
                DeckSession.compareTimestampsDescending($0.value.stateSince, $1.value.stateSince) == .orderedDescending
            }
            for entry in inactive.prefix(watermarks.count - limit) {
                watermarks.removeValue(forKey: entry.key)
            }
        }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(watermarks).write(to: url, options: .atomic)
    }
}
