import AppKit

/// Keeps the recorder honest about the machine's state: checkpoints open
/// spans every minute, pauses on sleep, screen lock and user switch, resumes
/// on the way back, and closes everything on quit.
@MainActor
final class EconomicsLifecycle {
    private let recorder: ActivityRecorder
    private var timer: Timer?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    /// Each reason to pause is tracked on its own: waking from sleep while the
    /// screen is still locked must not resume.
    private var pauseReasons: Set<String> = []

    init(recorder: ActivityRecorder) {
        self.recorder = recorder
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.willSleepNotification) { $0.pause("sleep") }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.unpause("sleep") }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.pause("session") }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.unpause("session") }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.pause("lock") }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.unpause("lock") }
        observe(NotificationCenter.default, NSApplication.willTerminateNotification) { $0.recorder.shutdown() }
        timer = Timer.scheduledTimer(withTimeInterval: ActivityRecorder.checkpointInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recorder.checkpoint() }
        }
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ handler: @escaping @MainActor (EconomicsLifecycle) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        tokens.append((center, token))
    }

    private func pause(_ reason: String) {
        pauseReasons.insert(reason)
        recorder.pause()
    }

    private func unpause(_ reason: String) {
        pauseReasons.remove(reason)
        if pauseReasons.isEmpty { recorder.resume() }
    }
}

/// A stable id for this Mac's Uncoil, written into every record so data from
/// a second machine or a restored backup can be told apart.
enum EconomicsDevice {
    private static let key = "economics.deviceID"

    static func id(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: key) { return existing }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: key)
        return fresh
    }
}
