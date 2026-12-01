import Foundation
import UserNotifications

/// Turns an event into a local notification, once per event across the app
/// and the Local Push extension.
enum EventNotifier {
    /// Records the event in the shared log and, if neither the app nor the
    /// extension had it yet, posts the notification. True when it was new.
    @discardableResult
    static func deliver(_ event: CompanionEvent) -> Bool {
        guard SharedEventLog.record(event) else { return false }
        post(event)
        return true
    }

    /// A local notification. When the iPhone is locked and the watch is on
    /// the wrist, iOS mirrors it to the watch on its own.
    static func post(_ event: CompanionEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.kind.headline
        content.body = event.detailLine
        content.sound = .default
        content.threadIdentifier = event.projectName ?? "uncoil"
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: event.id,
            content: content,
            trigger: nil
        ))
    }
}
