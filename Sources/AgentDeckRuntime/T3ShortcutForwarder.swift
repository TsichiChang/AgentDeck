import AgentDeckDomain
import Carbon.HIToolbox
import Foundation

/// `@MainActor` serialized T3 desktop activation and opt-in Accessibility/`CGEvent` `⌘1…⌘9`
/// sidebar shortcut forwarding.
public final class T3ShortcutForwarder: @unchecked Sendable {
    /// Exact non-contiguous Apple ANSI Carbon virtual keycodes for `1…9`:
    /// `0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19`.
    nonisolated public static let sidebarKeyCodes: [Int: CGKeyCode] = [
        1: CGKeyCode(kVK_ANSI_1), // 0x12
        2: CGKeyCode(kVK_ANSI_2), // 0x13
        3: CGKeyCode(kVK_ANSI_3), // 0x14
        4: CGKeyCode(kVK_ANSI_4), // 0x15
        5: CGKeyCode(kVK_ANSI_5), // 0x17
        6: CGKeyCode(kVK_ANSI_6), // 0x16
        7: CGKeyCode(kVK_ANSI_7), // 0x1A
        8: CGKeyCode(kVK_ANSI_8), // 0x1C
        9: CGKeyCode(kVK_ANSI_9)  // 0x19
    ]

    nonisolated public static func keyCode(forSidebarDigit digit: Int) -> CGKeyCode? {
        sidebarKeyCodes[digit]
    }

    private let system: any T3SystemBackend
    private let fallbackAppURLProvider: @Sendable () -> URL?

    @MainActor private var promptedAccessibility = false
    @MainActor private var latestShortcutID: UInt64 = 0
    @MainActor private var inFlightShortcut: Task<Void, Never>?

    public init(
        system: any T3SystemBackend = MacT3SystemBackend(),
        fallbackAppURLProvider: @escaping @Sendable () -> URL? = { nil }
    ) {
        self.system = system
        self.fallbackAppURLProvider = fallbackAppURLProvider
    }

    @MainActor
    public func activateApp() async -> Bool {
        await system.activateT3App(fallbackAppURL: fallbackAppURLProvider())
    }

    /// Show T3 Code and press Cmd+1...Cmd+9. Returns nil on success or a user-facing message.
    @MainActor
    public func activateAndSelectShortcut(_ digit: Int) async -> String? {
        guard let keyCode = Self.sidebarKeyCodes[digit] else {
            return "无效的 T3 侧边栏快切编号 ⌘\(digit)（仅支持 1–9）。"
        }
        latestShortcutID &+= 1
        let requestID = latestShortcutID
        let previous = inFlightShortcut
        var outcome: String?
        let task = Task { @MainActor in
            await previous?.value
            defer {
                if self.latestShortcutID == requestID {
                    self.inFlightShortcut = nil
                }
            }
            guard self.latestShortcutID == requestID else { return }
            outcome = await self.performShortcut(digit: digit, keyCode: keyCode, requestID: requestID)
        }
        inFlightShortcut = task
        await task.value
        return outcome
    }

    @MainActor
    private func performShortcut(digit: Int, keyCode: CGKeyCode, requestID: UInt64) async -> String? {
        let activated = await activateApp()
        guard latestShortcutID == requestID else { return nil }
        guard activated else {
            return "未找到正在运行的 T3 Code 应用，请先打开 T3 Code。"
        }
        let shouldPrompt = !promptedAccessibility
        guard system.isAccessibilityTrusted(prompt: shouldPrompt) else {
            promptedAccessibility = true
            return "已切到 T3，但缺少「辅助功能」权限无法发送 ⌘\(digit)。请在「系统设置 → 隐私与安全性 → 辅助功能」勾选 AgentDeck。"
        }
        guard await system.postCommandKeyShortcut(keyCode: keyCode) else {
            return "无法生成 ⌘\(digit) 键盘事件。"
        }
        return nil
    }
}
