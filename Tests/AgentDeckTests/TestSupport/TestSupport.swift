import AgentDeckDomain
import AgentDeckRuntime
import Foundation
import Made90Lighting
import SQLite3
import XCTest

/// Consolidated shared test helpers, fixture builders, and hardware/clock test doubles
/// used across `AgentDeckTests` suites so test cases never reach statically into sibling `XCTestCase` classes.
enum TestSupport {
    @MainActor
    static func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }

    static func aggregate(
        id: String,
        harness: DeckHarness,
        state: DeckState,
        lifecycle: MonitorLifecycle = .alive,
        reason: String = "running",
        cwd: String,
        workspaceRoot: String? = nil,
        title: String,
        updatedAt: String = "2026-12-21T07:00:00.000Z",
        turnGeneration: Int = 1,
        blockerSummary: String? = nil,
        errorMessage: String? = nil
    ) -> MonitorSessionAggregate {
        let blockers: [MonitorPendingBlocker] = blockerSummary.map {
            [MonitorPendingBlocker(blockerId: "blk-\(id)", kind: "permission_approval", summary: $0, toolName: "Bash")]
        } ?? []
        let inst = MonitorInstanceState(
            instanceId: id,
            sessionId: id,
            harness: harness,
            primaryState: state,
            reason: reason,
            lifecycle: lifecycle,
            stateSince: updatedAt,
            lastSeenAt: updatedAt,
            turnGeneration: turnGeneration,
            pendingBlockers: blockers,
            metadata: MonitorInstanceMetadata(
                cwd: cwd,
                workspaceRoot: workspaceRoot,
                title: title,
                model: "test-model"
            ),
            errorMessage: errorMessage
        )
        return MonitorSessionAggregate(
            sessionId: id,
            harness: harness,
            rootInstanceId: id,
            aggregatedState: state,
            rootState: state,
            rootReason: reason,
            updatedAt: updatedAt,
            instances: [inst]
        )
    }

    static func extractLatestAmbientColors(from reports: [Data]) throws -> [Made90Color] {
        var lampMap: [Int: Made90Color] = [:]
        var collecting = false
        for packet in reports.reversed() {
            guard packet.count == 64,
                  packet[0] == Made90Protocol.magicPrefix,
                  packet[1] == Made90Protocol.cmdRGBChunk else {
                if collecting { break }
                continue
            }
            let isFinal = (packet[8] == 0x01)
            if !collecting {
                guard isFinal else { continue }
                collecting = true
            }
            let count = Int(packet[9]) | (Int(packet[10]) << 8)
            let hwStart = Int(packet[11]) | (Int(packet[12]) << 8)
            for idx in 0..<count {
                let offset = 13 + idx * 3
                lampMap[hwStart + idx] = Made90Color(
                    r: packet[offset],
                    g: packet[offset + 1],
                    b: packet[offset + 2]
                )
            }
            if hwStart == Made90Geometry.ambientStartLampID || hwStart == 0 {
                break
            }
        }
        return try (0..<Made90Geometry.ambientLampCount).map { offset in
            try XCTUnwrap(lampMap[Made90Geometry.ambientStartLampID + offset])
        }
    }

    static func extractLatestKeyMatrixColors(from reports: [Data]) -> [Made90Color]? {
        var lampMap: [Int: Made90Color] = [:]
        var collecting = false
        for packet in reports.reversed() {
            guard packet.count == 64,
                  packet[0] == Made90Protocol.magicPrefix,
                  packet[1] == Made90Protocol.cmdRGBChunk else {
                if collecting { break }
                continue
            }
            let isFinal = (packet[8] == 0x01)
            if !collecting {
                guard isFinal else { continue }
                collecting = true
            }
            let count = Int(packet[9]) | (Int(packet[10]) << 8)
            let hwStart = Int(packet[11]) | (Int(packet[12]) << 8)
            for idx in 0..<count {
                let offset = 13 + idx * 3
                lampMap[hwStart + idx] = Made90Color(
                    r: packet[offset],
                    g: packet[offset + 1],
                    b: packet[offset + 2]
                )
            }
            if hwStart == 0 || hwStart == Made90Geometry.ambientStartLampID {
                break
            }
        }
        guard (0..<Made90Geometry.keyLampCount).allSatisfy({ lampMap[$0] != nil }) else {
            return nil
        }
        return (0..<Made90Geometry.keyLampCount).compactMap { lampMap[$0] }
    }

    static func createT3StateV2Fixture(at path: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            XCTFail("Failed to create T3 SQLite fixture")
            return
        }
        defer { sqlite3_close(db) }

        let sql = """
        CREATE TABLE projection_projects (
            project_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            workspace_root TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            deleted_at TEXT,
            archived_at TEXT,
            tracked_folders_json TEXT NOT NULL DEFAULT '[]'
        );
        CREATE TABLE orchestration_v2_projection_threads (
            thread_id TEXT PRIMARY KEY,
            project_id TEXT NOT NULL,
            title TEXT NOT NULL,
            default_provider TEXT NOT NULL,
            provider_instance_id TEXT,
            active_provider_thread_id TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            archived_at TEXT,
            deleted_at TEXT,
            payload_json TEXT NOT NULL
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY,
            thread_id TEXT,
            owner_node_id TEXT,
            provider TEXT NOT NULL,
            provider_session_id TEXT,
            status TEXT NOT NULL,
            first_run_ordinal INTEGER,
            last_run_ordinal INTEGER,
            updated_at TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            driver TEXT,
            provider_instance_id TEXT
        );

        INSERT INTO projection_projects VALUES
            ('proj-alpha', 'Alpha', '/tmp/alpha', '2026-12-21T06:00:00Z', NULL, NULL, '[]');

        INSERT INTO orchestration_v2_projection_threads VALUES
            ('t3-top-claude', 'proj-alpha', 'Claude Top Thread', 'claude', NULL, 'pt-1', '2026-12-21T05:00:00Z', '2026-12-21T06:50:00Z', NULL, NULL, '{"worktreePath":null}'),
            ('t3-root-agy', 'proj-alpha', 'AGY Root Thread', 'agy', NULL, 'pt-2', '2026-12-21T05:00:00Z', '2026-12-21T06:55:00Z', NULL, NULL, '{"worktreePath":"/tmp/alpha-wt"}'),
            ('thread:subagent:child-1', 'proj-alpha', 'AGY Subagent', 'agy', NULL, 'pt-3', '2026-12-21T06:00:00Z', '2026-12-21T06:56:00Z', NULL, NULL, '{"lineage":{"relationshipToParent":"subagent","parentThreadId":"t3-root-agy","rootThreadId":"t3-root-agy"}}'),
            ('t3-codex-persisted', 'proj-alpha', 'Codex Persisted', 'codex', NULL, 'pt-4', '2026-12-21T05:00:00Z', '2026-12-21T06:40:00Z', NULL, NULL, '{}'),
            ('t3-codex-archived', 'proj-alpha', 'Codex Archived', 'codex', NULL, 'pt-5', '2026-12-21T05:00:00Z', '2026-12-21T06:30:00Z', '2026-12-21T06:35:00Z', NULL, '{}');

        INSERT INTO orchestration_v2_projection_provider_threads VALUES
            ('pt-old', 't3-codex-archived', NULL, 'claude', NULL, 'completed', 1, 1, '2026-12-21T05:10:00Z', '{"nativeThreadRef":{"driver":"claudeAgent","nativeId":"native-claude-top","strength":"strong"}}', 'claudeAgent', NULL),
            ('pt-1', 't3-top-claude', NULL, 'claude', NULL, 'idle', 2, 2, '2026-12-21T06:50:00Z', '{"nativeThreadRef":{"driver":"claudeAgent","nativeId":"native-claude-top","strength":"strong"}}', 'claudeAgent', NULL),
            ('pt-3', 'thread:subagent:child-1', NULL, 'antigravity', NULL, 'completed', 1, 1, '2026-12-21T06:56:00Z', '{"nativeThreadRef":{"driver":"antigravity","nativeId":"native-agy-child","strength":"strong"}}', 'antigravity', NULL),
            ('pt-4', 't3-codex-persisted', NULL, 'codex', NULL, 'idle', 1, 1, '2026-12-21T06:40:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-codex-ended-active","strength":"strong"}}', 'codex', NULL),
            ('pt-5', 't3-codex-archived', NULL, 'codex', NULL, 'completed', 1, 1, '2026-12-21T06:30:00Z', '{"nativeThreadRef":{"driver":"codex","nativeId":"native-codex-ended-archived","strength":"strong"}}', 'codex', NULL);
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errMsg)
            XCTFail("Failed to populate T3 SQLite fixture: \(msg)")
        }
    }
}

// MARK: - External System Boundary Test Doubles (Clock & Made90HIDTransport)

final class SeamTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ContinuousClock.Instant = .now

    func now() -> ContinuousClock.Instant {
        lock.withLock { current }
    }

    func advance(by duration: Duration) {
        lock.withLock { current = current.advanced(by: duration) }
    }
}

final class SeamFakeMade90Connection: Made90HIDConnection, @unchecked Sendable {
    private let lock = NSLock()
    private let target: Made90TransportTarget
    private let onInputReport: @Sendable (Data) -> Void
    private var writtenReports: [Data] = []
    private var closed = false

    init(target: Made90TransportTarget, onInputReport: @escaping @Sendable (Data) -> Void) {
        self.target = target
        self.onInputReport = onInputReport
    }

    func snapshotWrites() -> [Data] {
        lock.withLock { writtenReports }
    }

    func closedState() -> Bool {
        lock.withLock { closed }
    }

    func writeOutputReport(_ report: Data) throws {
        var ackCommand: UInt8?
        lock.withLock {
            writtenReports.append(report)
            guard report.count == 64, report[0] == Made90Protocol.magicPrefix else { return }
            let cmd = report[1]
            if cmd == Made90Protocol.cmdTakeover || cmd == Made90Protocol.cmdSetZones {
                ackCommand = cmd & 0x7F
            } else if cmd == Made90Protocol.cmdRGBChunk && report[8] == 0x01 {
                ackCommand = cmd & 0x7F
            }
        }
        if let ackCommand,
           let ack = try? Made90Protocol.controlPacket(
               command: ackCommand,
               payload: [0x00, 0x00, 0x00, 0x00],
               target: target
           ) {
            onInputReport(ack)
        }
    }

    func close() {
        lock.withLock { closed = true }
    }
}

final class SeamFakeMade90Transport: Made90HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [Made90DeviceDescriptor]
    private var lastConnection: SeamFakeMade90Connection?

    init(devices: [Made90DeviceDescriptor]) {
        self.devices = devices
    }

    func start() {}
    func stop() {}

    func discoverDevices() -> [Made90DeviceDescriptor] {
        lock.withLock { devices }
    }

    func currentConnection() -> SeamFakeMade90Connection? {
        lock.withLock { lastConnection }
    }

    func open(
        _ descriptor: Made90DeviceDescriptor,
        onInputReport: @escaping @Sendable (Data) -> Void
    ) throws -> any Made90HIDConnection {
        lock.withLock {
            let conn = SeamFakeMade90Connection(target: descriptor.identity.target, onInputReport: onInputReport)
            lastConnection = conn
            return conn
        }
    }
}
