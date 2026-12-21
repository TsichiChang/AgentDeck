import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Abstracts macOS desktop interaction with the T3 Code app so tests stay pure
/// and never launch external applications or synthesize keyboard events.
public protocol T3DesktopControlling: Sendable {
    /// Show T3 Code and press Cmd+1...Cmd+6. Returns nil on success or a user-facing message.
    @MainActor func activateAndSelectShortcut(_ slotNumber: Int) async -> String?
    /// Open a specific thread link in T3 Code Desktop (or fallback URL handler).
    @MainActor func openThread(_ session: DeckSession) async -> Bool
    /// Bring T3 Code Desktop to the foreground.
    @MainActor func activateApp() async -> Bool
}

public struct NoopT3DesktopController: T3DesktopControlling {
    public init() {}
    @MainActor public func activateAndSelectShortcut(_ slotNumber: Int) async -> String? { nil }
    @MainActor public func openThread(_ session: DeckSession) async -> Bool { false }
    @MainActor public func activateApp() async -> Bool { false }
}

@MainActor final class MacT3DesktopController: T3DesktopControlling {
    private static let bundleID = "com.t3tools.t3code"
    private static let slotKeyCodes: [Int: CGKeyCode] = [
        1: CGKeyCode(kVK_ANSI_1),
        2: CGKeyCode(kVK_ANSI_2),
        3: CGKeyCode(kVK_ANSI_3),
        4: CGKeyCode(kVK_ANSI_4),
        5: CGKeyCode(kVK_ANSI_5),
        6: CGKeyCode(kVK_ANSI_6)
    ]
    private var promptedAccessibility = false
    private var latestShortcutID: UInt64 = 0
    private var inFlightShortcut: Task<Void, Never>?

    private func runningApp() -> NSRunningApplication? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first {
            return app
        }
        return NSWorkspace.shared.runningApplications.first {
            ($0.localizedName ?? "").localizedCaseInsensitiveContains("T3 Code")
        }
    }

    private func appURL() -> URL? {
        runningApp()?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID)
    }

    private func isFrontmost() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.bundleIdentifier == Self.bundleID
            || (front.localizedName ?? "").localizedCaseInsensitiveContains("T3 Code")
    }

    func activateApp() async -> Bool {
        if isFrontmost(), runningApp()?.isHidden != true {
            return true
        }
        let wasRunning = runningApp() != nil
        if let app = runningApp() {
            app.unhide()
            if let url = app.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            } else {
                _ = app.activate()
            }
        } else if let url = appURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } else {
            return false
        }
        let maxWaitMs = wasRunning ? 700 : 1500
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(maxWaitMs))
        while !isFrontmost() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if isFrontmost() {
            try? await Task.sleep(for: .milliseconds(55))
        }
        return isFrontmost()
    }

    func activateAndSelectShortcut(_ slotNumber: Int) async -> String? {
        guard let keyCode = Self.slotKeyCodes[slotNumber] else { return "无效的槽位快捷键 ⌘\(slotNumber)。" }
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
            outcome = await self.performShortcut(slotNumber: slotNumber, keyCode: keyCode, requestID: requestID)
        }
        inFlightShortcut = task
        await task.value
        return outcome
    }

    private func performShortcut(slotNumber: Int, keyCode: CGKeyCode, requestID: UInt64) async -> String? {
        let activated = await activateApp()
        guard latestShortcutID == requestID else { return nil }
        guard activated else {
            return "未找到正在运行的 T3 Code 应用，请先打开 T3 Code。"
        }
        guard AXIsProcessTrusted() else {
            if !promptedAccessibility {
                promptedAccessibility = true
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            return "已切到 T3，但缺少「辅助功能」权限无法发送 ⌘\(slotNumber)。请在「系统设置 → 隐私与安全性 → 辅助功能」勾选 AgentDeck。"
        }
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return "无法生成 ⌘\(slotNumber) 键盘事件。"
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(15))
        keyUp.post(tap: .cghidEventTap)
        return nil
    }

    func openThread(_ session: DeckSession) async -> Bool {
        guard let raw = session.externalLink, let url = URL(string: raw),
              (url.scheme == "https" && url.host == "app.t3.codes") || url.scheme == "t3code" else {
            return false
        }
        if let appURL = appURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                return true
            } catch {
                // Fall back to default URL handler below.
            }
        }
        return NSWorkspace.shared.open(url)
    }
}
