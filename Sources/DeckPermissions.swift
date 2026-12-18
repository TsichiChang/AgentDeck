import AppKit
@preconcurrency import ApplicationServices
import Foundation
@preconcurrency import IOKit.hid
import Security
@preconcurrency import UserNotifications

enum DeckPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case inputMonitoring
    case notifications

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: "辅助功能"
        case .inputMonitoring: "输入监控"
        case .notifications: "系统通知"
        }
    }

    var icon: String {
        switch self {
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard.badge.eye"
        case .notifications: "bell.badge.fill"
        }
    }

    var scopeSummary: String {
        switch self {
        case .accessibility:
            "未绑定槽位自动切到 T3 并触发 ⌘1–6 快捷键。"
        case .inputMonitoring:
            "读取 MADE90 专有接口并同步六键状态灯，不监听普通打字。"
        case .notifications:
            "任务完成、等待审批或失败时推送隐私安全通知横幅。"
        }
    }

    var systemSettingsURL: URL? {
        let raw: String
        switch self {
        case .accessibility:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .inputMonitoring:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .notifications:
            raw = "x-apple.systempreferences:com.apple.preference.notifications"
        }
        return URL(string: raw)
    }

    var settingsPathHint: String {
        switch self {
        case .accessibility: "系统设置 → 隐私与安全性 → 辅助功能"
        case .inputMonitoring: "系统设置 → 隐私与安全性 → 输入监控"
        case .notifications: "系统设置 → 通知 → AgentDeck"
        }
    }

    var requiresRestartAfterGrant: Bool {
        self == .inputMonitoring
    }
}

enum DeckPermissionStatus: Equatable, Sendable {
    case granted
    case notDetermined
    case denied
    case unavailable

    var isGranted: Bool { self == .granted }

    var badgeTitle: String {
        switch self {
        case .granted: "已授权"
        case .notDetermined: "未授权"
        case .denied: "未开启"
        case .unavailable: "未就绪"
        }
    }

    var statusHex: String {
        switch self {
        case .granted: "22C55E"
        case .notDetermined, .denied: "F59E0B"
        case .unavailable: "9BA2AD"
        }
    }
}

struct DeckPermissionSnapshot: Equatable, Sendable {
    var accessibility: DeckPermissionStatus = .notDetermined
    var inputMonitoring: DeckPermissionStatus = .notDetermined
    var notifications: DeckPermissionStatus = .notDetermined

    func status(for kind: DeckPermissionKind) -> DeckPermissionStatus {
        switch kind {
        case .accessibility: accessibility
        case .inputMonitoring: inputMonitoring
        case .notifications: notifications
        }
    }

    var grantedCount: Int {
        DeckPermissionKind.allCases.filter { status(for: $0).isGranted }.count
    }

    var totalCount: Int { DeckPermissionKind.allCases.count }
}

struct DeckPermissionRequirement: Equatable, Sendable {
    let kind: DeckPermissionKind
    let status: DeckPermissionStatus
    let neededByCurrentConfig: Bool
    let reasonBadge: String

    var needsAttention: Bool {
        neededByCurrentConfig && !status.isGranted
    }

    var primaryActionTitle: String {
        if status.isGranted { return "打开设置" }
        switch kind {
        case .accessibility:
            return "立即授权"
        case .inputMonitoring:
            return status == .notDetermined ? "请求并前往设置" : "打开系统设置"
        case .notifications:
            return status == .notDetermined ? "请求通知授权" : "打开系统设置"
        }
    }

    static func evaluate(snapshot: DeckPermissionSnapshot, preferences: DeckPreferences) -> [DeckPermissionRequirement] {
        let hasUnboundSlot = preferences.indexedSlotProjects.count < SessionBoard.size
        return [
            DeckPermissionRequirement(
                kind: .accessibility,
                status: snapshot.accessibility,
                neededByCurrentConfig: hasUnboundSlot,
                reasonBadge: hasUnboundSlot ? "未绑定槽位需要" : "可选"
            ),
            DeckPermissionRequirement(
                kind: .inputMonitoring,
                status: snapshot.inputMonitoring,
                neededByCurrentConfig: preferences.nativeKeyboard,
                reasonBadge: preferences.nativeKeyboard ? "实体键盘已开启" : "未启用"
            ),
            DeckPermissionRequirement(
                kind: .notifications,
                status: snapshot.notifications,
                neededByCurrentConfig: preferences.notifications,
                reasonBadge: preferences.notifications ? "通知已开启" : "未启用"
            )
        ]
    }
}

enum DeckSigningStatus: Equatable, Sendable {
    case stable(authority: String)
    case adHoc

    var isStable: Bool {
        if case .stable = self { return true }
        return false
    }

    static func inspectCurrentProcess() -> DeckSigningStatus {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return .adHoc }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return .adHoc }
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return .adHoc }
        if let flags = info[kSecCodeInfoFlags as String] as? UInt32,
           (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return .adHoc
        }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return .stable(authority: team)
        }
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first,
           let summary = SecCertificateCopySubjectSummary(leaf) as String? {
            return .stable(authority: summary)
        }
        return .adHoc
    }
}

/// Event-driven macOS permission inspector and quick-grant helper (zero background polling).
/// Re-checks only on explicit refresh, Settings appearance, or app reactivation after returning from System Settings.
@MainActor final class DeckPermissionsMonitor: ObservableObject {
    @Published private(set) var snapshot = DeckPermissionSnapshot()
    @Published private(set) var signingStatus: DeckSigningStatus = DeckSigningStatus.inspectCurrentProcess()
    @Published private(set) var lastChecked: Date?
    @Published private(set) var statusNote: String?
    var onSnapshotChanged: ((DeckPermissionSnapshot) -> Void)?

    private func applySnapshot(_ next: DeckPermissionSnapshot) {
        guard snapshot != next else { return }
        snapshot = next
        onSnapshotChanged?(next)
    }

    func refresh() {
        let accessibilityGranted = AXIsProcessTrusted()
        let hidAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let inputStatus: DeckPermissionStatus = switch hidAccess {
        case kIOHIDAccessTypeGranted: .granted
        case kIOHIDAccessTypeDenied: .denied
        default: .notDetermined
        }

        var updated = snapshot
        updated.accessibility = accessibilityGranted ? .granted : .denied
        updated.inputMonitoring = inputStatus
        if Bundle.main.bundleIdentifier == nil {
            updated.notifications = .unavailable
            applySnapshot(updated)
            lastChecked = Date()
            return
        }
        applySnapshot(updated)
        lastChecked = Date()

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let nextStatus: DeckPermissionStatus = switch settings.authorizationStatus {
            case .authorized, .provisional: .granted
            case .denied: .denied
            case .notDetermined: .notDetermined
            @unknown default: .notDetermined
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var next = self.snapshot
                next.notifications = nextStatus
                self.applySnapshot(next)
            }
        }
    }

    func requestOrOpen(_ kind: DeckPermissionKind, onGranted: (@MainActor @Sendable () -> Void)? = nil) {
        statusNote = nil
        switch kind {
        case .accessibility:
            if !snapshot.accessibility.isGranted {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                openSystemSettings(for: .accessibility)
                statusNote = "已在「辅助功能」注册 AgentDeck；勾选后切回应用将自动生效，无需重启。"
            } else {
                openSystemSettings(for: .accessibility)
            }
            refresh()

        case .inputMonitoring:
            if !snapshot.inputMonitoring.isGranted {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                openSystemSettings(for: .inputMonitoring)
                statusNote = "请在「输入监控」勾选 AgentDeck；授权变更后点击下方「重启应用」立即生效。"
            } else {
                openSystemSettings(for: .inputMonitoring)
            }
            refresh()

        case .notifications:
            guard Bundle.main.bundleIdentifier != nil else {
                openSystemSettings(for: .notifications)
                return
            }
            if snapshot.notifications == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, error in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.refresh()
                        if allowed {
                            self.statusNote = "系统通知权限已授予。"
                            onGranted?()
                        } else if let error {
                            self.statusNote = "通知授权未完成：\(error.localizedDescription)"
                        } else {
                            self.statusNote = "通知权限未开启，可点击「打开系统设置」重新启用。"
                        }
                    }
                }
            } else {
                openSystemSettings(for: .notifications)
            }
        }
    }

    func openSystemSettings(for kind: DeckPermissionKind) {
        guard let url = kind.systemSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    func sendTestNotification(completion: @escaping @MainActor @Sendable (String) -> Void) {
        guard Bundle.main.bundleIdentifier != nil else {
            completion("当前运行环境未包含应用包标识，无法发送系统通知。")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "AgentDeck · 通知测试"
        content.body = "这是一条隐私安全测试横幅，不包含任何项目或会话名称。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "agentdeck-test-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            Task { @MainActor in
                if let error {
                    completion("测试通知发送失败：\(error.localizedDescription)")
                } else {
                    completion("已发送测试通知；若未弹出请检查系统专注模式设置。")
                }
            }
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Clears stale macOS TCC entries (e.g. from older ad-hoc CDHash builds) for this bundle ID
    /// using Apple's built-in `tccutil reset`, so fresh authorization binds cleanly.
    func resetStaleTCCEntries() {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            for service in ["Accessibility", "ListenEvent"] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                proc.arguments = ["reset", service, bundleID]
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus != 0 { failures.append(service) }
                } catch {
                    failures.append(service)
                }
            }
            let failedServices = failures
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.refresh()
                if failedServices.isEmpty {
                    self.statusNote = "已清除旧版本残留的「辅助功能 / 输入监控」授权缓存。请重新点击上方「立即授权 / 请求并前往设置」勾选一次，之后输入监控点击「重启应用」即可生效。"
                } else {
                    self.statusNote = "部分旧授权未能自动清理（\(failedServices.joined(separator: ", "))），请在系统设置中选中旧的 AgentDeck 点「-」删除后再重新添加。"
                }
            }
        }
    }

    func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { return }
        let currentPID = String(ProcessInfo.processInfo.processIdentifier)
        // Wait for this process to finish applicationWillTerminate (releasing MADE90 HID/ambient handles)
        // before spawning the replacement instance, bounded at 4 seconds.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            #"i=0; while kill -0 "$1" 2>/dev/null && [ "$i" -lt 40 ]; do sleep 0.1; i=$((i + 1)); done; /usr/bin/open -n "$2""#,
            "_",
            currentPID,
            appURL.path
        ]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch {
            statusNote = "无法自动重启应用：\(error.localizedDescription)"
        }
    }
}
