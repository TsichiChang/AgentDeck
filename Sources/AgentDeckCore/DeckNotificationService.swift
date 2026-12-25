import Foundation
@preconcurrency import UserNotifications

/// Lightweight seam over `UNUserNotificationCenter` enabling deterministic tests without
/// touching the live bundle-backed notification center in unbundled CLI/XCTest environments.
struct NotificationCenterBridge: Sendable {
    let requestAuthorization: @Sendable (@escaping @Sendable (Bool, String?) -> Void) -> Void
    let queryAuthorization: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    let deliver: @Sendable (_ title: String, _ body: String) -> Void

    static let live = NotificationCenterBridge(
        requestAuthorization: { completion in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, error in
                completion(allowed, error?.localizedDescription)
            }
        },
        queryAuthorization: { completion in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                completion(allowed)
            }
        },
        deliver: { title, body in
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            )
        }
    )
}

/// Owns `UNUserNotificationCenter` authorization state, stale-callback generation guarding,
/// and session transition notification delivery.
@MainActor
final class DeckNotificationService {
    private let bridge: NotificationCenterBridge
    private let currentPermissionGranted: @MainActor () -> Bool
    private let refreshPermissionsForced: @MainActor () -> Void
    private let onErrorMessage: @MainActor (String) -> Void

    private(set) var isEnabled = false
    private(set) var isAllowed = false
    private var generation = 0

    init(
        bridge: NotificationCenterBridge = .live,
        currentPermissionGranted: @escaping @MainActor () -> Bool,
        refreshPermissionsForced: @escaping @MainActor () -> Void,
        onErrorMessage: @escaping @MainActor (String) -> Void
    ) {
        self.bridge = bridge
        self.currentPermissionGranted = currentPermissionGranted
        self.refreshPermissionsForced = refreshPermissionsForced
        self.onErrorMessage = onErrorMessage
    }

    func syncPermissionSnapshot(_ snapshot: DeckPermissionSnapshot) {
        isAllowed = snapshot.notifications.isGranted
    }

    func updateEnabled(_ enabled: Bool, requestPermission: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        isAllowed = currentPermissionGranted()
        generation += 1
        let activeGeneration = generation
        guard enabled else { return }

        if requestPermission {
            bridge.requestAuthorization { [weak self] allowed, errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    self.isAllowed = allowed
                    self.refreshPermissionsForced()
                    if !allowed {
                        self.onErrorMessage(errorMessage ?? "请允许 AgentDeck 发送通知。")
                    }
                }
            }
        } else {
            bridge.queryAuthorization { [weak self] allowed in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    self.isAllowed = allowed
                }
            }
        }
    }

    func notify(_ session: DeckSession) {
        guard isEnabled, isAllowed else { return }
        bridge.deliver("AgentDeck · \(session.state.title)", "打开 AgentDeck 查看会话。")
    }
}
