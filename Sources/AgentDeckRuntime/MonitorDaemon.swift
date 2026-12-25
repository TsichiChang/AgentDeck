import AgentDeckDomain
import Darwin
import Foundation
import os

/// A single process and its pipes. The serial queue owns all decoding state.
/// Each pipe has one reader from launch through EOF, including after termination.
final class MonitorDaemon: @unchecked Sendable {
    static let defaultMaxLineBytes = 16 * 1024 * 1024
    private static let logger = Logger(subsystem: "AgentDeck", category: "MonitorDaemon")
    private static let teardownQueue = DispatchQueue(label: "AgentDeck.monitor.teardown", qos: .utility)

    private struct StructuredHostError: Decodable {
        let agentdeck_error: String?
        let message: String?
    }

    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private let exited = DispatchGroup()
    private let drained = DispatchGroup()
    private let queue = DispatchQueue(label: "AgentDeck.monitor.output", qos: .utility)
    private let emitEvent: @Sendable (AgentMonitorStreamEvent) -> Void
    private let maxLineBytes: Int
    private let decoder = JSONDecoder()
    private let diagLock = NSLock()
    private var _droppedSnapshotDecodeCount = 0
    private var _droppedSessionDecodeCount = 0
    private var _oversizedFrameCount = 0
    private var partialLine = Data()
    private var discardingOversizedLine = false
    private var errorText = Data()
    private var emittedSnapshot = false

    convenience init(
        homeDir: String,
        options: AgentMonitorRuntime.MonitorOptions,
        node: ResolvedNodeRuntime,
        runtimeDirectory: URL,
        output: AsyncStream<AgentMonitorStreamEvent>.Continuation,
        maxLineBytes: Int = MonitorDaemon.defaultMaxLineBytes
    ) {
        self.init(
            homeDir: homeDir,
            options: options,
            node: node,
            runtimeDirectory: runtimeDirectory,
            maxLineBytes: maxLineBytes,
            emitEvent: { event in output.yield(event) }
        )
    }

    init(
        homeDir: String,
        options: AgentMonitorRuntime.MonitorOptions,
        node: ResolvedNodeRuntime,
        runtimeDirectory: URL,
        maxLineBytes: Int = MonitorDaemon.defaultMaxLineBytes,
        emitEvent: @escaping @Sendable (AgentMonitorStreamEvent) -> Void
    ) {
        self.emitEvent = emitEvent
        self.maxLineBytes = max(1024, maxLineBytes)
        let hostScript = runtimeDirectory.appendingPathComponent("agentdeck-monitor-host.mjs").path
        var args: [String] = []
        if node.requiresNoWarningsFlag {
            args.append("--no-warnings")
        }
        args.append(contentsOf: [
            hostScript,
            "daemon",
            "--scan-interval-ms",
            String(options.scanIntervalMilliseconds)
        ])
        // Omit the flag to use the monitor's scanner catalog. [] disables all scans.
        if let watched = options.watchedHarnesses {
            args += ["--harnesses", watched.isEmpty ? "none" : watched.map(\.rawValue).joined(separator: ",")]
        }
        if !options.enableT3AcpScan {
            args.append("--no-t3-acp")
        }
        if let socketPath = options.socketPath {
            args.append(contentsOf: ["--socket", socketPath])
        }

        process.executableURL = URL(fileURLWithPath: node.executablePath)
        process.arguments = args
        process.currentDirectoryURL = runtimeDirectory

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homeDir
        env["PATH"] = node.mergedPathEnv
        env["NO_COLOR"] = "1"
        env["AGENT_MONITOR_DISABLED"] = nil
        env["AGENTDECK_T3_ACP_SCAN"] = options.enableT3AcpScan ? "1" : "0"
        if let socketPath = options.socketPath {
            env["AGENT_MONITOR_SOCKET"] = socketPath
        }
        process.environment = env

        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
    }

    var pid: Int32? { process.isRunning ? process.processIdentifier : nil }

    var diagnostics: MonitorStreamDiagnostics {
        diagLock.withLock {
            MonitorStreamDiagnostics(
                droppedSnapshotDecodeCount: _droppedSnapshotDecodeCount,
                droppedSessionDecodeCount: _droppedSessionDecodeCount,
                oversizedFrameCount: _oversizedFrameCount,
                coalescedSnapshotCount: 0
            )
        }
    }

    func start() throws {
        exited.enter()
        process.terminationHandler = { [exited] _ in exited.leave() }
        do {
            try process.run()
        } catch {
            exited.leave()
            throw error
        }
        read(stdout) { [self] chunk in receive(chunk) }
        read(stderr) { [self] chunk in
            if errorText.count < 4096 { errorText.append(chunk.prefix(4096 - errorText.count)) }
        }
    }

    /// Synchronous shutdown used for app quit (`applicationWillTerminate`) and deterministic teardown.
    func stop(timeoutMilliseconds: Int) {
        try? stdin.fileHandleForWriting.close()
        guard let pid, pid > 0 else { return }
        process.terminate()
        let deadline = DispatchTime.now() + .milliseconds(max(0, timeoutMilliseconds))
        if exited.wait(timeout: deadline) == .timedOut, process.isRunning {
            _ = Darwin.kill(pid, SIGKILL)
            _ = exited.wait(timeout: .now() + .milliseconds(100))
        }
    }

    /// Non-blocking shutdown that closes stdin, sends `SIGTERM`, and schedules a background
    /// `SIGKILL` fallback off the caller's thread (never blocks `@MainActor`).
    func stopAsynchronously(timeoutMilliseconds: Int) {
        try? stdin.fileHandleForWriting.close()
        guard let pid, pid > 0 else { return }
        process.terminate()
        let grace = max(0, timeoutMilliseconds)
        Self.teardownQueue.async { [process, exited] in
            let deadline = DispatchTime.now() + .milliseconds(grace)
            if exited.wait(timeout: deadline) == .timedOut, process.isRunning {
                _ = Darwin.kill(pid, SIGKILL)
                _ = exited.wait(timeout: .now() + .milliseconds(100))
            }
        }
    }

    /// Suspends until this daemon's process exits (used so a replacement daemon can await socket release).
    func waitUntilExited(timeoutMilliseconds: Int = 350) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = LockedFlag()
            let resumeOnce: @Sendable () -> Void = {
                if resumed.testAndSet() {
                    continuation.resume()
                }
            }
            exited.notify(queue: Self.teardownQueue) {
                resumeOnce()
            }
            Self.teardownQueue.asyncAfter(deadline: .now() + .milliseconds(max(0, timeoutMilliseconds))) {
                resumeOnce()
            }
        }
    }

    func waitForExit() async -> (emittedSnapshot: Bool, reason: String) {
        await withCheckedContinuation { continuation in
            exited.notify(queue: queue) { [self] in
                drained.notify(queue: queue) { [self] in
                    if !discardingOversizedLine && !partialLine.isEmpty {
                        emit(partialLine)
                        partialLine.removeAll(keepingCapacity: false)
                    } else if discardingOversizedLine {
                        discardingOversizedLine = false
                        partialLine.removeAll(keepingCapacity: false)
                    }
                    let reason = Self.parseDisconnectReason(
                        exitStatus: process.terminationStatus,
                        stderrData: errorText
                    )
                    continuation.resume(returning: (emittedSnapshot, reason))
                }
            }
        }
    }

    static func parseDisconnectReason(exitStatus: Int32, stderrData: Data) -> String {
        let raw = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let structured = parseStructuredError(from: raw)
        if exitStatus == 75 || structured?.agentdeck_error == "EADDRINUSE" {
            return "agent-monitor 观测端口已被外部进程占用（EADDRINUSE），等待重连。"
        }
        if let structured,
           let detail = structured.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !detail.isEmpty {
            if let code = structured.agentdeck_error?.trimmingCharacters(in: .whitespacesAndNewlines),
               !code.isEmpty,
               code != "LISTEN_FAILED" {
                return "agent-monitor 观测流中断（\(code)）：\(detail)"
            }
            return "agent-monitor 观测流中断：\(detail)"
        }
        if !raw.isEmpty {
            return "agent-monitor 观测流中断：\(raw)"
        }
        return "agent-monitor 观测进程意外退出（状态码 \(exitStatus)），正在自动重启。"
    }

    private static func parseStructuredError(from raw: String) -> StructuredHostError? {
        guard !raw.isEmpty else { return nil }
        let decoder = JSONDecoder()
        if let data = raw.data(using: .utf8),
           let direct = try? decoder.decode(StructuredHostError.self, from: data),
           direct.agentdeck_error != nil || direct.message != nil {
            return direct
        }
        for line in raw.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                  let data = trimmed.data(using: .utf8),
                  let parsed = try? decoder.decode(StructuredHostError.self, from: data),
                  parsed.agentdeck_error != nil || parsed.message != nil else {
                continue
            }
            return parsed
        }
        return nil
    }

    private func read(_ pipe: Pipe, consume: @escaping @Sendable (Data) -> Void) {
        let handle = pipe.fileHandleForReading
        let channel = DispatchIO(type: .stream, fileDescriptor: handle.fileDescriptor, queue: queue) { _ in
            try? handle.close()
        }
        channel.setLimit(lowWater: 1)
        channel.setLimit(highWater: 64 * 1024)
        drained.enter()
        channel.read(offset: 0, length: Int.max, queue: queue) { [drained] done, bytes, _ in
            if let bytes, !bytes.isEmpty { consume(Data(bytes)) }
            if done {
                channel.close()
                drained.leave()
            }
        }
    }

    private func receive(_ chunk: Data) {
        // Only scan new bytes. A multi-byte character can span two pipe reads.
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            let segment = chunk[start..<newline]
            if discardingOversizedLine {
                discardingOversizedLine = false
                partialLine.removeAll(keepingCapacity: false)
            } else if partialLine.isEmpty {
                if segment.count > maxLineBytes {
                    recordOversizedFrame(byteCount: segment.count)
                } else {
                    emit(segment)
                }
            } else if partialLine.count + segment.count > maxLineBytes {
                recordOversizedFrame(byteCount: partialLine.count + segment.count)
                partialLine.removeAll(keepingCapacity: false)
            } else {
                partialLine.append(segment)
                emit(partialLine)
                partialLine.removeAll(keepingCapacity: true)
            }
            start = chunk.index(after: newline)
        }
        let trailing = chunk[start...]
        guard !trailing.isEmpty, !discardingOversizedLine else { return }
        if partialLine.count + trailing.count > maxLineBytes {
            recordOversizedFrame(byteCount: partialLine.count + trailing.count)
            partialLine.removeAll(keepingCapacity: false)
            discardingOversizedLine = true
        } else {
            partialLine.append(trailing)
        }
    }

    private func recordOversizedFrame(byteCount: Int) {
        diagLock.withLock { _oversizedFrameCount += 1 }
        Self.logger.warning("Discarded oversized agent-monitor stdout line (\(byteCount) bytes > \(self.maxLineBytes) cap)")
    }

    private func emit(_ line: Data) {
        guard !line.isEmpty else { return }
        let trimmedLine = trimASCIIWhitespace(line)
        guard !trimmedLine.isEmpty else { return }
        do {
            guard let decoded = try MonitorSnapshot.decodeNDJSONLineWithDiagnostics(trimmedLine, using: decoder) else {
                return
            }
            if decoded.droppedSessionCount > 0 {
                diagLock.withLock { _droppedSessionDecodeCount += decoded.droppedSessionCount }
                Self.logger.warning(
                    "Dropped \(decoded.droppedSessionCount) undecodable session(s) in snapshot: \(decoded.sampleError ?? "unknown", privacy: .public)"
                )
            }
            if !emittedSnapshot {
                emittedSnapshot = true
                emitEvent(.connected)
            }
            emitEvent(.snapshot(decoded.snapshot))
        } catch {
            diagLock.withLock { _droppedSnapshotDecodeCount += 1 }
            Self.logger.warning("Dropped undecodable agent-monitor stdout frame: \(String(describing: error), privacy: .public)")
        }
    }

    private func trimASCIIWhitespace(_ data: Data) -> Data {
        var low = data.startIndex
        var high = data.endIndex
        while low < high, isASCIIWhitespace(data[low]) {
            low = data.index(after: low)
        }
        while high > low, isASCIIWhitespace(data[data.index(before: high)]) {
            high = data.index(before: high)
        }
        return data[low..<high]
    }

    private func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func testAndSet() -> Bool {
        lock.withLock {
            if flag { return false }
            flag = true
            return true
        }
    }
}
