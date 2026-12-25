import AgentDeckDomain
import Foundation

public struct T3Failure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
}

public struct T3ActionReceipt: Equatable, Sendable {
    public var threadId: String?
    public var delivery: String?

    public init(threadId: String? = nil, delivery: String? = nil) {
        self.threadId = threadId?.nonEmptyTrimmed
        self.delivery = delivery?.nonEmptyTrimmed
    }
}

/// Optional `t3` CLI write-action client (`t3 thread send`, `t3 thread start`) gated behind `CommandGate`.
public struct T3ActionClient: HostActionPerforming, Sendable {
    private struct RawThreadCommandResponse: Decodable {
        var threadId: String?
        var delivery: String?
    }

    private let executableProvider: @Sendable () -> String
    private let availabilityProvider: @Sendable () -> Bool
    private let system: any T3SystemBackend

    public init(
        executableProvider: @escaping @Sendable () -> String,
        availabilityProvider: @escaping @Sendable () -> Bool = { true },
        system: any T3SystemBackend = MacT3SystemBackend()
    ) {
        self.executableProvider = executableProvider
        self.availabilityProvider = availabilityProvider
        self.system = system
    }

    public var hostKind: DeckHostKind { .t3 }

    public var isActionAvailable: Bool {
        availabilityProvider()
    }

    @discardableResult
    public func perform(_ intent: ActionIntent) async throws -> T3ActionReceipt {
        let args: [String]
        let fallbackThreadId: String?
        switch intent.target {
        case .existing(let sessionID, _, _):
            args = ["thread", "send", "--json", sessionID, "-"]
            fallbackThreadId = sessionID
        case .new(let project):
            args = ["thread", "start", "--json", project.path, "-"]
            fallbackThreadId = nil
        }
        let data = try await invokeCommand(args, input: intent.prompt, timeout: 20)
        if let decoded = try? JSONDecoder().decode(RawThreadCommandResponse.self, from: data) {
            return T3ActionReceipt(
                threadId: decoded.threadId?.nonEmptyTrimmed ?? fallbackThreadId,
                delivery: decoded.delivery
            )
        }
        let plain = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let singleToken = (!plain.isEmpty && !plain.contains("{") && !plain.contains(where: \.isWhitespace)) ? plain : nil
        return T3ActionReceipt(threadId: singleToken ?? fallbackThreadId, delivery: nil)
    }

    public func performAction(_ intent: ActionIntent) async throws -> HostActionReceipt {
        let receipt = try await perform(intent)
        return HostActionReceipt(
            hostKind: .t3,
            targetSessionId: receipt.threadId,
            delivery: receipt.delivery
        )
    }

    func invokeCommand(_ args: [String], input: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let resolvedExecutable = executableProvider()
        guard system.isExecutableFile(atPath: resolvedExecutable) else {
            throw T3Failure(message: "找不到 T3 CLI：\(resolvedExecutable)")
        }
        let output = try await system.runCLI(
            executable: resolvedExecutable,
            arguments: args,
            stdinData: Data((input ?? "").utf8),
            timeout: timeout,
            gracePeriod: 0.25
        )
        if output.timedOut {
            throw T3Failure(message: "T3 请求超时。若操作已被接受，请到 T3 查看，不要直接重试。")
        }
        if output.exitCode != 0 {
            let diagnostic = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw T3Failure(
                message: diagnostic.isEmpty
                    ? "T3 CLI 退出码 \(output.exitCode)"
                    : String(diagnostic.prefix(1000))
            )
        }
        return output.stdout
    }
}
