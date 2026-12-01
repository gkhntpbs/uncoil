import AppKit
import Foundation
import UserNotifications

/// The notification a pairing request raises on the Mac, with Allow and Deny
/// right on it.
///
/// The notification names the request by the Mac's own handle, never by the
/// device's request id (which is the device's secret). Its actions go through
/// `PermissionNotificationCenter`, the app's one notification delegate, to
/// `handle(action:handle:bridge:)` — logic the unit suite calls directly.
@MainActor
enum CompanionPairNotifications {
    static let category = "uncoil.companion.pair"
    static let allowAction = "uncoil.companion.pair.allow"
    static let denyAction = "uncoil.companion.pair.deny"
    static let handleKey = "companion_pair_handle"

    static func notificationCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: category,
            actions: [
                UNNotificationAction(identifier: allowAction, title: String(localized: "Allow"), options: []),
                UNNotificationAction(identifier: denyAction, title: String(localized: "Deny"), options: [.destructive]),
            ],
            intentIdentifiers: []
        )
    }

    static func identifier(_ handle: UUID) -> String { "companion-pair-\(handle.uuidString)" }

    static func title(for request: CompanionPendingPair) -> String {
        request.kind == .watch
            ? String(localized: "Apple Watch wants to pair")
            : String(localized: "iPhone wants to pair")
    }

    static func body(for request: CompanionPendingPair) -> String {
        String(localized: "“\(request.deviceName)” shows code \(CompanionApprovalCode.grouped(request.confirmationCode)). Allow only if the codes match.")
    }

    /// What an action on the notification did.
    enum Outcome: Equatable {
        case approved
        case denied
        /// The banner itself was clicked: Uncoil comes to the front.
        case opened
        /// The request was already answered, expired, or never existed.
        case stale
    }

    /// Routes a click on the notification. Allow and Deny answer the request
    /// named by `handle`; anything else brings Uncoil forward to decide there.
    @discardableResult
    static func handle(action: String, handle: String?, bridge: CompanionBridge) -> Outcome {
        let id = handle.flatMap(UUID.init(uuidString:))
        switch action {
        case allowAction:
            guard let id, bridge.approvePairRequest(id) else { return .stale }
            return .approved
        case denyAction:
            guard let id, bridge.denyPairRequest(id) else { return .stale }
            return .denied
        default:
            Router.shared.go(to: .settings(pane: SettingsView.Pane.companion.id))
            NSApp.activate(ignoringOtherApps: true)
            return .opened
        }
    }

    /// Posts the notification. Shown whatever the attention settings say — a
    /// device the user is holding asked for it — but never under a test run.
    static func post(_ request: CompanionPendingPair) {
        guard !AttentionNotifier.isRunningTests else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title(for: request)
        content.body = body(for: request)
        content.categoryIdentifier = category
        content.userInfo = [handleKey: request.handle.uuidString]
        content.sound = .default
        content.interruptionLevel = .active
        let notification = UNNotificationRequest(identifier: identifier(request.handle), content: content, trigger: nil)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(notification)
        }
    }

    /// Takes the notification away once the request is answered or expired.
    static func remove(_ handle: UUID) {
        guard !AttentionNotifier.isRunningTests else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier(handle)])
        center.removePendingNotificationRequests(withIdentifiers: [identifier(handle)])
    }
}
