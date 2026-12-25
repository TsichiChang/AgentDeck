import AgentDeckDomain
import AppKit
@preconcurrency import ApplicationServices
import Foundation
import Security
@preconcurrency import UserNotifications

public enum DeckPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case notifications

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .accessibility: "辅助功能"
        case .notifications: "系统通知"
        }
    }

    public var icon: String {
        switch self {
        case .accessibility: "accessibility"
        case .notifications: "bell.badge.fill"
        }
    }

    public var scopeSummary: String {
        switch self {
        case .accessibility:
            "仅在用快捷键切换 T3 侧边栏会话时需要。"
        case .notifications:
            "会话完成、需要回复或失败时提醒你。"
        }
    }

    public var systemSettingsURL: URL? {
        let raw: String
        switch self {
        case .accessibility:
            raw = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .notifications:
            raw = "x-apple.systempreferences:com.apple.preference.notifications"
        }
        return URL(string: raw)
    }

    public var settingsPathHint: String {
        switch self {
        case .accessibility: "系统设置 → 隐私与安全性 → 辅助功能"
        case .notifications: "系统设置 → 通知 → AgentDeck"
        }
    }
}

public enum DeckPermissionStatus: Equatable, Sendable {
    case granted
    case notDetermined
    case denied
    case unavailable

    public var isGranted: Bool { self == .granted }

    public var badgeTitle: String {
        switch self {
        case .granted: "已授权"
        case .notDetermined: "未授权"
        case .denied: "未开启"
        case .unavailable: "未就绪"
        }
    }

    public var statusHex: String {
        switch self {
        case .granted: "22C55E"
        case .notDetermined, .denied: "F59E0B"
        case .unavailable: "9BA2AD"
        }
    }
}

public struct DeckPermissionSnapshot: Equatable, Sendable {
    public var accessibility: DeckPermissionStatus = .notDetermined
    public var notifications: DeckPermissionStatus = .notDetermined

    public init(
        accessibility: DeckPermissionStatus = .notDetermined,
        notifications: DeckPermissionStatus = .notDetermined
    ) {
        self.accessibility = accessibility
        self.notifications = notifications
    }

    public func status(for kind: DeckPermissionKind) -> DeckPermissionStatus {
        switch kind {
        case .accessibility: accessibility
        case .notifications: notifications
        }
    }

    public var grantedCount: Int {
        DeckPermissionKind.allCases.filter { status(for: $0).isGranted }.count
    }

    public var totalCount: Int { DeckPermissionKind.allCases.count }
}

public struct DeckPermissionRequirement: Equatable, Sendable {
    public let kind: DeckPermissionKind
    public let status: DeckPermissionStatus
    public let neededByCurrentConfig: Bool
    public let reasonBadge: String

    public var needsAttention: Bool {
        neededByCurrentConfig && !status.isGranted
    }

    public var primaryActionTitle: String {
        if status.isGranted { return "打开设置" }
        switch kind {
        case .accessibility:
            return "立即授权"
        case .notifications:
            return status == .notDetermined ? "请求通知授权" : "打开系统设置"
        }
    }

    public static func evaluate(
        snapshot: DeckPermissionSnapshot,
        preferences: DeckPreferences,
        t3DetectedAvailable: Bool = true
    ) -> [DeckPermissionRequirement] {
        let t3Active = preferences.isT3Enabled(detectedAvailable: t3DetectedAvailable)
        let needsSyntheticT3Shortcut = t3Active && preferences.hotkeyBindings.hasAnyT3SidebarShortcut
        return [
            DeckPermissionRequirement(
                kind: .accessibility,
                status: snapshot.accessibility,
                neededByCurrentConfig: needsSyntheticT3Shortcut,
                reasonBadge: needsSyntheticT3Shortcut ? "T3 快捷键需要" : "可选"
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

public struct DeckPermissionSummary: Equatable, Sendable {
    public let requirements: [DeckPermissionRequirement]
    public let missing: [DeckPermissionRequirement]

    public var missingCount: Int { missing.count }
    public var hasMissing: Bool { !missing.isEmpty }

    public init(requirements: [DeckPermissionRequirement]) {
        self.requirements = requirements
        self.missing = requirements.filter(\.needsAttention)
    }
}

package enum DeckSigningStatus: Equatable, Sendable {
    case stable(authority: String)
    case adHoc

    package var isStable: Bool {
        if case .stable = self { return true }
        return false
    }

    package static func inspectCurrentProcess() -> DeckSigningStatus {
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

package struct DeckPermissionProbes: Sendable {
    package let checkAccessibility: @Sendable () -> Bool
    package let hasBundleIdentifier: @Sendable () -> Bool
    package let checkNotifications: @Sendable (@escaping @Sendable (DeckPermissionStatus) -> Void) -> Void

    package init(
        checkAccessibility: @escaping @Sendable () -> Bool,
        hasBundleIdentifier: @escaping @Sendable () -> Bool,
        checkNotifications: @escaping @Sendable (@escaping @Sendable (DeckPermissionStatus) -> Void) -> Void
    ) {
        self.checkAccessibility = checkAccessibility
        self.hasBundleIdentifier = hasBundleIdentifier
        self.checkNotifications = checkNotifications
    }

    package static let live = DeckPermissionProbes(
        checkAccessibility: { AXIsProcessTrusted() },
        hasBundleIdentifier: { Bundle.main.bundleIdentifier != nil },
        checkNotifications: { completion in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let nextStatus: DeckPermissionStatus = switch settings.authorizationStatus {
                case .authorized, .provisional: .granted
                case .denied: .denied
                case .notDetermined: .notDetermined
                @unknown default: .notDetermined
                }
                completion(nextStatus)
            }
        }
    )
}

/// Event-driven macOS permission inspector and quick-grant helper (zero background polling).
/// Re-checks only on explicit refresh, Settings/popover opening, or app reactivation after returning from System Settings.
@MainActor package final class DeckPermissionsMonitor: ObservableObject {
    package static let defaultCoalescingInterval: TimeInterval = 0.25

    @Published package private(set) var snapshot: DeckPermissionSnapshot
    @Published package private(set) var signingStatus: DeckSigningStatus
    @Published package private(set) var lastChecked: Date?
    @Published package private(set) var statusNote: String?
    package var onSnapshotChanged: ((DeckPermissionSnapshot) -> Void)?

    private let coalescingInterval: TimeInterval
    private let now: () -> Date
    private let probes: DeckPermissionProbes
    private var lastRefreshStart: Date?
    private var refreshGeneration: UInt64 = 0

    package init(
        initialSnapshot: DeckPermissionSnapshot = DeckPermissionSnapshot(),
        signingStatus: DeckSigningStatus? = nil,
        coalescingInterval: TimeInterval = DeckPermissionsMonitor.defaultCoalescingInterval,
        now: @escaping () -> Date = Date.init,
        probes: DeckPermissionProbes = .live
    ) {
        self.snapshot = initialSnapshot
        self.signingStatus = signingStatus ?? DeckSigningStatus.inspectCurrentProcess()
        self.coalescingInterval = coalescingInterval
        self.now = now
        self.probes = probes
    }

    package func evaluatedRequirements(
        for preferences: DeckPreferences,
        t3DetectedAvailable: Bool = true
    ) -> [DeckPermissionRequirement] {
        DeckPermissionRequirement.evaluate(
            snapshot: snapshot,
            preferences: preferences,
            t3DetectedAvailable: t3DetectedAvailable
        )
    }

    package func requirementsSummary(
        for preferences: DeckPreferences,
        t3DetectedAvailable: Bool = true
    ) -> DeckPermissionSummary {
        DeckPermissionSummary(
            requirements: evaluatedRequirements(
                for: preferences,
                t3DetectedAvailable: t3DetectedAvailable
            )
        )
    }

    package func evaluatedRequirements(for store: DeckStore) -> [DeckPermissionRequirement] {
        evaluatedRequirements(
            for: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
    }

    package func requirementsSummary(for store: DeckStore) -> DeckPermissionSummary {
        requirementsSummary(
            for: store.preferences,
            t3DetectedAvailable: store.t3Availability.isAvailable
        )
    }

    private func applySnapshot(_ next: DeckPermissionSnapshot) {
        guard snapshot != next else { return }
        snapshot = next
        onSnapshotChanged?(next)
    }

    package func refresh(force: Bool = false) {
        let currentTime = now()
        if !force, let lastRefreshStart {
            let elapsed = currentTime.timeIntervalSince(lastRefreshStart)
            if elapsed >= 0 && elapsed < coalescingInterval {
                return
            }
        }
        lastRefreshStart = currentTime

        let accessibilityGranted = probes.checkAccessibility()

        var updated = snapshot
        updated.accessibility = accessibilityGranted ? .granted : .denied
        if !probes.hasBundleIdentifier() {
            updated.notifications = .unavailable
            applySnapshot(updated)
            lastChecked = currentTime
            return
        }
        applySnapshot(updated)
        lastChecked = currentTime

        refreshGeneration &+= 1
        let generation = refreshGeneration
        probes.checkNotifications { [weak self] nextStatus in
            Task { @MainActor [weak self] in
                guard let self, self.refreshGeneration == generation else { return }
                var next = self.snapshot
                next.notifications = nextStatus
                self.applySnapshot(next)
            }
        }
    }

    package func requestOrOpen(_ kind: DeckPermissionKind, onGranted: (@MainActor @Sendable () -> Void)? = nil) {
        statusNote = nil
        switch kind {
        case .accessibility:
            if !snapshot.accessibility.isGranted {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                openSystemSettings(for: .accessibility)
                statusNote = "在「辅助功能」中允许 AgentDeck，切回应用即可生效。"
            } else {
                openSystemSettings(for: .accessibility)
            }
            refresh(force: true)

        case .notifications:
            guard probes.hasBundleIdentifier() else {
                openSystemSettings(for: .notifications)
                return
            }
            if snapshot.notifications == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] allowed, error in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.refresh(force: true)
                        if allowed {
                            self.statusNote = "系统通知权限已授予。"
                            onGranted?()
                        } else if let error {
                            self.statusNote = "通知授权未完成：\(error.localizedDescription)"
                        } else {
                            self.statusNote = "请在系统设置中允许 AgentDeck 发送通知。"
                        }
                    }
                }
            } else {
                openSystemSettings(for: .notifications)
            }
        }
    }

    package func openSystemSettings(for kind: DeckPermissionKind) {
        guard let url = kind.systemSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    package func sendTestNotification(completion: @escaping @MainActor @Sendable (String) -> Void) {
        guard Bundle.main.bundleIdentifier != nil else {
            completion("当前运行环境未包含应用包标识，无法发送系统通知。")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "AgentDeck · 通知测试"
        content.body = "你可以收到会话提醒了。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "agentdeck-test-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            Task { @MainActor in
                if let error {
                    completion("测试通知发送失败：\(error.localizedDescription)")
                } else {
                    completion("已发送测试通知。若未收到，请检查专注模式。")
                }
            }
        }
    }

    package func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Clears stale macOS TCC entries (e.g. from older ad-hoc CDHash builds) for this bundle ID
    /// using Apple's built-in `tccutil reset`, so fresh authorization binds cleanly.
    package func resetStaleTCCEntries() {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            for service in ["Accessibility"] {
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
                self.refresh(force: true)
                if failedServices.isEmpty {
                    self.statusNote = "已重置授权。请点击「立即授权」，重新允许 AgentDeck 使用辅助功能。"
                } else {
                    self.statusNote = "部分旧授权未能自动清理（\(failedServices.joined(separator: ", "))），请在系统设置中选中旧的 AgentDeck 点「-」删除后再重新添加。"
                }
            }
        }
    }

    package func relaunchApp() {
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
