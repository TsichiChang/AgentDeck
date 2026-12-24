import Darwin
import Foundation

/// A single process and its pipes. The serial queue owns all decoding state.
/// Each pipe has one reader from launch through EOF, including after termination.
final class MonitorDaemon: @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private let exited = DispatchGroup()
    private let drained = DispatchGroup()
    private let queue = DispatchQueue(label: "AgentDeck.monitor.output", qos: .utility)
    private let output: AsyncStream<AgentMonitorStreamEvent>.Continuation
    private var partialLine = Data()
    private var errorText = Data()
    private var emittedSnapshot = false

    init(
        homeDir: String,
        options: AgentMonitorRuntime.MonitorOptions,
        node: ResolvedNodeRuntime,
        runtimeDirectory: URL,
        output: AsyncStream<AgentMonitorStreamEvent>.Continuation
    ) {
        self.output = output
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

    func waitForExit() async -> (emittedSnapshot: Bool, reason: String) {
        await withCheckedContinuation { continuation in
            exited.notify(queue: queue) { [self] in
                drained.notify(queue: queue) { [self] in
                    if !partialLine.isEmpty { emit(partialLine) }
                    let message = String(decoding: errorText, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    let status = process.terminationStatus
                    let reason: String
                    if status == 75 {
                        reason = "agent-monitor 观测端口已被外部进程占用（EADDRINUSE），等待重连。"
                    } else if !message.isEmpty {
                        reason = "agent-monitor 观测流中断：\(message)"
                    } else {
                        reason = "agent-monitor 观测进程意外退出（状态码 \(status)），正在自动重启。"
                    }
                    continuation.resume(returning: (emittedSnapshot, reason))
                }
            }
        }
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
            if partialLine.isEmpty {
                emit(chunk[start..<newline])
            } else {
                partialLine.append(chunk[start..<newline])
                emit(partialLine)
                partialLine.removeAll(keepingCapacity: true)
            }
            start = chunk.index(after: newline)
        }
        partialLine.append(chunk[start...])
    }

    private func emit(_ line: Data) {
        guard let snapshot = try? MonitorSnapshot.decodeNDJSONLine(line) else { return }
        if !emittedSnapshot {
            emittedSnapshot = true
            output.yield(.connected)
        }
        output.yield(.snapshot(snapshot))
    }
}
