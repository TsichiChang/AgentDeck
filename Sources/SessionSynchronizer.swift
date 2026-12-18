import Foundation

struct SessionRefresh: Sendable {
    var sessions: [DeckSession]
    var projectErrors: [UUID: String]
    var detailFailures: Int
}

/// One refresh is an immutable observation of configured projects. The adapter owns
/// transport; this module owns deterministic merge, request enrichment and the query budget.
actor SessionSynchronizer {
    private let client: any T3Serving
    private let parallelism = 4
    private let detailBudget = 12
    private var backgroundCursor = 0

    init(client: any T3Serving) { self.client = client }

    func refresh(projects: [DeckProject], previous: SessionBoard, favorites: Set<String>) async throws -> SessionRefresh {
        struct ProjectRead: Sendable {
            let project: DeckProject
            let threads: [T3Thread]?
            let error: String?
        }
        let client = self.client
        let reads = try await boundedMap(projects) { project in
            do { return ProjectRead(project: project, threads: try await client.list(project: project), error: nil) }
            catch { return ProjectRead(project: project, threads: nil, error: error.localizedDescription) }
        }
        var rows: [DeckSession] = [], errors: [UUID: String] = [:]
        for read in reads {
            if let threads = read.threads {
                rows += threads.filter { $0.archived != true && !$0.threadId.hasPrefix("thread:subagent:") }.map { DeckSession(thread: $0, project: read.project) }
            } else {
                errors[read.project.id] = "\(read.project.name): \(read.error ?? "读取失败")"
                rows += previous.sessions.filter { $0.project.id == read.project.id }.map { session in
                    var copy = session; copy.stale = true; return copy
                }
            }
        }
        // SessionBoard consistently chooses fresh duplicates and retains visible positions.
        var preview = previous; preview.replace(rows, favorites: favorites)
        let visible = preview.slots.compactMap { $0 }.filter { !$0.stale }
        let visibleIDs = Set(visible.map(\.id))
        let background = preview.sessions.filter { !$0.stale && !visibleIDs.contains($0.id) && [.running, .waiting, .unknown].contains($0.state) }
        let spare = max(0, detailBudget - visible.count)
        let take = min(spare, background.count)
        let selectedBackground: [DeckSession]
        if background.isEmpty {
            backgroundCursor = 0; selectedBackground = []
        } else {
            let start = backgroundCursor % background.count
            selectedBackground = (0..<take).map { background[(start + $0) % background.count] }
            backgroundCursor = (start + take) % background.count
        }
        let targets = visible + selectedBackground
        struct DetailRead: Sendable { let id: String; let detail: T3Thread? }
        let details = try await boundedMap(targets) { row in
            let detail = try? await client.detail(id: row.id)
            // A mismatched response is not a trustworthy observation of this session.
            return DetailRead(id: row.id, detail: detail.flatMap { $0.id == row.id && $0.projectId == row.thread.projectId ? $0 : nil })
        }
        let byID = Dictionary(uniqueKeysWithValues: details.compactMap { read in read.detail.map { (read.id, $0) } })
        let enriched = preview.sessions.compactMap { session -> DeckSession? in
            guard !session.stale, let detail = byID[session.id] else { return session }
            guard detail.archived != true else { return nil }
            var merged = detail
            // `t3 thread show` omits list-only fields like `waitingForInput` and `pendingBackgroundTasks`.
            if merged.waitingForInput == nil { merged.waitingForInput = session.thread.waitingForInput }
            if merged.pendingBackgroundTasks == nil { merged.pendingBackgroundTasks = session.thread.pendingBackgroundTasks }
            if merged.blockedOnThreadWait == nil { merged.blockedOnThreadWait = session.thread.blockedOnThreadWait }
            var row = session; row.thread = merged; return row
        }
        return SessionRefresh(sessions: enriched, projectErrors: errors, detailFailures: details.filter { $0.detail == nil }.count)
    }

    // Keep the order of inputs independent of completion order; limit simultaneous CLI processes.
    private func boundedMap<Input: Sendable, Output: Sendable>(_ inputs: [Input], transform: @escaping @Sendable (Input) async -> Output) async throws -> [Output] {
        var output: [Output] = []
        for start in stride(from: 0, to: inputs.count, by: parallelism) {
            try Task.checkCancellation()
            let batch = Array(inputs[start..<min(start + parallelism, inputs.count)])
            let part = await withTaskGroup(of: (Int, Output).self) { group in
                for (index, input) in batch.enumerated() { group.addTask { (index, await transform(input)) } }
                var results: [(Int, Output)] = []
                for await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }.map(\.1)
            }
            output += part
        }
        try Task.checkCancellation()
        return output
    }
}
