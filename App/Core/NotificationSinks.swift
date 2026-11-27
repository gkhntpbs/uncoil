import AppKit
import Combine
import Foundation

/// One event on its way out, after the policy said yes.
struct OutboundAttentionEvent: Equatable, Sendable {
    var event: NotificationEvent
    var title: String
    var body: String
    var projectID: UUID
    var sessionID: UUID?
    var dispatch: NotificationDispatch
}

/// Something that delivers an event: the banner, the Dock, later a forwarding
/// sink or a companion device. Called on the main actor; an implementation that
/// has slow work to do does it off the main actor and returns.
@MainActor
protocol NotificationSink: AnyObject {
    func deliver(_ event: OutboundAttentionEvent) async
}

/// The system banner, and the sound on its own when the banner is off.
@MainActor
final class BannerSink: NotificationSink {
    private let prefs: @MainActor () -> NotificationPrefs

    init(prefs: @escaping @MainActor () -> NotificationPrefs) {
        self.prefs = prefs
    }

    func deliver(_ event: OutboundAttentionEvent) async {
        let channels = event.dispatch.channels
        if channels.contains(.banner) {
            AttentionNotifier.post(
                title: event.title,
                body: event.body,
                projectID: event.projectID,
                prefs: prefs(),
                sessionID: event.sessionID,
                dispatch: event.dispatch
            )
        } else if channels.contains(.sound) {
            guard !AttentionNotifier.isRunningTests else { return }
            switch event.dispatch.sound {
            case "none": break
            case "default": NSSound.beep()
            case let name: NSSound(named: name)?.play()
            }
        }
    }
}

/// One Dock bounce while Uncoil is in the background. Off by default.
@MainActor
final class DockBounceSink: NotificationSink {
    func deliver(_ event: OutboundAttentionEvent) async {
        guard event.dispatch.channels.contains(.dockBounce),
              !AttentionNotifier.isRunningTests,
              !LaunchConfig.shared.isUITesting,
              let app = NSApp, !app.isActive
        else { return }
        app.requestUserAttention(.informationalRequest)
    }
}

/// The number on the Dock icon: sessions with something unacknowledged whose
/// event has the badge channel on.
///
/// Derived from state, not counted from deliveries — a session that is
/// acknowledged leaves the count at once, and a banner held back by quiet hours
/// still counts, because the badge is the quiet way of saying the same thing.
@MainActor
final class DockBadge: NotificationSink {
    /// What the badge would show. Pure, so the count is testable.
    static func count(
        statuses: [UUID: AgentSessionStatus],
        ledger: AttentionLedger,
        prefs: NotificationPrefs,
        projectOf: (UUID) -> UUID? = { _ in nil }
    ) -> Int {
        var ids = Set(statuses.keys)
        ids.formUnion(ledger.entries.keys)
        return ids.filter { id in
            let status = statuses[id] ?? .unknown
            var events: [NotificationEvent] = []
            // A permission request is counted while it waits: it is answered,
            // not seen. Every other state counts until it is acknowledged.
            if status == .waitingForPermission { events.append(.permission) }
            if !ledger.isAcknowledged(id) {
                if status == .waitingForInput { events.append(.input) }
                if status == .waitingForBackground { events.append(.backgroundWait) }
                if let unread = ledger.unread(id) {
                    events.append(contentsOf: Self.events(for: unread))
                }
            }
            return events.contains { NotificationPolicy.counts($0, on: .dockBadge, prefs: prefs, projectID: projectOf(id)) }
        }.count
    }

    /// The events an unread trigger may stand for.
    static func events(for trigger: AttentionTrigger) -> [NotificationEvent] {
        if let event = trigger.notificationEvent { return [event] }
        switch trigger {
        case .unread: return [.taskCompleted, .mergeReady, .loginRequired, .unusedQuota]
        default: return []
        }
    }

    /// The badge label for a count; nil clears it.
    static func label(for count: Int) -> String? {
        count > 0 ? String(count) : nil
    }

    /// Never under UI tests or unit tests: the Dock belongs to the user's
    /// real copy of Uncoil, not to a test run.
    static var isAllowed: Bool {
        !AttentionNotifier.isRunningTests && !LaunchConfig.shared.isUITesting
    }

    private weak var sessions: SessionStore?
    private let prefs: @MainActor () -> NotificationPrefs
    private let projectOf: @MainActor (UUID) -> UUID?
    private var cancellables: Set<AnyCancellable> = []
    private(set) var lastLabel: String?

    init(
        sessions: SessionStore,
        prefs: @escaping @MainActor () -> NotificationPrefs,
        projectOf: @escaping @MainActor (UUID) -> UUID? = { _ in nil },
        prefsChanged: AnyPublisher<Void, Never>? = nil
    ) {
        self.sessions = sessions
        self.prefs = prefs
        self.projectOf = projectOf
        let changes: [AnyPublisher<Void, Never>] = [
            sessions.$statuses.map { _ in () }.eraseToAnyPublisher(),
            sessions.$attentionLedger.map { _ in () }.eraseToAnyPublisher(),
        ] + (prefsChanged.map { [$0] } ?? [])
        Publishers.MergeMany(changes)
            .receive(on: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &cancellables)
    }

    func deliver(_ event: OutboundAttentionEvent) async {
        refresh()
    }

    func refresh() {
        guard let sessions else { return }
        let label = Self.label(for: Self.count(
            statuses: sessions.statuses,
            ledger: sessions.attentionLedger,
            prefs: prefs(),
            projectOf: projectOf
        ))
        guard label != lastLabel else { return }
        lastLabel = label
        guard Self.isAllowed else { return }
        NSApp?.dockTile.badgeLabel = label
    }
}
