import Foundation

/// First-arrival test using the production HID controller, without a T3 client,
/// preferences, ordinary keyboard input, or action-key bindings.
@MainActor enum Made90ArrivalCheck {
    struct Options {
        let seconds: Int
        let lights: Bool

        init?(arguments: [String]) {
            var seconds = 30, lights = false, seen = Set<String>()
            var index = 0
            while index < arguments.count {
                let arg = arguments[index]; index += 1
                guard seen.insert(arg).inserted else { return nil }
                switch arg {
                case "--made90-check": break
                case "--lights": lights = true
                case "--seconds":
                    guard index < arguments.count, let count = Int(arguments[index]), (1...120).contains(count) else { return nil }
                    seconds = count; index += 1
                default: return nil
                }
            }
            guard seen.contains("--made90-check") else { return nil }
            self.seconds = seconds; self.lights = lights
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func testFrame() -> DeckFrame {
        let colors = ["FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF"]
        return DeckFrame(slots: colors.enumerated().map { index, color in
            DeckFrame.Light(slot: index + 1, color: color, state: "idle")
        }, ambient: nil)
    }

    static func run(_ options: Options) async -> Int32 {
        let controller = Made90HIDController()
        let frame = testFrame()
        log("MADE90 首次联调（最多 \(options.seconds) 秒）。请先关闭 AgentDeck GUI/Codex App；完成 HIVE Codex 模式设置后退出 HIVE。")
        log("版本验证成功后，逐个短按并释放 A1–A6，再重复一次。只记录六个 Agent 键，不接入 T3。")
        if options.lights { log("已显式启用状态灯测试：A1–A6 预期红、绿、蓝、黄、紫、青；请目视确认。") }
        controller.start(frame: { frame }, input: { input in
            if case .slot(let slot) = input { log("A\(slot + 1) 已识别") }
        }, status: { log($0) }, statusLights: options.lights)
        let deadline = ContinuousClock.now.advanced(by: .seconds(options.seconds))
        while ContinuousClock.now < deadline {
            let result = controller.snapshot()
            if !options.lights && result.ready && result.allSixKeysRepeated { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let result = controller.snapshot()
        let closed = await controller.stopAndWait()
        let passed = result.ready && result.allSixKeysRepeated && closed &&
            (!options.lights || (result.outputBatchesAccepted > 0 && result.outputFailures == 0))
        struct Output: Encodable {
            let passed: Bool
            let closed: Bool
            let t3Connected = false
            let result: Made90HIDController.Snapshot
        }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(Output(passed: passed, closed: closed, result: result)))
            print()
            return passed ? 0 : 1
        } catch {
            log("无法生成诊断结果：\(error.localizedDescription)")
            return 1
        }
    }
}
